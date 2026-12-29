import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Huginn's findings as rows in Feedback, with their heading (docs/behaviour/review-window.md,
// "Huginn's findings").
@Suite("findings in Feedback", .testTimeLimit, .tags(.window))
@MainActor
struct FindingRowsTests {
    private let workspace: Workspace
    private var page: ReviewPage { workspace.page }
    private var findings: ReviewFindings { page.findings }

    // F0 is a bug, F1 a minor one and F2 a nit, on lines 3 to 5.
    init() throws {
        workspace = try Workspace()
        let all = [FindingKind.bug, .minor, .nit].enumerated().map { at, kind in
            Finding(
                kind: kind,
                place: FindingPlace(path: "Sources/File0.swift", line: at + 3, side: .right),
                body: "Title \(at)\n\nWhy.", onDiff: true)
        }
        let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "it loses a row", note: "Look at it.",
                summary: "All of it.", findings: all),
            id: "run", commit: try #require(CommitID(a)), at: Workspace.now, diff: "",
            base: ReviewedBase(branch: "main", mergeBases: [try #require(CommitID(b))]))
        run.findings = all.enumerated().map {
            SavedFinding(id: "F\($0)", $1, lines: "let line")
        }
        workspace.review.keep(run)
        workspace.source.agent = AgentFacts()
    }

    private static let rows = [
        "Title 0, File0.swift:3, Bug", "Title 1, File0.swift:4, Minor",
        "Title 2, File0.swift:5, Nit",
    ]

    // The rows there are, and whether each is open.
    private func open(in host: NSView) -> [Bool?] {
        Self.rows.map { name in
            host.element(name).map { row in
                let value: Any? = row.accessibilityValue?() ?? nil
                return value as? String == "Expanded"
            }
        }
    }

    // A field in the page isn't one of the elements a test gets by name.
    private func hasBox(_ text: String, in view: NSView) -> Bool {
        let field = view as? NSTextView
        return field?.isEditable == true && field?.string == text
            || view.subviews.contains { hasBox(text, in: $0) }
    }

    private func press(_ name: String, in host: NSView) {
        _ = host.element(name)?.accessibilityPerformPress?()
    }

    @Test func theFirstIsOpenAndABoxStaysOpen() async throws {
        page.open(try Workspace.key(1))
        page.section = .files
        await page.files.loading?.value
        page.section = .feedback
        let window = hosted(FindingsView(page: page), NSSize(width: 800, height: 1600))
        defer { window.close() }
        let host = try #require(window.contentView)
        await waitUntil { open(in: host) == [true, false, false] }
        #expect(host.element("Huginn: Request changes") != nil && host.element("3 findings") != nil)
        #expect(host.element("It loses a row.") == nil && host.element("Private") != nil)
        press(Self.rows[2], in: host)
        await waitUntil { open(in: host) == [true, false, true] }
        press(Self.rows[2], in: host)
        // With the first in your draft the next one is there to read.
        findings.add("F0")
        await waitUntil { open(in: host) == [nil, true, false] }
        findings.edit("F1")
        findings.type("F1", "Mine.")
        // Another one before it, or a click on its row, doesn't take the box away.
        page.files.undo.undo()
        await waitUntil { open(in: host)[0] == true }
        press(Self.rows[1], in: host)
        try await Task.sleep(for: .milliseconds(20))
        #expect(open(in: host)[1] == true && hasBox("Mine.", in: host))
        for id in ["F0", "F1", "F2"] { findings.add(id) }
        await waitUntil { host.element("All in your draft") != nil }
        #expect(open(in: host) == [nil, nil, nil])
    }

    @Test func theSummaryAndTheNoteAreFolded() async throws {
        page.open(try Workspace.key(1))
        page.section = .feedback
        let window = hosted(FindingsView(page: page), NSSize(width: 800, height: 1600))
        defer { window.close() }
        let host = try #require(window.contentView)
        // Why Huginn suggests that comes first in there.
        let note = "Private note, It loses a row."
        await waitUntil { host.element(note) != nil }
        press("Summary, All of it.", in: host)
        await waitUntil { host.element("Summary") != nil }
        findings.add(nil)
        // It's in your draft now, and the note never goes there.
        await waitUntil { host.element("Summary") == nil }
        #expect(workspace.review.draft.summary == "All of it.")
        #expect(host.element(note) != nil)
    }

    // The card says that there are newer commits and has the button for them. The findings say
    // which commit they're about themselves, with the card and without.
    @Test func theFindingsSayWhichCommitTheyAreAbout() async throws {
        workspace.head.read.head = try #require(CommitID(String(repeating: "c", count: 40)))
        let line = "Huginn reviewed aaaaaaa, an older commit."
        workspace.source.agent = AgentFacts(row: try AgentWorkTests.row(.toReview(.newCommits)))
        page.open(try Workspace.key(1))
        _ = try await page.facts.headRead?.value
        let window = hosted(FindingsView(page: page), NSSize(width: 800, height: 1600))
        defer { window.close() }
        let host = try #require(window.contentView)
        await waitUntil { host.element("3 findings") != nil }
        #expect(host.element(line) != nil)
        expectEqual(page.agentWork?.needsYou?.buttons.first, .item(.review))
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(.toReview(.newCommits)) {
                ($0.reviewable, $0.isStoppedByChecks) = (false, true)
            })
        await waitUntil { host.element("Waiting for checks") != nil }
        #expect(host.element(line) != nil && page.agentWork?.needsYou == nil)
    }

    // What somebody has said already names them, and leads to where they said it.
    @Test func aRaisedOneNamesWhoSaidIt() throws {
        page.open(try Workspace.key(1))
        var saved = try #require(page.findings.run?.findings.first)
        #expect(page.standing(saved) == nil)
        var finding = saved.finding
        let link = "https://github.com/o/r/pull/1#issuecomment-1"
        finding.raised = RaisedPoint(url: link, login: "sam")
        saved = SavedFinding(id: "R", finding)
        #expect(page.standing(saved)?.contains("sam") == true)
        let window = hosted(
            FindingRow(saved: saved, isFirst: true, page: page), NSSize(width: 800, height: 400))
        defer { window.close() }
        #expect(window.contentView?.element("Open conversation") != nil)
    }
}
