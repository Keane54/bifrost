// The full read of a PR of the user for a request round (docs/behaviour/reviews.md, "Request
// rounds"): the PR with every thread, comment and review, which RequestQueries reads with pages.
// The poll reads only the newest items, so a round chooses its work on these full lists. This file
// holds the values and the decode of one page; each list item is read leniently, as in the poll,
// so one bad item is left out. An answer with GraphQL errors fails, also when it has data, so a
// part of the data never looks whole.
import BifrostFoundation
import Foundation

// A thread with the fields that only a round reads.
package struct FullThread: Sendable, Equatable {
    package var thread: PRThread
    // True when the code of the thread changed after its first comment.
    package var isOutdated: Bool
    // The part of the diff of the first comment. Empty when GitHub gives none.
    package var diffHunk: String
    package var viewerCanReply: Bool
    // The side its line is on, or nil when GitHub didn't say. Only the review window uses these.
    package var side: DiffSide?
    // The first of its lines, when it's about more than one of that side.
    package var startLine: Int?
    package var viewerCanResolve: Bool

    package init(
        thread: PRThread, isOutdated: Bool, diffHunk: String, viewerCanReply: Bool,
        side: DiffSide? = nil, startLine: Int? = nil, viewerCanResolve: Bool = false
    ) {
        self.thread = thread
        self.isOutdated = isOutdated
        self.diffHunk = diffHunk
        self.viewerCanReply = viewerCanReply
        self.side = side
        self.startLine = startLine
        self.viewerCanResolve = viewerCanResolve
    }

    // The lines it's about, or nil when it's about the whole file or GitHub didn't say.
    package var place: FindingPlace? {
        guard let line = thread.line, let side else { return nil }
        return FindingPlace(path: thread.path, line: line, side: side, startLine: startLine)
    }
}

package struct FullPR: Sendable, Equatable {
    // The latest decision of one reviewer. userID is nil for a bot.
    package struct Decision: Sendable, Equatable {
        package var login: String
        package var userID: NodeID?
        package var isBot: Bool
        package var state: ReviewState

        package init(login: String, userID: NodeID?, isBot: Bool, state: ReviewState) {
            self.login = login
            self.userID = userID
            self.isBot = isBot
            self.state = state
        }
    }

    package var key: PRKey
    // The GraphQL node of the PR.
    package var id: NodeID?
    package var url: String
    package var title: String
    package var body: String
    package var author: String
    package var state: PRLifecycle
    package var isCrossRepository: Bool
    package var defaultBranch: String
    package var baseRef: String
    package var baseSHA: CommitID?
    package var headRef: String
    package var headSHA: CommitID
    package var updatedAt: Date?
    package var threads: [FullThread]
    package var comments: [PRComment]
    package var reviews: [PRReview]
    package var decisions: [Decision]
    // The logins of the users with an open review request.
    package var requested: [String]
    // True when the viewer has a pending review on the PR.
    package var viewerPending: Bool
    // True when a list had more items than Bifrost reads.
    package var truncated: Bool

    package init(
        key: PRKey, id: NodeID? = nil, url: String = "", title: String = "", body: String = "",
        author: String, state: PRLifecycle = .open, isCrossRepository: Bool = false,
        defaultBranch: String = "main", baseRef: String = "main", baseSHA: CommitID? = nil,
        headRef: String = "feature", headSHA: CommitID, updatedAt: Date? = nil,
        threads: [FullThread] = [], comments: [PRComment] = [], reviews: [PRReview] = [],
        decisions: [Decision] = [], requested: [String] = [], viewerPending: Bool = false,
        truncated: Bool = false
    ) {
        self.key = key
        self.id = id
        self.url = url
        self.title = title
        self.body = body
        self.author = author
        self.state = state
        self.isCrossRepository = isCrossRepository
        self.defaultBranch = defaultBranch
        self.baseRef = baseRef
        self.baseSHA = baseSHA
        self.headRef = headRef
        self.headSHA = headSHA
        self.updatedAt = updatedAt
        self.threads = threads
        self.comments = comments
        self.reviews = reviews
        self.decisions = decisions
        self.requested = requested
        self.viewerPending = viewerPending
        self.truncated = truncated
    }

    package var prThreads: [PRThread] { threads.map(\.thread) }

    // The GitHub times of the comments of an item, in their order: each comment of a thread, or the
    // one comment or review, by its last edit if it had one. An item that GitHub no longer has
    // gives none.
    package func times(of id: NodeID) -> [Date] {
        if let thread = threads.first(where: { $0.thread.id == id }) {
            return thread.thread.comments.map(\.changedAt)
        }
        return request(of: id).map { [$0.comment.changedAt] } ?? []
    }

    // When somebody other than you last wrote or edited anything on it.
    package func newestWord(besides viewer: String) -> Date? {
        let said = (threads.flatMap(\.thread.comments) + comments)
            .map { ($0.author.login, Optional($0.changedAt)) }
        let decided = reviews.filter { !$0.body.trimmed().isEmpty || $0.state == .changesRequested }
            .map { ($0.author.login, [$0.submittedAt, $0.editedAt].compactMap(\.self).max()) }
        return (said + decided).filter { $0.0.lowercased() != viewer.lowercased() }
            .compactMap(\.1).max()
    }

    // The newest GitHub time of the comments of an item, or nil when GitHub no longer has it.
    package func newestTime(of id: NodeID) -> Date? {
        times(of: id).max()
    }

    // The comment that asks for the item: the first comment of a thread, or the PR comment or the
    // review body. nil when GitHub no longer has it.
    package func request(of id: NodeID) -> (comment: PRComment, inThread: Bool)? {
        if let thread = threads.first(where: { $0.thread.id == id }) {
            return thread.thread.comments.first.map { ($0, true) }
        }
        if let comment = comments.first(where: { $0.id == id }) { return (comment, false) }
        if let review = reviews.first(where: { $0.id == id }) {
            let comment = PRComment(
                id: review.id, databaseID: review.databaseID, author: review.author,
                body: review.body, createdAt: review.submittedAt ?? PullRequestWire.never,
                url: review.url, editedAt: review.editedAt)
            return (comment, false)
        }
        return nil
    }

    // The first Copilot review of the PR, by the rule of the open items.
    package var firstCopilotReview: NodeID? {
        OpenItems.firstCopilotReview(reviews)
    }
}

