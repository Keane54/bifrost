// "Since your review" (docs/behaviour/review-diff.md). The rule comes from a trial on real and
// random histories, and it's kept exactly as it was measured there, as a mistake here hides code
// from the person who reviews it. Git does the work: its merge puts the reviewed version on the new
// base, and what differs from that is what the author did. Whatever can't be told is shown whole.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

extension CloneReader {
    private static let logger = Logger(bifrost: "reviews")

    // MARK: - The rule

    // The first step that fits answers. An error of git's is an answer too: everything's shown.
    func sinceAnswer(_ seen: ReviewedVersion, _ pr: PRNow, _ bases: FullBases) async throws
        -> SinceAnswer
    {
        guard try await has(seen.commit, pr.key) else { return SinceAnswer(step: 1) }
        let nothingPushed = pr.head == seen.commit
        // Nothing was pushed, and that's true whatever became of the base.
        let unclear = SinceAnswer(
            step: 2, from: pr.head.hex,
            target: TargetNote(renamed: isRenamed(seen, pr), diff: .unknown))
        if pr.merged == .unknown { return nothingPushed ? unclear : SinceAnswer(step: 3) }
        do {
            return try await sinceCompared(seen, pr, bases)
        } catch let error as RepoError {
            Self.logger.error("\(error.message, privacy: .private)")
            return nothingPushed ? unclear : SinceAnswer(step: 5)
        }
    }

    private func isRenamed(_ seen: ReviewedVersion, _ pr: PRNow) -> Bool {
        seen.base.map { $0.branch != pr.target } ?? false
    }

    private func sinceCompared(_ seen: ReviewedVersion, _ pr: PRNow, _ bases: FullBases)
        async throws -> SinceAnswer
    {
        let (was, now) = (seen.base?.mergeBases ?? [], bases.base.mergeBases)
        let nothingPushed = pr.head == seen.commit
        if now == [pr.head], !nothingPushed {
            // It's in its target already, so either there's nothing left in it or it was merged in
            // a way nobody can tell.
            return SinceAnswer(step: 3, from: pr.merged == .no ? pr.head.hex : nil)
        }
        // True when nothing came in from the target, so the two heads compare as they are.
        var direct = !was.isEmpty && !now.isEmpty
        if direct { direct = try await areAll(now, in: seen.commit) }
        if direct { direct = try await areAll(was, in: pr.head) }
        let target = try await targetNote(seen, pr, was, now, direct: direct)
        if nothingPushed { return SinceAnswer(step: 2, from: pr.head.hex, target: target) }
        if direct {
            let files = try await paths(from: seen.commit.hex, to: pr.head.hex)
            return SinceAnswer(step: 4, from: seen.commit.hex, files: files, target: target)
        }
        guard was.count == 1, now.count == 1 else { return SinceAnswer(step: 5, target: target) }
        return try await replayed(seen, pr, from: was[0], onto: now[0], target)
    }

