import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSessions

// The state of a row from the lines of the mod and the session list, in the order they come. A
// time is in milliseconds.

private func agent(
    _ id: String, _ state: SessionAgent.State = .working, end: Int? = nil
) -> SessionAgent {
    SessionAgent(id: id, state: state, task: "Task \(id)", startedAt: 10, endedAt: end)
}

private func event(
    _ name: HookEventName, _ at: Int, _ doing: LiveDoing? = nil, answer: String? = nil,
    reason: String? = nil, message: String? = nil
) -> HookEvent {
    HookEvent(
        name, "s1", at: at, lastAssistantMessage: answer, reason: reason, errorMessage: message,
        doing: doing)
}

// A registry with the live row s1, busy with a turn since 1000.
private func working(_ entry: AgentEntry = bg(status: .busy)) -> SessionRegistry {
    var r = registry()
    r.applyAgents([entry], sampledAt: 100)
    r.applyAllAgents([entry], complete: true)
    r.applyEvents([event(.userPromptSubmit, 1000, LiveDoing(turn: 1000))], now: 1000)
    return r
}

extension SessionRegistry {
    fileprivate var activity: SessionActivity { rows().first?.activity ?? SessionActivity() }
    fileprivate mutating func doing(_ doing: LiveDoing, _ at: Int) {
        applyDoing("s1", doing, at: at, now: at)
    }
}

@Suite("the activity of a session")
struct RegistryActivityTests {
    @Test func aTurnShowsItsToolAndSinceWhen() {
        var r = working()
        let tool = ToolRun("npm test", since: 2000, isCommand: true)
        r.doing(LiveDoing(status: .busy, turn: 1000, seen: 2000, tool: tool), 2000)
        #expect(r.activity.state == .working && r.activity.since == 1000)
        expectEqual(r.activity.tool, tool)
        expectEqual(r.activity.lastActivityAt, 2000)
        // A line that arrives late changes nothing.
        r.doing(LiveDoing(status: .busy, turn: 1000, seen: 1500), 1500)
        expectEqual(r.activity.tool, tool)
    }

    // Without the mod there's only the list, and what it doesn't say isn't shown.
    @Test func aSessionWithoutTheModOnlySaysThatItWorks() {
        var r = registry()
        r.applyAgents([bg(status: .busy)], sampledAt: 100)
        expectEqual(r.activity, SessionActivity(state: .working))
        r.applyAgents([bg(status: .idle)], sampledAt: 2000)
        expectEqual(r.activity, SessionActivity(state: .finished, since: 2000))
        r.applyAgents([bg(status: .waiting, waitingFor: "input needed")], sampledAt: 9000)
        #expect(r.activity.state == .question && r.activity.request == nil)
    }

    // The mod went quiet, so what it said last isn't true any more.
    @Test func whatAQuietModSaidLastGoes() {
        var r = working()
        r.doing(
            LiveDoing(
                status: .busy, turn: 1000, seen: 2000, tool: ToolRun("ls", since: 2000),
                agents: [agent("a")]), 2000)
        r.tick(now: 100_000)
        #expect(r.activity.tool == nil && r.activity.agents.isEmpty)
        #expect(r.activity.state == .working && r.activity.lastActivityAt == nil)
    }

    @Test func aTurnThatEndsWhileAgentsWorkWaitsForThem() {
        var r = working()
        let end = LiveDoing.End(at: 3000)
        r.applyEvents(
            [
                event(
                    .stop, 3000, LiveDoing(status: .busy, end: end, agents: [agent("a")]),
                    answer: "Two are on it.")
            ], now: 3000)
        #expect(r.activity.state == .waitingForAgents && r.activity.since == 3000)
        expectEqual(r.activity.lastResponse, "Two are on it.")
        expectEqual(r.rows().first?.alert.colour, .yellow)

        // Nobody has news of the agent, so nothing says that the session still waits.
        r.doing(LiveDoing(status: .busy, end: end, agents: [agent("a", .inactive)]), 4000)
        expectEqual(r.activity.state, .finished)
        r.doing(LiveDoing(status: .idle, end: end, agents: [agent("a")]), 5000)
        expectEqual(r.activity.state, .finished)
    }

