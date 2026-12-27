import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Dismiss with a reason, and the rules that come of it (docs/behaviour/review-window.md, "Huginn's
// findings").
@Suite("the rules of dismissed findings", .testTimeLimit, .tags(.window))
@MainActor
struct FindingRulesTests {
    private let workspace: Workspace
    private var page: ReviewPage { workspace.page }
    private var findings: ReviewFindings { page.findings }
    private let path = "Sources/File0.swift"

    init() throws { workspace = try Workspace() }

    // F0 is a bug, F1 a minor one and F2 a nit, on lines 3 to 5.
    private func found(rule: String? = nil) throws {
        let all = [FindingKind.bug, .minor, .nit].enumerated().map { at, kind in
            Finding(
                kind: kind, place: FindingPlace(path: path, line: at + 3, side: .right),
                body: "Title \(at)\n\nWhy.", onDiff: true, rule: rule)
        }
        let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "", note: "", summary: "", findings: all),
            id: "run", commit: try #require(CommitID(a)), at: Workspace.now, diff: "",
            base: ReviewedBase(branch: "main", mergeBases: [try #require(CommitID(b))]))
        run.findings = all.enumerated().map {
            SavedFinding(id: "F\($0)", $1, lines: "let line")
        }
        workspace.review.add(run, rules: Set(rules.map(\.id)))
        workspace.source.agent = AgentFacts()
    }

    private var rules: [ReviewRule] {
        (try? Workspace.key(1)).map { workspace.source.rules[$0.repo] } ?? []
    }

    private func add(_ id: String, _ text: String) throws {
        workspace.source.rules.add(
            ReviewRule(id: id, text: text, finding: "old", title: "The old one", number: 7),
            to: try Workspace.key(1).repo)
    }

    private func load() async throws {
        page.open(try Workspace.key(1))
        page.section = .files
        await page.files.loading?.value
        page.files.heard(.needs(path: path))
        await page.files.diffs[path]?.value
        await waitUntil { !findings.cards.isEmpty }
    }

    private var cards: [String] { findings.cards.map(\.id) }

    // Each click is an event of its own in the app, and a test is only one.
    private func click(_ act: () -> Void) {
        page.files.undo.groupsByEvent = false
        page.files.undo.beginUndoGrouping()
        act()
        page.files.undo.endUndoGrouping()
    }

    // MARK: - After Dismiss

    @Test func theReasonIsTheRule() async throws {
        try found()
        try await load()
        click { findings.dismissInCode("F1") }
        // It has gone, and only a line about that is in its place.
        expectEqual(findings.open.map(\.id), ["F0", "F2"])
        expectEqual(cards, ["finding:F0", "finding:F1", "finding:F2"])
        expectEqual(findings.lines.map(\.line), [3, 5])
        findings.addRule()
        #expect(rules.isEmpty && !findings.canAddRule)
        findings.ruling.reason = "  Timeouts go\nto support. "
        click { findings.addRule() }
        let rule = try #require(rules.first)
        #expect(rule.text == "Timeouts go to support." && rules.count == 1)
        #expect(rule.finding == "F1" && rule.title == "Title 1" && rule.number == 1)
        #expect(findings.justDismissed == "F1" && findings.rule(from: "F1") == rule)
        page.files.undo.undo()
        #expect(rules.isEmpty && findings.justDismissed == "F1")
        page.files.undo.redo()
        expectEqual(rules, [rule])
        // The rule was about this one, so the two come and go together.
        click { findings.bringBack("F1") }
        #expect(rules.isEmpty && findings.open.count == 3 && findings.justDismissed == nil)
        page.files.undo.undo()
        #expect(rules == [rule] && findings.dismissed.map(\.id) == ["F1"])
    }

    private enum Next: CaseIterable { case dismiss, fold, view, overview, caret, draft }

    private func go(_ next: Next) {
        switch next {
        case .dismiss: findings.dismiss("F2")
        case .fold: findings.fold("F0")
        case .view: page.files.toggleViewed("Sources/File1.swift", goes: false)
        case .overview: page.section = .overview
        case .caret:
            page.files.heard(
                .moved(caret: LinePlace(path: path, side: .right, line: 40), selection: []))
        case .draft: findings.add("F0")
        }
    }

    // Words in the field are yours, so with those it waits.
    @Test(arguments: Next.allCases, ["", "Mine."])
    private func whateverYouDoNextTakesTheLineAway(_ next: Next, _ reason: String) async throws {
        try found()
        try await load()
        findings.dismissInCode("F1")
        findings.ruling.reason = reason
        go(next)
        if reason.isEmpty {
            await waitUntil { findings.justDismissed == nil && !cards.contains("finding:F1") }
            // Back where you were it's still gone.
            page.section = .files
            #expect(findings.justDismissed == nil)
        } else {
            findings.forgetLine()
            #expect(findings.justDismissed == "F1" && findings.ruling.reason == reason)
        }
    }

    // In Overview it goes to the dismissed ones and that's all.
    @Test func overviewHasNoLine() async throws {
        try found()
        try await load()
        findings.dismiss("F1")
        #expect(findings.justDismissed == nil && !cards.contains("finding:F1"))
    }

    private func field(_ review: ReviewWindow) -> NSTextField? {
        var next: [NSView] = review.code.map { [$0.code] } ?? []
        while let view = next.popLast() {
            if let field = view as? NSTextField, field.isEditable { return field }
            next += view.subviews
        }
        return nil
    }

    @Test func theFieldLeavesTheKeyboardAlone() async throws {
        try found()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        await review.settle { !findings.cards.isEmpty }
        let code = try #require(review.code).code
        review.window.makeFirstResponder(code)
        findings.dismissInCode("F1")
        await review.settle { field(review) != nil }
        #expect(review.window.firstResponder === code)
        // While you type, the letters are only letters.
        review.window.makeFirstResponder(field(review))
        for letter in ["m", "c", "s"] { try review.press(letter) }
        await review.settle { findings.ruling.reason == "mcs" }
        #expect(workspace.review.draft == ReviewDraft() && page.lastStop == nil)
        try review.press("Enter")
        await review.settle { rules.map(\.text) == ["mcs"] }
        await review.settle { review.window.firstResponder === code && field(review) == nil }
        // The line goes on to say that it's there.
        #expect(findings.justDismissed == "F1" && cards.contains("finding:F1"))
        // A test is one event, so that takes all of it back.
        page.files.undo.undo()
        #expect(rules.isEmpty && findings.open.count == 3)
        // Esc takes the line away, with the words.
        findings.dismissInCode("F1")
        await review.settle { field(review) != nil }
        review.window.makeFirstResponder(field(review))
        try review.press("m")
        await review.settle { findings.ruling.reason == "m" }
        try review.press("Escape")
        await review.settle { review.window.firstResponder === code && field(review) == nil }
        #expect(rules.isEmpty && findings.justDismissed == nil && findings.dismissed.count == 1)
    }

    // MARK: - Going through them

    // M only stops at what's open (ReviewWalk).
    @Test func aDismissedOneIsNoStop() async throws {
        try add("r", "Names can be short.")
        try found(rule: "r")
        try await load()
        func stops() -> [String] { page.walk.stops.map(\.card.text) }
        // The other two went by the rule.
        expectEqual(stops(), ["finding:F0"])
        findings.bringBack("F1")
        expectEqual(stops(), ["finding:F0", "finding:F1"])
        // Its line is still in the code for a moment, but there's nothing to do there.
        findings.dismissInCode("F0")
        #expect(cards.contains("finding:F0") && stops() == ["finding:F1"])
        page.goToStop(1)
        expectEqual(page.lastStop?.stop.card, .finding("F1"))
        findings.bringBack("F0")
        expectEqual(stops(), ["finding:F0", "finding:F1"])
    }

    // MARK: - The rules

    @Test func aRuleIsChangedAndDeleted() async throws {
        for id in ["a", "b", "c"] { try add(id, "Rule \(id).") }
        try found()
        try await load()
        let second = findings.rules[1]
        findings.edit(second)
        findings.ruling.text = " "
        findings.saveRule()
        #expect(findings.ruling.editing == "b" && findings.rules[1] == second)
        findings.ruling.text = "Mine."
        click { findings.saveRule() }
        #expect(findings.ruling.editing == nil && findings.rules[1].text == "Mine.")
        click { findings.delete(findings.rules[1]) }
        expectEqual(findings.rules.map(\.id), ["a", "c"])
        page.files.undo.undo()
        expectEqual(findings.rules.map(\.text), ["Rule a.", "Mine.", "Rule c."])
        page.files.undo.undo()
        expectEqual(findings.rules[1], second)
    }

    @Test func withThirtyRulesThereIsNoRoom() async throws {
        for id in 0..<ReviewRules.limit { try add("\(id)", "One.") }
        try found()
        try await load()
        findings.dismissInCode("F1")
        findings.ruling.reason = "More."
        findings.addRule()
        #expect(!findings.canAddRule && rules.count == ReviewRules.limit)
        expectEqual(findings.ruling.reason, "More.")
    }

    // They're there once you ask for them in Huginn's menu, and gone with the last one.
    @Test func feedbackHasTheRules() async throws {
        try add("r", "Names can be short.")
        try found(rule: "r")
        try await load()
        let window = hosted(FindingsView(page: page), NSSize(width: 700, height: 1400))
        defer { window.close() }
        let host = try #require(window.contentView)
        func press(_ name: String) { _ = host.element(name)?.accessibilityPerformPress?() }
        await waitUntil { host.element("Matches rule") != nil }
        #expect(host.element("Rules for repo") == nil && host.element("By rule") == nil)
        #expect(page.count(.dismissed) == 2 && page.count(.rules) == 1)
        page.open(.dismissed, true)
        await waitUntil { host.element("By rule") != nil && host.element("Rule") != nil }
        page.open(.rules, true)
        await waitUntil { host.element("Rules for repo") != nil }
        #expect(host.element("The old one, #7") != nil)
        press("Delete")
        await waitUntil { host.element("Rules for repo") == nil }
        // Nobody can say which rule it was any more, and it's still dismissed by one.
        #expect(host.element("Matches rule") == nil && host.element("Rule") == nil)
        #expect(rules.isEmpty && host.element("By rule") != nil)
        page.open(.dismissed, false)
        await waitUntil { host.element("By rule") == nil }
    }
}