    // Step 6: the reviewed version on the new base, against the head.
    private func replayed(
        _ seen: ReviewedVersion, _ pr: PRNow, from was: CommitID, onto now: CommitID,
        _ target: TargetNote?
    ) async throws -> SinceAnswer {
        let head = pr.head.hex
        let first = try await replay(seen.commit, from: was, onto: now)
        var answer = SinceAnswer(step: 6, from: first.tree, target: target)
        answer.notSeparated = first.conflicts
        answer.files = try await paths(from: first.tree, to: head).subtracting(first.conflicts)
        if answer.files.isEmpty, answer.notSeparated.isEmpty { return answer }
        // The reviewed commit may stand on a parent's work that the new base hasn't got. The replay
        // left that out, so it looks new.
        let stood = try await mergeBases(seen.commit, now)
        if stood == [was] { return answer }
        guard stood.count == 1 else { return SinceAnswer(step: 5, target: target) }
        // Only a file the parent touched is in doubt, and not when the new base has all of that.
        var doubt = try await paths(from: stood[0].hex, to: was.hex)
            .intersection(answer.files.union(answer.notSeparated))
        if doubt.isEmpty { return answer }
        let parent = try await replay(was, from: stood[0], onto: now)
        let lacks = try await paths(from: parent.tree, to: now.hex)
        doubt.formIntersection(lacks.union(parent.conflicts))
        if doubt.isEmpty { return answer }
        // The whole reviewed version, the parent's part included.
        let whole = try await replay(seen.commit, from: stood[0], onto: now)
        let both = try await paths(from: first.tree, to: whole.tree).union(whole.conflicts)
        let left = try await paths(from: whole.tree, to: head).union(whole.conflicts)
        // A file that's the same there as in the head came along, and nobody changed it. The rest
        // may hold the work of both.
        let cameAlong = try await paths(from: now.hex, to: head)
            .intersection(doubt.subtracting(left))
        let mixed = doubt.subtracting(cameAlong).intersection(both)
        answer.files.subtract(cameAlong.union(mixed))
        answer.notSeparated = answer.notSeparated.subtracting(cameAlong).union(mixed)
        if !cameAlong.isEmpty {
            answer.target = TargetNote(
                renamed: isRenamed(seen, pr), diff: .changed, files: cameAlong)
        }
        return answer
    }

    // It goes by the whole set of merge bases and not by the one git names first. A push can bring
    // in more of the old target's work under a new one, so with a push the diff is never "same".
    private func targetNote(
        _ seen: ReviewedVersion, _ pr: PRNow, _ was: [CommitID], _ now: [CommitID], direct: Bool
    ) async throws -> TargetNote? {
        let renamed = isRenamed(seen, pr)
        let nothingPushed = pr.head == seen.commit
        let unknown = TargetNote(renamed: renamed, diff: .unknown)
        var named: TargetNote?
        if renamed {
            named = TargetNote(renamed: true, diff: nothingPushed ? .same : .notCompared)
        }
        if Set(was) == Set(now) { return named }
        guard nothingPushed || direct else {
            return now.count == 1 && !was.isEmpty ? named : unknown
        }
        guard was.count == 1, now.count == 1 else { return unknown }
        let then = try await paths(from: was[0].hex, to: seen.commit.hex)
        let own = try await paths(from: now[0].hex, to: pr.head.hex).union(then)
        let files = try await paths(from: was[0].hex, to: now[0].hex).intersection(own)
        return files.isEmpty ? named : TargetNote(renamed: renamed, diff: .changed, files: files)
    }

    // MARK: - What it asks git

    // The clone keeps the commits of your reviews (SeenCommits). One that's missing comes from
    // GitHub by its ID, and false means that GitHub hasn't got it either. When GitHub can't be
    // reached that's an error, as trying again can help.
    func has(_ commit: CommitID, _ pr: PRKey) async throws -> Bool {
        if try await isHere(commit) { return true }
        let ref = SeenRef(number: pr.number, commit: commit)
        let fetch = GitCommand.fetch(refspec: "\(commit.hex):\(ref.name)")
        let fetched = await git.run(fetch, in: .clone(repo))
        // The words of the server, or of git when an old server doesn't take an ID.
        let refusals = ["not our ref", "unadvertised object"]
        if case .exited = fetched.end, refusals.contains(where: fetched.stderr.contains) {
            return false
        }
        _ = try Self.checked(fetched)
        return true
    }

    func areAll(_ commits: [CommitID], in descendant: CommitID) async throws -> Bool {
        for commit in commits {
            let result = await git.run(.isAncestor(commit, of: descendant), in: .clone(repo))
            if result.end == .exited(1) { return false }
            _ = try Self.checked(result)
        }
        return true
    }

    // Every path that differs. A move is one path that's gone and one that's new.
    private func paths(from: String, to: String) async throws -> Set<String> {
        Set(try await entries(from: from, to: to).keys)
    }

    private func entries(from: String, to: String) async throws -> [String: RawEntry] {
        if from == to { return [:] }
        let listed = try await mustRun(.fileList(from: from, to: to, renames: false))
        return Dictionary(uniqueKeysWithValues: try Self.entries(listed).map { ($0.path, $0) })
    }

