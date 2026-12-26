// The placed summary and comments of a result (docs/behaviour/reviews.md, "Review rounds").
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias D = ReviewData

@Suite("the placed review", .testTimeLimit)
struct PlacedReviewTests {
    private func outcome(
        _ recommendation: Recommendation = .requestChanges, summary: String = "Summary.",
        findings: [Finding] = []
    ) -> ReviewOutcome {
        ReviewOutcome(
            recommendation: recommendation, reason: "why", note: "A note for the user.",
            summary: summary, findings: findings)
    }

    private let inside = D.finding(.bug, line: 12, body: "In.", onDiff: true)

    private var insideComment: DraftComment {
        DraftComment(path: "src/a.swift", line: 12, side: .right, body: "In.")
    }

    // The bug and minor findings on lines of the diff are the line comments, in their
    // order. A nit isn't in it, as a comment or in the summary.
    @Test func onlyTheBugAndMinorFindingsArePlaced() {
        let minor = D.finding(.minor, line: 11, startLine: 10, body: "Range.", onDiff: true)
        let nit = D.finding(.nit, line: 13, body: "Rename it.", onDiff: true)
        let offNit = D.finding(.nit, line: 99, body: "Order.")
        let placed = PlacedReview(outcome(findings: [nit, inside, offNit, minor]))
        expectEqual(
            placed.comments,
            [
                insideComment,
                DraftComment(
                    path: "src/a.swift", line: 11, side: .right, startLine: 10, body: "Range."),
            ])
        expectEqual(placed.summary, "Summary.")
    }

    // GitHub refuses a whole review with a comment outside the diff, so a finding that the diff
    // does not show moves into the summary with its path and its line, and a finding on the whole
    // PR moves in as its body. A path with backticks gets a longer fence.
    @Test func aFindingOffTheDiffMovesIntoTheSummary() {
        let outside = D.finding(.minor, line: 99, body: "Out.")
        let whole = D.finding(.bug, body: "The PR misses its main goal.")
        let tick = Finding(
            kind: .minor, place: FindingPlace(path: "a`b.swift", line: 3, side: .right),
            body: "Tick.", onDiff: false)
        let placed = PlacedReview(outcome(findings: [inside, outside, whole]))
        expectEqual(placed.comments, [insideComment])
        expectEqual(
            placed.summary,
            """
            Summary.

            `src/a.swift` line 99: Out.

            The PR misses its main goal.
            """)
        let fenced = PlacedReview(outcome(summary: " ", findings: [tick]))
        expectEqual(fenced.summary, "``a`b.swift`` line 3: Tick.")
    }
}