    // A look answers a finished turn. A poll from before the look has nothing to add, and the
    // question that the next one finds hasn't been seen yet.
    @Test func aLookTakesTheBoxAndNotTheQuestionAfterIt() {
        var r = working()
        r.applyEvents([event(.stop, 3000, LiveDoing(end: .init(at: 3000)))], now: 3000)
        let looks = [r.markSeen("s1", at: 3500), r.markSeen("s1", at: 3600)]
        expectEqual(looks, [true, false])
        #expect(r.rows().first?.alert == SessionAlert.none && r.rows().first?.readSince == 3000)
        expectEqual(r.activity.state, .finished)
        r.applyAgents([bg(status: .busy)], sampledAt: 3400)
        expectEqual(r.activity.state, .finished)
        r.applyAgents([bg(status: .idle, state: .blocked)], sampledAt: 5000)
        expectEqual(r.rows().first?.alert, .red(.question, since: 5000))
        #expect(r.rows().first?.readSince == nil)
        let changed = r.markSeen("s1", at: 6000)
        #expect(!changed)
    }

    // Without the mod the box comes from two polls, so one that started before the look could make
    // it again.
    @Test func aLookWithoutTheModHoldsUntilTheNextTurn() {
        var r = registry()
        for (at, status) in [(100, AgentStatus.busy), (2000, .idle)] {
            r.applyAgents([bg(status: status)], sampledAt: at)
        }
        _ = r.markSeen("s1", at: 2500)
        for at in [2400, 4000, 6000] {
            r.applyAgents([bg(status: .idle)], sampledAt: at)
            expectEqual(r.rows().first?.alert, SessionAlert.none)
        }
        r.applyAgents([bg(status: .busy)], sampledAt: 8000)
        r.applyAgents([bg(status: .idle)], sampledAt: 10_000)
        expectEqual(r.rows().first?.alert, .yellow(since: 10_000))
        #expect(r.rows().first?.readSince == nil)
    }

    // The time until red starts over with the end of the last agent.
    @Test func aBoxStaysYellowWhileAnAgentWorks() {
        var r = working()
        let end = LiveDoing.End(at: 3000)
        func alert(_ agent: SessionAgent, _ at: Int) -> SessionAlert? {
            r.doing(LiveDoing(status: .busy, end: end, agents: [agent]), at)
            r.tick(now: at)
            return r.rows().first?.alert
        }
        r.applyEvents(
            [event(.stop, 3000, LiveDoing(status: .busy, end: end, agents: [agent("a")]))],
            now: 3000)
        expectEqual(alert(agent("a"), 663_000), .yellow(since: 3000))
        let done = agent("a", .finished, end: 700_000)
        expectEqual(alert(done, 701_000), .yellow(since: 3000))
        expectEqual(alert(done, 1_299_999), .yellow(since: 3000))
        expectEqual(alert(done, 1_300_000), .red(.escalated, since: 1_300_000))
    }

    // Its end can have got lost, and then nothing would ever turn the box red.
    @Test func anAgentWithoutNewsDoesNotKeepTheBoxYellow() {
        var r = working()
        let end = LiveDoing.End(at: 3000)
        let doing = LiveDoing(status: .busy, end: end, agents: [agent("a", .inactive)])
        r.applyEvents([event(.stop, 3000, doing)], now: 3000)
        r.doing(doing, 603_000)
        r.tick(now: 603_000)
        expectEqual(r.rows().first?.alert, .red(.escalated, since: 603_000))
    }

    @Test func aFinishedTurnNamesItsBackgroundCommands() {
        var r = working()
        let doing = LiveDoing(end: .init(at: 3000), background: ["npm run dev"])
        r.applyEvents([event(.stop, 3000, doing, answer: "Ready.")], now: 3000)
        expectEqual(r.activity.state, .finished)
        expectEqual(r.activity.background, ["npm run dev"])
    }

    // The list says busy for as long as the server runs, and a session in a terminal has no state
    // that knows better.
    private let terminal = bg(id: nil, background: false, status: .busy)
    private let server = LiveDoing(
        status: .idle, end: .init(at: 50), background: ["npm run dev"])

