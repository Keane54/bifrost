// Held changes in the clone. A round can keep a change back for the user, so Bifrost commits only
// its paths on the round's head, checks that commit the way it checks a fix but with the held rule
// of CommitFileRule, and keeps it unpushed under its own HeldRef until the user applies it. When
// the PR head moves first, rebuild makes the change again on the new head, and it only counts as
// the same change when the patch the user saw comes out byte for byte (HeldPatch.same). An Apply
// can also give a change a new message, through rebuild or reword, which commit the same change
// again with it.
//
// The commit goes through the worktree's index, since that's where the session's files are, and
// the index goes back to the head after every plan, whatever happened, so the next plan and the
// round's own fix commit only ever hold their own paths. Every other command, the refs included,
// runs in the clone.
import BifrostFoundation
import Foundation
import OSLog

package struct HeldChanges: Sendable {
    private static let logger = Logger(bifrost: "reviews")

    private let git: RepoGit

    package init(git: RepoGit) { self.git = git }

    // A held commit of each plan on the head, in order, by the plan's owner. The worktree has to
    // be on the head, or the index would hold other commits' files, so nothing runs when it
    // isn't. A reset that fails leaves the index unknown, so every plan after it fails too.
    @concurrent package func snapshot(_ plans: [HeldPlan], head: CommitID, pr: PRKey) async
        -> [NodeID: Result<HeldChange, HeldFailure>]
    {
        var results: [NodeID: Result<HeldChange, HeldFailure>] = [:]
        guard !plans.isEmpty else { return results }
        let now = await git.run(.revParse("HEAD^{commit}"), in: .worktree(pr))
        var stuck: HeldFailure?
        if !now.succeeded {
            stuck = .git(now.gitReason)
        } else if CommitID(now.stdout.trimmed()) != head {
            stuck = .git("The worktree isn't on the head of the round.")
        }
        for plan in plans {
            if let stuck {
                results[plan.owner] = .failure(stuck)
                continue
            }
            let made: Result<CommitID, HeldFailure>
            do {
                made = .success(try await commit(plan, head: head, pr: pr))
            } catch {
                made = .failure(error)
            }
            let reset = await git.run(.resetIndex(head), in: .worktree(pr))
            guard reset.succeeded else {
                let failure = HeldFailure.git(reset.gitReason)
                stuck = failure
                results[plan.owner] = .failure(failure)
                continue
            }
            switch made {
            case .success(let commit):
                do {
                    results[plan.owner] = .success(try await keep(commit, plan, head: head, pr: pr))
                } catch {
                    results[plan.owner] = .failure(error)
                }
            case .failure(let failure):
                results[plan.owner] = .failure(failure)
            }
        }
        return results
    }

    // A commit made on the head elsewhere, a CI round's fix, kept as a held change of the plan:
    // checked with the held rule, with the stat of its diff and under its own ref, as snapshot
    // keeps a change it made.
    @concurrent package func hold(_ commit: CommitID, _ plan: HeldPlan, head: CommitID, pr: PRKey)
        async throws(HeldFailure) -> HeldChange
    {
        try await keep(commit, plan, head: head, pr: pr)
    }

    // Keep a commit that Bifrost made under its held ref, as it is, so git's clean-up leaves it
    // until a click or a later try. One that can't get its ref now is still in the clone for weeks,
    // so the caller goes on.
    @concurrent package func keep(_ commit: CommitID, pr: PRKey) async {
        do {
            try await mustRun(.updateRef(HeldRef(number: pr.number, commit: commit)), pr)
        } catch {
            Self.logger.error(
                "Bifrost couldn't add a ref for a commit of \(pr.text, privacy: .private).")
        }
    }

    // True when the clone has no such commit, or there's no clone at all. False while git can't
    // say.
    @concurrent package func isGone(_ commit: CommitID, pr: PRKey) async -> Bool {
        let asked = await git.run(.hasObject(commit), in: .clone(pr.repo))
        if asked.succeeded { return false }
        return asked.end == .exited(1) ? true : await hasNoClone(pr)
    }

    private func hasNoClone(_ pr: PRKey) async -> Bool {
        let folder = git.layout.clone(pr.repo).plainPath + "/.git"
        return await BlockingExecutor.run { RepoFolders.isAbsent(folder) }
    }

    // The held change made again on the head with git's merge, from its own base. It's the same
    // only when it touches the same paths and HeldPatch.same holds for the two patches, and only
    // then does a ref keep the new commit. A conflict, a patch too large to compare, a new copy of
    // the lines it goes on and a commit the held rule refuses are all out of date, since it's the
    // head that moved under the change.
    // message: the new commit's message, the held one's by default.
    @concurrent package func rebuild(
        _ held: HeldChange, onto head: CommitID, pr: PRKey, message: String? = nil
    ) async throws(HeldFailure) -> Rebuilt {
        let message = message ?? held.message
        let merged = await git.run(
            .mergeTree(base: held.base, ours: head, theirs: held.commit), in: .clone(pr.repo))
        if merged.end == .exited(1) { return .outOfDate }
        let tree = merged.stdout.split(separator: "\n").first.map { $0.trimmed() } ?? ""
        guard merged.succeeded, CommitID.isObjectID(tree) else {
            throw .git(merged.succeeded ? "git gave a bad tree." : merged.gitReason)
        }
        let made = try await commitTree(tree, on: head, message, pr)
        let before = try await changedPaths(held.base, held.commit, pr)
        let after = try await changedPaths(head, made, pr)
        guard before == after,
            let seen = try await comparable(held.base, held.commit, held.paths, pr),
            let rebuilt = try await comparable(head, made, held.paths, pr),
            HeldPatch.same(seen, rebuilt), try await !isCopied(held, on: head, pr)
        else { return .outOfDate }
        do {
            try await FixCommit.checkMade(
                made, head: head, paths: held.paths, pr: pr, git: git, kind: .held)
        } catch {
            if case .refused = error { return .outOfDate }
            throw HeldFailure(error)
        }
        try await mustRun(.updateRef(HeldRef(number: pr.number, commit: made)), pr)
        // The patch is the one the user saw, so its stat is too.
        return .same(
            HeldChange(
                owner: held.owner, commit: made, base: head, message: message,
                paths: held.paths, stat: held.stat))
    }

    // Whether the head has a new copy of the lines a hunk goes on (HeldPatch.isCopied), or a file
    // too large to tell. Only the files that changed since the base are read, and both commits
    // have those, as the change came out the same on the two.
    private func isCopied(_ held: HeldChange, on head: CommitID, _ pr: PRKey)
        async throws(HeldFailure) -> Bool
    {
        let moved = Set(try await changedPaths(held.base, head, pr))
        for path in held.paths where moved.contains(path) {
            guard let patch = try await comparable(held.base, held.commit, [path], pr),
                let before = try await file(path, in: held.base, pr),
                let after = try await file(path, in: head, pr)
            else { return true }
            if HeldPatch.isCopied(patch, before: before, after: after) { return true }
        }
        return false
    }

    // The bytes of a file of the commit, or nil when it's past git's output limit.
    private func file(_ path: String, in commit: CommitID, _ pr: PRKey)
        async throws(HeldFailure) -> Data?
    {
        let read = await git.run(.blob("\(commit.hex):\(path)"), in: .clone(pr.repo))
        if read.end == .overflow { return nil }
        guard read.succeeded, let bytes = read.stdoutBytes else {
            throw .git(read.gitReason)
        }
        return bytes
    }

    // The held change with a new message: a commit of the same tree on the same base, kept under
    // its own ref. Its patch and its stat stay the same.
    @concurrent package func reword(_ held: HeldChange, message: String, pr: PRKey)
        async throws(HeldFailure) -> HeldChange
    {
        let object = try await object(held.commit, pr)
        guard object.parents == [held.base] else { throw .git("git gave a bad commit.") }
        let made = try await commitTree(object.tree, on: held.base, message, pr)
        try await mustRun(.updateRef(HeldRef(number: pr.number, commit: made)), pr)
        return HeldChange(
            owner: held.owner, commit: made, base: held.base, message: message, paths: held.paths,
            stat: held.stat)
    }

    // Changes that each stand on the one before, as one commit on the head where the first one
    // stands, checked as any held one is. Nothing keeps a ref to it, as it either goes to GitHub
    // now or is made again.
    @concurrent package func join(
        _ changes: [HeldChange], on head: CommitID, message: String, pr: PRKey
    ) async throws(HeldFailure) -> HeldChange {
        guard let first = changes.first, let last = changes.last else {
            throw .refused(.unchanged)
        }
        var paths: [String] = []
        for path in changes.flatMap(\.paths) where !paths.contains(path) { paths.append(path) }
        let tree = try await object(last.commit, pr).tree
        let made = try await commitTree(tree, on: head, message, pr)
        do {
            try await FixCommit.checkMade(
                made, head: head, paths: paths, pr: pr, git: git, kind: .held)
        } catch {
            throw HeldFailure(error)
        }
        let stats = changes.map(\.stat)
        return HeldChange(
            owner: first.owner, commit: made, base: head, message: message, paths: paths,
            stat: DiffStat(
                files: paths.count, added: stats.map(\.added).reduce(0, +),
                removed: stats.map(\.removed).reduce(0, +)))
    }

    // True when the held change is still what the commit was, as it is after a rebuild on another
    // head. False when git can't tell.
    @concurrent package func isSame(_ seen: CommitID, as held: HeldChange, pr: PRKey) async
        -> Bool
    {
        if seen == held.commit { return true }
        guard let base = try? await object(seen, pr).parents.first,
            let before = try? await changedPaths(base, seen, pr),
            let after = try? await changedPaths(held.base, held.commit, pr), before == after,
            let old = try? await comparable(base, seen, held.paths, pr),
            let new = try? await comparable(held.base, held.commit, held.paths, pr)
        else { return false }
        return HeldPatch.same(old, new)
    }

    // The patch of the held change for the card, as git writes it, whatever its size, so only
    // one past git's output limit can't show. It's only missing when the commit is gone (find), and
    // not when git failed for another reason.
    @concurrent package func patch(_ held: HeldChange, pr: PRKey) async -> PatchRead {
        switch await diff(held.base, held.commit, held.paths, pr) {
        case .text(let text): .text(text)
        case .overflow: .overflow
        case .failed: await find(held.commit, pr: pr) == .gone ? .missing : .unread
        }
    }

    // The diff of the held change for a round's input, whatever its size, which the input cuts to
    // its own limit. nil when git can't hand it over.
    @concurrent package func diffText(_ held: HeldChange, pr: PRKey) async -> String? {
        guard case .text(let text) = await diff(held.base, held.commit, held.paths, pr) else {
            return nil
        }
        return text
    }

    // Whether the held commit's ref is still there and still points at it. The commit is only gone
    // when git lists the refs without it, or when there's no clone at all (Remove all clones).
    @concurrent package func find(_ commit: CommitID, pr: PRKey) async -> HeldFind {
        guard let refs = await refs(pr) else {
            return await hasNoClone(pr) ? .gone : .unread
        }
        let ref = HeldRef(number: pr.number, commit: commit)
        return refs.contains { $0.ref == ref && $0.object == commit.hex } ? .here : .gone
    }

    // Drop every held ref of the PR whose commit isn't kept.
    @concurrent package func prune(_ pr: PRKey, keeping: Set<CommitID>) async {
        await drop(pr) { !keeping.contains($0.commit) }
    }

    // Drop the held refs of just these commits of the PR, so a round that holds new changes at the
    // same time keeps its own.
    @concurrent package func drop(_ commits: Set<CommitID>, of pr: PRKey) async {
        guard !commits.isEmpty else { return }
        await drop(pr) { commits.contains($0.commit) }
    }

    // MARK: - The commit

    // The commit of the plan's paths from the worktree, with the head as its one parent.
    private func commit(_ plan: HeldPlan, head: CommitID, pr: PRKey) async throws(HeldFailure)
        -> CommitID
    {
        guard !plan.paths.isEmpty else { throw .refused(.unchanged) }
        let checked = await CommitFileCheck.prove(plan.paths, in: pr, git: git, kind: .held)
        if let refusal = checked.refusal { throw .refused(refusal) }
        // The proof of the one submodule check covers the add.
        let added = await git.run(.addHeld(plan.paths), in: .worktree(pr), proof: checked.proof)
        guard added.succeeded else { throw .git(added.gitReason) }
        let written = await git.run(.writeTree, in: .worktree(pr))
        let tree = written.stdout.trimmed()
        guard written.succeeded, CommitID.isObjectID(tree) else {
            throw .git(written.succeeded ? "git gave a bad tree." : written.gitReason)
        }
        return try await commitTree(tree, on: head, plan.message, pr)
    }

    // The made commit, checked with the held rule and kept under its ref, with the stat of its
    // raw diff. A diff git can't hand over at all has no stat, so Bifrost doesn't keep that
    // change, and no diff means nothing changed.
    private func keep(_ commit: CommitID, _ plan: HeldPlan, head: CommitID, pr: PRKey)
        async throws(HeldFailure) -> HeldChange
    {
        do {
            try await FixCommit.checkMade(
                commit, head: head, paths: plan.paths, pr: pr, git: git, kind: .held)
        } catch {
            throw HeldFailure(error)
        }
        let stat: DiffStat
        switch await diff(head, commit, plan.paths, pr) {
        case .text(let text):
            if text.isEmpty { throw .refused(.unchanged) }
            guard let read = HeldPatch.stat(text) else { throw .git("git gave a bad diff.") }
            stat = read
        case .overflow: throw .git("The held change is too large for Bifrost to read.")
        case .failed(let reason): throw .git(reason)
        }
        try await mustRun(.updateRef(HeldRef(number: pr.number, commit: commit)), pr)
        return HeldChange(
            owner: plan.owner, commit: commit, base: head, message: plan.message,
            paths: plan.paths, stat: stat)
    }

    private func object(_ commit: CommitID, _ pr: PRKey) async throws(HeldFailure) -> CommitObject {
        let read = await git.run(.catFile(commit.hex), in: .clone(pr.repo))
        guard read.succeeded, let object = CommitObject(read.stdout) else {
            throw .git(read.succeeded ? "git gave a bad commit." : read.gitReason)
        }
        return object
    }

    private func commitTree(_ tree: String, on head: CommitID, _ message: String, _ pr: PRKey)
        async throws(HeldFailure) -> CommitID
    {
        let made = await git.run(
            .commitTree(tree: tree, parents: [head], message: message), in: .clone(pr.repo))
        guard made.succeeded, let commit = CommitID(made.stdout.trimmed()) else {
            throw .git(made.gitReason)
        }
        return commit
    }

    // MARK: - The diffs

    private enum Diff {
        case text(String), overflow
        case failed(String)
    }

    // The diff of the paths between two commits, untrimmed, since HeldPatch needs its last
    // newline.
    private func diff(_ from: CommitID, _ to: CommitID, _ paths: [String], _ pr: PRKey) async
        -> Diff
    {
        let result = await git.run(.pathDiff(from, to, paths), in: .clone(pr.repo))
        if result.end == .overflow { return .overflow }
        guard result.succeeded else { return .failed(result.gitReason) }
        return .text(result.stdout)
    }

    // The diff for a rebuild's compare, or nil when git can't hand it over.
    private func comparable(_ from: CommitID, _ to: CommitID, _ paths: [String], _ pr: PRKey)
        async throws(HeldFailure) -> String?
    {
        switch await diff(from, to, paths, pr) {
        case .text(let text): return text
        case .overflow: return nil
        case .failed(let reason): throw .git(reason)
        }
    }

    private func changedPaths(_ from: CommitID, _ to: CommitID, _ pr: PRKey)
        async throws(HeldFailure) -> [String]
    {
        let result = await git.run(.changedPaths(from, to), in: .clone(pr.repo))
        guard result.succeeded else { throw .git(result.gitReason) }
        return result.stdout.split(separator: "\0").map(String.init)
    }

    // MARK: - The refs

    // Each held ref of the PR with the object it points at, or nil when git can't list them. The
    // ref comes from the name, so a ref that moved off the commit its name gives is never taken
    // for one that points there.
    private func refs(_ pr: PRKey) async -> [(ref: HeldRef, object: String)]? {
        let listed = await git.run(.heldRefs(number: pr.number), in: .clone(pr.repo))
        guard listed.succeeded else { return nil }
        let prefix = HeldRef.prefix(pr.number)
        return listed.stdout.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2, fields[1].hasPrefix(prefix),
                let commit = CommitID(String(fields[1].dropFirst(prefix.count)))
            else { return nil }
            return (HeldRef(number: pr.number, commit: commit), String(fields[0]))
        }
    }

    // Delete each held ref of the PR that picked chooses. deleteRef names the commit, so git only
    // deletes a ref that still points at it, and a ref that moved stays. The copy was at a CI fix
    // for a moment, so the commit counts as Bifrost's own from here on. Else a fix that you
    // dismissed would be saved with the copy as a commit that somebody left behind.
    private func drop(_ pr: PRKey, where picked: (HeldRef) -> Bool) async {
        guard let refs = await refs(pr) else {
            Self.logger.error(
                "Bifrost couldn't list the held changes of \(pr.text, privacy: .private).")
            return
        }
        for ref in refs.map(\.ref) where picked(ref) {
            _ = await git.run(.place(number: pr.number, ref.commit), in: .clone(pr.repo))
            let result = await git.run(.deleteRef(ref), in: .clone(pr.repo))
            if !result.succeeded {
                Self.logger.error(
                    """
                    Bifrost couldn't drop a held change of \(pr.text, privacy: .private). \
                    \(result.gitReason, privacy: .private)
                    """)
            }
        }
    }

    private func mustRun(_ command: GitCommand, _ pr: PRKey) async throws(HeldFailure) {
        let result = await git.run(command, in: .clone(pr.repo))
        guard result.succeeded else { throw .git(result.gitReason) }
    }
}

extension OutgoingCheck {
    // What the check finds in the message of a held change or in the lines it adds.
    func hit(_ change: HeldChange, of pr: PRKey, in repos: RepoStore) async -> Hit? {
        await hit(
            change.commit, from: change.base, paths: change.paths, message: change.message, of: pr,
            in: repos)
    }

    // The same for a commit on the base.
    func hit(
        _ commit: CommitID, from base: CommitID, paths: [String], message: String, of pr: PRKey,
        in repos: RepoStore
    ) async -> Hit? {
        if let hit = hit(message) { return hit }
        let patch = try? await repos.git.diff(pr.repo, from: base, to: commit, paths: paths)
        return hit(read: patch)
    }
}
