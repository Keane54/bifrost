// The checks of the newest commits of a pull request, for CITip. Only the window asks, once for a
// head whose CI failed, so the poll and the read of the head stay as they are.
import BifrostFoundation
import Foundation

enum CommitChecksQuery {
    static let name = "commitChecks"
    // Enough for a few pushes of a few commits each.
    static let commitsLimit = 10

    // Only what tells a failed job of GitHub Actions from the rest.
    static let text = """
        query CommitChecks($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              commits(last: \(commitsLimit)) {
                nodes {
                  commit {
                    oid
                    statusCheckRollup {
                      state
                      contexts(first: \(PollQuery.mineChecksLimit)) {
                        pageInfo { hasNextPage }
                        nodes {
                          __typename
                          ... on CheckRun {
                            name status conclusion databaseId
                            checkSuite { app { slug } workflowRun { databaseId } }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """

    @MainActor
    static func query(_ pr: PRKey) -> GitHubQuery {
        GitHubQuery(name: name, text: text, variables: HeadQueries.query(pr).variables)
    }

    // Oldest first. An answer with an error in it doesn't say what's missing, so it's no answer.
    static func decode(_ data: Data) -> Result<[CommitChecks], GitHubError> {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
            wire.errors?.isEmpty ?? true,
            let nodes = wire.data?.repository?.pullRequest?.commits?.nodes
        else { return .failure(.badAnswer) }
        var commits: [CommitChecks] = []
        for node in nodes {
            guard let commit = node.decoded?.commit, let id = commit.oid.flatMap(CommitID.init)
            else { return .failure(.badAnswer) }
            commits.append(CommitChecks(commit, id))
        }
        return .success(commits)
    }

    private struct Wire: Decodable {
        struct Body: Decodable {
            struct Repository: Decodable { var pullRequest: PullRequestWire? }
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
        try CommitChecksQuery.decode(await github.read(CommitChecksQuery.query(pr))).get()
    }
}
