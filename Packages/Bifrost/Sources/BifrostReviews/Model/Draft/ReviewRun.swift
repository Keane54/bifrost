// The result of one review round as Bifrost keeps it on this Mac (docs/behaviour/reviews.md,
// "What's saved of your review"): the suggestion with its summary, and each finding with what you
// did to it. A round only ever saves one of these, and nothing in it goes to GitHub until you click
// Comment, Request changes or Approve in the Review panel.
// - A new round adds a run beside the old ones, so nothing you edited or chose is replaced. An
//   update of the findings goes into the run it's about, and leaves those as they are too.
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
    // How it was before you did anything with it.
    fileprivate var start: State
    fileprivate var unknown = UnknownFields()

    // The bug and minor findings start in the review, the nits don't.
    package init(id: String, _ finding: Finding, lines: String? = nil) {
        self.id = id
        self.finding = finding
        self.lines = lines
        start = Self.start(finding)
        state = start
    }

    private static func start(_ finding: Finding) -> State {
        finding.kind == .nit ? .open : .included
    }

    // This one with the tick it starts with, whatever its kind.
    fileprivate func starting(_ state: State) -> SavedFinding {
        var one = self
        (one.start, one.state) = (state, state)
        return one
    }

    // The agent's words for it, or yours, at the same place.
    fileprivate func says(_ other: Finding) -> Bool {
        finding.place == other.place && (finding.body == other.body || edited == other.body)
    }

    // Its text went, or it's in your draft, so nothing here is left to send.
    var isTaken: Bool { state == .submitted || state == .drafted }

    // You've done something with it, so it's yours to keep or drop.
    fileprivate var isTouched: Bool {
        edited != nil || state != start || !unknown.values.isEmpty
    }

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
    // When its findings last changed after a talk with the agent, or nil.
    package private(set) var updatedAt: Date?
    package let verdict: Recommendation
    package let reason: String
    package let note: String
    // The summary the agent suggests, and yours in place of it, or nil.
    package let summary: String
    package var editedSummary: String?
    // open, drafted while it's in your draft, or submitted once that went. Emptying your draft's
    // summary opens it again.
    package fileprivate(set) var summaryState = SavedFinding.State.open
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
    // in both files, so it's the same before and after a restart. The verdict doesn't count, as an
    // update can change it and the run has it a moment before the mark.
    package func matches(_ mark: RecommendationMark) -> Bool {
        commit == mark.headSHA && Self.time(at) == Self.time(mark.at)
    }

    // This run with what the agent says now. A finding you've done something with stays as you have
    // it, and the agent's same words for it aren't added again. The others become what the agent
    // says now and keep their tick. Whatever else there is comes in without one, so it never goes
    // along by itself.
    func updated(with new: ReviewRun) -> ReviewRun {
        var rest = findings
        func take(_ matches: (SavedFinding) -> Bool) -> SavedFinding? {
            rest.firstIndex(where: matches).map { rest.remove(at: $0) }
        }
        let yours = findings.filter(\.isTouched)
        func isYours(_ one: Finding) -> Bool { yours.contains { $0.says(one) } }
        // The same words go first, also at another place, so another finding on the same line can't
        // take the tick of one that's still there.
        var old = new.findings.map { one in
            take { $0.isTouched == isYours(one.finding) && $0.says(one.finding) }
        }
        let matches: [(Finding, Finding) -> Bool] = [
            { $0.body == $1.body }, { $0.place != nil && $0.place == $1.place },
        ]
        for match in matches {
            for (index, one) in new.findings.enumerated()
            where old[index] == nil && !isYours(one.finding) {
                old[index] = take { !$0.isTouched && match($0.finding, one.finding) }
            }
        }
        let said = zip(new.findings, old).compactMap { one, old -> SavedFinding? in
            guard let old else { return isYours(one.finding) ? nil : one.starting(.open) }
            return old.isTouched || old.finding == one.finding ? old : one.starting(old.state)
        }
        var run = ReviewRun(self, new)
        run.findings = said + rest.filter(\.isTouched)
        return run
    }

    // The agent's part of the new one, and yours of the old one.
    private init(_ old: ReviewRun, _ new: ReviewRun) {
        id = old.id
        commit = old.commit
        base = old.base
        at = old.at
        updatedAt = new.at
        verdict = new.verdict
        reason = new.reason
        note = new.note
        summary = new.summary
        editedSummary = old.editedSummary
        // Another text is another thing to read.
        summaryState = old.summary == new.summary ? old.summaryState : .open
        findings = new.findings
        sent = old.sent
        unknown = old.unknown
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
        if !sent, !isSummaryTaken { untouched.editedSummary = nil }
        for index in findings.indices {
            let finding = findings[index]
            untouched.findings[index] = SavedFinding(
                id: finding.id, finding.finding, lines: finding.lines
            ).starting(finding.start)
            if case .other = finding.state { return false }
            if sent || finding.isTaken {
                untouched.findings[index].state = finding.state
                if finding.isTaken { untouched.findings[index].edited = finding.edited }
            }
        }
        return self == untouched && typedTexts.isEmpty
    }

    // The texts you typed that neither a review nor your draft has taken: your summary, then each
    // finding you changed, with its place above it.
    package var typedTexts: [String] {
        var texts = [isSummaryTaken ? nil : editedSummary].compactMap { $0 }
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

    // Your words for a finding, or for the summary with nil. Without a text it's the agent's again.
    package mutating func edit(_ finding: String?, _ text: String?) {
        guard let finding else { return editedSummary = text }
        guard let at = findings.firstIndex(where: { $0.id == finding }) else { return }
        findings[at].edited = text
    }

    package var isSummaryTaken: Bool { summaryState == .drafted || summaryState == .submitted }

    package mutating func markSummary(_ state: SavedFinding.State) { summaryState = state }

    // What your draft's summary has of this one, once that has another state.
    mutating func markInSummary(_ state: SavedFinding.State) {
        for at in findings.indices
        where findings[at].finding.place == nil && findings[at].state == .drafted {
            findings[at].state = state
        }
        if summaryState == .drafted { summaryState = state }
    }

    // Cmd+Z brought your draft's summary back, with these in it.
    mutating func draft(in text: String) {
        for at in findings.indices
        where findings[at].finding.place == nil && !findings[at].isTaken {
            if let own = findings[at].summaryText, text.contains(own) {
                findings[at].state = .drafted
            }
        }
        let own = Attribution.strip(currentSummary).trimmed()
        if !isSummaryTaken, !own.isEmpty, text.contains(own) { summaryState = .drafted }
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
        if let value = fields["summaryState"] {
            guard let state = value.string else { return nil }
            summaryState = SavedFinding.State(state)
        }
        self.id = id
        self.commit = commit
        updatedAt = fields["updatedAt"]?.time
        base = fields["base"].flatMap(ReviewedBase.init)
        self.at = at
        self.verdict = verdict
        self.reason = reason
        self.note = note
        self.summary = summary
        self.findings = findings
        var known: Set = [
            "id", "commit", "at", "verdict", "reason", "note", "summary", "editedSummary",
            "findings", "sent", "summaryState",
        ]
        // A base that doesn't read stays in the file as it is.
        if base != nil { known.insert("base") }
        if updatedAt != nil { known.insert("updatedAt") }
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
        if summaryState != .open { fields["summaryState"] = .string(summaryState.name) }
        if let base { fields["base"] = base.json }
        if let updatedAt { fields["updatedAt"] = .time(updatedAt) }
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
        var known: Set = [
            "id", "state", "lines", "edited", "kind", "body", "onDiff", "path", "line", "side",
            "startLine",
        ]
        start = Self.start(finding)
        if let saved = fields["start"]?.string.map(State.init),
            saved == .open || saved == .included
        {
            start = saved
            known.insert("start")
        }
        unknown = UnknownFields(fields, known: known)
    }

    var json: JSONValue {
        var fields = finding.stored.object ?? [:]
        fields["id"] = .string(id)
        fields["state"] = .string(state.name)
        if let lines { fields["lines"] = .string(lines) }
        if let edited { fields["edited"] = .string(edited) }
        if start != Self.start(finding) { fields["start"] = .string(start.name) }
        return .object(unknown.merged(with: fields))
    }
}
