import BifrostTestSupport
import Testing

@testable import BifrostSessions

// What a background session's state in the session list adds to its status. The order and the
// values are what real sessions gave on 25 December 2026 (Claude Code 2.1.358). A time is in
// milliseconds.

private func line(_ name: HookEventName, _ at: Int, _ doing: LiveDoing, _ answer: String? = nil)
    -> HookEvent
{
    HookEvent(name, "s1", at: at, lastAssistantMessage: answer, doing: doing)
}

// One session, with the mod or without it.
private struct Trial {
    var registry = BifrostSessionsTests.registry()
    let live: Bool

    init(live: Bool, pr: Bool = false) {
        self.live = live
        if pr { registry.expectPrSession("alpha") }
    }

    var row: SessionRow { registry.rows()[0] }
    var state: SessionActivity.State? { row.activity.state }

    mutating func list(
        _ at: Int, _ status: AgentStatus, _ state: AgentJobState?, waitingFor: String? = nil
    ) {
        registry.applyAgents(
            [bg(status: status, waitingFor: waitingFor, state: state)], sampledAt: at)
    }

    // The turn starts, and the list says so 2 s later.
    mutating func starts(_ at: Int) {
        if live {
            registry.applyEvents([line(.userPromptSubmit, at, LiveDoing(turn: at))], now: at)
        }
        list(at + 2000, .busy, .working)
    }

    mutating func ends(
        _ at: Int, _ answer: String? = "Done.", interrupted: Bool = false, agents: Int = 0,
        background: [String] = []
    ) {
        guard live else { return }
        let agents = (0..<agents).map { SessionAgent(id: "a\($0)", startedAt: 1) }
        registry.applyEvents(
            [
                line(
                    interrupted ? .turnAborted : .stop, at,
                    LiveDoing(
                        status: agents.isEmpty ? .idle : .busy,
                        end: .init(at: at, isInterrupted: interrupted), background: background,
                        agents: agents), answer)
            ], now: at)
    }
}

@Suite("the state of a background session")
struct JobStateTests {
    // MARK: - A question in ordinary words

    @Test(arguments: [false, true]) func aQuestionInOrdinaryWordsIsAQuestion(live: Bool) {
        var t = Trial(live: live)
        t.starts(1000)
        t.ends(5000, "All three are renamed.\n\nShould the tests go too?")
        t.list(5300, .idle, .blocked)
        expectEqual(t.state, .question)
        // The box has the time of the end where that's known, and it doesn't stop a message.
        expectEqual(t.row.alert, .red(.question, since: live ? 5000 : 5300))
        #expect(!t.row.alert.blocksPrompt)
        let text = "Should the tests go too?"
        expectEqual(t.row.activity.request, live ? .questions([SessionQuestion(text)]) : nil)
        // It's asked once, so the response goes up to it.
        expectEqual(t.row.activity.lastResponse, live ? "All three are renamed." : nil)
        expectEqual(t.row.activity.respondedAt, live ? 5000 : nil)
        // It stays through the next lists.
        let row = t.row
        t.list(7300, .idle, .blocked)
        expectEqual(t.row.alert, row.alert)

        // A message is the answer.
        if live {
            t.registry.applyEvents(
                [line(.userPromptSubmit, 8000, LiveDoing(turn: 8000))], now: 8000)
            expectEqual(t.state, .working)
            // The list needs a moment to notice.
            t.list(8100, .idle, .blocked)
            #expect(t.state != .question)
        }
        t.list(10_000, .busy, .working)
        expectEqual(t.state, .working)
        expectEqual(t.row.alert, SessionAlert.none)
    }

    // A long answer says last what it wants to know.
    @Test func theQuestionIsTheEndOfTheAnswer() throws {
        var t = Trial(live: true)
        t.starts(1000)
        t.ends(5000, String(repeating: "word ", count: 400) + "Which one?")
        t.list(5300, .idle, .blocked)
        guard case .questions(let questions)? = t.row.activity.request else {
            Issue.record("There's no question.")
            return
        }
        let text = try #require(questions.first?.text)
        #expect(text.hasSuffix("Which one?") && text.count <= ActivityText.questionMax + 1)
    }

    // The list says busy as long as the command runs.
    @Test(arguments: [false, true]) func aQuestionWithACommandInTheBackgroundIsOneToo(live: Bool) {
        var t = Trial(live: live)
        t.starts(1000)
        t.ends(5000, "The server is up. Which page first?", background: ["npm run dev"])
        t.list(5300, .busy, .blocked)
        expectEqual(t.state, .question)
        expectEqual(t.row.activity.background, live ? ["npm run dev"] : [])
        t.list(7300, .busy, .blocked)
        expectEqual(t.state, .question)
    }

    enum Other: CaseIterable {
        case noState, done, prompt, agents, stoppedByUser, pullRequest
    }

    @Test(arguments: Other.allCases) func whatIsNoQuestion(other: Other) {
        var t = Trial(live: true, pr: other == .pullRequest)
        t.starts(1000)
        t.ends(
            5000, interrupted: other == .stoppedByUser, agents: other == .agents ? 1 : 0)
        switch other {
        case .noState: t.list(5300, .idle, nil)
        case .done: t.list(5300, .idle, .done)
        case .prompt: t.list(5300, .waiting, .blocked, waitingFor: "permission prompt")
        case .agents: t.list(5300, .busy, .blocked)
        case .stoppedByUser, .pullRequest: t.list(5300, .idle, .blocked)
        }
        #expect(t.row.alert.reason != .question)
        let state: SessionActivity.State =
            switch other {
            case .noState, .done, .pullRequest: .finished
            case .prompt: .approval
            case .agents: .waitingForAgents
            case .stoppedByUser: .interrupted
            }
        expectEqual(t.state, state)
    }

