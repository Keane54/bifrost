import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostSessions

// The alert of a finished turn after a prompt (docs/behaviour/alerts.md, "A finished turn"). The
// prompt lines of the Live details mod go into the registry, and the rows of the registry go to
// the core of the alert monitor. So each test checks the full path from a line to an alert.

// A session of the registry, the core of the alert monitor, and each notification and sound so
// far. The first update of the core comes at the start, as in the app.
private struct Flow {
    var registry = BifrostSessionsTests.registry()
    var core = AlertMonitorCore()
    var now = 100
    var notes: [AlertNote] = []
    var sounds = 0

    init() {
        registry.applyAgents([bg()], sampledAt: now)
        update()
    }

    // The core gets the rows of the registry. The window has no focus.
    mutating func update() {
        core.update(
            registry.rows(), now: .milliseconds(now), notifications: true, redBoxSound: true,
            focused: false)
        for effect in core.takeEffects() {
            switch effect {
            case .notify(let note): notes.append(note)
            case .playSound: sounds += 1
            }
        }
    }

    // One state event of the session, then an update.
    mutating func event(_ name: HookEventName, _ doing: LiveDoing? = nil) {
        now += 1000
        var event = ev(name, "s1", now)
        event.doing = doing
        registry.applyEvents([event], now: now)
        update()
    }

    // A turn of the session that ends with the event end. A prompt line with person comes first.
    // A nil person gives no prompt line, as from a mod with no prompt lines.
    mutating func turn(person: Bool?, end: HookEventName = .stop) {
        if let person {
            now += 1000
            registry.applyPrompt("s1", person: person, at: now)
        }
        event(.userPromptSubmit)
        event(.postToolUse)
        event(end)
    }

    // count polls of the session list 30 s apart that show the session busy, as Claude Code does
    // while its background agents or tasks run. With live, the mod's usage line every 30 s keeps
    // the row live. The tick of each poll escalates the box when its time comes.
    mutating func backgroundPolls(_ count: Int, live: Bool = true) {
        for _ in 0..<count { poll(.busy, live: live) }
    }

    // The same for a session where nothing runs.
    mutating func backgroundPollsAtRest(_ count: Int) {
        for _ in 0..<count { poll(.idle) }
    }

    // One poll of the session list 30 s on, with the status and the question it shows.
    mutating func poll(
        _ status: AgentStatus, waitingFor: String? = nil, live: Bool = true,
        state: AgentJobState? = nil
    ) {
        now += 30_000
        if live { registry.applyUsage("s1", LiveUsage(), at: now) }
        registry.applyAgents(
            [bg(status: status, waitingFor: waitingFor, state: state)], sampledAt: now)
        registry.tick(now: now)
        update()
    }

    // The bodies of the notifications so far.
    var bodies: [String] { notes.map(\.body) }
}

private let finished = "New response"

@Suite("prompt lines in the registry")
struct RegistryPromptTests {
    // The order numbers of the prompts of a person increase together for all sessions. Another
    // prompt makes the prompts known and keeps the number.
    @Test func eachPromptOfAPersonGetsTheNextOrderNumber() {
        var r = registry()
        let second = bg(id: "bbbbbbbb", name: "beta", pid: 6, sessionId: "s2")
        r.applyAgents([bg(), second], sampledAt: 100)
        #expect(r.row("s1")?.personPrompt == nil)
        r.applyPrompt("s1", person: false, at: 200)
        expectEqual(r.row("s1")?.personPrompt, 0)
        r.applyPrompt("s1", person: true, at: 300)
        r.applyPrompt("s2", person: true, at: 400)
        r.applyPrompt("s1", person: false, at: 500)
        expectEqual(r.row("s1")?.personPrompt, 1)
        expectEqual(r.row("s2")?.personPrompt, 2)
        r.applyPrompt("s1", person: true, at: 600)
        expectEqual(r.row("s1")?.personPrompt, 3)
    }

