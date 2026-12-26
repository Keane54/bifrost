// The reads of the Approve button and of a submission (docs/behaviour/reviews.md, "Approve" and "A
// submission"). Each read is a GitHubQuery: a GraphQL query with its values in variables, never in
// the text. The fresh read gives the PR just before a write (FreshPR). The own reviews read tells
// whether a review that Bifrost sent is there, and as it was sent.
import BifrostFoundation
import Foundation

@MainActor
package enum DraftQueries {
    package static let freshName = "draftContext"
    package static let ownReviewsName = "ownReviews"

    // The most checks the fresh read lists, which is all GitHub gives at once. An approval looks
    // for one that's still running in them.
    static let checksLimit = 100

    // The account gh is signed in to, the PR, the checks of its head, the pending reviews (only the
    // viewer sees a pending review), and the newest opinions of the viewer. An approval also asks
    // what may still be to come (PendingChecks) and for the target's newest commit, from the branch
    // itself, as baseRefOid can be an older one (SubmissionQueries.tipText). The other actions
    // don't need that, so a sign-in that may not read it can still use them.
    static let freshText = context()
    static let approvalText = context(PendingChecks.fields + "\nbaseRef { target { oid } }")

    private static func context(_ more: String = "") -> String {
        """
        query DraftContext($owner: String!, $repo: String!, $number: Int!, $login: String!) {
          viewer { login }
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              id url state baseRefName
              author { login }
              \(PollQuery.checks(checksLimit))
              \(more)
              pending: reviews(states: PENDING, first: 10) {
                nodes { id body viewerDidAuthor commit { oid } }
              }
              opinions: reviews(
                author: $login, states: [APPROVED, CHANGES_REQUESTED, DISMISSED], last: 20
              ) {
                nodes { state submittedAt commit { oid } }
              }
              own: reviews(author: $login, last: 100) { nodes { id } }
            }
          }
        }
        """
    }

    // How many of your own reviews one read gives, which is all GitHub gives at once. Each reply is
    // one too, so your last real one can be far behind.
    nonisolated static let ownReviewsLimit = 100

    // The latest finished reviews of the viewer on the PR, with all that Bifrost compares.
    static let ownReviewsText = """
        query OwnReviews($owner: String!, $repo: String!, $number: Int!, $login: String!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              reviews(
                author: $login, states: [COMMENTED, APPROVED, CHANGES_REQUESTED, DISMISSED],
                last: \(ownReviewsLimit)
              ) {
                nodes {
                  id state submittedAt body commit { oid }
                  comments(first: 100) {
                    totalCount
                    nodes { path originalLine originalStartLine body replyTo { id } }
                  }
                }
              }
            }
          }
        }
        """

    // The PR as GitHub gives it now, for the viewer.
    package static func fresh(
        _ pr: PRKey, viewer: String, approval: Bool = false, on github: GitHubClient
    ) async throws(GitHubError) -> FreshPR {
        let query = GitHubQuery(
            name: freshName, text: approval ? approvalText : freshText,
            variables: [
                "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
                "number": .int(pr.number), "login": .string(viewer),
            ])
        return try FreshPR.decode(await github.read(query)).get()
    }

    // Your own latest finished reviews on the PR.
    package static func ownReviews(
        _ pr: PRKey, viewer: String, on github: GitHubClient
    ) async throws(GitHubError) -> [OwnReview] {
        let query = GitHubQuery(
            name: ownReviewsName, text: ownReviewsText,
            variables: [
                "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
                "number": .int(pr.number), "login": .string(viewer),
            ])
        return try FindingsPlan.ownReviews(await github.read(query)).get()
    }
}