// The pages of the full read, in the shapes that RequestQueries reads.
package enum FullPRAnswer {
    // The first page has the PR fields (head); a later page has only the reviews.
    package struct ContextPage: Sendable, Equatable {
        package var head: FullPR?
        package var reviews: [PRReview]
        package var next: String?
        // True when the list has more items but no cursor, or another list of the head was cut.
        package var cut: Bool
    }

    // A thread of a page, with the cursor of the next page of its comments. cut: its comments
    // have more items but no cursor.
    package struct ThreadEntry: Sendable, Equatable {
        package var thread: FullThread
        package var moreComments: String?
        package var cut: Bool
    }

    // One page of the threads.
    package struct ThreadsPage: Sendable, Equatable {
        package var threads: [ThreadEntry]
        package var next: String?
        package var cut: Bool
    }

    // One page of comments: the PR comments, or the later comments of one thread.
    package struct CommentsPage: Sendable, Equatable {
        package var comments: [PRComment]
        package var next: String?
        package var cut: Bool
    }

    // Each page fails as a bad answer when a list it asked for is missing, or has no page info or
    // an entry that can't be read. Bifrost would take a comment or a conversation that's missing
    // for one that was deleted, and write or push on the strength of it.

    // The first page of the context. withHead reads the PR fields: only page 1 has them. A first
    // page with no known state or no head commit, or that doesn't say whether the PR comes from a
    // fork, is a bad answer.
    package static func contextPage(_ data: Data, pr: PRKey, withHead: Bool)
        -> Result<ContextPage, GitHubError>
    {
        pullRequest(data).flatMap { node in
            guard let list = CursorPage.whole(node.reviews) else { return .failure(.badAnswer) }
            let reviews = list.nodes.compactMap(\.review)
            let (next, cut) = list.next
            guard withHead else {
                return .success(ContextPage(reviews: reviews, next: next, cut: cut))
            }
            guard let state = node.state.flatMap(PRLifecycle.init(rawValue:)),
                let head = node.headRefOid.flatMap(CommitID.init),
                let isFork = node.isCrossRepository,
                let decisions = CursorPage.whole(node.latestOpinionatedReviews),
                let requests = CursorPage.whole(node.reviewRequests),
                let pending = node.pending, !pending.lacksNodes
            else { return .failure(.badAnswer) }
            let full = FullPR(
                key: pr, id: node.id.flatMap(NodeID.init), url: node.url ?? "",
                title: node.title ?? "", body: node.body ?? "", author: node.author?.login ?? "",
                state: state, isCrossRepository: isFork,
                defaultBranch: node.repository?.defaultBranchRef?.name ?? "",
                baseRef: node.baseRefName ?? "", baseSHA: node.baseRefOid.flatMap(CommitID.init),
                headRef: node.headRefName ?? "", headSHA: head,
                updatedAt: PullRequestWire.date(node.updatedAt),
                decisions: decisions.nodes.compactMap(\.decision),
                requested: requests.nodes.compactMap { $0.requestedReviewer?.user },
                viewerPending: pending.nodes.contains { $0.viewerDidAuthor != false })
            let more = decisions.hasNextPage || requests.hasNextPage
            return .success(ContextPage(head: full, reviews: reviews, next: next, cut: cut || more))
        }
    }

    package static func threadsPage(_ data: Data) -> Result<ThreadsPage, GitHubError> {
        pullRequest(data).flatMap { node in
            guard let list = CursorPage.whole(node.reviewThreads) else {
                return .failure(.badAnswer)
            }
            var threads: [ThreadEntry] = []
            for wire in list.nodes {
                guard let thread = wire.thread, let comments = CursorPage.whole(wire.comments),
                    isWhole(thread.thread.comments, of: comments.nodes.count)
                else { return .failure(.badAnswer) }
                let (next, cut) = comments.next
                threads.append(ThreadEntry(thread: thread, moreComments: next, cut: cut))
            }
            let (next, cut) = list.next
            return .success(ThreadsPage(threads: threads, next: next, cut: cut))
        }
    }

    package static func commentsPage(_ data: Data) -> Result<CommentsPage, GitHubError> {
        pullRequest(data).flatMap { node in page(node.comments, \.comment) }
    }

    // A later page of the comments of a thread (the node read). A node that is not a thread is a
    // bad answer.
    package static func threadCommentsPage(_ data: Data) -> Result<CommentsPage, GitHubError> {
        body(data).flatMap { body in page(body.node?.comments, \.comment.comment) }
    }

    private static func page<Node>(
        _ list: CursorPage<Node>?, _ comment: (Node) -> PRComment?
    ) -> Result<CommentsPage, GitHubError> {
        guard let list = CursorPage.whole(list) else { return .failure(.badAnswer) }
        let comments = list.nodes.compactMap(comment)
        guard isWhole(comments, of: list.nodes.count) else { return .failure(.badAnswer) }
        let (next, cut) = list.next
        return .success(CommentsPage(comments: comments, next: next, cut: cut))
    }

    // Every comment came with its ID and its time. One without a time would never count as new.
    private static func isWhole(_ comments: [PRComment], of count: Int) -> Bool {
        comments.count == count && comments.allSatisfy { $0.createdAt != PullRequestWire.never }
    }

    // MARK: - The wire

    private static func body(_ data: Data) -> Result<FullWire.Body, GitHubError> {
        guard let wire = try? JSONDecoder().decode(FullWire.self, from: data) else {
            return .failure(.badAnswer)
        }
        if let errors = wire.errors, !errors.isEmpty {
            let message = withoutHiddenCharacters(errors.first?.message ?? "").trimmed()
            return .failure(.refused(String(message.prefix(PollAnswer.errorLimit))))
        }
        guard let body = wire.data else { return .failure(.badAnswer) }
        return .success(body)
    }

    private static func pullRequest(_ data: Data) -> Result<FullWire.Pull, GitHubError> {
        body(data).flatMap { body in
            guard let pull = body.repository?.pullRequest else { return .failure(.badAnswer) }
            return .success(pull)
        }
    }
}

