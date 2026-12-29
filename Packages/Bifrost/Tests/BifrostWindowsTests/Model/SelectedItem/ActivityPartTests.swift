// The list of Selected Item (docs/behaviour/actions.md, "What runs and what happened").
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostWindows

private let now = 1_800_000_000_000

private func part(_ agents: [SessionAgent]) -> ActivityPart {
    ActivityPart(SessionActivity(state: .waitingForAgents, agents: agents), now: now)
}

private func evening(open: Set<ActivityPart.Line.ID> = []) -> ActivityPart {
    ActivityPart(.testAgents(now: now), history: .test(now: now), open: open, now: now)
}

private func agents(_ names: String...) -> [ActivityPart.Line.ID] { names.map { .agent($0) } }

@Suite("the list of Selected Item")
struct ActivityPartTests {
    // MARK: - What runs

    @Test("an agent is under the one that started it")
    func order() {
        let running = evening().running
        expectEqual(running.map(\.id), agents("outlet", "north", "labels", "south"))
        expectEqual(running.map(\.depth), [0, 0, 1, 0])
        // The first went quiet 25 minutes ago, so it ran until then.
        expectEqual(running.map(\.time), ["23 min", "48 min", "3 min", "48 min"])
        expectEqual(running[0].text, "Last activity 25 min ago")
        expectEqual(running[2].title, "Labels on the shelves")
        expectEqual(running[2].text, "searching")
        expectEqual(
            running[2].more?.facts.first, FactRow("Started by", "Stock of the north warehouse"))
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
        expectEqual(shown.running.count, 4)
        expectEqual(
            Set(shown.running.map(\.id)),
            Set(agents("child of done", "child of nobody", "one", "two")))
    }

    @Test("one that needs approval is on top, and then the ones that went quiet")
    func rank() {
        let shown = part([
            SessionAgent(id: "long", lastActivityAt: now, startedAt: 0),
            SessionAgent(id: "quiet", lastActivityAt: now - 3_600_000, startedAt: now - 4_000_000),
            SessionAgent(id: "asks", state: .approval, startedAt: now),
        ])
        expectEqual(shown.running.map(\.id), agents("asks", "quiet", "long"))
    }

    @Test("two of the same command are two lines")
    func background() {
        var activity = SessionActivity.testBackground(now: now)
        activity.background = ["npm run dev", "npm run dev"]
        let running = ActivityPart(activity, now: now).running
        expectEqual(running.map(\.title), ["npm run dev", "npm run dev"])
        expectEqual(Set(running.map(\.id)).count, 2)
        #expect(running.allSatisfy { $0.sign == .command && $0.more == nil && $0.time.isEmpty })
    }

    // MARK: - What happened

    @Test("what happened has its newest first, with a sign and a line of text")
    func happened() {
        let happened = evening().happened
        expectEqual(
            happened.map(\.title),
            [
                "Agent finished", "New response", "Agent failed", "Agent finished",
                "Requires approval", "New response",
            ])
        expectEqual(happened.map(\.isRed), [false, false, true, false, false, false])
        expectEqual(
            happened.map(\.sign),
            [
                .done, .newResponse, .state(.error), .done, .state(.asks), .newResponse,
            ])
        expectEqual(happened[0].text, "Prices of last year")
        expectEqual(
            happened[1].text, "The first two warehouses are counted. The third one is next.")
        expectEqual(happened[4].text, "npm run count -- north")
        // Only what an agent did has more to open.
        expectEqual(happened.map { $0.more != nil }, [true, false, true, true, false, false])
        expectEqual(happened[2].more?.result, "No scanner is connected to this Mac.")
        // Yesterday's has its day, and the time in the tooltip.
        #expect(happened[0].timeTip.isEmpty && !happened[5].timeTip.isEmpty)
    }

    @Test(
        "what the card shows isn't here as well",
        arguments: [
            (SessionActivity.testFinished(now: now), SessionEvent.Kind.finished),
            (.testQuestion(now: now), .question), (.testApproval(now: now), .approval),
            (.testError(now: now), .error), (.testInterrupted(now: now), .interrupted),
        ])
    func inTheCard(_ activity: SessionActivity, _ kind: SessionEvent.Kind) {
        let agent = SessionActivity.testAgents(now: now).endedAgents.first
        let history = [
            SessionEvent(id: 4, at: now - 1, kind: .finished, agent: agent),
            SessionEvent(id: 3, at: now - 2, kind: kind, text: "Newest."),
            SessionEvent(id: 2, at: now - 3, kind: kind, text: "Older."),
        ]
        func texts(_ activity: SessionActivity, hasCard: Bool = true) -> [String?] {
            ActivityPart(activity, history: history, hasCard: hasCard, now: now).happened
                .map(\.text)
        }
        expectEqual(texts(activity).dropFirst(), ["Older."])
        expectEqual(texts(activity, hasCard: false).dropFirst(), ["Newest.", "Older."])
        // One that works again has gone on, so all of it has happened.
        expectEqual(texts(.testWorking(now: now)).dropFirst(), ["Newest.", "Older."])
    }

