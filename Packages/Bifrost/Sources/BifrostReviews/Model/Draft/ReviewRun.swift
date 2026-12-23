// The result of one review round as Bifrost keeps it on this Mac (docs/behaviour/reviews.md,
// "What's saved of your review"): the suggestion with its summary, and each finding with what you
// did to it. A round only ever saves one of these, and nothing in it goes to GitHub until you click
// Comment, Request changes or Approve in the Review panel.
// - A new round adds a run beside the old ones, so nothing you edited or chose is replaced.
// - A run doesn't read without all its parts, as a guess could lose your text. Fields and finding
//   states that this Bifrost doesn't know stay as they are.
import BifrostFoundation
import Foundation

// One finding of a run, with the agent's text and what you did to it.
package struct SavedFinding: Sendable, Equatable, Identifiable {
    package enum State: Sendable, Equatable {
        // Private: it only shows in Bifrost.
        case open
        // You don't want it.
        case dismissed
        // It goes with the review you send next.
        case included
        // It went with a review.
        case submitted
        // You made a comment of it in your draft, and it only goes as that. It stays this once the
        // comment is sent, and only deleting the comment opens it again.
        case drafted
        // A state of a later Bifrost. It's never sent.
        case other(String)

        private static let names: [(State, String)] = [
            (.open, "open"), (.dismissed, "dismissed"), (.included, "included"),
            (.submitted, "submitted"), (.drafted, "drafted"),
        ]

        init(_ name: String) {
            self = Self.names.first { $0.1 == name }?.0 ?? .other(name)
        }

        var name: String {
            if case .other(let name) = self { return name }
            return Self.names.first { $0.0 == self }?.1 ?? ""
        }
    }

    package let id: String
    // The finding as the agent wrote it, with its place on the commit of the run.
    package let finding: Finding
    // The text of its lines on that commit, or nil when the diff of the round didn't show them.
    package let lines: String?
    // Your text in place of the agent's, or nil.
    package var edited: String?
    package var state: State
    fileprivate var unknown = UnknownFields()

    // The bug and minor findings start in the review, the nits don't.
    package init(id: String, _ finding: Finding, lines: String? = nil) {
        self.id = id
        self.finding = finding
        self.lines = lines
        state = finding.kind == .nit ? .open : .included
    }

    // Its text went, or it's in your draft, so nothing here is left to send.
    var isTaken: Bool { state == .submitted || state == .drafted }

    // What goes into your draft's summary of one about the whole pull request. nil with no text.
    package var summaryText: String? {
        let text = Attribution.strip(current.body).trimmed()
        return text.isEmpty ? nil : text
    }

    // The finding with your text, which is what a review sends.
    package var current: Finding {
        var finding = finding
        finding.body = edited ?? finding.body
        return finding
    }
}

package struct ReviewRun: Sendable, Equatable, Identifiable {
    // The token of the round, so a round that ends twice saves its result once.
    package let id: String
    // The commit the agent reviewed. The place of each finding is on it.
    package let commit: CommitID
    // The base at that moment, which an approval needs (ApproveGuard.isWhole). nil when the round
    // didn't have it.
    package let base: ReviewedBase?
    package let at: Date
    package let verdict: Recommendation
    package let reason: String
    package let note: String
    // The summary the agent suggests, and yours in place of it, or nil.
    package let summary: String
    package var editedSummary: String?
    package var findings: [SavedFinding]
    // True once a review of this run went.
    package private(set) var sent = false
    private var unknown = UnknownFields()

    // The result of a round on the commit. diff is the text of the diff of the round.
    package init(
        _ outcome: ReviewOutcome, id: String, commit: CommitID, at: Date, diff: String,
        base: ReviewedBase? = nil
    ) {
        self.id = id
        self.commit = commit
        self.base = base
        self.at = at
        verdict = outcome.recommendation
        reason = outcome.reason
        note = outcome.note
        summary = outcome.summary
        findings = outcome.findings.enumerated().map { index, finding in
            SavedFinding(
                id: "\(id)-\(index)", finding,
                lines: finding.place.flatMap { DiffLines.text(diff, at: $0) })
        }
    }

    // The run of a mark that an earlier Bifrost left, which saved no run. The mark has no summary.
    package init(_ mark: RecommendationMark) {
        let id = "mark-\(Self.time(mark.at))"
        self.id = id
        commit = mark.headSHA
        base = nil
        at = mark.at
        verdict = mark.value
        reason = mark.why
        note = mark.note
        summary = ""
        findings = mark.findings.enumerated().map { SavedFinding(id: "\(id)-\($0)", $1) }
    }

    // True when the mark in state.json is the one this run left. The time is in milliseconds, as
    // in both files, so it's the same before and after a restart.
    package func matches(_ mark: RecommendationMark) -> Bool {
        commit == mark.headSHA && verdict == mark.value && Self.time(at) == Self.time(mark.at)
    }

    private static func time(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 * 1000).rounded())
    }

    // The summary as a review sends it.
    package var currentSummary: String { editedSummary ?? summary }

    // The findings that go with the next review.
    package var included: [SavedFinding] { findings.filter { $0.state == .included } }

    // True when nobody would miss the run once its PR has gone. Until a review of it went, anything
    // you did to it counts: a text, a tick, a dismissal. After that only a text does. A part that
    // only a later Bifrost can read always counts. A finding you added to your draft doesn't,
    // as the draft has it.
    package var isSpent: Bool {
        var untouched = self
        untouched.unknown = UnknownFields()
        if !sent { untouched.editedSummary = nil }
        for index in findings.indices {
            let finding = findings[index]
            untouched.findings[index] = SavedFinding(
                id: finding.id, finding.finding, lines: finding.lines)
            if case .other = finding.state { return false }
            if sent || finding.state == .drafted {
                untouched.findings[index].state = finding.state
                if finding.isTaken { untouched.findings[index].edited = finding.edited }
            }
        }
        return self == untouched && typedTexts.isEmpty
    }

    // The texts you typed that neither a review nor your draft has taken: your summary, then each
    // finding you changed, with its place above it.
    package var typedTexts: [String] {
        var texts = [editedSummary].compactMap { $0 }
        for finding in findings where !finding.isTaken {
            guard let edited = finding.edited else { continue }
            texts.append("\(finding.finding.placeText)\n\(edited)")
        }
        return texts.filter { !$0.trimmed().isEmpty }
    }

    // True when an approval with no text would leave out something you did: a nit you ticked, or a
    // text you typed.
    package var hasMoreToSend: Bool {
        !typedTexts.isEmpty || included.contains { $0.finding.kind == .nit }
    }

    // Drop the texts you typed.
    package mutating func deleteTyped() {
        editedSummary = nil
        for index in findings.indices where !findings[index].isTaken {
            findings[index].edited = nil
        }
    }

    // The review with these findings and the summary went, so they don't go again.
    package mutating func submitted(_ sent: Set<String>) {
        for index in findings.indices where sent.contains(findings[index].id) {
            findings[index].state = .submitted
        }
        self.sent = true
        editedSummary = ""
    }
}

