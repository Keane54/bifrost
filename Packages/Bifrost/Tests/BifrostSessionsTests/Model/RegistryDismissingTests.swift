import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostSessions

// Dismissing what a session asks for, and reading its response (docs/behaviour/alerts.md,
// "Dismissing"). The one thing that may never happen is a question that nobody sees.

private let command = SessionRequest.approval(.command("npm test"), agent: nil)
private let other = SessionRequest.approval(.command("git push"), agent: nil)

private func waiting(
    _ request: SessionRequest?, _ undecided: Int = 1, agents: [SessionAgent] = []
) -> LiveDoing {
    LiveDoing(
        status: .waiting, waitingFor: "permission prompt", turn: 1000, request: request,
        undecided: undecided, agents: agents)
}

extension SessionRegistry {
    fileprivate var group: SessionGroup? { rows().first?.group }

    fileprivate mutating func doing(_ doing: LiveDoing, _ at: Int) {
        applyDoing("s1", doing, at: at, now: at)
    }

    fileprivate mutating func event(
        _ name: HookEventName, _ at: Int, tool: String? = nil, doing: LiveDoing? = nil,
        answer: String? = nil
    ) {
        applyEvents(
            [
                HookEvent(
                    name, "s1", at: at, toolName: tool, lastAssistantMessage: answer, doing: doing)
            ], now: at)
    }

    fileprivate mutating func poll(
        _ status: AgentStatus, _ at: Int, waitingFor: String? = nil, state: AgentJobState? = nil
    ) {
        applyAgents(
            [bg(status: status, waitingFor: waitingFor, state: state)], sampledAt: at)
    }
}

// A session with the mod that waits for an approval since 2000, dismissed at 3000.
private func dismissed(_ request: SessionRequest? = command, _ undecided: Int = 1)
    -> SessionRegistry
{
    var r = registry()
    r.poll(.busy, 100)
    r.event(.userPromptSubmit, 1000, doing: LiveDoing(status: .busy, turn: 1000))
    r.doing(waiting(request, undecided), 2000)
    #expect(r.group == .attention)
    let wasDismissed = r.dismiss("s1", at: 3000)
    #expect(wasDismissed)
    expectEqual(r.group, .dismissed)
    return r
}

@Suite("dismissing")
struct RegistryDismissingTests {
    // Nothing is answered by it, so nothing may type into the session either.
    @Test func aDismissedApprovalStillWaits() {
        let row = dismissed().rows().first
        #expect(row?.asks == true && row?.alert.blocksPrompt == true)
        expectEqual(row?.activity.request, command)
    }

    // The same prompt is told again in many ways, and none of them is news.
    @Test func itDoesNotComeBackByItself() {
        var r = dismissed()
        r.doing(waiting(.approval(.command("npm test"), agent: "Check the totals")), 4000)
        r.event(.notification, 5000)
        r.poll(.waiting, 6000, waitingFor: "permission prompt")
        r.poll(.busy, 8000)
        r.poll(.waiting, 10_000, waitingFor: "permission prompt")
        expectEqual(r.group, .dismissed)
        // The mod goes quiet, and later the clock of the Mac goes back.
        r.tick(now: 200_000)
        r.poll(.waiting, 201_000, waitingFor: "permission prompt")
        expectEqual(r.group, .dismissed)
        r.tick(now: 1000)
        expectEqual(r.group, .dismissed)
    }

    // One of its agents waits, and the session's own turn ends and goes on in the meantime.
    @Test func anAgentsPromptStaysDismissedWhileTheSessionGoesOn() {
        var r = registry()
        let agents = [SessionAgent(id: "a", state: .approval)]
        r.poll(.busy, 100)
        r.event(.userPromptSubmit, 1000, doing: LiveDoing(status: .busy, turn: 1000))
        r.doing(waiting(command, agents: agents), 2000)
        _ = r.dismiss("s1", at: 3000)
        r.event(.postToolUse, 4000, doing: waiting(command, agents: agents))
        r.event(.stop, 5000, doing: waiting(command, agents: agents), answer: "One is on it.")
        r.doing(waiting(command, agents: agents), 6000)
        expectEqual(r.group, .dismissed)
        r.doing(waiting(.several, 2, agents: agents), 7000)
        expectEqual(r.group, .attention)
    }

