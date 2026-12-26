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

    private func known(_ hex: String, at seconds: Double = 0) throws -> LastReview {
        .known(
            ReviewedVersion(
                commit: try ReviewData.commit(hex),
                base: ReviewedBase(branch: "main", mergeBases: [try ReviewData.commit()]),
                at: Date(timeIntervalSince1970: seconds)))
    }

    @Test func noReviewGivesAFirstReview() throws {
        let head = try ReviewData.commit()
        for isCompared in [true, false] {
            let baseline = Baseline.of(.none, head: head, isCompared: isCompared)
            #expect(baseline == Baseline(kind: .first) && !baseline.checksEarlier)
        }
    }

    @Test func theHeadGivesTheFullDiffUnchanged() throws {
        let last = try known(ReviewData.headHex)
        let baseline = Baseline.of(last, head: try ReviewData.commit(), isCompared: false)
        expectEqual(baseline, Baseline(kind: .first, note: .unchanged))
    }

    // What the window can compare is a re-review since that commit.
    @Test func aComparisonGivesAReReview() throws {
        let last = try known(ReviewData.oldHex)
        let baseline = Baseline.of(last, head: try ReviewData.commit(), isCompared: true)
        let old = try ReviewData.commit(ReviewData.oldHex)
        expectEqual(baseline, Baseline(kind: .reReview, since: old))
        #expect(baseline.checksEarlier)
    }

    // When it can't be compared, it's the full diff with the earlier threads and summaries.
    @Test func whatCantBeComparedGivesTheFullDiff() throws {
        let head = try ReviewData.commit()
        for last in [LastReview.unknown, try known(ReviewData.oldHex)] {
            let baseline = Baseline.of(last, head: head, isCompared: false)
            expectEqual(baseline, Baseline(kind: .first, note: .notCompared))
            #expect(baseline.checksEarlier)
        }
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
