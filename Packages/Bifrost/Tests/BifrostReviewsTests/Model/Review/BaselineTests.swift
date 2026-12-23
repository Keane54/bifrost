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

    private func saved(_ hex: String) throws -> ReviewedVersion {
        ReviewedVersion(
            commit: try ReviewData.commit(hex), base: nil, at: Date(timeIntervalSince1970: 0))
    }

    @Test func noReviewGivesAFirstReview() throws {
        let head = try ReviewData.commit()
        for isCompared in [true, false] {
            let baseline = Baseline.of(last: nil, saved: nil, head: head, isCompared: isCompared)
            #expect(baseline == Baseline(kind: .first) && !baseline.checksEarlier)
        }
    }

    // Your last review is on the head, whichever of the two says so.
    @Test func theHeadGivesTheFullDiffUnchanged() throws {
        let head = try ReviewData.commit()
        let unchanged = Baseline(kind: .first, note: .unchanged)
        let (now, old) = (ReviewData.headHex, ReviewData.oldHex)
        #expect(
            Baseline.of(last: review(now), saved: nil, head: head, isCompared: false) == unchanged)
        #expect(
            Baseline.of(last: review(now), saved: try saved(old), head: head, isCompared: true)
                == unchanged)
        #expect(
            Baseline.of(last: nil, saved: try saved(now), head: head, isCompared: false)
                == unchanged)
    }

    // What the window can compare is a re-review since that commit, also after a newer review
    // whose base nobody knows, as you'd see the same.
    @Test func aComparisonGivesAReReview() throws {
        let head = try ReviewData.commit()
        let old = try saved(ReviewData.oldHex)
        for last in [nil, review(ReviewData.oldHex), review(ReviewData.baseHex)] {
            let baseline = Baseline.of(last: last, saved: old, head: head, isCompared: true)
            #expect(baseline == Baseline(kind: .reReview, since: old.commit))
            #expect(baseline.checksEarlier)
        }
    }

    // When it can't be compared, it's the full diff with the earlier threads and summaries.
    @Test func whatCantBeComparedGivesTheFullDiff() throws {
        let head = try ReviewData.commit()
        for (last, saved) in [
            (review(ReviewData.oldHex), nil), (review(nil), nil),
            (review(ReviewData.oldHex), try saved(ReviewData.oldHex)),
        ] {
            let baseline = Baseline.of(last: last, saved: saved, head: head, isCompared: false)
            #expect(baseline == Baseline(kind: .first, note: .notCompared))
            #expect(baseline.checksEarlier)
        }
    }

    // The baseline is the newest submitted review: a pending review and a review with only
    // replies do not count.
    @Test func theBaselineIsTheNewestRealReview() throws {
        var context = ReviewContext(pr: try ReviewData.pr(), headSHA: try ReviewData.commit())
        context.reviews = [
            review(ReviewData.baseHex, at: 10),
            review(ReviewData.oldHex, at: 20, state: .changesRequested),
            ViewerReview(state: .commented, submittedAt: Date(timeIntervalSince1970: 30),
                commit: CommitID(ReviewData.headHex), replyOnly: true),
            review(ReviewData.headHex, at: 40, state: .pending),
        ]
        #expect(context.lastSubmittedReview?.commit == (try ReviewData.commit(ReviewData.oldHex)))
    }
}
