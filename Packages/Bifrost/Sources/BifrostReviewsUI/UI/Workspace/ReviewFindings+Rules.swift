// What you say about a finding you dismiss, and the rules of the repository that come of it
// (docs/behaviour/review-window.md, "Huginn's findings").
// - Dismiss is one click, and in the code it leaves a line in the finding's place with a field for
//   why. The next thing you do takes that line away, but never words you've typed there.
// - What you type is the rule, word for word. Without words there's none.
import BifrostReviews
import Foundation

struct FindingRuling {
    // What you can have done since Dismiss.
    fileprivate struct Doing: Equatable {
        var caret: LinePlace?
        var comparison: UUID
        var viewed: [String: ViewedMark]
        var unfolded: Set<String>
        var draft: ReviewDraft
        var states: [SavedFinding.State]
    }

    fileprivate var dismissed: String?
    fileprivate var doing: Doing?
    var reason = ""
    // In Feedback: the rules are open, and the one you're changing with your words for it.
    var showsRules = false
    fileprivate(set) var editing: String?
    var text = ""
}

extension ReviewFindings {
    // The rules of this repository, oldest first.
    var rules: [ReviewRule] { files.pr.map { links.rules($0.repo) } ?? [] }

    // The rule that covers the finding, as long as it's there.
    func rule(over saved: SavedFinding) -> ReviewRule? {
        saved.rule.flatMap { id in rules.first { $0.id == id } }
    }

    // The rule you made when you dismissed the finding.
    func rule(from finding: String) -> ReviewRule? { rules.first { $0.finding == finding } }

    // MARK: - The line after Dismiss

    // The finding whose line is up.
    var justDismissed: String? {
        guard let id = ruling.dismissed, finding(id)?.state == .dismissed,
            ruling.doing == doing || !ruling.reason.allSatisfy(\.isWhitespace)
        else { return nil }
        return id
    }

    private var doing: FindingRuling.Doing {
        FindingRuling.Doing(
            caret: files.reading.caret, comparison: files.comparisonID, viewed: files.viewed,
            unfolded: unfolded, draft: writing.draft, states: run?.findings.map(\.state) ?? [])
    }

    func dismissInCode(_ id: String) {
        dismiss(id)
        guard finding(id)?.state == .dismissed else { return }
        (ruling.dismissed, ruling.doing, ruling.reason) = (id, doing, "")
        placeAgain()
    }

    // It doesn't come back once you're where you were.
    func forgetLine() {
        if ruling.dismissed != nil, justDismissed == nil { dropLine() }
    }

    // Esc, or you've gone somewhere else.
    func dropLine() {
        (ruling.dismissed, ruling.doing, ruling.reason) = (nil, nil, "")
        placeAgain()
    }

    func wentElsewhere() {
        if ruling.dismissed != nil, ruling.reason.allSatisfy(\.isWhitespace) { dropLine() }
    }

    // MARK: - The rules

    var hasRoom: Bool { rules.count < ReviewRules.limit }
    var canAddRule: Bool { hasRoom && ReviewRule.clean(ruling.reason) != nil }

    func addRule() {
        guard canAddRule, let pr = files.pr, let text = ReviewRule.clean(ruling.reason),
            let saved = justDismissed.flatMap(finding)
        else { return }
        put(
            ReviewRule(
                id: UUID().uuidString.lowercased(), text: text, finding: saved.id,
                title: AgentReviewText.parts(saved.current.body).title
                    ?? AgentReviewText.place(saved.finding.place),
                number: pr.number), at: nil)
        (ruling.reason, ruling.doing) = ("", doing)
    }

    func edit(_ rule: ReviewRule) { (ruling.editing, ruling.text) = (rule.id, rule.text) }

    func cancelRule() { ruling.editing = nil }

    var canSaveRule: Bool { ReviewRule.clean(ruling.text) != nil }

    func saveRule() {
        guard let id = ruling.editing, let text = ReviewRule.clean(ruling.text) else { return }
        ruling.editing = nil
        change(id, to: text)
    }

    // Cmd+Z takes each of these back. It's of the pull request that's open, as another one starts
    // with nothing to take back.
    func delete(_ rule: ReviewRule) {
        guard let repo = files.pr?.repo, let at = rules.firstIndex(where: { $0.id == rule.id })
        else { return }
        let old = rules[at]
        links.changeRules { $0.delete(rule.id, in: repo) }
        files.undo.registerUndo(withTarget: self) { $0.put(old, at: at) }
    }

    private func put(_ rule: ReviewRule, at place: Int?) {
        guard let repo = files.pr?.repo else { return }
        links.changeRules { $0.add(rule, to: repo, at: place) }
        files.undo.registerUndo(withTarget: self) { $0.delete(rule) }
    }

    private func change(_ id: String, to text: String) {
        guard let repo = files.pr?.repo, let old = rules.first(where: { $0.id == id }),
            old.text != text
        else { return }
        links.changeRules { $0.edit(id, text, in: repo) }
        files.undo.registerUndo(withTarget: self) { $0.change(id, to: old.text) }
    }
}
