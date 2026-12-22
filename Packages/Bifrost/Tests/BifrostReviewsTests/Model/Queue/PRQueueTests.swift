import BifrostFoundation
import Foundation
import Testing

@testable import BifrostReviews

// The list of the review window (docs/behaviour/review-window.md, "The list"), from the rows that
// the Reviews panel makes of the same answer.
@Suite("review queue")
struct PRQueueTests {
    private typealias R = Rows

    private func queue(
        _ answer: PollAnswer, _ state: ReviewsState = Rows.turnedOn()
    ) -> PRQueue {
        PRQueue.make(
            toReview: R.toReview(answer, state), mine: R.mine(answer, state), reviewed: [],
            closed: [], answer: answer, state: state)
    }

    private func line(_ row: PRQueueRow) -> String { row.reason.line(now: R.now, zone: .gmt) }

    @Test func aRequestNeedsAttentionWithItsAge() throws {
        let pr = try R.pull("o/r#1")
        let row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.group == .needsAttention && !row.isYours && row.author == "user-a")
        #expect(line(row) == "Review requested \u{00b7} 1h ago")
    }

    @Test func aRequestAfterYourReviewIsAReReview() throws {
        let yours = ViewerOpinion(
            state: .changesRequested, commit: R.base, submittedAt: R.at(-600))
        let pr = try R.pull("o/r#1", viewerReviews: [yours])
        let row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.reason.text == "Re-review requested")
    }

    // The conflict comes first, as nothing else helps before it's gone, and the tooltip has the
    // rest.
    @Test func yourOwnSaysWhatStandsInItsWay() throws {
        let change = try R.review("r1", by: R.person("user-b"), .changesRequested)
        let pr = try R.pull(
            "o/r#2", author: R.viewer, direct: false, ci: .failing, decisions: [change],
            mergeable: .conflicting)
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .needsAttention && row.isYours && row.mark == .failed)
        #expect(row.reason.text == "Has conflicts with main")
        #expect(row.others.map(\.text) == ["Changes requested", "Checks failed"])
    }

    @Test func aCommentNeedsYouUntilYouveLookedOrAnswered() throws {
        let theirs = try R.comment("c1", by: R.person("user-b"), at: R.at(-50))
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, comments: [theirs])
        var state = R.turnedOn()
        let row = try #require(queue(R.answer(mine: [pr]), state).rows.first)
        #expect(line(row) == "user-b commented \u{00b7} 50m ago" && row.isNew)
        state.noteOpened(try R.key("o/r#2"), now: R.at(-10))
        #expect(queue(R.answer(mine: [pr]), state).rows.first?.group == .waiting)
        // An open conversation asks for an answer, however often you've looked at it.
        let thread = try R.thread("t1", by: R.person("user-b"), at: R.at(-50))
        let open = try R.pull("o/r#2", author: R.viewer, direct: false, threads: [thread])
        let asking = try #require(queue(R.answer(mine: [open]), state).rows.first)
        #expect(asking.group == .needsAttention && !asking.isNew)
    }

    @Test func aDraftOfYoursWaits() throws {
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, draft: true)
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .waiting && row.reason.text == "Draft")
    }

    // The same pull request in two lists of the answer is one row.
    @Test func eachIsThereOnce() throws {
        let pr = try R.pull("o/r#1")
        let rows = R.toReview(R.answer(toReview: [pr]), R.turnedOn())
        let made = PRQueue.make(
            toReview: rows, mine: [], reviewed: rows, closed: rows, answer: nil,
            state: R.turnedOn())
        #expect(made.rows.count == 1)
    }

    @Test func aPartOfTheListCountsAtLeast() throws {
        let pr = try R.pull("o/r#1")
        #expect(queue(R.answer(toReview: [pr])).attention == "1")
        #expect(queue(R.answer(toReview: [pr], cut: true)).attention == "1+")
        #expect(queue(R.answer(toReview: [pr], errors: ["no"])).attention == "1+")
    }

    // MARK: - The queue by itself

    private func row(_ number: Int, _ group: PRGroup, _ title: String = "A") throws -> PRQueueRow {
        PRQueueRow(
            id: try R.key("o/r#\(number)"), group: group, title: title, author: "user-a",
            reason: PRReason("Why"))
    }

    @Test func heldRowsKeepTheirPlace() throws {
        let shown = PRQueue([try row(1, .needsAttention), try row(2, .waiting)])
        let now = PRQueue([
            try row(3, .needsAttention), try row(1, .reviewed, "B"), try row(2, .needsAttention),
        ])
        let held = now.holding(shown)
        #expect(held.groups[0].rows.map(\.id.number) == [1, 3])
        #expect(held.groups[2].rows.map(\.id.number) == [2])
        // The words are the new ones, and the count is right all the same.
        #expect(held.groups[0].rows[0].title == "B" && held.attention == "2")
        // One that's gone leaves.
        let fewer = PRQueue([try row(2, .waiting)])
        #expect(fewer.holding(shown).rows.map(\.id.number) == [2])
    }

    @Test func aSearchNeedsEveryWord() throws {
        let queue = PRQueue([
            try row(12, .waiting, "Faster start"), try row(7, .reviewed, "Fix the start"),
        ])
        #expect(queue.matching("start fix").rows.map(\.id.number) == [7])
        #expect(queue.matching("USER-A #12").rows.map(\.id.number) == [12])
        #expect(queue.matching("  ") == queue)
        #expect(queue.matching("nothing").rows.isEmpty)
    }

    @Test func theAgeIsShort() {
        let ages: [(minutes: Double, text: String)] = [
            (0.5, "Just now"), (-0.5, "Just now"), (40, "40m ago"), (180, "3h ago"),
            (3 * 1440, "3d ago"), (10 * 1440, "31 October"), (400 * 1440, "6 October 2025"),
        ]
        for age in ages {
            #expect(ShortTime.text(R.at(-age.minutes), now: R.now, zone: .gmt) == age.text)
        }
    }

    // MARK: - What's kept

    @Test func theOpenedTimesAreKeptAndCapped() throws {
        var state = ReviewsState()
        #expect(state.stored.object?["opened"] == nil)
        for number in 1...(ReviewsState.maxOpened + 1) {
            state.noteOpened(try R.key("o/r#\(number)"), now: R.at(Double(number)))
        }
        #expect(state.opened.count == ReviewsState.maxOpened)
        #expect(try state.opened[R.key("o/r#1")] == nil)
        var dropped = DroppedFields()
        #expect(ReviewsState(stored: state.stored, dropped: &dropped).opened == state.opened)
    }

    // MARK: - What an approval needs

    @Test func onlyAWholeComparisonCanStandForThePR() throws {
        let (head, tip) = (try R.commit("a"), try R.commit("b"))
        func shown(
            _ scope: ReviewScope, _ target: TargetChange, bases: [CommitID]
        ) -> ComparisonShown? {
            ComparisonShown(
                Comparison(
                    scope: scope,
                    bases: FullBases(
                        head: head, tip: tip,
                        base: ReviewedBase(branch: "main", mergeBases: bases)),
                    files: [], says: .all, target: target))
        }
        #expect(shown(.all, .unknown, bases: [tip])?.bases.head == head)
        #expect(shown(.sinceReview, .same, bases: [tip]) != nil)
        #expect(shown(.sinceReview, .rewritten, bases: [tip]) == nil)
        #expect(shown(.all, .same, bases: [tip, head]) == nil)
        #expect(shown(.all, .same, bases: []) == nil)
    }
}
