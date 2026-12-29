// The action model (docs/behaviour/actions.md, "Which actions are on"): the labels of the
// actions, the row class, and the state and the reason of each action for a row.
import BifrostFoundation
import BifrostTestSupport
import Darwin
import Testing

@testable import BifrostSessions

// A row that each action of its class accepts: idle, with a short ID, a PID and a project folder.
// An external row also has its terminal app.
private func row(
    _ kind: SessionKind = .owned, state: SessionState = .idle, shortId: ShortID? = "abcd1234",
    pid: pid_t? = 10, cwd: String = "/p", change: (inout SessionRow) -> Void = { _ in }
) -> SessionRow {
    var row = SessionRow.test(
        sessionId: "s", shortId: shortId, kind: kind, pid: pid, cwd: cwd, state: state)
    if kind == .external { row.terminalApp = "Warp" }
    change(&row)
    return row
}

private let owned = row()
private let external = row(.external, shortId: nil, pid: 20)
private let parked = row(state: .parked, pid: nil)

private func context(
    chatOpen: Bool = true, folderShared: Bool = false,
    apps: [ProjectApp] = [
        ProjectApp(id: .finder, label: "Finder"), ProjectApp(id: .warp, label: "Warp"),
    ],
    running: Bool = false
) -> ActionContext {
    ActionContext(
        chatOpen: chatOpen, folderShared: folderShared, apps: apps, running: running,
        slashFavourites: [], slashRecent: [])
}

// The reason of the action for the row, or nil when the action is on.
private func reason(
    _ id: ActionID, _ row: SessionRow?, _ ctx: ActionContext = context()
) -> String? {
    let state = ActionModel.state(id, row, ctx)
    expectEqual(state.enabled, (state.reason == nil))
    return state.reason
}

private let watched = RowWatch(colour: .green, order: 0)

@Suite("the labels of the actions")
struct ActionLabelTests {
    static let titles: [ActionID: String] = [
        .newSession: "New session",
        .open: "Open",
        .openBeside: "Open beside",
        .openPanel: "Open in own panel",
        .sendMessage: "Send message",
        .runSlash: "Run slash command",
        .compact: "Compact",
        .handOver: "Hand over",
        .interrupt: "Interrupt",
        .rename: "Rename",
        .setPriority: "Set priority",
        .resume: "Resume",
        .resumeAll: "Resume all",
        .showInfo: "Show Info",
        .copyId: "Copy session ID",
        .openProject: "Open project",
        .openInTerminal: "Open in terminal",
        .takeControl: "Take control",
        .closeWindow: "Close window",
        .stop: "Stop session",
        .delete: "Delete session",
        .watchAdd: "Add to watchlist",
        .watchColour: "Change colour",
        .watchRemove: "Remove from watchlist",
        .dismiss: "Dismiss",
        .restore: "Restore",
        .markRead: "Mark as read",
        .markUnread: "Mark as unread",
    ]

    @Test(arguments: ActionID.allCases)
    func eachActionHasItsTitle(id: ActionID) {
        expectEqual(id.title, Self.titles[id])
    }

    // An action that asks for more input gets three full stops in its label.
    @Test(arguments: ActionID.allCases)
    func onlyAnActionThatAsksForMoreGetsThreeFullStops(id: ActionID) {
        let asks: Set<ActionID> = [.sendMessage, .rename, .stop, .delete]
        expectEqual(id.label, id.title + (asks.contains(id) ? "..." : ""))
    }

    @Test func theIdsAreTheTextsOfTheStoredForm() {
        expectEqual(ActionID.newSession.rawValue, "new-session")
        expectEqual(ActionID.openInTerminal.rawValue, "open-in-terminal")
        expectEqual(ActionID.watchColour.rawValue, "watch-colour")
        expectEqual(ActionID.stop.rawValue, "stop")
    }

