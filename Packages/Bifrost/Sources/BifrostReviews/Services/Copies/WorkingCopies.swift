// The working copies of Reviews: one detached worktree and one input folder for each PR, in the
// clone of its repository (docs/behaviour/reviews.md, "Clones and trust").
//
// - Each git command runs through RepoGit at a GitPlace, so git never reads the .git file of a
//   worktree, which a session can write. An old worktree moves away with its admin folder first,
//   so git gives the admin folder of the new one the name that GitPlace.adminFolder pins.
// - The one session of a PR keeps its working folders from round to round
//   (docs/behaviour/reviews.md, "PR sessions"): placeWorktree keeps the worktree and moves it to
//   the new head (move), with the files git ignores in it, such as node_modules. A worktree that
//   isn't as the head has it after that moves aside whole, and placeWorktree makes a new one.
// - Nothing that a round clears away is lost: roundFolder saves a file that isn't Bifrost's, and a
//   move first gives a ref to a commit that only this Mac has.
// - The safety net of the worktree (docs/behaviour/reviews.md, "Your own requests"): at the end
//   of the turn of a round, markTurn keeps each change that its result lists with the stamp of its
//   file. unknownChanges gives each change that is not in that record: one after the turn, or one
//   in it that the result doesn't list, which a person may have made. A file that git ignores isn't
//   one, as nothing here deletes it. The record is in memory only, so after a restart each change
//   counts as a change of a person.
// - An own request of the user: the file in the input folder (OwnRequestFile), and uncommit, which
//   makes a commit that did not reach GitHub changes in the worktree again.
import BifrostFoundation
import Foundation
import OSLog

// The worktree of a PR for a round: kept is the worktree of the last round at the new head, made
// is a new worktree.
package enum WorktreePlace: Sendable, Equatable {
    case kept(URL), made(URL)

    package var url: URL {
        switch self {
        case .kept(let url), .made(let url): url
        }
    }

    package var isKept: Bool {
        if case .kept = self { true } else { false }
    }
}

