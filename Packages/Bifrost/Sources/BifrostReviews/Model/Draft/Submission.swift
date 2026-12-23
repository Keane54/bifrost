// What one click sends to GitHub, for as long as Bifrost can't be sure how it went, as it's saved
// in the PR's file (SavedReview). A click in the Review panel sends the review of a run, and
// ReviewWrites settles that. One on your draft sends a list (SubmissionList).
import BifrostFoundation
import Foundation

// A review as it goes to GitHub, frozen at the click, so a later read can tell whether it's there.
package struct SentReview: Sendable, Equatable {
    package var verdict: ReviewEvent
    // The run it came from and the findings of it that went. nil for one of your draft.
    package var run: String?
    package var findings: [String]
    package var body: String
    package var comments: [DraftComment]
    // The comment of your draft that each of them was, in the same order.
    package var notes: [UUID]

    package init(
        _ verdict: ReviewEvent, run: String?, findings: [String], body: String,
        comments: [DraftComment], notes: [UUID] = []
    ) {
        self.verdict = verdict
        self.run = run
        self.findings = findings
        self.body = body
        self.comments = comments
        self.notes = notes
    }

    // True with no text and no comment: an approval with no text.
    package var isEmpty: Bool { body.trimmed().isEmpty && comments.isEmpty }
}

// A reply as it goes to GitHub, and the one of your draft that it was. lastSeen is that one's, so
// after a restart a question that came later still counts as new.
package struct SentReply: Sendable, Equatable {
    package var conversation: NodeID
    package var lastSeen: Date
    package var text: String
    package var draft: UUID
}

// One fix of a push: the commit Bifrost had of it then, and what the sheet shows of it, which is
// the first line of its message and its files.
package struct SentFix: Sendable, Equatable, Identifiable {
    package var id: NodeID
    package var commit: CommitID
    package var name: String
    package var paths: [String]

    package init(id: NodeID, commit: CommitID, name: String, paths: [String]) {
        self.id = id
        self.commit = commit
        self.name = name
        self.paths = paths
    }
}

// A push as it goes to GitHub: one commit on the head you've seen, with every fix of the draft in
// it (FixWork.putTogether). When GitHub signs, it makes the commit itself, and that one takes the
// place of `to` once it's there.
package struct SentPush: Sendable, Equatable {
    package var from: CommitID
    package var to: CommitID
    package var fixes: [SentFix]
    package var message: String
    package var paths: [String]
    // GitHub makes and signs the commit.
    package var isSigned: Bool

    package init(
        from: CommitID, to: CommitID, fixes: [SentFix], message: String, paths: [String],
        isSigned: Bool
    ) {
        self.from = from
        self.to = to
        self.fixes = fixes
        self.message = message
        self.paths = paths
        self.isSigned = isSigned
    }
}

// Somebody to ask for another look: the login the sheet shows, and the ID GitHub is asked with.
package struct AskedReviewer: Sendable, Hashable {
    package var login: String
    package var id: NodeID

    package init(login: String, id: NodeID) {
        self.login = login
        self.id = id
    }
}

