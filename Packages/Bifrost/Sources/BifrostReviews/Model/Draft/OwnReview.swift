// A finished review of yours as GitHub gives it (DraftQueries.ownReviews), to tell whether a review
// that Bifrost sent is there as it was sent. Only its ID in GitHub's answer proves which one it is.
// Without an answer, it's one that wasn't there just before the send, on the same commit and with
// the same content, never one that's only as old.
import BifrostFoundation
import Foundation

package struct OwnReview: Sendable, Equatable {
    package struct Comment: Sendable, Hashable {
        package var path: String
        package var line: Int?
        package var startLine: Int?
        package var body: String

        package init(path: String, line: Int?, startLine: Int? = nil, body: String) {
            self.path = path
            self.line = line
            self.startLine = startLine == line ? nil : startLine
            self.body = OwnReview.plain(body)
        }
    }

    package var id: String
    package var state: ReviewState
    package var commit: String?
    package var submittedAt: Date?
    package var body: String
    // nil when the read didn't get every comment.
    package var comments: [Comment]?
    // True for the review GitHub makes for a reply (ReviewAnswer.isReply).
    package var isReply: Bool

    package init(
        id: String, state: ReviewState, commit: String?, submittedAt: Date? = nil, body: String,
        comments: [Comment]?, isReply: Bool = false
    ) {
        self.id = id
        self.state = state
        self.commit = commit
        self.submittedAt = submittedAt
        self.body = body
        self.comments = comments
        self.isReply = isReply
    }

    // One review of the answer, or nil when it lacks a part.
    init?(_ node: [String: JSONValue]) {
        guard let id = node["id"]?.string,
            let state = node["state"]?.string.flatMap(ReviewState.init(rawValue:)),
            let body = node["body"]?.string, let list = node["comments"]?.object,
            let total = list["totalCount"]?.wholeNumber
        else { return nil }
        // The lines on the commit of the review: line moves with the PR, originalLine doesn't.
        let nodes = node["comments"].nodes
        let comments = nodes.compactMap { item -> Comment? in
            guard let path = item["path"]?.string, let body = item["body"]?.string else {
                return nil
            }
            return Comment(
                path: path, line: item["originalLine"]?.wholeNumber,
                startLine: item["originalStartLine"]?.wholeNumber, body: body)
        }
        self.init(
            id: id, state: state, commit: node["commit"]?.object?["oid"]?.string,
            submittedAt: node["submittedAt"]?.string.flatMap { try? Date($0, strategy: .iso8601) },
            body: body, comments: comments.count == total ? comments : nil,
            isReply: nodes.count == total && ReviewAnswer.isReply(node))
    }

    // True for a review that's surely one you wrote. A comment with no text may be a reply when its
    // comments couldn't all be read.
    var isReal: Bool {
        if state == .pending || isReply { return false }
        return state != .commented || !Self.plain(body).isEmpty || comments?.isEmpty == false
    }

    // A single comment and not a review of the whole PR, unless Bifrost sent it.
    var isRemark: Bool { ReviewAnswer.isRemark(state, body, comments: comments?.count) }

    // What the review did, or nil for one that was dismissed since.
    package var verdict: ReviewVerdict? {
        switch state {
        case .approved: .approve
        case .changesRequested: .requestChanges
        case .commented: .comment
        case .dismissed, .pending: nil
        }
    }

    // True when this can be a review sent on the commit that somebody changed on GitHub since.
    // GitHub can lose the commit of a review, and a reply is never one that Bifrost sent.
    package func mayBeSent(on commit: CommitID) -> Bool {
        !isReply && (self.commit == nil || self.commit == commit.hex)
    }

    // Whether this is the sent review on the commit: its verdict, its summary, and each comment
    // with its place and its text, in any order. nil when the read didn't get all of it. GitHub's
    // answer has no side of the diff, so the side isn't compared.
    package func matches(_ sent: SentReview, on commit: CommitID) -> Bool? {
        let states: [ReviewState] =
            switch sent.verdict {
            // GitHub keeps no trace of the verdict of a review that was dismissed since.
            case .approve: [.approved, .dismissed]
            case .requestChanges: [.changesRequested, .dismissed]
            case .comment: [.commented]
            }
        guard self.commit == commit.hex, states.contains(state),
            Self.plain(body) == Self.plain(sent.body)
        else { return false }
        guard let comments else { return nil }
        func counts(_ comments: [Comment]) -> [Comment: Int] {
            comments.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        let expected = sent.comments.map {
            Comment(path: $0.path, line: $0.line, startLine: $0.startLine, body: $0.body)
        }
        return counts(comments) == counts(expected)
    }

    // The text with one kind of line end and no white space at its end, which is all that GitHub
    // is taken to change. Any other difference counts.
    static func plain(_ text: String) -> String {
        var text = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }
}
