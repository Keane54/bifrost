import AppKit
import BifrostDailyUpdate
import BifrostHealth
import BifrostReviews
import BifrostTestSupport
import Foundation
import Heimdall
import Synchronization
import Testing

@testable import BifrostApp
@testable import BifrostChat
@testable import BifrostDictation
@testable import BifrostFoundation
@testable import BifrostKeyboard
@testable import BifrostLayout
@testable import BifrostLive
@testable import BifrostLook
@testable import BifrostSessions
@testable import BifrostSettings
@testable import BifrostWindows

// The wiring of the shell: the window close, the session input, the layout changes, the key
// state of the window, the settings that reach the canvas and the Overviews, the link of the
// Settings panel to the window and the services, and the live model with the warning dot, the
// version notice and the Setup dialog. The services run with the fake claude and the fake speech
// engine, in the folder of the fake (FakeClaude), with the mod and the skills folders of the
// repo. The fake claude has no plugin commands, so its plugin lists fail. The window is a
// headless window of a test home, so it never shows. Each test stops the services and the
// window, waits for the runs of the fake and the saves of the stores, and then removes its
// folder.
@MainActor
private final class ShellScope {
    let fake: FakeClaude
    let engine = FakeSpeechEngine()
    let services: AppServices
    let plan: StartPlan
    let uiStore: UIStateStore
    let windowStore: WindowStateStore
    let shell: Shell
    // The presentation options that the window asks for. The test never changes the menu bar.
    var presentations: [NSApplication.PresentationOptions] = []

    // environment: the env of the start, for example the key that asks for the Setup dialog.
    // noClaude: the PATH of the services has no claude. clock: the clock of the services.
    // livePlugin: the plugin list of claude has Live details on (LivePluginRunner). moduleHost:
    // the module host of the start, which no test runs. layoutMode: the layout saved in
    // ui-state.json before the shell is made.
    init(
        environment: [String: String] = [:], noClaude: Bool = false,
        clock: any Clock<Duration> = ContinuousClock(), livePlugin: Bool = false,
        moduleHost: String? = nil, layoutMode: LayoutMode = .panels
    ) async throws {
        UITestApp.prepare()
        fake = try FakeClaude()
        let identity = try #require(AppIdentity(bundleID: "com.example.app.native-dev"))
        let folders = DataFolders(identity: identity, home: fake.home)
        try folders.create()
        let plan = StartPlan(
            identity: identity, home: fake.home, realHome: fake.realHome, testHome: true,
            folders: folders)
        self.plan = plan
        let engine = engine
        var appEnvironment = fake.environment
        if noClaude { appEnvironment["PATH"] = "\(fake.folder.appending("home")):/usr/bin:/bin" }
        let resources = try Repo.root().appending(path: "App/Bifrost/Resources")
        let runner: any CommandRunner =
            livePlugin ? LivePluginRunner(fake.runner, claude: fake.claude) : fake.runner
        services = AppServices(
            plan: plan, home: fake.home, environment: appEnvironment, runner: runner,
            processes: FakeProcessInspector(), ptySpawner: SystemPTYSpawner(), clock: clock,
            speechEngine: { _ in engine }, modSource: resources.appending(path: "live-mod"),
            skillsSource: resources.appending(path: "bifrost-skills"))
        await services.openUIStores()
        let uiStore = try #require(services.uiState)
        let windowStore = try #require(services.windowState)
        self.uiStore = uiStore
        self.windowStore = windowStore
        uiStore.change { $0.layoutMode = layoutMode }
        shell = Shell(
            start: Shell.Start(
                title: "Bifrost Dev", testHome: true, headless: true, debugBuild: false,
                environment: environment, moduleHost: moduleHost),
            services: services, uiStore: uiStore, windowStore: windowStore,
            keys: KeyMap.defaults, menu: { _ in })
        shell.window.setPresentation = { [unowned self] in presentations.append($0) }
        shell.show()
    }

    // Stop the shell and the services, wait for the runs of the fake and the saves of the
    // stores, then remove the folder.
    // The window close saves the bounds and the layout in tasks that nothing waits for, and the
    // save timer of the UI store runs on the real clock. A save after the removal makes the
    // folder again (JSONFile.write), so the scope waits for these saves first. saveNow() stops
    // the timer and waits for the layout save. The save of update() comes after the bounds save
    // of the close, so the call ends after that save.
    func finish() async {
        shell.detach()
        await shell.modules.waitForWrites()
        shell.window.window.close()
        services.stop()
        await services.usageAlertsSave?.value
        await fake.runner.close(within: .seconds(10))
        let saved = await waitUntil { self.services.registry?.isSaving != true }
        if !saved { Issue.record("A save of the registry store did not end.") }
        await uiStore.saveNow()
        await windowStore.update()
        fake.remove()
    }
}

// A login item that changes no real login item. Each change waits for the approval of the user
// in System Settings. A test sets isOn to act as that approval.
@MainActor
private final class WaitingLoginItem: LoginItemService {
    var isOn = false

    func set(_ on: Bool) throws(LoginItemError) {
        throw .needsApproval
    }
}

// A runner that answers the plugin list of the fake claude with the Live details plugin, on
// until Turn off, and gives each other command to the runner of the fake. So the start rule of
// Live details copies the mod into the test home and listens there, and the notice is on. Only
// the commands of the fake claude get these answers.
private final class LivePluginRunner: CommandRunner {
    private let fake: GuardRunner
    private let claude: String
    private let enabled = Mutex(true)

    init(_ fake: GuardRunner, claude: String) {
        self.fake = fake
        self.claude = claude
    }