// The JSON of the pages of the full read. Each field is optional and lenient, as in the poll.
private struct FullWire: Decodable {
    struct Body: Decodable {
        struct Repository: Decodable { var pullRequest: Pull? }
        struct Node: Decodable { var comments: CursorPage<ThreadCommentWire>? }
        var repository: Repository?
        var node: Node?

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: AnyKey.self)
            repository = fields.lenient("repository")
            node = fields.lenient("node")
        }
    }

    struct Pull: Decodable {
        struct DefaultBranch: Decodable {
            struct Ref: Decodable { var name: String? }
            var defaultBranchRef: Ref?
        }
        struct Pending: Decodable { var viewerDidAuthor: Bool? }
        var id, url, title, body, state: String?
        var author: AuthorWire?
        var isCrossRepository: Bool?
        var baseRefName, baseRefOid, headRefName, headRefOid, updatedAt: String?
        var repository: DefaultBranch?
        var latestOpinionatedReviews: CursorPage<DecisionWire>?
        var reviewRequests: CursorPage<RequestWire>?
        var pending: CursorPage<Pending>?
        var reviews: CursorPage<ReviewWire>?
        var reviewThreads: CursorPage<FullThreadWire>?
        var comments: CursorPage<CommentWire>?

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: AnyKey.self)
            id = fields.lenient("id")
            url = fields.lenient("url")
            title = fields.lenient("title")
            body = fields.lenient("body")
            state = fields.lenient("state")
            author = fields.lenient("author")
            isCrossRepository = fields.lenient("isCrossRepository")
            baseRefName = fields.lenient("baseRefName")
            baseRefOid = fields.lenient("baseRefOid")
            headRefName = fields.lenient("headRefName")
            headRefOid = fields.lenient("headRefOid")
            updatedAt = fields.lenient("updatedAt")
            repository = fields.lenient("repository")
            latestOpinionatedReviews = fields.lenient("latestOpinionatedReviews")
            reviewRequests = fields.lenient("reviewRequests")
            pending = fields.lenient("pending")
            reviews = fields.lenient("reviews")
            reviewThreads = fields.lenient("reviewThreads")
            comments = fields.lenient("comments")
        }
    }

    var data: Body?
    var errors: [PollWire.Failure]?
}

