import AppKit
import BifrostDailyUpdate
import BifrostHealth
import BifrostReviews
import BifrostTestSupport
import Foundation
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
@testable import BifrostReviewsUI
@testable import BifrostSessions
@testable import BifrostSettings
@testable import BifrostWindows
@testable import Heimdall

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
private final class ShellScope: ModuleScope {
    let fake: FakeClaude
    let engine = FakeSpeechEngine()
    let services: AppServices
    let plan: StartPlan
    let uiStore: UIStateStore
    let windowStore: WindowStateStore
    let shell: Shell
    // The code host and the folder watcher a build with the module host gets, which never reach
    // GitHub or FSEvents.
    let parts = RecordingParts()
    // Holds back a save of one of the stores of the services.
    let slowSave = SlowSave()
    // The presentation options that the window asks for. The test never changes the menu bar.
    var presentations: [NSApplication.PresentationOptions] = []

    // environment: the env of the start, for example the key that asks for the Setup dialog.
    // noClaude: the PATH of the services has no claude. clock: the clock of the services.
    // livePlugin: the plugin list of claude has Live details on (LivePluginRunner). moduleHost:
    // the module host of the start, which no test runs. notifier: the notifier of the services,
    // else the recorder. poller: the account usage poller of the services, else none. The module
    // job folders go in the fake's folder, never the real temporary folder. layoutMode: the layout
    // saved in ui-state.json before the shell is made. headless false gives a test home's normal
    // window, whose show is a no-op here, so it shows without ever becoming key. starting changes
    // the start before the shell is made from it, as the app does to lock the modules' files.
    init(
        environment: [String: String] = [:], noClaude: Bool = false,
        clock: any Clock<Duration> = ContinuousClock(), livePlugin: Bool = false,
        moduleHost: String? = nil, notifier: (any Notifier)? = nil, poller: AccountPoller? = nil,
        layoutMode: LayoutMode = .panels, headless: Bool = true,
        starting: @MainActor (Shell.Start, AppServices) async throws -> Shell.Start = { start, _ in
            start
        }
    ) async throws {
        UITestApp.prepare()
        fake = try FakeClaude()
        let plan = try StartPlan.inHome(of: fake)
        self.plan = plan
        services = try AppServices.make(
            plan, fake: fake, engine: engine, noClaude: noClaude,
            runner: livePlugin ? LivePluginRunner(fake.runner, claude: fake.claude) : nil,
            clock: clock, notifier: notifier, poller: poller, saveSteps: slowSave.steps)
        await services.openUIStores()
        let uiStore = try #require(services.uiState)
        let windowStore = try #require(services.windowState)
        self.uiStore = uiStore
        self.windowStore = windowStore
        uiStore.change { $0.layoutMode = layoutMode }
        let temporary = URL(filePath: fake.folder.appending("tmp"), directoryHint: .isDirectory)
        let start = Shell.Start(
            title: "Bifrost Dev", testHome: true, headless: headless, debugBuild: false,
            environment: environment, moduleHost: moduleHost, temporaryFolder: temporary)
        shell = Shell(
            start: try await starting(start, services), services: services, uiStore: uiStore,
            windowStore: windowStore, keys: KeyMap.defaults, moduleParts: parts.moduleParts,
            menu: { _ in })
        shell.window.setPresentation = { [unowned self] in presentations.append($0) }
        // A test never orders a window front.
        shell.window.present = { _, _ in }
        shell.show()
    }

    var home: URL { fake.home }
    var modules: ShellModules { shell.modules }
    // The shell as the app's test port has it.
    var port: ShellTestPort { ShellTestPort(shell) }

    func setDeveloperMode(_ on: Bool) {
        var settings = BifrostSettings.Settings()
        settings.developerMode = on
        shell.apply(settings)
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
        // The module hub and Heimdall's core open their stores in the background, and an open
        // makes the Modules folder, so the scope waits for both opens.
        await shell.modules.hub.waitForOpen()
        await shell.modules.hub.waitForWrites()
        shell.window.window.close()
        services.stop()
        await services.usageAlertsSave?.value
        await fake.runner.close(within: .seconds(10))
        let saved = await waitUntil { self.services.registry?.isSaving != true }
        if !saved { Issue.record("A save of the registry store did not end.") }
        await uiStore.saveNow()
        await windowStore.update()
        await services.unsentText?.saveNow()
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

// A Keychain read that the user refuses. It runs no program.
private struct RefusedLogin: CommandRunner {
    func run(_ command: Command) async -> ExecResult { ExecResult(.exited(51)) }
}

// Account answers whose spend of extra usage credits goes up with each fetch.
private final class RisingSpend: UsageFetcher {
    private let count = Mutex(0)

    func fetch(token: String, timeout: Duration) async -> UsageResponse? {
        let spent = count.withLock { count in
            count += 100
            return count
        }
        return UsageResponse(
            status: 200,
            body: Data(
                """
                {"seven_day":{"utilization":40,"resets_at":"2100-01-07T00:00:00+00:00"},\
                "extra_usage":{"is_enabled":true,"used_credits":\(spent),"currency":"USD"}}
                """.utf8))
    }
}

// Makes the saves of one file slow, so a quit that doesn't wait for it is over before the file has
// anything new.
private final class SlowSave: Sendable {
    private static let delay = 0.4
    private let file = Mutex<String?>(nil)
    private let held = Mutex<(file: String, gate: TestGate)?>(nil)
    // The first slow save has begun.
    let began = TestSignal()

    var steps: WriteSteps {
        let system = WriteSteps.system
        return WriteSteps(
            sync: system.sync,
            rename: { [self] from, to in
                if file.withLock({ $0 }) == to {
                    began.send()
                    Thread.sleep(forTimeInterval: Self.delay)
                }
                let gate = held.withLock { $0?.file == to ? $0?.gate : nil }
                gate?.passBlocking()
                try system.rename(from, to)
            })
    }

    func slow(_ url: URL) { file.withLock { $0 = url.path(percentEncoded: false) } }

    // The next saves of the file wait at the gate.
    func hold(_ url: URL, at gate: TestGate) {
        held.withLock { $0 = (url.path(percentEncoded: false), gate) }
    }
}

// The stores whose wait at a quit no other test covers.
private enum QuitSave: CaseIterable {
    case settings, sessions, window, usageAlerts, eventLog
}

// Run the body with a new scope, then finish the scope, also when the body throws.
@MainActor
private func withShell(
    environment: [String: String] = [:], noClaude: Bool = false,
    clock: any Clock<Duration> = ContinuousClock(), livePlugin: Bool = false,
    moduleHost: String? = nil, notifier: (any Notifier)? = nil, poller: AccountPoller? = nil,
    layoutMode: LayoutMode = .panels, headless: Bool = true,
    starting: @MainActor (Shell.Start, AppServices) async throws -> Shell.Start = { start, _ in
        start
    },
    _ body: (ShellScope) async throws -> Void
) async throws {
    let scope = try await ShellScope(
        environment: environment, noClaude: noClaude, clock: clock, livePlugin: livePlugin,
        moduleHost: moduleHost, notifier: notifier,
        poller: poller, layoutMode: layoutMode, headless: headless,
        starting: starting)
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
    // The window gives New session its trust panel with Watch GitHub off, in Panels and in Fixed.
    // The fake claude refuses each start with the words of 2.1.356, and as a trust run it ends at
    // once. So the start runs a second time and its reason shows.
    @Test(arguments: [LayoutMode.panels, .fixed])
    func anUntrustedFolderAsksInTheTrustPanel(mode: LayoutMode) async throws {
        try await withShell(layoutMode: mode) { scope in
            let folder = scope.fake.folder.realPath
            try scope.fake.setStart(
                "Workspace not trusted. Run `claude` in \(folder) once and accept the trust "
                    + "prompt, then retry.")
            await scope.services.start()
            await waitUntil { scope.shell.runner != nil }
            let runner = try #require(scope.shell.runner)
            let spec = try NewSessionSpec.check(
                cwd: folder, name: "bifrost-test-n", model: .standard, permissionMode: nil,
                prompt: "Look into it", worktree: false
            ).get()
            try await runner.starter.beginSession(spec)
            await waitUntil { runner.messages.error != nil }
            expectEqual(
                runner.messages.error,
                SessionStarter.startFailedText(name: spec.name, .trust(dir: folder)))
            expectEqual(scope.fake.commandRuns().filter { $0.hasPrefix("--bg ") }.count, 2)
            #expect(runner.starter.starting.isEmpty)
            #expect(!scope.shell.trust.isAsking)
            expectEqual(runner.unsent.promptToShow(), "Look into it")
        }
    }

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
            expectEqual(scope.shell.chats.sessionIds, [FakeClaude.alpha.sessionId])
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
            expectEqual(frame?.rect, WindowLayoutModel.overviewRect)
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
            shell.layout.apply(.ownPanel(.chat(id)))
            let frame = try #require(shell.layout.layout.frame(of: .chat(id)))
            let view = try #require(shell.canvas.frameView(frame.id))
            let terminal = try #require(shell.chats.terminal(id.text))
            #expect(terminal.body.isDescendant(of: view))
            #expect(terminal.body.panelSize != nil)
            expectEqual(scope.uiStore.state.current, shell.layout.layout.snapshot)
            // A close of the panel: the frame and the chat go, and the store keeps the layout.
            shell.layout.apply(.close(.chat(id)))
            #expect(shell.canvas.frameView(frame.id) == nil)
            #expect(shell.chats.terminal(id.text) == nil)
            expectEqual(scope.uiStore.state.current, shell.layout.layout.snapshot)
        }
    }

