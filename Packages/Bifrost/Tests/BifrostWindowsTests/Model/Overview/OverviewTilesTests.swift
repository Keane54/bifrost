import BifrostTestSupport
import Testing

@testable import BifrostSessions
@testable import BifrostWindows

private let now = 1_800_000_000_000

// Which session is in which tile, in what order, and what the keys go through
// (docs/behaviour/overview.md, "The tiles").
@Suite("Overview tiles")
@MainActor
struct OverviewTilesTests {
    private static func names(_ tiles: OverviewTiles) -> [TileKind: [String]] {
        Dictionary(uniqueKeysWithValues: tiles.tiles.map { ($0.kind, $0.spots.map(name)) })
    }

    private static func name(_ spot: OverviewSpot) -> String { spot.session ?? "\(spot)" }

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
        let tiles = OverviewTiles(rows: rows.byName, pulls: PullsWaiting(toReview: ["a", "b"]))
        expectEqual(tiles.tiles.map(\.kind), TileKind.allCases)
        let names = Self.names(tiles)
        expectEqual(Set(names[.attention] ?? []), ["asks", "broke"])
        expectEqual(names[.newResponse], ["done"])
        expectEqual(names[.working], ["agents", "works"])
        expectEqual(names[.idle], ["read"])
        expectEqual(names[.dismissed], ["d"])
        expectEqual(names[.parked], ["parked"])
        // The number is that of the pull requests, and there's a row for each thing they need.
        expectEqual(tiles[.pulls]?.spots, [.pulls(.review)])
        expectEqual(tiles[.pulls]?.count, 2)
        #expect(OverviewTiles(rows: []).tiles.isEmpty)
    }

    // Only what has come into Needs attention, once and under what's there. A tile that's empty
    // after it goes.
    @Test func tilesThatStayStillTakeWhatNeedsAttention() {
        func tiles(_ asking: [String], _ working: [String], _ done: [String]) -> OverviewTiles {
            OverviewTiles(
                rows: asking.map { Self.row($0, .testQuestion(now: now)) }
                    + working.map { Self.row($0, .testWorking(now: now)) }
                    + done.map { Self.row($0, .testFinished(now: now)) })
        }
        let old = tiles(["a"], ["b"], ["c"])
        let taken = old.taking(attentionOf: tiles(["b", "new"], ["c"], ["d"]))
        expectEqual(Self.names(taken), [.attention: ["a", "b", "new"], .newResponse: ["c"]])
        expectEqual(taken.tiles.map(\.count), [2, 1])
        expectEqual(old.taking(attentionOf: tiles(["a"], [], ["b", "c"])), old)
        let first = tiles([], ["b"], []).taking(attentionOf: tiles(["new"], ["b"], []))
        expectEqual(first.tiles.map(\.kind), [.attention, .working])
    }

    // A new question goes under the ones that wait already, so none of them moves. An error is one
    // of them.
    @Test func theLongestWaitComesFirst() {
        func waits(_ id: String, _ activity: SessionActivity, _ minutes: Int) -> SessionRow {
            var row = Self.row(id, activity)
            row.activity.since = now - minutes * 60_000
            return row
        }
        let rows = [
            waits("a", .testTwoQuestions(now: now), 2), waits("b", .testApproval(now: now), 9),
            waits("c", .testQuestion(now: now), 4), waits("e", .testError(now: now), 5),
        ]
        expectEqual(Self.names(OverviewTiles(rows: rows)), [.attention: ["b", "e", "c", "a"]])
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
            Self.names(OverviewTiles(rows: rows)),
            [.newResponse: ["z", "red", "c", "d", "a", "b"]])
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
        let tiles = OverviewTiles(rows: rows, starting: starts)
        expectEqual(tiles.tiles.map(\.spots), [[.trust, .row("q")], [.start(1), .row("w")]])
        // There's nothing to do with the one that starts, so the keys go past it.
        expectEqual(tiles.spots, [.trust, .row("q"), .row("w")])
    }

    @Test func theNextOneInItsTileComesAfterIt() {
        let rows = ["a", "b", "c"].map { Self.row($0, .testFinished(now: now)) }
        let tiles = OverviewTiles(rows: rows + [Self.row("w", .testWorking(now: now))])
        expectEqual(tiles.neighbour(of: .row("a")), .row("b"))
        expectEqual(tiles.neighbour(of: .row("c")), .row("b"))
        #expect(tiles.neighbour(of: .row("w")) == nil)
        expectEqual(tiles.alerts, [.row("a"), .row("b"), .row("c")])
    }

    @Test func dismissedPullRequestsAreTheLastUnderDismissed() {
        var gone = Self.row("q", .testQuestion(now: now))
        gone.isDismissed = true
        let tiles = OverviewTiles(
            rows: [gone], pulls: PullsWaiting(failedChecks: ["a"]), arePullsDismissed: true)
        expectEqual(Self.names(tiles), [.dismissed: ["q", "\(OverviewSpot.pulls(.failedChecks))"]])
        #expect(tiles.alerts.isEmpty)
    }
}
