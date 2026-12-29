// The baseline of a review (docs/behaviour/reviews.md, "Review rounds").
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the baseline of a review", .testTimeLimit)
struct BaselineTests {
    private func review(_ hex: String?, at seconds: Double = 0, state: ReviewState = .approved)
        -> ViewerReview
    {
        ViewerReview(
            state: state, submittedAt: Date(timeIntervalSince1970: seconds),
            commit: hex.flatMap(CommitID.init))
    }

    private func version(_ hex: String, at seconds: Double = 0) throws -> ReviewedVersion {
        ReviewedVersion(
            commit: try ReviewData.commit(hex),
            base: ReviewedBase(branch: "main", mergeBases: [try ReviewData.commit()]),
            at: Date(timeIntervalSince1970: seconds))
    }

    private func known(_ hex: String, at seconds: Double = 0) throws -> LastReview {
        .known(try version(hex, at: seconds))
    }

    private func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    // The newer of your last review and Huginn's last round is where the next one starts.
    @Test func aRoundStartsFromTheNewerMark() throws {
        let head = try ReviewData.commit()
        let yours = try known(ReviewData.oldHex, at: 10)
        for (at, start) in [(5.0, ReviewData.oldHex), (20, ReviewData.baseHex)] {
            let huginns = try version(ReviewData.baseHex, at: at)
            let found = Baseline.start(yours, at: time(10), huginns: huginns, head: head)
            expectEqual(found?.commit.hex, start)
        }
        let alone = Baseline.start(yours, at: time(10), huginns: nil, head: head)
        expectEqual(alone?.commit.hex, ReviewData.oldHex)
        #expect(Baseline.start(.none, at: nil, huginns: nil, head: head) == nil)
    }

    // Huginn's older one could hide what was changed since and then taken back.
    @Test func aReviewWithNoBaseGivesEverythingOnce() throws {
        let head = try ReviewData.commit()
        let before = try version(ReviewData.oldHex, at: 5)
        #expect(Baseline.start(.unknown, at: time(10), huginns: before, head: head) == nil)
        let after = try version(ReviewData.oldHex, at: 20)
        expectEqual(Baseline.start(.unknown, at: time(10), huginns: after, head: head), after)
        expectEqual(
            Baseline.whole(.unknown, huginns: before, head: head),
            Baseline(kind: .full, note: .notCompared))
    }

    // What you've read says nothing about what Huginn has.
    @Test func yourReviewOfTheHeadHidesNothingFromHuginn() throws {
        let head = try ReviewData.commit()
        let yours = try known(ReviewData.headHex, at: 10)
        let huginns = try version(ReviewData.oldHex, at: 5)
        expectEqual(Baseline.start(yours, at: time(10), huginns: huginns, head: head), huginns)
        #expect(Baseline.start(yours, at: time(10), huginns: nil, head: head) == nil)
        expectEqual(
            Baseline.whole(yours, huginns: nil, head: head), Baseline(kind: .full, note: .notRead))
        expectEqual(Baseline.whole(.none, huginns: nil, head: head), Baseline(kind: .first))
    }

    // Neither a round nor an update of its findings is a review of yours, and only a round is one
    // of Huginn's.
    @Test func noMarkMovesTheOther() throws {
        let base = ReviewedBase(branch: "main", mergeBases: [try ReviewData.commit()])
        func run(_ hex: String, at seconds: Double) throws -> ReviewRun {
            ReviewRun(
                ReviewOutcome(
                    recommendation: .approve, reason: "", note: "", summary: "", findings: []),
                id: hex, commit: try ReviewData.commit(hex), at: time(seconds), diff: "",
                base: base)
        }
        var saved = SavedReview()
        saved.lastReview = try version(ReviewData.oldHex, at: 10)
        let yours = saved.reviewed
        saved.add(try run(ReviewData.headHex, at: 20))
        expectEqual(saved.reviewed, yours)
        let huginns = saved.lastRound
        expectEqual(huginns?.commit.hex, ReviewData.headHex)
        saved.update(ReviewData.headHex, with: try run(ReviewData.baseHex, at: 30))
        expectEqual(saved.lastRound, huginns)
        saved.lastReview = try version(ReviewData.baseHex, at: 40)
        expectEqual(saved.lastRound, huginns)
    }

    // A review on GitHub that's newer than the saved one is your last one, also on the same commit
    // or on the head, and nobody knows its base.
    @Test func aNewerReviewOnGitHubCounts() throws {
        let saved = try known(ReviewData.oldHex, at: 10)
        #expect(saved.with(nil) == saved && LastReview.none.with(nil) == .none)
        expectEqual(saved.with(review(ReviewData.oldHex, at: 10)), saved)
        expectEqual(saved.with(review(ReviewData.baseHex, at: 9)), saved)
        for hex in [ReviewData.oldHex, ReviewData.headHex] {
            expectEqual(saved.with(review(hex, at: 11)), .unknown)
            expectEqual(LastReview.none.with(review(hex, at: 11)), .unknown)
        }
    }

    // The baseline is the newest submitted review: a pending one, one with only replies and a
    // single remark don't count.
    @Test func theBaselineIsTheNewestRealReview() throws {
        var context = ReviewContext(pr: try ReviewData.pr(), headSHA: try ReviewData.commit())
        context.reviews = [
            review(ReviewData.baseHex, at: 10),
            review(ReviewData.oldHex, at: 20, state: .changesRequested),
            ViewerReview(state: .commented, submittedAt: Date(timeIntervalSince1970: 30),
                commit: CommitID(ReviewData.headHex), replyOnly: true),
            ViewerReview(
                state: .commented, submittedAt: Date(timeIntervalSince1970: 35),
                commit: CommitID(ReviewData.headHex), isRemark: true),
            review(ReviewData.headHex, at: 40, state: .pending),
        ]
        expectEqual(context.lastSubmittedReview?.commit, (try ReviewData.commit(ReviewData.oldHex)))
    }
}
