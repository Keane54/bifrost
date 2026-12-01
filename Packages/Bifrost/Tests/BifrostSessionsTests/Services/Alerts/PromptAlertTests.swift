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
    mutating func event(_ name: HookEventName) {
        now += 1000
        registry.applyEvents([ev(name, "s1", now)], now: now)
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

    // One poll of the session list 30 s on, with the status and the question it shows.
    mutating func poll(_ status: AgentStatus, waitingFor: String? = nil, live: Bool = true) {
        now += 30_000
        if live { registry.applyUsage("s1", LiveUsage(), at: now) }
        registry.applyAgents([bg(status: status, waitingFor: waitingFor)], sampledAt: now)
        registry.tick(now: now)
        update()
    }

    // The bodies of the notifications so far.
    var bodies: [String] { notes.map(\.body) }
}

private let finished = "Claude finished its turn."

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
        #expect(r.row("s1")?.personPrompt == 0)
        r.applyPrompt("s1", person: true, at: 300)
        r.applyPrompt("s2", person: true, at: 400)
        r.applyPrompt("s1", person: false, at: 500)
        #expect(r.row("s1")?.personPrompt == 1)
        #expect(r.row("s2")?.personPrompt == 2)
        r.applyPrompt("s1", person: true, at: 600)
        #expect(r.row("s1")?.personPrompt == 3)
    }

    // A prompt line is a line of the mod, so it keeps the row live. It is not activity.
    @Test func aPromptLineKeepsTheRowLiveAndIsNoActivity() {
        var r = registry()
        r.applyAgents([bg()], sampledAt: 100)
        let before = r.row("s1")?.lastActivity
        r.applyPrompt("s1", person: true, at: 200)
        #expect(r.row("s1")?.live == true)
        #expect(r.row("s1")?.lastActivity == before)
    }

    // The prompt counts only while the row is live. With Live details off, it does not count.
    @Test func thePromptOfARowThatIsNotLiveIsNil() {
        var r = registry()
        r.applyAgents([bg()], sampledAt: 100)
        r.applyPrompt("s1", person: true, at: 1000)
        r.tick(now: 91_001)
        #expect(r.row("s1")?.personPrompt == nil)
        r.applyPrompt("s1", person: false, at: 91_001)
        #expect(r.row("s1")?.personPrompt == 1)
        r.clearLive()
        #expect(r.row("s1")?.personPrompt == nil)
    }

    // A prompt line can come before the session list shows the session.
    @Test func thePromptOfAnUnknownSessionCountsWhenTheRowShows() {
        var r = registry()
        r.applyPrompt("s1", person: true, at: 100)
        r.applyAgents([bg()], sampledAt: 200)
        #expect(r.row("s1")?.personPrompt == 1)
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
        #expect(flow.bodies == [finished])
    }

    // A background task wakes the session. Its turn gives a yellow box and no notification.
    @Test func aFinishedTurnAfterATaskNotificationDoesNotNotify() {
        var flow = Flow()
        flow.turn(person: false)
        #expect(flow.registry.row("s1")?.alert.colour == .yellow)
        #expect(flow.notes.isEmpty)
    }

    // The yellow box of the prompt of the person uses the prompt. Two wake-ups after it give no
    // notification. A new prompt of the person gives a notification again.
    @Test func twoWakeUpsWithNoPromptGiveNoNotification() {
        var flow = Flow()
        flow.turn(person: true)
        flow.turn(person: false)
        flow.turn(person: false)
        #expect(flow.bodies == [finished])
        flow.turn(person: true)
        #expect(flow.bodies == [finished, finished])
    }

    // A prompt of the person while a woken turn runs still counts for the end of that turn.
    @Test func aPromptOfAPersonDuringAWokenTurnNotifies() {
        var flow = Flow()
        flow.registry.applyPrompt("s1", person: false, at: flow.now)
        flow.event(.userPromptSubmit)
        flow.registry.applyPrompt("s1", person: true, at: flow.now + 1)
        flow.event(.stop)
        #expect(flow.bodies == [finished])
    }

    // A red box keeps its alert, also in a turn that a background task started.
    @Test func aRedBoxStillNotifiesAndPlaysTheSound() {
        var flow = Flow()
        flow.turn(person: false, end: .permissionRequest)
        #expect(flow.bodies == ["Claude needs you."])
        #expect(flow.sounds == 1)
    }

    // A quiet yellow box that escalates turns red on the row, with no notification and no sound.
    @Test func aQuietFinishedTurnStaysQuietWhenItEscalates() {
        var flow = Flow()
        flow.turn(person: false)
        flow.now += 600_001
        flow.registry.tick(now: flow.now)
        flow.update()
        #expect(flow.registry.row("s1")?.alert.colour == .red)
        #expect(flow.notes.isEmpty)
        #expect(flow.sounds == 0)
    }

    // A yellow box that notified keeps the old rule: its escalation plays the sound once.
    @Test func aNotifiedFinishedTurnPlaysTheSoundWhenItEscalates() {
        var flow = Flow()
        flow.turn(person: true)
        flow.now += 600_001
        flow.registry.tick(now: flow.now)
        flow.update()
        #expect(flow.registry.row("s1")?.alert.colour == .red)
        #expect(flow.bodies == [finished])
        #expect(flow.sounds == 1)
    }

    // The session list shows the session busy for 20 minutes after its turn, with a new busy
    // sample at every poll, while the box escalates. The finished turn still gives one
    // notification, and its escalation one sound.
    @Test func backgroundWorkAfterAFinishedTurnAlertsOneTime() {
        var flow = Flow()
        flow.turn(person: true)
        flow.backgroundPolls(40)
        #expect(flow.registry.row("s1")?.live == true)
        #expect(flow.registry.row("s1")?.alert.reason == .escalated)
        #expect(flow.bodies == [finished])
        #expect(flow.sounds == 1)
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
        #expect(flow.registry.row("s1")?.live == false)
        #expect(flow.registry.row("s1")?.alert.reason == .escalated)
        #expect(flow.bodies == [finished, finished])
        #expect(flow.sounds == 1)
    }

    // The row stops being live in the middle of a busy run, as when the mod stops sending lines.
    // The run started while the row was live, so it isn't new work, and the finished turn keeps
    // its one notification and its one sound.
    @Test func aRowThatStopsBeingLiveDuringABusyRunAlertsOneTime() {
        var flow = Flow()
        flow.turn(person: true)
        flow.backgroundPolls(3)
        flow.backgroundPolls(40, live: false)
        #expect(flow.registry.row("s1")?.live == false)
        #expect(flow.bodies == [finished])
        #expect(flow.sounds == 1)
    }

    // A turn that ends in an error while the list keeps the session busy alerts once.
    @Test func anErrorDuringBackgroundWorkAlertsOneTime() {
        var flow = Flow()
        flow.turn(person: true, end: .stopFailure)
        flow.backgroundPolls(40)
        #expect(flow.registry.row("s1")?.alert.reason == .error)
        #expect(flow.bodies == ["The session stopped with an error."])
        #expect(flow.sounds == 1)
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
        #expect(flow.registry.row("s1")?.alert.reason == .prompt)
        #expect(flow.bodies == ["Claude needs you."])
        #expect(flow.sounds == 1)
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
        #expect(flow.registry.row("s1")?.alert.reason == .error)
        #expect(flow.bodies == [finished, "Claude needs you."])
        #expect(flow.sounds == 2)
    }

    // A live session that really works again, in a new turn, ends the requirement, so the end of
    // that turn notifies while the list still shows the session busy.
    @Test func aNewTurnDuringBackgroundWorkNotifiesAgain() {
        var flow = Flow()
        flow.turn(person: true)
        flow.backgroundPolls(3)
        flow.turn(person: true)
        #expect(flow.registry.row("s1")?.status == .busy)
        #expect(flow.bodies == [finished, finished])
    }

    // A mod with no prompt lines, and Live details off, keep the old rule: each new yellow box
    // notifies.
    @Test func withNoPromptLinesEachFinishedTurnNotifies() {
        var flow = Flow()
        flow.turn(person: nil)
        flow.turn(person: nil)
        #expect(flow.bodies == [finished, finished])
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
        #expect(flow.registry.row("s1")?.alert.colour == .yellow)
        #expect(flow.bodies == [finished])
    }
}