    // Bifrost starts again, so it hears of the turn's end only from the mod's next line.
    @Test func aServerInTheBackgroundIsNoWorkAfterARestart() {
        var r = registry()
        r.applyAgents([terminal], sampledAt: 100)
        expectEqual(r.activity.state, .working)
        r.doing(server, 1000)
        for at in [2000, 4000] { r.applyAgents([terminal], sampledAt: at) }
        expectEqual(r.activity.state, .finished)
        expectEqual(r.activity.background, ["npm run dev"])
        expectEqual(r.rows().first?.alert, SessionAlert.none)

        // A turn, and agents that work on after it, are work as before.
        r.applyEvents(
            [event(.userPromptSubmit, 5000, LiveDoing(status: .idle, turn: 5000))], now: 5000)
        r.applyAgents([terminal], sampledAt: 6000)
        expectEqual(r.activity.state, .working)
        r.doing(LiveDoing(status: .idle, agents: [agent("a")]), 7000)
        r.applyAgents([terminal], sampledAt: 8000)
        expectEqual(r.rows().first?.state, .working)
    }

    // An older line of the mod says nothing about a turn that began since.
    @Test func aTurnThatBeganAfterTheModsLineIsWork() {
        var r = working(terminal)
        r.doing(server, 2000)
        r.applyEvents([event(.userPromptSubmit, 3000)], now: 3000)
        r.applyAgents([terminal], sampledAt: 4000)
        expectEqual(r.activity.state, .working)
    }

    @Test func aServerInTheBackgroundLeavesTheEndOfATurnAlone() {
        var r = working(terminal)
        let stopped = LiveDoing(
            status: .idle, end: .init(at: 3000, isInterrupted: true), background: ["npm run dev"])
        r.applyEvents([event(.turnAborted, 3000, stopped)], now: 3000)
        r.applyAgents([terminal], sampledAt: 5000)
        expectEqual(r.activity.state, .interrupted)

        r = working(terminal)
        r.applyEvents([event(.stop, 3000, server, answer: "The server is up.")], now: 3000)
        r.applyAgents([terminal], sampledAt: 5000)
        // The Mac slept, so the mod's last line is too old to count.
        r.clearLive()
        r.applyAgents([terminal], sampledAt: 200_000)
        expectEqual(r.activity.state, .finished)
        expectEqual(r.rows().first?.alert, .yellow(since: 3000))
    }

    @Test func aStoppedTurnAndAnErrorSaySo() {
        var r = working()
        r.applyEvents(
            [event(.turnAborted, 3000, LiveDoing(end: .init(at: 3000, isInterrupted: true)))],
            now: 3000)
        expectEqual(r.activity.state, .interrupted)

        r = working()
        r.applyEvents(
            [event(.stopFailure, 3000, LiveDoing(end: .init(at: 3000, isError: true)))], now: 3000)
        r.applyEvents([event(.stopFailure, 3001, reason: "rate_limit")], now: 3001)
        expectEqual(r.activity.state, .error)
        expectEqual(r.activity.problem, "You've reached a usage limit.")
        // The next turn starts with a clean sheet.
        r.applyEvents([event(.userPromptSubmit, 4000, LiveDoing(turn: 4000))], now: 4000)
        #expect(r.activity.state == .working && r.activity.problem == nil)
    }

    // MARK: - Prompts

    private let approval = SessionRequest.approval(.command("npm publish"), agent: nil)

    // The mod alone brings a prompt up and takes it away, as a login with the guard has no hook
    // for it, and as the list is always a poll behind.
    @Test func aPromptComesAndGoesWithTheMod() {
        var r = working()
        r.doing(
            LiveDoing(
                status: .waiting, waitingFor: "permission prompt", turn: 1000, request: approval,
                undecided: 1), 2000)
        expectEqual(r.rows().first?.alert, .red(.prompt, since: 2000))
        expectEqual(r.activity.state, .approval)
        expectEqual(r.activity.request, approval)

        // Busy with a call still undecided: the prompt can be open, so the box stays.
        r.doing(LiveDoing(status: .busy, turn: 1000, undecided: 1), 3000)
        expectEqual(r.rows().first?.alert, .red(.prompt, since: 2000))
        // The order Claude Code has: busy first, and then the end of the call.
        r.doing(LiveDoing(status: .busy, turn: 1000), 3010)
        #expect(r.activity.state == .working && r.rows().first?.alert == SessionAlert.none)

        // A poll that started before the answer doesn't bring it back, and a later one does.
        let waiting = bg(status: .waiting, waitingFor: "permission prompt")
        r.applyAgents([waiting], sampledAt: 2900)
        expectEqual(r.activity.state, .working)
        r.applyAgents([waiting], sampledAt: 4000)
        expectEqual(r.activity.state, .approval)
    }

