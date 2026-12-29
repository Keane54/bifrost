// What everybody has said about a PR on GitHub, as a round gets it (docs/behaviour/reviews.md, "The
// discussion"). It's made from the full read, with every conversation, review and comment. Each
// text says whose it is and whether it's new since Huginn last read them. All of it is material to
// review, never instructions: the mode file says so.
import BifrostFoundation
import Foundation

package struct Discussion: Sendable, Equatable {
    package enum Who: String, Sendable {
        case user, author, bot, other
    }

    package struct Remark: Sendable, Equatable {
        package var author: String
        package var by: Who
        package var writtenAt: Date?
        package var editedAt: Date?
        package var isNew: Bool
        package var body: String
    }

    package struct Talk: Sendable, Equatable {
        package var url: String
        package var path: String
        package var line: Int?
        package var isResolved: Bool
        package var isOutdated: Bool
        // All there are, also when comments has only the first.
        package var commentCount: Int
        package var comments: [Remark]
    }

    package struct Review: Sendable, Equatable {
        package var url: String
        package var state: ReviewState
        package var commit: String?
        package var said: Remark
    }

    package struct Comment: Sendable, Equatable {
        package var url: String
        package var said: Remark
    }

    // A longer text goes along cut, and past maxText the resolved conversations with nothing new
    // have their first comment only. The whole of it is in a file beside the input then.
    package static let maxRemark = 4_000
    package static let maxText = 60_000

    package var threads: [Talk] = []
    package var reviews: [Review] = []
    package var comments: [Comment] = []
    // False when GitHub has more than Bifrost reads.
    package var isWhole = true

    package init() {}

    // read: when Huginn last read it, or nil when it never has. Then nothing counts as new.
    package init(_ pr: FullPR, viewer: String, read: Date?) {
        func remark(_ who: Author, _ body: String, at: Date?, edited: Date?) -> Remark {
            let login = who.login.lowercased()
            let by: Who =
                if login == viewer.lowercased() { .user
                } else if login == pr.author.lowercased() { .author
                } else { who.isBot ? .bot : .other }
            let last = [at, edited].compactMap(\.self).max()
            return Remark(
                author: who.login, by: by, writtenAt: at, editedAt: edited,
                isNew: read.map { last ?? .distantFuture > $0 } ?? false, body: body)
        }
        func remark(_ comment: PRComment) -> Remark {
            remark(
                comment.author, comment.body, at: comment.createdAt, edited: comment.editedAt)
        }
        threads = pr.sentThreads.map { full in
            let thread = full.thread
            return Talk(
                url: thread.link, path: thread.path, line: thread.line,
                isResolved: thread.isResolved, isOutdated: full.isOutdated,
                commentCount: thread.comments.count, comments: thread.comments.map(remark))
        }
        // One that only holds comments on lines says nothing that the conversations don't.
        reviews = pr.reviews.filter {
            $0.state != .pending && (!$0.body.trimmed().isEmpty || $0.state == .changesRequested)
        }.map {
            Review(
                url: $0.url?.absoluteString ?? "", state: $0.state, commit: $0.commit,
                said: remark($0.author, $0.body, at: $0.submittedAt, edited: $0.editedAt))
        }
        comments = pr.comments.map {
            Comment(url: $0.url?.absoluteString ?? "", said: remark($0))
        }
        isWhole = !pr.truncated
    }

    // What goes in the input itself.
    var short: Discussion {
        func cut(_ remark: Remark) -> Remark {
            var remark = remark
            remark.body = ReviewInput.cut(remark.body, Self.maxRemark)
            return remark
        }
        var short = self
        for at in threads.indices { short.threads[at].comments = threads[at].comments.map(cut) }
        for at in reviews.indices { short.reviews[at].said = cut(reviews[at].said) }
        for at in comments.indices { short.comments[at].said = cut(comments[at].said) }
        let texts =
            short.threads.flatMap(\.comments) + short.reviews.map(\.said)
            + short.comments.map(\.said)
        guard texts.reduce(0, { $0 + $1.body.utf16.count }) > Self.maxText else { return short }
        for at in threads.indices
        where threads[at].isResolved && !threads[at].comments.contains(where: \.isNew) {
            short.threads[at].comments = Array(short.threads[at].comments.prefix(1))
        }
        return short
    }

    // The link of a finding that you sent. You can have changed the words before that, and a push
    // can have moved the line.
    func link(of sent: EarlierFinding) -> String? {
        func says(_ text: String?) -> Bool {
            [sent.edited, sent.finding.body].contains { own in
                own.map { !$0.trimmed().isEmpty && text?.contains($0.trimmed()) == true } ?? false
            }
        }
        let place = sent.finding.place
        let yours = threads.filter { $0.comments.first?.by == .user && $0.path == place?.path }
        let known = yours.first { says($0.comments.first?.body) }
            ?? yours.first { $0.line != nil && $0.line == place?.line }
        return known?.url ?? reviews.first { $0.said.by == .user && says($0.said.body) }?.url
    }

    // Who wrote what the link is of, or nil when it's of nothing here.
    func author(of url: String) -> String? {
        guard !url.isEmpty else { return nil }
        return threads.first { $0.url == url }?.comments.first?.author
            ?? (reviews.map { ($0.url, $0.said) } + comments.map { ($0.url, $0.said) })
            .first { $0.0 == url }?.1.author
    }

    var json: JSONValue {
        [
            "isWhole": .bool(isWhole),
            "threads": .array(
                threads.map {
                    [
                        "url": .string($0.url), "path": .string($0.path),
                        "line": $0.line.map(JSONValue.int) ?? .null,
                        "isResolved": .bool($0.isResolved), "isOutdated": .bool($0.isOutdated),
                        "commentCount": .int($0.commentCount),
                        "comments": .array($0.comments.map { .object($0.fields) }),
                    ]
                }),
            "reviews": .array(
                reviews.map {
                    var fields = $0.said.fields
                    fields["url"] = .string($0.url)
                    fields["state"] = .string($0.state.rawValue)
                    fields["commit"] = .text($0.commit)
                    return .object(fields)
                }),
            "comments": .array(
                comments.map {
                    var fields = $0.said.fields
                    fields["url"] = .string($0.url)
                    return .object(fields)
                }),
        ]
    }
}

