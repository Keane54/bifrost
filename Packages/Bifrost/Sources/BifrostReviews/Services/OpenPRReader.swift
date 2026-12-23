// What the review window reads of the one pull request you have open (docs/behaviour/
// review-window.md, "What's read"): how it is on GitHub, what's been said, and its commits, which
// come into Bifrost's own clone for the comparison. It only reads. Nothing here writes to GitHub.
import BifrostFoundation
import Foundation
import OSLog

// The pull request as GitHub has it now.
package struct PRHead: Sendable, Equatable {
    package var read: HeadRead
    package var merged: PRNow.Merged
    // nil: GitHub didn't say, or said something Bifrost doesn't know.
    package var status: MergeStatus?
    package var decision: ReviewDecision?
    // The branch is behind and you may update it, and whether the target has a merge queue. nil:
    // GitHub didn't say.
    package var canUpdate: Bool?
    package var hasQueue: Bool?
    // GitHub gave an error next to the answer, so what's missing in it isn't known to be missing.
    package var isPart: Bool

    package init(
        read: HeadRead, merged: PRNow.Merged = .no, status: MergeStatus? = nil,
        decision: ReviewDecision? = nil, canUpdate: Bool? = nil, hasQueue: Bool? = nil,
        isPart: Bool = false
    ) {
        self.read = read
        self.merged = merged
        self.status = status
        self.decision = decision
        self.canUpdate = canUpdate
        self.hasQueue = hasQueue
        self.isPart = isPart
    }

    struct Answer {
        var head: PRHead
        var faults: [WireFault]
        // The type of each error next to the data, in GitHub's words. Not the ones about whether a
        // check is required, as those are one of the faults.
        var errors: [String]
    }

    // The answer has the fields of the head read, so that one reads it, and a few more. GitHub
    // gives null for the checks both when there are none and when it couldn't get them, and only
    // the error next to it tells those apart.
    static func decode(_ data: Data) -> Result<Answer, GitHubError> {
        HeadAnswer.decode(data).map { answer in
            var read = answer.read
            let whole = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object
            let all = whole?["errors"]?.array ?? []
            // Those only take away from the second list of checks, and all the rest is still there.
            let others = all.filter { !isAboutRequired($0) }
            let faults = answer.faults + (others.count < all.count ? [.isRequired] : [])
            let isPart = !others.isEmpty
            if isPart, read.checks.rollup == .absent { read.checks.rollup = .unread }
            let errors = others.map { $0.object?["type"]?.string ?? "no type" }
            let pull = whole?["data"]?.object?["repository"]?.object?["pullRequest"]?.object
            func flag(_ name: String) -> Bool? {
                if case .bool(let value)? = pull?[name] { value } else { nil }
            }
            let commit = pull?["mergeCommit"]?.object
            let parent = commit?["parents"]?.object?["nodes"]?.array?.first?.object?["oid"]
            let head = PRHead(
                read: read,
                merged: merged(
                    read, commit: commit?["oid"]?.string.flatMap(CommitID.init),
                    parent: parent?.string.flatMap(CommitID.init)),
                status: pull?["mergeStateStatus"]?.string.flatMap(MergeStatus.init),
                decision: pull?["reviewDecision"]?.string.flatMap(ReviewDecision.init),
                canUpdate: flag("viewerCanUpdateBranch"), hasQueue: flag("isMergeQueueEnabled"),
                isPart: isPart)
            return Answer(head: head, faults: faults, errors: errors)
        }
    }

    // GitHub names the field an error is about by its place in the query.
    private static func isAboutRequired(_ error: JSONValue) -> Bool {
        let path = error.object?["path"]?.array ?? []
        return path.prefix(3).map(\.string) == ["repository", "pullRequest", "required"]
    }

    // With the head itself as the merge commit, its parent is part of the pull request and says
    // nothing about the target.
    private static func merged(
        _ read: HeadRead, commit: CommitID?, parent: CommitID?
    ) -> PRNow.Merged {
        guard read.state == .merged else { return .no }
        guard let commit, let parent, commit != read.head else { return .unknown }
        return .into(parent)
    }
}

