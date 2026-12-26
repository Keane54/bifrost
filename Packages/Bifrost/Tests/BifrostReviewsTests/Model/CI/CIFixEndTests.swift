// The lines of the Event log about a finished CI fix that didn't go, and the card of one that's
// gone (docs/behaviour/reviews.md, "CI"). Nobody was looking when these happened, so the line is
// all there is to say what became of the fix.
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("what the Event log says of a CI fix that didn't go", .testTimeLimit)
struct CIFixEndTests {
    private static let pr = PRKey(text: "Owner-A/Repo-A#7")!

    @Test func aFixThatsKeptSaysWhyItDidntGo() {
        let lines: [(CIUnused, String)] = [
            (
                .passed,
                "Reviews: CI on Owner-A/Repo-A#7 passed before its fix was ready, so Bifrost kept "
                    + "the CI fix and didn't push it."
            ),
            (
                .moved,
                "Reviews: Owner-A/Repo-A#7 has new commits, so Bifrost kept the CI fix and didn't "
                    + "push it."
            ),
            // A quit may have cut off its push, so this one doesn't say that nothing went.
            (.closed, "Reviews: Owner-A/Repo-A#7 was closed, so Bifrost kept its CI fix."),
        ]
        for (why, line) in lines { expectEqual(why.eventLine(for: Self.pr), line) }
    }

    @Test func aFixThatsDroppedSaysWhy() {
        let reasons: [(CIDropped, String)] = [
            (.merged, "the pull request was merged"),
            (.turnedOff, "\"Fix failed checks automatically\" is off"),
            (.notYours, "Bifrost can't push to its branch"),
            (.branchGone, "its branch isn't on GitHub any more"),
        ]
        for (why, reason) in reasons {
            expectEqual(
                why.eventLine(for: Self.pr),
                "Reviews: Bifrost dropped the CI fix for Owner-A/Repo-A#7 because \(reason).")
        }
    }

    // An Apply that a quit cut off and that didn't go on by itself.
    @Test func anApplyThatDidntGoOnSaysSo() {
        let start =
            "Reviews: Bifrost didn't go on with the CI fix you applied on Owner-A/Repo-A#7 because "
        expectEqual(
            ProposalTexts.ciApplyHeld(Self.pr, [.cantTell]),
            start + "Bifrost couldn't tell whether this is still needed. The fix is pending your "
                + "review.")
        expectEqual(
            ProposalTexts.ciApplyHeld(Self.pr, [.maybePushed, .running]),
            start + "Bifrost couldn't tell whether this reached GitHub, and CI is running again. "
                + "The fix is pending your review.")
    }

    // The clone doesn't have the commit any more. Whether Bifrost makes another one is what counts.
    @Test func aFixThatsGoneSaysWhetherThereWillBeAnother() {
        let gone = "isn't in Bifrost's copy of the repository any more"
        let ends: [(LostFix, String)] = [
            (.madeAgain, ", so it'll make another one if the checks still fail."),
            (
                .leftToUser,
                ". It may have been taken off the branch on purpose, so Bifrost won't make another "
                    + "one by itself."
            ),
        ]
        for (lost, end) in ends {
            expectEqual(ProposalTexts.ciFixLost(lost), "This fix " + gone + end)
            expectEqual(
                ProposalTexts.ciFixLostEvent(Self.pr, lost),
                "Reviews: the CI fix for Owner-A/Repo-A#7 " + gone + end)
        }
    }
}