    // A prompt line is a line of the mod, so it keeps the row live. It is not activity.
    @Test func aPromptLineKeepsTheRowLiveAndIsNoActivity() {
        var r = registry()
        r.applyAgents([bg()], sampledAt: 100)
        let before = r.row("s1")?.lastActivity
        r.applyPrompt("s1", person: true, at: 200)
        expectEqual(r.row("s1")?.live, true)
        expectEqual(r.row("s1")?.lastActivity, before)
    }

    // The prompt counts only while the row is live. With Live details off, it does not count.
    @Test func thePromptOfARowThatIsNotLiveIsNil() {
        var r = registry()
        r.applyAgents([bg()], sampledAt: 100)
        r.applyPrompt("s1", person: true, at: 1000)
        r.tick(now: 91_001)
        #expect(r.row("s1")?.personPrompt == nil)
        r.applyPrompt("s1", person: false, at: 91_001)
        expectEqual(r.row("s1")?.personPrompt, 1)
        r.clearLive()
        #expect(r.row("s1")?.personPrompt == nil)
    }

    // A prompt line can come before the session list shows the session.
    @Test func thePromptOfAnUnknownSessionCountsWhenTheRowShows() {
        var r = registry()
        r.applyPrompt("s1", person: true, at: 100)
        r.applyAgents([bg()], sampledAt: 200)
        expectEqual(r.row("s1")?.personPrompt, 1)
    }

    @Test func aForgottenSessionLosesItsPrompts() {
        var r = registry()
        r.applyAgents([bg()], sampledAt: 100)
        r.applyPrompt("s1", person: true, at: 200)
        r.forget("s1")
        #expect(r.personPrompts["s1"] == nil)
    }
}

@Suite("alerts after a prompt")
struct PromptAlertTests {
    @Test func aFinishedTurnAfterAPromptOfAPersonNotifies() {
        var flow = Flow()
        flow.turn(person: true)
        expectEqual(flow.bodies, [finished])
    }

    // A background task wakes the session. Its turn gives a yellow box and no notification.
    @Test func aFinishedTurnAfterATaskNotificationDoesNotNotify() {
        var flow = Flow()
        flow.turn(person: false)
        expectEqual(flow.registry.row("s1")?.alert.colour, .yellow)
        #expect(flow.notes.isEmpty)
    }

    // The yellow box of the prompt of the person uses the prompt. Two wake-ups after it give no
    // notification. A new prompt of the person gives a notification again.
    @Test func twoWakeUpsWithNoPromptGiveNoNotification() {
        var flow = Flow()
        flow.turn(person: true)
        flow.turn(person: false)
        flow.turn(person: false)
        expectEqual(flow.bodies, [finished])
        flow.turn(person: true)
        expectEqual(flow.bodies, [finished, finished])
    }

    // A prompt of the person while a woken turn runs still counts for the end of that turn.
    @Test func aPromptOfAPersonDuringAWokenTurnNotifies() {
        var flow = Flow()
        flow.registry.applyPrompt("s1", person: false, at: flow.now)
        flow.event(.userPromptSubmit)
        flow.registry.applyPrompt("s1", person: true, at: flow.now + 1)
        flow.event(.stop)
        expectEqual(flow.bodies, [finished])
    }

    // A red box keeps its alert, also in a turn that a background task started.
    @Test func aRedBoxStillNotifiesAndPlaysTheSound() {
        var flow = Flow()
        flow.turn(person: false, end: .permissionRequest)
        expectEqual(flow.bodies, ["Requires approval"])
        expectEqual(flow.sounds, 1)
    }

    // A quiet yellow box that escalates turns red on the row, with no notification and no sound.
    @Test func aQuietFinishedTurnStaysQuietWhenItEscalates() {
        var flow = Flow()
        flow.turn(person: false)
        flow.now += 600_001
        flow.registry.tick(now: flow.now)
        flow.update()
        expectEqual(flow.registry.row("s1")?.alert.colour, .red)
        #expect(flow.notes.isEmpty)
        expectEqual(flow.sounds, 0)
    }