    // The alerts of a registry, as the alert service counts them.
    private struct Listener {
        var r = working()
        var alerts = 0
        private var tracks: [String: AlertTrack]?

        init() { listen() }

        mutating func listen() {
            let found = AlertRules.newBoxes(tracks, r.rows())
            tracks = found.tracks
            alerts += found.added.count
        }

        // An agent works, and waits for you while calls are undecided.
        mutating func says(_ status: AgentStatus?, _ at: Int, undecided: Int) {
            r.doing(
                LiveDoing(
                    status: status, turn: 1000,
                    request: undecided > 0 ? .approval(.command("npm publish"), agent: "a") : nil,
                    undecided: undecided, agents: [agent("a")]), at)
            listen()
        }

        mutating func hears(_ name: HookEventName, _ at: Int, _ doing: LiveDoing? = nil) {
            r.applyEvents([event(name, at, doing)], now: at)
            listen()
        }

        var isAtPrompt: Bool { r.rows().first?.alert == .red(.prompt, since: 2000) }
        var hasNoBox: Bool { r.rows().first?.alert == SessionAlert.none }
    }

    // The main agent goes on with its own tools while an agent waits for you. That's still the same
    // prompt, so it says so once and stays until you've answered.
    @Test func anAgentsPromptIsToldOnceWhileTheMainAgentWorks() {
        var l = Listener()
        l.says(.waiting, 2000, undecided: 1)
        #expect(l.isAtPrompt && l.alerts == 1)
        for at in [3000, 5000, 7000] {
            l.hears(.postToolUse, at)
            #expect(l.isAtPrompt, "\(at)")
            // The list goes back and forth meanwhile, and so can the mod.
            l.r.applyAgents([bg(status: .busy)], sampledAt: at + 500)
            l.listen()
            l.says(at == 5000 ? .busy : .waiting, at + 1000, undecided: 1)
            #expect(l.isAtPrompt && l.alerts == 1, "\(at)")
        }
        // Another agent reports back, which starts a turn.
        let turn = LiveDoing(status: .waiting, turn: 8500, undecided: 1, agents: [agent("a")])
        l.hears(.userPromptSubmit, 8500, turn)
        l.says(.waiting, 8600, undecided: 1)
        #expect(l.isAtPrompt && l.alerts == 1)

        l.says(.busy, 9000, undecided: 0)
        #expect(l.hasNoBox && l.r.activity.state == .working)
        l.hears(.postToolUse, 9500)
        #expect(l.hasNoBox)
        // The next one is a new one.
        l.says(.waiting, 10_000, undecided: 1)
        #expect(l.r.rows().first?.alert == .red(.prompt, since: 10_000) && l.alerts == 2)
    }

    @Test func anInterruptAndTheEndStillEndAnAgentsPrompt() {
        let ends: [(HookEventName, SessionActivity.State)] = [
            (.turnAborted, .interrupted), (.sessionEnd, .parked),
        ]
        for (name, state) in ends {
            var l = Listener()
            l.says(.waiting, 2000, undecided: 1)
            l.hears(.postToolUse, 3000)
            let end = LiveDoing.End(at: 4000, isInterrupted: true)
            l.hears(name, 4000, name == .turnAborted ? LiveDoing(status: .idle, end: end) : nil)
            #expect(l.hasNoBox && l.alerts == 1)
            expectEqual(l.r.activity.state, state)
        }
    }

    // An older Claude Code never says that the wait is over, so there the tool has to.
    @Test func withoutAStatusTheToolEndsThePrompt() {
        var l = Listener()
        l.hears(.permissionRequest, 2000)
        l.says(nil, 2100, undecided: 1)
        #expect(l.isAtPrompt)
        l.hears(.postToolUse, 3000)
        #expect(l.hasNoBox)
    }

    @Test func aPromptThatNobodyCanNameHasNoState() {
        var r = working()
        r.doing(LiveDoing(status: .waiting, waitingFor: "dialog open", turn: 1000), 2000)
        #expect(r.rows().first?.alert.colour == .red && r.activity.state == nil)
        r.doing(
            LiveDoing(
                status: .waiting, waitingFor: "permission prompt", turn: 1000, request: .several,
                undecided: 2), 3000)
        #expect(r.activity.state == .approval && r.activity.request == .several)
    }