    // What the commit did since the old base, on the new one, as a tree of git's.
    private func replay(_ commit: CommitID, from old: CommitID, onto new: CommitID) async throws
        -> (tree: String, conflicts: Set<String>)
    {
        let result = await git.run(.replay(commit, from: old, onto: new), in: .clone(repo))
        // 1 is a merge with conflicts, and the tree and the files are there all the same.
        if result.end != .exited(1) { _ = try Self.checked(result) }
        let fields = result.stdout.nulFields
        guard let tree = fields.first, CommitID.isObjectID(tree) else { throw Self.unreadable }
        return (tree, Set(fields.dropFirst()))
    }

    // MARK: - The comparison

    // The answer as the window shows it. all is the comparison of the whole pull request, which is
    // also the answer when nothing else can be told.
    func since(_ seen: ReviewedVersion, _ pr: PRNow, _ all: Comparison) async throws -> Comparison {
        var made = try await comparison(
            try await sinceAnswer(seen, pr, all.bases), seen, pr, all)
        if made.says == .versionGone {
            made.commits = NewCommits()
        } else if made.scope == .sinceReview {
            made.commits = try await newCommits(since: seen.commit, all.bases)
        }
        return made
    }

    private func newCommits(since seen: CommitID, _ bases: FullBases) async throws -> NewCommits? {
        if seen == bases.head { return nil }
        let isReplaced = try await !areAll([seen], in: bases.head)
        let read = await git.run(
            .newCommits(since: seen, to: bases.head, target: bases.tip), in: .clone(repo))
        if read.end == .cancelled { throw CancellationError() }
        // Git puts a line of its own before each one, and a title is never more than one line.
        let lines = read.stdout.utf8.split(separator: UInt8(ascii: "\n"))
            .map { String(decoding: $0, as: UTF8.self) }
        let isRead = read.succeeded && lines.count.isMultiple(of: 2) && lines.count < 2000
        let commits = isRead ? stride(from: 1, to: lines.count, by: 2).map { lines[$0] } : []
        let list = commits.compactMap(Self.commit)
        // The branch went back to one from before your review, or to what's in its target.
        if isRead, commits.isEmpty, !isReplaced { return nil }
        return NewCommits(
            list.count == commits.count ? list.reversed() : [], from: seen, to: bases.head,
            isReplaced: isReplaced)
    }

    // The hash, the parents, the time, the author and the title.
    private static func commit(_ line: String) -> NewCommit? {
        let fields = line.split(separator: "\0", maxSplits: 4, omittingEmptySubsequences: false)
            .map(String.init)
        guard fields.count == 5, let id = CommitID(fields[0]) else { return nil }
        let parents = fields[1].split(separator: " ").compactMap { CommitID(String($0)) }
        // The first commit of a history has nothing before it, which to git is the empty tree.
        guard let parent = parents.first ?? CommitID("4b825dc642cb6eb9a060e54bf8d69288fbee4904")
        else { return nil }
        return NewCommit(
            id: id, parent: parent, isMerge: parents.count > 1,
            title: withoutHiddenCharacters(fields[4]), author: withoutHiddenCharacters(fields[3]),
            at: TimeInterval(fields[2]).map(Date.init(timeIntervalSince1970:)))
    }

