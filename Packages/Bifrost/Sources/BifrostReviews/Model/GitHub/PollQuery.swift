// The one GraphQL read of a poll (docs/behaviour/reviews.md, "The GitHub data"). It asks for all
// four lists at once, so a poll costs one call. The search texts go in variables.

package enum PollQuery {
    package static let name = "poll"
    package static let toReviewSearch =
        "is:pr is:open review-requested:@me -author:@me archived:false"
    package static let mineSearch = "is:pr is:open author:@me archived:false"
    // Someone else's PRs that you've reviewed, open and closed, newest update first. GitHub drops
    // a PR from the review-requested search once you review it, and these keep it in sight.
    package static let reviewedSearch =
        "is:pr is:open reviewed-by:@me -author:@me archived:false sort:updated-desc"
    package static let closedSearch =
        "is:pr is:closed reviewed-by:@me -author:@me archived:false sort:updated-desc"

    // The limits of the lists of one PR. A list with more than its limit is marked cut.
    package static let pullRequestsPerSearch = 50
    package static let reviewsLimit = 30, opinionsLimit = 20, threadsLimit = 20
    package static let threadCommentsLimit = 10, commentsLimit = 30, checksLimit = 20
    // A PR of the user reads more checks, because the CI rounds act only on a full list. It's the
    // most that GitHub gives in one page.
    package static let mineChecksLimit = 100
    // The people and teams that are asked, and the times they were. A request of yours that's left
    // out reads as your team's, and a list this long costs no more than a short one.
    package static let requestsLimit = 50
    // The closed search reads fewer PRs, as only the ones that close after the first run count.
    // A reviewed PR reads the latest review of 20 reviewers and its 20 newest commits.
    package static let closedPerSearch = 30, latestReviewsLimit = 20, recentCommitsLimit = 20

    package static var query: GitHubQuery {
        GitHubQuery(
            name: name, text: text,
            variables: [
                "toReview": .string(toReviewSearch), "mine": .string(mineSearch),
                "reviewed": .string(reviewedSearch), "closed": .string(closedSearch),
            ])
    }

    private static let author = "author { login __typename } authorAssociation"
    private static let reviewer =
        "requestedReviewer { __typename ... on User { login } ... on Team { slug } }"

    // The fields of both kinds of PR. A PR of the For review list reads no reviews, threads or
    // comments.
    private static let head = """
        id number title isDraft additions deletions changedFiles createdAt updatedAt
        repository { name owner { login } }
        author { login }
        reviewDecision
        reviewRequests(first: \(requestsLimit)) { nodes { \(reviewer) } }
        timelineItems(last: \(requestsLimit), itemTypes: [REVIEW_REQUESTED_EVENT]) {
          nodes { ... on ReviewRequestedEvent { createdAt \(reviewer) } }
        }
        pendingReviews: reviews(states: PENDING, first: 1) { nodes { id } }
        """

    // The checks of the newest commit, the first limit of them, and the head and base of the PR.
    // A check run names its app and, for GitHub Actions, its job and its workflow run. HeadQueries
    // reads the same fields.
    static func checks(_ limit: Int) -> String {
        """
        commits(last: 1) {
          nodes {
            commit {
              oid
              statusCheckRollup {
                state
                contexts(first: \(limit)) {
                  pageInfo { hasNextPage }
                  nodes {
                    __typename
                    ... on CheckRun {
                      name status conclusion databaseId detailsUrl
                      startedAt
                      checkSuite {
                        createdAt app { slug }
                        workflowRun { databaseId createdAt workflow { name } }
                      }
                    }
                    ... on StatusContext { context state targetUrl createdAt }
                  }
                }
              }
            }
          }
        }
        mergeable
        potentialMergeCommit { oid statusCheckRollup { state } }
        retarget: timelineItems(
          last: 1, itemTypes: [BASE_REF_CHANGED_EVENT, AUTOMATIC_BASE_CHANGE_SUCCEEDED_EVENT]
        ) {
          nodes {
            ... on BaseRefChangedEvent { createdAt }
            ... on AutomaticBaseChangeSucceededEvent { createdAt }
          }
        }
        headRefName headRefOid baseRefName isCrossRepository
        """
    }

    // The base commit: only a PR of the user reads it.
    static let baseCommit = "baseRefOid"

    // What the Merge button needs (MergeRule): GitHub's merge status and the merge settings of
    // the base repository as the viewer sees them. Only a PR of the user reads them, and they're
    // plain fields, so the query costs no more points. The settings come through baseRepository,
    // which may be null, so an error in one of them nulls only that object and never the PR.
    static let mergeButton = """
        mergeStateStatus
        baseRepository { viewerDefaultMergeMethod squashMergeAllowed mergeCommitAllowed \
        rebaseMergeAllowed viewerPermission }
        """

    // The latest opinion of each reviewer. A For review row reads the opinion of the viewer and
    // counts the approvals of the others.
    private static let opinions = """
        latestOpinionatedReviews(first: \(opinionsLimit)) {
          pageInfo { hasNextPage }
          nodes { \(opinion) }
        }
        """

    // The newest of each list, as what's new is what matters. A second list with the first comment
    // of each thread would tell who opened it, but costs ten points more a poll, so a long thread
    // goes without (PRThread.lacksFirst).
    private static let conversation = """
        reviews(last: \(reviewsLimit)) {
          pageInfo { hasPreviousPage }
          nodes { id databaseId \(author) state body submittedAt commit { oid } url }
        }
        reviewThreads(last: \(threadsLimit)) {
          pageInfo { hasPreviousPage }
          nodes {
            id isResolved path line
            comments(last: \(threadCommentsLimit)) {
              pageInfo { hasPreviousPage }
              nodes { id databaseId \(author) body createdAt url pullRequestReview { id } }
            }
          }
        }
        comments(last: \(commentsLimit)) {
          pageInfo { hasPreviousPage }
          nodes { id databaseId \(author) body createdAt url }
        }
        """

    private static let opinion = "id \(author) state submittedAt commit { oid }"

    // One of the latest reviews of a reviewed PR. Yours are read by your login, so no ID.
    private static let yourReview = "author { login } state submittedAt commit { oid }"

    // The fields of a PR you've reviewed, open or closed: its row, both lists of reviews, as a
    // comment-only review never shows in latestOpinionatedReviews, its newest commits, to count the
    // ones after your review, and who's asked, as somebody who has to look again doesn't stand in
    // your way (ReviewedPR.changes).
    private static let reviewed = """
        number title updatedAt state mergedAt closedAt headRefOid baseRefName baseRefOid
        repository { name owner { login } }
        author { login }
        latestOpinionatedReviews(first: \(opinionsLimit)) { nodes { \(opinion) } }
        latestReviews(first: \(latestReviewsLimit)) { nodes { \(yourReview) } }
        recentCommits: commits(last: \(recentCommitsLimit)) { nodes { commit { oid } } }
        reviewRequests(first: \(requestsLimit)) { nodes { \(reviewer) } }
        """

    private static let text = """
        query Poll($toReview: String!, $mine: String!, $reviewed: String!, $closed: String!) {
          viewer { login }
          toReview: search(query: $toReview, type: ISSUE, first: \(pullRequestsPerSearch)) {
            pageInfo { hasNextPage }
            nodes { ... on PullRequest { ...ToReviewFields } }
          }
          mine: search(query: $mine, type: ISSUE, first: \(pullRequestsPerSearch)) {
            pageInfo { hasNextPage }
            nodes { ... on PullRequest { ...MineFields } }
          }
          reviewed: search(query: $reviewed, type: ISSUE, first: \(pullRequestsPerSearch)) {
            pageInfo { hasNextPage }
            nodes { ... on PullRequest { ...ReviewedFields } }
          }
          closed: search(query: $closed, type: ISSUE, first: \(closedPerSearch)) {
            pageInfo { hasNextPage }
            nodes { ... on PullRequest { ...ReviewedFields } }
          }
        }
        fragment ReviewedFields on PullRequest { \(reviewed) }
        fragment ToReviewFields on PullRequest {
          \(head) \(opinions) \(checks(checksLimit)) baseRefOid
        }
        fragment MineFields on PullRequest {
          \(head) \(opinions) \(conversation) \(checks(mineChecksLimit)) \(baseCommit)
          \(mergeButton)
        }
        """
}
