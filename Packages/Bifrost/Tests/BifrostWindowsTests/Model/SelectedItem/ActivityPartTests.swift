// The Activity tab of Selected Item (docs/behaviour/actions.md, "The Activity tab").
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostWindows

private let now = 1_800_000_000_000

private func ids(_ part: ActivityPart) -> [String] { part.agents.map(\.id) }

private func part(_ agents: [SessionAgent]) -> ActivityPart {
    ActivityPart(SessionActivity(state: .waitingForAgents, agents: agents), now: now)
}

@Suite("the Activity tab")
struct ActivityPartTests {
    @Test("an agent is under the one that started it, and the ones that ended come last")
    func order() throws {
        let shown = ActivityPart(.testAgents(now: now), now: now)
        expectEqual(
            ids(shown), ["outlet", "north", "labels", "south", "scanner", "prices", "shop"])
        expectEqual(shown.running, 4)
        expectEqual(shown.picked, "outlet")
        let labels = shown.agents[2]
        expectEqual(labels.depth, 1)
        expectEqual(labels.line, "searching, 3 min")
        expectEqual(
            labels.facts.first,
            FactRow(label: "Started by", value: "Stock of the north warehouse"))
        expectEqual(shown.agents[0].line, "Last activity 25 min ago")
        expectEqual(shown.agents[4].line, "Failed 26 min ago")
        #expect(shown.agents.allSatisfy { !$0.isOpen })
    }

    @Test("no running agent is ever missing, whatever its parent is")
    func parents() {
        let shown = part([
            SessionAgent(id: "done", state: .finished, startedAt: 0, endedAt: 1),
            SessionAgent(id: "child of done", parent: "done", startedAt: now - 5),
            SessionAgent(id: "child of nobody", parent: "gone", startedAt: now - 4),
            SessionAgent(id: "one", parent: "two", startedAt: now - 3),
            SessionAgent(id: "two", parent: "one", startedAt: now - 2),
        ])
        expectEqual(
            Set(ids(shown)), ["child of done", "child of nobody", "one", "two", "done"])
        expectEqual(shown.agents.count, 5)
    }

    @Test("one that needs approval is on top, and then the ones that went quiet")
    func rank() {
        let shown = part([
            SessionAgent(id: "long", lastActivityAt: now, startedAt: 0),
            SessionAgent(id: "quiet", lastActivityAt: now - 3_600_000, startedAt: now - 4_000_000),
            SessionAgent(id: "asks", state: .approval, startedAt: now),
        ])
        expectEqual(ids(shown), ["asks", "quiet", "long"])
    }

    @Test("the arrows stop at both ends")
    func steps() {
        let shown = ActivityPart(.testAgents(now: now), picked: "north", now: now)
        expectEqual(shown.step(by: 1), "labels")
        expectEqual(shown.step(by: -5), "outlet")
        expectEqual(shown.step(by: 9), "shop")
        #expect(ActivityPart(.testWorking(now: now), now: now).step(by: 1) == nil)
    }

    @Test("what happened while the user was away is only that of the session")
    func recent() {
        func shown(_ session: String) -> ActivityPart {
            ActivityPart(SessionActivity(), recent: .test(now: now), session: session, now: now)
        }
        let stock = shown("stock-count")
        expectEqual(stock.away, "4h")
        expectEqual(stock.events.map(\.kind), ["Finished", "Finished", "Failed", "Question"])
        expectEqual(stock.events.map(\.isRed), [false, false, true, false])
        expectEqual(stock.events[2].text, "Check of the scanner")
        expectEqual(stock.events[3].text, "Which warehouse should be counted first?")
        expectEqual(shown("search-copy").events.map(\.kind), ["New response"])
        // Nothing of it runs, so the tab has no number.
        #expect(stock.running == 0 && !stock.isEmpty)
        #expect(shown("somewhere else").isEmpty)
    }

    @Test("a background process counts as running")
    func background() {
        let shown = ActivityPart(.testBackground(now: now), now: now)
        expectEqual(shown.background, ["npm run dev"])
        #expect(shown.running == 1 && !shown.isEmpty)
    }
}