// One click. The review of a run is one operation, and your draft can be several.
package struct Submission: Sendable, Equatable {
    package struct Operation: Sendable, Equatable {
        package enum Content: Sendable, Equatable {
            case push(SentPush)
            case reply(SentReply)
            case resolve(ResolveTick)
            case review(SentReview)
            // Ask these people to look again.
            case request([AskedReviewer])

            package var kind: String {
                switch self {
                case .push: "fixes"
                case .reply: "reply"
                case .resolve: "resolve"
                case .review: Operation.review
                case .request: "request"
                }
            }
        }

        // A state this Bifrost doesn't know keeps the submission open.
        package enum State: Sendable, Equatable {
            // It hasn't gone, or GitHub refused it.
            case notSent
            // On its way, or no read has settled it.
            case sent, unsure
            case confirmed
            // GitHub has it in your pending review, so only you can see it.
            case hidden
            // GitHub has it, but not as it was sent. Without an ID, GitHub has a review that may be
            // it.
            case differs
            case other(String)

            private static let names: [(State, String)] = [
                (.notSent, "notSent"), (.sent, "sent"), (.unsure, "unsure"),
                (.confirmed, "confirmed"), (.hidden, "hidden"), (.differs, "differs"),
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
        // What goes, or nil for a kind or a content this Bifrost doesn't know.
        package var content: Content?
        package var sentAt: Date?
        // The IDs of what you had there just before its first try, your reviews of the PR or the
        // comments of the conversation, so none of them is taken for it. nil until then. It stays
        // through every later try, as the first one can still turn up.
        package var before: [String]?
        // The ID in GitHub's answer, or nil without one. It's the only proof of which one it is.
        package var githubID: String?
        // GitHub's words when it refused it.
        package var reason: String?
        fileprivate var unknown = UnknownFields()
        fileprivate var unknownContent = UnknownFields()

        package var review: SentReview? {
            if case .review(let review)? = content { review } else { nil }
        }
        package var push: SentPush? {
            if case .push(let push)? = content { push } else { nil }
        }
    }

    // How long "it isn't there" has to hold before it's believed.
    package static let settleTime: TimeInterval = 30

    package var id: String
    package var clickedAt: Date
    // The login the review went out as.
    package var account: String
    package var commit: CommitID
    // The merge bases of the comparison that was on the screen, the branch the PR was for, and the
    // finished reviews of yours that you knew of. Only a list has them.
    package var mergeBases: [CommitID] = []
    package var target: String?
    package var known: [String] = []
    package var operations: [Operation]
    private var unknown = UnknownFields()

    // A review that is about to go to GitHub, as the account, on the commit.
    package init(
        _ review: SentReview, account: String, commit: CommitID, before: [String], at now: Date
    ) {
        id = UUID().uuidString.lowercased()
        clickedAt = now
        self.account = account
        self.commit = commit
        operations = [
            Operation(
                id: UUID().uuidString.lowercased(), kind: Operation.review, state: .sent,
                content: .review(review), sentAt: now, before: before)
        ]
    }

    // A list of which nothing has gone yet (SubmissionList).
    init(
        _ contents: [Operation.Content], account: String, commit: CommitID,
        mergeBases: [CommitID], target: String, known: [String], at now: Date
    ) {
        id = UUID().uuidString.lowercased()
        clickedAt = now
        self.account = account
        self.commit = commit
        self.mergeBases = mergeBases
        self.target = target
        self.known = known
        operations = contents.map { content in
            Operation(
                id: UUID().uuidString.lowercased(), kind: content.kind, state: .notSent,
                content: content)
        }
    }

    // The one old lines are lines of. The diff starts there.
    package var base: CommitID? { mergeBases.first }

    // What the review was about, for "since your review".
    var reviewedBase: ReviewedBase? {
        guard let target, !mergeBases.isEmpty else { return nil }
        return ReviewedBase(branch: target, mergeBases: mergeBases)
    }

    // The one review of a run, or nil for a list and for what this Bifrost doesn't know. All of
    // this below is about that one, as ReviewWrites sends and settles it.
    private var operation: Operation? {
        guard operations.count == 1, let only = operations.first, only.kind == Operation.review,
            only.review?.run != nil, only.sentAt != nil
        else { return nil }
        return switch only.state {
        case .sent, .unsure, .differs: only
        case .notSent, .confirmed, .hidden, .other: nil
        }
    }

    package var review: SentReview? { operation?.review }
    package var sentAt: Date? { operation?.sentAt }
    package var before: [String] { operation?.before ?? [] }

    // The ID GitHub gave the review, or nil while Bifrost doesn't know whether it's there.
    package var githubID: String? { operation?.githubID }

    // True when GitHub has the review, but it isn't what was sent.
    package var differs: Bool { operation?.state == .differs }

    // True while the review may have reached GitHub, or isn't one this Bifrost can judge, and for a
    // list until all of it is there. No review of the PR goes then.
    package var isOpen: Bool { operation == nil ? next != .done : githubID == nil }

    // True when no answer came, and GitHub has a new review of yours that isn't what was sent. It
    // can be this one, changed since, so only you can end the wait.
    package var isUnclear: Bool { isOpen && differs }

    // True while a read can still settle it.
    package var isUnsettled: Bool { operation != nil && (githubID == nil || !differs) }

    // No answer came for the review.
    package mutating func unanswered() { change { $0.state = .unsure } }

    // GitHub answered with the ID.
    package mutating func answered(_ id: String) { change { $0.githubID = id } }

    // GitHub has the review with the ID, but not as it was sent. With no ID, GitHub has one that
    // may be it.
    package mutating func differs(_ id: String?) {
        change {
            $0.githubID = id
            $0.state = .differs
        }
    }

    private mutating func change(_ change: (inout Operation) -> Void) {
        if operation != nil { change(&operations[0]) }
    }
}

// MARK: - The JSON of each part

extension Submission {
    init?(_ value: JSONValue) {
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
        var names: Set = ["id", "clickedAt", "account", "commit", "operations"]
        if let mergeBases = fields["mergeBases"]?.every(\.commitID) {
            self.mergeBases = mergeBases
            names.insert("mergeBases")
        }
        if let target = fields["target"]?.string {
            self.target = target
            names.insert("target")
        }
        if let known = fields["known"]?.every(\.string) {
            self.known = known
            names.insert("known")
        }
        unknown = UnknownFields(fields, known: names)
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "clickedAt": .time(clickedAt), "account": .string(account),
            "commit": .string(commit.hex), "operations": .array(operations.map(\.json)),
        ]
        if let target {
            fields["mergeBases"] = .array(mergeBases.map { .string($0.hex) })
            fields["target"] = .string(target)
            fields["known"] = .array(known.map(JSONValue.string))
        }
        return .object(unknown.merged(with: fields))
    }
}

extension Submission.Operation {
    // An operation that this Bifrost can't make sense of keeps all its fields.
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.string,
            let kind = fields["kind"]?.string, let state = fields["state"]?.string
        else { return nil }
        self.init(id: id, kind: kind, state: State(state))
        var known: Set<String> = ["id", "kind", "state"]
        if let raw = fields["content"]?.object, let content = Content(kind, raw) {
            self.content = content
            unknownContent = UnknownFields(raw, known: Set(content.fields.keys))
            known.insert("content")
        }
        if let sentAt = fields["sentAt"]?.time {
            self.sentAt = sentAt
            known.insert("sentAt")
        }
        if let before = fields["before"]?.every(\.string) {
            self.before = before
            known.insert("before")
        }
        if let githubID = fields["githubId"]?.string {
            self.githubID = githubID
            known.insert("githubId")
        }
        if let reason = fields["reason"]?.string {
            self.reason = reason
            known.insert("reason")
        }
        unknown = UnknownFields(fields, known: known)
    }

    fileprivate var json: JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "kind": .string(kind), "state": .string(state.name),
        ]
        if let content { fields["content"] = .object(unknownContent.merged(with: content.fields)) }
        if let sentAt { fields["sentAt"] = .time(sentAt) }
        if let before { fields["before"] = .array(before.map(JSONValue.string)) }
        if let githubID { fields["githubId"] = .string(githubID) }
        if let reason { fields["reason"] = .string(reason) }
        return .object(unknown.merged(with: fields))
    }
}