@MainActor
package struct OpenPRReader {
    package static let headName = "openPR"

    private static let logger = Logger(bifrost: "reviews")

    static let headText = HeadQueries.text(
        "OpenPR",
        and: "mergeStateStatus reviewDecision viewerCanUpdateBranch isMergeQueueEnabled "
            + "mergeCommit { oid parents(first: 1) { nodes { oid } } } " + required)

    // The checks a second time, with whether each has to pass. GitHub gives that field no null, so
    // an error in it takes the whole check with it, and this way that's never one of the real list.
    private static let required = """
        required: commits(last: 1) {
          nodes {
            commit {
              statusCheckRollup {
                contexts(first: \(PollQuery.mineChecksLimit)) {
                  nodes {
                    __typename
                    ... on CheckRun { databaseId isRequired(pullRequestNumber: $number) }
                    ... on StatusContext { context isRequired(pullRequestNumber: $number) }
                  }
                }
              }
            }
          }
        }
        """

    let github: GitHubClient
    let repos: RepoStore
    let files: ReviewFiles

    package init(github: GitHubClient, repos: RepoStore, files: ReviewFiles) {
        self.github = github
        self.repos = repos
        self.files = files
    }

    package func head(_ pr: PRKey) async throws(GitHubError) -> PRHead {
        let query = GitHubQuery(
            name: Self.headName, text: Self.headText,
            variables: HeadQueries.query(pr).variables)
        let answer = try PRHead.decode(await github.read(query)).get()
        // The type is one of GitHub's fixed words. Its text can name the repository.
        for type in answer.errors {
            Self.logger.error("GitHub gave an error to openPR: \(type, privacy: .public)")
        }
        github.logFaults(answer.faults, read: Self.headName)
        return answer.head
    }

    // The description, every conversation and every review.
    package func talk(_ pr: PRKey) async throws(GitHubError) -> FullPR {
        try await RequestQueries.full(pr, client: github)
    }

    // True when Bifrost has a clone of its repository.
    package func hasCopy(_ pr: PRKey) async -> Bool { await repos.hasClone(pr.repo) }

    // Asks first, as a clone that's there would otherwise wait for one of another repository.
    package func copy(_ pr: PRKey) async throws {
        if await !hasCopy(pr) { try await repos.ensureClone(pr.repo) }
    }

    // The clone can have been removed since, so it's looked at here too.
    package func now(_ pr: PRKey, _ head: PRHead) async throws -> PRNow {
        try await copy(pr)
        return try await reader(pr).now(pr, head)
    }

    // Against your last review when that's what's asked, so it takes what's saved right now.
    package func compare(_ now: PRNow, _ scope: ReviewScope) async throws -> Comparison {
        try await reader(now.key).compare(now, scope, saved: files[now.key])
    }

    package func reader(_ pr: PRKey) -> CloneReader { CloneReader(git: repos.git, repo: pr.repo) }
}

extension CloneReader {
    // The pull request with its commits in the clone. The head is exactly the one GitHub named, so
    // a push in the meantime can't slip in under the old one's name. The refs are the window's own,
    // so it never gets in the way of a round that fetches the same pull request.
    @concurrent func now(_ pr: PRKey, _ head: PRHead) async throws -> PRNow {
        let commit = head.read.head
        if try await !isHere(commit) {
            let ref = "refs/bifrost/window/\(pr.number)"
            let fetched = await git.run(
                .fetch(refspec: "+refs/pull/\(pr.number)/head:\(ref)"), in: .clone(repo))
            if fetched.end == .cancelled { throw CancellationError() }
            // By its ID when that didn't bring it, as the ref can be a moment behind.
            guard try await has(commit, pr) else {
                throw RepoError.git("GitHub doesn\u{2019}t have commit \(commit.short) any more.")
            }
        }
        func made(_ tip: CommitID, _ merged: PRNow.Merged) -> PRNow {
            PRNow(key: pr, head: commit, target: head.read.baseRef, tip: tip, merged: merged)
        }
        if case .into(let parent) = head.merged {
            if try await has(parent, pr) { return made(parent, .into(parent)) }
            return made(try await tip(pr, head.read), .unknown)
        }
        return made(try await tip(pr, head.read), head.merged)
    }

    // The newest commit of the target. A branch that's gone still has the one GitHub kept with the
    // pull request.
    private func tip(_ pr: PRKey, _ head: HeadRead) async throws -> CommitID {
        let ref = "refs/bifrost/window-target/\(pr.number)"
        let fetched = await git.run(
            .fetch(refspec: "+refs/heads/\(head.baseRef):\(ref)"), in: .clone(repo))
        if fetched.end == .cancelled { throw CancellationError() }
        if fetched.succeeded {
            let read = try await mustRun(.revParse(ref + "^{commit}"))
            if let tip = CommitID(read.stdout.trimmed()) { return tip }
        }
        if let base = head.base, try await has(base, pr) { return base }
        _ = try Self.checked(fetched)
        throw Self.unreadable
    }
}