    // The test port gives the tiles of each open Overview, with their rows in their order.
    @Test func theTestPortShowsTheTilesOfAnOpenOverview() async throws {
        try await withShell { scope in
            let agents = [FakeClaude.gamma, FakeClaude.alpha, FakeClaude.beta]
            try scope.fake.setAgents(agents)
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 3 }
            func tile(_ name: String, _ agents: [FakeClaude.Agent]) -> JSONValue {
                let rows = agents.map { agent -> JSONValue in
                    ["id": .string(agent.sessionId), "name": .string(agent.name)]
                }
                return ["tile": .string(name), "rows": .array(rows)]
            }
            let tiles = [
                tile("working", [FakeClaude.beta, FakeClaude.gamma]),
                tile("idle", [FakeClaude.alpha]),
            ]
            expectEqual(
                scope.port.overviewsState,
                .array([["panel": "overview:1", "tiles": .array(tiles)]]))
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
            expectEqual(scope.shell.canvas.metrics.interfaceScale, 120)
            expectEqual(scope.shell.sideBar.interfaceScale, 120)
            settings.interfaceScale = 100
            scope.shell.apply(settings)
            expectEqual(scope.shell.canvas.metrics.interfaceScale, 100)
        }
    }

    // Settings gets its model and its window when the settings store opens, linked to the window
    // and the services. An open before that waits for it, and the last one counts. The test port
    // changes the settings with a patch, in one edit of the store, and a refused patch changes
    // nothing.
    @Test func settingsOpensOnceTheStoreIsThere() async throws {
        try await withShell { scope in
            let shell = scope.shell
            shell.layout.apply(.open(.settings))
            shell.openHelp(.shortcuts)
            #expect(shell.layout.layout.frame(of: .settings) == nil)
            #expect(shell.settingsModel == nil && shell.settingsWindow == nil)
            expectEqual(scope.port.settingsState, .null)
            let notOpen = await scope.port.changeSettings(["interfaceScale": 120])
            expectEqual(notOpen, SettingsPatchRefusal.notOpen.message)
            await scope.services.start()
            await waitUntil { shell.settingsModel != nil }
            let model = try #require(shell.settingsModel)
            let store = try #require(scope.services.settings)
            #expect(model.store === store)
            #expect(model.opens == 1 && model.navigator.page == .keyboard)
            #expect(shell.waitingSettings == nil)
            #expect(model.links.appFinder != nil)

            #expect(await scope.port.changeSettings(["interfaceScale": 120]) == nil)
            expectEqual(store.settings.interfaceScale, 120)
            expectEqual(scope.port.settingsState.object?["interfaceScale"], 120)
            let saved = try Data(contentsOf: scope.plan.settingsFile)
            // Cmd+L is the key of Event log.
            let conflict = await scope.port.changeSettings(["keys": ["close-panel:mod": "Mod+L"]])
            expectEqual(conflict, "Two actions can't share the same key.")
            try expectEqual(Data(contentsOf: scope.plan.settingsFile), saved)
            let key = await scope.port.changeSettings(["keys": ["close-panel:mod": "Mod+Shift+K"]])
            #expect(key == nil)
            expectEqual(store.settings.keys, ["close-panel:mod": "Mod+Shift+K"])
        }
    }

    // The small Bifrost in Settings has what's chosen, and rests while another page shows.
    @Test func theSmallBifrostShowsWhatIsChosen() async throws {
        try await withShell { scope in
            let shell = scope.shell
            await scope.services.start()
            await waitUntil { shell.settingsModel != nil }
            shell.openSettings(SettingsTarget(SettingsPage.appearance), from: nil)
            let content = try #require(shell.settingsWindow?.window.contentView)
            content.layoutSubtreeIfNeeded()
            await waitUntil {
                firstView(LayoutPreviewView.self, in: content)?.timer.isRunning == true
            }
            let preview = try #require(firstView(LayoutPreviewView.self, in: content))
            let look = OverviewLook(style: .tabs, position: .side)
            try await scope.services.settings?.edit { $0.overview = look }
            await waitUntil { preview.scene.choice.overview == look }
            shell.settingsModel?.links.requestLayoutMode(.fixed)
            await waitUntil { preview.scene.choice.mode == .fixed }
            shell.settingsModel?.navigator.pick(.alerts)
            await waitUntil { !preview.timer.isRunning }
        }
    }

    // What Appearance looks like with each choice, in .build/pictures, for somebody to look at.
    // Taking a picture takes the view out of its window, so each has a window of its own.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func picturesOfAppearance() async throws {
        let tabs = TabsPosition.allCases.flatMap { position in
            TabsSize.allCases.map { OverviewLook(style: .tabs, position: position, size: $0) }
        }
        var choices = tabs.map {
            ("\($0.position.rawValue)-\($0.size.rawValue)", LayoutMode.panels, $0)
        }
        choices += [("tiles", .panels, OverviewLook()), ("fixed", .fixed, OverviewLook())]
        // The same in the smallest window.
        choices += choices.map { ("small-\($0.0)", $0.1, $0.2) }
        for (name, mode, look) in choices {
            try await withShell(layoutMode: mode) { scope in
                let folder = try TemporaryFolder()
                defer { folder.remove() }
                let store = await SettingsStore.open(
                    file: folder.url.appending(path: "settings.json"))
                try await store.edit { $0.overview = look }
                let model = SettingsModel(store: store, links: scope.shell.settingsLinks())
                let settings = SettingsWindow(model: model, remembers: false) { _ in }
                defer { settings.window.close() }
                model.open()
                model.navigator.pick(.appearance)
                settings.refresh()
                if name.hasPrefix("small") {
                    settings.window.setContentSize(SettingsWindow.minSize)
                }
                let view = try #require(settings.window.contentView)
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .seconds(1))
                view.layoutSubtreeIfNeeded()
                let image = try #require(
                    Snapshot.image(of: view, background: ThemeTokens.bg.nsColor))
                let pictures = try Repo.root().appending(path: ".build/pictures")
                try FileManager.default.createDirectory(
                    at: pictures, withIntermediateDirectories: true)
                try Snapshot.png(image)?.write(
                    to: pictures.appending(path: "appearance-\(name).png"))
            }
        }
    }

    // A login item that waits for the approval gives the note of Start at login. An open of
    // Settings reads the login item again: before the approval the note stays, and after the
    // approval in System Settings it clears.
    @Test func anOpenOfSettingsClearsTheLoginNoteAfterTheApproval() async throws {
        try await withShell { scope in
            let loginItem = WaitingLoginItem()
            await scope.services.start(loginItem: loginItem)
            #expect(await waitUntil { scope.shell.settingsModel != nil })
            let model = try #require(scope.shell.settingsModel)
            let store = try #require(scope.services.settings)
            try await store.edit { $0.startAtLogin = true }
            #expect(await waitUntil { model.links.loginItemProblem() == .needsApproval })
            model.links.onOpen()
            expectEqual(model.links.loginItemProblem(), .needsApproval)
            loginItem.isOn = true
            model.links.onOpen()
            #expect(model.links.loginItemProblem() == nil)
            #expect(store.settings.startAtLogin)
        }
    }

    // A refused Keychain read stops the polls of account usage, and Settings says so until the
    // setting goes off.
    @Test func aRefusedKeychainReadReachesTheSettingsLink() async throws {
        let poller = AccountPoller(
            runner: RefusedLogin(), fetcher: AccountAnswer(), clock: ManualClock(), now: Date.init,
            log: Recorder<AccountUsageEvent>())
        try await withShell(poller: poller) { scope in
            await scope.services.start()
            let store = try #require(scope.services.settings)
            let links = scope.shell.settingsLinks()
            #expect(links.accountUsageProblem() == nil)
            try await store.edit { $0.accountUsage = true }
            #expect(await waitUntil { links.accountUsageProblem() == .notAllowed })
            try await store.edit { $0.accountUsage = false }
            #expect(await waitUntil { links.accountUsageProblem() == nil })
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
                store: store, links: scope.shell.settingsLinks())
            let modes = scope.shell.window.modes
            expectEqual(model.links.displayMode(), modes.mode)
            model.links.requestDisplayMode(.borderless)
            expectEqual(modes.mode, .borderless)
            expectEqual(model.links.displayMode(), .borderless)
            modes.request(.window)
            expectEqual(model.links.displayMode(), .window)
            expectEqual(scope.presentations, [ShellWindow.borderlessOptions, []])
            #expect(model.links.loginItemProblem() == nil)
            #expect(model.links.appFinder != nil)
            expectEqual(store.settings, BifrostSettings.Settings())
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
            await expectEqual(scope.shell.modules.hub.dev.reload("ideas"), .folderGone)
            #expect(scope.shell.modules.hub.notice(of: "ideas") == nil)
            scope.services.stop()
            #expect(await waitUntil { scope.shell.modules.hub.notice(of: "ideas") == .notLoaded })
            #expect(scope.shell.layout.layout.frame(of: panel) != nil)
        }
    }

    // The links give the Settings model the confirm dialog of its own window, so a question comes
    // up over the row that asks it, and the state of the dialogs of both windows.
    @Test func theSettingsLinkGivesTheConfirmDialogOfItsWindow() async throws {
        try await withShell { scope in
            let shell = scope.shell
            #expect(SettingsLinks().confirm == nil)
            let links = shell.settingsLinks()
            let dialogs = shell.settingsDialogs
            #expect(shell.canvas.dialogLayer === shell.dialogs.view)
            #expect(dialogs !== shell.dialogs)
            let confirm = try #require(links.confirm)
            #expect(!links.dialogShows())
            let text = ConfirmText(title: "Reset all keys", body: "b", confirm: "Reset all keys")
            let answer = Task { await confirm(text) }
            await waitUntil { dialogs.isOpen }
            #expect(links.dialogShows() && !shell.dialogs.isOpen)
            dialogs.escape()
            await expectEqual(answer.value, false)
            #expect(!links.dialogShows())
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
            expectEqual(scope.shell.layout.layout.topFrame?.active, .usageHud)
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
            expectEqual(recorder.recorded.map(\.source), [.usageLimit])
        }
    }

    // A refused box notification gives one row in the Event log, also after a second refusal.
    @Test func aRefusedNotificationGivesOneLineInTheEventLog() async throws {
        try await withShell { scope in
            scope.shell.alerts.refused()
            scope.shell.alerts.refused()
            await waitUntil { !scope.services.eventLog.entries.isEmpty }
            // The gap of the batcher ends on the clock of the services, so a second line would
            // be in the entries now.
            await scope.services.eventLog.batchTimer?.value
            expectEqual(
                scope.services.eventLog.entries.map(\.record), [EventLog.notificationRefused])
            expectEqual(scope.services.eventLog.entries.first?.run?.count, 2)
        }
    }

    // The hint of the empty Event log follows the Live details notice of the live model: it
    // shows before the first read, hides while the notice is on, and shows again after Turn off.
    @Test func theHintOfTheEventLogFollowsTheLiveNotice() async throws {
        try await withShell(livePlugin: true) { scope in
            let shell = scope.shell
            shell.layout.apply(.open(.eventLog))
            let body = try #require(shell.bodies.body(for: .eventLog) as? EventLogPanel)
            body.choose(LogFilter(level: .everything))
            expectEqual(shell.live.notice, .loading)
            await waitUntil { !body.hintButton.isHidden }
            #expect(!body.hintButton.isHidden)
            await scope.services.start()
            await waitUntil { shell.live.notice.isOn }
            expectEqual(shell.live.notice, .on(sessions: 0))
            await waitUntil { body.hintButton.isHidden }
            #expect(body.hintButton.isHidden)
            #expect(await scope.port.runPluginAction(.disable, skills: false) == nil)
            expectEqual(shell.live.notice, .off)
            await waitUntil { !body.hintButton.isHidden }
            #expect(!body.hintButton.isHidden)
            #expect(scope.services.eventLog.entries.isEmpty)
        }
    }

    @Test func theEventLogStartsWithWhatWasPickedLastTime() async throws {
        try await withShell(
            starting: { start, services in
                services.uiState?.change { $0.eventLogShows = "activity" }
                return start
            },
            { scope in
                scope.shell.layout.apply(.open(.eventLog))
                let body = try #require(scope.shell.bodies.body(for: .eventLog) as? EventLogPanel)
                expectEqual(body.filter, LogFilter(level: .activity))
                body.levelMenu.selectItem(withTitle: "Errors")
                body.levelMenu.sendAction(body.levelMenu.action, to: body.levelMenu.target)
                expectEqual(scope.uiStore.state.eventLogShows, "errors")
            })
    }

    // The state of the test port: the Event log, the Usage HUD, the rows of the Watchlist while
    // it is in a frame, and the PR line of each Show Info panel.
    @Test func theTestPortStateShowsThePanelsOfPhase4e() async throws {
        try await withShell { scope in
            let shell = scope.shell
            expectEqual(scope.port.eventsState, ["count": 0, "last": []])
            expectEqual(scope.port.watchlistState, .null)
            expectEqual(scope.port.showInfoState, [])
            guard case .array(let bars) = scope.port.usageState.object?["bars"] else {
                Issue.record("The usage state has no bars.")
                return
            }
            expectEqual(bars.count, 2)
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 2 }
            let chat = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.layout.apply(.open(.watchlist))
            shell.layout.apply(.open(.showInfo(chat)))
            await waitUntil { scope.port.watchlistState == [] }
            let panel: JSONValue = .string(PanelID.showInfo(chat).text)
            await waitUntil { scope.port.showInfoState.array?.first?.object?["pr"] != .null }
            expectEqual(scope.port.showInfoState.array?.map { $0.object?["panel"] }, [panel])
        }
    }

    // MARK: - Live details and the skills

    // The shell makes the live model before the side bar draws, and the Settings button reads
    // its warning. When the services found claude, the model gets the two controls, and the
    // Settings model shares it. The plugin list of the fake fails, so Live details shows a
    // problem, and the button shows the dot. With a test home that does not ask for it, no Setup
    // dialog opens. The state of the test port gives the two statuses.
    @Test func theLiveModelGetsTheControlsAndGivesTheDot() async throws {
        try await withShell { scope in
            let shell = scope.shell
            #expect(shell.live.status == nil)
            #expect(shell.sideBar.dot(.settings) == nil)
            expectEqual(scope.port.liveDetailsState, .null)
            await scope.services.start()
            await waitUntil { shell.live.status != nil && shell.live.skillsStatus != nil }
            await waitUntil { shell.live.version != nil }
            expectEqual(shell.live.status?.plugin, .unknown)
            #expect(shell.live.warning)
            #expect(shell.sideBar.dot(.settings) != nil)
            expectEqual(scope.port.liveDetailsState.object?["plugin"], "unknown")
            expectEqual(scope.port.skillsPluginState.object?["skills"]?.array?.count, 9)
            await waitUntil { shell.settingsModel != nil }
            let model = try #require(shell.settingsModel)
            #expect(model.live === shell.live)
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
            // The note that it has shown is in the support folder.
            await scope.shell.setup?.noting?.value
            let note = scope.services.supportFolder.appending(path: SetupSeen.fileName)
            #expect(FileManager.default.fileExists(atPath: note.path(percentEncoded: false)))
        }
    }

    // With no claude, the live model gets no controls and the bundled skills folder: both
    // sections say that claude was not found, and Skills in Settings still lists the skills.
    @Test func withNoClaudeTheLiveModelListsTheBundledSkills() async throws {
        try await withShell(noClaude: true) { scope in
            let live = scope.shell.live
            await scope.services.start()
            await waitUntil { live.skillsStatus?.skills.isEmpty == false }
            expectEqual(live.status?.error, "claude was not found.")
            expectEqual(live.skillsStatus?.skills.count, 9)
            let found = await scope.port.runPluginAction(.install, skills: false)
            expectEqual(found, "claude was not found.")
        }
    }

    // Claude Code comes while Bifrost runs. Try again does the rest of the start: the session list
    // loads, the action runner is there and Reviews starts, with no restart. Two presses at once
    // look one time and start one set of services.
    @Test func tryAgainFinishesTheStartOnceClaudeIsThere() async throws {
        try await withShell(noClaude: true) { scope in
            let (services, live) = (scope.services, scope.shell.live)
            await services.start()
            await waitUntil { live.skillsStatus?.skills.isEmpty == false }
            await live.press(.retry, .live, confirm: nil)
            expectEqual(live.status?.error, LiveTexts.claudeStillNotFound)
            expectEqual(live.skillsStatus?.error, LiveTexts.claudeStillNotFound)
            expectEqual(live.skillsStatus?.skills.count, 9)
            expectEqual(services.sessions.status, .claudeNotFound)

            try FileManager.default.createSymbolicLink(
                atPath: scope.fake.folder.appending("home/claude"),
                withDestinationPath: scope.fake.claude)
            async let first: Void = live.press(.retry, .live, confirm: nil)
            async let second: Void = live.press(.retry, .skills, confirm: nil)
            _ = await (first, second)
            #expect(services.liveSources != nil)
            #expect(live.status?.error != LiveTexts.claudeStillNotFound)
            #expect(await waitUntil { services.sessions.loaded })
            expectEqual(services.sessions.rows.count, 2)
            #expect(await waitUntil { scope.shell.runner != nil })
            #expect(services.reviews != nil)
            let registry = try #require(services.registry)
            _ = await services.findClaudeAgain()
            #expect(services.registry === registry)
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
            await expectEqual(scope.port.runPluginAction(.install, skills: false), stopped)
            await expectEqual(scope.port.runPluginAction(.disable, skills: true), stopped)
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
            expectEqual(scope.shell.reviews.links.snapshot().phase, .off)
            _ = try await settings.edit { $0.reviewsWatch = true }
            expectEqual(scope.shell.reviews.links.snapshot().phase, .noClaude)
            // Nobody can look at the copies on this Mac either, so Settings doesn't call them none,
            // and a remove doesn't look as if it worked.
            let links = scope.shell.settingsLinks().reviews
            #expect(await links.copies.list() == nil)
            await expectEqual(links.removeClones(), AgentListError.claudeNotFound.message)
        }
    }

    // One dialog shows at a time, so the release notes say why they don't open over another one.
    @Test func theReleaseNotesSayThatAnotherDialogIsOpen() async throws {
        try await withShell { scope in
            let shell = scope.shell
            await scope.services.start()
            #expect(await waitUntil { shell.runner != nil })
            let runner = try #require(shell.runner)
            // A test home has no release notes, and that isn't the fault of a dialog.
            #expect(!shell.openReleaseNotes() && runner.messages.notice == nil)
            shell.dialogs.newSession(runner: runner)
            #expect(!shell.openReleaseNotes() && runner.messages.notice != nil)
        }
    }

    // The shell joins Reviews to the window: the notifications of Reviews read the focus of the
    // alerts (a headless window counts as focused), a click on one shows the window and opens the
    // Reviews panel, and the confirms of the automatic comment handling, of the merge conflicts
    // and of the failing CI in Settings reach the Reviews part, which records each consent.
    @Test func theShellJoinsReviewsToTheWindow() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let services = scope.services
            await services.start()
            let parts = try #require(services.reviews)
            #expect(services.reviewsFocused())
            shell.window.window.close()
            services.onReviewsClick(.newRequest(try #require(PRKey(text: "Owner/Repo#7"))))
            #expect(shell.reviewWindow == nil)
            #expect(shell.window.isOpen)
            expectEqual(shell.layout.layout.topFrame?.active, .reviews)
            let settings = try #require(services.settings)
            _ = try await settings.edit { $0.reviewsWatch = true }
            #expect(await waitUntil { parts.store != nil })
            await parts.settled()
            // The idle stop knows which session is up in the PR Workspace.
            let session = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.reviewChat = session
            expectEqual(parts.rounds?.sessions.shown, session.text)
            shell.reviewChat = nil
            #expect(parts.rounds?.sessions.shown == nil)
            expectEqual(parts.consents[.autoFix], nil)
            _ = try await settings.edit { $0.reviewsAutoFix = true }
            shell.settingsLinks().reviews.confirmed(.autoFix)
            await parts.settled()
            expectEqual(parts.consents[.autoFix], true)
            _ = try await settings.edit {
                $0.reviewsResolveConflicts = true
                $0.reviewsFixCI = true
            }
            #expect(parts.consents[.resolveConflicts] == nil && parts.consents[.fixCI] == nil)
            shell.settingsLinks().reviews.confirmed(.resolveConflicts)
            #expect(parts.consents[.resolveConflicts] == true && parts.consents[.fixCI] == nil)
            shell.settingsLinks().reviews.confirmed(.pushMerges)
            expectEqual(parts.consents[.pushMerges], true)
            shell.settingsLinks().reviews.confirmed(.fixCI)
            expectEqual(parts.consents[.fixCI], true)
            _ = try await settings.edit { $0.reviewsWatch = false }
            #expect(await waitUntil { parts.store == nil })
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

    // The quit waits for the save of the unsent text, which the runner of the shell keeps in the
    // file of the plan.
    @Test func theQuitSavesTheUnsentText() async throws {
        try await withShell { scope in
            await scope.services.start()
            #expect(await waitUntil { scope.shell.runner != nil })
            let runner = try #require(scope.shell.runner)
            runner.unsent.setMessage("a", "not sent yet")
            await withCheckedContinuation { done in scope.shell.quit { done.resume() } }
            let saved = try String(contentsOf: scope.plan.unsentTextFile, encoding: .utf8)
            #expect(saved.contains("not sent yet"))
        }
    }

    // The quit saves the layout as it is now. A change starts a save half a second later, and the
    // manual clock never gets there, as when you quit right after you moved something.
    @Test func theQuitSavesTheLayout() async throws {
        try await withShell(clock: ManualClock()) { scope in
            let chat = PanelID.chat(try #require(SessionID(FakeClaude.alpha.sessionId)))
            scope.shell.layout.apply(.open(chat))
            let shown = scope.shell.layout.layout.snapshot
            expectEqual(shown.inside[.overview(1)]?.tabs, [chat])
            await withCheckedContinuation { done in scope.shell.quit { done.resume() } }
            let saved = await UIStateStore.open(
                file: scope.plan.uiStateFile, clock: ManualClock(), log: Recorder<StoreEvent>())
            expectEqual(saved.state.current, shown)
        }
    }

    // Whatever you did last is in its file when the quit is done, also when the disk is slow. The
    // files are read as done runs, as the app ends right after it. The clock stands still, so no
    // save timer helps.
    @Test(arguments: QuitSave.allCases)
    fileprivate func theQuitWaitsForEachSave(_ save: QuitSave) async throws {
        let clock = ManualClock()
        let poller = AccountPoller(
            runner: ShellLogin(), fetcher: AccountAnswer(), clock: clock, now: Date.init,
            log: Recorder<AccountUsageEvent>())
        try await withShell(clock: clock, poller: poller) { scope in
            let (shell, services, plan) = (scope.shell, scope.services, scope.plan)
            await services.start()
            await waitUntil { shell.runner?.row(FakeClaude.alpha.sessionId) != nil }
            let file: URL
            let text: String
            var edit: Task<Void, any Error>?
            switch save {
            case .settings:
                (file, text) = (plan.settingsFile, #""rowFlash" : false"#)
                let settings = try #require(services.settings)
                scope.slowSave.slow(file)
                edit = Task { try await settings.edit { $0.rowFlash = false } }
            case .sessions:
                (file, text) = (plan.registryFile, "renamed last")
                let registry = try #require(services.registry)
                scope.slowSave.slow(file)
                #expect(registry.setAlias(FakeClaude.alpha.sessionId, "renamed last"))
            case .window:
                // Its close saves too, and a quit right after that has no open window to ask.
                (file, text) = (plan.windowStateFile, #""mode" : "borderless""#)
                scope.slowSave.slow(file)
                shell.window.modes.request(.borderless)
                shell.window.window.close()
            case .usageAlerts:
                (file, text) = (plan.usageAlertsFile, "4102963200000")
                scope.slowSave.slow(file)
                poller.start()
            case .eventLog:
                // The log saves at most once each two seconds, so this one waits for its turn.
                file = plan.healthLogFolder.appending(path: EventLogModel.file)
                text = "The last line."
                services.eventLog.line("A line.")
                services.eventLog.line(text)
            }
            if save != .eventLog {
                #expect(await scope.slowSave.began.value(within: testWaitLimit))
            }
            #expect(!Self.text(of: file).contains(text))
            let saved = await withCheckedContinuation { done in
                shell.quit { done.resume(returning: Self.text(of: file)) }
            }
            #expect(saved.contains(text))
            try await edit?.value
            poller.stop()
        }
    }

    // A slow step can take all of the time a quit has, so the newest line of the Event log is on
    // disk before that step ends. Here it's the save of the session list.
    @Test func aSlowStepOfAQuitKeepsTheEventLog() async throws {
        let gate = TestGate()
        try await withShell(clock: ManualClock()) { scope in
            defer { gate.openAll() }
            let (shell, services) = (scope.shell, scope.services)
            await services.start()
            await waitUntil { shell.runner?.row(FakeClaude.alpha.sessionId) != nil }
            let registry = try #require(services.registry)
            scope.slowSave.hold(scope.plan.registryFile, at: gate)
            #expect(registry.setAlias(FakeClaude.alpha.sessionId, "held"))
            await gate.waitUntilHolding()
            let file = scope.plan.healthLogFolder.appending(path: EventLogModel.file)
            services.eventLog.line("A line.")
            services.eventLog.line("The last line.")
            #expect(!Self.text(of: file).contains("The last line."))
            let quit = Recorder<Bool>()
            shell.quit { quit.record(true) }
            await waitUntil {
                Self.text(of: file).contains("The last line.") || !quit.values.isEmpty
            }
            #expect(Self.text(of: file).contains("The last line."))
            gate.openAll()
            await waitUntil { !quit.values.isEmpty }
        }
    }

    private static func text(of file: URL) -> String {
        (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    // The files that open a store. A new one fails here: have Shell.quit wait for its last save and
    // test that, then add it.
    @Test func everyStoreIsOneTheQuitKnows() throws {
        let known: Set<String> = [
            "BifrostDailyUpdate/Services/DailyStateStore.swift",
            "BifrostLayout/Services/UIStateStore.swift",
            "BifrostReviews/Services/Drafts/ReviewFiles.swift",
            "BifrostReviews/Services/State/ReviewsStore.swift",
            "BifrostSessions/Services/Events/EventLogModel.swift",
            "BifrostSessions/Services/RegistryStoreFile.swift",
            "BifrostSessions/Services/Usage/UsageAlertStore.swift",
            "BifrostSettings/Services/SettingsStore.swift",
            // What's new. It saves before its dialog opens, so a quit that cuts it short only means
            // you see the dialog at the next start.
            "BifrostWindows/Services/ReleaseNotes/ReleaseNotesStore.swift",
            "BifrostWindows/Services/UnsentTextStore.swift",
            "BifrostWindows/Services/WindowStateStore.swift",
            // The modules' stores, which ModuleHub.waitForWrites waits for together.
            "Heimdall/Services/DevModuleStore.swift",
            "Heimdall/Services/HeimdallStore.swift",
            "Heimdall/Services/InstalledModuleStore.swift",
            "Heimdall/Services/ModuleStoreFiles.swift",
        ]
        let found = try ProductSources.files {
            $0.contains("SaveQueue<") || $0.contains("FileSaver.open")
                || $0.contains("FileSaver.new")
        }
        expectEqual(found.subtracting(["BifrostFoundation/Services/FileSaver.swift"]), known)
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
    // layout gets its body. The runner follows a change of the settings. The command files of an
    // earlier run leave the run folder.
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
            #expect(shell.layout.layout.isOpen(.chat(alpha)))
            await waitUntil { !FileManager.default.fileExists(atPath: old) }
            let store = try #require(scope.services.settings)
            _ = try await store.edit { $0.slashCommands = ["/review"] }
            expectEqual(runner.context(FakeClaude.alpha.sessionId).slashFavourites, ["/review"])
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
            #expect(!shell.layout.layout.isOpen(.chat(alpha)))
            await scope.services.start()
            await waitUntil { shell.layout.layout.isOpen(.chat(alpha)) }
            #expect(shell.runner != nil)
            expectEqual(shell.selection.selectedId, alpha.text)
            var overviewOpens: [String] = []
            shell.overviews.open = { overviewOpens.append($0) }
            shell.layout.apply(.close(.chat(alpha)))
            shell.selection.selectedId = nil
            shell.alerts.open(alpha.text)
            #expect(shell.layout.layout.isOpen(.chat(alpha)))
            expectEqual(shell.selection.selectedId, alpha.text)
            #expect(overviewOpens.isEmpty)
            // A session that left the list: the click opens and selects nothing.
            let gone = "5a0e0009-0000-4000-8000-000000000009"
            let frames = shell.layout.layout.frames.count
            shell.alerts.open(gone)
            expectEqual(shell.selection.selectedId, alpha.text)
            expectEqual(shell.layout.layout.frames.count, frames)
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
            await expectEqual(
                scope.port.runTestAction(
                    TestAction(.global(.resumeAll))), "the session actions need claude")
            try scope.fake.setAgents([FakeClaude.alpha, FakeClaude.gamma])
            await scope.services.start()
            await waitUntil { shell.runner?.row(FakeClaude.gamma.sessionId) != nil }
            let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
            let gamma = try #require(SessionID(FakeClaude.gamma.sessionId))
            let rename = TestAction(.session(.rename, alpha), name: "renamed")
            #expect(await scope.port.runTestAction(rename) == nil)
            expectEqual(shell.runner?.row(alpha.text)?.name, "renamed")
            let runs = scope.fake.commandRuns()
            // gamma works, so its Stop asks first. With no confirm, the answer is no, and no
            // claude command runs. The registry reads the session list at its own times, so the
            // check leaves out those reads.
            #expect(await scope.port.runTestAction(TestAction(.session(.stop, gamma))) == nil)
            expectEqual(scope.fake.commandRuns(), runs)
            #expect(!shell.dialogs.isOpen)
            // Resume all has no parked row to resume.
            let runner = try #require(shell.runner)
            let reason = await scope.port.runTestAction(TestAction(.global(.resumeAll)))
            #expect(reason != nil)
            expectEqual(reason, ActionModel.globalState(.resumeAll, runner.globalContext).reason)
            let state = scope.port.actionsState
            expectEqual(state["dialog"], .bool(false))
            expectEqual(state["error"], .null)
            expectEqual(state["running"], .array([]))
            expectEqual(state["selected"], .null)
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
            shell.layout.apply(.ownPanel(.chat(alpha)))
            shell.layout.apply(.ownPanel(.chat(beta)))
            shell.selection.selectedId = alpha.text
            let snapshot = shell.layout.layout.snapshot
            let alphaFrame = try #require(shell.layout.layout.frame(of: .chat(alpha)))
            let betaFrame = try #require(shell.layout.layout.frame(of: .chat(beta)))
            let alphaBody = try #require(shell.chats.terminal(alpha.text)?.body)
            let betaBody = try #require(shell.chats.terminal(beta.text)?.body)

            shell.layoutSwitch.set(.fixed)
            let view = try #require(shell.layoutSwitch.view)
            #expect(shell.canvas.isHidden)
            expectEqual(scope.uiStore.state.layoutMode, .fixed)
            #expect(shell.layout.router === shell.layoutSwitch.fixed)
            #expect(alphaBody.isDescendant(of: view))
            expectEqual(shell.chats.sessionIds, [alpha.text])
            expectEqual(shell.chats.focusedSession, alpha.text)
            // A click on the row that's already picked gives its chat the focus back.
            _ = shell.window.window.makeFirstResponder(nil)
            shell.layoutSwitch.fixed.pick(alpha.text)
            expectEqual(shell.chats.focusedSession, alpha.text)
            // The row menu counts the picked chat as the open one, not beta's hidden frame.
            await waitUntil { shell.runner != nil }
            let runner = try #require(shell.runner)
            #expect(runner.context(alpha.text).chatOpen)
            #expect(!runner.context(beta.text).chatOpen)
            shell.layout.apply(.open(.dailyUpdate))
            expectEqual(shell.layout.layout.snapshot, snapshot)
            expectEqual(shell.layoutSwitch.fixed.front, .panel(.dailyUpdate))
            #expect(shell.chats.focusedSession == nil)
            // Closing the tab brings the chat and its focus back.
            shell.layout.apply(.close(.dailyUpdate))
            expectEqual(shell.chats.focusedSession, alpha.text)

            shell.layoutSwitch.set(.panels)
            #expect(shell.layout.router == nil)
            #expect(!shell.canvas.isHidden)
            #expect(view.superview == nil)
            expectEqual(scope.uiStore.state.layoutMode, .panels)
            expectEqual(shell.layout.layout.snapshot, snapshot)
            expectEqual(scope.uiStore.state.current, snapshot)
            let alphaView = try #require(shell.canvas.frameView(alphaFrame.id))
            let betaView = try #require(shell.canvas.frameView(betaFrame.id))
            #expect(alphaBody.isDescendant(of: alphaView))
            #expect(betaBody.isDescendant(of: betaView))
            expectEqual(shell.chats.sessionIds, [alpha.text, beta.text].sorted())
            expectEqual(shell.chats.focusedSession, beta.text)

            // Back in Panels the model still follows the selection, but the shell ignores it, so
            // a pick of alpha neither moves a body nor takes the focus from beta. The model last
            // told of alpha, so beta goes first to make alpha's pick a change it tells about.
            shell.layoutSwitch.fixed.pick(beta.text)
            shell.layoutSwitch.fixed.pick(alpha.text)
            shell.layoutSwitch.view?.update()
            expectEqual(shell.chats.focusedSession, beta.text)
            #expect(alphaBody.isDescendant(of: alphaView))
            #expect(betaBody.isDescendant(of: betaView))
            expectEqual(shell.chats.sessionIds, [alpha.text, beta.text].sorted())
        }
    }

    // A start with Fixed saved opens in Fixed only after the start layout went into the panel
    // layout, so the store keeps the default layout rather than an empty one. The view lays out
    // at once, so its model has the width, and the dialogs sit over its columns.
    @Test func aStartWithFixedSavedOpensInFixed() async throws {
        try await withShell(layoutMode: .fixed) { scope in
            let shell = scope.shell
            let view = try #require(shell.layoutSwitch.view)
            #expect(shell.layout.router === shell.layoutSwitch.fixed)
            #expect(shell.canvas.isHidden && shell.canvas.isSuspended)
            #expect(view.window === shell.window.window)
            #expect(shell.layoutSwitch.fixed.width > 0)
            #expect(shell.dialogs.view.superview === view)
            let overview = try #require(shell.layout.layout.frame(of: .overview(1)))
            expectEqual(overview.rect, WindowLayoutModel.overviewRect)
            #expect(shell.layout.layout.frame(of: .selectedItem) != nil)
            expectEqual(scope.uiStore.state.current, shell.layout.layout.snapshot)
            expectEqual(shell.settingsLinks().layoutMode(), .fixed)
            shell.layoutSwitch.set(.panels)
            #expect(shell.layout.router == nil && !shell.canvas.isHidden)
            #expect(shell.canvas.frameView(overview.id) != nil)
        }
    }

    // A layout 2.0 saved with its Proposals panel opens without it, in Panels and in Fixed, with
    // the panels beside it where they were.
    @Test(arguments: [LayoutMode.panels, .fixed])
    func aLayoutWithTheProposalsPanelStillOpens(mode: LayoutMode) async throws {
        let saved = LayoutRect(x: 40, y: 30, w: 780, h: 560)
        let file = """
            {"version": 1, "layoutMode": "\(mode.rawValue)", "layouts": [], "current": {
              "frames": [
                {"active": "answer", "locked": false, "minimised": false, "panels": ["answer"],
                 "rect": {"x": 5, "y": 5, "w": 780, "h": 560}},
                {"active": "answer", "locked": false, "minimised": false,
                 "panels": ["reviews", "answer"], "rect": {"x": 40, "y": 30, "w": 780, "h": 560}}],
              "memory": {"answer": {"x": 5, "y": 5, "w": 780, "h": 560}}, "sizes": 2}}
            """
        let state = try JSONDecoder().decode(UIState.self, from: Data(file.utf8))
        try await withShell(starting: { start, services in
            services.uiState?.change { $0 = state }
            return start
        }) { scope in
            let shell = scope.shell
            #expect((shell.layoutSwitch.view != nil) == (mode == .fixed))
            shell.layoutSwitch.set(.panels)
            expectEqual(shell.layout.layout.snapshot.frames.map(\.panels), [[.reviews]])
            expectEqual(shell.layout.layout.frame(of: .reviews)?.rect, saved)
            expectEqual(shell.layout.layout.topFrame?.active, .reviews)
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
            shell.layoutSwitch.set(.fixed)
            let view = try #require(shell.layoutSwitch.view)
            #expect(shell.layoutSwitch.fixed.rightShows)
            let chat = try #require(shell.chats.terminal(alpha.text)?.body)
            let reviews = shell.bodies.body(for: .reviews)
            #expect(chat.isDescendant(of: view.middleBox))
            #expect(reviews.isDescendant(of: view.rightBoxes[0]))
            var settings = BifrostSettings.Settings()
            settings.interfaceScale = 110
            shell.apply(settings)
            expectEqual(shell.canvas.metrics.interfaceScale, 110)
            #expect(chat.isDescendant(of: view.middleBox))
            #expect(reviews.isDescendant(of: view.rightBoxes[0]))
        }
    }

    // The Layout row's link reads the mode in the UI store and asks the shell to switch on the
    // next turn, so the click never lets go of the body it came from. Settings is in a window of
    // its own, so it stays open across a switch both ways. After a start in Fixed no frame holds
    // the middle's tabs, so leaving opens each as a panel with its body, the front one last. A
    // switch to the layout the window shows changes nothing.
    @Test func theLayoutLinkFollowsTheShell() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            let store = await SettingsStore.open(file: folder.url.appending(path: "settings.json"))
            let model = SettingsModel(store: store, links: shell.settingsLinks())
            let links = model.links
            expectEqual(links.layoutMode(), .panels)
            shell.layout.apply(.open(.eventLog))
            links.requestLayoutMode(.fixed)
            #expect(shell.layout.router == nil)
            #expect(await waitUntil { shell.layout.router === shell.layoutSwitch.fixed })
            expectEqual(links.layoutMode(), .fixed)
            #expect(shell.layoutSwitch.fixed.opened.isEmpty)
            shell.layout.apply(.open(.settings))
            #expect(shell.layoutSwitch.fixed.opened.isEmpty)
            shell.layoutSwitch.set(.fixed)
            links.requestLayoutMode(.panels)
            #expect(await waitUntil { shell.layout.router == nil })
            expectEqual(links.layoutMode(), .panels)
            expectEqual(scope.uiStore.state.layoutMode, .panels)
            expectEqual(shell.layout.layout.topFrame?.active, .eventLog)
            expectEqual(store.settings, BifrostSettings.Settings())
        }
        try await withShell(layoutMode: .fixed) { scope in
            let shell = scope.shell
            let links = shell.settingsLinks()
            expectEqual(links.layoutMode(), .fixed)
            shell.layout.apply(.open(.dailyUpdate))
            shell.layout.apply(.open(.eventLog))
            shell.layoutSwitch.fixed.showFront(.panel(.dailyUpdate))
            #expect(shell.layout.layout.frame(of: .dailyUpdate) == nil)
            let body = try #require(shell.dailyUpdate.panels.body(for: .dailyUpdate))
            links.requestLayoutMode(.panels)
            #expect(await waitUntil { shell.layout.router == nil })
            // Every tab comes back as a panel with the body it had, the front one on top.
            #expect(shell.layout.layout.frame(of: .eventLog) != nil)
            expectEqual(shell.layout.layout.topFrame?.active, .dailyUpdate)
            let frame = try #require(shell.layout.layout.frame(of: .dailyUpdate))
            #expect(shell.canvas.frameView(frame.id)?.shownBody === body)
        }
    }

    // MARK: - Heimdall

    // The module host of the Heimdall tests, a path that names no file, so nothing ever runs.
    private static let noHost = "/nonexistent/bifrost-module-host"

    // Choose channels… on a module's row in Settings puts that module's picker on the core's
    // desk, and the picker in Heimdall's panel reads Slack through the core, which with no Slack
    // account isn't connected, and its Open Settings opens Settings.
    @Test func theChannelPickerReachesTheCoreAndSettings() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let core = try #require(shell.modules.core)
            var settings = BifrostSettings.Settings()
            settings.developerMode = true
            shell.apply(settings)
            let folder = scope.fake.home.appending(path: "code/ideas", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let manifest = #"{"framework":1,"id":"ideas","name":"Ideas","version":"1.0.0","#
                + #""panels":[{"id":"main","title":"Ideas"}],"#
                + #""permissions":[{"id":"slack-read","reason":"To try it."}]}"#
            try Data(manifest.utf8).write(to: folder.appending(path: "bifrost-module.json"))
            try Data("void 0;\n".utf8).write(to: folder.appending(path: "module.js"))
            let load = Task { await shell.modules.hub.dev.load(folder: folder) }
            #expect(await waitUntil { core.desk.current != nil })
            core.desk.answer(true, item: try #require(core.desk.current?.id))
            #expect(await ended(load) == nil)
            // The Allow put the picker up, which Cancel takes down, and its task has to end
            // before the next Choose channels… can put up a picker of its own.
            let allowed = core.chooseChannels(for: "ideas")
            core.desk.answerPick(nil, item: try #require(core.desk.current?.id))
            await ended(allowed)
            #expect(core.desk.current == nil)

            shell.settingsLinks().modules.chooseChannels("ideas")
            guard case .channels(let pick)? = core.desk.current?.kind else {
                Issue.record("Choose channels… put no picker up.")
                return
            }
            expectEqual(pick.module, "ideas")
            let heimdall = try #require(shell.modules.heimdall)
            #expect(!heimdall.picker.connected())
            await expectEqual(heimdall.picker.channels("ideas"), .failure(.notConnected))
            // The settings haven't opened here, so the open waits with the row it goes to.
            heimdall.picker.openSettings()
            expectEqual(shell.waitingSettings?.target, SettingsTarget(.modules(.slack)))
        }
    }

    // A build with the module host has Heimdall's panel, whose body comes from its own part on
    // the core's desk. A build with no host has neither the core nor the panel.
    @Test func heimdallsPanelHasItsBody() async throws {
        try await withShell { scope in
            #expect(scope.shell.modules.core == nil)
            #expect(scope.shell.modules.heimdall == nil)
        }
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let heimdall = try #require(shell.modules.heimdall)
            #expect(heimdall.desk === shell.modules.core?.desk)
            shell.layout.apply(.open(.heimdall))
            #expect(shell.layout.layout.frame(of: .heimdall) != nil)
            #expect(shell.bodies.body(for: .heimdall) === heimdall.body(for: .heimdall))
        }
    }

    // The test port's Heimdall and Slack fields come only from a test home: with none the shell
    // gives nothing at all, and with one it gives the window's number, Heimdall's panel in a
    // build with the host (null in one without) and Slack, which these builds have no account
    // for.
    @Test func theTestHomeFieldsNeedATestHome() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            await expectEqual(scope.port.testHomeState(testHome: nil), [:])
            let state = await scope.port.testHomeState(testHome: scope.fake.home)
            let fields: [String: JSONValue] = [
                "windowNumber": .int(shell.window.window.windowNumber),
                "heimdall": ["current": .null, "channelsLoaded": .bool(false)], "slack": .null,
            ]
            expectEqual(state, fields)
        }
        try await withShell { scope in
            await expectEqual(scope.port.testHomeState(testHome: nil), [:])
            let state = await scope.port.testHomeState(testHome: scope.fake.home)
            expectEqual(state["heimdall"], .null)
            expectEqual(state["windowNumber"], .int(scope.shell.window.window.windowNumber))
        }
    }

    // A module's notification goes to the notifier with the module's name in front of its title
    // and the module as its source. A click shows the closed window again and opens the module's
    // first panel only.
    @Test func aModuleNotificationOpensItsFirstPanel() async throws {
        let notifier = FakeNotifier()
        try await withShell(moduleHost: Self.noHost, notifier: notifier) { scope in
            let shell = scope.shell
            await scope.services.start()
            let store = try #require(scope.services.settings)
            try await store.edit { $0.notifications = true }
            let module = try await scope.loadModule(
                "ideas", panels: ["main", "more"], asks: [("notify", "To say hello.")])
            let core = try #require(shell.modules.core)
            #expect(shell.modules.links.notificationsOn())
            await notify(from: module, in: core, title: "Hello", body: "Two new ideas")
            let note = AlertNote(
                title: "Ideas: Hello", body: "Two new ideas", source: .module(id: "ideas"))
            let index = try #require(notifier.shown.firstIndex(of: note))
            shell.window.window.close()
            notifier.click(index)
            #expect(shell.window.isOpen)
            #expect(shell.layout.layout.frame(of: .module(id: "ideas", panel: "main")) != nil)
            #expect(shell.layout.layout.frame(of: .module(id: "ideas", panel: "more")) == nil)
        }
    }

    // A quit ends Heimdall's module jobs as it starts, before it waits for the last saves, so
    // nothing a module does meanwhile is left out of them: a job asked for once the quit has
    // begun is refused as cancelled rather than queued.
    @Test func quittingStopsModuleJobs() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let core = try #require(scope.shell.modules.core)
            let jobs = core.jobsService.queue
            let job = JobRequest(prompt: "Sum up", input: "", json: false)
            guard case .failure(.notAllowed) = await jobs.submit(job, module: "ideas") else {
                Issue.record("A job of a module that isn't loaded wasn't refused.")
                return
            }
            let done = TestSignal()
            scope.shell.quit { done.send() }
            #expect(!done.sent)
            guard case .failure(.jobCancelled) = await jobs.submit(job, module: "ideas")
            else {
                Issue.record("A job during the quit wasn't cancelled.")
                return
            }
            #expect(await done.value(within: testWaitLimit))
        }
    }

    // MARK: - Installed modules

    // The shell keeps the lock it was started with. Nothing reads it there, and without it the app
    // would let go as soon as the start was over.
    @Test func theShellKeepsTheLock() async throws {
        try await withShell(
            moduleHost: Self.noHost, starting: { await $0.holdingModules(for: $1) }
        ) { scope in
            let file = ModulesLock.file(in: scope.services.supportFolder)
            #expect(throws: FileLock.Failure.held) { try FileLock.take(file) }
        }
    }

    // The hub hears which panel has the focus: in Panels the focused frame's active panel, and
    // none after a click on the canvas's background, and in Fixed the front tab, and none while
    // the chat is in front. It hears the window's key state too.
    @Test func theFocusedModulePanelReachesTheHub() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let hub = shell.modules.hub
            let ideas = PanelID.module(id: "ideas", panel: "main")
            shell.layout.apply(.open(ideas))
            expectEqual(hub.focusedPanel, ideas)
            shell.layout.apply(.open(.eventLog))
            expectEqual(hub.focusedPanel, .eventLog)
            shell.layout.apply(.dropFocus)
            #expect(hub.focusedPanel == nil)
            let frame = try #require(shell.layout.layout.frame(of: ideas))
            shell.layout.apply(.focus(frame.id))
            expectEqual(hub.focusedPanel, ideas)
            shell.window.onKeyChange?(false)
            #expect(!hub.windowIsKey)
            shell.window.onKeyChange?(true)
            #expect(hub.windowIsKey)

            shell.layoutSwitch.set(.fixed)
            #expect(shell.layoutSwitch.fixed.front == .chat && hub.focusedPanel == nil)
            shell.layout.apply(.open(ideas))
            expectEqual(shell.layoutSwitch.fixed.front, .panel(ideas))
            expectEqual(hub.focusedPanel, ideas)
            shell.layout.apply(.open(.dailyUpdate))
            expectEqual(hub.focusedPanel, .dailyUpdate)
            shell.layoutSwitch.fixed.showFront(.panel(ideas))
            expectEqual(hub.focusedPanel, ideas)
            shell.layoutSwitch.fixed.showFront(.chat)
            #expect(hub.focusedPanel == nil)
            shell.layoutSwitch.fixed.showFront(.panel(ideas))
            expectEqual(hub.focusedPanel, ideas)

            // Back in Panels the front tab opens last, so its frame is on top with the focus.
            shell.layout.apply(.close(ideas))
            expectEqual(hub.focusedPanel, .dailyUpdate)
            shell.layoutSwitch.set(.panels)
            expectEqual(shell.layout.layout.focusedFrame?.active, .dailyUpdate)
            expectEqual(hub.focusedPanel, .dailyUpdate)
        }
    }

    // The hub takes the window as key until it hears otherwise, so a window that shows without
    // becoming key, as at a start at login while the user's in another app, tells it so at the
    // show, and a module whose panel has the focus doesn't hear it before the window does. The
    // window becoming key later tells it as usual, and a headless window stays key.
    @Test func aWindowThatShowsWithoutTheKeyTellsTheHub() async throws {
        try await withShell(moduleHost: Self.noHost, headless: false) { scope in
            let shell = scope.shell
            #expect(!shell.window.window.isKeyWindow)
            #expect(!shell.modules.hub.windowIsKey)
            shell.window.onKeyChange?(true)
            #expect(shell.modules.hub.windowIsKey)
        }
        try await withShell(moduleHost: Self.noHost) { scope in
            #expect(scope.shell.modules.hub.windowIsKey)
        }
    }

    // The side bar has a button for each panel of each listed module, installed modules first
    // with a dev module's after them, each with its manifest's icon or the puzzle, and a tip
    // that names the module when the panel's title doesn't. A dev module's buttons go with
    // Developer mode, and the watcher follows its folder.
    @Test func theSideBarListsModulePanels() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            #expect(shell.sideBar.modulePanels().isEmpty)
            let dev = try await scope.loadModule("ideas")
            expectEqual(scope.parts.watchers.count, 1)
            expectEqual(scope.parts.watchers.first?.folders, [dev.folder])
            let files = moduleFiles(
                "demo", version: "1.0.0",
                panels: [("main", "Demo", "list"), ("inbox", "Inbox", nil)])
            _ = try await scope.installModule("demo", from: scope.writeModule(files, to: "demo"))
            let demo = [
                SideBarModulePanel(
                    panel: .module(id: "demo", panel: "main"), tip: "Demo", icon: "list"),
                SideBarModulePanel(
                    panel: .module(id: "demo", panel: "inbox"), tip: "Demo: Inbox",
                    icon: "puzzle"),
            ]
            let ideas = SideBarModulePanel(
                panel: .module(id: "ideas", panel: "main"), tip: "Ideas: main", icon: "puzzle",
                dev: true)
            expectEqual(shell.sideBar.modulePanels(), demo + [ideas])

            shell.apply(BifrostSettings.Settings())
            expectEqual(shell.sideBar.modulePanels(), demo)
            expectEqual(scope.parts.watchers.first?.folders.isEmpty, true)
        }
    }

    // The quit waits for installed.json and a Remove still under way: when done runs, the record
    // no longer names the removed module and its version folders have gone.
    @Test func quittingWaitsForTheInstalledStore() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let source = try scope.writeModule(moduleFiles("demo", version: "1.0.0"), to: "demo")
            _ = try await scope.installModule("demo", from: source)
            let support = scope.services.supportFolder
            let folder = InstallFolders.root(in: support).appending(path: "demo")
            #expect(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
            shell.settingsLinks().modules.remove("demo")
            await withCheckedContinuation { done in shell.quit { done.resume() } }
            #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
            #expect(await InstalledModuleStore.open(folder: support).modules.isEmpty)
        }
    }

    // The checks start once the window shows, a minute after installed.json opens, and a quit
    // stops them: neither the schedule nor Check for updates looks again, so a newer version in
    // the folder goes unseen.
    @Test func quittingStopsTheUpdateChecks() async throws {
        let clock = ManualClock()
        try await withShell(clock: clock, moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let installed = try #require(shell.modules.installed)
            let source = try scope.writeModule(moduleFiles("demo", version: "1.0.0"), to: "demo")
            _ = try await scope.installModule("demo", from: source)
            #expect(
                await waitUntil {
                    if installed.updates["demo"] == nil { clock.advance(by: .seconds(60)) }
                    return installed.updates["demo"] == .upToDate
                })
            _ = try scope.writeModule(moduleFiles("demo", version: "1.1.0"), to: "demo")
            let done = TestSignal()
            shell.quit { done.send() }
            await installed.checkForUpdates()
            clock.advance(by: .seconds(24 * 60 * 60))
            #expect(await done.value(within: testWaitLimit))
            expectEqual(installed.updates["demo"], .upToDate)
        }
    }

    // The Usage HUD's button gets its amber dot once two answers show that the spend went up.
    @Test func aRiseOfTheSpendGivesTheUsageDot() async throws {
        let clock = ManualClock()
        let poller = AccountPoller(
            runner: ShellLogin(), fetcher: RisingSpend(), clock: clock,
            now: { Date(timeIntervalSince1970: 1_800_000_000 + clock.now.offset / .seconds(1)) },
            log: Recorder<AccountUsageEvent>())
        try await withShell(moduleHost: Self.noHost, poller: poller) { scope in
            poller.start()
            await poller.pollTask?.value
            #expect(scope.shell.sideBar.dot(.usageHud) == nil)
            clock.advance(by: .seconds(61))
            poller.hudOpened()
            await poller.pollTask?.value
            let dot = scope.shell.sideBar.dot(.usageHud)
            expectEqual(dot?.text, SideBarView.usageAttention)
            expectEqual(dot?.colour, Look.needsYou)
            poller.stop()
            #expect(scope.shell.sideBar.dot(.usageHud) == nil)
        }
    }

    // The number on the Dock icon and the dot of the Overview button count the sessions that wait
    // for the user, and no pull requests. The number is part of the notifications, the dot isn't.
    @Test func theDockNumberAndTheDotCountTheBlockedSessions() async throws {
        try await withShell { scope in
            let (shell, services) = (scope.shell, scope.services)
            await services.start()
            let settings = try #require(services.settings)
            shell.overviews.pulls = PullsWaiting(toReview: ["a", "b", "c"])
            #expect(shell.dockNumber == nil && shell.sideBar.dot(.overview(1)) == nil)
            let waiting = [FakeClaude.alpha, FakeClaude.gamma].map { agent in
                var agent = agent
                agent.status = "waiting"
                agent.waitingFor = "permission prompt"
                return agent
            }
            try scope.fake.setAgents(waiting + [FakeClaude.beta])
            try #require(services.registry).pollSoon()
            await waitUntil { shell.dockNumber == "2" }
            expectEqual(shell.dockNumber, "2")
            let dot = SideBarDot(
                text: SideBarView.overviewAttention, colour: ThemeTokens.boxRed)
            expectEqual(shell.sideBar.dot(.overview(1)), dot)
            _ = try await settings.edit { $0.notifications = false }
            #expect(shell.dockNumber == nil)
            expectEqual(shell.sideBar.dot(.overview(1)), dot)
        }
    }

    // A Discuss session that launches but whose start then fails never shows to a module, as
    // its short id is kept the moment it launches, and the error line says how to see why it isn't
    // up, as Heimdall's panel has closed the request. The start's wait for its row runs out on the
    // services' clock, and the late row comes from an active poll the test asks for, so the clock
    // only moves to end that wait.
    @Test func aDiscussSessionThatFailsAfterItsLaunchStaysHidden() async throws {
        let clock = ManualClock()
        try await withShell(clock: clock, moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let core = try #require(shell.modules.core)
            try scope.fake.setStart("backgrounded \u{B7} 5a0e0009 \u{B7} ideas-look\n")
            await scope.services.start()
            await waitUntil { shell.runner != nil }
            // A request only reaches the desk through a grant, which needs Heimdall's store, so
            // the store's open before this one goes there straight.
            await shell.modules.hub.waitForOpen()
            let folder = scope.fake.home.appending(path: "code/work", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ask = DiscussAsk(
                module: "ideas", moduleName: "Ideas", source: "/nonexistent/ideas",
                request: DiscussRequest(title: "Look into it", cards: []))
            guard case .success = core.desk.discuss(ask) else {
                Issue.record("The desk refused the request.")
                return
            }
            let item = try #require(core.desk.current)
            let start = Task {
                await core.desk.startDiscuss(prompt: "Look into it", folder: folder, item: item.id)
            }
            let end = TaskEnd(start)
            // The folder probe's read has a time limit on this same clock, so moving it before
            // the read is back would make the folder read as missing. The fake claude only gets
            // the start once the probe has read the folder, so the clock waits for that, and from
            // then on all a move can end is the start's wait for its row.
            await waitUntil { scope.fake.runs().contains { $0.hasPrefix("--bg ") } }
            await waitUntil {
                if !end.ended { clock.advance(by: SessionActions.startTimeout) }
                return end.ended
            }
            guard case .refused(let refusal) = await ended(start) else {
                Issue.record("The start didn't fail.")
                return
            }
            expectEqual(refusal, .notStarted(shortId: "5a0e0009"))
            #expect(core.desk.current == nil)
            let error = try #require(shell.runner?.messages.error)
            #expect(error.contains("claude logs 5a0e0009"))

            var late = FakeClaude.gamma
            late.sessionId = "5a0e0009-0000-4000-8000-000000000009"
            late.id = "5a0e0009"
            try scope.fake.setAgents([FakeClaude.alpha, FakeClaude.beta, late])
            let registry = try #require(scope.services.registry)
            await expectEqual(registry.checkActive(), .applied)
            await waitUntil {
                scope.services.sessions.rows.contains { $0.shortId?.text == "5a0e0009" }
            }
            #expect(shell.modules.links.sessions().contains { $0.shortId == "5a0e0009" })
            #expect(!core.bifrostDataService.listed().contains { $0.shortId == "5a0e0009" })
        }
    }
}