extension Submission.Operation.Content {
    // nil for a kind this Bifrost doesn't know, and for one that has something else in it.
    fileprivate init?(_ kind: String, _ fields: [String: JSONValue]) {
        switch kind {
        case "fixes":
            guard let from = fields["from"]?.commitID, let to = fields["to"]?.commitID,
                let fixes = fields["fixes"]?.every(SentFix.init), !fixes.isEmpty,
                let message = fields["message"]?.string,
                let paths = fields["paths"]?.every(\.string),
                let isSigned = fields["signed"]?.flag
            else { return nil }
            self = .push(
                SentPush(
                    from: from, to: to, fixes: fixes, message: message, paths: paths,
                    isSigned: isSigned))
        case "reply":
            guard let conversation = fields["conversation"]?.nodeID,
                let lastSeen = fields["lastSeen"]?.time, let text = fields["text"]?.string,
                let draft = fields["draft"]?.string.flatMap(UUID.init(uuidString:))
            else { return nil }
            self = .reply(
                SentReply(conversation: conversation, lastSeen: lastSeen, text: text, draft: draft))
        case "resolve":
            guard let conversation = fields["conversation"]?.nodeID,
                let lastSeen = fields["lastSeen"]?.time
            else { return nil }
            self = .resolve(ResolveTick(conversation: conversation, lastSeen: lastSeen))
        case Submission.Operation.review:
            guard let review = SentReview(fields) else { return nil }
            self = .review(review)
        case "request":
            let people = fields["people"]?.every { person -> AskedReviewer? in
                guard let login = person.object?["login"]?.string,
                    let id = person.object?["id"]?.nodeID
                else { return nil }
                return AskedReviewer(login: login, id: id)
            }
            guard let people, !people.isEmpty else { return nil }
            self = .request(people)
        default: return nil
        }
    }