    enum News: CaseIterable {
        case anotherCall, oneMoreCall, theNextAfterAnAnswer, requestEvent, question, error
        case otherWait, questionInWords
    }

    // Whatever comes next shows, and its age is its own.
    @Test(arguments: News.allCases)
    func whatIsNewShowsAgain(news: News) {
        var r = dismissed(news == .theNextAfterAnAnswer ? .several : command, 1)
        r.poll(.waiting, 3500, waitingFor: "permission prompt")
        switch news {
        case .anotherCall: r.doing(waiting(other), 5000)
        case .oneMoreCall: r.doing(waiting(.several, 2), 5000)
        case .theNextAfterAnAnswer:
            r = dismissed(.several, 2)
            r.doing(waiting(command, 1), 4000)
            expectEqual(r.group, .dismissed)
            r.doing(waiting(.several, 2), 5000)
        case .requestEvent: r.event(.permissionRequest, 5000, tool: "Bash")
        case .question: r.event(.preToolUse, 5000, tool: "AskUserQuestion")
        case .error: r.event(.stopFailure, 5000)
        case .otherWait: r.poll(.waiting, 5000, waitingFor: "input needed")
        case .questionInWords:
            r.event(.stop, 4000, doing: LiveDoing(status: .idle, end: .init(at: 4000)))
            r.poll(.idle, 5000, state: .blocked)
        }
        expectEqual(r.group, news == .error ? .error : .attention)
        expectEqual(r.rows().first?.alert.since, news == .questionInWords ? 4000 : 5000)
    }

    // Without the mod there's only the session list.
    @Test func withoutTheModTheNextWaitShows() {
        var r = registry()
        r.poll(.busy, 100)
        r.poll(.waiting, 2000, waitingFor: "permission prompt")
        _ = r.dismiss("s1", at: 3000)
        r.poll(.waiting, 4000, waitingFor: "permission prompt")
        expectEqual(r.group, .dismissed)
        r.poll(.busy, 6000)
        expectEqual(r.group, .working)
        r.poll(.waiting, 8000, waitingFor: "permission prompt")
        expectEqual(r.group, .attention)
    }

    // The last line of the mod said that one call was undecided, and nobody hears from it now.
    @Test func aModThatWentQuietKeepsNothingHidden() {
        var r = dismissed()
        r.tick(now: 200_000)
        r.poll(.waiting, 201_000, waitingFor: "permission prompt")
        r.poll(.busy, 203_000)
        r.poll(.waiting, 205_000, waitingFor: "permission prompt")
        expectEqual(r.group, .attention)
    }

    @Test func aQuestionInWordsStaysDismissedUntilTheNextTurn() {
        var r = registry()
        r.poll(.busy, 100)
        r.poll(.idle, 2000, state: .blocked)
        expectEqual(r.group, .attention)
        _ = r.dismiss("s1", at: 3000)
        r.poll(.idle, 4000, state: .blocked)
        expectEqual(r.group, .dismissed)
        r.poll(.busy, 6000, state: .working)
        r.poll(.idle, 8000, state: .blocked)
        expectEqual(r.group, .attention)
    }

    @Test func anErrorStaysDismissedUntilTheNextOne() {
        var r = registry()
        r.poll(.busy, 100)
        r.event(.stopFailure, 2000)
        _ = r.dismiss("s1", at: 3000)
        r.poll(.idle, 4000)
        r.poll(.idle, 6000)
        expectEqual(r.group, .dismissed)
        r.event(.userPromptSubmit, 7000)
        expectEqual(r.group, .working)
        r.event(.stopFailure, 8000)
        expectEqual(r.group, .error)
    }

