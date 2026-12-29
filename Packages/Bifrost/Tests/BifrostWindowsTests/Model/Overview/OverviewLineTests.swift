import BifrostTestSupport
import Testing

@testable import BifrostSessions
@testable import BifrostWindows

private let now = 1_800_000_000_000

// What a row says (docs/behaviour/overview.md, "A row").
@Suite("Overview line")
@MainActor
struct OverviewLineTests {
    private static func line(_ activity: SessionActivity) -> OverviewLine {
        OverviewLine(overviewRow(1, "ledger", activity, cwd: "/work/demo/shop"), now: now)
    }

    @Test func itSaysWhatItNeeds() {
        let question = Self.line(.testQuestion(now: now))
        expectEqual(question.state, "Question")
        #expect(question.text.hasPrefix("Somebody can press Retry a day later"))
        expectEqual(question.age, "4 min")
        let approval = Self.line(.testApproval(now: now, agent: "Prices"))
        expectEqual(approval.state, "Requires approval")
        expectEqual(
            approval.text, "Prices: psql \"$LEDGER_URL\" -f migrations/0042_fix_rounding.sql")
        expectEqual(Self.line(.testError(now: now)).text, "5-hour limit reached, resets at 16:20.")
        expectEqual(Self.line(.testUnknownApproval).state, "Requires approval")
        // Without its words it says what it waits for.
        expectEqual(Self.line(.testUnknownApproval).text, "Requires approval")
    }

    @Test func aResponseShowsHowItStarts() {
        var activity = SessionActivity.testFinished(now: now)
        activity.lastResponse = "## Done\n\n**All** of `it` works.\n```\nnpm test\n```\n- One left"
        expectEqual(Self.line(activity).text, "Done All of it works. npm test One left")
        #expect(Self.line(activity).state == nil)
    }

    @Test func aTableInAResponseIsLeftOutOfItsLine() {
        var activity = SessionActivity.testFinished(now: now)
        let table = "| Part | State |\n|:--|--:|\n| Refunds | Ready |\n"
        activity.lastResponse = "## Ready\n\n\(table)\nTwo things `a || b` changed."
        expectEqual(Self.line(activity).text, "Ready Two things a || b changed.")
        activity.lastResponse = table
        expectEqual(Self.line(activity).text, "Part State Refunds Ready")
    }

    // The tool has the room of a wide panel, and the time is its own.
    @Test func aWorkingOneSaysWhatItDoes() {
        let tool = Self.line(.testLongTool(now: now))
        expectEqual(tool.text, "npm run e2e")
        expectEqual(tool.age, "34 min")
        let agents = Self.line(.testAgents(now: now))
        expectEqual(agents.text, "Waiting for 3 agents")
        expectEqual(Self.line(.testListOnly).text, "Working...")
    }

    @Test func aDismissedOneStillSaysWhatItWas() {
        var row = overviewRow(1, "ledger", .testApproval(now: now))
        row.isDismissed = true
        let line = OverviewLine(row, now: now)
        #expect(line.isDismissed)
        expectEqual(line.state, "Requires approval")
    }

    // A screen reader gets all of it, also what only the sign shows.
    @Test func aScreenReaderHearsAllOfIt() {
        var row = overviewRow(1, "search", .testFinished(now: now), cwd: "/work/demo/shop")
        row.activity.lastResponse = "It works."
        row.usage = LiveUsage(contextPercent: 41.6)
        row.watch = RowWatch(colour: .amber, order: 0)
        expectEqual(
            OverviewLine(row, now: now).spoken,
            "search, New response, It works., shop, Context 42%, 6 min, Watched")
    }
}
