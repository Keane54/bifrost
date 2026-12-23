// The reads of the Approve button and of the Review panel (docs/behaviour/reviews.md, "Approve" and
// "The Review panel"). Each read is a GitHubQuery: a GraphQL query with its values in variables,
// never in the text. The fresh read gives the PR just before a write (FreshPR), and the draft read
// gives the draft review an older Bifrost left with its comments, at most DraftEdits.maxComments.
// The own reviews read tells whether a review that Bifrost sent is there, and as it was sent.
import BifrostFoundation
import Foundation

@MainActor
package enum DraftQueries {
    package static let freshName = "draftContext"
    package static let draftName = "draftReview"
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

    // How many of your own reviews one read gives.
    nonisolated static let ownReviewsLimit = 20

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

    static let draftText = """
        query DraftReview($id: ID!, $after: String) {
          node(id: $id) {
            ... on PullRequestReview {
              id state body viewerDidAuthor
              commit { oid }
              comments(first: \(DraftEdits.pageSize), after: $after) {
                pageInfo { hasNextPage endCursor }
                nodes { id path line startLine originalLine originalStartLine diffHunk body }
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

    // The draft review with its comments, page by page. A review with more comments than
    // DraftEdits.maxComments is marked truncated.
    package static func draft(
        _ review: NodeID, on github: GitHubClient
    ) async throws(GitHubError) -> DraftRead {
        var draft: DraftRead?
        var after: String?
        let pages = DraftEdits.maxComments / DraftEdits.pageSize
        for page in 1...pages {
            let query = GitHubQuery(
                name: draftName, text: draftText,
                variables: [
                    "id": .string(review.text), "after": after.map(GraphQLValue.string) ?? .null,
                ])
            let answer = try DraftRead.page(await github.read(query)).get()
            if var whole = draft {
                whole.comments += answer.draft.comments
                draft = whole
            } else {
                draft = answer.draft
            }
            after = answer.next
            if after == nil { break }
            if page == pages { draft?.truncated = true }
        }
        guard let draft else { throw .badAnswer }
        return draft
    }
}