    @Test("an agent that was woken again has its last end, and a line for each one before")
    func wokenAgain() {
        let first = SessionAgent(id: "a", state: .finished, task: "Count", endedAt: now - 9)
        var last = first
        last.endedAt = now - 5
        let history = [
            SessionEvent(id: 2, at: now - 5, kind: .finished, agent: last),
            SessionEvent(id: 1, at: now - 9, kind: .finished, agent: first),
        ]
        func ids(_ agents: [SessionAgent]) -> [ActivityPart.Line.ID] {
            let activity = SessionActivity(agents: agents)
            return ActivityPart(activity, history: history, now: now).lines.map(\.id)
        }
        expectEqual(ids([last]), [.agent("a"), .event(1)])
        var again = first
        (again.state, again.endedAt) = (.working, nil)
        expectEqual(ids([again]), [.agent("a"), .event(2), .event(1)])
    }

    @Test("with nothing to list there's nothing")
    func nothing() {
        #expect(ActivityPart(.testFinished(now: now), now: now).isEmpty)
        #expect(ActivityPart(SessionActivity(state: .parked), now: now).isEmpty)
        #expect(ActivityPart(.testFinished(now: now), now: now).step(from: nil, by: 1) == nil)
    }

    // MARK: - While somebody's at it

    // An agent ends, another starts, and there's a response: the lines that were there keep their
    // order with what they say now, and the new ones come in above them.
    @Test("nothing changes places while somebody's at the list")
    func holding() {
        let old = evening(open: [.agent("south")])
        var activity = SessionActivity.testAgents(now: now)
        activity.agents.removeAll { $0.id == "outlet" }
        activity.agents.append(SessionAgent(id: "new", state: .approval, startedAt: now))
        var history = [SessionEvent].test(now: now)
        let south = SessionAgent(
            id: "south", state: .finished, task: "Stock of the south warehouse", endedAt: now,
            result: "Nothing is missing.")
        activity.agents.removeAll { $0.id == "south" }
        activity.agents.append(south)
        history.insert(SessionEvent(id: 7, at: now, kind: .finished, agent: south), at: 0)
        history.insert(SessionEvent(id: 8, at: now, kind: .question, text: "Which one?"), at: 0)
        let newest = ActivityPart(activity, history: history, open: [.agent("south")], now: now)
        let held = newest.holding(old)
        expectEqual(held.running.map(\.id), agents("new") + old.running.map(\.id))
        expectEqual(held.happened.map(\.id), [.event(8)] + old.happened.map(\.id))
        // The one that ended says so where it is, and stays open.
        let ended = held.running.last
        expectEqual(ended?.title, "Agent finished")
        expectEqual(ended?.more?.result, "Nothing is missing.")
        #expect(ended?.isOpen == true)
        // One that's gone altogether is there until somebody leaves.
        expectEqual(held.running[1], old.running[0])
        #expect(!newest.lines.contains { $0.id == .agent("outlet") })
        expectEqual(newest.holding(newest), newest)
    }

    // MARK: - The keyboard

    @Test("the arrows go through both parts and stop at both ends")
    func steps() {
        let shown = evening()
        expectEqual(shown.picked(nil), .agent("outlet"))
        expectEqual(shown.picked(.agent("gone")), .agent("outlet"))
        expectEqual(shown.step(from: .agent("north"), by: 1), .agent("labels"))
        expectEqual(shown.step(from: .agent("south"), by: 1), .agent("prices"))
        expectEqual(shown.step(from: .agent("north"), by: -5), .agent("outlet"))
        expectEqual(shown.step(from: .agent("north"), by: 99), .event(1))
    }

    // The next one under it, and at the end the one over it. One that comes in takes nothing.
    @Test("when the line of the keyboard goes, it's on the one next to it")
    func pickGone() {
        func commands(_ names: String...) -> ActivityPart {
            ActivityPart(SessionActivity(state: .finished, background: names), now: now)
        }
        func id(_ name: String) -> ActivityPart.Line.ID { .command(name, copy: 1) }
        let old = commands("one", "two", "three")
        expectEqual(commands("new", "one", "two").picked(id("one"), after: old), id("one"))
        expectEqual(commands("new", "one", "three").picked(id("two"), after: old), id("three"))
        expectEqual(commands("new", "one", "two").picked(id("three"), after: old), id("two"))
        expectEqual(commands("new").picked(id("two"), after: old), id("new"))
        #expect(commands().picked(id("two"), after: old) == nil)
    }
}
