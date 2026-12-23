import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostWindows

// What Overview and Checks say (docs/behaviour/review-window.md).
@Suite("pull request texts")
struct PRTextTests {
    private let author = Author(login: "user-a", isBot: false, association: .member)

    private func commit() throws -> CommitID {
        try #require(CommitID(String(repeating: "a", count: 40)))
    }

    private func comment(_ id: String, _ text: String, at: Double) throws -> PRComment {
        PRComment(
            id: try #require(NodeID(id)), databaseID: 1, author: author, body: text,
            createdAt: Date(timeIntervalSince1970: at))
    }

    private func review(_ id: String, _ text: String, at: Double) throws -> PRReview {
        PRReview(
            id: try #require(NodeID(id)), databaseID: 1, author: author, state: .commented,
            body: text, submittedAt: Date(timeIntervalSince1970: at))
    }

    @Test func aDescriptionStartsWithItsFirstParagraph() {
        let text = "## Why\n\nIt fails twice.\nThen it stops.\n\n- one\n- two"
        #expect(PRText.lead(text) == "It fails twice.\nThen it stops.")
        #expect(PRText.lead("**Why**\nIt fails.") == "It fails.")
        #expect(PRText.lead("**It fails** twice.") == "**It fails** twice.")
        for text in ["", "## Why\n\n- one", "| a |\n| - |", "1. one", "```\nlet a\n```"] {
            #expect(PRText.lead(text) == nil)
        }
    }

    @Test func theConversationsComeInTheOrderTheyHappened() throws {
        let thread = PRThread(
            id: try #require(NodeID("T1")), resolved: true, path: "Sources/A.swift", line: nil,
            comments: [try comment("C1", "First", at: 20), try comment("C2", "Second", at: 90)])
        let pr = FullPR(
            key: try #require(PRKey(text: "Owner/repo#1")), author: "user-a",
            headSHA: try commit(),
            threads: [
                FullThread(thread: thread, isOutdated: true, diffHunk: "", viewerCanReply: true)
            ],
            comments: [try comment("C3", "General", at: 30)],
            // An approval without a word is a reviewer and not a conversation.
            reviews: [try review("R1", "Overall", at: 10), try review("R2", "<!-- x -->", at: 40)])
        let talks = PRText.talks(pr)
        #expect(talks.map(\.id) == ["R1", "T1", "C3"])
        #expect(talks[1].place == "A.swift, outdated" && talks[1].isResolved)
        #expect(talks[1].said.map(\.text) == ["First", "Second"])
        // The line about it has no hint, and what's drawn is what was typed.
        let said = PRText.Talk.Said(
            id: "a", author: "b", at: .now, typed: "<!-- a -->`<!-- b -->` c")
        #expect(said.text == "`` c" && said.typed.contains("<!-- b -->"))
    }

    @Test func aCommentOnAWholeFileIsNotOutdated() throws {
        func place(line: Int?, isOutdated: Bool) throws -> String? {
            let thread = PRThread(
                id: try #require(NodeID("T1")), resolved: false, path: "Sources/A.swift",
                line: line, comments: [try comment("C1", "First", at: 20)])
            let pr = FullPR(
                key: try #require(PRKey(text: "Owner/repo#1")), author: "user-a",
                headSHA: try commit(),
                threads: [
                    FullThread(
                        thread: thread, isOutdated: isOutdated, diffHunk: "", viewerCanReply: true)
                ])
            return PRText.talks(pr).first?.place
        }
        #expect(try place(line: nil, isOutdated: false) == "A.swift")
        #expect(try place(line: 12, isOutdated: false) == "A.swift:12")
        #expect(try place(line: nil, isOutdated: true) == "A.swift, outdated")
    }

    @Test func aTemplatesHintsAreLeftOut() {
        #expect(PRText.body("<!-- Say\nwhy -->\nFixes it\n<!-- end -->") == "Fixes it")
        #expect(PRText.body("a <!-- b") == "a <!-- b")
        let hostile = String(repeating: "<!--", count: 15_000)
        #expect(ContinuousClock().measure { _ = PRText.body(hostile) } < .seconds(2))
    }

    @Test func theFailedChecksComeFirst() {
        func check(_ name: String, _ outcome: CheckOutcome) -> HeadCheck {
            HeadCheck(name: name, outcome: outcome, source: .status)
        }
        let sorted = PRText.sorted([
            check("b", .passed), check("a", .passed), check("z", .running),
            check("y", .failed("TIMED_OUT")),
        ])
        #expect(sorted.map(\.name) == ["y", "z", "a", "b"])
        #expect(PRText.outcome(sorted[0]) == "Timed out")
        var optional = check("a", .failed("FAILURE"))
        optional.need = .notRequired
        #expect(PRText.sorted([optional, sorted[1], sorted[0]]).map(\.name) == ["y", "a", "z"])
        #expect(PRText.outcome(sorted[2]) == "Passed")
        var skipped = sorted[2]
        skipped.passedAs = .skipped
        #expect(PRText.outcome(skipped) == "Skipped")
        skipped.passedAs = .neutral
        #expect(PRText.outcome(skipped) == "Neutral")
    }

    // The row and the page say the same, also while some still run, with more than the read takes,
    // and when only the test merge failed.
    @Test func theTitleOfChecksGoesByTheListsRule() {
        func text(
            _ rollup: Rollup, _ outcomes: [CheckOutcome] = [], cut: Bool = false,
            onHead: Bool = true, testMerge: TestMerge = .none
        ) -> String {
            PRText.checks(
                HeadChecks(
                    rollup: rollup,
                    checks: outcomes.map { HeadCheck(name: "a", outcome: $0, source: .status) },
                    cut: cut, onHead: onHead, testMerge: testMerge))
        }
        #expect(text(.passed) == "Checks passed")
        #expect(text(.passed, [.passed, .passed]) == "2 checks passed")
        #expect(text(.failing, [.failed("FAILURE"), .running]) == "1 check failed")
        #expect(text(.failing, [.failed("FAILURE")], cut: true) == "Checks failed")
        #expect(text(.passed, testMerge: .made(.failing)) == "Checks failed")
        #expect(text(.running) == "Checks running")
        #expect(text(.passed, onHead: false) == "Checks running")
        #expect(text(.absent) == "No checks")
        #expect(text(.unread) == "Check status unavailable")
    }
}