    // A yellow box that notified keeps the old rule: its escalation plays the sound once.
    @Test func aNotifiedFinishedTurnPlaysTheSoundWhenItEscalates() {
        var flow = Flow()
        flow.turn(person: true)
        flow.now += 600_001
        flow.registry.tick(now: flow.now)
        flow.update()
        expectEqual(flow.registry.row("s1")?.alert.colour, .red)
        expectEqual(flow.bodies, [finished])
        expectEqual(flow.sounds, 1)
    }

    // The session list shows the session busy for 20 minutes after its turn, with a new busy
    // sample at every poll, while the box escalates. The finished turn still gives one
    // notification, and its escalation one sound.
    @Test func backgroundWorkAfterAFinishedTurnAlertsOneTime() {
        var flow = Flow()
        flow.turn(person: true)
        flow.backgroundPolls(40)
        expectEqual(flow.registry.row("s1")?.live, true)
        expectEqual(flow.registry.row("s1")?.alert.reason, .escalated)
        expectEqual(flow.bodies, [finished])
        expectEqual(flow.sounds, 1)
    }

    // With Live details off, the box of the last turn stays on the row while the list shows the
    // session busy. The busy run counts as work once, at its start, so it gives one more
    // notification and the escalation one sound, not one of each at every poll. The second
    // notification only comes because Flow.turn doesn't poll the list during the turn, so the
    // first poll after it starts the run. In the app the list would already show the session busy
    // during the turn, and the box would give no second notification.
    @Test func aLongBusyRunWithoutLiveDetailsCountsOnce() {
        var flow = Flow()
        flow.turn(person: true)
        flow.registry.clearLive()
        flow.backgroundPolls(40, live: false)
        expectEqual(flow.registry.row("s1")?.live, false)
        expectEqual(flow.registry.row("s1")?.alert.reason, .escalated)
        expectEqual(flow.bodies, [finished, finished])
        expectEqual(flow.sounds, 1)
    }

    // The row stops being live in the middle of a busy run, as when the mod stops sending lines.
    // The run started while the row was live, so it isn't new work, and the finished turn keeps
    // its one notification and its one sound.
    @Test func aRowThatStopsBeingLiveDuringABusyRunAlertsOneTime() {
        var flow = Flow()
        flow.turn(person: true)
        flow.backgroundPolls(3)
        flow.backgroundPolls(40, live: false)
        expectEqual(flow.registry.row("s1")?.live, false)
        expectEqual(flow.bodies, [finished])
        expectEqual(flow.sounds, 1)
    }

    // A turn that ends in an error while the list keeps the session busy alerts once.
    @Test func anErrorDuringBackgroundWorkAlertsOneTime() {
        var flow = Flow()
        flow.turn(person: true, end: .stopFailure)
        flow.backgroundPolls(40)
        expectEqual(flow.registry.row("s1")?.alert.reason, .error)
        expectEqual(flow.bodies, ["Error"])
        expectEqual(flow.sounds, 1)
    }

    // While a permission prompt is open, background agents can make the list switch between
    // waiting and busy. On a live row a busy poll leaves the prompt to the mod, so the waiting
    // poll after it doesn't make a new box, and the prompt alerts once.
    @Test func aPromptThroughWaitingAndBusyPollsAlertsOnce() {
        var flow = Flow()
        flow.event(.userPromptSubmit)
        flow.event(.permissionRequest)
        for status in [AgentStatus.waiting, .busy, .waiting, .busy, .waiting] {
            flow.poll(status, waitingFor: status == .waiting ? "permission" : nil)
        }
        expectEqual(flow.registry.row("s1")?.alert.reason, .prompt)
        expectEqual(flow.bodies, ["Requires approval"])
        expectEqual(flow.sounds, 1)
    }