    // The tip of a button has no three full stops. An action that is off adds its reason on a
    // second line.
    @Test func theTipIsTheTitleAndTheReasonOfAnActionThatIsOff() {
        let on = ActionModel.state(.stop, owned, context())
        expectEqual(ActionModel.buttonTip(.stop, on), "Stop session")
        let off = ActionModel.state(.stop, parked, context())
        expectEqual(ActionModel.buttonTip(.stop, off), "Stop session\n\(ActionReasons.noProcess)")
        let open = ActionModel.state(.open, parked, context())
        expectEqual(ActionModel.buttonTip(.open, open), "Open\n\(ActionReasons.parked)")
        let idle = row(state: .working)
        let compact = ActionModel.state(.compact, idle, context())
        expectEqual(
            ActionModel.buttonTip(.compact, compact), "Compact\nWait until the session is idle.")
    }
}

@Suite("the state of an action")
struct ActionStateTests {
    @Test func aRowIsParkedElseItsKind() {
        expectEqual(ActionModel.rowClass(owned), .owned)
        expectEqual(ActionModel.rowClass(external), .external)
        expectEqual(ActionModel.rowClass(parked), .parked)
        expectEqual(ActionModel.rowClass(row(.external, state: .parked)), .parked)
    }

    // The reason of each action for a row of each class that has every value the action needs.
    // nil is an action that is on.
    private static let none = (
        owned: String?(ActionReasons.nothingToMark), external: String?(ActionReasons.nothingToMark),
        parked: String?(ActionReasons.nothingToMark)
    )
    static let byClass: [ActionID: (owned: String?, external: String?, parked: String?)] = [
        .newSession: (nil, nil, nil),
        .open: (nil, ActionReasons.external, ActionReasons.parked),
        .openBeside: (nil, ActionReasons.external, ActionReasons.parked),
        .openPanel: (nil, ActionReasons.external, ActionReasons.parked),
        .sendMessage: (nil, ActionReasons.external, ActionReasons.parked),
        .runSlash: (nil, ActionReasons.external, ActionReasons.parked),
        .compact: (nil, ActionReasons.external, ActionReasons.parked),
        .handOver: (nil, ActionReasons.external, ActionReasons.parked),
        .interrupt: (nil, ActionReasons.external, ActionReasons.parked),
        .rename: (nil, nil, nil),
        .setPriority: (nil, nil, nil),
        .resume: (ActionReasons.onlyParked, ActionReasons.onlyParked, nil),
        .resumeAll: (nil, nil, nil),
        .showInfo: (nil, nil, nil),
        .copyId: (nil, nil, nil),
        .openProject: (nil, nil, nil),
        .openInTerminal: (nil, nil, ActionReasons.parked),
        .takeControl: (ActionReasons.onlyExternal, nil, ActionReasons.onlyExternal),
        .closeWindow: (nil, nil, nil),
        .stop: (nil, ActionReasons.external, ActionReasons.noProcess),
        .delete: (nil, ActionReasons.external, nil),
        .watchAdd: (nil, nil, nil),
        .watchColour: (
            ActionReasons.notWatched, ActionReasons.notWatched, ActionReasons.notWatched
        ),
        .watchRemove: (
            ActionReasons.notWatched, ActionReasons.notWatched, ActionReasons.notWatched
        ),
        .dismiss: none, .restore: none, .markRead: none, .markUnread: none,
    ]

    @Test(arguments: ActionID.allCases)
    func eachActionGivesTheReasonOfEachRowClass(id: ActionID) throws {
        let expected = try #require(Self.byClass[id])
        expectEqual(reason(id, owned), expected.owned)
        expectEqual(reason(id, external), expected.external)
        expectEqual(reason(id, parked), expected.parked)
    }

    @Test(arguments: ActionID.allCases)
    func aRowThatIsGoneTurnsEachActionOff(id: ActionID) {
        expectEqual(
            ActionModel.state(id, nil, context()),
            ActionState(enabled: false, reason: ActionReasons.gone))
    }

    @Test func theWatchActionsFitTheWatchOfTheRow() {
        for row in [owned, external, parked] {
            var on = row
            on.watch = watched
            expectEqual(reason(.watchAdd, on), ActionReasons.watched)
            #expect(reason(.watchColour, on) == nil)
            #expect(reason(.watchRemove, on) == nil)
        }
    }

