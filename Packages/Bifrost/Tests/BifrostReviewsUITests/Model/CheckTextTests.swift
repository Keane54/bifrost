// What Checks says about a check (docs/behaviour/review-window.md, "Checks").
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@Suite("the texts of Checks")
struct CheckTextTests {
    private func check(
        _ outcome: CheckOutcome, need: CheckNeed = .required, passedAs: PassedAs? = nil
    ) -> HeadCheck {
        HeadCheck(name: "build", outcome: outcome, source: .status, passedAs: passedAs, need: need)
    }

    private let log = CheckLog(job: JobRead(workflow: "test", time: 72), step: "unit", body: .gone)

    // That it failed is in the icon, and that it has to pass goes without saying.
    @Test func theRowOnlySaysWhatItsIconDoesnt() {
        let failed = CheckOutcome.failed("FAILURE")
        expectEqual(CheckText.summary(check(failed), nil), "")
        expectEqual(CheckText.summary(check(failed), log), "1m 12s")
        expectEqual(CheckText.summary(check(failed, need: .notRequired), nil), "Optional")
        expectEqual(CheckText.summary(check(failed, need: .notRequired), log), "Optional, 1m 12s")
        expectEqual(
            CheckText.summary(check(.failed("TIMED_OUT"), need: .notRequired), nil),
            "Timed out, optional")
        expectEqual(CheckText.summary(check(.running, need: .notRequired), nil), "Running")
    }

    @Test func theHeadingAlsoSaysWhatRuns() {
        let failed = check(.failed("FAILURE"))
        func running(_ checks: [HeadCheck], onHead: Bool = true) -> String? {
            CheckText.alsoRunning(HeadChecks(rollup: .failing, checks: checks, onHead: onHead))
        }
        expectEqual(running([failed, check(.running), check(.running)]), "2 running")
        // The heading says it itself, or there's nothing to say, or it's about another commit.
        expectEqual(running([check(.running)]), nil)
        expectEqual(running([failed, check(.passed)]), nil)
        expectEqual(running([failed, check(.running)], onHead: false), nil)
    }

    @Test func theFoldedOnesAreOneRow() {
        let passed = check(.passed)
        let skipped = check(.passed, passedAs: .skipped)
        let neutral = check(.passed, passedAs: .neutral)
        #expect(passed.folded == .passed && skipped.folded == .skipped)
        #expect(neutral.folded == .skipped && check(.running).folded == nil)
        expectEqual(CheckText.folded([skipped]), "1 skipped")
        expectEqual(CheckText.folded([skipped, neutral]), "2 skipped or neutral")
        expectEqual(CheckText.folded([passed, passed]), "2 passed")
    }

    @Test func theTipSaysWhereAClickGoes() {
        var one = check(.running)
        expectEqual(CheckText.leads(one), nil)
        one.url = URL(string: "https://github.com/Owner/repo/actions")
        expectEqual(CheckText.leads(one), "Open on GitHub")
        one.url = URL(string: "https://ci.example.com/1")
        expectEqual(CheckText.leads(one), "Open on ci.example.com")
    }
}
