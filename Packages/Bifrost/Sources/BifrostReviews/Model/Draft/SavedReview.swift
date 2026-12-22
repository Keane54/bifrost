// What Bifrost saves of your own review of one PR (docs/behaviour/reviews.md, "What's saved of
// your review"): the text you typed in the Review panel with the draft you typed it against, text
// whose draft has gone, and the review that went to GitHub without an answer. ReviewFiles keeps
// one file for each PR, apart from state.json, because an older Bifrost drops a field of a PR that
// it doesn't know.
// - A file that lacks a part, or holds one of another form than this Bifrost knows, doesn't read,
//   as a guess could lose your text or send a review twice. A field Bifrost doesn't know stays, in
//   the submission and its operations too, and so does an operation of a kind or state it doesn't
//   know, which keeps the submission open.
// - Nothing here is ever sent by itself. Only a click in the Review panel sends the typed text.
import BifrostFoundation
import Foundation

package struct SavedReview: Sendable, Equatable {
    // The version of the file. A file of a later one is left alone.
    package static let version = 1

    // The text of the Review panel that you haven't sent, or nil.
    package var typed: TypedReview?
    // Texts you typed on a review that has gone since. They only show, until you delete them.
    package var earlier: [String] = []
    // The review that may have reached GitHub, or that a check found there.
    package var submission: Submission?
    // When a poll first said that the PR has closed or left every list, or nil while it's open.
    package var goneSince: Date?
    package private(set) var unknown = UnknownFields()

    package init() {}

    // True when the file holds nothing worth keeping.
    package var isEmpty: Bool {
        var rest = self
        rest.goneSince = nil
        return rest == SavedReview()
    }

    // True when nobody would miss anything in the file: it has no text you typed, no review that
    // may be on its way, and nothing that only a later Bifrost can read.
    package var isSpent: Bool {
        earlier.isEmpty && unknown.values.isEmpty && submission?.isSpent != false
            && typed?.isSpent != false
    }

    // Put the typed text with the texts whose draft has gone, so nothing you wrote is lost.
    package mutating func setAside() {
        earlier += typed?.texts ?? []
        typed = nil
    }

    // Why Bifrost leaves the file of a PR alone. It may hold a review that's on its way, so nothing
    // goes for the PR, and what you type there is kept only until Bifrost quits.
    package enum Shut: Sendable, Equatable {
        // A later version of Bifrost wrote it.
        case later
        // Bifrost can't read it, or can't move it out of the way.
        case unreadable

        package var message: String {
            switch self {
            case .later:
                "A newer Bifrost saved something for this pull request that this version can't "
                    + "read, so it can't keep what you type or send anything. Update Bifrost, or "
                    + "review on GitHub."
            case .unreadable:
                "Bifrost can't read what it saved for this pull request, so it can't keep what "
                    + "you type or send anything. Reopen Bifrost to try again, or review on GitHub."
            }
        }
    }

    // MARK: - The file

    package enum Read: Sendable, Equatable {
        case review(SavedReview)
        // The file is of a later version of Bifrost.
        case later
        case unreadable
    }

    package static func read(_ data: Data) -> Read {
        guard let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object,
            let version = fields["version"]?.wholeNumber, version >= 1
        else { return .unreadable }
        if version > Self.version { return .later }
        var review = SavedReview()
        if let typed = fields["typed"] {
            guard let typed = TypedReview(typed) else { return .unreadable }
            review.typed = typed
        }
        if let earlier = fields["earlier"] {
            guard let texts = earlier.texts else { return .unreadable }
            review.earlier = texts
        }
        if let submission = fields["submission"] {
            guard let submission = Submission(submission) else { return .unreadable }
            review.submission = submission
        }
        if let goneSince = fields["goneSince"] {
            guard let time = goneSince.time else { return .unreadable }
            review.goneSince = time
        }
        review.unknown = UnknownFields(
            fields, known: ["version", "pr", "typed", "earlier", "submission", "goneSince"])
        return .review(review)
    }

    package func json(_ pr: PRKey) -> JSONValue {
        var fields: [String: JSONValue] = [
            "version": .int(Self.version), "pr": .string(pr.text),
        ]
        fields["typed"] = typed?.json
        if !earlier.isEmpty { fields["earlier"] = .array(earlier.map(JSONValue.string)) }
        fields["submission"] = submission?.json
        if let goneSince { fields["goneSince"] = .time(goneSince) }
        return .object(unknown.merged(with: fields))
    }
}