    // An escalated yellow box and an error box show no prompt, so only a prompt box blocks.
    @Test func onlyAPromptBoxBlocksTheActionsThatType() {
        let prompt = row(state: .needsYou) { $0.alert = .red(.prompt, since: 1) }
        for id in [ActionID.sendMessage, .runSlash, .compact] {
            expectEqual(reason(id, prompt), ActionReasons.redBox)
        }
        expectEqual(ActionReasons.redBox, "Answer the prompt in the chat window first.")
        #expect(reason(.interrupt, prompt) == nil)
        #expect(reason(.rename, prompt) == nil)
        for box in [
            SessionAlert.red(.escalated, since: 1), .red(.error, since: 1), .yellow(since: 1),
        ] {
            let other = row(state: .needsYou) { $0.alert = box }
            for id in [ActionID.sendMessage, .runSlash, .compact] {
                #expect(reason(id, other) == nil)
            }
        }
    }

    @Test func theActionsThatTypeOrStopNeedTheShortId() {
        let noId = row(shortId: nil)
        for id in [ActionID.sendMessage, .runSlash, .compact, .interrupt, .stop, .openInTerminal] {
            expectEqual(reason(id, noId), ActionReasons.waitForId)
        }
        for id in [ActionID.rename, .delete, .copyId, .setPriority, .open, .showInfo] {
            #expect(reason(id, noId) == nil)
        }
        // An external row opens its own terminal app, so it needs no short ID.
        #expect(reason(.openInTerminal, external) == nil)
    }

    // Compact waits while Claude is in the middle of a reply (user decision, 2026-11-10).
    @Test func compactWaitsForAnIdleSession() {
        expectEqual(reason(.compact, row(state: .working)), ActionReasons.waitForIdle)
        expectEqual(ActionReasons.waitForIdle, "Wait until the session is idle.")
        for state in [SessionState.needsYou, .error, .idle] {
            #expect(reason(.compact, row(state: state)) == nil)
        }
        #expect(reason(.compact, owned, context(running: true)) == nil)
    }

    @Test func anotherActionThatRunsTurnsOffTheActionsThatChangeTheProcess() {
        let running = context(running: true)
        expectEqual(reason(.stop, owned, running), ActionReasons.running)
        expectEqual(reason(.delete, owned, running), ActionReasons.running)
        expectEqual(reason(.delete, parked, running), ActionReasons.running)
        expectEqual(reason(.resume, parked, running), ActionReasons.running)
        expectEqual(reason(.takeControl, external, running), ActionReasons.running)
        for id in [ActionID.sendMessage, .interrupt, .rename, .openInTerminal, .compact] {
            #expect(reason(id, owned, running) == nil)
        }
    }

    // Take control needs an idle external row with a yellow box at most, a PID and a folder.
    @Test func takeControlNeedsAQuietExternalRowWithAPidAndAFolder() {
        #expect(reason(.takeControl, external) == nil)
        let yellow = row(.external, state: .needsYou) { $0.alert = .yellow(since: 1) }
        #expect(reason(.takeControl, yellow) == nil)
        expectEqual(reason(.takeControl, row(.external, state: .working)), ActionReasons.takeBusy)
        // The turn is over, and a command that it started still runs.
        let command = row(.external) { $0.status = .busy }
        expectEqual(reason(.takeControl, command), ActionReasons.takeCommand)
        for box in [
            SessionAlert.red(.prompt, since: 1), .red(.escalated, since: 1), .red(.error, since: 1),
        ] {
            let red = row(.external, state: .needsYou) { $0.alert = box }
            expectEqual(reason(.takeControl, red), ActionReasons.takePrompt)
        }
        expectEqual(reason(.takeControl, row(.external, pid: nil)), ActionReasons.noPid)
        expectEqual(reason(.takeControl, row(.external, cwd: "")), ActionReasons.noProjectFolder)
        expectEqual(reason(.takeControl, row(.external, cwd: "p")), ActionReasons.noProjectFolder)
    }

    @Test func resumeNeedsAFolderAndIsNotForAReviewSession() {
        expectEqual(reason(.resume, row(state: .parked, cwd: "")), ActionReasons.noProjectFolder)
        let review = row(state: .parked) { $0.prSession = true }
        expectEqual(reason(.resume, review), ActionReasons.prResume)
    }