// MARK: - The review window

// Takes every key press it gets, so none of them beeps.
private final class KeySink: NSView {
    var typed: [String] = []

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) { typed.append(event.characters ?? "") }
}

// The window in front, and each time the menu bar would be built again.
@MainActor
private final class Front {
    var window: NSWindow?
    var changes: [Bool] = []
}

extension ShellTests {
    // The review window is another window, so the key filter, the chats and the layout of the main
    // one never hear a key of it.
    @Test func noLetterOfTheReviewWindowReachesTheMainWindow() async throws {
        try await withShell { scope in
            let shell = scope.shell
            shell.openReviewWindow()
            let review = try #require(shell.reviewWindow)
            let (chat, rest) = (KeySink(), KeySink())
            shell.window.window.contentView?.addSubview(chat)
            review.window.contentView?.addSubview(rest)
            #expect(shell.window.window.makeFirstResponder(chat))
            #expect(review.window.makeFirstResponder(rest))
            let layout = shell.layout.layout
            let keys = "abcdefghijklmnopqrstuvwxyz1234567890[].".map(String.init)
            for id in keys {
                let event = try #require(
                    USKeyboard.keyEvent(
                        down: true, id: id, mods: [], isRepeat: false, window: review.window))
                UITestApp.send(event, to: review.window)
            }
            #expect(chat.typed.isEmpty && shell.layout.layout == layout)
            #expect(rest.typed.contains("z") && !rest.typed.contains("q"))
        }
    }

    // One session has one chat. It goes from window to window with its attach, and it's the review
    // window's own while the main one is closed.
    @Test func theAgentsSessionIsInOneWindowAtATime() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let id = try #require(SessionID(FakeClaude.alpha.sessionId))
            let panel = PanelID.chat(id)
            let row = SessionRow.test(
                sessionId: id.text, shortId: ShortID("a1fa0001"), name: "review", kind: .owned,
                pid: nil, cwd: "/", state: .working, lastActivity: 0, startedAt: 0)
            shell.reviews.links.session = { _ in row }
            shell.layout.apply(.open(panel))
            let chat = try #require(shell.chats.terminal(id.text))
            shell.openReviewWindow()
            let review = try #require(shell.reviewWindow)
            let page = review.page
            page.open(try #require(PRKey(text: "Owner/repo#1")))
            #expect(page.session == nil)

            page.openSession()
            let content = try #require(review.window.contentView)
            #expect(page.session?.id == id && chat.body.isDescendant(of: content))
            #expect(shell.layout.layout.frame(of: panel) == nil)
            #expect(shell.chats.terminal(id.text) === chat)
            #expect(review.window.firstResponder === chat.view)
            // The alerts take it as seen only while the window has the keys, and the health check
            // knows that its terminal has a window.
            expectEqual(shell.openChats, [id])
            let front = Front()
            shell.keyWindow = { front.window }
            #expect(shell.alertSeen == nil)
            front.window = review.window
            expectEqual(shell.alertSeen, id.text)
            shell.window.window.close()
            #expect(shell.chats.terminal(id.text) === chat)
            expectEqual(shell.openChats, [id])
            shell.show()
            #expect(shell.chats.terminal(id.text) === chat)

            shell.layout.apply(.open(panel))
            #expect(page.session == nil && shell.reviewChat == nil)
            #expect(shell.chats.terminal(id.text) === chat)
            #expect(chat.body.isDescendant(of: shell.canvas))
            await waitUntil { review.split.session.pane.session == nil }
            #expect(chat.body.isDescendant(of: shell.canvas))

            page.openSession()
            #expect(chat.body.isDescendant(of: content))
            page.closeSession()
            #expect(shell.chats.sessionIds.isEmpty && chat.body.window == nil)
            page.openSession()
            expectEqual(shell.chats.sessionIds, [id.text])
            review.window.close()
            #expect(shell.chats.sessionIds.isEmpty && shell.reviewChat == nil)
        }
    }

    // With no pull requests there's nothing to open, and the window that's closed says nothing.
    @Test func theTestPortOnlyOpensAPullRequestOfTheList() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let refusal = scope.port.openTestReview("Owner/Repo#7", tab: "files")
            expectEqual(refusal, "Owner/Repo#7 isn't in the list of the review window")
            #expect(shell.reviewWindow == nil && scope.port.reviewWindowState == .null)
            shell.openReviewWindow()
            let state = try #require(scope.port.reviewWindowState.object)
            #expect(state["pr"] == .null && state["tab"] == "overview")
            expectEqual(state["groups"]?.object?["forReview"], .int(0))
        }
    }

    // A row of the Reviews panel opens the review window on its pull request, whether the window's
    // there already or not, and also when no list has the pull request.
    @Test func aRowOpensTheReviewWindow() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let pr = try #require(PRKey(text: "Owner/Repo#7"))
            shell.reviews.links.openReview(pr, .text)
            let review = try #require(shell.reviewWindow)
            #expect(review.page.pr == pr && review.page.section == .overview)
            let next = try #require(PRKey(text: "Owner/Repo#8"))
            shell.reviews.links.openReview(next, .findings)
            #expect(shell.reviewWindow === review && review.page.pr == next)
        }
    }

    // The Reviews button opens the window by default, and the panel while Reviews is off or when
    // Settings says so.
    @Test func theReviewsButtonOpensWhatSettingsSays() async throws {
        try await withShell { scope in
            let (shell, services) = (scope.shell, scope.services)
            await services.start()
            let settings = try #require(services.settings)
            shell.sideBar.openReviews()
            #expect(shell.reviewWindow == nil)
            expectEqual(shell.layout.layout.topFrame?.active, .reviews)
            _ = try await settings.edit { $0.reviewsWatch = true }
            shell.sideBar.openReviews()
            let review = try #require(shell.reviewWindow)
            let pr = try #require(PRKey(text: "Owner/Repo#7"))
            shell.reviews.links.openWindow(pr)
            #expect(shell.reviewWindow === review && review.page.pr == pr)
            expectEqual(shell.reviews.links.windowKey(), "\u{2318}P")
            // Checks gets the flow of its two buttons once Bifrost watches GitHub.
            let links = review.page.links
            await waitUntil { services.reviews?.rounds != nil }
            #expect(links.rerunner?() === services.reviews?.rerunner && links.rerunner?() != nil)
            #expect((links.fixer() != nil) == (services.sessions.status != .claudeNotFound))
            _ = try await settings.edit { $0.reviewsButtonOpensWindow = false }
            #expect(!shell.sideBar.opensReviewWindow())
            _ = try await settings.edit { $0.reviewsWatch = false }
            await services.reviews?.closeForQuit().value
        }
    }

    // A click on an alert goes where the Reviews button does, at the pull request it's about. What
    // you can only answer or apply in the PR Workspace always goes there, and so does a row with
    // something from the agent, its button and its menu. What only the main window can answer goes
    // there, and so does everything while Bifrost doesn't watch GitHub.
    @Test func anAlertOpensWhatSettingsSays() async throws {
        try await withShell { scope in
            let (shell, services) = (scope.shell, scope.services)
            await services.start()
            let settings = try #require(services.settings)
            _ = try await settings.edit { $0.reviewsWatch = true }
            let pr = try #require(PRKey(text: "Owner/Repo#7"))
            let next = try #require(PRKey(text: "Owner/Repo#8"))
            let closed = shell.layout.layout
            services.onReviewsClick(.newRequest(pr))
            let review = try #require(shell.reviewWindow)
            expectEqual(review.page.pr, pr)
            services.onReviewsClick(.draftReady(next))
            #expect(review.page.pr == next && review.page.section == .feedback)
            services.onReviewsClick(.newRequests(4))
            #expect(review.page.pr == next && shell.layout.layout == closed)
            services.onReviewsClick(.needsYou(pr, questions: 1))
            #expect(review.page.pr == pr && shell.layout.layout == closed)
            shell.reviews.links.openReview(next, .proposals)
            #expect(review.page.pr == next && shell.layout.layout == closed)
            services.onReviewsClick(.trustNeeded(pr.repo))
            expectEqual(review.page.pr, next)
            expectEqual(shell.layout.layout.topFrame?.active, .reviews)
            shell.layout.apply(.close(.reviews))
            _ = try await settings.edit { $0.reviewsButtonOpensWindow = false }
            let follow: [ReviewsNotice] = [
                .newRequest(pr), .newRequests(4), .draftReady(pr), .reviewed(pr), .reviewAsks(pr),
            ]
            for notice in follow {
                services.onReviewsClick(notice)
                expectEqual(review.page.pr, next, "\(notice)")
                expectEqual(shell.layout.layout.topFrame?.active, .reviews, "\(notice)")
                shell.layout.apply(.close(.reviews))
            }
            let still = shell.layout.layout
            services.onReviewsClick(.needsYou(pr, questions: 1))
            #expect(review.page.pr == pr && shell.layout.layout == still)
            shell.reviews.links.openReview(next, .proposals)
            #expect(review.page.pr == next && shell.layout.layout == still)
            services.onReviewsClick(.ciFixHeld(pr))
            #expect(review.page.pr == pr && shell.layout.layout == still)
            _ = try await settings.edit { $0.reviewsWatch = false }
            services.onReviewsClick(.needsYou(next, questions: 1))
            expectEqual(review.page.pr, pr)
            expectEqual(shell.layout.layout.topFrame?.active, .reviews)
            await services.reviews?.closeForQuit().value
        }
    }

    @Test func theMenuBarActsOnTheWindowInFront() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let front = Front()
            shell.keyWindow = { front.window }
            shell.onReviewFront = { front.changes.append($0) }
            #expect(shell.front == .main && !shell.runInFront(.closePanel))
            shell.openReviewWindow()
            let review = try #require(shell.reviewWindow)
            #expect(!shell.hasReviewFocus)
            front.window = review.window
            review.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
            #expect(shell.hasReviewFocus && shell.isReviewFront)
            // A mode is only the main window's.
            let mode = shell.window.modes.mode
            #expect(shell.runInFront(.mode(.borderless)) && shell.window.modes.mode == mode)
            #expect(!shell.runInFront(.checkForUpdates))
            let layout = shell.layout.layout
            #expect(shell.runInFront(.closePanel))
            #expect(shell.reviewWindow == nil && shell.layout.layout == layout)
            expectEqual(front.changes, [true, false])
        }
    }

    // About is no window of Bifrost's own, and Cmd+W still closes that one and no panel.
    @Test func anotherWindowInFrontKeepsTheMainOneAsItIs() async throws {
        try await withShell { scope in
            let about = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                styleMask: [.titled, .closable], backing: .buffered, defer: true)
            about.isReleasedWhenClosed = false
            scope.shell.keyWindow = { about }
            expectEqual(scope.shell.front, .other(closable: true))
            let layout = scope.shell.layout.layout
            #expect(scope.shell.runInFront(.closePanel))
            expectEqual(scope.shell.layout.layout, layout)
        }
    }

    @Test func theStopOfTheShellClosesTheReviewWindow() async throws {
        try await withShell { scope in
            scope.shell.openReviewWindow()
            let first = scope.shell.reviewWindow
            scope.shell.openReviewWindow()
            #expect(first != nil && scope.shell.reviewWindow === first)
            // Every one of them has the same card of Explain, which is only there with an agent.
            let explain = first?.page.links.explain
            #expect(explain === scope.shell.explainModel && explain?.isOffered == false)
            // Everything that changes GitHub is there.
            let links = first?.page.links
            #expect(links?.updater != nil && links?.ownChanges != nil && links?.sendsFixes == true)
            #expect(links?.merger != nil)
            #expect(!scope.shell.offersExplain)
            await scope.services.start()
            #expect(explain?.isOffered == true && scope.shell.offersExplain)
            scope.shell.detach()
            #expect(scope.shell.reviewWindow == nil)
        }
    }
}