    @Test func undoBringsItBackAsItWas() {
        var r = dismissed()
        let restored = [r.restore("s1"), r.restore("s1")]
        expectEqual(restored, [true, false])
        expectEqual(r.group, .attention)
        expectEqual(r.rows().first?.alert.since, 2000)
        // Somebody answered it meanwhile, so there's nothing to bring back.
        r = dismissed()
        r.event(.postToolUse, 4000, doing: LiveDoing(status: .busy, turn: 1000))
        let late = r.restore("s1")
        #expect(!late && r.group == .working)
    }

    // MARK: - Read and unread

    private func finished() -> SessionRegistry {
        var r = registry()
        r.poll(.busy, 100)
        r.event(.userPromptSubmit, 1000, doing: LiveDoing(status: .busy, turn: 1000))
        r.event(
            .stop, 2000, doing: LiveDoing(status: .idle, end: .init(at: 2000)), answer: "Done it.")
        expectEqual(r.group, .newResponse)
        return r
    }

    @Test func aResponseThatWasReadIsIdleAndCanBeNewAgain() {
        var r = finished()
        let read = r.markSeen("s1", at: 5000)
        #expect(read && r.group == .idle)
        r.poll(.idle, 6000)
        let unread = r.markUnread("s1")
        #expect(unread && r.group == .newResponse)
        expectEqual(r.rows().first?.activity.since, 2000)
        // It stays, however long it takes, and never turns red.
        r.poll(.idle, 8000)
        r.tick(now: 4_000_000)
        expectEqual(r.group, .newResponse)
        expectEqual(r.rows().first?.alert.colour, .yellow)
        let again = r.markSeen("s1", at: 5_000_000)
        #expect(again && r.group == .idle)
    }

    // Both only ever do their own thing, whatever came in just before the click.
    @Test func readingNeverHidesAQuestionOrAnError() {
        var asks = dismissed()
        _ = asks.restore("s1")
        var fails = finished()
        fails.event(.userPromptSubmit, 3000)
        fails.event(.stopFailure, 4000)
        for var r in [asks, fails] {
            let group = r.group
            let read = r.markSeen("s1", at: 9000)
            let unread = r.markUnread("s1")
            #expect(!read && !unread && r.group == group)
        }
        var r = finished()
        let wasDismissed = r.dismiss("s1", at: 3000)
        #expect(!wasDismissed && r.group == .newResponse)
    }

    // A session that nobody has asked anything yet has no response, and neither has a turn that
    // somebody stopped.
    @Test func onlyAResponseCanBeUnread() {
        var fresh = registry()
        fresh.poll(.idle, 100)
        var stopped = finished()
        stopped.event(.userPromptSubmit, 3000, doing: LiveDoing(status: .busy, turn: 3000))
        stopped.event(
            .turnAborted, 4000,
            doing: LiveDoing(status: .idle, end: .init(at: 4000, isInterrupted: true)),
            answer: "Half of")
        for var r in [fresh, stopped] {
            #expect(r.group == .idle && r.rows().first?.attentionAction == nil)
            let unread = r.markUnread("s1")
            #expect(!unread)
        }
    }

    // MARK: - The groups

    @Test func everySessionHasOneGroup() {
        func group(
            _ state: SessionState, _ activity: SessionActivity.State?, _ alert: SessionAlert = .none
        ) -> SessionGroup {
            var row = SessionRow.test(state: state)
            row.activity.state = activity
            row.alert = alert
            return row.group
        }
        expectEqual(group(.needsYou, .question, .red(.prompt, since: 1)), .attention)
        expectEqual(group(.needsYou, nil, .red(.prompt, since: 1)), .attention)
        expectEqual(group(.error, .error, .red(.error, since: 1)), .error)
        expectEqual(group(.parked, .error), .error)
        expectEqual(group(.needsYou, .finished, .yellow(since: 1)), .newResponse)
        expectEqual(group(.needsYou, .finished, .red(.escalated, since: 1)), .newResponse)
        expectEqual(group(.needsYou, .waitingForAgents, .yellow(since: 1)), .working)
        expectEqual(group(.working, .working), .working)
        expectEqual(group(.idle, .finished), .idle)
        expectEqual(group(.idle, .interrupted), .idle)
        expectEqual(group(.parked, .parked), .parked)
    }
}