// MARK: - The JSON

extension ReviewRun {
    init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.string,
            let commit = fields["commit"]?.commitID, let at = fields["at"]?.time,
            let verdict = fields["verdict"]?.string.flatMap(Recommendation.init(rawValue:)),
            let reason = fields["reason"]?.string, let note = fields["note"]?.string,
            let summary = fields["summary"]?.string,
            let findings = fields["findings"]?.every(SavedFinding.init)
        else { return nil }
        if let edited = fields["editedSummary"] {
            guard let text = edited.string else { return nil }
            editedSummary = text
        }
        if let value = fields["sent"] {
            guard let flag = value.flag else { return nil }
            sent = flag
        }
        self.id = id
        self.commit = commit
        base = fields["base"].flatMap(ReviewedBase.init)
        self.at = at
        self.verdict = verdict
        self.reason = reason
        self.note = note
        self.summary = summary
        self.findings = findings
        var known: Set = [
            "id", "commit", "at", "verdict", "reason", "note", "summary", "editedSummary",
            "findings", "sent",
        ]
        // A base that doesn't read stays in the file as it is.
        if base != nil { known.insert("base") }
        unknown = UnknownFields(fields, known: known)
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "commit": .string(commit.hex), "at": .time(at),
            "verdict": .string(verdict.rawValue), "reason": .string(reason),
            "note": .string(note), "summary": .string(summary),
            "findings": .array(findings.map(\.json)),
        ]
        if let editedSummary { fields["editedSummary"] = .string(editedSummary) }
        if sent { fields["sent"] = true }
        if let base { fields["base"] = base.json }
        return .object(unknown.merged(with: fields))
    }
}

extension SavedFinding {
    // The place and the agent's text have the names they have in state.json (Finding).
    init?(_ value: JSONValue) {
        var dropped = DroppedFields()
        guard let fields = value.object, let id = fields["id"]?.string,
            let state = fields["state"]?.string,
            let finding = Finding(stored: value, dropped: &dropped)
        else { return nil }
        for key in ["lines", "edited"] where fields[key] != nil {
            guard fields[key]?.string != nil else { return nil }
        }
        self.id = id
        self.finding = finding
        self.state = State(state)
        lines = fields["lines"]?.string
        edited = fields["edited"]?.string
        unknown = UnknownFields(
            fields,
            known: [
                "id", "state", "lines", "edited", "kind", "body", "onDiff", "path", "line", "side",
                "startLine",
            ])
    }

    var json: JSONValue {
        var fields = finding.stored.object ?? [:]
        fields["id"] = .string(id)
        fields["state"] = .string(state.name)
        if let lines { fields["lines"] = .string(lines) }
        if let edited { fields["edited"] = .string(edited) }
        return .object(unknown.merged(with: fields))
    }
}
