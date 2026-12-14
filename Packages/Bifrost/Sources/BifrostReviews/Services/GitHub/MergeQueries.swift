// The read of the Merge button (docs/behaviour/reviews.md, "Merging"): the PR as GitHub has it
// just before the merge, as a GitHubQuery with its values in variables, never in the text. It
// asks only for plain fields, so it costs one point.
import BifrostFoundation
import Foundation

@MainActor
package enum MergeQueries {
    package static let freshName = "mergeCheck"

    // The methods the repository allows, and the PR's ID, state, draft flag, head, base and what
    // GitHub says about merging it now.
    static let freshText = """
        query MergeCheck($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            squashMergeAllowed mergeCommitAllowed rebaseMergeAllowed
            pullRequest(number: $number) {
              id state isDraft headRefOid baseRefName mergeStateStatus
            }
          }
        }
        """

    // The PR as GitHub gives it now.
    package static func fresh(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> FreshMerge {
        let query = GitHubQuery(
            name: freshName, text: freshText,
            variables: [
                "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
                "number": .int(pr.number),
            ])
        return try FreshMerge.decode(await github.read(query)).get()
    }
}