extension ShellTests {
    // The agent of Explain and what it started are gone once Bifrost quits.
    @Test func aQuitEndsTheRunOfExplain() async throws {
        try await withShell { scope in
            await scope.services.start()
            let shell = scope.shell
            shell.openReviewWindow()
            let pids = scope.fake.folder.appending("explain-pids")
            let script = """
                #!/bin/sh
                [ "$1" = --version ] && echo '2.1.318 (Claude Code)' && exit 0
                [ "$1" = -p ] || exit 1
                /bin/sleep 60 &
                echo "$$ $!" > '\(pids).new' && /bin/mv '\(pids).new' '\(pids)'
                exec /bin/sleep 60
                """
            try script.write(toFile: scope.fake.claude, atomically: false, encoding: .utf8)
            let commit = try #require(CommitID(String(repeating: "a", count: 40)))
            shell.explainModel.explain(
                FindingPlace(path: "a.swift", line: 1, side: .right),
                in: try #require(FileDiff(old: ["a"], new: ["a"], changes: [])),
                seen: .init(
                    bases: FullBases(
                        head: commit, tip: commit,
                        base: ReviewedBase(branch: "main", mergeBases: [commit])),
                    scope: .all, isSinceViewed: false),
                repo: try #require(RepoName("owner-a/repo-a")))
            expectEqual(shell.explainModel.card?.state, .asking)
            shell.explainModel.send()
            func running() -> [pid_t] {
                let data = FileManager.default.contents(atPath: pids) ?? Data()
                return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
                    .compactMap { pid_t($0) }
            }
            try #require(await waitUntil { running().count == 2 })
            let started = running()
            await withCheckedContinuation { done in shell.quit { done.resume() } }
            #expect(shell.explainModel.card == nil)
            #expect(
                await waitUntil(within: .seconds(30)) {
                    started.allSatisfy { kill($0, 0) == -1 && errno == ESRCH }
                })
        }
    }
}