    @Test func openProjectNeedsAFolderAndAnApp() {
        expectEqual(reason(.openProject, row(cwd: "")), ActionReasons.noProjectFolder)
        expectEqual(reason(.openProject, owned, context(apps: [])), ActionReasons.noApps)
        expectEqual(
            reason(.openProject, row(cwd: ""), context(apps: [])), ActionReasons.noProjectFolder)
    }

    @Test func closeWindowNeedsAnOpenChatWindow() {
        expectEqual(reason(.closeWindow, owned, context(chatOpen: false)), ActionReasons.noWindow)
    }

    // An owned row needs an installed terminal app, and an external row the app it runs in.
    @Test func openInTerminalNeedsATerminalApp() {
        expectEqual(reason(.openInTerminal, owned, context(apps: [])), ActionReasons.noTerminal)
        let finder = [ProjectApp(id: .finder, label: "Finder")]
        expectEqual(reason(.openInTerminal, owned, context(apps: finder)), ActionReasons.noTerminal)
        for app in ProjectAppID.allCases where app.terminal != nil {
            let apps = [ProjectApp(id: app, label: "App")]
            #expect(reason(.openInTerminal, owned, context(apps: apps)) == nil)
        }
        let unknown = row(.external) { $0.terminalApp = nil }
        expectEqual(reason(.openInTerminal, unknown), ActionReasons.terminalUnknown)
        let empty = row(.external) { $0.terminalApp = "" }
        expectEqual(reason(.openInTerminal, empty), ActionReasons.terminalUnknown)
        #expect(reason(.openInTerminal, external, context(apps: [])) == nil)
    }

    // A shared folder changes what Delete does, not whether it is on.
    @Test func deleteStaysOnInASharedFolder() {
        #expect(reason(.delete, parked, context(folderShared: true)) == nil)
        #expect(reason(.delete, owned, context(folderShared: true)) == nil)
        expectEqual(
            reason(.delete, parked, context(folderShared: true, running: true)),
            ActionReasons.running)
    }

    // The first check that matches gives the reason, in the order of the rules.
    @Test func theFirstCheckThatMatchesGivesTheReason() {
        var watchedParked = parked
        watchedParked.watch = watched
        expectEqual(reason(.watchAdd, watchedParked), ActionReasons.watched)
        expectEqual(reason(.stop, row(.external, state: .parked)), ActionReasons.noProcess)
        let redNoId = row(state: .needsYou, shortId: nil) { $0.alert = .red(.prompt, since: 1) }
        expectEqual(reason(.sendMessage, redNoId), ActionReasons.redBox)
        let workingExternal = row(.external, state: .working)
        expectEqual(
            reason(.takeControl, workingExternal, context(running: true)), ActionReasons.running)
        let redNoPid = row(.external, state: .needsYou, pid: nil) {
            $0.alert = .red(.prompt, since: 1)
        }
        expectEqual(reason(.takeControl, redNoPid), ActionReasons.takePrompt)
        expectEqual(reason(.compact, row(state: .working, shortId: nil)), ActionReasons.waitForId)
        expectEqual(reason(.compact, row(.external, state: .working)), ActionReasons.external)
        let reviewNoFolder = row(state: .parked, cwd: "") { $0.prSession = true }
        expectEqual(reason(.resume, reviewNoFolder, context(running: true)), ActionReasons.prResume)
        expectEqual(
            reason(.openProject, row(cwd: ""), context(chatOpen: false)),
            ActionReasons.noProjectFolder)
        let review = row { $0.prSession = true }
        expectEqual(reason(.resume, review), ActionReasons.onlyParked)
        let busyRed = row(.external, state: .working) { $0.alert = .red(.prompt, since: 1) }
        expectEqual(reason(.takeControl, busyRed), ActionReasons.takeBusy)
        let prompt = row(state: .needsYou) { $0.alert = .red(.prompt, since: 1) }
        expectEqual(reason(.handOver, prompt, context(running: true)), ActionReasons.running)
        let noId = row(shortId: nil)
        expectEqual(reason(.openInTerminal, noId, context(apps: [])), ActionReasons.waitForId)
    }

