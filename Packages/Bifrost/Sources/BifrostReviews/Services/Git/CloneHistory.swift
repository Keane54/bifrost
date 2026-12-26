// What a round and the review window read from the history in a clone: the commits of a PR after a
// fetch, their merge bases and the diff between two of them. It only needs git.
import BifrostFoundation
import Foundation

// The commits of a PR after its fetch: the head, the tip of the base branch, and their merge
// bases. The full diff of the PR starts at the first one.
package struct FetchedPR: Sendable, Equatable {
    package var head: CommitID
    package var base: CommitID
    package var mergeBase: CommitID
    package var mergeBases: [CommitID]

    init(head: CommitID, base: CommitID, mergeBase: CommitID, mergeBases: [CommitID]) {
        self.head = head
        self.base = base
        self.mergeBase = mergeBase
        self.mergeBases = mergeBases
    }
}

extension RepoGit {
    // Fetch the head of the PR (refs/pull/<n>/head) and its base branch into refs of Bifrost,
    // then read their commits and their merge base.
    package func fetchPR(_ pr: PRKey, base: BranchName) async throws(RepoError) -> FetchedPR {
        try await fetchPR(
            pr, base: base, head: "refs/bifrost/pr/\(pr.number)",
            tip: "refs/bifrost/base/\(pr.number)")
    }

    // The same into the given refs. Two fetches at once can't write the same one.
    private func fetchPR(_ pr: PRKey, base: BranchName, head: String, tip: String)
        async throws(RepoError) -> FetchedPR
    {
        try await mustRun(.fetch(refspec: "+refs/pull/\(pr.number)/head:\(head)"), pr.repo)
        try await mustRun(.fetch(refspec: "+refs/heads/\(base.text):\(tip)"), pr.repo)
        let headCommit = try await commit(head + "^{commit}", pr.repo)
        let tipCommit = try await commit(tip + "^{commit}", pr.repo)
        let (first, all) = try await mergeBases(pr.repo, headCommit, tipCommit)
        return FetchedPR(head: headCommit, base: tipCommit, mergeBase: first, mergeBases: all)
    }

    // The merge base of two commits of the clone.
    package func mergeBase(_ repo: RepoName, _ first: CommitID, _ second: CommitID)
        async throws(RepoError) -> CommitID
    {
        try await mergeBases(repo, first, second).first
    }

    // The merge base that git gives when it's asked for one, and all of them.
    private func mergeBases(_ repo: RepoName, _ first: CommitID, _ second: CommitID)
        async throws(RepoError) -> (first: CommitID, all: [CommitID])
    {
        let found = await run(.mergeBase(first, second), in: .clone(repo))
        let all = found.stdout.split(whereSeparator: \.isNewline).compactMap {
            CommitID(String($0).trimmed())
        }
        guard found.succeeded, let best = all.first else {
            throw .git(RepoError.prepareFailed + found.gitReason)
        }
        return (best, all)
    }

    // Whether the commit is an ancestor of the head, or the head itself. nil when git can't tell,
    // as for a commit that it can't find.
    package func isAncestor(_ commit: CommitID, of head: CommitID, in repo: RepoName) async
        -> Bool?
    {
        let result = await run(.isAncestor(commit, of: head), in: .clone(repo))
        if result.succeeded { return true }
        return result.end == .exited(1) ? false : nil
    }

    // The target of the PR as it is now, for an approval whose comparison had the tip before
    // (Submitter), or nil when git can't tell. It fetches into refs of its own, as a round of the
    // same PR can fetch at that moment.
    package func target(_ now: PRNow, since tip: CommitID?) async -> TargetNow? {
        guard let branch = BranchName(now.target),
            (try? await fetchPR(
                now.key, base: branch, head: "refs/bifrost/approval/\(now.key.number)/head",
                tip: "refs/bifrost/approval/\(now.key.number)/target")) != nil,
            let bases = try? await CloneReader(git: self, repo: now.key.repo).fullBases(now)
        else { return nil }
        guard let tip else { return TargetNow(bases: bases, isOnTop: nil) }
        let isOnTop = await isAncestor(tip, of: now.tip, in: now.key.repo)
        return TargetNow(bases: bases, isOnTop: isOnTop)
    }

    // The text of the diff between the two commits in the clone, or nil when it is longer than
    // the output limit of git.
    package func diff(_ repo: RepoName, from: CommitID, to: CommitID) async throws(RepoError)
        -> String?
    {
        let result = await run(.diff(from, to), in: .clone(repo))
        if result.end == .overflow { return nil }
        guard result.succeeded else { throw .git(RepoError.prepareFailed + result.gitReason) }
        return result.stdout
    }

    // The text of the diff between the two commits in the clone, only for the paths, or nil when
    // it is longer than the output limit of git.
    package func diff(_ repo: RepoName, from: CommitID, to: CommitID, paths: [String])
        async throws(RepoError) -> String?
    {
        let result = await run(.pathDiff(from, to, paths), in: .clone(repo))
        if result.end == .overflow { return nil }
        guard result.succeeded else { throw .git(RepoError.prepareFailed + result.gitReason) }
        return result.stdout
    }

    // The commit of the revision in the clone.
    private func commit(_ revision: String, _ repo: RepoName) async throws(RepoError) -> CommitID {
        let result = await run(.revParse(revision), in: .clone(repo))
        guard result.succeeded, let commit = CommitID(result.stdout.trimmed()) else {
            throw .git(RepoError.prepareFailed + result.gitReason)
        }
        return commit
    }

    // Run the command in the clone of the repository. A failure throws its reason.
    func mustRun(_ command: GitCommand, _ repo: RepoName) async throws(RepoError) {
        let result = await run(command, in: .clone(repo))
        guard result.succeeded else { throw .git(RepoError.prepareFailed + result.gitReason) }
    }
}
