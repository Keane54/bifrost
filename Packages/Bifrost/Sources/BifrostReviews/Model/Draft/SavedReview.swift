// What Bifrost saves of your own review of one PR (docs/behaviour/reviews.md, "What's saved of
// your review"): your draft, the files you've viewed and the line you left, the results of its
// review rounds with what you did to them, text whose review has gone, and the review that went to
// GitHub without an answer. ReviewFiles keeps one file for each PR, apart from state.json, because
// an older Bifrost drops a field of a PR that it doesn't know.
// - A file that lacks a part, or holds one of another form than this Bifrost knows, doesn't read,
//   as a guess could lose your text or send a review twice. A field Bifrost doesn't know stays, in
//   each run, finding, submission and operation too. A run that doesn't read stays as it is, and
//   an operation of a kind or state it doesn't know keeps the submission open.
// - Nothing here is ever sent by itself. Only a click in the Review panel sends a review.
import BifrostFoundation
import Foundation

package struct SavedReview: Sendable, Equatable {
    // The version of the file. A file of a later one is left alone.
    package static let version = 1

    // Everything you've typed for GitHub and not sent.
    package var draft = ReviewDraft()
    // The files you've viewed, by path.
    package var viewed: [String: ViewedMark] = [:]
    // The line you left.
    package var place: LinePlace?
    // The results of the review rounds, oldest first.
    package private(set) var runs: [ReviewRun] = []
    // Texts you typed on a review that has gone since. They only show, until you delete them.
    package var earlier: [String] = []
    // The review that may have reached GitHub, or that differs from what you sent.
    package var submission: Submission?
    // When a poll first said that the PR has closed or left every list, or nil while it's open.
    package var goneSince: Date?
    // The runs that this Bifrost can't read, as they are in the file.
    private var unreadRuns: [JSONValue] = []
    // The marks of viewed files, and the line you left, that hold something this Bifrost doesn't
    // know. Each stays as it is in the file until you change it.
    private var oddViewed: [String: JSONValue] = [:]
    private var oddPlace: JSONValue?
    package private(set) var unknown = UnknownFields()

    package init() {}

    // True when the file holds nothing worth keeping.
    package var isEmpty: Bool {
        var rest = self
        rest.goneSince = nil
        return rest == SavedReview()
    }

    // True when nothing in the file would be missed: no text you typed, no review that may be on
    // its way, and nothing that only a later Bifrost can read. Nobody misses which files they'd
    // viewed of a PR that's gone.
    package var isSpent: Bool {
        draft.isSpent && earlier.isEmpty && submission == nil && unreadRuns.isEmpty
            && unknown.values.isEmpty && runs.allSatisfy(\.isSpent)
    }

    // The run that left the mark. A mark from before the runs has none, so this makes one from it.
    // nil when that isn't safe, as the file has a run this Bifrost can't read: it may be this one,
    // with what you typed and what already went.
    package func run(of mark: RecommendationMark) -> ReviewRun? {
        runs.last { $0.matches(mark) } ?? (unreadRuns.isEmpty ? ReviewRun(mark) : nil)
    }

    // Save the run: in the place of the one with its ID, or beside the others.
    package mutating func keep(_ run: ReviewRun) {
        if let index = runs.firstIndex(where: { $0.id == run.id }) {
            runs[index] = run
        } else {
            runs.append(run)
        }
    }

    // Save the result of a round. A result that's here already keeps what you did to it.
    package mutating func add(_ run: ReviewRun) {
        if !runs.contains(where: { $0.id == run.id }) { runs.append(run) }
    }

    // The texts you typed that aren't in the run the panel shows.
    package func earlierTexts(besides shown: ReviewRun?) -> [String] {
        earlier + runs.filter { $0.id != shown?.id }.flatMap(\.typedTexts)
    }

    package mutating func deleteEarlier(besides shown: ReviewRun?) {
        earlier = []
        for index in runs.indices where runs[index].id != shown?.id { runs[index].deleteTyped() }
    }

    // A review is about to go. If there's still a record of the one before it, GitHub has that one,
    // but not as it was sent or nobody could compare it.
    package mutating func send(_ next: Submission) {
        submittedUnseen()
        submission = next
    }

    // GitHub has the review of the submission, but no read found it there as it was sent, so your
    // words may be nowhere else. Its findings count as gone, and what you typed of it stays as
    // earlier text. A text that didn't go is still in the run.
    package mutating func submittedUnseen() {
        let run = submission?.review?.run
        func typed() -> [String] { runs.first { $0.id == run }?.typedTexts ?? [] }
        let before = typed()
        submitted()
        let left = typed()
        earlier += before.filter { !left.contains($0) }
    }

    // GitHub has the review of the submission as it was sent, so it's done. When its run may be one
    // this Bifrost can't read, nothing can say there what went. The record then stays, so a later
    // Bifrost that does read it doesn't offer the review again.
    package mutating func submitted() {
        if let review = submission?.review {
            if let run = runs.firstIndex(where: { $0.id == review.run }) {
                runs[run].submitted(Set(review.findings))
            } else if !unreadRuns.isEmpty {
                return
            }
        }
        submission = nil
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
        if let runs = fields["runs"] {
            guard let runs = runs.array else { return .unreadable }
            for value in runs {
                if let run = ReviewRun(value) {
                    review.runs.append(run)
                } else {
                    review.unreadRuns.append(value)
                }
            }
        }
        if let earlier = fields["earlier"] {
            guard let texts = earlier.every(\.string) else { return .unreadable }
            review.earlier = texts
        }
        if let draft = fields["draft"] {
            guard let draft = ReviewDraft(draft) else { return .unreadable }
            review.draft = draft
        }
        // Neither of these holds anything you typed, so one that doesn't read costs no more than
        // itself.
        for (path, value) in fields["viewed"]?.object ?? [:] {
            let mark = ViewedMark(value)
            review.viewed[path] = mark
            if mark?.json != value { review.oddViewed[path] = value }
        }
        review.place = fields["place"].flatMap(LinePlace.init)
        if review.place?.json != fields["place"] { review.oddPlace = fields["place"] }
        // A build from before the runs kept the texts of the panel by themselves.
        let typed = fields["typed"].flatMap(Self.typedTexts)
        review.earlier += typed ?? []
        if let submission = fields["submission"] {
            guard let submission = Submission(submission) else { return .unreadable }
            review.submission = submission
        }
        // It only serves the clean-up, so one that doesn't read starts the time again.
        review.goneSince = fields["goneSince"]?.time
        var known: Set = [
            "version", "pr", "draft", "place", "runs", "earlier", "submission", "goneSince",
        ]
        if typed != nil { known.insert("typed") }
        if fields["viewed"]?.object != nil { known.insert("viewed") }
        review.unknown = UnknownFields(fields, known: known)
        return .review(review)
    }

    // The summary and each comment you'd changed, with its place above it. nil when it doesn't
    // read.
    private static func typedTexts(_ value: JSONValue) -> [String]? {
        guard let fields = value.object, let summary = fields["summary"]?.string else { return nil }
        let draft = fields["draft"]?.object
        var texts = summary == draft?["summary"]?.string ? [] : [summary]
        for comment in draft?["comments"]?.array ?? [] {
            guard let comment = comment.object, let path = comment["path"]?.string,
                let text = comment["text"]?.string
            else { return nil }
            // One you edited and then took out counts too, as you could still bring it back.
            if text == comment["was"]?.string { continue }
            let line = comment["line"]?.wholeNumber.map { " line \($0)" } ?? ""
            texts.append("\(path)\(line)\n\(text)")
        }
        return texts.filter { !$0.trimmed().isEmpty }
    }

    package func json(_ pr: PRKey) -> JSONValue {
        var fields: [String: JSONValue] = [
            "version": .int(Self.version), "pr": .string(pr.text),
        ]
        if draft != ReviewDraft() { fields["draft"] = draft.json }
        // An odd one is written back as it was read, unless you've changed it since.
        var viewed = oddViewed.filter { ViewedMark($0.value) == self.viewed[$0.key] }
        viewed.merge(self.viewed.mapValues(\.json)) { odd, _ in odd }
        if !viewed.isEmpty { fields["viewed"] = .object(viewed) }
        let isOdd = oddPlace.map { LinePlace($0) == place } ?? false
        fields["place"] = isOdd ? oddPlace : place?.json
        let runs = unreadRuns + runs.map(\.json)
        if !runs.isEmpty { fields["runs"] = .array(runs) }
        if !earlier.isEmpty { fields["earlier"] = .array(earlier.map(JSONValue.string)) }
        fields["submission"] = submission?.json
        if let goneSince { fields["goneSince"] = .time(goneSince) }
        return .object(unknown.merged(with: fields))
    }
}