    func run(_ command: Command) async -> ExecResult {
        guard command.executable == claude else { return await fake.run(command) }
        let plugin = PluginIDs.live.plugin
        switch command.arguments {
        case ["plugin", "list", "--json"]:
            let on = enabled.withLock { $0 }
            return ExecResult(.exited(0), stdout: #"[{"id":"\#(plugin)","enabled":\#(on)}]"#)
        case ["plugin", "marketplace", "list", "--json"]:
            return ExecResult(.exited(0), stdout: "[]")
        case ["plugin", "disable", plugin, "--scope", "user", "--json"]:
            enabled.withLock { $0 = false }
            return ExecResult(.exited(0), stdout: #"{"outcome":"ok"}"#)
        default:
            return await fake.run(command)
        }
    }
}

// Run the body with a new scope, then finish the scope, also when the body throws.
@MainActor
private func withShell(
    environment: [String: String] = [:], noClaude: Bool = false,
    clock: any Clock<Duration> = ContinuousClock(), livePlugin: Bool = false,
    moduleHost: String? = nil, layoutMode: LayoutMode = .panels,
    _ body: (ShellScope) async throws -> Void
) async throws {
    let scope = try await ShellScope(
        environment: environment, noClaude: noClaude, clock: clock, livePlugin: livePlugin,
        moduleHost: moduleHost, layoutMode: layoutMode)
    do {
        try await body(scope)
    } catch {
        await scope.finish()
        throw error
    }
    await scope.finish()
}

@MainActor
@Suite("shell", .serialized, .testTimeLimit, .tags(.realProcess, .window))
struct ShellTests {
    // The file of the window state is on the disk after the start, with no move, no mode change
    // and no quit. So a quit that the 2 s limit of QuitWait ends before its bounds write still
    // leaves the file (the smoke check of a loaded machine found no file).
    @Test func theStartWritesTheWindowStateFile() async throws {
        try await withShell { scope in
            let file = scope.plan.windowStateFile.path
            await waitUntil { FileManager.default.fileExists(atPath: file) }
            #expect(FileManager.default.fileExists(atPath: file))
        }
    }

    // A window close detaches each chat and stops the dictation service, so the microphone
    // closes. The services run on a manual clock. Thus the engine limit of the dictation (10 s)
    // cannot end a boot that a busy test host makes slow.
    @Test func aWindowCloseDetachesEachChatAndClosesTheMicrophone() async throws {
        try await withShell(clock: ManualClock()) { scope in
            let chat = try #require(SessionID(FakeClaude.alpha.sessionId))
            scope.shell.layout.apply(.open(.chat(chat)))
            #expect(scope.shell.chats.sessionIds == [FakeClaude.alpha.sessionId])
            scope.services.dictation.start(chat: chat)
            await waitUntil { scope.engine.microphoneOpens == 1 }
            scope.shell.window.window.close()
            #expect(scope.shell.chats.sessionIds.isEmpty)
            await waitUntil { scope.engine.microphoneCloses == 1 }
        }
    }

    // A start with no saved layout opens overview:1 at the Overview rect of the default layout.
    // The canvas has the size of the window before the start layout, so the rect fits and the
    // frame is not against the side bar.
    @Test func theDefaultStartPutsTheOverviewAtItsRect() async throws {
        try await withShell { scope in
            let frame = scope.shell.layout.layout.frame(of: .overview(1))
            #expect(frame?.rect == WindowLayoutModel.overviewRect)
            #expect(scope.shell.canvas.bounds.width >= 16 + 760)
        }
    }

    // The shell makes the session input one time, when the services found claude. Later
    // changes of the rows keep it.
    @Test func theSessionInputIsMadeOneTime() async throws {
        try await withShell { scope in
            #expect(scope.shell.input == nil)
            await scope.services.start()
            await waitUntil { scope.shell.input != nil }
            let input = scope.shell.input
            try scope.fake.setAgents([FakeClaude.alpha, FakeClaude.beta, FakeClaude.gamma])
            await waitUntil { scope.services.sessions.rows.count == 3 }
            #expect(scope.shell.input === input)
        }
    }

    // A change of the layout reaches the canvas, the chats and the UI store in the same turn:
    // the chat body is in its frame with the size of the frame, the chat has its terminal in
    // that body, and the store keeps the new layout. The end state is the same in each order of
    // the three parts, so the test does not check the order.
    @Test func aLayoutChangeReachesTheCanvasTheChatsAndTheStore() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let id = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.layout.apply(.open(.chat(id)))
            let frame = try #require(shell.layout.layout.frame(of: .chat(id)))
            let view = try #require(shell.canvas.frameView(frame.id))
            let terminal = try #require(shell.chats.terminal(id.text))
            #expect(terminal.body.isDescendant(of: view))
            #expect(terminal.body.panelSize != nil)
            #expect(scope.uiStore.state.current == shell.layout.layout.snapshot)
            // A close of the panel: the frame and the chat go, and the store keeps the layout.
            shell.layout.apply(.close(.chat(id)))
            #expect(shell.canvas.frameView(frame.id) == nil)
            #expect(shell.chats.terminal(id.text) == nil)
            #expect(scope.uiStore.state.current == shell.layout.layout.snapshot)
        }
    }

