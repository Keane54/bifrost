// The agents of a session in Selected Item (docs/behaviour/actions.md, "The agents of a session").
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostWindows

private let now = 1_800_000_000_000

private func section(
    _ activity: SessionActivity, isOpen: Bool = true, showsEnded: Bool = false,
    picked: String? = nil
) throws -> AgentsSection {
    try #require(
        .of(activity, isOpen: isOpen, showsEnded: showsEnded, picked: picked, now: now))
}

private func ids(_ section: AgentsSection) -> [String] { section.lines.map(\.id) }

@Suite("the agents of a session")
struct AgentsSectionTests {
    @Test("the counts say what runs and what has ended, and only failed ones are red")
    func counts() throws {
        let shown = try section(.testAgents(now: now), isOpen: false)
        expectEqual(
            shown.counts.map(\.text), ["3 running", "1 inactive", "2 finished", "1 failed"])
        expectEqual(shown.counts.filter(\.isRed).map(\.text), ["1 failed"])
        #expect(shown.lines.isEmpty)
        // One whose command has run for long still runs, and one that says nothing doesn't.
        let two = SessionActivity(
            state: .waitingForAgents,
            agents: [nil, ToolRun("npm test", since: 0)].enumerated().map { index, tool in
                SessionAgent(id: "\(index)", tool: tool, lastActivityAt: 0, startedAt: 0)
            })
        expectEqual(try section(two).counts.map(\.text), ["1 running", "1 inactive"])
        #expect(
            AgentsSection.of(
                .testWorking(now: now), isOpen: true, showsEnded: true, picked: nil, now: now)
                == nil)
    }

    @Test("an agent is under the one that started it, and the ended ones are in one line")
    func order() throws {
        let shut = try section(.testAgents(now: now))
        expectEqual(
            ids(shut), ["agent:outlet", "agent:north", "agent:labels", "agent:south", "ended"])
        expectEqual(shut.picked, "agent:outlet")
        guard case .agent(_, let labels) = shut.lines[2] else {
            Issue.record("No agent.")
            return
        }
        expectEqual(labels.depth, 1)
        expectEqual(
            labels.facts.first,
            FactRow(label: "Started by", value: "Stock of the north warehouse"))
        let open = try section(.testAgents(now: now), showsEnded: true, picked: "agent:prices")
        expectEqual(
            ids(open).suffix(4), ["ended", "agent:scanner", "agent:prices", "agent:shop"])
        expectEqual(open.picked, "agent:prices")
    }

    @Test("no running agent is ever missing, whatever its parent is")
    func parents() throws {
        let agents = [
            SessionAgent(id: "done", state: .finished, startedAt: 0, endedAt: 1),
            SessionAgent(id: "child of done", parent: "done", startedAt: now - 5),
            SessionAgent(id: "child of nobody", parent: "gone", startedAt: now - 4),
            SessionAgent(id: "one", parent: "two", startedAt: now - 3),
            SessionAgent(id: "two", parent: "one", startedAt: now - 2),
        ]
        let shown = try section(SessionActivity(state: .waitingForAgents, agents: agents))
        expectEqual(
            Set(ids(shown)),
            [
                "agent:child of done", "agent:child of nobody", "agent:one", "agent:two", "ended",
            ])
        expectEqual(shown.lines.count, 5)
    }

    @Test("an agent that needs approval is on top")
    func approval() throws {
        let agents = [
            SessionAgent(id: "long", startedAt: 0),
            SessionAgent(id: "asks", state: .approval, startedAt: now),
        ]
        let shown = try section(SessionActivity(state: .approval, agents: agents))
        expectEqual(ids(shown), ["agent:asks", "agent:long"])
    }

    @Test("one that went quiet is with the inactive ones, as the counts have it")
    func quiet() throws {
        let agents = [
            SessionAgent(id: "long", lastActivityAt: now, startedAt: 0),
            SessionAgent(id: "quiet", lastActivityAt: now - 3_600_000, startedAt: now - 4_000_000),
        ]
        let shown = try section(SessionActivity(state: .waitingForAgents, agents: agents))
        expectEqual(shown.counts.map(\.text), ["1 running", "1 inactive"])
        expectEqual(ids(shown), ["agent:quiet", "agent:long"])
    }

    @Test("the arrows stop at both ends")
    func steps() throws {
        let shown = try section(.testAgents(now: now), picked: "agent:north")
        expectEqual(shown.step(by: 1), "agent:labels")
        expectEqual(shown.step(by: -5), "agent:outlet")
        expectEqual(shown.step(by: 9), "ended")
    }
}