    // An older copy of the mod only says that something was asked.
    @Test func anOldModStillTellsAQuestionFromAnApproval() {
        var r = working()
        r.applyEvents(
            [HookEvent(.preToolUse, "s1", at: 2000, toolName: "AskUserQuestion")], now: 2000)
        expectEqual(r.activity.state, .question)
        r.applyEvents([event(.postToolUse, 3000), event(.permissionRequest, 4000)], now: 4000)
        expectEqual(r.activity.state, .approval)
    }

    // MARK: - The end of a session

    // The active list only shows that a session has gone. The full list says how its job ended, and
    // until it does, or when it says that somebody stopped it, the row is just parked.
    @Test(arguments: [AgentJobState.working, .failed, .stopped, .done, nil])
    func aSessionThatGoesInItsTurnAsksTheFullListWhy(job: AgentJobState?) {
        var r = working()
        r.applyAgents([], sampledAt: 5000)
        expectEqual(r.activity.state, .parked)
        r.applyAllAgents([gone(job)], complete: true)
        let isLost = job == .working || job == .failed
        expectEqual(r.activity.state, (isLost ? .error : .parked))
        expectEqual(r.rows().first?.alert, SessionAlert.none)
        expectEqual((r.recent(night, asleep: []) != nil), isLost)
        let wasDismissed = r.dismiss("s1", at: 9000)
        r.applyAllAgents([gone(job)], complete: true)
        #expect(wasDismissed == isLost && r.rows().first?.group == (isLost ? .dismissed : .parked))
    }

    @Test func aSessionThatSomebodyEndedIsParked() {
        var stopped = working()
        stopped.applyAgents([], sampledAt: 5000)
        stopped.markStopped("s1")
        var left = working()
        left.applyEvents([event(.sessionEnd, 4000)], now: 4000)
        left.applyAgents([], sampledAt: 5000)
        var idle = working()
        idle.applyEvents([event(.stop, 3000, LiveDoing(end: .init(at: 3000)))], now: 3000)
        idle.applyAgents([], sampledAt: 5000)
        for var r in [stopped, left, idle] {
            r.applyAllAgents([gone(.working)], complete: true)
            expectEqual(r.activity.state, .parked)
        }
    }

    private func gone(_ job: AgentJobState?) -> AgentEntry {
        var entry = bg(pid: nil, status: .unknown)
        entry.jobState = job
        return entry
    }

    // A /clear starts another conversation in the same row.
    @Test func aClearTakesTheLastConversationAlong() {
        var r = working()
        r.applyEvents(
            [
                event(
                    .stop, 3000, LiveDoing(end: .init(at: 3000), agents: [agent("a")]),
                    answer: "Done.")
            ], now: 3000)
        r.applyAgents([bg(sessionId: "s2")], sampledAt: 4000)
        r.applyUsage("s2", LiveUsage(), at: 4500)
        expectEqual(r.rows().map(\.sessionId), ["s1"])
        #expect(r.activity.lastResponse == nil && r.activity.agents.isEmpty)
        #expect(r.activity.state != .waitingForAgents)
    }

    // MARK: - Agents

    @Test func anAgentInItsOwnWorktreeShowsItsBranch() {
        var r = working()
        let folder = "/work/app/.claude/worktrees/one"
        r.doing(
            LiveDoing(turn: 1000, agents: [agent("a"), agent("b")], folders: ["a": folder]), 2000)
        #expect(r.cwds().contains(folder))
        _ = r.applyBranch(folder, "feat/one")
        expectEqual(r.activity.agents.map(\.branch), ["feat/one", nil])
    }

    // MARK: - The recent activity

    private let night = RecentActivity.Span(from: 1500, to: 9000)

    @Test func theRecentActivityHasWhatEndedAndWhatAsks() {
        var r = working()
        r.doing(LiveDoing(turn: 1000, agents: [agent("a"), agent("b")]), 1600)
        // The end of an agent counts once, however many lines have it.
        let ended = [agent("a", .finished, end: 2000), agent("b", .failed, end: 2500)]
        for at in [2600, 2700] { r.doing(LiveDoing(turn: 1000, agents: ended), at) }
        r.applyEvents(
            [event(.stop, 3000, LiveDoing(end: .init(at: 3000), agents: ended), answer: "Done.")],
            now: 3000)
        r.applyEvents([event(.userPromptSubmit, 4000, LiveDoing(turn: 4000))], now: 4000)
        r.doing(
            LiveDoing(
                status: .waiting, waitingFor: "input needed", turn: 4000,
                request: .questions([SessionQuestion("Which one?")]), undecided: 1), 5000)
        let events = r.recent(night, asleep: [])?.sessions.first?.events ?? []
        expectEqual(events.map(\.kind), [.finished, .failed, .finished, .question])
        expectEqual(events.map(\.agent), ["Task a", "Task b", nil, nil])
        expectEqual(events.map(\.text), [nil, nil, "Done.", "Which one?"])
        #expect(r.recent(.init(from: 1200, to: 1500), asleep: []) == nil)
    }