@MainActor
package final class WorkingCopies {
    private let layout: ReviewsLayout
    private let git: RepoGit
    private let log: any ReviewsLog
    private let folders: RepoFolders
    private let saved: SavedCopies
    // The head of the worktree of each PR, from its prepare or its last move.
    private var heads: [PRKey: CommitID] = [:]
    // The changes of the worktree of each PR that Bifrost knows: what the result of a round listed
    // at the end of its turn, or what git lists right after it wrote it. Each path has the stamp of
    // its file.
    private var known: [PRKey: [String: PathStamp]] = [:]

    private static let logger = Logger(bifrost: "reviews")

    init(
        layout: ReviewsLayout, git: RepoGit, log: any ReviewsLog, folders: RepoFolders,
        saved: SavedCopies
    ) {
        self.layout = layout
        self.git = git
        self.log = log
        self.folders = folders
        self.saved = saved
    }

    // MARK: - The folders of a PR

    // Make the worktree of the PR again, detached at the head, with mode 0700. An old worktree of
    // the PR moves out of its place first with its admin folder (SavedCopies.setAside), so the new
    // admin folder gets the name that RepoGit pins.
    package func prepareWorktree(_ pr: PRKey, head: CommitID) async throws(RepoError) -> URL {
        try await clearPlace(pr)
        // Before the copy is there, so a stop on the way doesn't leave one at a commit that looks
        // like a person's.
        await markPlaced(pr, head)
        saved.making.insert(pr)
        let made: Result<URL, RepoError>
        do throws(RepoError) {
            made = .success(try await makeWorktree(pr, head: head))
        } catch {
            made = .failure(error)
        }
        saved.making.remove(pr)
        let worktree = try made.get()
        heads[pr] = head
        // A filter can make git list a file that it has just written itself.
        known[pr] = await stamps(pr) ?? [:]
        return worktree
    }

    // A stop or a failure on the way leaves a copy with the lock of worktreeAdd, and the next one
    // who needs the copy finishes it or takes it away (SavedCopies.finishCheckout).
    private func makeWorktree(_ pr: PRKey, head: CommitID) async throws(RepoError) -> URL {
        let worktree = layout.worktree(pr.repo, number: pr.number)
        let path = worktree.plainPath
        let (folders, git, copies) = (folders, git, saved.files)
        try await files { () throws(FileError) in
            try folders.makeFolder((path as NSString).deletingLastPathComponent)
        }
        try await git.mustRun(.worktreeAdd(worktree, head), pr.repo)
        guard await BlockingExecutor.run({ git.belongsToClone(pr) }) else {
            try await clearPlace(pr)
            throw .git(
                RepoError.prepareFailed + "git didn't link the worktree to its admin folder.")
        }
        try await files { () throws(FileError) in try folders.setPrivate(path) }
        let written = await git.run(.checkout(head), in: .worktree(pr))
        guard written.succeeded else {
            throw .git(RepoError.prepareFailed + written.gitReason)
        }
        try await files { () throws(FileError) in try copies.unlock(pr) }
        return worktree
    }

    // The worktree of a review of the PR at the head. One that is at this commit with no change in
    // it is used as it is. Any other one moves away whole, and prepareWorktree makes a new one.
    package func reviewWorktree(_ pr: PRKey, head: CommitID) async throws(RepoError) -> URL {
        if await hasWorktree(pr), await worktreeHead(pr) == head, await saved.isReady(pr) {
            let (path, folders) = (
                layout.worktree(pr.repo, number: pr.number).plainPath, folders
            )
            try await files { () throws(FileError) in try folders.setPrivate(path) }
            heads[pr] = head
            return layout.worktree(pr.repo, number: pr.number)
        }
        try stopHere()
        return try await prepareWorktree(pr, head: head)
    }

    // The worktree of the PR at the head, for a round that can commit there. When git couldn't
    // commit on this Mac, it says so instead. The worktree of the last round stays when its folder
    // (not a link) is in its place and belongs to the clone: it moves to the head (move), with what
    // git ignores in it, and it gets mode 0700 again. Anything in it after that which the head
    // doesn't have, or that Bifrost can't tell, sends it aside whole (SavedCopies.isReady). Then
    // prepareWorktree makes a new one, with a line in the log, because the next turn starts a new
    // session.
    package func placeWorktree(_ pr: PRKey, head: CommitID) async throws(RepoError)
        -> WorktreePlace
    {
        if let refusal = await git.commitRefusal(in: pr.repo) {
            throw .git(RepoError.prepareFailed + refusal)
        }
        let worktree = layout.worktree(pr.repo, number: pr.number)
        let (path, folders, git) = (worktree.plainPath, folders, git)
        let found = await BlockingExecutor.run { () -> (there: Bool, inPlace: Bool) in
            (folders.exists(path), folders.isFolder(path) && git.belongsToClone(pr))
        }
        if found.inPlace, await move(pr, to: head) {
            try await files { () throws(FileError) in try folders.setPrivate(path) }
            await markPlaced(pr, head)
            if await saved.isReady(pr, known: Set((known[pr] ?? [:]).keys)),
                await unknownChanges(pr) == []
            {
                return .kept(worktree)
            }
        }
        try stopHere()
        if found.there { log.record(.worktreeMadeAgain(pr)) }
        return .made(try await prepareWorktree(pr, head: head))
    }

    // Every git of a stopped round ends at once, which says nothing about the copy. So it stays in
    // its place for the next round, as moving it out goes on in a task of its own.
    private func stopHere() throws(RepoError) {
        if Task.isCancelled { throw .cancelled }
    }

    // The round folder of the PR: its input folder for a new round, empty and with mode 0700. The
    // files of an earlier round go by name, with its build folder (ReviewsLayout.buildFolder),
    // which Bifrost 2.1 wants to keep. Anything else in there can be a file that somebody asked the
    // session for, so the folder then goes to the saved copies and a new one takes its place.
    package func roundFolder(_ pr: PRKey) async throws(RepoError) -> URL {
        if case .stays(let why) = await saved.setInputAside(pr) {
            throw .git(
                RepoError.prepareFailed + "the files of the last round are still there, \(why).")
        }
        let folder = layout.inputFolder(pr.repo, number: pr.number)
        let (path, folders) = (folder.plainPath, folders)
        try await files { () throws(FileError) in
            try folders.makeFolder(path)
            try folders.setPrivate(path)
        }
        return folder
    }

    // Move the worktree of the PR to the commit, or to its head with none. The files a round made
    // go back first, each only while its stamp is the one of the record (putBack). git then changes
    // the rest and refuses to write over anything else. A stop in between leaves changes nobody
    // knows, so the next round asks. The .git file is written again, as a session can change it.
    // True when the worktree is at the commit. Files of a person can still be in it then.
    private func move(_ pr: PRKey, to commit: CommitID?) async -> Bool {
        let worktree = layout.worktree(pr.repo, number: pr.number).plainPath
        let folders = folders
        // A .git folder can be a repository of somebody's own, and git doesn't look into it.
        let isOurs = await BlockingExecutor.run {
            folders.isFolder(worktree) && !folders.isFolder(worktree + "/.git")
        }
        guard isOurs, let now = await worktreeHead(pr) else { return false }
        let target = commit ?? heads[pr] ?? now
        // A commit that only this copy has needs its ref before the copy leaves it.
        guard await saved.keepHead(pr, movingTo: target) else { return false }
        guard let changed = await changedPaths(pr) else { return false }
        let listed = changed.intersection((known[pr] ?? [:]).keys)
        // A path that ends in "/" is a repository of somebody's own, commits and all, which git
        // lists as one file.
        guard !listed.contains(where: { $0.hasSuffix("/") }) else { return false }
        var made: Set<String> = []
        if !listed.isEmpty {
            // A commit that failed can have left them in the index.
            guard await git.run(.resetIndex(now), in: .worktree(pr)).succeeded else { return false }
            let result = await putBackEach(pr, paths: listed.sorted(), to: now)
            guard result.failed.isEmpty else { return false }
            made = result.done
        }
        if now != target {
            let result = await git.run(.checkout(target), in: .worktree(pr))
            guard result.succeeded else {
                Self.logger.notice(
                    """
                    git didn't move the copy of \(pr.text, privacy: .private) to its new commit. \
                    \(result.gitReason, privacy: .private)
                    """)
                return false
            }
        }
        let admin = GitPlace.adminFolder(pr, layout)
        _ = try? await files { () throws(FileError) in
            try folders.writeGitFile(worktree: worktree, admin: admin)
        }
        heads[pr] = target
        // One that git still lists right after it wrote it is no change of a person.
        known[pr] = await stamps(of: (changedPaths(pr) ?? []).intersection(made), in: pr)
        log.record(.worktreeReset(pr, changes: listed.count))
        return true
    }

    // The paths that the session changed in the worktree of the PR (each changed, new or deleted
    // file), relative to the root of the worktree, from git status. nil when git fails. The ignored
    // files are not listed, so the commit of a request round can never hold one.
    package func changedPaths(_ pr: PRKey) async -> Set<String>? {
        let status = await git.run(.status, in: .worktree(pr))
        guard status.succeeded else { return nil }
        return GitStatus.paths(status.stdout)
    }

    // MARK: - The safety net and the own requests

    // The reset after a round, only when the worktree of the PR has no change that no round made
    // (unknownChanges): a change of a person stays, and the next round stops with Requires
    // attention. A failed read of the changes keeps the worktree too. The files that git ignores
    // stay for the next round. The result is true when the worktree is at the head.
    @discardableResult
    package func resetIfKnown(_ pr: PRKey, to newHead: CommitID? = nil) async -> Bool {
        guard let unknown = await unknownChanges(pr), unknown.isEmpty else {
            Self.logger.notice(
                """
                The copy of \(pr.text, privacy: .private) has changes that no round made, so \
                Bifrost keeps it as it is.
                """)
            return false
        }
        guard await move(pr, to: newHead) else { return false }
        if let newHead { await markReset(pr, newHead) }
        return true
    }

    // At the end of the turn of a round: the files that its result lists are the round's as they
    // are now. Any other change stays unknown, as a person may have saved it while the turn ran.
    // This asks nothing of git, so a git that fails for a moment can't make the fix a person's.
    package func markTurn(_ pr: PRKey, listed: Set<String>) async {
        await add(listed, to: pr)
    }

    // The changes of the paths are changes of the round.
    package func markLeftovers(_ pr: PRKey, only paths: Set<String>) async {
        guard let changed = await changedPaths(pr) else { return }
        await add(changed.intersection(paths), to: pr)
    }

    // After a restart there's no record of what the last round left in the copy. The files that are
    // just as this commit of the round has them are in it, so they count as the round's, and so do
    // the ones it deleted. Any other one may be a person's.
    package func markSaved(_ pr: PRKey, in commit: CommitID) async {
        // The stamps come first, so an edit during the reads still shows.
        guard known[pr] == nil, let now = await stamps(pr), !now.isEmpty else { return }
        let files = now.filter(\.value.isFile).map(\.key).sorted()
        guard
            let entries = try? await git.entries(of: commit, at: now.keys.sorted(), in: pr.repo),
            let hashes = await git.hashes(of: files, in: .worktree(pr))
        else { return }
        known[pr] = now.filter { path, stamp in
            stamp.exists
                ? hashes[path] != nil && entries[path]?.object == hashes[path]
                : entries[path] == nil
        }
    }

    // The changes of the paths don't count as the round's any more, for a fix that Bifrost couldn't
    // keep or commit: they stay in the copy, no reset takes them, and the row offers to discard
    // them.
    package func forget(_ pr: PRKey, paths: some Sequence<String>) {
        for path in paths { known[pr]?[path] = nil }
    }

    // A turn that something else stopped has no record: nobody can tell what the agent left from
    // what a person saved in the meantime, so each change counts as a change of a person.
    package func forgetLeftovers(_ pr: PRKey) { known[pr] = [:] }

    // Add the paths to the record of the PR, with their stamps now. Its other entries stay.
    private func add(_ paths: Set<String>, to pr: PRKey) async {
        let now = await stamps(of: paths, in: pr)
        known[pr] = (known[pr] ?? [:]).merging(now) { _, new in new }
    }

    // A fix of a round that doesn't go to GitHub, in a copy that has to stay as it is: HEAD and the
    // index go back to the head, and so do the files of the fix that nobody edited since. Left
    // where it is, the next own request would sit on top of the fix and push it too.
    package func takeBack(_ pr: PRKey, _ fix: CommitID, paths: [String], to head: CommitID) async {
        guard fix != head, await worktreeHead(pr) == fix, await uncommit(pr, to: head)
        else { return }
        await markSaved(pr, in: fix)
        _ = await putBack(pr, paths: paths, to: head)
    }

    // The changes in the worktree of the PR that no round made, sorted: each changed path that
    // Bifrost does not know (markTurn), or whose file changed since then. Finder's own files don't
    // count, and neither do files that git only lists (CopyLook.unchanged). None when the worktree
    // is not in its place. nil when git fails.
    package func unknownChanges(_ pr: PRKey) async -> [String]? {
        await saved.finishCheckout(pr)
        guard await hasWorktree(pr) else { return [] }
        guard let now = await stamps(pr) else { return nil }
        let before = known[pr] ?? [:]
        let unknown = now.filter { before[$0.key] != $0.value && !CopyLook.isFinders($0.key) }
        if unknown.isEmpty { return [] }
        let same = await saved.look.unchanged(
            in: .worktree(pr), copy: layout.worktree(pr.repo, number: pr.number).plainPath)
        return unknown.keys.filter { !same.contains($0) }.sorted()
    }

    // The stamp of the file of each path in the worktree of the PR, changed or not. Callers keep
    // them and ask pathsChanged later.
    package func pathStamps(_ pr: PRKey, _ paths: [String]) async -> [String: PathStamp] {
        let root = layout.worktree(pr.repo, number: pr.number).plainPath
        return await BlockingExecutor.run {
            Dictionary(paths.map { ($0, PathStamp(root + "/" + $0)) }) { first, _ in first }
        }
    }

    // The paths whose file has another stamp now than in before (pathStamps): a write, a new
    // file or a delete of a person or of Claude after the stamps were kept. Sorted.
    package func pathsChanged(
        _ pr: PRKey, _ paths: [String], since before: [String: PathStamp]
    ) async -> [String] {
        let now = await pathStamps(pr, paths)
        return now.filter { before[$0.key] != $0.value }.map(\.key).sorted()
    }

    // The stamp that the record of the PR holds for each of the paths (markTurn), as the
    // round saves it with its outbox at the end of the turn. A path with no entry in the record
    // gets none, so it counts as changed at the later compare. nil when the PR has no record.
    package func recordedStamps(_ pr: PRKey, _ paths: [String]) -> [String: PathStamp]? {
        guard let record = known[pr] else { return nil }
        return record.filter { paths.contains($0.key) }
    }

    // True when the PR has a record of its worktree (markTurn, a move).
    package func hasRecord(_ pr: PRKey) -> Bool { known[pr] != nil }

    // Each change of the worktree of the PR with the stamp of its file, or nil when git fails.
    package func stamps(_ pr: PRKey) async -> [String: PathStamp]? {
        guard let paths = await changedPaths(pr) else { return nil }
        return await stamps(of: paths, in: pr)
    }

    private func stamps(of paths: Set<String>, in pr: PRKey) async -> [String: PathStamp] {
        let root = layout.worktree(pr.repo, number: pr.number).plainPath
        return await BlockingExecutor.run {
            Dictionary(uniqueKeysWithValues: paths.map { ($0, PathStamp(root + "/" + $0)) })
        }
    }

    // True when the worktree of the PR is in its place.
    package func hasWorktree(_ pr: PRKey) async -> Bool {
        let (path, folders, git) = (
            layout.worktree(pr.repo, number: pr.number).plainPath, folders, git
        )
        return await BlockingExecutor.run { folders.isFolder(path) && git.belongsToClone(pr) }
    }

    // The work in the copy of the PR that is nowhere else, for one that may stay in its place.
    package func hasWork(_ pr: PRKey) async -> Bool {
        if await hasOwnRequest(pr) { return true }
        return await saved.reasons(pr).contains(where: \.isWork)
    }

    // Bifrost pushed the commit. When the worktree is at it, it's one of Bifrost's own from now on,
    // also when a rebase takes it off the branch later.
    package func markPushed(_ pr: PRKey, _ commit: CommitID) async {
        if await worktreeHead(pr) == commit { await markPlaced(pr, commit) }
    }

    // A reset gave the worktree a new head. The head of an own request can be a commit of a person,
    // so only a commit that GitHub has, or one of Bifrost's own, is noted.
    private func markReset(_ pr: PRKey, _ commit: CommitID) async {
        guard await saved.look.onlyHere([commit], pr) == [] else { return }
        await markPlaced(pr, commit)
    }

    // Keep the commit where Bifrost put the worktree. With no ref the commit only looks like one of
    // a person, so the copy stays.
    private func markPlaced(_ pr: PRKey, _ commit: CommitID) async {
        let result = await git.run(.place(number: pr.number, commit), in: .clone(pr.repo))
        guard !result.succeeded else { return }
        Self.logger.error(
            """
            Bifrost couldn't note where it put the copy of \(pr.text, privacy: .private). \
            \(result.gitReason, privacy: .private)
            """)
    }

    // The commit that the worktree of the PR is at, or nil when git fails.
    package func worktreeHead(_ pr: PRKey) async -> CommitID? {
        let parsed = await git.run(.revParse("HEAD^{commit}"), in: .worktree(pr))
        return parsed.succeeded ? CommitID(parsed.stdout.trimmed()) : nil
    }

    // The commit that the worktree of the PR is at, and the head of the PR when that commit is
    // the merge with the markers of a conflict round (ConflictMerge.autoMessage, with the head and
    // the base as its parents): only the clone of Bifrost holds that merge. nil when git fails.
    package func worktreeCommit(_ pr: PRKey) async -> (commit: CommitID, conflictHead: CommitID?)? {
        guard let head = await worktreeHead(pr) else { return nil }
        let read = await git.run(.catFile(head.hex), in: .clone(pr.repo))
        guard read.succeeded, let object = CommitObject(read.stdout) else { return nil }
        let merge =
            object.parents.count == 2 && object.message.trimmed() == ConflictMerge.autoMessage
        return (head, merge ? object.parents.first : nil)
    }

    // Discard changes: the files that the question named go back to the head, each only while
    // its stamp is the one it had then. A file that changed or came since stays, and so do the ones
    // git ignores. The result is false when the worktree couldn't go to the head.
    package func discard(_ pr: PRKey, _ asked: [String: PathStamp], to head: CommitID) async -> Bool
    {
        let before = known[pr]
        known[pr] = asked
        if await move(pr, to: head) { return true }
        // What's still there is a person's, as it was before.
        known[pr] = before
        return false
    }

    // Put these paths of the worktree of the PR back as they are at the head: a path the head has
    // comes back from it, and one it doesn't have (a new file) goes. A round calls it for the files
    // of its held changes, which sit in commits of their own by then, so only its fix stays in the
    // worktree. Each path's file is checked against the turn's record (markTurn) right before
    // it goes back, so a file a person edited since then stays as it is, and with no record, or a
    // worktree that isn't on the head, nothing changes. One path that fails doesn't stop the rest,
    // and the record keeps the failed ones as the round's. The result is the failed paths, for the
    // Event log, and the log says why.
    package func putBack(_ pr: PRKey, paths: [String], to head: CommitID) async -> [String] {
        await putBackEach(pr, paths: paths, to: head).failed
    }

    // done: the paths that went back.
    private func putBackEach(_ pr: PRKey, paths: [String], to head: CommitID) async
        -> (done: Set<String>, failed: [String])
    {
        guard !paths.isEmpty, known[pr] != nil, await worktreeHead(pr) == head else {
            return ([], [])
        }
        let entries: [String: TreeEntry]
        do throws(RepoError) {
            entries = try await git.entries(of: head, at: paths, in: pr.repo)
        } catch {
            Self.logger.error(
                """
                Bifrost couldn't read the head of \(pr.text, privacy: .private) to put held files \
                back. \(error.message, privacy: .private)
                """)
            return ([], paths)
        }
        let worktree = layout.worktree(pr.repo, number: pr.number).plainPath
        let folders = folders
        var (done, failed): (Set<String>, [String]) = ([], [])
        for path in paths {
            // A person's edit since the turn stays, also one that came during this loop.
            let stamp = await stamps(of: [path], in: pr)[path]
            guard let recorded = known[pr]?[path], stamp == recorded else { continue }
            if entries[path] != nil {
                let result = await git.run(.checkoutPaths(head, [path]), in: .worktree(pr))
                guard !result.succeeded else {
                    done.insert(path)
                    continue
                }
                Self.logger.error(
                    """
                    Bifrost couldn't put a held file of \(pr.text, privacy: .private) back. \
                    \(result.gitReason, privacy: .private)
                    """)
            } else {
                let file = worktree + "/" + path
                let failure = await BlockingExecutor.run { () -> FileError? in
                    do throws(FileError) {
                        try folders.remove(file)
                    } catch {
                        return error
                    }
                    return nil
                }
                guard let failure else {
                    done.insert(path)
                    continue
                }
                Self.logger.error("\(failure.message, privacy: .private)")
            }
            failed.append(path)
        }
        if !failed.isEmpty { await markLeftovers(pr, only: Set(failed)) }
        return (done, failed)
    }

    // A commit of an own request that did not reach GitHub: HEAD and the index of the worktree go
    // back to the head, and the files stay, so the change of the user is in the worktree as
    // changes again. A worktree at the head stays as it is, unless git may have stopped between the
    // add and the commit (staged), which leaves the files in the index. The commit gets no ref
    // here, as an own request tries again and makes a new one each time: the reflog of the copy
    // keeps it, and it gets its ref when the copy goes (CopyLook).
    // The result is false when git could not move it, or couldn't say where the worktree is.
    @discardableResult
    package func uncommit(_ pr: PRKey, to head: CommitID, staged: Bool = false) async -> Bool {
        guard await hasWorktree(pr) else { return true }
        guard let now = await worktreeHead(pr) else { return false }
        guard staged || now != head else { return true }
        let result = await git.run(.resetIndex(head), in: .worktree(pr))
        guard result.succeeded else {
            Self.logger.error(
                """
                Bifrost couldn't move the copy of \(pr.text, privacy: .private) back to its head. \
                \(result.gitReason, privacy: .private)
                """)
            return false
        }
        heads[pr] = head
        return true
    }

    // The own request file of the PR in its input folder (OwnRequestFile).
    package func ownRequestFile(_ pr: PRKey) -> URL {
        layout.inputFolder(pr.repo, number: pr.number).appending(
            path: OwnRequestFile.name, directoryHint: .notDirectory)
    }

    // True when an item is at the path of the own request file of the PR.
    package func hasOwnRequest(_ pr: PRKey) async -> Bool {
        let (path, folders) = (ownRequestFile(pr).plainPath, folders)
        return await BlockingExecutor.run { folders.exists(path) }
    }

    // Read the own request file of the PR, at most RequestResult.maxBytes. The read follows no
    // link.
    package func readOwnRequest(_ pr: PRKey) async -> ResultRead {
        await readResult(at: ownRequestFile(pr), limit: RequestResult.maxBytes)
    }

    // Remove the own request file of the PR. A link goes as a link. The result is true when an
    // item was there.
    @discardableResult
    package func removeOwnRequest(_ pr: PRKey) async -> Bool {
        let (path, folders) = (ownRequestFile(pr).plainPath, folders)
        let removed = await BlockingExecutor.run { () -> (there: Bool, failure: FileError?) in
            guard folders.exists(path) else { return (false, nil) }
            do throws(FileError) {
                try folders.remove(path)
            } catch {
                return (true, error)
            }
            return (true, nil)
        }
        if let failure = removed.failure {
            Self.logger.error("\(failure.message, privacy: .private)")
        }
        return removed.there
    }

    // Write the files in the input folder of the PR, each a new file with mode 0600.
    package func writeInput(_ pr: PRKey, _ files: [(name: String, data: Data)])
        async throws(RepoError)
    {
        let folder = layout.inputFolder(pr.repo, number: pr.number).plainPath
        let folders = folders
        try await self.files { () throws(FileError) in
            for file in files { try folders.writeNew(folder + "/" + file.name, file.data) }
        }
    }

    // Read the result file of a round, at most limit bytes.
    package func readResult(at file: URL, limit: Int) async -> ResultRead {
        let path = file.plainPath
        return await BlockingExecutor.run { RepoFolders.readRegular(path, limit: limit) }
    }

    // MARK: - The steps

    // The clones go (RepoStore.removeAllClones). A reset with no commit then goes by where the
    // worktree is.
    func forgetHeads() { heads = [:] }

    // Clear the place of the worktree of the PR for a new one. Nothing in the old one is lost
    // (SavedCopies). A copy that can't leave its place throws, and stays as it was.
    private func clearPlace(_ pr: PRKey) async throws(RepoError) {
        if case .stays(let why) = await saved.setAside(pr, withInput: false) {
            throw .git(RepoError.prepareFailed + "the old copy is still there, \(why).")
        }
        heads[pr] = nil
        known[pr] = nil
    }

    // Run the file work on the blocking executor.
    private func files(_ work: @escaping @Sendable () throws(FileError) -> Void)
        async throws(RepoError)
    {
        do throws(FileError) {
            try await BlockingExecutor.run(work)
        } catch {
            throw .files(error)
        }
    }
}
