import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Foundation
import Testing

// The short texts of a session: its project, cost, context and age.

private func cost(_ usd: Double, _ region: String = "en_US") -> String {
    OverviewFormat.cost(usd, locale: Locale(identifier: region))
}

@Suite("overview format")
struct OverviewFormatTests {
    @Test func theShownContextBandUsesTheRoundedPercent() {
        expectEqual(OverviewFormat.shownContextBand(39.4), .low)
        expectEqual(OverviewFormat.shownContextBand(39.6), .mid)
        expectEqual(OverviewFormat.shownContextBand(69.6), .high)
        expectEqual(OverviewFormat.shownContextBand(39.5), .mid)
        #expect(OverviewFormat.shownContextBand(nil) == nil)
        #expect(OverviewFormat.shownContextBand(.nan) == nil)
    }

    @Test func theContextBandIsLowBelow40MidBelow70AndHighFrom70() {
        expectEqual(OverviewFormat.contextBand(0), .low)
        expectEqual(OverviewFormat.contextBand(39.9), .low)
        expectEqual(OverviewFormat.contextBand(40), .mid)
        expectEqual(OverviewFormat.contextBand(69.9), .mid)
        expectEqual(OverviewFormat.contextBand(70), .high)
        expectEqual(OverviewFormat.contextBand(100), .high)
        #expect(OverviewFormat.contextBand(nil) == nil)
        #expect(OverviewFormat.contextBand(.nan) == nil)
        #expect(OverviewFormat.contextBand(.infinity) == nil)
    }

    @Test func theProjectLabelIsTheLastTwoPartsOfThePath() {
        expectEqual(OverviewFormat.projectLabel("/Users/o/Developer/bifrost"), "Developer/bifrost")
        expectEqual(OverviewFormat.projectLabel("/a"), "a")
        expectEqual(OverviewFormat.projectLabel("/"), "/")
        expectEqual(OverviewFormat.projectLabel("//"), "/")
        expectEqual(OverviewFormat.projectLabel(""), "")
        expectEqual(OverviewFormat.projectLabel("/x/y/"), "x/y")
        expectEqual(OverviewFormat.projectLabel("a//b"), "a/b")
    }

    @Test func theProjectLabelOfAClaudeWorktreeIsItsRepository() {
        expectEqual(
            OverviewFormat.projectLabel("/Users/o/Developer/bifrost/.claude/worktrees/fix-a"),
            "Developer/bifrost")
        expectEqual(
            OverviewFormat.projectLabel("/Users/o/Developer/bifrost/.claude/worktrees/fix-a/src"),
            "Developer/bifrost")
    }

    @Test func theCostAndPercentTexts() {
        expectEqual(cost(0.4249), "≈$0.42")
        expectEqual(cost(0), "≈$0.00")
        expectEqual(OverviewFormat.percent(41.6), "42%")
        expectEqual(OverviewFormat.percent(0), "0%")
    }

    @Test func aCostOrPercentWithNoFiniteValueHasNoText() {
        expectEqual(OverviewFormat.cost(nil), "")
        expectEqual(OverviewFormat.cost(.nan), "")
        expectEqual(OverviewFormat.percent(nil), "")
        expectEqual(OverviewFormat.percent(.nan), "")
        expectEqual(OverviewFormat.percent(.infinity), "")
    }

    // A half rounds up, also below zero.
    @Test func thePercentRoundsAHalfUp() {
        expectEqual(OverviewFormat.percent(2.5), "3%")
        expectEqual(OverviewFormat.percent(-2.5), "-2%")
        expectEqual(OverviewFormat.percent(-0.4), "0%")
        expectEqual(OverviewFormat.percent(0.49999999999999994), "0%")
    }

    @Test func aCostAbove0AndBelowOneCentIsBelowOneCent() {
        expectEqual(cost(0.0042), "<$0.01")
        expectEqual(cost(0.0099), "<$0.01")
        expectEqual(cost(0.00001), "<$0.01")
        expectEqual(cost(0.01), "≈$0.01")
    }

    // The cost from Claude Code is a simulated API cost, so it has the mark of an approximate
    // value. The text keeps two decimals.
    @Test func theCostHasTheApproximateMark() {
        expectEqual(cost(1.234), "≈$1.23")
        expectEqual(cost(12), "≈$12.00")
        expectEqual(cost(1234.5), "≈$1,234.50")
        expectEqual(OverviewFormat.cost(.infinity), "")
        expectEqual(cost(-1), "≈-$1.00")
    }

    // The cost is in US dollars in every region, in the format of that region.
    @Test func theCostKeepsItsCurrencyInEachRegion() {
        expectEqual(cost(1234.5, "en_GB"), "≈$1,234.50")
        expectEqual(cost(1234.5, "de_DE"), "≈1.234,50\u{A0}$")
        expectEqual(cost(0.0042, "en_GB"), "<$0.01")
    }

    // A cost halfway between two cent values goes up.
    @Test func aCostExactlyHalfwayRoundsUp() {
        expectEqual(cost(0.125), "≈$0.13")
        expectEqual(cost(0.375), "≈$0.38")
        expectEqual(cost(0.625), "≈$0.63")
        expectEqual(cost(2.875), "≈$2.88")
        expectEqual(cost(1.005), "≈$1.00")
        expectEqual(cost(0.995), "≈$1.00")
    }

    @Test func theBarFillIsFrom0To100() {
        expectEqual([41.6, -5, 140].map { OverviewFormat.barFill($0) }, [41.6, 0, 100])
        expectEqual(OverviewFormat.barFill(nil), 0)
        expectEqual(OverviewFormat.barFill(.nan), 0)
    }

    @Test func theStateIsRedForAnErrorAndAPromptAndCyanForANewResponse() {
        func tone(_ state: SessionState, _ alert: SessionAlert = .none) -> Tone {
            var row = SessionRow.test(state: state)
            row.alert = alert
            return OverviewFormat.stateTone(row)
        }
        expectEqual(tone(.needsYou, .yellow(since: 1)), .new)
        expectEqual(tone(.needsYou, .red(.escalated, since: 1)), .new)
        expectEqual(tone(.needsYou, .red(.prompt, since: 1)), .red)
        expectEqual(tone(.error), .red)
        expectEqual(tone(.working), .active)
        expectEqual(tone(.idle), .dim)
        expectEqual(tone(.parked), .parked)
    }

    // The age changes when its text does.
    @Test func theAgeIsShort() {
        let now = 1_800_000_000_000
        func age(_ seconds: Int) -> String { OverviewFormat.age(now - seconds * 1000, now: now) }
        expectEqual([0, 59, 60, 3_599].map(age), ["now", "now", "1 min", "59 min"])
        expectEqual([3_600, 86_399, 86_400].map(age), ["1 h", "23 h", "1 d"])
        // A clock that went back, and a time from a broken file.
        expectEqual(age(-90), "now")
        expectEqual(OverviewFormat.age(.min, now: now), "now")
        for seconds in [0, 59, 60, 3_599, 3_600] {
            let step = OverviewFormat.ageStep(now - seconds * 1000, now: now)
            let next = now + Int(step.components.seconds) * 1000
            #expect(
                OverviewFormat.age(now - seconds * 1000, now: next) != age(seconds), "\(seconds)")
        }
    }
}