    // A background agent can stop at a permission prompt after the session's finished turn has
    // notified and escalated. The prompt still alerts once, with its own sound, and an error
    // after it in the same requirement gives nothing.
    @Test func aPromptAfterANotifiedFinishedTurnAlertsOnce() {
        var flow = Flow()
        flow.turn(person: true)
        flow.now += 600_001
        flow.registry.tick(now: flow.now)
        flow.update()
        flow.now += 5000
        flow.event(.permissionRequest)
        flow.now += 5000
        flow.event(.stopFailure)
        expectEqual(flow.registry.row("s1")?.alert.reason, .error)
        expectEqual(flow.bodies, [finished, "Requires approval"])
        expectEqual(flow.sounds, 2)
    }

    // A live session that really works again, in a new turn, ends the requirement, so the end of
    // that turn notifies while the list still shows the session busy.
    @Test func aNewTurnDuringBackgroundWorkNotifiesAgain() {
        var flow = Flow()
        flow.turn(person: true)
        flow.backgroundPolls(3)
        flow.turn(person: true)
        expectEqual(flow.registry.row("s1")?.status, .busy)
        expectEqual(flow.bodies, [finished, finished])
    }

    // A turn that ends while a command runs, and the turn that the command wakes.
    private func woken(_ flow: inout Flow, asks: Bool) {
        flow.now += 1000
        flow.registry.applyPrompt("s1", person: true, at: flow.now)
        flow.event(.userPromptSubmit, LiveDoing(turn: flow.now + 1000))
        flow.event(.stop, LiveDoing(end: .init(at: flow.now + 1000), background: ["npm test"]))
        flow.poll(.busy, state: .done)
        flow.registry.applyPrompt("s1", person: false, at: flow.now)
        flow.event(.userPromptSubmit, LiveDoing(turn: flow.now + 1000))
        flow.event(.stop, LiveDoing(end: .init(at: flow.now + 1000)))
        flow.poll(.idle, state: asks ? .blocked : .done)
        flow.poll(.idle, state: asks ? .blocked : .done)
    }

    // The first end tells and leaves the prompt open, so the turn that the command wakes tells as
    // well. When that one asks something, it's an alert like any other question.
    @Test(arguments: [false, true]) func aCommandThatWakesTheSessionTellsAgain(asks: Bool) {
        var flow = Flow()
        woken(&flow, asks: asks)
        expectEqual(
            flow.bodies, [finished, finished] + (asks ? ["Question"] : []))
        expectEqual(flow.sounds, asks ? 1 : 0)
        // The prompt is used up now.
        flow.turn(person: false)
        expectEqual(flow.notes.count, asks ? 3 : 2)
    }

    // The first answer was looked at while an agent worked. The agent that reports back wakes the
    // session, which is still no news, and the end after the last one is.
    @Test func aLookLeavesTheEndAfterTheLastAgentToTell() {
        var flow = Flow()
        func doing(_ agents: Int, ended: Bool) -> LiveDoing {
            LiveDoing(
                turn: ended ? nil : flow.now + 1000,
                end: ended ? .init(at: flow.now + 1000) : nil,
                agents: (0..<agents).map { SessionAgent(id: "a\($0)") })
        }
        flow.registry.applyPrompt("s1", person: true, at: flow.now)
        flow.event(.userPromptSubmit, doing(2, ended: false))
        flow.event(.stop, doing(2, ended: true))
        expectEqual(flow.bodies, [finished])
        _ = flow.registry.markSeen("s1", at: flow.now + 1)
        flow.update()
        expectEqual(flow.registry.row("s1")?.state, .working)
        expectEqual(flow.registry.row("s1")?.activity.state, .waitingForAgents)
        for left in [1, 0] {
            flow.registry.applyPrompt("s1", person: false, at: flow.now)
            flow.event(.userPromptSubmit, doing(left, ended: false))
            flow.event(.stop, doing(left, ended: true))
            expectEqual(flow.registry.row("s1")?.alert.colour, .yellow)
            expectEqual(flow.bodies.count, left == 0 ? 2 : 1)
        }
    }