// The ways into Settings (docs/behaviour/settings.md, "Links and Back").
extension ShellTests {
    @Test func theMenuAndTheReviewWindowOpenSettings() async throws {
        try await withShell { scope in
            let shell = scope.shell
            await scope.services.start()
            #expect(await waitUntil { shell.settingsModel != nil })
            let model = try #require(shell.settingsModel)
            shell.openSettings()
            expectEqual(model.opens, 1)
            model.navigator.search("flash")
            shell.openHelp(.shortcuts)
            #expect(!model.navigator.isSearching && model.navigator.page == .keyboard)
            shell.openReviewWindow()
            try #require(shell.reviewWindow).page.links.openSettings()
            expectEqual(model.navigator.page, .pullRequests)
            shell.openHelp(.performance)
            #expect(shell.layout.layout.frame(of: .performance) != nil)
        }
    }

    // Every open of Settings goes to its window, and Back returns to the part that the link was in.
    // Cmd+W closes the window and no panel.
    @Test func theWindowTakesEveryOpenOfSettings() async throws {
        try await withShell { scope in
            let shell = scope.shell
            await scope.services.start()
            #expect(await waitUntil { shell.settingsModel != nil })
            let model = try #require(shell.settingsModel)
            let window = try #require(shell.settingsWindow).window
            let front = Front()
            shell.keyWindow = { front.window }
            shell.layout.apply(.open(.settings))
            #expect(shell.layout.layout.frame(of: .settings) == nil)
            front.window = window
            expectEqual(shell.front, .other(closable: true))
            #expect(shell.settingsSheetWindow === window)
            // An entry of the Event log opens the row it names, and every name it uses is a row.
            shell.openSettingsFromEventLog(at: GeneralRow.startAtLogin.rawValue)
            expectEqual(model.navigator.marked, SettingsTarget(.general(.startAtLogin)))
            for name in ["Live details", "Slack", GeneralRow.accountUsage.rawValue] {
                #expect(SettingsRow.all.contains { $0.name == name }, "\(name)")
            }
            model.navigator.back()
            #expect(shell.layout.layout.frame(of: .eventLog) != nil)
            let layout = shell.layout.layout
            #expect(shell.runInFront(.closePanel))
            expectEqual(shell.layout.layout, layout)
            shell.detach()
        }
    }
}