    // The texts of the reasons that no refusal shares.
    @Test func theReasonsHaveTheirTexts() {
        let texts: [(String, String)] = [
            (ActionReasons.onlyParked, "This only works for a parked session."),
            (ActionReasons.noWindow, "The chat window isn't open."),
            (ActionReasons.noApps, "No app is available to open this."),
            (ActionReasons.prSession, "A review session has no hand-over."),
            (
                ActionReasons.takeBusy,
                "Taking control would stop the current work."
            ),
            (ActionReasons.takeCommand, "Taking control would stop a running command."),
            (
                ActionReasons.takePrompt,
                "Taking control would cancel the open prompt."
            ),
            (ActionReasons.noPid, "Bifrost doesn't know the process ID of this session yet."),
            (ActionReasons.running, "Another action is still running on this session."),
            (ActionReasons.noProcess, "This session is parked, so there's nothing to stop."),
            (
                ActionReasons.nothingToResume,
                "No sessions to resume."
            ),
            (ActionReasons.watched, "This session is already on the watchlist."),
            (ActionReasons.notWatched, "This session isn't on the watchlist."),
        ]
        for (reason, text) in texts { expectEqual(reason, text) }
    }

    // Hand over is on for an owned, idle session with a short ID, also with a yellow box. Each
    // other check gives its own reason.
    @Test func handOverIsOnForAnOwnedIdleSessionWithAShortID() {
        #expect(reason(.handOver, owned) == nil)
        let yellow = row(state: .needsYou) { $0.alert = .yellow(since: 1) }
        #expect(reason(.handOver, yellow) == nil)
        expectEqual(reason(.handOver, external), ActionReasons.external)
        expectEqual(reason(.handOver, parked), ActionReasons.parked)
        let review = row { $0.prSession = true }
        expectEqual(reason(.handOver, review, context(running: true)), ActionReasons.prSession)
        expectEqual(reason(.handOver, owned, context(running: true)), ActionReasons.running)
        let prompt = row(state: .needsYou) { $0.alert = .red(.prompt, since: 1) }
        expectEqual(reason(.handOver, prompt), ActionReasons.redBox)
        expectEqual(reason(.handOver, row(shortId: nil)), ActionReasons.waitForId)
        expectEqual(reason(.handOver, row(state: .working)), ActionReasons.waitForIdle)
    }
}

@Suite("the actions with no row")
struct GlobalActionTests {
    private func global(resumable: Int = 2, running: Bool = false) -> GlobalContext {
        GlobalContext(resumable: resumable, resumeAllRunning: running)
    }

    @Test func newSessionIsAlwaysOn() {
        #expect(ActionModel.globalState(.newSession, global(resumable: 0, running: true)).enabled)
    }

    @Test func resumeAllNeedsAResumableRowAndOneRunAtATime() {
        expectEqual(
            ActionModel.globalState(.resumeAll, global()), ActionState(enabled: true, reason: nil)
        )
        let none = ActionModel.globalState(.resumeAll, global(resumable: 0))
        expectEqual(none, ActionState(enabled: false, reason: ActionReasons.nothingToResume))
        let runs = ActionModel.globalState(.resumeAll, global(resumable: 0, running: true))
        expectEqual(runs, ActionState(enabled: false, reason: ActionReasons.resumeAllRuns))
    }
}

@Suite("the warning of a full context")
struct HandOverWarningTests {
    // The Hand over button shows its warning colour from 80 percent of the context, rounded.
    @Test func theHandOverWarningStartsAt80PercentAfterTheRound() {
        expectEqual(ActionModel.handOverWarnPercent, 80)
        func warns(_ percent: Double?) -> Bool {
            ActionModel.handOverWarning(row { $0.usage = LiveUsage(contextPercent: percent) })
        }
        #expect(!ActionModel.handOverWarning(owned))
        #expect(!warns(nil))
        #expect(!warns(79.4))
        #expect(warns(79.5))
        #expect(warns(80))
        #expect(warns(100))
    }
}