    // Whoever dismissed a question has seen it, so its notification goes and taking it back is
    // silent. The next question tells again, although the session never worked in between.
    @Test func afterADismissalOnlyTheNextQuestionTells() {
        var flow = Flow()
        func ask(_ command: String) -> LiveDoing {
            LiveDoing(
                status: .waiting, turn: 1000,
                request: .approval(.command(command), agent: nil), undecided: 1)
        }
        func isNeeded() -> Bool { flow.core.needs(flow.registry.rows()).sessions == ["s1"] }
        flow.event(.permissionRequest, ask("npm test"))
        #expect(flow.notes.count == 1 && flow.sounds == 1 && isNeeded())
        _ = flow.registry.dismiss("s1", at: flow.now + 1)
        flow.update()
        #expect(!isNeeded())
        _ = flow.registry.restore("s1")
        flow.update()
        #expect(flow.notes.count == 1 && flow.sounds == 1 && isNeeded())
        _ = flow.registry.dismiss("s1", at: flow.now + 2)
        flow.update()
        flow.now += 10_000
        flow.registry.applyDoing("s1", ask("git push"), at: flow.now, now: flow.now)
        flow.update()
        #expect(flow.notes.count == 2 && flow.sounds == 2 && isNeeded())
    }

    // Marking a response as unread is something the user does, so nobody has to tell them.
    @Test func aResponseMarkedAsUnreadIsSilent() {
        var flow = Flow()
        flow.turn(person: true)
        expectEqual(flow.notes.count, 1)
        _ = flow.registry.markSeen("s1", at: flow.now + 1)
        flow.update()
        // The turn after it is quiet, and what's marked is that one.
        _ = flow.registry.markUnread("s1")
        flow.update()
        flow.backgroundPollsAtRest(40)
        #expect(flow.notes.count == 1 && flow.sounds == 0)
        flow.turn(person: true)
        expectEqual(flow.notes.count, 2)
    }

    // A server that never ends keeps the prompt open, and still doesn't tell at every wake-up.
    @Test func aCommandThatNeverEndsTellsOnce() {
        var flow = Flow()
        flow.registry.applyPrompt("s1", person: true, at: flow.now)
        for _ in 0..<4 {
            flow.event(.userPromptSubmit, LiveDoing(turn: flow.now + 1000))
            flow.event(.stop, LiveDoing(end: .init(at: flow.now + 1000), background: ["serve"]))
        }
        expectEqual(flow.bodies, [finished])
    }

    // A question in ordinary words alerts once, however many lists have it, and again once the
    // session has worked.
    @Test func aQuestionInOrdinaryWordsAlertsOnce() {
        var flow = Flow()
        for count in 1...2 {
            flow.turn(person: false)
            for _ in 0..<3 { flow.poll(.idle, state: .blocked) }
            expectEqual(flow.registry.row("s1")?.alert.reason, .question)
            expectEqual(flow.bodies, Array(repeating: "Question", count: count))
            expectEqual(flow.sounds, count)
        }
    }

    // A mod with no prompt lines, and Live details off, keep the old rule: each new yellow box
    // notifies.
    @Test func withNoPromptLinesEachFinishedTurnNotifies() {
        var flow = Flow()
        flow.turn(person: nil)
        flow.turn(person: nil)
        expectEqual(flow.bodies, [finished, finished])
    }

    @Test func withLiveDetailsOffEachFinishedTurnNotifies() {
        var flow = Flow()
        flow.turn(person: false)
        #expect(flow.notes.isEmpty)
        flow.registry.clearLive()
        flow.now += 1000
        flow.registry.applyAgents([bg(status: .busy)], sampledAt: flow.now)
        flow.update()
        flow.now += 1000
        flow.registry.applyAgents([bg(status: .idle)], sampledAt: flow.now)
        flow.update()
        expectEqual(flow.registry.row("s1")?.alert.colour, .yellow)
        expectEqual(flow.bodies, [finished])
    }
}