    // The test port sorts the active tab of an open Overview, as a header click does, and the
    // state gives the rows of that tab in view order. An Overview that is not open, and a column
    // that the active tab hides (Cost is not a default column), give a refusal and do not sort.
    // The home of the fake has no Electron folder, so the import report skips each store.
    @Test func theTestPortSortsAnOpenOverviewAndShowsItsRows() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let agents = [FakeClaude.gamma, FakeClaude.alpha, FakeClaude.beta]
            try scope.fake.setAgents(agents)
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 3 }
            func state(_ order: [FakeClaude.Agent], descending: Bool) -> JSONValue {
                let rows = order.map { agent -> JSONValue in
                    ["id": .string(agent.sessionId), "name": .string(agent.name)]
                }
                return .array([
                    [
                        "panel": "overview:1", "tab": "t1", "sort": "name",
                        "desc": .bool(descending), "rows": .array(rows),
                    ]
                ])
            }
            let byName = [FakeClaude.alpha, FakeClaude.beta, FakeClaude.gamma]
            #expect(shell.overviewsState == state(byName, descending: false))
            try shell.sortOverview(.overview(1), by: .name)
            #expect(shell.overviewsState == state(byName.reversed(), descending: true))
            #expect(throws: Shell.OverviewSortRefusal.notOpen) {
                try shell.sortOverview(.overview(2), by: .name)
            }
            #expect(throws: Shell.OverviewSortRefusal.hiddenColumn) {
                try shell.sortOverview(.overview(1), by: .cost)
            }
            #expect(shell.overviewsState == state(byName.reversed(), descending: true))

            let report = try #require(shell.importState.object)
            #expect(report["imported"] == .array([]))
            let skipped = ImportedStore.allCases.map { ($0.rawValue, JSONValue.string("missing")) }
            #expect(report["skipped"] == .object(Dictionary(uniqueKeysWithValues: skipped)))
        }
    }

    // The window delegate gives the key state to the shell. When the window stops being the key
    // window during a drag, the cursor rects of the window go on again.
    @Test func theLossOfTheKeyStateEndsTheHeldCursorRects() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let frame = try #require(shell.layout.layout.frames.first)
            let window = shell.window.window
            #expect(window.areCursorRectsEnabled)
            let point = LayoutPoint(x: frame.rect.x + 40, y: frame.rect.y + 10)
            #expect(shell.layout.beginDrag(frame: frame.id, mode: .move, at: point))
            #expect(!window.areCursorRectsEnabled)
            shell.window.windowDidResignKey(
                Notification(name: NSWindow.didResignKeyNotification, object: window))
            #expect(window.areCursorRectsEnabled)
            #expect(shell.layout.drag != nil)
            shell.layout.endDrag(at: nil)
        }
    }

    // The Interface scale of the settings zooms the canvas and the side bar.
    @Test func aScaleChangeZoomsTheCanvas() async throws {
        try await withShell { scope in
            var settings = BifrostSettings.Settings()
            settings.interfaceScale = 120
            scope.shell.apply(settings)
            #expect(scope.shell.canvas.metrics.interfaceScale == 120)
            #expect(scope.shell.sideBar.interfaceScale == 120)
            settings.interfaceScale = 100
            scope.shell.apply(settings)
            #expect(scope.shell.canvas.metrics.interfaceScale == 100)
        }
    }

    // Row flash reaches the model of the Overviews, which each Overview table reads.
    @Test func aRowFlashChangeReachesTheOverview() async throws {
        try await withShell { scope in
            #expect(scope.shell.overviews.rowFlash)
            var settings = BifrostSettings.Settings()
            settings.rowFlash = false
            scope.shell.apply(settings)
            #expect(!scope.shell.overviews.rowFlash)
            settings.rowFlash = true
            scope.shell.apply(settings)
            #expect(scope.shell.overviews.rowFlash)
        }
    }

    // The Settings panel gets its model when the settings store opens. Before that, a Settings
    // panel of the layout has an empty body. The model is linked to the window and the services,
    // with the version of the app. The test port changes the settings with a patch, in one edit
    // of the store, and a refused patch changes nothing.
    @Test func theSettingsPanelGetsItsModelWhenTheStoreOpens() async throws {
        try await withShell { scope in
            let shell = scope.shell
            shell.layout.apply(.open(.settings))
            let body = try #require(shell.settingsPanels.body(for: .settings) as? SettingsBody)
            #expect(body.host == nil)
            #expect(shell.settingsPanels.model == nil)
            #expect(shell.settingsState == .null)
            let notOpen = await shell.changeSettings(["interfaceScale": 120])
            #expect(notOpen == SettingsPatchRefusal.notOpen.message)
            await scope.services.start()
            await waitUntil { shell.settingsPanels.model != nil }
            let model = try #require(shell.settingsPanels.model)
            let store = try #require(scope.services.settings)
            #expect(model.store === store)
            #expect(body.host != nil)
            #expect(model.links.appFinder != nil)
            #expect(model.links.appVersion == Shell.appVersion)

            #expect(await shell.changeSettings(["interfaceScale": 120]) == nil)
            #expect(store.settings.interfaceScale == 120)
            #expect(shell.settingsState.object?["interfaceScale"] == 120)
            let saved = try Data(contentsOf: scope.plan.settingsFile)
            // Cmd+L is the key of Event log.
            let conflict = await shell.changeSettings(["keys": ["close-panel:mod": "Mod+L"]])
            #expect(conflict == "Two actions can't share the same key.")
            #expect(try Data(contentsOf: scope.plan.settingsFile) == saved)
            let key = await shell.changeSettings(["keys": ["close-panel:mod": "Mod+Shift+K"]])
            #expect(key == nil)
            #expect(store.settings.keys == ["close-panel:mod": "Mod+Shift+K"])
        }
    }

    // A login item that waits for the approval gives the note of Start at login. An open of
    // Settings reads the login item again: before the approval the note stays, and after the
    // approval in System Settings it clears.
    @Test func anOpenOfSettingsClearsTheLoginNoteAfterTheApproval() async throws {
        try await withShell { scope in
            let loginItem = WaitingLoginItem()
            await scope.services.start(loginItem: loginItem)
            #expect(await waitUntil { scope.shell.settingsPanels.model != nil })
            let model = try #require(scope.shell.settingsPanels.model)
            let store = try #require(scope.services.settings)
            try await store.edit { $0.startAtLogin = true }
            #expect(await waitUntil { model.links.loginItemProblem() == .needsApproval })
            model.links.onPanelOpen()
            #expect(model.links.loginItemProblem() == .needsApproval)
            loginItem.isOn = true
            model.links.onPanelOpen()
            #expect(model.links.loginItemProblem() == nil)
            #expect(store.settings.startAtLogin)
        }
    }

    // The links give the Settings model the display mode of the window, both ways, the state of
    // the login item of the services and a finder of the installed apps. The display mode is not
    // a setting, so the settings do not change.
    @Test func theSettingsLinkFollowsTheWindowAndTheServices() async throws {
        try await withShell { scope in
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            let store = await SettingsStore.open(file: folder.url.appending(path: "settings.json"))
            #expect(SettingsLinks().appFinder == nil)
            let model = SettingsModel(
                store: store, layout: scope.shell.layout, links: scope.shell.settingsLinks())
            let modes = scope.shell.window.modes
            #expect(model.links.displayMode() == modes.mode)
            model.links.requestDisplayMode(.borderless)
            #expect(modes.mode == .borderless)
            #expect(model.links.displayMode() == .borderless)
            modes.request(.window)
            #expect(model.links.displayMode() == .window)
            #expect(scope.presentations == [ShellWindow.borderlessOptions, []])
            #expect(model.links.loginItemProblem() == nil)
            #expect(model.links.appFinder != nil)
            #expect(store.settings == BifrostSettings.Settings())
        }
    }

    // Settings > Modules reaches the module hub through the links. With no module host the
    // section keeps its later text. With one, a module loaded from a folder in the home shows its
    // folder with "~" and without a hidden character while Developer mode is on, which the
    // settings hand the hub, and the list empties when it goes off and comes back when it's on
    // again. The host path names no file, and no panel of the module opens, so nothing starts.
    @Test func theModuleLinksFollowTheHostAndDeveloperMode() async throws {
        try await withShell { scope in
            #expect(!scope.shell.settingsLinks().modules.available())
            #expect(!scope.shell.modules.isAvailable)
        }
        try await withShell(moduleHost: "/nonexistent/bifrost-module-host") { scope in
            let links = scope.shell.settingsLinks().modules
            #expect(links.available())
            let folder = scope.fake.home.appending(
                path: "code/ide\u{202E}as", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let manifest = #"{"framework":1,"id":"ideas","name":"Ideas","#
                + #""panels":[{"id":"main","title":"Ideas"}]}"#
            try Data(manifest.utf8).write(to: folder.appending(path: "bifrost-module.json"))
            try Data("void 0;\n".utf8).write(to: folder.appending(path: "module.js"))
            var settings = BifrostSettings.Settings()
            settings.developerMode = true
            scope.shell.apply(settings)
            #expect(await scope.shell.modules.load(folder: folder) == nil)
            let row = DevModuleRow(id: "ideas", name: "Ideas", folder: "~/code/ideas")
            #expect(links.rows() == [row])
            settings.developerMode = false
            scope.shell.apply(settings)
            #expect(links.rows().isEmpty)
            settings.developerMode = true
            scope.shell.apply(settings)
            #expect(links.rows() == [row])
            // The section's folder check reaches the hub: a folder that's gone shows on its row.
            try FileManager.default.removeItem(at: folder)
            await links.checkFolders()
            #expect(links.rows().first?.problem == "Bifrost couldn't find this module's folder.")
            links.remove("ideas")
            #expect(links.rows().isEmpty)
        }
    }

    // A module panel restored at the start shows no notice while the settings open, but once the
    // services stop before the settings store has opened, the settings that would turn Developer
    // mode on can't come, so the panel says its module isn't loaded and stays open.
    @Test func aModulePanelSaysNotLoadedWhenTheSettingsNeverOpen() async throws {
        try await withShell(moduleHost: "/nonexistent/bifrost-module-host") { scope in
            let panel = PanelID.module(id: "ideas", panel: "main")
            scope.shell.layout.apply(.open(panel))
            // A Reload waits for the list of modules to open, so the notice is read with it open.
            #expect(await scope.shell.modules.reload("ideas") == .folderGone)
            #expect(scope.shell.modules.notice(of: "ideas") == nil)
            scope.services.stop()
            #expect(await waitUntil { scope.shell.modules.notice(of: "ideas") == .notLoaded })
            #expect(scope.shell.layout.layout.frame(of: panel) != nil)
        }
    }

    // The links give the Settings model the confirm dialog of the window, so Reset all keys is
    // on, and the state of the dialogs: Save is off while a dialog shows. The dialog is the
    // overlay of the canvas.
    @Test func theSettingsLinkGivesTheConfirmDialogOfTheWindow() async throws {
        try await withShell { scope in
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            let store = await SettingsStore.open(file: folder.url.appending(path: "settings.json"))
            #expect(SettingsLinks().confirm == nil)
            let model = SettingsModel(
                store: store, layout: scope.shell.layout, links: scope.shell.settingsLinks())
            let dialogs = scope.shell.dialogs
            #expect(scope.shell.canvas.dialogLayer === dialogs.view)
            let confirm = try #require(model.links.confirm)
            #expect(!model.links.dialogShows())
            let text = ConfirmText(title: "Reset all keys", body: "b", confirm: "Reset all keys")
            let answer = Task { await confirm(text) }
            await waitUntil { dialogs.isOpen }
            #expect(model.links.dialogShows())
            dialogs.escape()
            #expect(await answer.value == false)
            #expect(!model.links.dialogShows())
        }
    }

    // MARK: - The panels and the alerts of phase 4e

    // The Event log, the Usage HUD, the Watchlist and Show Info have their own bodies, not the
    // text of a later build.
    @Test func thePanelsOfPhase4eHaveTheirBodies() async throws {
        try await withShell { scope in
            let chat = try #require(SessionID(FakeClaude.alpha.sessionId))
            let panels: [PanelID] = [.eventLog, .usageHud, .watchlist, .showInfo(chat)]
            for panel in panels { scope.shell.layout.apply(.open(panel)) }
            let bodies = scope.shell.bodies
            #expect(bodies.body(for: .eventLog) is EventLogPanel)
            #expect(bodies.body(for: .usageHud) is UsageHUDHost)
            #expect(bodies.body(for: .watchlist) is WatchlistPanel)
            #expect(bodies.body(for: .showInfo(chat)) is ShowInfoHost)
        }
    }

    // A click on a usage notification shows the closed window again, then opens the Usage HUD.
    @Test func aClickOnAUsageNotificationShowsTheWindowAndOpensTheHUD() async throws {
        try await withShell { scope in
            scope.shell.window.window.close()
            #expect(!scope.shell.window.isOpen)
            scope.services.onUsageClick()
            #expect(scope.shell.window.isOpen)
            #expect(scope.shell.layout.layout.topFrame?.active == .usageHud)
        }
    }

    // The usage notification takes no focus input: it shows also while the window has the
    // focus (a headless window counts as focused). A test home records it.
    @Test func aUsageNotificationShowsWhileTheWindowHasTheFocus() async throws {
        try await withShell { scope in
            let recorder = try #require(scope.services.notifier as? RecordingNotifier)
            await scope.services.start()
            let registry = try #require(scope.services.registry)
            await waitUntil { scope.services.sessions.rows.count == 2 }
            let now = Int(Date().timeIntervalSince1970 * 1000)
            let limits = RateLimits(
                fiveHour: RateWindow(usedPercent: 95, resetsAt: now + 3_600_000))
            registry.pushLive(
                .usage(
                    sessionId: FakeClaude.alpha.sessionId, at: now,
                    LiveUsage(rateLimits: limits)))
            await waitUntil { !recorder.recorded.isEmpty }
            #expect(recorder.recorded.map(\.source) == [.usageLimit])
        }
    }

    // A refused box notification gives one line in the Event log, also after a second refusal.
    @Test func aRefusedNotificationGivesOneLineInTheEventLog() async throws {
        try await withShell { scope in
            scope.shell.alerts.refused()
            scope.shell.alerts.refused()
            await waitUntil { !scope.services.eventLog.entries.isEmpty }
            // The gap of the batcher ends on the clock of the services, so a second line would
            // be in the entries now.
            await scope.services.eventLog.batchTimer?.value
            #expect(
                scope.services.eventLog.entries.map(\.kind)
                    == [.notice(EventLog.notificationRefused)])
        }
    }

    // The hint of the empty Event log follows the Live details notice of the live model: it
    // shows before the first read, hides while the notice is on, and shows again after Turn off.
    @Test func theHintOfTheEventLogFollowsTheLiveNotice() async throws {
        try await withShell(livePlugin: true) { scope in
            let shell = scope.shell
            shell.layout.apply(.open(.eventLog))
            let body = try #require(shell.bodies.body(for: .eventLog) as? EventLogPanel)
            #expect(shell.live.notice == .loading)
            await waitUntil { !body.hintText.isHidden }
            #expect(!body.hintText.isHidden)
            await scope.services.start()
            await waitUntil { shell.live.notice.isOn }
            #expect(shell.live.notice == .on(sessions: 0))
            await waitUntil { body.hintText.isHidden }
            #expect(body.hintText.isHidden)
            #expect(await shell.runPluginAction(.disable, skills: false) == nil)
            #expect(shell.live.notice == .off)
            await waitUntil { !body.hintText.isHidden }
            #expect(!body.hintText.isHidden)
            #expect(scope.services.eventLog.entries.isEmpty)
        }
    }

    // The state of the test port: the Event log, the Usage HUD, the rows of the Watchlist while
    // it is in a frame, and the PR line of each Show Info panel.
    @Test func theTestPortStateShowsThePanelsOfPhase4e() async throws {
        try await withShell { scope in
            let shell = scope.shell
            #expect(shell.eventsState == ["count": 0, "last": []])
            #expect(shell.watchlistState == .null)
            #expect(shell.showInfoState == [])
            guard case .array(let bars) = shell.usageState.object?["bars"] else {
                Issue.record("The usage state has no bars.")
                return
            }
            #expect(bars.count == 2)
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 2 }
            let chat = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.layout.apply(.open(.watchlist))
            shell.layout.apply(.open(.showInfo(chat)))
            await waitUntil { shell.watchlistState == [] }
            let panel: JSONValue = .string(PanelID.showInfo(chat).text)
            await waitUntil { shell.showInfoState.array?.first?.object?["pr"] != .null }
            #expect(shell.showInfoState.array?.map { $0.object?["panel"] } == [panel])
        }
    }

    // MARK: - Live details and the skills

    // The shell makes the live model before the side bar draws, and the Settings button reads
    // its warning. When the services found claude, the model gets the two controls, and the
    // Settings model shares it. The plugin list of the fake fails, so Live details shows a
    // problem, and the button shows the dot. Settings > General gets the version notice of the
    // model: the fake gives no version. With a test home that does not ask for it, no Setup
    // dialog opens. The state of the test port gives the two statuses.
    @Test func theLiveModelGetsTheControlsAndGivesTheDotAndTheNotice() async throws {
        try await withShell { scope in
            let shell = scope.shell
            #expect(shell.live.status == nil)
            #expect(shell.sideBar.dot(.settings) == nil)
            #expect(shell.liveDetailsState == .null)
            await scope.services.start()
            await waitUntil { shell.live.status != nil && shell.live.skillsStatus != nil }
            await waitUntil { shell.live.version != nil }
            #expect(shell.live.status?.plugin == .unknown)
            #expect(shell.live.warning)
            #expect(shell.sideBar.dot(.settings) != nil)
            #expect(shell.liveDetailsState.object?["plugin"] == "unknown")
            #expect(shell.skillsPluginState.object?["skills"]?.array?.count == 8)
            await waitUntil { shell.settingsPanels.model != nil }
            let model = try #require(shell.settingsPanels.model)
            #expect(model.live === shell.live)
            let notice = try #require(
                LiveRules.claudeVersionNotice(shell.live.version, failed: false))
            await waitUntil { model.versionNotice == notice }
            #expect(model.versionNotice == notice)
            #expect(shell.setup != nil)
            #expect(!shell.dialogs.isOpen)
        }
    }

    // While a warning shows, the window that becomes the key window reads the Live details status
    // again (LiveRetry), but only when the last read ended 5 minutes or more ago. The services
    // run on a manual clock. The clock moves in the same turn as the key change, so the first
    // step of the back-off (at 1 minute) cannot read first.
    @Test func theKeyWindowReadsAgainWhileAWarningShows() async throws {
        let clock = ManualClock()
        try await withShell(clock: clock) { scope in
            let shell = scope.shell
            await scope.services.start()
            await waitUntil { shell.live.status != nil && shell.live.version != nil }
            await shell.live.firstReads?.value
            #expect(shell.live.warning)
            shell.window.onKeyChange?(true)
            #expect(shell.live.retryReadTask == nil)
            clock.advance(by: LiveRetry.focusGap)
            shell.window.onKeyChange?(true)
            let read = try #require(shell.live.retryReadTask)
            await read.value
        }
    }

    // A test home that asks for it (BIFROST_TEST_SETUP=1) gets the Setup dialog at the start:
    // the setup is not done, and the state of Live details is unknown.
    @Test func aTestHomeThatAsksForTheSetupDialogGetsItAtTheStart() async throws {
        try await withShell(environment: [SetupDialog.testKey: "1"]) { scope in
            await scope.services.start()
            await waitUntil { scope.shell.dialogs.isOpen }
            #expect(scope.shell.dialogs.isOpen)
        }
    }

    // With no claude, the live model gets no controls and the bundled skills folder: both
    // sections say that claude was not found, and Settings > Skills still lists the skills.
    @Test func withNoClaudeTheLiveModelListsTheBundledSkills() async throws {
        try await withShell(noClaude: true) { scope in
            let live = scope.shell.live
            await scope.services.start()
            await waitUntil { live.skillsStatus?.skills.isEmpty == false }
            #expect(live.status?.error == "claude was not found.")
            #expect(live.skillsStatus?.skills.count == 8)
            let found = await scope.shell.runPluginAction(.install, skills: false)
            #expect(found == "claude was not found.")
        }
    }

    // The quit stops the live model: no action runs after it. The test port gives the text of
    // the failure.
    @Test func theQuitStopsTheLiveModel() async throws {
        try await withShell { scope in
            let shell = scope.shell
            await scope.services.start()
            await waitUntil { shell.live.status != nil }
            shell.detach()
            let stopped = "Bifrost stopped the Claude Code command."
            #expect(await shell.runPluginAction(.install, skills: false) == stopped)
            #expect(await shell.runPluginAction(.disable, skills: true) == stopped)
        }
    }

    // With no claude, the services make no Reviews part, and the panel says that Claude Code is
    // missing while Watch GitHub is on.
    @Test func withNoClaudeTheReviewsPanelSaysWhy() async throws {
        try await withShell(noClaude: true) { scope in
            let services = scope.services
            await services.start()
            #expect(services.sessions.status == .claudeNotFound && services.reviews == nil)
            let settings = try #require(services.settings)
            #expect(scope.shell.reviews.links.snapshot().phase == .off)
            _ = try await settings.edit { $0.reviewsWatch = true }
            #expect(scope.shell.reviews.links.snapshot().phase == .noClaude)
        }
    }

    // The shell joins Reviews to the window: the notifications of Reviews read the focus of the
    // alerts (a headless window counts as focused), a click on one shows the window and opens the
    // Reviews panel, and the confirms of the automatic comment handling, of the merge conflicts
    // and of the failing CI in Settings reach the Reviews part, which records each consent. A
    // turn-off of Watch GitHub closes the Review panel and the Proposals panel.
    @Test func theShellJoinsReviewsToTheWindow() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let services = scope.services
            await services.start()
            let parts = try #require(services.reviews)
            #expect(services.reviewsFocused())
            shell.window.window.close()
            services.onReviewsClick()
            #expect(shell.window.isOpen)
            #expect(shell.layout.layout.topFrame?.active == .reviews)
            let settings = try #require(services.settings)
            _ = try await settings.edit { $0.reviewsWatch = true }
            #expect(await waitUntil { parts.store != nil })
            await parts.settled()
            #expect(parts.autoFixConsent == false)
            _ = try await settings.edit { $0.reviewsAutoFix = true }
            shell.settingsLinks().reviews.confirmAutoFix()
            await parts.settled()
            #expect(parts.autoFixConsent == true)
            _ = try await settings.edit {
                $0.reviewsResolveConflicts = true
                $0.reviewsFixCI = true
            }
            #expect(parts.conflictConsent == nil && parts.ciConsent == nil)
            shell.settingsLinks().reviews.confirmResolveConflicts()
            #expect(parts.conflictConsent == true && parts.ciConsent == nil)
            shell.settingsLinks().reviews.confirmFixCI()
            #expect(parts.ciConsent == true)
            let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
            shell.reviews.draft.open(pr)
            shell.reviews.proposals.open(pr)
            #expect(shell.layout.layout.frame(of: .reviewDraft) != nil)
            #expect(shell.layout.layout.frame(of: .answer) != nil)
            _ = try await settings.edit { $0.reviewsWatch = false }
            #expect(await waitUntil { parts.store == nil })
            #expect(shell.layout.layout.frame(of: .reviewDraft) == nil)
            #expect(shell.layout.layout.frame(of: .answer) == nil)
            #expect(shell.reviews.draft.flow == nil && shell.reviews.proposals.flow == nil)
            await shell.reviews.draft.task?.value
            await parts.closeForQuit().value
        }
    }

    // The quit waits for the close of the Reviews store: when done runs, the store is closed and
    // its lock is free. The store is in the test home.
    @Test func theQuitWaitsForTheCloseOfTheReviewsStore() async throws {
        try await withShell { scope in
            let services = scope.services
            await services.start()
            let parts = try #require(services.reviews)
            let settings = try #require(services.settings)
            _ = try await settings.edit { $0.reviewsWatch = true }
            #expect(await waitUntil { parts.store != nil })
            await parts.settled()
            await withCheckedContinuation { done in scope.shell.quit { done.resume() } }
            #expect(parts.store == nil && parts.watcher == nil)
            let layout = ReviewsLayout(folder: services.sharedState.reviewsFolder)
            #expect(layout.folder.path.hasPrefix(scope.fake.home.path))
            let again = try await ReviewsStore.open(layout: layout, log: Recorder<StoreEvent>())
            await again.close().value
        }
    }

    // The quit closes the store of the Daily update at once, beside the other closes: its last
    // save ends and its lock is free when the quit ends.
    @Test func theQuitClosesTheDailyUpdateStore() async throws {
        try await withShell { scope in
            let services = scope.services
            await services.start()
            #expect(await waitUntil { scope.shell.dailyUpdate.service != nil })
            await withCheckedContinuation { done in scope.shell.quit { done.resume() } }
            #expect(scope.shell.dailyUpdate.service == nil)
            let layout = services.dailyLayout
            #expect(layout.folder.path.hasPrefix(scope.fake.home.path))
            let lock = try FileLock.take(layout.lockFile)
            lock.release()
        }
    }

    // The end of each update cycle and the stop of the automatic checks reach the Performance
    // monitor through the health log: three failed cycles give a reason, and the stop ends it.
    @Test func theUpdateCyclesReachThePerformanceMonitor() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let reason = "Bifrost couldn't check for updates 3 times in a row."
            let reasons = { shell.performance.monitor.snapshot.reasons.map(\.text) }
            for _ in 1...3 { shell.updateCycleEnded(ok: false) }
            #expect(await waitUntil { reasons().contains(reason) })
            shell.updateChecksStopped()
            #expect(await waitUntil { !reasons().contains(reason) })
        }
    }

    // MARK: - The session actions

    // When the services found claude, the shell makes the action runner and links it to the
    // keys, the side bar, the Overviews and the Selected Item panel, whose frame of the default
    // layout gets its body. The labels of the side bar follow a change of the settings. The
    // command files of an earlier run leave the run folder.
    @Test func theRunnerLinksTheActionsOfTheWindow() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let run = scope.plan.runFolder.path
            try FileManager.default.createDirectory(
                atPath: run, withIntermediateDirectories: true)
            let old = "\(run)/attach-abcd1234.command"
            try "old\n".write(toFile: old, atomically: false, encoding: .utf8)
            let frame = try #require(shell.layout.layout.frame(of: .selectedItem))
            #expect(shell.canvas.frameView(frame.id)?.shownBody is WaitingPanel)
            #expect(shell.runner == nil)
            #expect(!shell.sideBar.globalState(.newSession).enabled)
            await scope.services.start()
            await waitUntil { shell.runner != nil }
            let runner = try #require(shell.runner)
            #expect(shell.commands.runner === runner)
            #expect(shell.sideBar.runner === runner)
            #expect(shell.sideBar.globalState(.newSession).enabled)
            #expect(shell.canvas.frameView(frame.id)?.shownBody is SelectedItemPanel)
            // A double-click on a row of the Overview runs Open: the chat of the row opens.
            await waitUntil { runner.row(FakeClaude.alpha.sessionId) != nil }
            shell.overviews.open(FakeClaude.alpha.sessionId)
            let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
            #expect(shell.layout.layout.frame(of: .chat(alpha)) != nil)
            await waitUntil { !FileManager.default.fileExists(atPath: old) }
            #expect(shell.sideBar.labels == .plain)
            let store = try #require(scope.services.settings)
            _ = try await store.edit { $0.labels = .space }
            #expect(shell.sideBar.labels == .space)
        }
    }

    // A click on a box notification selects the row and runs Open through the action runner
    // (RunPlan.notifiedOpenStep), not through the open of the Overviews. A click before the list
    // loads waits for the row, and a click on a session that the loaded list does not have opens
    // nothing.
    @Test func aClickOnABoxNotificationOpensTheSessionThroughTheRunner() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.alerts.open(alpha.text)
            #expect(shell.layout.layout.frame(of: .chat(alpha)) == nil)
            await scope.services.start()
            await waitUntil { shell.layout.layout.frame(of: .chat(alpha)) != nil }
            #expect(shell.runner != nil)
            #expect(shell.selection.selectedId == alpha.text)
            var overviewOpens: [String] = []
            shell.overviews.open = { overviewOpens.append($0) }
            shell.layout.apply(.close(.chat(alpha)))
            shell.selection.selectedId = nil
            shell.alerts.open(alpha.text)
            #expect(shell.layout.layout.frame(of: .chat(alpha)) != nil)
            #expect(shell.selection.selectedId == alpha.text)
            #expect(overviewOpens.isEmpty)
            // A session that left the list: the click opens and selects nothing.
            let gone = "5a0e0009-0000-4000-8000-000000000009"
            let frames = shell.layout.layout.frames.count
            shell.alerts.open(gone)
            #expect(shell.selection.selectedId == alpha.text)
            #expect(shell.layout.layout.frames.count == frames)
        }
    }

    // The actions of the test port run through the runner: Rename saves the name of the request
    // in the Rename dialog, a confirmation with no confirm answers no and runs nothing, and an
    // action that is off gives its reason. The state gives the lines, the dialog and the
    // selection.
    // The Rename dialog has a SwiftUI text field (SharedFieldEditor).
    @Test(.sharedFieldEditor) func theTestPortRunsAnActionAndAnswersItsDialogs() async throws {
        try await withShell { scope in
            let shell = scope.shell
            #expect(
                await shell.runTestAction(
                    TestAction(.global(.resumeAll))) == "the session actions need claude")
            try scope.fake.setAgents([FakeClaude.alpha, FakeClaude.gamma])
            await scope.services.start()
            await waitUntil { shell.runner?.row(FakeClaude.gamma.sessionId) != nil }
            let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
            let gamma = try #require(SessionID(FakeClaude.gamma.sessionId))
            let rename = TestAction(.session(.rename, alpha), name: "renamed")
            #expect(await shell.runTestAction(rename) == nil)
            #expect(shell.runner?.row(alpha.text)?.name == "renamed")
            let runs = scope.fake.commandRuns()
            // gamma works, so its Stop asks first. With no confirm, the answer is no, and no
            // claude command runs. The registry reads the session list at its own times, so the
            // check leaves out those reads.
            #expect(await shell.runTestAction(TestAction(.session(.stop, gamma))) == nil)
            #expect(scope.fake.commandRuns() == runs)
            #expect(!shell.dialogs.isOpen)
            // Resume all has no parked row to resume.
            let runner = try #require(shell.runner)
            let reason = await shell.runTestAction(TestAction(.global(.resumeAll)))
            #expect(reason != nil)
            #expect(reason == ActionModel.globalState(.resumeAll, runner.globalContext).reason)
            let state = shell.actionsState
            #expect(state["dialog"] == .bool(false))
            #expect(state["error"] == .null)
            #expect(state["running"] == .array([]))
            #expect(state["selected"] == .null)
        }
    }

    // MARK: - The Fixed layout

    // Panels, Fixed, Panels with two chats in frames and the first one picked. Fixed takes the
    // window and the picked chat's body, whose terminal gets the focus, also again on a click of
    // its row, and nothing done in Fixed touches the panel layout, Settings included. Back in
    // Panels with no tab left in the middle, the layout is the same, each frame shows its own body
    // again, each session has one terminal and the top frame's chat has the focus. A pick after
    // that, with Fixed out of the window, takes no body from a frame.
    @Test func aSwitchToFixedKeepsThePanelLayoutAndComesBack() async throws {
        try await withShell { scope in
            let shell = scope.shell
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 2 }
            let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
            let beta = try #require(SessionID(FakeClaude.beta.sessionId))
            shell.layout.apply(.open(.chat(alpha)))
            shell.layout.apply(.open(.chat(beta)))
            shell.selection.selectedId = alpha.text
            let snapshot = shell.layout.layout.snapshot
            let alphaFrame = try #require(shell.layout.layout.frame(of: .chat(alpha)))
            let betaFrame = try #require(shell.layout.layout.frame(of: .chat(beta)))
            let alphaBody = try #require(shell.chats.terminal(alpha.text)?.body)
            let betaBody = try #require(shell.chats.terminal(beta.text)?.body)

            shell.setLayoutMode(.fixed)
            let view = try #require(shell.fixedView)
            #expect(shell.canvas.isHidden)
            #expect(scope.uiStore.state.layoutMode == .fixed)
            #expect(shell.layout.router === shell.fixed)
            #expect(alphaBody.isDescendant(of: view))
            #expect(shell.chats.sessionIds == [alpha.text])
            #expect(shell.chats.focusedSession == alpha.text)
            // A click on the row that's already picked gives its chat the focus back.
            _ = shell.window.window.makeFirstResponder(nil)
            shell.fixed.pick(alpha.text)
            #expect(shell.chats.focusedSession == alpha.text)
            // The row menu counts the picked chat as the open one, not beta's hidden frame.
            await waitUntil { shell.runner != nil }
            let runner = try #require(shell.runner)
            #expect(runner.context(alpha.text).chatOpen)
            #expect(!runner.context(beta.text).chatOpen)
            shell.layout.apply(.open(.settings))
            #expect(shell.layout.layout.snapshot == snapshot)
            #expect(shell.fixed.front == .panel(.settings))
            #expect(shell.chats.focusedSession == nil)
            // Closing the Settings tab brings the chat and its focus back.
            shell.layout.apply(.close(.settings))
            #expect(shell.chats.focusedSession == alpha.text)

            shell.setLayoutMode(.panels)
            #expect(shell.layout.router == nil)
            #expect(!shell.canvas.isHidden)
            #expect(view.superview == nil)
            #expect(scope.uiStore.state.layoutMode == .panels)
            #expect(shell.layout.layout.snapshot == snapshot)
            #expect(scope.uiStore.state.current == snapshot)
            let alphaView = try #require(shell.canvas.frameView(alphaFrame.id))
            let betaView = try #require(shell.canvas.frameView(betaFrame.id))
            #expect(alphaBody.isDescendant(of: alphaView))
            #expect(betaBody.isDescendant(of: betaView))
            #expect(shell.chats.sessionIds == [alpha.text, beta.text].sorted())
            #expect(shell.chats.focusedSession == beta.text)

            // Back in Panels the model still follows the selection, but the shell ignores it, so
            // a pick of alpha neither moves a body nor takes the focus from beta. The model last
            // told of alpha, so beta goes first to make alpha's pick a change it tells about.
            shell.fixed.pick(beta.text)
            shell.fixed.pick(alpha.text)
            shell.fixedView?.update()
            #expect(shell.chats.focusedSession == beta.text)
            #expect(alphaBody.isDescendant(of: alphaView))
            #expect(betaBody.isDescendant(of: betaView))
            #expect(shell.chats.sessionIds == [alpha.text, beta.text].sorted())
        }
    }

    // A start with Fixed saved opens in Fixed only after the start layout went into the panel
    // layout, so the store keeps the default layout rather than an empty one. The view lays out
    // at once, so its model has the width, and the dialogs sit over its columns.
    @Test func aStartWithFixedSavedOpensInFixed() async throws {
        try await withShell(layoutMode: .fixed) { scope in
            let shell = scope.shell
            let view = try #require(shell.fixedView)
            #expect(shell.layout.router === shell.fixed)
            #expect(shell.canvas.isHidden && shell.canvas.isSuspended)
            #expect(view.window === shell.window.window)
            #expect(shell.fixed.width > 0)
            #expect(shell.dialogs.view.superview === view)
            let overview = try #require(shell.layout.layout.frame(of: .overview(1)))
            #expect(overview.rect == WindowLayoutModel.overviewRect)
            #expect(shell.layout.layout.frame(of: .selectedItem) != nil)
            #expect(scope.uiStore.state.current == shell.layout.layout.snapshot)
            #expect(shell.settingsLinks().layoutMode() == .fixed)
            shell.setLayoutMode(.panels)
            #expect(shell.layout.router == nil && !shell.canvas.isHidden)
            #expect(shell.canvas.frameView(overview.id) != nil)
        }
    }

    // A settings change in Fixed reaches the suspended canvas, which mustn't pull a body back
    // into its frame: the picked chat and Reviews, which frames hold too, stay in the columns.
    @Test func aSettingsChangeInFixedKeepsTheBodiesInTheColumns() async throws {
        try await withShell { scope in
            let shell = scope.shell
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 2 }
            let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.layout.apply(.open(.chat(alpha)))
            shell.layout.apply(.open(.reviews))
            shell.selection.selectedId = alpha.text
            shell.setLayoutMode(.fixed)
            let view = try #require(shell.fixedView)
            #expect(shell.fixed.rightShows)
            let chat = try #require(shell.chats.terminal(alpha.text)?.body)
            let reviews = shell.bodies.body(for: .reviews)
            #expect(chat.isDescendant(of: view.middleBox))
            #expect(reviews.isDescendant(of: view.rightBoxes[0]))
            var settings = BifrostSettings.Settings()
            settings.interfaceScale = 110
            shell.apply(settings)
            #expect(shell.canvas.metrics.interfaceScale == 110)
            #expect(chat.isDescendant(of: view.middleBox))
            #expect(reviews.isDescendant(of: view.rightBoxes[0]))
        }
    }

    // The dialog layer moves with the layout, and whoever holds it lets go first, so after a
    // round trip it still sits on top of the canvas. A dialog in Fixed shows over the columns.
    // The view is made once.
    @Test func theDialogLayerMovesWithTheMode() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let layer = shell.dialogs.view
            #expect(layer.superview === shell.canvas)
            // A switch to the layout the window already shows does nothing: the layer stays put
            // and the top frame's chat doesn't take the focus.
            let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.layout.apply(.open(.chat(alpha)))
            _ = shell.window.window.makeFirstResponder(nil)
            #expect(shell.chats.focusedSession == nil)
            shell.setLayoutMode(.panels)
            #expect(shell.chats.focusedSession == nil)
            #expect(layer.superview === shell.canvas)
            #expect(shell.canvas.subviews.last === layer)
            shell.setLayoutMode(.fixed)
            let view = try #require(shell.fixedView)
            #expect(shell.canvas.dialogLayer == nil)
            #expect(view.dialogLayer === layer)
            #expect(view.subviews.last === layer)
            let text = ConfirmText(title: "Reset all keys", body: "b", confirm: "Reset all keys")
            let answer = Task { await shell.dialogs.confirm(text, openFolder: nil, onBusy: {}) }
            await waitUntil { shell.dialogs.isOpen }
            #expect(layer.superview === view)
            shell.dialogs.escape()
            #expect(await answer.value == false)
            shell.setLayoutMode(.panels)
            #expect(view.dialogLayer == nil)
            #expect(shell.canvas.dialogLayer === layer)
            #expect(shell.canvas.subviews.last === layer)
            shell.setLayoutMode(.fixed)
            #expect(shell.fixedView === view)
            #expect(layer.superview === view)
            shell.setLayoutMode(.panels)
            #expect(layer.superview === shell.canvas)
        }
    }

    // The Layout row's link reads the mode in the UI store and asks the shell to switch on the
    // next turn, so the click never lets go of the body it came from. Settings stays open across
    // a switch both ways: on top of the panels it comes along into the middle, where Esc and
    // Cmd+F still count it as on top, and back in Panels its frame is on top again. After a start
    // in Fixed no frame holds the middle's tabs, so leaving opens each as a panel with its body,
    // the front one last. A switch to the layout the window shows changes nothing.
    @Test func theLayoutLinkFollowsTheShell() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            let store = await SettingsStore.open(file: folder.url.appending(path: "settings.json"))
            let model = SettingsModel(
                store: store, layout: shell.layout, links: shell.settingsLinks())
            let links = model.links
            #expect(links.layoutMode() == .panels)
            shell.layout.apply(.open(.settings))
            #expect(model.settingsOnTop && shell.commands.settingsOnTop)
            links.requestLayoutMode(.fixed)
            #expect(shell.layout.router == nil)
            #expect(await waitUntil { shell.layout.router === shell.fixed })
            #expect(links.layoutMode() == .fixed)
            #expect(shell.fixed.opened == [.settings])
            #expect(shell.fixed.front == .panel(.settings))
            #expect(model.settingsOnTop && shell.commands.settingsOnTop)
            shell.setLayoutMode(.fixed)
            #expect(shell.fixed.opened == [.settings])
            shell.fixed.showFront(.chat)
            #expect(!model.settingsOnTop && !shell.commands.settingsOnTop)
            links.requestLayoutMode(.panels)
            #expect(await waitUntil { shell.layout.router == nil })
            #expect(links.layoutMode() == .panels)
            #expect(scope.uiStore.state.layoutMode == .panels)
            #expect(shell.fixed.opened.isEmpty)
            #expect(shell.layout.layout.topFrame?.active == .settings)
            #expect(model.settingsOnTop && shell.commands.settingsOnTop)
            #expect(store.settings == BifrostSettings.Settings())
        }
        try await withShell(layoutMode: .fixed) { scope in
            let shell = scope.shell
            let links = shell.settingsLinks()
            #expect(links.layoutMode() == .fixed)
            shell.layout.apply(.open(.settings))
            shell.layout.apply(.open(.eventLog))
            shell.fixed.showFront(.panel(.settings))
            #expect(shell.layout.layout.frame(of: .settings) == nil)
            let settingsBody = try #require(shell.settingsPanels.body(for: .settings))
            links.requestLayoutMode(.panels)
            #expect(await waitUntil { shell.layout.router == nil })
            // Every tab comes back as a panel with the body it had, the front one on top.
            #expect(shell.layout.layout.frame(of: .eventLog) != nil)
            #expect(shell.layout.layout.topFrame?.active == .settings)
            #expect(shell.commands.settingsOnTop)
            let frame = try #require(shell.layout.layout.frame(of: .settings))
            #expect(shell.canvas.frameView(frame.id)?.shownBody === settingsBody)
        }
    }
}