// How somebody gets to the send box in the details of an Overview.
enum WayToTheField: CaseIterable { case press, tab, key }

// One session is open in the Overview and has the keyboard, and another one is in the details next
// to it.
@MainActor
private struct SessionAndDetails {
    static let open = FakeClaude.alpha.sessionId
    static let answered = FakeClaude.gamma.sessionId

    let shell: Shell
    let window: BifrostWindow
    let chat: PanelID
    let overview: PanelID
    let box: SendBoxView

    init(_ scope: ShellScope) async throws {
        let shell = scope.shell
        let window = shell.window.window
        window.actsAsKey = true
        try scope.fake.setAgents([FakeClaude.alpha, FakeClaude.gamma])
        await scope.services.start()
        await waitUntil {
            shell.runner != nil
                && shell.selection.ownedIds.isSuperset(of: [Self.open, Self.answered])
        }
        // It has a send box as well, and shows from the start.
        shell.layout.apply(.close(.selectedItem))
        shell.layout.openChat(Self.open)
        (self.shell, self.window) = (shell, window)
        chat = .chat(try #require(SessionID(Self.open)))
        overview = try #require(shell.layout.layout.overview(with: chat))
        await waitUntil { shell.chats.focusedSession == Self.open }
        shell.overviews.toggleDetails(overview)
        shell.selection.selectedId = Self.answered
        await waitUntil {
            shell.canvas.layoutSubtreeIfNeeded()
            return firstView(SendBoxView.self, in: shell.canvas)?.sessionId == Self.answered
        }
        box = try #require(firstView(SendBoxView.self, in: shell.canvas))
    }

    var hasKeyboard: Bool {
        shell.chats.focusedSession == Self.open
            && window.firstResponder === shell.chats.terminal(Self.open)?.view
    }

    // The keyboard is in the field and the session doesn't think that it has it.
    var isInField: Bool { box.hasFocus && shell.chats.focusedSession == nil }

    func send(_ id: String, _ mods: Set<USKeyboard.Mod> = []) throws {
        for down in [true, false] {
            let event = USKeyboard.keyEvent(
                down: down, id: id, mods: mods, isRepeat: false, window: window)
            UITestApp.send(try #require(event), to: window)
        }
    }
}

// The keyboard in an Overview that has a session open (docs/behaviour/windows.md, "Sessions in the
// Overview"): what's typed next to the session never goes to it.
extension ShellTests {
    @Test(arguments: WayToTheField.allCases, [false, true])
    func aFieldBesideAnOpenSessionGetsTheLetters(
        _ way: WayToTheField, fromAnotherPanel: Bool
    ) async throws {
        try await withShell { scope in
            let s = try await SessionAndDetails(scope)
            let shell = s.shell
            await waitUntil { s.hasKeyboard }
            if fromAnotherPanel {
                shell.layout.apply(.open(.eventLog))
                await waitUntil { !s.hasKeyboard }
            }
            switch way {
            case .press: try press(s.box.field, in: s.window)
            case .tab: #expect(s.window.makeFirstResponder(s.box.field))
            case .key: try s.send("m", [.meta, .shift])
            }
            #expect(s.box.hasFocus)
            // The chat takes the keyboard in a turn of its own, so it gets a few.
            try await Task.sleep(for: .milliseconds(100))
            for letter in ["h", "i"] { try s.send(letter) }
            expectEqual(shell.runner?.unsent.message(SessionAndDetails.answered), "hi")
            #expect(s.isInField)
            if fromAnotherPanel {
                // Nor does it come back to the session once the other panel has gone.
                shell.layout.apply(.close(.eventLog))
                try await Task.sleep(for: .milliseconds(100))
                #expect(s.isInField)
            }
            // The field belongs to the Overview, so that's what closes, with the session in it.
            shell.commands.run(.closePanel)
            #expect(shell.layout.layout.frame(of: s.overview) == nil)
            expectEqual(shell.layout.layout.overview(with: s.chat), s.overview)
        }
    }

    // The tiles, the details, the line beside them and the title bar are the Overview. The session
    // itself keeps the keyboard.
    @Test func aPressBesideTheSessionTakesTheKeyboardFromIt() async throws {
        try await withShell { scope in
            let s = try await SessionAndDetails(scope)
            let (shell, canvas) = (s.shell, s.shell.canvas)
            let frame = try #require(shell.layout.layout.frame(of: s.overview))
            let view = try #require(canvas.frameView(frame.id))
            let terminal = try #require(shell.chats.terminal(SessionAndDetails.open)).view
            await waitUntil { s.hasKeyboard }
            try windowSeesPress(on: terminal, in: s.window)
            #expect(s.hasKeyboard)
            for part in [
                firstView(OverviewListView.self, in: view),
                firstView(SelectedItemPanel.self, in: view), view.panes.line, view.titleBar,
            ].compactMap(\.self) as [NSView] {
                shell.layout.apply(.activate(s.chat))
                await waitUntil { s.hasKeyboard }
                try windowSeesPress(on: part, in: s.window)
                #expect(shell.chats.focusedSession == nil, "\(type(of: part))")
                #expect(s.window.firstResponder !== terminal, "\(type(of: part))")
            }
        }
    }
}

// The window looks at a press before any view gets it. The rest of the way is press(_:in:).
@MainActor
@discardableResult
private func windowSeesPress(on view: NSView, in window: NSWindow) throws -> NSEvent {
    let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    let event = try #require(
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: middle, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: 1))
    window.sendEvent(event)
    return event
}

// A press as AppKit gives it: the window first, then the recognisers of the view and of what it's
// in, and then the view, which takes the keyboard. (A text view waits for the release there.)
@MainActor
private func press(_ field: NSView, in window: NSWindow) throws {
    field.scrollToVisible(field.bounds)
    let event = try windowSeesPress(on: field, in: window)
    var view: NSView? = field
    while let under = view {
        for recogniser in under.gestureRecognizers { recogniser.mouseDown(with: event) }
        view = under.superview
    }
    #expect(window.makeFirstResponder(field))
}

@MainActor
private func firstView<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> Kind? {
    if let found = view as? Kind { return found }
    return view.subviews.lazy.compactMap { firstView(kind, in: $0) }.first
}