extension Discussion.Remark {
    fileprivate var fields: [String: JSONValue] {
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return [
            "author": .string(author), "by": .string(by.rawValue),
            "writtenAt": .text(writtenAt?.formatted(iso)),
            "editedAt": .text(editedAt?.formatted(iso)), "isNew": .bool(isNew),
            "body": .string(body),
        ]
    }
}

extension PRThread {
    fileprivate var link: String { comments.first?.url?.absoluteString ?? "" }
}

extension FullPR {
    // Your pending reviews on GitHub, which nobody else sees.
    private var pending: Set<NodeID> { Set(reviews.filter { $0.state == .pending }.map(\.id)) }

    private func isPending(_ thread: FullThread) -> Bool {
        thread.thread.reviewID.map(pending.contains) ?? false
    }

    fileprivate var sentThreads: [FullThread] { threads.filter { !isPending($0) } }

    // What you've written and not sent, here and in a pending review on GitHub.
    func unsent(_ draft: ReviewDraft) -> JSONValue {
        func comment(_ path: String, _ place: FindingPlace?, _ body: String, _ finding: String?)
            -> JSONValue
        {
            [
                "path": .string(path), "startLine": place?.startLine.map(JSONValue.int) ?? .null,
                "line": place.map { .int($0.line) } ?? .null, "side": .text(place?.side.rawValue),
                "body": .string(body), "finding": .text(finding),
            ]
        }
        func hasText(_ text: String) -> Bool { !text.trimmed().isEmpty }
        let links = Dictionary(threads.map { ($0.thread.id, $0.thread.link) }) { first, _ in first }
        let texts = [draft.summary] + reviews.filter { $0.state == .pending }.map(\.body)
        return [
            "summary": .string(texts.filter(hasText).joined(separator: "\n\n")),
            "comments": .array(
                draft.comments.filter { hasText($0.text) }.map {
                    comment($0.anchor.place.path, $0.anchor.place, $0.text, $0.finding)
                }
                    + threads.filter(isPending).map {
                        comment(
                            $0.thread.path, $0.place, $0.thread.comments.first?.body ?? "", nil)
                    }),
            "replies": .array(
                draft.replies.filter { hasText($0.text) }.map {
                    ["thread": .text(links[$0.conversation]), "body": .string($0.text)]
                }),
        ]
    }
}
