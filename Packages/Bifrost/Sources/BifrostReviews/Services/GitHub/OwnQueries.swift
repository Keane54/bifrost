// The reads of the small changes of your own (docs/behaviour/reviews.md, "Small changes of your
// own"). They're queries of their own and only run when there's something to change, so an error in
// one of them costs a button and never a pull request.
import BifrostFoundation
import Foundation

@MainActor
package enum OwnQueries {
    package static let draftName = "ownDraft"
    package static let commentsName = "ownComments"
    // The most that GitHub takes in one call.
    package static let commentsLimit = 100

    static let draftText = """
        query OwnDraft($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              id state isDraft viewerCanUpdate
              reviewRequests(first: 100) {
                totalCount
                nodes {
                  requestedReviewer { __typename ... on User { login } ... on Team { slug } }
                }
              }
            }
          }
        }
        """

    static let commentsText = """
        query OwnComments($ids: [ID!]!) {
          nodes(ids: $ids) {
            ... on PullRequestReviewComment {
              id body state viewerDidAuthor viewerCanUpdate viewerCanDelete
            }
          }
        }
        """

    package static func draft(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> DraftNow {
        let query = GitHubQuery(
            name: draftName, text: draftText,
            variables: [
                "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
                "number": .int(pr.number),
            ])
        return try DraftNow.decode(await github.read(query)).get()
    }

    // The ones GitHub still has.
    package static func comments(
        _ ids: [NodeID], on github: GitHubClient
    ) async throws(GitHubError) -> [NodeID: SentComment] {
        var all: [NodeID: SentComment] = [:]
        for start in stride(from: 0, to: ids.count, by: commentsLimit) {
            let some = ids[start..<min(start + commentsLimit, ids.count)]
            let query = GitHubQuery(
                name: commentsName, text: commentsText,
                variables: ["ids": .strings(some.map(\.text))])
            all.merge(try SentComment.decode(await github.read(query)).get()) { $1 }
        }
        return all
    }
}