// The text of the Review panel, with the draft it was typed against.
package struct TypedReview: Sendable, Equatable {
    // The suggestion the panel showed: which one it was, to tell it from a later one. The time is
    // in milliseconds, as in state.json, so it's the same before and after a restart.
    package struct Suggestion: Sendable, Equatable {
        package var value: Recommendation
        package var head: CommitID
        package var review: NodeID?
        package var at: Int

        package init(_ mark: RecommendationMark) {
            value = mark.value
            head = mark.headSHA
            review = mark.reviewID
            at = Int((mark.at.timeIntervalSince1970 * 1000).rounded())
        }
    }

    package enum Form: Sendable, Equatable {
        // The draft form: the draft as it was when the typing began, and each of its comments.
        case draft(OpenedDraft, [DraftCommentEdit])
        // The findings form: the ticked findings, by their place in the suggestion.
        case findings(Set<Int>)
    }

    package var suggestion: Suggestion
    package var summary: String
    package var form: Form
    package private(set) var unknown = UnknownFields()

    package init(_ mark: RecommendationMark, summary: String, form: Form) {
        suggestion = Suggestion(mark)
        self.summary = summary
        self.form = form
    }

    // Ticks alone aren't worth keeping once the PR has gone.
    fileprivate var isSpent: Bool { texts.isEmpty && unknown.values.isEmpty }

    // The texts you typed: the summary, and each comment you changed with its place above it.
    package var texts: [String] {
        var texts: [String] = []
        switch form {
        case .findings:
            texts = [summary]
        case .draft(let opened, let comments):
            if summary != opened.body { texts = [summary] }
            for comment in comments
            where !comment.removed && comment.text != opened.comments[comment.id] {
                texts.append("\(comment.place)\n\(comment.text)")
            }
        }
        return texts.filter { !$0.trimmed().isEmpty }
    }
}

// One click that sends a review, for as long as Bifrost can't be sure how it went. It's a list of
// operations, though a click has only one for now, so a later Bifrost can add replies.
package struct Submission: Sendable, Equatable {
    package struct Operation: Sendable, Equatable {
        // A state this Bifrost doesn't know keeps the submission open.
        package enum State: Sendable, Equatable {
            case waiting, sent, confirmed, failed, unsure
            case other(String)

            private static let names: [(State, String)] = [
                (.waiting, "waiting"), (.sent, "sent"), (.confirmed, "confirmed"),
                (.failed, "failed"), (.unsure, "unsure"),
            ]

            init(_ name: String) {
                self = Self.names.first { $0.1 == name }?.0 ?? .other(name)
            }

            var name: String {
                if case .other(let name) = self { return name }
                return Self.names.first { $0.0 == self }?.1 ?? ""
            }
        }

        package static let review = "review"

        package var id: String
        package var kind: String
        package var state: State
        // The review that went, or nil for a kind or a verdict this Bifrost doesn't know.
        package var verdict: ReviewEvent?
        package var sentAt: Date?
        fileprivate var unknown = UnknownFields()
        fileprivate var unknownContent = UnknownFields()
    }

    package var id: String
    package var clickedAt: Date
    // The login the review went out as.
    package var account: String
    package var commit: CommitID
    package var operations: [Operation]
    private var unknown = UnknownFields()

    // A review that is about to go to GitHub, as the account, on the commit.
    package init(_ verdict: ReviewEvent, account: String, commit: CommitID, at now: Date) {
        id = UUID().uuidString.lowercased()
        clickedAt = now
        self.account = account
        self.commit = commit
        operations = [
            Operation(
                id: UUID().uuidString.lowercased(), kind: Operation.review, state: .sent,
                verdict: verdict, sentAt: now)
        ]
    }

    // True while an operation may have reached GitHub, or isn't one this Bifrost can judge. No
    // review of the PR goes then.
    package var isOpen: Bool {
        operations.contains { $0.state != .confirmed && $0.state != .failed }
    }

    // The one review whose sending has to be settled by a read, or nil when this Bifrost can't
    // settle the submission by itself.
    package var unsettled: Operation? {
        guard operations.count == 1, let review = operations.first,
            review.kind == Operation.review, review.verdict != nil, review.sentAt != nil,
            review.state == .sent || review.state == .unsure
        else { return nil }
        return review
    }

    // True when a read settled it, and it holds nothing that only a later Bifrost can read.
    fileprivate var isSpent: Bool {
        !isOpen && unknown.values.isEmpty
            && operations.allSatisfy {
                $0.kind == Operation.review && $0.verdict != nil && $0.unknown.values.isEmpty
                    && $0.unknownContent.values.isEmpty
            }
    }

    // True when a read found the review on GitHub.
    package var isConfirmed: Bool {
        !operations.isEmpty && operations.allSatisfy { $0.state == .confirmed }
    }
}

// MARK: - The JSON of each part

extension JSONValue {
    fileprivate var texts: [String]? {
        guard let array else { return nil }
        let texts = array.compactMap(\.string)
        return texts.count == array.count ? texts : nil
    }

    // Every item made by make, or nil when it isn't a list or one of them doesn't read.
    fileprivate func every<Item>(_ make: (JSONValue) -> Item?) -> [Item]? {
        guard let array else { return nil }
        let items = array.compactMap(make)
        return items.count == array.count ? items : nil
    }
}

