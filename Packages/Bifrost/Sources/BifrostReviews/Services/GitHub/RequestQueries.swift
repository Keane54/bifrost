// The full read of a PR of the user before a request round (docs/behaviour/reviews.md, "Request
// rounds"): every thread, comment and review, with pages. Each read is a GitHubQuery: a GraphQL
// query with its values in variables, never in the text. The first call has the first page of all
// three main lists, which for most PRs is all there is. Each list reads at most maxPages pages, and
// one read makes at most maxCalls calls: the three main lists come first, so the long threads can't
// use their part of the calls. A list that stops at a limit makes the read cut (FullPR.truncated).
// FullPRAnswer reads the answers.
import BifrostFoundation
import Foundation

@MainActor
package enum RequestQueries {
    package static let maxPages = 10
    // The three main lists need at most 28 calls, so 172 calls stay for the long threads. Without
    // this limit, a busy PR could need thousands of calls of the hourly GitHub budget.
    package static let maxCalls = 200
    package static let contextName = "requestContext"
    package static let threadsName = "requestThreads"
    package static let commentsName = "requestComments"
    package static let threadCommentsName = "threadComments"
    package static let stateName = "requestState"

    private static let author = "author { login __typename } authorAssociation"
    private static let comment = "id databaseId \(author) body createdAt lastEditedAt url"
    private static let threads = """
        pageInfo { hasNextPage endCursor }
        nodes {
          id isResolved isOutdated path line diffSide startLine startDiffSide
          viewerCanReply viewerCanResolve
          comments(first: 50) {
            pageInfo { hasNextPage endCursor }
            nodes { \(comment) pullRequestReview { id } diffHunk }
          }
        }
        """

    // The PR fields and the first page of the other two lists come with the first page of the
    // reviews.
    static let contextText = """
        query RequestContext(
          $owner: String!, $repo: String!, $number: Int!, $after: String, $head: Boolean!
        ) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              id @include(if: $head)
              url @include(if: $head)
              title @include(if: $head)
              body @include(if: $head)
              state @include(if: $head)
              author @include(if: $head) { login }
              isCrossRepository @include(if: $head)
              baseRefName @include(if: $head)
              baseRefOid @include(if: $head)
              headRefName @include(if: $head)
              headRefOid @include(if: $head)
              updatedAt @include(if: $head)
              repository @include(if: $head) { defaultBranchRef { name } }
              latestOpinionatedReviews(first: 100) @include(if: $head) {
                pageInfo { hasNextPage }
                nodes { state author { login __typename ... on User { id } } }
              }
              reviewRequests(first: 100) @include(if: $head) {
                pageInfo { hasNextPage }
                nodes { requestedReviewer { __typename ... on User { login } } }
              }
              pending: reviews(states: PENDING, first: 10) @include(if: $head) {
                nodes { viewerDidAuthor }
              }
              reviews(first: 100, after: $after) {
                pageInfo { hasNextPage endCursor }
                nodes {
                  id databaseId \(author) state body submittedAt lastEditedAt commit { oid } url
                }
              }
              reviewThreads(first: 50) @include(if: $head) { \(threads) }
              comments(first: 100) @include(if: $head) {
                pageInfo { hasNextPage endCursor }
                nodes { \(comment) }
              }
            }
          }
        }
        """

    static let threadsText = """
        query RequestThreads($owner: String!, $repo: String!, $number: Int!, $after: String) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              reviewThreads(first: 50, after: $after) { \(threads) }
            }
          }
        }
        """

    static let threadCommentsText = """
        query ThreadComments($id: ID!, $after: String) {
          node(id: $id) {
            ... on PullRequestReviewThread {
              comments(first: 100, after: $after) {
                pageInfo { hasNextPage endCursor }
                nodes { \(comment) pullRequestReview { id } }
              }
            }
          }
        }
        """

    static let commentsText = """
        query RequestComments($owner: String!, $repo: String!, $number: Int!, $after: String) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              comments(first: 100, after: $after) {
                pageInfo { hasNextPage endCursor }
                nodes { \(comment) }
              }
            }
          }
        }
        """

    // Only the state of the PR: the check before each write of a request round.
    static let stateText = """
        query RequestState($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              state
            }
          }
        }
        """

    // The same, with whether the conversation is resolved and its newest two comments, before a
    // write that goes into it. Two, because one that came just before Bifrost's own reply isn't the
    // last (MayGo).
    static let stateInThreadText = """
        query RequestState($owner: String!, $repo: String!, $number: Int!, $thread: ID!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              state
            }
          }
          node(id: $thread) {
            ... on PullRequestReviewThread {
              isResolved
              comments(last: 2) { nodes { id } }
            }
          }
        }
        """

    private static func stateQuery(_ pr: PRKey, thread: NodeID? = nil) -> GitHubQuery {
        var variables: [String: GraphQLValue] = [
            "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
            "number": .int(pr.number),
        ]
        variables["thread"] = thread.map { .string($0.text) }
        return GitHubQuery(
            name: stateName, text: thread == nil ? stateText : stateInThreadText,
            variables: variables)
    }

    // The state of the PR on GitHub: open, closed or merged, and how the conversation is now. An
    // answer with no known state is a bad answer.
    package static func state(_ pr: PRKey, thread: NodeID? = nil, client: GitHubClient)
        async throws(GitHubError) -> (pr: PRLifecycle, thread: MayGo.Newest)
    {
        let read = try await client.read(stateQuery(pr, thread: thread))
        let answer = try? JSONDecoder().decode(JSONValue.self, from: read)
        let data = answer?.object?["data"]?.object
        let pull = data?["repository"]?.object?["pullRequest"]
        guard let text = pull?.object?["state"]?.string, let state = PRLifecycle(rawValue: text)
        else { throw .badAnswer }
        let node = data?["node"]?.object
        let nodes = node?["comments"]?.object?["nodes"]?.array
        let ids = nodes?.compactMap { $0.object?["id"]?.string.flatMap(NodeID.init) }
        var newest = MayGo.Newest(ids: ids?.count == nodes?.count ? ids : nil)
        if case .bool(let resolved)? = node?["isResolved"] { newest.resolved = resolved }
        return (state, newest)
    }

    // The same read for a PR that the search of the poll does not list (ReviewRounds.dropIfClosed).
    // The result is nil when GitHub says that the PR, or its repository, is not found: the
    // answer has a NOT_FOUND error and a null for the PR or the repository. Each other answer
    // without a known state is a bad answer.
    package static func stateOrGone(_ pr: PRKey, client: GitHubClient) async throws(GitHubError)
        -> PRLifecycle?
    {
        let data = try await client.read(stateQuery(pr))
        let answer = try? JSONDecoder().decode(JSONValue.self, from: data)
        let repository = answer?.object?["data"]?.object?["repository"]
        let pull = repository?.object?["pullRequest"]
        if let text = pull?.object?["state"]?.string, let state = PRLifecycle(rawValue: text) {
            return state
        }
        let notFound =
            answer?.object?["errors"]?.array?.contains {
                $0.object?["type"]?.string == "NOT_FOUND"
            } ?? false
        if notFound, repository == .null || (repository?.object != nil && pull == .null) {
            return nil
        }
        throw .badAnswer
    }

    // The PR with every thread, comment and review that the limits allow.
    package static func full(_ pr: PRKey, client: GitHubClient) async throws(GitHubError)
        -> FullPR
    {
        func query(_ name: String, _ text: String, after cursor: String?) -> GitHubQuery {
            var variables: [String: GraphQLValue] = [
                "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
                "number": .int(pr.number), "after": cursor.map(GraphQLValue.string) ?? .null,
            ]
            if name == contextName { variables["head"] = .bool(cursor == nil) }
            return GitHubQuery(name: name, text: text, variables: variables)
        }

        let first = try await client.read(query(contextName, contextText, after: nil))
        var budget = maxCalls - 1
        let context = try FullPRAnswer.contextPage(first, pr: pr, withHead: true).get()
        guard var full = context.head else { throw .badAnswer }
        full.reviews = context.reviews
        let firstThreads = try FullPRAnswer.threadsPage(first).get()
        var entries = firstThreads.threads
        let firstComments = try FullPRAnswer.commentsPage(first).get()
        full.comments = firstComments.comments

        let reviewsCut = try await rest(&budget, after: (context.next, context.cut)) {
            cursor throws(GitHubError) in
            let data = try await client.read(query(contextName, contextText, after: cursor))
            let answer = try FullPRAnswer.contextPage(data, pr: pr, withHead: false).get()
            full.reviews += answer.reviews
            return (answer.next, answer.cut)
        }
        let threadsCut = try await rest(&budget, after: (firstThreads.next, firstThreads.cut)) {
            cursor throws(GitHubError) in
            let data = try await client.read(query(threadsName, threadsText, after: cursor))
            let answer = try FullPRAnswer.threadsPage(data).get()
            entries += answer.threads
            return (answer.next, answer.cut)
        }
        let commentsCut = try await rest(&budget, after: (firstComments.next, firstComments.cut)) {
            cursor throws(GitHubError) in
            let data = try await client.read(query(commentsName, commentsText, after: cursor))
            let answer = try FullPRAnswer.commentsPage(data).get()
            full.comments += answer.comments
            return (answer.next, answer.cut)
        }

        full.truncated = reviewsCut || threadsCut || commentsCut
        for entry in entries {
            var thread = entry.thread
            let id = thread.thread.id
            // The first page of the comments came with the thread.
            let cut = try await rest(&budget, after: (entry.moreComments, entry.cut)) {
                cursor throws(GitHubError) in
                let query = GitHubQuery(
                    name: threadCommentsName, text: threadCommentsText,
                    variables: ["id": .string(id.text), "after": .string(cursor)])
                let answer = try FullPRAnswer.threadCommentsPage(await client.read(query)).get()
                thread.thread.comments += answer.comments
                return (answer.next, answer.cut)
            }
            thread.thread.commentsCut = cut
            full.truncated = full.truncated || cut
            full.threads.append(thread)
        }
        return full
    }

    // Reads the pages of one list after its first one, at most maxPages pages in all. Each call
    // uses one call of the budget; with no call left, the list stops. read gives the cursor of the
    // next page (nil at the end) and whether the list is cut there. The result is true when the
    // list stopped before its end.
    private static func rest(
        _ budget: inout Int, after first: (next: String?, cut: Bool),
        _ read: (String) async throws(GitHubError) -> (next: String?, cut: Bool)
    ) async throws(GitHubError) -> Bool {
        var (next, cut) = first
        var pages = 1
        while let cursor = next {
            guard budget > 0, pages < maxPages else { return true }
            budget -= 1
            pages += 1
            let page = try await read(cursor)
            next = page.next
            cut = cut || page.cut
        }
        return cut
    }
}