// A review as it goes to GitHub, frozen at the click, so a later read can tell whether it's there.
package struct SentReview: Sendable, Equatable {
    package var verdict: ReviewEvent
    // The run it came from and the findings of it that went.
    package var run: String
    package var findings: [String]
    package var body: String
    package var comments: [DraftComment]

    package init(
        _ verdict: ReviewEvent, run: String, findings: [String], body: String,
        comments: [DraftComment]
    ) {
        self.verdict = verdict
        self.run = run
        self.findings = findings
        self.body = body
        self.comments = comments
    }

    // True with no text and no comment: an approval with no text.
    package var isEmpty: Bool { body.trimmed().isEmpty && comments.isEmpty }
}

// One click that sends a review, for as long as Bifrost can't be sure how it went. It's a list of
// operations, though a click has only one for now, so a later Bifrost can add replies.
package struct Submission: Sendable, Equatable {
    package struct Operation: Sendable, Equatable {
        // A state this Bifrost doesn't know keeps the submission open.
        package enum State: Sendable, Equatable {
            // On its way, or no read has settled it.
            case sent, unsure
            // GitHub has it, but not as it was sent. Without an ID, GitHub has a review that may be
            // it.
            case differs
            case other(String)

            private static let names: [(State, String)] = [
                (.sent, "sent"), (.unsure, "unsure"), (.differs, "differs"),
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
        // The review that went, or nil for a kind or a content this Bifrost doesn't know.
        package var review: SentReview?
        package var sentAt: Date?
        // The IDs of your reviews on the PR just before it went, so none of them is taken for it.
        package var before: [String] = []
        // The ID in GitHub's answer, or nil without one. It's the only proof of which one it is.
        package var githubID: String?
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
                review: review, sentAt: now, before: before)
        ]
    }

    // The one review of the submission, or nil when this Bifrost can't settle it by itself.
    private var operation: Operation? {
        guard operations.count == 1, let only = operations.first, only.kind == Operation.review,
            only.review != nil, only.sentAt != nil
        else { return nil }
        if case .other = only.state { return nil }
        return only
    }

    package var review: SentReview? { operation?.review }
    package var sentAt: Date? { operation?.sentAt }
    package var before: [String] { operation?.before ?? [] }

    // The ID GitHub gave the review, or nil while Bifrost doesn't know whether it's there.
    package var githubID: String? { operation?.githubID }

    // True when GitHub has the review, but it isn't what was sent.
    package var differs: Bool { operation?.state == .differs }

    // True while the review may have reached GitHub, or isn't one this Bifrost can judge. No
    // review of the PR goes then.
    package var isOpen: Bool { operation == nil || githubID == nil }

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

extension JSONValue {
    // Every item made by make, or nil when it isn't a list or one of them doesn't read.
    func every<Item>(_ make: (JSONValue) -> Item?) -> [Item]? {
        guard let array else { return nil }
        let items = array.compactMap(make)
        return items.count == array.count ? items : nil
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
    // An operation that this Bifrost can't make sense of keeps all its fields.
    fileprivate init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.string,
            let kind = fields["kind"]?.string, let state = fields["state"]?.string
        else { return nil }
        self.init(id: id, kind: kind, state: State(state))
        var known: Set<String> = ["id", "kind", "state"]
        if let content = fields["content"]?.object, let review = SentReview(content) {
            self.review = review
            unknownContent = UnknownFields(
                content, known: ["verdict", "run", "findings", "body", "comments"])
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
        unknown = UnknownFields(fields, known: known)
    }

    fileprivate var json: JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "kind": .string(kind), "state": .string(state.name),
        ]
        if let review { fields["content"] = .object(unknownContent.merged(with: review.fields)) }
        if let sentAt {
            fields["sentAt"] = .time(sentAt)
            fields["before"] = .array(before.map(JSONValue.string))
        }
        if let githubID { fields["githubId"] = .string(githubID) }
        return .object(unknown.merged(with: fields))
    }
}

extension SentReview {
    fileprivate init?(_ fields: [String: JSONValue]) {
        guard let verdict = fields["verdict"]?.string.flatMap(ReviewEvent.init(rawValue:)),
            let run = fields["run"]?.string, let findings = fields["findings"]?.every(\.string),
            let body = fields["body"]?.string,
            let comments = fields["comments"]?.every(DraftComment.init)
        else { return nil }
        self.init(verdict, run: run, findings: findings, body: body, comments: comments)
    }

    fileprivate var fields: [String: JSONValue] {
        [
            "verdict": .string(verdict.rawValue), "run": .string(run),
            "findings": .array(findings.map(JSONValue.string)), "body": .string(body),
            "comments": .array(comments.map(\.json)),
        ]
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
