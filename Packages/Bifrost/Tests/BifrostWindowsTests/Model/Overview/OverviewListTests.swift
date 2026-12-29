import BifrostTestSupport
import Testing

@testable import BifrostSessions
@testable import BifrostWindows

private let now = 1_800_000_000_000

// Which session is under which heading, in what order, and what the keys go through
// (docs/behaviour/overview.md, "The groups").
@Suite("Overview list")
@MainActor
struct OverviewListTests {
    private static func names(_ list: OverviewList) -> [String: [String]] {
        let rows = list.sections.map { ($0.group.title, $0.spots.map(name)) }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    private static func name(_ spot: OverviewSpot) -> String {
        switch spot {
        case .row(let id): id
        case .group(let group): "> \(group.title)"
        default: "\(spot)"
        }
    }

    private static func row(_ id: String, _ activity: SessionActivity) -> SessionRow {
        var row = overviewRow(1, id, activity)
        row.sessionId = id
        return row
    }

    @Test func everySessionIsThereOnce() {
        var dismissed = Self.row("d", .testQuestion(now: now))
        dismissed.isDismissed = true
        var read = Self.row("read", .testFinished(now: now))
        (read.state, read.alert) = (.idle, .none)
        let rows = [
            Self.row("parked", SessionActivity(state: .parked)), dismissed, read,
            Self.row("agents", .testAgents(now: now)), Self.row("works", .testWorking(now: now)),
            Self.row("done", .testFinished(now: now)), Self.row("broke", .testError(now: now)),
            Self.row("asks", .testQuestion(now: now)),
        ]
        let list = OverviewList(rows: rows.byName, pulls: PullsWaiting(toReview: ["a"]))
        expectEqual(
            list.sections.map(\.group),
            [.attention, .error, .newResponse, .working, .idle, .dismissed, .parked])
        expectEqual(
            Self.names(list),
            [
                "Needs attention": ["asks", "pulls"], "Errors": ["broke"],
                "New responses": ["done"], "Working": ["agents", "works"], "Idle": ["read"],
                "Dismissed": ["d"], "Parked": ["parked"],
            ])
        #expect(OverviewList(rows: []).sections.isEmpty)
    }

    // A new question goes under the ones that wait already, so none of them moves.
    @Test func theLongestWaitComesFirst() {
        let rows = [
            Self.row("a", .testTwoQuestions(now: now)), Self.row("b", .testApproval(now: now)),
            Self.row("c", .testQuestion(now: now)),
        ]
        expectEqual(Self.names(OverviewList(rows: rows)), ["Needs attention": ["b", "c", "a"]])
    }

    // It counts from the end of the turn, also once its box has turned red. The ones of the same
    // time stay by name, and one without a time comes last.
    @Test func theNewestResponseComesFirst() {
        func done(_ id: String, _ minutes: Int?) -> SessionRow {
            var row = Self.row(id, .testFinished(now: now))
            row.activity.since = minutes.map { now - $0 * 60_000 }
            return row
        }
        var red = done("red", 3)
        red.alert = .red(.escalated, since: now)
        var unknown = done("a", nil)
        unknown.alert = .red(.escalated, since: now - 9 * 60_000)
        let rows = [unknown, done("b", 60), done("c", 5), done("d", 5), red, done("z", 1)]
        expectEqual(
            Self.names(OverviewList(rows: rows)),
            ["New responses": ["z", "red", "c", "d", "a", "b"]])
    }

    @Test func theOthersAreByName() {
        let names = ["s10", "S2", "école", "eagle", "s1"]
        let rows = names.map { Self.row($0, .testWorking(now: now)) }.byName
        expectEqual(rows.map(\.name), ["eagle", "école", "s1", "S2", "s10"])
    }

    // A start isn't a session yet. One whose folder has to be trusted can't go on by itself.
    @Test func aStartIsWhereItsSessionWillBe() {
        let starts = [
            StartingSession(id: 1, name: "new", cwd: "/work/demo/app"),
            StartingSession(
                id: 2, name: "asks", cwd: "/work/demo/web",
                refused: RefusedFolder(path: "/work/demo/web")),
        ]
        let rows = [Self.row("q", .testQuestion(now: now)), Self.row("w", .testWorking(now: now))]
        let list = OverviewList(rows: rows, starting: starts)
        expectEqual(list.sections.map(\.spots), [[.trust, .row("q")], [.start(1), .row("w")]])
        // There's nothing to do with the one that starts, so the keys go past it.
        expectEqual(list.spots, [.trust, .row("q"), .row("w")])
        expectEqual(list.first(in: .working), .row("w"))
    }

    // A folded group is one stop, at its heading. The next alert finds what's in it all the same.
    @Test func theKeysGoPastAFoldedGroup() {
        let rows = [
            Self.row("q", .testQuestion(now: now)), Self.row("a", .testFinished(now: now)),
            Self.row("b", .testFinished(now: now)), Self.row("w", .testWorking(now: now)),
        ]
        let list = OverviewList(rows: rows, folded: [.newResponse, .idle])
        expectEqual(list.spots, [.row("q"), .group(.newResponse), .row("w")])
        expectEqual(list.alerts, [.row("q"), .row("a"), .row("b")])
    }

    @Test func theNextOneInTheGroupComesAfterIt() {
        let rows = ["a", "b", "c"].map { Self.row($0, .testFinished(now: now)) }
        let list = OverviewList(rows: rows + [Self.row("w", .testWorking(now: now))])
        expectEqual(list.neighbour(of: .row("a")), .row("b"))
        expectEqual(list.neighbour(of: .row("c")), .row("b"))
        #expect(list.neighbour(of: .row("w")) == nil)
    }

    @Test func dismissedPullRequestsAreTheLastUnderDismissed() {
        var gone = Self.row("q", .testQuestion(now: now))
        gone.isDismissed = true
        let list = OverviewList(
            rows: [gone], pulls: PullsWaiting(failedChecks: ["a"]), arePullsDismissed: true)
        expectEqual(list.sections.map(\.spots), [[.row("q"), .pulls]])
        expectEqual(list.sections.map(\.group), [.dismissed])
    }
}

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
        expectEqual(Self.line(.testUnknownApproval).text, "")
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
        expectEqual(agents.shortText, "3 agents")
        expectEqual(Self.line(.testListOnly).text, "Working...")
    }

    @Test func aDismissedOneStillSaysWhatItWas() {
        var row = overviewRow(1, "ledger", .testApproval(now: now))
        row.isDismissed = true
        let line = OverviewLine(row, now: now)
        #expect(line.isDismissed && !line.isLoud)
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
