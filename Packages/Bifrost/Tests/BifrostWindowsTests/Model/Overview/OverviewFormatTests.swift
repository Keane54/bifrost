import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Foundation
import Testing

// The cell texts and tones of the Overview (the section "Cell texts" of
// docs/behaviour/overview.md).

private func cost(_ usd: Double, _ region: String = "en_US") -> String {
    OverviewFormat.cost(usd, locale: Locale(identifier: region))
}

@Suite("overview format")
struct OverviewFormatTests {
    // Each row shows the label of its state.
    @Test func theStateLabels() {
        expectEqual(OverviewFormat.stateLabel(.working), "Working")
        expectEqual(OverviewFormat.stateLabel(.needsYou), "Alert")
        expectEqual(OverviewFormat.stateLabel(.error), "Error")
        expectEqual(OverviewFormat.stateLabel(.idle), "Idle")
        expectEqual(OverviewFormat.stateLabel(.parked), "Parked")
    }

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
        expectEqual(cost(1234.5, "en_GB"), "≈US$1,234.50")
        expectEqual(cost(1234.5, "de_DE"), "≈1.234,50\u{A0}$")
        expectEqual(cost(0.0042, "en_GB"), "<US$0.01")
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

    // A cell has 4 units of padding on each side, and a character is 7.2 units wide. The default
    // width of the Cost column holds a cost of three digits with the mark.
    @Test func theDefaultCostWidthHoldsACostOfThreeDigits() {
        let text = cost(123.45, "en_GB")
        #expect(Double(text.count) * 7.2 + 8 <= OverviewColumn.cost.defaultWidth)
    }

    @Test func theBarFillIsFrom0To100() {
        expectEqual([41.6, -5, 140].map { OverviewFormat.barFill($0) }, [41.6, 0, 100])
        expectEqual(OverviewFormat.barFill(nil), 0)
        expectEqual(OverviewFormat.barFill(.nan), 0)
    }

    @Test func theStateToneIsRedForAnErrorAndARedBoxAndYellowForAYellowBox() {
        func tone(_ state: SessionState, _ alert: SessionAlert = .none) -> Tone {
            OverviewFormat.stateTone(overviewRow("a", state: state, alert: alert))
        }
        expectEqual(tone(.needsYou, .yellow(since: 1)), .yellow)
        expectEqual(tone(.needsYou, .red(.prompt, since: 1)), .red)
        expectEqual(tone(.needsYou), .red)
        expectEqual(tone(.error), .red)
        expectEqual(tone(.working), .active)
        expectEqual(tone(.idle), .dim)
        expectEqual(tone(.parked), .parked)
    }

    @Test func thePreviewIsTheFirstThreeLinesWithText() {
        expectEqual(OverviewFormat.previewLines("\n a \n\nb\nc\nd"), ["a", "b", "c"])
        expectEqual(OverviewFormat.previewLines(nil), [])
        expectEqual(OverviewFormat.previewLines(""), [])
        expectEqual(OverviewFormat.previewLines(" \n\t\n"), [])
        expectEqual(OverviewFormat.previewLines("a\r\nb\r\n"), ["a", "b"])
        expectEqual(OverviewFormat.previewLines("a\nb\nc", max: 1), ["a"])
        expectEqual(OverviewFormat.previewLines("a\nb", max: 0), [])
    }
}