    // Only a background session has a state, so one in a terminal is never read by it.
    @Test func aSessionInATerminalIsNeverAsked() {
        var r = registry()
        for (at, status) in [(1000, AgentStatus.busy), (3000, .idle)] {
            r.applyAgents(
                [bg(id: nil, background: false, status: status, state: .blocked)], sampledAt: at)
        }
        #expect(r.rows()[0].activity.state != .question)
    }

    // A dialog is open while an agent works on, and the list goes back and forth.
    @Test func anOpenPromptStaysAPrompt() {
        var t = Trial(live: true)
        t.starts(1000)
        t.registry.applyEvents([ev(.permissionRequest, "s1", 4000)], now: 4000)
        t.list(5300, .waiting, .blocked, waitingFor: "permission prompt")
        t.list(7300, .busy, .blocked)
        expectEqual(t.row.alert, .red(.prompt, since: 4000))
        #expect(t.row.alert.blocksPrompt)
    }

    @Test func aQuestionTakesThePlaceOfTheFinishedTurn() {
        var t = Trial(live: true)
        t.starts(1000)
        t.ends(5000, "All done here.\nShould the tests go too?")
        let away = RecentActivity.Span(from: 0, to: 9000)
        let kinds = { (r: SessionRegistry) in
            r.recent(away, asleep: [])?.sessions.first?.events.map(\.kind) ?? []
        }
        expectEqual(kinds(t.registry), [.finished])
        t.list(5300, .idle, .blocked)
        t.list(7300, .idle, .blocked)
        expectEqual(kinds(t.registry), [.question])
        expectEqual(
            t.registry.recent(away, asleep: [])?.sessions.first?.events.first?.text,
            "Should the tests go too?")
    }

    // MARK: - A command that somebody left running

    @Test(arguments: [false, true]) func aTurnIsOverWhileItsCommandRuns(live: Bool) {
        var t = Trial(live: live, pr: live)
        t.starts(1000)
        let busy = t.row.lastBusyAt
        t.ends(5000, background: ["npm run dev"])
        for at in [5300, 7300, 9300] {
            t.list(at, .busy, .done)
            expectEqual(t.state, .finished)
            #expect(t.row.state != .working)
        }
        // It doesn't count as work, or a round would start its wait again at each list.
        expectEqual(t.row.lastBusyAt, busy)
        expectEqual(t.row.alert.colour, live ? .none : .yellow)
    }

    // The session works, whatever a list says that hasn't caught up with it.
    @Test func aTurnThatRunsIsNeverOver() {
        var t = Trial(live: true, pr: true)
        t.starts(1000)
        t.ends(5000)
        t.list(5300, .busy, .done)
        expectEqual(t.row.state, .idle)
        t.registry.applyEvents([line(.userPromptSubmit, 6000, LiveDoing(turn: 6000))], now: 6000)
        #expect(t.row.jobState == nil)
        // From before the turn, right after its start, and long after it.
        for at in [5900, 6200, 12_000] {
            t.list(at, .busy, .done)
            #expect(t.row.state == .working && t.row.jobState == nil, "\(at)")
        }
    }

    // An older copy of the mod says when a turn starts and not that it runs.
    @Test func rightAfterAStartTheListIsBehind() {
        var t = Trial(live: true)
        t.starts(1000)
        t.registry.applyEvents([ev(.stop, "s1", 5000)], now: 5000)
        t.registry.applyEvents([ev(.userPromptSubmit, "s1", 6000)], now: 6000)
        t.registry.clearLive()
        t.list(7000, .busy, .done)
        expectEqual(t.row.state, .working)
        t.list(7001, .busy, .done)
        #expect(t.row.state != .working)
    }

    @Test func whileAnAgentWorksTheTurnGoesOn() {
        var t = Trial(live: false)
        t.starts(1000)
        t.list(5000, .busy, .working)
        expectEqual(t.row.state, .working)
    }

    // MARK: - The short idle

    // Between an agent's end and the turn that it wakes, for 5 to 19 ms.
    @Test(arguments: [false, true]) func aShortIdleIsNotTheEnd(live: Bool) {
        var t = Trial(live: live)
        t.starts(1000)
        t.list(5000, .idle, .working)
        #expect(t.row.state == .working && t.row.alert == SessionAlert.none)
        guard !live else { return }
        // The end that follows is still seen as one.
        t.list(7000, .idle, .done)
        expectEqual(t.row.alert, .yellow(since: 7000))
    }

    // A session that never worked isn't put to work by it.
    @Test func anIdleThatNeverWorkedStaysIdle() {
        var t = Trial(live: false)
        t.list(1000, .idle, .working)
        expectEqual(t.row.state, .idle)
    }

    // MARK: - A session stopped at a prompt

    // claude stop: the turn ends "with an answer" that has no text, and the session goes 36 ms on.
    @Test(arguments: [(nil, 36, true), ("Done.", 36, false), (nil, 60_000, false)])
    func aSessionStoppedAtItsPromptIsInterrupted(answer: String?, after: Int, isStopped: Bool) {
        var t = Trial(live: true)
        t.starts(1000)
        t.list(4000, .waiting, .blocked, waitingFor: "permission prompt")
        t.ends(5000, answer)
        t.registry.applyEvents([ev(.sessionEnd, "s1", 5000 + after)], now: 5000 + after)
        let recent = t.registry.recent(.init(from: 4500, to: 90_000), asleep: [])
        expectEqual(
            recent?.sessions.first?.events.map(\.kind), [isStopped ? .interrupted : .finished])
        expectEqual(t.state, .parked)
    }
}