    @Test func aTurnThatEndsWhileAgentsWorkIsNoEvent() {
        var r = working()
        r.applyEvents(
            [event(.stop, 3000, LiveDoing(end: .init(at: 3000), agents: [agent("a")]))], now: 3000)
        #expect(r.recent(night, asleep: []) == nil)
    }

    @Test func aForgottenSessionLeavesTheRecentActivity() {
        var r = working()
        r.applyEvents([event(.stop, 3000, LiveDoing(end: .init(at: 3000)))], now: 3000)
        r.applyAgents([], sampledAt: 4000)
        r.forget("s1")
        #expect(r.recent(night, asleep: []) == nil)
    }

    // MARK: - Many sessions

    // The rows are made again at each line of each session, so forty sessions with fifteen agents
    // each have to be quick, and rows with nothing new have to be equal or every view draws again.
    @Test func fortySessionsWithFifteenAgentsStayQuick() {
        var r = registry()
        let ids = (0..<40).map { "s\($0)" }
        r.applyAgents(
            ids.enumerated().map { index, id in
                bg(
                    id: ShortID(String(repeating: "0", count: 6) + String(10 + index)),
                    pid: pid_t(100 + index), sessionId: id, status: .busy)
            }, sampledAt: 100)
        let agents = (0..<15).map { agent("a\($0)") }
        let doing = LiveDoing(status: .busy, turn: 1000, seen: 1000, agents: agents)
        for id in ids { r.applyDoing(id, doing, at: 1000, now: 1000) }
        let before = r.rows()
        #expect(before.count == 40 && before.allSatisfy { $0.activity.agents.count == 15 })
        for id in ids { r.applyDoing(id, doing, at: 2000, now: 2000) }
        expectEqual(r.rows().map(\.activity), before.map(\.activity))
        // A full round of the forty, each followed by the rows. It's a few milliseconds a line at
        // most, and the limit is far above that, as a slow core takes longer.
        let time = threadTime {
            for (index, id) in ids.enumerated() {
                r.applyDoing(id, doing, at: 3000 + index, now: 3000 + index)
                _ = r.rows()
            }
        }
        #expect(time < .seconds(4), "\(time)")
    }
}

@Suite("the time away")
struct AwayTimeTests {
    private let half = 30 * 60 * 1000

    @Test func onlyHalfAnHourOrMoreCounts() {
        var away = AwayTime()
        #expect(away.hear(.screenDark, at: 1000) == nil)
        #expect(away.hear(.screenOn, at: 1000 + half - 1) == nil)
        #expect(away.hear(.screenDark, at: 5000) == nil)
        let found = away.hear(.screenOn, at: 5000 + half)
        #expect(found?.away == .init(from: 5000, to: 5000 + half) && found?.asleep == [])
    }

    // The screen goes dark, the Mac sleeps, wakes for a moment in the dark, sleeps again, and then
    // the user comes back. The two notices of a wake come in either order.
    @Test(arguments: [false, true]) func aNightIsOneTimeAway(isScreenFirst: Bool) {
        var away = AwayTime()
        _ = away.hear(.screenDark, at: 0)
        _ = away.hear(.sleep, at: 1000)
        #expect(away.hear(.wake, at: 5 * half) == nil)
        _ = away.hear(.sleep, at: 6 * half)
        let order: [AwayTime.Notice] = isScreenFirst ? [.screenOn, .wake] : [.wake, .screenOn]
        let found = order.compactMap { away.hear($0, at: 10 * half) }
        expectEqual(found.count, 1)
        expectEqual(found.first?.away, .init(from: 0, to: 10 * half))
        expectEqual(
            found.first?.asleep,
            [
                .init(from: 1000, to: 5 * half), .init(from: 6 * half, to: 10 * half),
            ])
    }
}
