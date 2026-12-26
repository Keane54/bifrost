// The end of a finished copy of a PR (docs/behaviour/reviews.md, "When a copy is finished"). A copy
// with nothing in it but what GitHub has is deleted, and any other one is kept whole in the storage
// of the saved copies, where Settings lists it. Nothing saved ever goes by itself.
//
// setAside is the fast half. It looks, writes a note, gives each commit that's only here a ref and
// moves the copy out of its place. The caller has proof by then that the session stopped. settle is
// the slow half, for a copy that looked empty: it makes the files read-only, checks that no program
// has any of it open, looks again, and deletes what that look saw, one file after the other.
//
// The note says how far it is, so carryOn goes on from there after a stop. No doubt deletes
// anything: a look that fails, a note that can't be written and a file that changed since the look
// all keep the copy.
//
// Each half runs one copy at a time, so a second clean-up of a PR finds nothing left to move.
import BifrostFoundation
import Foundation
import OSLog

@MainActor
package final class SavedCopies {
    // How a copy left its place.
    package enum Aside: Sendable, Equatable {
        // There was no copy, or it moved: its place is free.
        case free
        // Somebody uses it again, so it's still there.
        case inUse
        // It's still there, and this is why ("because ...").
        case stays(String)
    }

    let look: CopyLook
    let files: CopyFiles
    private let git: RepoGit
    private let moves = SerialWork()
    private let work = SerialWork()
    // The items that a program has open. A later poll looks at them again.
    private var waiting: Set<String> = []
    // The PRs whose copy is being made right now (WorkingCopies.prepareWorktree).
    var making: Set<PRKey> = []
    // Watch GitHub is off, or Bifrost quits. The next start goes on.
    private var stopped = false
    // Whether a program has a copy open.
    var openFiles = OpenFiles()
    // A line for the Event log. The default does nothing.
    package var eventLine: @MainActor (String) -> Void = { _ in }

    private static let logger = Logger(bifrost: "reviews")

    init(layout: ReviewsLayout, git: RepoGit, folders: RepoFolders) {
        files = CopyFiles(layout: layout, folders: folders)
        look = CopyLook(git: git, folders: folders)
        self.git = git
    }

    private func look(at pr: PRKey, isFinished: Bool = true) async -> CopyLook.Found {
        await look.look(
            pr, in: .worktree(pr), copy: files.place(pr), record: files.placeRecord(pr),
            isFinished: isFinished)
    }

    private func look(at note: CopyNote) async -> CopyLook.Found {
        await look.look(
            note.pr, in: .saved(note.pr, id: note.id), copy: files.copy(note),
            record: files.record(note), moved: note.date)
    }

    // MARK: - Out of its place

    // The reasons to keep the copy of the PR where it is now, for a PR that isn't finished, so its
    // caches are one too: a later round can use them. None when there's no copy.
    package func reasons(_ pr: PRKey) async -> [CopyReason] {
        let files = files
        await finishCheckout(pr)
        guard await BlockingExecutor.run({ files.folders.exists(files.place(pr)) }) else {
            return []
        }
        return await look(at: pr, isFinished: false).reasons
    }

    // A stop in the first checkout of a copy leaves it with some of its files, and to git each
    // missing one is a change that nobody made. So the rest comes now, or the copy goes when it has
    // no files yet. A file that somebody did save in there stays as it is and counts as a change.
    func finishCheckout(_ pr: PRKey) async {
        let files = files
        guard await BlockingExecutor.run({ files.isHalfMade(pr) }) else { return }
        await moves.run { [self] in await finish(pr) }
    }

    private func finish(_ pr: PRKey) async {
        let files = files
        guard !making.contains(pr), await BlockingExecutor.run({ files.isHalfMade(pr) }),
            await !BlockingExecutor.run({ files.removeHollow(pr) }),
            let head = await look.head(of: files.placeRecord(pr), pr)
        else { return }
        let place = GitPlace.worktree(pr)
        // Of the git that was killed, as no other one works on the files of this copy.
        await attempt { () throws(FileError) in
            try files.folders.remove(files.placeRecord(pr) + "/index.lock")
        }
        guard await git.run(.resetIndex(head), in: place).succeeded else { return }
        let status = await git.run(.status, in: place)
        guard status.succeeded else { return }
        // The one file that git had only just opened. Its bytes come with the rest.
        let edited = GitStatus.edited(status.stdout).map { files.place(pr) + "/" + $0 }
        await attempt { () throws(FileError) in
            for file in edited where PathStamp(file).isEmptyFile { try files.folders.remove(file) }
        }
        _ = await git.run(.refill, in: place)
        // Else the next look tries again.
        let after = await git.run(.status, in: place)
        guard after.succeeded else { return }
        let left = GitStatus.paths(after.stdout).map { files.place(pr) + "/" + $0 }
        await attempt { () throws(FileError) in
            if left.allSatisfy(files.folders.exists) { try files.unlock(pr) }
        }
    }

    // True when the next round or review can use the copy where it is (CopyLook.isReady).
    func isReady(_ pr: PRKey, known: Set<String> = []) async -> Bool {
        await look.isReady(
            in: .worktree(pr), copy: files.place(pr), record: files.placeRecord(pr), known: known)
    }

    // Move the copy of the PR out of its place, with its input folder when the PR is finished. A
    // round that only needs a new copy keeps the input folder, as its files are in there. The look
    // takes a moment, so isFree is asked right before the move.
    package func setAside(
        _ pr: PRKey, withInput: Bool,
        isFree: @escaping @MainActor @Sendable () async -> Bool = { true }
    ) async -> Aside {
        await moves.run { [self] in
            await finishMoves(of: pr)
            return await moveOut(pr, copy: true, input: withInput, isFree: isFree)
        }
    }

    // Clear the input folder of the PR for its next round. Bifrost's own files in it go, and with
    // anything else in there the folder is saved, whole. The copy stays where it is.
    func setInputAside(_ pr: PRKey) async -> Aside {
        await moves.run { [self] in
            await finishMoves(of: pr)
            return await moveOut(pr, copy: false, input: true) { true }
        }
    }

    private func moveOut(
        _ pr: PRKey, copy: Bool, input: Bool, isFree: @MainActor @Sendable () async -> Bool
    ) async -> Aside {
        let files = files
        let there = await BlockingExecutor.run {
            (
                copy: copy && files.folders.exists(files.place(pr)),
                record: copy && files.hasRecord(pr), input: input ? files.ownInput(pr) : [],
                locked: copy && files.isLocked(pr)
            )
        }
        if there.locked { return .stays("because \(CopyTexts.locked)") }
        var found = CopyLook.Found()
        if there.copy {
            found = await look(at: pr)
        } else if there.record {
            // Somebody deleted the folder, so only what git's record knows is left to keep.
            let record = await look.commits(pr, record: files.placeRecord(pr))
            found.commits = record.commits
            found.reasons = record.reasons.filter(\.needsRecord)
        }
        if let mine = there.input {
            if mine.contains(OwnRequestFile.name) { found.reasons.append(CopyReason(.ownRequest)) }
            let others = mine.filter { $0 != OwnRequestFile.name }
            if !others.isEmpty { found.reasons.append(CopyReason(.input, others)) }
        } else {
            found.reasons.append(CopyReason(.input, [Self.wholeInput]))
        }
        guard await isFree() else { return .inUse }
        let time = Date()
        let note = CopyNote(
            id: CopyNote.newID(pr, at: time), pr: pr, date: time, state: .moving,
            reasons: found.reasons, hasCopy: there.copy, takesInput: input)
        guard there.copy || there.record || there.input != [] else {
            // Only Bifrost's own files can be left in the input folder.
            guard input,
                await !attempt({ () throws(FileError) in try files.moveInput(note) }), !copy
            else { return .free }
            return .stays("because Bifrost couldn't clear its input folder")
        }
        do throws(FileError) {
            try await BlockingExecutor.run { () throws(FileError) in
                try files.folders.makeFolder(files.item(note.id))
                try files.save(note)
            }
            try await keep(found.commits, note)
            try await BlockingExecutor.run { () throws(FileError) in try files.move(note) }
        } catch {
            Self.logger.error("\(error.message, privacy: .private)")
            // When something moved already, the note says so, and the next look goes on from there.
            guard await BlockingExecutor.run({ files.neverLeft(note) }) else {
                return .stays("because Bifrost couldn't finish moving it (\(error.message))")
            }
            await drop(note)
            return .stays("because Bifrost couldn't move it (\(error.message))")
        }
        await arrived(note)
        return .free
    }

    // What an input folder that can't be read shows as.
    private static let wholeInput = "a folder Bifrost couldn't read"

    // Bifrost is about to take the copy of the PR off the commit it's at, for the target. When only
    // this Mac has that commit, it gets a ref and a row in Settings first. The reflog of the copy
    // knows it too, but nobody would look there. False when it can't be kept, and then the copy has
    // to stay as it is.
    func keepHead(_ pr: PRKey, movingTo target: CommitID) async -> Bool {
        await moves.run { [self] in
            guard let head = await look.head(of: files.placeRecord(pr), pr) else { return false }
            if head == target { return true }
            guard let mine = await look.onlyHere([head], pr) else { return false }
            if mine.isEmpty { return true }
            guard let hasRef = await look.hasRef(head, pr.repo) else { return false }
            return hasRef ? true : await keepAlone(head, pr)
        }
    }

    // Keep a commit of a copy that stays where it is, as an item with no folder.
    private func keepAlone(_ commit: CommitID, _ pr: PRKey) async -> Bool {
        let (files, time) = (files, Date())
        let reasons = [CopyReason(.earlierCommits, [commit.hex])]
        // moving: after a stop before the ref is there, the start drops it again (neverLeft).
        let note = CopyNote(
            id: CopyNote.newID(pr, at: time), pr: pr, date: time, state: .moving,
            reasons: reasons, hasCopy: false, takesInput: false)
        do throws(FileError) {
            try await BlockingExecutor.run { () throws(FileError) in
                try files.folders.makeFolder(files.item(note.id))
                try files.save(note)
            }
            try await keep([commit], note)
        } catch {
            Self.logger.error("\(error.message, privacy: .private)")
            await drop(note)
            return false
        }
        guard await write(note, .saved, reasons) != nil else {
            await drop(note)
            return false
        }
        eventLine(CopyTexts.leftBehind(pr, commit))
        return true
    }

    // The notes of the items. A storage that can't be read gives none, and a later look tries
    // again.
    private func notes() async -> [CopyNote] {
        let files = files
        let read = await BlockingExecutor.run { () -> Result<[CopyNote], FileError> in
            Result { () throws(FileError) in try files.notes() }
        }
        switch read {
        case .success(let notes): return notes
        case .failure(let error):
            Self.logger.error("\(error.message, privacy: .private)")
            return []
        }
    }

    // Everything that the note names is out of its place.
    private func arrived(_ note: CopyNote) async {
        if !note.hasCopy {
            await withoutCopy(note)
        } else if note.reasons.contains(where: \.needsCopy) {
            await save(note, note.reasons)
        } else if await write(note, .clearing, note.reasons) != nil {
            settle(note.id)
        }
    }

    // End each move of the PR, or of any PR, that a stop or a failure cut off.
    private func finishMoves(of pr: PRKey? = nil) async {
        let files = files
        await attempt { () throws(FileError) in try files.removeUnused() }
        if let pr { await finish(pr) }
        for note in await notes() where note.state == .moving && (pr == nil || note.pr == pr) {
            if await BlockingExecutor.run({ files.neverLeft(note) }) {
                await drop(note)
            } else if await attempt({ () throws(FileError) in try files.move(note) }) {
                await arrived(note)
            }
        }
    }

    // MARK: - The end of a copy with nothing in it

    // Go on with everything that a stop, or a program that had a copy open, left unfinished.
    package func carryOn() {
        stopped = false
        moves.add { [self] in
            await finishMoves()
            let files = files
            for note in await notes() {
                switch note.state {
                case .clearing, .removing: settle(note.id)
                case .deleting: work.add { [self] in _ = await erase(note.id) }
                case .saved:
                    // Somebody deleted the folder in the Finder, or git's record couldn't be read.
                    // Its commits may still be here.
                    if note.hasCopy || note.reasons.contains(where: \.needsRecord),
                        await BlockingExecutor.run({ files.shown(note) == nil })
                    {
                        work.add { [self] in await withoutCopy(note) }
                    }
                case .moving: break
                }
            }
        }
    }

    // The same after a poll, only while there's something to look at again.
    package func lookAgain() { if !waiting.isEmpty { carryOn() } }

    // Finish the copy that goes now, and leave the rest for the next start.
    func stop() async {
        stopped = true
        await idle()
    }

    // Wait for everything that was asked so far.
    package func idle() async {
        await moves.idle()
        await work.idle()
    }

    private func settle(_ id: String) {
        work.add { [self] in
            let files = files
            guard !stopped, let note = await BlockingExecutor.run({ files.read(id) }),
                note.state == .clearing || note.state == .removing
            else { return }
            waiting.remove(id)
            guard await BlockingExecutor.run({ files.folders.exists(files.copy(note)) }) else {
                // The last of it had gone when Bifrost stopped.
                await withoutCopy(note)
                return
            }
            if await clear(note) == .later { waiting.insert(id) }
        }
    }

    private enum Cleared { case done, later }

    private func clear(_ note: CopyNote) async -> Cleared {
        let (files, item, openFiles) = (files, files.item(note.id), openFiles)
        if await BlockingExecutor.run({ openFiles.any(in: item) }) {
            // A stop can have left its files read-only.
            await attempt { () throws(FileError) in try files.setWritable(true, note) }
            return .later
        }
        if note.state == .removing { await refill(note) }
        guard await attempt({ () throws(FileError) in try files.setWritable(false, note) }) else {
            return await keepWhole(note, [CopyReason(.unreadable)])
        }
        // Again, because a program that opens a file from here on can't change it any more.
        if await BlockingExecutor.run({ openFiles.any(in: item) }) {
            await attempt { () throws(FileError) in try files.setWritable(true, note) }
            return .later
        }
        let found = await look(at: note)
        do throws(FileError) {
            try await keep(found.commits, note)
        } catch {
            return await keepWhole(note, found.reasons + [CopyReason(.unreadable)])
        }
        if found.reasons.contains(where: \.needsCopy) {
            return await keepWhole(note, found.reasons)
        }
        // From here on a file that's missing is one that Bifrost deleted.
        guard !stopped, let last = await write(note, .removing, found.reasons) else {
            await attempt { () throws(FileError) in try files.setWritable(true, note) }
            return .later
        }
        if await BlockingExecutor.run({ files.delete(found.items, of: last) }) {
            await withoutCopy(last)
            return .done
        }
        // Something came or changed after the look, or couldn't be deleted.
        await refill(note)
        let reasons = await look(at: note).reasons
        return await keepWhole(
            note, reasons.contains(where: \.needsCopy)
                ? reasons : [CopyReason(.unreadable)] + reasons)
    }

    // The copy stays after all, as a checkout that works.
    private func keepWhole(_ note: CopyNote, _ reasons: [CopyReason]) async -> Cleared {
        let files = files
        await attempt { () throws(FileError) in try files.setWritable(true, note) }
        await save(note, reasons)
        return .done
    }

    // Put back what was deleted of a copy, from its own index. A file that's there stays as it is,
    // so one that somebody wrote since then shows up as a change.
    private func refill(_ note: CopyNote) async {
        let files = files
        await attempt { () throws(FileError) in try files.pointBack(note) }
        _ = await git.run(.refill, in: .saved(note.pr, id: note.id))
    }

    // MARK: - What stays

    private func save(_ note: CopyNote, _ reasons: [CopyReason]) async {
        guard await write(note, .saved, reasons) != nil else { return }
        let files = files
        let hasFolder = await BlockingExecutor.run { files.shown(note) != nil }
        // A commit that somebody amended or left behind isn't news. Settings has it.
        guard reasons.contains(where: \.needsCopy) else { return }
        eventLine(CopyTexts.saved(note.pr, reasons, hasFolder: hasFolder))
    }

    // The checkout of the item is gone, or there never was one. Its record goes once each commit
    // that's only there has a ref, and stays when there's more in it, or something Bifrost can't
    // read. The item goes unless there's a commit, a record or a file of yours.
    private func withoutCopy(_ note: CopyNote) async {
        let (files, record) = (files, files.record(note))
        var kept: [CopyReason] = []
        if await BlockingExecutor.run({ files.folders.exists(record) }) {
            let found = await look.commits(note.pr, record: record)
            do throws(FileError) {
                try await keep(found.commits, note)
            } catch {
                Self.logger.error("\(error.message, privacy: .private)")
                return
            }
            kept = found.reasons.filter(\.needsRecord)
            if kept.isEmpty {
                guard await attempt({ () throws(FileError) in try files.folders.remove(record) })
                else { return }
            }
        }
        guard let commits = await savedCommits(note) else {
            // git can't say which commits are saved. The files made for you still get their row.
            if note.state != .saved, await BlockingExecutor.run({ files.shown(note) != nil }) {
                await save(note, note.reasons)
            }
            return
        }
        var reasons = note.reasons.filter { $0.kind == .ownRequest || $0.kind == .input }
        if await BlockingExecutor.run({ files.shown(note) == nil }) { reasons = [] }
        reasons += kept
        if !commits.isEmpty {
            reasons.append(CopyReason(.earlierCommits, commits.map(\.hex)))
        }
        if !reasons.isEmpty {
            if note.state != .saved || note.reasons != reasons { await save(note, reasons) }
        } else if await !drop(note) {
            // Something else landed in the item.
            await save(note, [CopyReason(.unreadable)])
        }
    }

    // The item and its refs go. Only an item with nothing but its note in it can. False when
    // there's something else.
    @discardableResult
    private func drop(_ note: CopyNote) async -> Bool {
        let files = files
        guard await BlockingExecutor.run({ files.isEmpty(note.id) }) else { return false }
        waiting.remove(note.id)
        for commit in await savedCommits(note) ?? [] {
            _ = await git.run(.unsave(id: note.id, commit), in: .clone(note.pr.repo))
        }
        await attempt { () throws(FileError) in try files.folders.remove(files.item(note.id)) }
        return true
    }

    private func keep(_ commits: [CommitID], _ note: CopyNote) async throws(FileError) {
        for commit in commits {
            let result = await git.run(.save(id: note.id, commit), in: .clone(note.pr.repo))
            guard result.succeeded else { throw .other(result.gitReason) }
        }
    }

    private func savedCommits(_ note: CopyNote) async -> [CommitID]? {
        await look.savedRefs(note.pr.repo)?.filter { $0.id == note.id }.map(\.commit)
    }

    // The note in its new state, or nil when the disk doesn't take it. The old one still holds
    // then, and a later look starts from there.
    private func write(_ note: CopyNote, _ state: CopyNote.State, _ reasons: [CopyReason]) async
        -> CopyNote?
    {
        var next = note
        (next.state, next.reasons) = (state, reasons)
        let (files, new) = (files, next)
        let isSaved = await attempt { () throws(FileError) in try files.save(new) }
        if isSaved { waiting.remove(note.id) } else { waiting.insert(note.id) }
        return isSaved ? new : nil
    }

    // Run the file work, and log a failure. True when it worked.
    @discardableResult
    private func attempt(_ work: @escaping @Sendable () throws(FileError) -> Void) async -> Bool {
        do throws(FileError) {
            try await BlockingExecutor.run(work)
            return true
        } catch {
            Self.logger.error("\(error.message, privacy: .private)")
            return false
        }
    }

    // MARK: - Settings

    // The saved copies, newest first, and the ones that a program keeps from being decided.
    package func list() async -> [SavedCopy] {
        let (files, waiting) = (files, waiting)
        return await BlockingExecutor.run {
            // An item whose note can't be read has no date, so it comes last.
            let ids = ((try? files.ids()) ?? []).filter { !files.isUnused($0) }
            let items = ids.map { ($0, files.read($0)) }
                .sorted { ($0.1?.date ?? .distantPast) > ($1.1?.date ?? .distantPast) }
            return items.compactMap { id, note in
                guard let note else {
                    return SavedCopy(
                        id: id, pr: nil, reasons: [],
                        folder: URL(filePath: files.item(id), directoryHint: .isDirectory))
                }
                let folder = files.shown(note)
                switch note.state {
                case .saved where folder != nil || !note.reasons.isEmpty: break
                case .clearing where waiting.contains(id), .removing where waiting.contains(id):
                    break
                default: return nil
                }
                return SavedCopy(
                    id: id, pr: note.pr, reasons: note.reasons, isWaiting: note.state != .saved,
                    folder: folder.map { URL(filePath: $0, directoryHint: .isDirectory) },
                    clone: folder == nil ? files.layout.clone(note.pr.repo) : nil)
            }
        }
    }

    // What the item takes on the disk.
    package func size(of id: String) async -> UInt64? {
        let folder = URL(filePath: files.item(id), directoryHint: .isDirectory)
        return await BlockingExecutor.run { FolderSize.of(folder) }
    }

    // Delete a saved copy with its commits. The caller asked first. The result is the text of a
    // failure. What's left then stays in the list.
    package func delete(_ id: String) async -> String? {
        await work.run { [self] in await erase(id) }
    }

    private func erase(_ id: String) async -> String? {
        let files = files
        // Without this note a stop halfway leaves the rest in the list. A full disk can refuse it,
        // and that's just when somebody wants the space.
        let note = await BlockingExecutor.run { files.read(id) }
        if let note { _ = await write(note, .deleting, note.reasons) }
        do throws(FileError) {
            try await BlockingExecutor.run { () throws(FileError) in
                for name in try files.folders.names(in: files.item(id)) where name != "saved.json" {
                    try files.folders.remove(files.item(id) + "/" + name)
                }
                if let note { try files.folders.remove(files.record(note)) }
            }
        } catch {
            if let note { _ = await write(note, .saved, note.reasons) }
            return error.message
        }
        if let note {
            for commit in await savedCommits(note) ?? [] {
                _ = await git.run(.unsave(id: id, commit), in: .clone(note.pr.repo))
            }
        }
        waiting.remove(id)
        await attempt { () throws(FileError) in try files.folders.remove(files.item(id)) }
        return nil
    }

    // MARK: - Remove all clones

    // Clear every copy in the clone, and say whether the clone can go. It stays with anything saved
    // from it, as the commits and git's records are in there, with a held change or merge that
    // GitHub hasn't got, and with anything Bifrost can't tell.
    // busy: the PRs whose session may still run.
    func clearClone(_ repo: RepoName, busy: Set<PRKey>) async -> ClearedClone {
        carryOn()
        guard await clearCopies(of: repo, busy: busy) else { return .holdsWork }
        let (files, clone) = (files, files.layout.clone(repo).plainPath)
        let found = await BlockingExecutor.run { () -> (isClear: Bool, git: Bool) in
            let notes = try? files.notes()
            return (
                notes?.contains { $0.pr.repo == repo } == false && files.isEmptyClone(clone),
                files.folders.exists(clone + "/.git")
            )
        }
        guard found.isClear else { return .holdsWork }
        // With no git in it there are no commits in it either.
        guard found.git else { return .clear }
        let left = await git.run(.onlyInClone, in: .clone(repo))
        guard left.succeeded else { return .unreadable }
        return left.stdout.trimmed().isEmpty ? .clear : .holdsWork
    }

    // Move every copy out of the clone. True when only git's own folder is left in it.
    func clearCopies(of repo: RepoName, busy: Set<PRKey>) async -> Bool {
        let files = files
        let clone = files.layout.clone(repo).plainPath
        let copies = clone + "/" + ReviewsLayout.worktreesFolder
        let inputs = clone + "/" + ReviewsLayout.ioFolder
        // Neither a folder that can't be read nor a link, which leads out of the clone, is empty.
        guard
            let names = await BlockingExecutor.run({ () -> Set<String>? in
                guard let copies = try? files.folders.names(in: copies),
                    let inputs = try? files.folders.names(in: inputs)
                else { return nil }
                return Set(copies + inputs)
            })
        else { return false }
        for name in names.sorted() {
            guard let number = Int(name.prefix { $0.isASCII && $0.isNumber }),
                let pr = PRKey(repo: repo, number: number), !busy.contains(pr)
            else { continue }
            if name == String(number) {
                _ = await setAside(pr, withInput: true)
            } else {
                await moves.run { [self] in await adopt(copies + "/" + name, pr) }
            }
        }
        await idle()
        return await BlockingExecutor.run { files.isBare(clone) }
    }

    // Delete a clone that clearClone cleared, right after that. False when something is in there
    // after all, and then it's back in its place.
    func removeClone(_ repo: RepoName) async throws(FileError) -> Bool {
        let (files, clone) = (files, files.layout.clone(repo).plainPath)
        return try await BlockingExecutor.run { () throws(FileError) in
            try files.folders.removeClone(clone) { files.isEmptyClone($0) }
        }
    }

    // Delete what a clone or a removal that stopped left in the repos folder.
    func removeLeftovers() async throws(FileError) {
        let files = files
        try await BlockingExecutor.run { () throws(FileError) in
            try files.folders.removeLeftovers { files.isEmptyClone($0) }
        }
    }

    // An earlier Bifrost put a folder it couldn't read beside the place of the copy
    // (<number>~kept-<time>). It goes with the saved ones now.
    private func adopt(_ folder: String, _ pr: PRKey) async {
        let (files, time) = (files, Date())
        let note = CopyNote(
            id: CopyNote.newID(pr, at: time), pr: pr, date: time, state: .saved,
            reasons: [CopyReason(.unreadable)], hasCopy: true, takesInput: false)
        await attempt { () throws(FileError) in
            guard files.folders.exists(folder) else { return }
            try files.folders.makeFolder(files.item(note.id))
            try files.save(note)
            try files.folders.rename(folder, to: files.copy(note), exclusive: true)
            try files.pointBack(note)
        }
    }
}