extension TypedReview {
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let summary = fields["summary"]?.string,
            let suggestion = fields["suggestion"].flatMap(Suggestion.init)
        else { return nil }
        if let draft = fields["draft"] {
            guard let form = Self.draft(draft) else { return nil }
            self.form = form
        } else {
            guard let ticked = fields["ticked"]?.every(\.wholeNumber) else { return nil }
            form = .findings(Set(ticked))
        }
        self.summary = summary
        self.suggestion = suggestion
        unknown = UnknownFields(fields, known: ["suggestion", "summary", "draft", "ticked"])
    }

    fileprivate var json: JSONValue {
        var fields: [String: JSONValue] = [
            "suggestion": suggestion.json, "summary": .string(summary),
        ]
        switch form {
        case .findings(let ticked):
            fields["ticked"] = .array(ticked.sorted().map(JSONValue.int))
        case .draft(let opened, let comments):
            fields["draft"] = [
                "review": .string(opened.review.text), "summary": .string(opened.body),
                "comments": .array(
                    comments.compactMap { comment in
                        opened.comments[comment.id].map { comment.json(was: $0) }
                    }),
            ]
        }
        return .object(unknown.merged(with: fields))
    }

    // The draft and its comments, each with the text GitHub had (was) and yours.
    private static func draft(_ value: JSONValue) -> Form? {
        guard let fields = value.object, let review = fields["review"]?.nodeID,
            let body = fields["summary"]?.string,
            let comments = fields["comments"]?.every({ item in
                item.object?["was"]?.string.flatMap { was in
                    DraftCommentEdit(item).map { ($0, was) }
                }
            })
        else { return nil }
        let was = Dictionary(comments.map { ($0.id, $1) }, uniquingKeysWith: { first, _ in first })
        return .draft(OpenedDraft(review: review, body: body, comments: was), comments.map(\.0))
    }
}

extension TypedReview.Suggestion {
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object,
            let mark = fields["value"]?.string.flatMap(Recommendation.init(rawValue:)),
            let head = fields["headSha"]?.commitID, let at = fields["at"]?.wholeNumber
        else { return nil }
        self.value = mark
        self.head = head
        self.at = at
        review = fields["reviewId"]?.nodeID
    }

    fileprivate var json: JSONValue {
        [
            "value": .string(value.rawValue), "headSha": .string(head.hex),
            "reviewId": .text(review?.text), "at": .int(at),
        ]
    }
}

extension DraftCommentEdit {
    // The hunk isn't saved: the open reads it again with the draft.
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.nodeID,
            let path = fields["path"]?.string, let text = fields["text"]?.string
        else { return nil }
        self.init(
            id: id, path: path, line: fields["line"]?.wholeNumber,
            startLine: fields["startLine"]?.wholeNumber, yours: fields["yours"]?.flag ?? false,
            text: text, removed: fields["removed"]?.flag ?? false)
    }

    fileprivate func json(was: String) -> JSONValue {
        [
            "id": .string(id.text), "path": .string(path), "line": line.map(JSONValue.int) ?? .null,
            "startLine": startLine.map(JSONValue.int) ?? .null, "yours": .bool(yours),
            "was": .string(was), "text": .string(text), "removed": .bool(removed),
        ]
    }
}

extension Submission {
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.string,
            let clickedAt = fields["clickedAt"]?.time, let account = fields["account"]?.string,
            let commit = fields["commit"]?.commitID,
            let operations = fields["operations"]?.every(Operation.init)
        else { return nil }
        self.id = id
        self.clickedAt = clickedAt
        self.account = account
        self.commit = commit
        self.operations = operations
        unknown = UnknownFields(
            fields, known: ["id", "clickedAt", "account", "commit", "operations"])
    }

    fileprivate var json: JSONValue {
        .object(
            unknown.merged(with: [
                "id": .string(id), "clickedAt": .time(clickedAt), "account": .string(account),
                "commit": .string(commit.hex), "operations": .array(operations.map(\.json)),
            ]))
    }
}

extension Submission.Operation {
    // The verdict sits in content, where the text of the review goes too. Bifrost reads what it
    // knows there, and an operation it can't make sense of keeps all its fields.
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.string,
            let kind = fields["kind"]?.string, let state = fields["state"]?.string
        else { return nil }
        self.init(id: id, kind: kind, state: State(state))
        let content = fields["content"]?.object
        verdict = content?["verdict"]?.string.flatMap(ReviewEvent.init(rawValue:))
        sentAt = fields["sentAt"]?.time
        var known: Set<String> = ["id", "kind", "state"]
        if let content, verdict != nil {
            known.insert("content")
            unknownContent = UnknownFields(content, known: ["verdict"])
        }
        if sentAt != nil { known.insert("sentAt") }
        unknown = UnknownFields(fields, known: known)
    }

    fileprivate var json: JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "kind": .string(kind), "state": .string(state.name),
        ]
        if let verdict {
            fields["content"] = .object(
                unknownContent.merged(with: ["verdict": .string(verdict.rawValue)]))
        }
        if let sentAt { fields["sentAt"] = .time(sentAt) }
        return .object(unknown.merged(with: fields))
    }
}
