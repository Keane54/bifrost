// The groups of the Fixed layout's sessions column in their order, with their titles and the line
// under each name.
import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Testing

private let now = 1_000_000_000

private func row(
    _ id: String, _ state: SessionState, _ activity: SessionActivity.State? = nil,
    _ alert: SessionAlert = .none, tool: ToolRun? = nil, agents: Int = 0
) -> SessionRow {
    var row = SessionRow.test(sessionId: id, name: id, cwd: "/Users/o/demo/web", state: state)
    row.alert = alert
    row.activity = SessionActivity(
        state: activity, since: alert.since, lastActivityAt: now, tool: tool,
        agents: (0..<agents).map { SessionAgent(id: "a\($0)") })
    return row
}

private func group(_ group: SessionGroup, _ rows: [SessionRow]) -> FixedSessionGroup {
    FixedSessionGroup(group: group, items: rows.map(FixedItem.row))
}

@Suite("the Fixed layout's session groups")
struct FixedSessionGroupsTests {
    // Every state a session can be in, in the order of the list. The line under a name has the
    // project where the title already says how it stands.
    @Test func eachSessionIsWithThoseLikeIt() {
        var dismissed = row("dismissed", .needsYou, .question, .red(.question, since: 60))
        dismissed.isDismissed = true
        let rows = [
            dismissed, row("quiet", .idle, .finished), row("old", .parked, .parked),
            row("yellow", .needsYou, .finished, .yellow(since: 30)),
            row("red", .needsYou, .finished, .red(.escalated, since: 40)),
            row("agents", .needsYou, .waitingForAgents, .yellow(since: 50), agents: 2),
            row("tool", .working, .working, tool: ToolRun("Bash", since: now - 4 * 60_000)),
            row("question", .needsYou, .question, .red(.question, since: 20)),
            row("approval", .needsYou, .approval, .red(.prompt, since: 10)),
            row("ended", .parked, .error), row("failed", .error, .error, .red(.error, since: 5)),
        ]
        let shown = FixedSessionGroups.groups(rows, starting: []).map { group in
            [FixedSessionGroups.title(group)]
                + group.items.map { item in
                    guard case .row(let row) = item else { return "a start" }
                    return "\(row.name): \(FixedSessionGroups.subtitle(row, now: now))"
                }
        }
        expectEqual(
            shown,
            [
                [
                    "Needs attention (2)", "approval: Requires approval", "question: Question",
                ],
                ["Errors (2)", "ended: demo/web", "failed: demo/web"],
                ["New responses (2)", "red: demo/web", "yellow: demo/web"],
                ["Working (2)", "agents: Waiting for 2 agents", "tool: Working, Bash, 4 min"],
                ["Idle (1)", "quiet: demo/web"], ["Dismissed (1)", "dismissed: Question"],
                ["Parked (1)", "old: demo/web"],
            ])
        #expect(FixedSessionGroups.groups([], starting: []).isEmpty)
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
}
