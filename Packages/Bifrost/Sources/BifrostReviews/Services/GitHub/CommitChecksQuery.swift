// The checks of the newest commits of a pull request, for CITip and JobHistory. The window asks
// once for a head whose CI failed, and a CI round once before its session, so the poll and the read
// of the head stay as they are.
import BifrostFoundation
import Foundation

enum CommitChecksQuery {
    static let name = "commitChecks"
    // Enough for a few pushes of a few commits each.
    static let commitsLimit = 10

    struct Answer {
        // Oldest first.
        var commits: [CommitChecks]
        // The newest commit of the target, when it was asked for and GitHub has it.
        var target: CommitChecks?
    }

    // Only what tells a failed job of GitHub Actions from the rest.
    private static let checks = """
        oid
        statusCheckRollup {
          state
          contexts(first: \(PollQuery.mineChecksLimit)) {
            pageInfo { hasNextPage }
            nodes {
              __typename
              ... on CheckRun {
                name status conclusion databaseId
                checkSuite { app { slug } workflowRun { databaseId workflow { name } } }
              }
            }
          }
        }
        """

    private static let ofPR = """
        pullRequest(number: $number) {
          commits(last: \(commitsLimit)) { nodes { commit { \(checks) } } }
        }
        """

    static let text = """
        query CommitChecks($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) { \(ofPR) }
        }
        """

    static let withTarget = """
        query CommitChecks($owner: String!, $repo: String!, $number: Int!, $target: String!) {
          repository(owner: $owner, name: $repo) {
            \(ofPR)
            ref(qualifiedName: $target) { target { ... on Commit { \(checks) } } }
          }
        }
        """

    // target: the branch that the pull request goes into. Only a round asks about it, as an error
    // there leaves no answer at all.
    @MainActor static func read(
        _ pr: PRKey, target: BranchName? = nil, client: GitHubClient
    ) async throws(GitHubError) -> Answer {
        try decode(await client.read(query(pr, target: target))).get()
    }

    @MainActor
    static func query(_ pr: PRKey, target: BranchName? = nil) -> GitHubQuery {
        var variables = HeadQueries.query(pr).variables
        guard let target else { return GitHubQuery(name: name, text: text, variables: variables) }
        variables["target"] = .string("refs/heads/\(target.text)")
        return GitHubQuery(name: name, text: withTarget, variables: variables)
    }

    // An answer with an error in it doesn't say what's missing, so it's no answer.
    static func decode(_ data: Data) -> Result<Answer, GitHubError> {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
            wire.errors?.isEmpty ?? true, let repository = wire.data?.repository,
            let nodes = repository.pullRequest?.commits?.nodes
        else { return .failure(.badAnswer) }
        var commits: [CommitChecks] = []
        for node in nodes {
            guard let commit = node.decoded?.commit, let id = commit.oid.flatMap(CommitID.init)
            else { return .failure(.badAnswer) }
            commits.append(CommitChecks(commit, id))
        }
        let tip = repository.ref?.target
        let target = tip?.oid.flatMap(CommitID.init).flatMap { id in
            tip.map { CommitChecks($0, id) }
        }
        return .success(Answer(commits: commits, target: target))
    }

    private struct Wire: Decodable {
        struct Body: Decodable {
            struct Repository: Decodable {
                struct Ref: Decodable { var target: HeadCommitWire? }
                var pullRequest: PullRequestWire?
                var ref: Ref?
            }
            var repository: Repository?
        }
        var data: Body?
        var errors: [PollWire.Failure]?
    }
}

extension CommitChecks {
    fileprivate init(_ wire: HeadCommitWire, _ id: CommitID) {
        let contexts = wire.statusCheckRollup?.contexts
        let items = contexts?.items ?? []
        // What GitHub left out only matters as a check that can't be read.
        var faults = WireFaults()
        let runs = items.filter { $0.decoded?.typename == "CheckRun" }
        self.init(
            commit: id, checks: runs.compactMap { $0.decoded?.check(&faults) },
            isWhole: wire.rollup == .absent
                || contexts.map {
                    $0.readNodes && $0.readInfo && !$0.isCut
                        && items.allSatisfy { $0.decoded != nil }
                } ?? false)
    }
}

extension OpenPRReader {
    package func commitChecks(_ pr: PRKey) async throws(GitHubError) -> [CommitChecks] {
        try await CommitChecksQuery.read(pr, client: github).commits
    }
}
