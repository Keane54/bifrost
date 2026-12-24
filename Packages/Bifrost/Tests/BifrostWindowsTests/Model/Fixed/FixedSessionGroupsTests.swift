// The groups of the Fixed layout's sessions column: Needs you, Working, Idle and Parked, in that
// order, with the line under each name.
import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Testing

private func row(
    _ id: String, _ state: SessionState, cwd: String = "/p", waitingFor: String? = nil
) -> SessionRow {
    var row = SessionRow.test(sessionId: id, name: id, cwd: cwd, state: state)
    row.waitingFor = waitingFor
    return row
}

private func group(_ group: FixedGroup, _ rows: [SessionRow]) -> FixedSessionGroup {
    FixedSessionGroup(group: group, items: rows.map(FixedItem.row))
}

@Suite("the Fixed layout's session groups")
struct FixedSessionGroupsTests {
    @Test func needsYouComesFirstAndHoldsErrors() {
        let (a, b, c) = (row("a", .idle), row("b", .working), row("c", .needsYou))
        let (d, e) = (row("d", .error), row("e", .parked))
        expectEqual(
            FixedSessionGroups.groups([a, b, c, d, e], starting: []),
            [
                group(.needsYou, [c, d]), group(.working, [b]), group(.idle, [a]),
                group(.parked, [e]),
            ])
        // The rows keep the order they came in, not an order of their own.
        let (z, y) = (row("z", .idle), row("y", .idle))
        expectEqual(FixedSessionGroups.groups([z, y], starting: []), [group(.idle, [z, y])])
        let errorFirst = FixedSessionGroups.groups([d, c], starting: [])
        expectEqual(errorFirst, [group(.needsYou, [d, c])])
    }

    @Test func emptyGroupsDontShow() {
        #expect(FixedSessionGroups.groups([], starting: []).isEmpty)
        let (a, e) = (row("a", .idle), row("e", .parked))
        expectEqual(
            FixedSessionGroups.groups([e, a], starting: []),
            [
                group(.idle, [a]), group(.parked, [e]),
            ])
    }

    // A start shows only until the list has its row, so a listed one doesn't show twice.
    @Test func startingSessionsLeadWorking() {
        let b = row("b", .working)
        let first = StartingSession(id: 1, name: "one", cwd: "/p")
        let second = StartingSession(id: 2, name: "two", cwd: "/p")
        expectEqual(
            FixedSessionGroups.groups([b], starting: [first, second]),
            [
                FixedSessionGroup(
                    group: .working, items: [.starting(first), .starting(second), .row(b)])
            ])
        expectEqual(
            FixedSessionGroups.groups([], starting: [first]),
            [
                FixedSessionGroup(group: .working, items: [.starting(first)])
            ])
        let listed = StartingSession(id: 3, name: "three", cwd: "/p", shortId: "aaaaaaaa")
        expectEqual(
            FixedSessionGroups.groups([b], starting: [listed]), [group(.working, [b])])
    }

    @Test func titlesCountTheItems() {
        let start = StartingSession(id: 1, name: "one", cwd: "/p")
        let rows = [row("a", .idle), row("b", .working), row("c", .needsYou), row("d", .error)]
        let titles = FixedSessionGroups.groups(rows + [row("e", .parked)], starting: [start])
            .map(FixedSessionGroups.title)
        expectEqual(titles, ["Needs you · 2", "Working · 2", "Idle · 1", "Parked · 1"])
    }

    @Test func theSubtitleIsWhatTheSessionWaitsForElseItsProject() {
        let cwd = "/Users/o/Developer/app"
        let waiting = "Approve the edit of README.md"
        let subtitle = FixedSessionGroups.subtitle
        expectEqual(subtitle(row("c", .needsYou, cwd: cwd, waitingFor: waiting)), waiting)
        expectEqual(subtitle(row("d", .error, cwd: cwd, waitingFor: waiting)), waiting)
        expectEqual(subtitle(row("c", .needsYou, cwd: cwd, waitingFor: "")), "Developer/app")
        expectEqual(subtitle(row("c", .needsYou, cwd: cwd)), "Developer/app")
        // Only a session that needs you is waiting, so an old value on another row doesn't show.
        for state in [SessionState.working, .idle, .parked] {
            expectEqual(subtitle(row("a", state, cwd: cwd, waitingFor: waiting)), "Developer/app")
        }
    }
}
