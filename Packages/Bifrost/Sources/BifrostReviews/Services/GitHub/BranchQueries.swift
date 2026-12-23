// The reads of Update branch (docs/behaviour/reviews.md, "Updating a branch"), and the one before a
// resolved merge goes by itself. Each is a GitHubQuery with its values in variables, never in the
// text.
import BifrostFoundation
import Foundation

@MainActor
package enum BranchQueries {
    package static let nowName = "branchUpdate"
    package static let incomingName = "branchIncoming"
    package static let mergingName = "branchMerging"

    // All that decides whether an update may go, and whether one has landed.
    static let nowText = text("BranchUpdate")
    // The same, and whether merge commits may be pushed to the branch.
    static let mergingText = text(
        "BranchMerging", and: "headRef { refUpdateRule { requiresLinearHistory } }")

    private static func text(_ name: String, and more: String = "") -> String {
        """
        query \(name)($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              id state viewerDidAuthor headRefOid headRefName baseRefName
              mergeable mergeStateStatus isMergeQueueEnabled viewerCanUpdateBranch
              \("stack { baseRefName } \(more)".trimmed())
              approvals: latestOpinionatedReviews(first: 100) { nodes { state author { login } } }
              commits(last: \(PollQuery.recentCommitsLimit)) {
                nodes {
                  commit { oid parents(first: 3) { nodes { oid } } author { user { login } } }
                }
              }
            }
          }
        }
        """
    }

    // The commits of the target that the branch hasn't got. The branch is the base of this
    // comparison, so they're the ones it calls ahead.
    static let incomingText = """
        query BranchIncoming($owner: String!, $repo: String!, $number: Int!, $target: String!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              headRef {
                compare(headRef: $target) {
                  aheadBy
                  commits(last: 50) { nodes { oid messageHeadline author { name } } }
                }
              }
            }
          }
        }
        """

    package static func now(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> BranchNow {
        let query = GitHubQuery(name: nowName, text: nowText, variables: variables(pr))
        return try BranchNow.decode(await github.read(query)).get()
    }

    package static func merging(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> MergeNow {
        let query = GitHubQuery(name: mergingName, text: mergingText, variables: variables(pr))
        return try MergeNow.decode(await github.read(query)).get()
    }

    // target: with the owner before it, as the branch can be in a fork, where the same name is
    // another branch.
    package static func incoming(
        _ pr: PRKey, from target: String, on github: GitHubClient
    ) async throws(GitHubError) -> IncomingCommits {
        var variables = variables(pr)
        variables["target"] = .string("\(pr.repo.owner):\(target)")
        let query = GitHubQuery(name: incomingName, text: incomingText, variables: variables)
        return try IncomingCommits.decode(await github.read(query)).get()
    }

    private static func variables(_ pr: PRKey) -> [String: GraphQLValue] {
        [
            "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
            "number": .int(pr.number),
        ]
    }
}