    fileprivate var fields: [String: JSONValue] {
        switch self {
        case .push(let push):
            [
                "from": .string(push.from.hex), "to": .string(push.to.hex),
                "fixes": .array(push.fixes.map(\.json)), "message": .string(push.message),
                "paths": .array(push.paths.map(JSONValue.string)), "signed": .bool(push.isSigned),
            ]
        case .reply(let reply):
            [
                "conversation": .string(reply.conversation.text),
                "lastSeen": .time(reply.lastSeen), "text": .string(reply.text),
                "draft": .string(reply.draft.uuidString.lowercased()),
            ]
        case .resolve(let tick):
            [
                "conversation": .string(tick.conversation.text), "lastSeen": .time(tick.lastSeen),
            ]
        case .review(let review): review.fields
        case .request(let people):
            [
                "people": .array(
                    people.map { ["login": .string($0.login), "id": .string($0.id.text)] })
            ]
        }
    }
}

extension SentFix {
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["item"]?.nodeID,
            let commit = fields["commit"]?.commitID, let name = fields["name"]?.string,
            let paths = fields["paths"]?.every(\.string)
        else { return nil }
        self.init(id: id, commit: commit, name: name, paths: paths)
    }

    fileprivate var json: JSONValue {
        [
            "item": .string(id.text), "commit": .string(commit.hex), "name": .string(name),
            "paths": .array(paths.map(JSONValue.string)),
        ]
    }
}

extension SentReview {
    fileprivate init?(_ fields: [String: JSONValue]) {
        guard let verdict = fields["verdict"]?.string.flatMap(ReviewEvent.init(rawValue:)),
            let findings = fields["findings"]?.every(\.string),
            let body = fields["body"]?.string,
            let comments = fields["comments"]?.every(DraftComment.init)
        else { return nil }
        // One of these two is there, and it says which kind it is.
        let run = fields["run"]?.string
        let notes = fields["notes"]?.every { $0.string.flatMap(UUID.init(uuidString:)) }
        guard (run == nil) != (notes == nil) else { return nil }
        self.init(
            verdict, run: run, findings: findings, body: body, comments: comments,
            notes: notes ?? [])
    }

    fileprivate var fields: [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "verdict": .string(verdict.rawValue),
            "findings": .array(findings.map(JSONValue.string)), "body": .string(body),
            "comments": .array(comments.map(\.json)),
        ]
        if let run {
            fields["run"] = .string(run)
        } else {
            fields["notes"] = .array(notes.map { .string($0.uuidString.lowercased()) })
        }
        return fields
    }
}

extension DraftComment {
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let path = fields["path"]?.string,
            let line = fields["line"]?.wholeNumber,
            let side = fields["side"]?.string.flatMap(DiffSide.init(rawValue:)),
            let body = fields["body"]?.string
        else { return nil }
        let start = fields["startLine"]
        if let start, start.wholeNumber == nil { return nil }
        self.init(
            path: path, line: line, side: side, startLine: start?.wholeNumber, body: body)
    }

    fileprivate var json: JSONValue {
        var fields: [String: JSONValue] = [
            "path": .string(path), "line": .int(line), "side": .string(side.rawValue),
            "body": .string(body),
        ]
        if let startLine { fields["startLine"] = .int(startLine) }
        return .object(fields)
    }
}