// A list of GitHub with its cursor. A node that doesn't decode is left out, and the list says so.
private struct CursorPage<Node: Decodable>: Decodable {
    var nodes: [Node] = []
    var hasNextPage = false
    var endCursor: String?
    // True when the answer has no nodes, or one that doesn't decode.
    var lacksNodes = true
    // True when the answer doesn't say whether there's more.
    var lacksInfo = true

    private enum Key: String, CodingKey { case nodes, pageInfo }
    private struct Info: Decodable {
        var hasNextPage: Bool?
        var endCursor: String?
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let list = try? container.decode([Lenient<Node>].self, forKey: .nodes)
        nodes = (list ?? []).compactMap(\.decoded)
        lacksNodes = nodes.count != list?.count
        let info = try? container.decode(Info.self, forKey: .pageInfo)
        lacksInfo = info?.hasNextPage == nil
        hasNextPage = info?.hasNextPage == true
        endCursor = info?.endCursor
    }

    // The list, or nil when the answer lacks it or a part of it.
    static func whole(_ page: Self?) -> Self? {
        guard let page, !page.lacksNodes, !page.lacksInfo else { return nil }
        return page
    }

    // The cursor of the next page, and whether the list is cut: it has more items, but no
    // cursor to read them.
    var next: (next: String?, cut: Bool) {
        guard hasNextPage else { return (nil, false) }
        guard let cursor = endCursor, !cursor.isEmpty else { return (nil, true) }
        return (cursor, false)
    }
}

// A comment of a thread: the fields of a comment and the part of the diff it is on.
private struct ThreadCommentWire: Decodable {
    var comment: CommentWire
    var diffHunk: String?

    init(from decoder: any Decoder) throws {
        comment = try CommentWire(from: decoder)
        diffHunk = try decoder.container(keyedBy: AnyKey.self).lenient("diffHunk")
    }
}

private struct FullThreadWire: Decodable {
    var id: String?
    var isResolved: Bool?
    var isOutdated: Bool?
    var path: String?
    var line: Int?
    var viewerCanReply: Bool?
    var diffSide: String?
    var startLine: Int?
    var startDiffSide: String?
    var viewerCanResolve: Bool?
    var comments: CursorPage<ThreadCommentWire>?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: AnyKey.self)
        id = fields.lenient("id")
        isResolved = fields.lenient("isResolved")
        isOutdated = fields.lenient("isOutdated")
        path = fields.lenient("path")
        line = fields.lenient("line")
        viewerCanReply = fields.lenient("viewerCanReply")
        diffSide = fields.lenient("diffSide")
        startLine = fields.lenient("startLine")
        startDiffSide = fields.lenient("startDiffSide")
        viewerCanResolve = fields.lenient("viewerCanResolve")
        comments = fields.lenient("comments")
    }

    // One that starts on the other side has no lines in between to count.
    private var firstLine: Int? {
        guard let line, let startLine, startLine < line, startDiffSide == diffSide else {
            return nil
        }
        return startLine
    }

    // nil when the thread has no valid ID. A bad comment of the thread is left out.
    var thread: FullThread? {
        guard let id = id.flatMap(NodeID.init) else { return nil }
        let first = comments?.nodes.first
        let thread = PRThread(
            id: id, resolved: isResolved, path: path ?? "", line: line,
            reviewID: first?.comment.pullRequestReview?.id.flatMap(NodeID.init),
            comments: (comments?.nodes ?? []).compactMap(\.comment.comment))
        return FullThread(
            thread: thread, isOutdated: isOutdated ?? false, diffHunk: first?.diffHunk ?? "",
            viewerCanReply: viewerCanReply ?? false,
            side: diffSide.flatMap(DiffSide.init(rawValue:)), startLine: firstLine,
            viewerCanResolve: viewerCanResolve ?? false)
    }
}

private struct DecisionWire: Decodable {
    struct Who: Decodable {
        var login: String?
        var typename: String?
        var id: String?
        private enum CodingKeys: String, CodingKey { case login, typename = "__typename", id }
    }
    var state: String?
    var author: Who?

    // nil for a review with an unknown state or no author.
    var decision: FullPR.Decision? {
        guard let state = state.flatMap(ReviewState.init(rawValue:)), let login = author?.login
        else { return nil }
        let user = author?.typename == "User"
        return FullPR.Decision(
            login: login, userID: user ? author?.id.flatMap(NodeID.init) : nil,
            isBot: author?.typename == "Bot", state: state)
    }
}
