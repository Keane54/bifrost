// The reads of the Merge button (docs/behaviour/reviews.md, "Merging"), each a GitHubQuery with its
// values in variables, never in the text: the PR as GitHub has it just before the merge, and for
// the sheet of the review window the same with what it says beside that. They ask for little, so
// each costs one point.
import BifrostFoundation
import Foundation

@MainActor
package enum MergeQueries {
    package static let freshName = "mergeCheck"
    package static let factsName = "mergeSheet"
    package static let messagesName = "mergeMessages"

    // The methods the repository allows, and the PR's ID, state, draft flag, head, base, what
    // GitHub says about merging it now and whether the base has a merge queue.
    // The sheet also asks for the rules of the base, as those can leave fewer methods.
    static let freshText = text("MergeCheck")
    static let factsText = text(
        "MergeSheet",
        and: """
            headRefName commits { totalCount }
            approvals: latestOpinionatedReviews(first: 100) { nodes { state author { login } } }
            reviewThreads(first: 100) { pageInfo { hasNextPage } nodes { isResolved } }
            baseRef {
              refUpdateRule { requiresLinearHistory }
              rules(first: 100) {
                nodes {
                  type
                  parameters { ... on PullRequestParameters { allowedMergeMethods } }
                }
              }
            }
            """)

    private static func text(_ name: String, and more: String = "") -> String {
        """
        query \(name)($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            squashMergeAllowed mergeCommitAllowed rebaseMergeAllowed
            pullRequest(number: $number) {
              id state isDraft headRefOid baseRefName mergeStateStatus isMergeQueueEnabled
              \(more)
            }
          }
        }
        """
    }

    // What GitHub would say in the commit of each method, by the settings of the repository. A
    // rebase makes no commit of its own. It's a read by itself, so when it fails the sheet only
    // lacks the texts.
    static let messagesText = """
        query MergeMessages(
          $owner: String!, $repo: String!, $number: Int!, $merge: Boolean!, $squash: Boolean!
        ) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              id
              mergeTitle: viewerMergeHeadlineText(mergeType: MERGE) @include(if: $merge)
              mergeBody: viewerMergeBodyText(mergeType: MERGE) @include(if: $merge)
              squashTitle: viewerMergeHeadlineText(mergeType: SQUASH) @include(if: $squash)
              squashBody: viewerMergeBodyText(mergeType: SQUASH) @include(if: $squash)
            }
          }
        }
        """

    // The PR as GitHub gives it now.
    package static func fresh(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> FreshMerge {
        let query = GitHubQuery(name: freshName, text: freshText, variables: variables(pr))
        return try FreshMerge.decode(await github.read(query)).get()
    }

    package static func facts(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> MergeFacts {
        let query = GitHubQuery(name: factsName, text: factsText, variables: variables(pr))
        return try MergeFacts.decode(await github.read(query)).get()
    }

    package static func messages(
        _ pr: PRKey, _ methods: [MergeMethod], on github: GitHubClient
    ) async throws(GitHubError) -> [MergeMethod: MergeMessage] {
        var variables = variables(pr)
        variables["merge"] = .bool(methods.contains(.merge))
        variables["squash"] = .bool(methods.contains(.squash))
        let query = GitHubQuery(name: messagesName, text: messagesText, variables: variables)
        return try MergeFacts.messages(await github.read(query)).get()
    }

    private static func variables(_ pr: PRKey) -> [String: GraphQLValue] {
        [
            "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
            "number": .int(pr.number),
        ]
    }
}