    // How much one commit changes. Git fetches the files it needs for that.
    @concurrent package func size(of commit: NewCommit) async throws -> DiffStat {
        let read = try await mustRun(.lineCounts(from: commit.parent, to: commit.id))
        var stat = DiffStat(files: 0, added: 0, removed: 0)
        for line in read.stdout.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            stat.files += 1
            // A binary file has a dash for both.
            if fields.count > 1, let added = Int(fields[0]), let removed = Int(fields[1]) {
                stat.added += added
                stat.removed += removed
            }
        }
        return stat
    }

    func comparison(
        _ answer: SinceAnswer, _ seen: ReviewedVersion, _ pr: PRNow, _ all: Comparison
    ) async throws -> Comparison {
        Self.logger.info("Compared with your last review: step \(answer.step, privacy: .public).")
        let says = Self.says(answer, pr, all.bases)
        let target = try await targetChange(answer, seen, all.bases)
        guard let from = answer.from else {
            return Comparison(
                scope: .all, bases: all.bases, files: all.files, says: says, target: target,
                from: all.from, shown: all.shown, unread: all.unread)
        }
        var (files, shown) = try await states(answer, from: from, seen, pr, all)
        files.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        return Comparison(
            scope: .sinceReview, bases: all.bases, files: files, says: says, target: target,
            from: from, shown: shown, unread: all.unread)
    }

    // The comparison as one text for an agent: what changed since the review, and then the full
    // diff of each file that's shown whole. nil when it's too long, or when git left out a file,
    // so nobody takes a short text for all there is.
    func text(of comparison: Comparison) async throws -> String? {
        guard let base = comparison.bases.base.mergeBases.first else { throw Self.unreadable }
        let head = comparison.bases.head.hex
        let whole = comparison.files.filter { file in
            if case .fullDiff = file.state { true } else { false }
        }
        guard let since = try await text(from: comparison.from, to: head) else { return nil }
        guard let rest = try await text(from: base.hex, to: head, only: Set(whole.map(\.path)))
        else { return nil }
        return since + rest
    }

    // Git's own patch of all that differs, or of some of the files.
    private func text(from: String, to: String, only paths: Set<String>? = nil) async throws
        -> String?
    {
        if paths?.isEmpty == true { return "" }
        let listed = try await mustRun(.fileList(from: from, to: to, renames: true))
        var entries = try Self.entries(listed)
        if let paths {
            entries.removeAll { !paths.contains($0.path) }
            guard entries.count == paths.count else { return nil }
        }
        if entries.isEmpty { return "" }
        var text = ""
        for part in paths == nil
            ? [entries[...]] : Self.parts(entries, path: { $0.path + ($0.oldPath ?? "") })
        {
            // Both paths of a move, or git shows it as a new file.
            let asked = part.flatMap { [$0.path, $0.oldPath].compactMap(\.self) }
            let result = await git.run(
                .patch(from: from, to: to, paths == nil ? [] : asked, renames: true),
                in: .clone(repo))
            if result.end == .overflow { return nil }
            let patch = try Self.checked(result).stdout
            guard ComparedFile.join(part, patch, skipsOthers: paths != nil) != nil else {
                return nil
            }
            text += patch
        }
        return text
    }

    private static func says(_ answer: SinceAnswer, _ pr: PRNow, _ bases: FullBases)
        -> ComparisonSays
    {
        // With nothing left to merge, it doesn't matter whether something was pushed.
        if answer.step != 1, pr.merged == .no, bases.base.mergeBases == [pr.head] { return .empty }
        return switch answer.step {
        case 1: .versionGone
        case 2: answer.target == nil ? .noChanges : .noNewCommits
        case 4: .since
        case 6: .sinceWithoutTarget
        default: .couldntCompare
        }
    }

    private func targetChange(_ answer: SinceAnswer, _ seen: ReviewedVersion, _ bases: FullBases)
        async throws -> TargetChange
    {
        guard let note = answer.target else { return answer.from == nil ? .unknown : .same }
        if note.renamed, let old = seen.base?.branch {
            return .renamed(from: old, sameDiff: note.diff == .same)
        }
        // A target that took a part of the pull request changes the diff too, and nobody rewrote
        // that one. It's only rewritten when the old base isn't in it any more.
        guard note.diff == .changed, let was = seen.base?.mergeBases else { return .unknown }
        return try await areAll(was, in: bases.tip) ? .unknown : .rewritten
    }

    // Every file that's in the pull request now, or was at your review, with its one state, and
    // what's drawn of each.
    private func states(
        _ answer: SinceAnswer, from: String, _ seen: ReviewedVersion, _ pr: PRNow, _ all: Comparison
    ) async throws -> (files: [ChangedFile], shown: [String: ComparedFile]) {
        let head = pr.head.hex
        let single = try await entries(from: from, to: head)
        var since: [String: ComparedFile] = [:]
        if !single.isEmpty {
            for file in try await compared(from: from, to: head) { since[file.path] = file }
        }
        // Without its base a merged pull request looks as if it had nothing in it any more.
        let was = pr.merged == .unknown ? nil : seen.base?.mergeBases.first
        var reviewed: [String: RawEntry] = [:]
        if let was { reviewed = try await entries(from: was.hex, to: seen.commit.hex) }
        var byTarget = answer.target?.files ?? []
        if answer.target?.diff == .unknown, was != nil, let now = all.bases.base.mergeBases.first {
            // With several merge bases the rule can't say which files the target changed, but each
            // can still be held against itself.
            let entries = try await entries(from: now.hex, to: head)
            byTarget = Set(entries.filter { reviewed[$0.key] != $0.value }.keys)
        }

        var shown: [String: ComparedFile] = [:]
        var files: [ChangedFile] = []
        // The files whose own changes are drawn, and that may lack an entry in since.
        var changed: [String] = []
        for var file in all.files {
            let paths = [file.path, file.oldPath ?? file.path]
            if paths.contains(where: answer.notSeparated.contains) {
                file.state = .fullDiff(.notSeparated)
                shown[file.path] = all.shown[file.path]
            } else if paths.contains(where: byTarget.contains) {
                // Also when the author changed it as well, as the whole diff has both.
                file.state = .fullDiff(.targetChanged)
                shown[file.path] = all.shown[file.path]
            } else if answer.files.contains(file.path) {
                file.state = .changed
                shown[file.path] = since[file.path]
                changed.append(file.path)
            } else if was != nil, reviewed[file.path] == nil {
                // It wasn't in the pull request at your review, so you can't have seen it.
                file.state = .fullDiff(.targetChanged)
                shown[file.path] = all.shown[file.path]
            } else {
                file.state = .unchanged
            }
            files.append(file)
        }

        // The rest isn't in the list of the pull request: a file that has left it, or the old path
        // of one that moved.
        var movedFrom: [String: ChangedFile] = [:]
        for file in all.files { if let old = file.oldPath { movedFrom[old] = file } }
        let others = answer.files.union(answer.notSeparated).union(byTarget).union(reviewed.keys)
            .subtracting(files.map(\.path))
        for path in others.intersection(answer.files) { shown[path] = since[path] }
        // The entry of a file that moved says where it came from.
        let said = Set(shown.values.compactMap(\.oldPath))
        let versions = try await versions(others.sorted(), in: pr.head)
        for path in others.subtracting(said) {
            let own = answer.files.contains(path)
            let moved = movedFrom[path]
            let version = versions[path]
            // git makes up a name for a file that a folder has replaced. Nobody has that file.
            let real = own || version != nil || byTarget.contains(path) || reviewed[path] != nil
            if !real || moved != nil && !own { continue }
            if own { changed.append(path) }
            files.append(
                ChangedFile(
                    path: path, oldPath: shown[path]?.oldPath, old: moved?.old ?? version?.id,
                    new: version?.id, oldMode: moved?.oldMode ?? version?.mode.rawValue,
                    newMode: version?.mode.rawValue,
                    kind: version?.mode == .submodule ? .submodule : .text,
                    state: moved == nil ? .noLongerChanged : .changed,
                    generated: GeneratedFile.reason(path, marked: nil)))
        }
        for path in changed where shown[path] == nil {
            guard let entry = single[path] else { throw Self.unreadable }
            shown[path] = try await compared([entry], from: from, to: head).first
        }
        for index in files.indices {
            let drawn = shown[files[index].path]
            files[index].shownMode = ModeChange.between(drawn?.oldMode, drawn?.newMode)
            files[index].shownOldPath = drawn?.oldPath
            if files[index].state == .noLongerChanged, let kind = drawn?.kind {
                files[index].kind = kind
            }
        }
        return (files, shown)
    }
}
