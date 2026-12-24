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
private final class ShellScope {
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
    // The folder that stands in for the per-user temporary folder.
    let temporary: URL
    // The presentation options that the window asks for. The test never changes the menu bar.
    var presentations: [NSApplication.PresentationOptions] = []

    // environment: the env of the start, for example the key that asks for the Setup dialog.
    // noClaude: the PATH of the services has no claude. clock: the clock of the services.
    // livePlugin: the plugin list of claude has Live details on (LivePluginRunner). moduleHost:
    // the module host of the start, which no test runs, and moduleHostProblem says why the build
    // has none. notifier: the notifier of the services, else the recorder. poller: the account
    // usage poller of the services, else none. The module job folders go in the fake's folder,
    // never the real temporary folder, and leftJob leaves a job's folder in this home's job root
    // before the shell starts, as a quit in the middle of a job would. layoutMode: the layout
    // saved in ui-state.json before the shell is made. headless false gives a test home's normal
    // window, whose show is a no-op here, so it shows without ever becoming key. starting changes
    // the start before the shell is made from it, as the app does to lock the modules' files.
    init(
        environment: [String: String] = [:], noClaude: Bool = false,
        clock: any Clock<Duration> = ContinuousClock(), livePlugin: Bool = false,
        moduleHost: String? = nil, moduleHostProblem: HostProblem? = nil,
        notifier: (any Notifier)? = nil, poller: AccountPoller? = nil, leftJob: Bool = false,
        layoutMode: LayoutMode = .panels, headless: Bool = true,
        starting: @MainActor (Shell.Start, AppServices) async throws -> Shell.Start = { start, _ in
            start
        }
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
            speechEngine: { _ in engine }, notifier: notifier ?? RecordingNotifier(),
            poller: poller, modSource: resources.appending(path: "live-mod"),
            skillsSource: resources.appending(path: "bifrost-skills"))
        await services.openUIStores()
        let uiStore = try #require(services.uiState)
        let windowStore = try #require(services.windowState)
        self.uiStore = uiStore
        self.windowStore = windowStore
        uiStore.change { $0.layoutMode = layoutMode }
        let temporary = URL(filePath: fake.folder.appending("tmp"), directoryHint: .isDirectory)
        self.temporary = temporary
        if leftJob {
            let job = Shell.jobsRoot(support: services.supportFolder, temporary: temporary)
                .appending(path: "ideas", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            try Data("left".utf8).write(to: job.appending(path: "left.txt"))
        }
        let start = Shell.Start(
            title: "Bifrost Dev", testHome: true, headless: headless, debugBuild: false,
            environment: environment, moduleHost: moduleHost,
            moduleHostProblem: moduleHostProblem, temporaryFolder: temporary)
        shell = Shell(
            start: try await starting(start, services), services: services, uiStore: uiStore,
            windowStore: windowStore, keys: KeyMap.defaults, moduleParts: parts.moduleParts,
            menu: { _ in })
        shell.window.setPresentation = { [unowned self] in presentations.append($0) }
        // A test never orders a window front.
        shell.window.present = { _, _ in }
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
        // The module hub and Heimdall's core open their stores in the background, and an open
        // makes the Modules folder, so the scope waits for both opens.
        await shell.modules.waitForOpen()
        await shell.modules.waitForWrites()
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

    // This home's job root.
    var jobsRoot: URL { Shell.jobsRoot(support: services.supportFolder, temporary: temporary) }

    // Writes a module called Ideas into a folder of the test home, turns Developer mode on, loads
    // the module and allows what it asks for in Heimdall's panel. panels names its panels, and
    // asks gives each permission's id and reason.
    func loadModule(
        _ id: String, panels: [String] = ["main"], asks: [(String, String)] = []
    ) async throws -> ModuleEntry {
        let folder = fake.home.appending(path: "code/\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let panelList = panels.map { #"{"id":"\#($0)","title":"\#($0)"}"# }
        let askList = asks.map { #"{"id":"\#($0.0)","reason":"\#($0.1)"}"# }
        var manifest = #"{"framework":1,"id":"\#(id)","name":"Ideas","version":"1.0.0","#
            + #""panels":[\#(panelList.joined(separator: ","))]"#
        if !askList.isEmpty {
            manifest += #","permissions":[\#(askList.joined(separator: ","))]"#
        }
        try Data((manifest + "}").utf8).write(to: folder.appending(path: "bifrost-module.json"))
        try Data("void 0;\n".utf8).write(to: folder.appending(path: "module.js"))
        var settings = BifrostSettings.Settings()
        settings.developerMode = true
        shell.apply(settings)
        let core = try #require(shell.modules.core)
        let load = Task { await shell.modules.load(folder: folder) }
        if !asks.isEmpty {
            await waitUntil { core.desk.current != nil }
            let item = try #require(core.desk.current)
            core.desk.answer(true, item: item.id)
        }
        #expect(await ended(load) == nil)
        return try #require(shell.modules.entry(id))
    }

    // Writes a module's two files into a folder of the test home, as an author's build would.
    func writeModule(_ files: (manifest: Data, code: Data), to name: String) throws -> URL {
        let folder = fake.home.appending(path: "code/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.manifest.write(to: folder.appending(path: ModuleFolder.manifestName))
        try files.code.write(to: folder.appending(path: ModuleFolder.codeName))
        return folder
    }

    // Installs the module in the folder and allows it in Heimdall's panel, which asks every
    // time, then gives its entry as the hub runs it.
    func installModule(_ id: String, from folder: URL) async throws -> ModuleEntry {
        let installed = try #require(shell.installed)
        let core = try #require(shell.modules.core)
        let install = Task { await installed.installFromFolder(folder) }
        await waitUntil { core.desk.current != nil }
        let item = try #require(core.desk.current)
        core.desk.answer(true, item: item.id)
        #expect(await install.value == nil)
        return try #require(shell.modules.entry(id))
    }
}

// The code host the shell's installs, updates and checks read GitHub through. It serves one
// scripted latest release for any repo, gives every repo the same id and counts every call.
private final class ScriptedHost: CodeHost {
    private struct State {
        var release: Result<ReleaseInfo, ReleaseRefusal> = .failure(.notFoundSignIn)
        var files: [Int: Data] = [:]
        var calls = 0
    }

    // The commit every tag points at, and every repo's id.
    static let commit = String(repeating: "ab", count: 20)
    static let repoID = 1_296_269

    private let state = Mutex(State())

    var calls: Int { state.withLock { $0.calls } }

    // The latest release from now on: the tag, and the two files under their own digests.
    func serve(tag: String, files: (manifest: Data, code: Data)) throws {
        let version = try #require(ModuleVersion.fromTag(tag))
        let release = ReleaseInfo(
            tag: tag, version: version, notes: "",
            manifest: ReleaseAsset(
                id: 1, name: ModuleFolder.manifestName, size: files.manifest.count,
                sha256: ModuleCode.sha256(of: files.manifest)),
            code: ReleaseAsset(
                id: 2, name: ModuleFolder.codeName, size: files.code.count,
                sha256: ModuleCode.sha256(of: files.code)))
        state.withLock {
            $0.release = .success(release)
            $0.files = [1: files.manifest, 2: files.code]
        }
    }

    func latestRelease(_ repo: GitHubRepo) async -> Result<ReleaseInfo, ReleaseRefusal> {
        state.withLock { state in
            state.calls += 1
            return state.release
        }
    }

    func commit(of tag: String, in repo: GitHubRepo) async -> Result<String, ReleaseRefusal> {
        state.withLock { $0.calls += 1 }
        return .success(Self.commit)
    }

    func download(
        _ asset: ReleaseAsset, in repo: GitHubRepo, limit: Int
    ) async -> Result<Data, ReleaseRefusal> {
        state.withLock { state in
            state.calls += 1
            return state.files[asset.id].map { .success($0) } ?? .failure(.badAnswer)
        }
    }

    func repoID(_ repo: GitHubRepo) async -> Result<Int, ReleaseRefusal> {
        state.withLock { $0.calls += 1 }
        return .success(Self.repoID)
    }
}

// A folder watcher that only keeps what it was asked to watch.
@MainActor
private final class QuietWatcher: FolderWatching {
    private(set) var folders: Set<String> = []

    func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        self.folders = folders
    }

    func stop() { folders = [] }
}

// What the shell makes in a build with the module host, counted: the code host and the watchers.
@MainActor
private final class RecordingParts {
    let host = ScriptedHost()
    private(set) var hostsMade = 0
    private(set) var watchers: [QuietWatcher] = []

    var moduleParts: ShellModuleParts {
        ShellModuleParts(
            codeHost: { _ in
                self.hostsMade += 1
                return self.host
            },
            watcher: {
                let watcher = QuietWatcher()
                self.watchers.append(watcher)
                return watcher
            })
    }
}

// A module's two files at the version, with the code's SHA-256 in the manifest and the panels'
// ids, titles and icons.
private func moduleFiles(
    _ id: String, version: String,
    panels: [(id: String, title: String, icon: String?)] = [("main", "Demo", "list")],
    asks: [(id: String, reason: String)] = []
) -> (manifest: Data, code: Data) {
    let code = Data("globalThis.version = \"\(version)\";\n".utf8)
    let panelList = panels.map { panel in
        let icon = panel.icon.map { #","icon":"\#($0)""# } ?? ""
        return #"{"id":"\#(panel.id)","title":"\#(panel.title)"\#(icon)}"#
    }
    let askList = asks.map { #"{"id":"\#($0.id)","reason":"\#($0.reason)"}"# }
    let permissions =
        asks.isEmpty ? "" : #""permissions":[\#(askList.joined(separator: ","))],"#
    let manifest =
        #"{"codeSha256":"\#(ModuleCode.sha256(of: code))","framework":1,"id":"\#(id)","#
        + #""name":"Demo","panels":[\#(panelList.joined(separator: ","))],"#
        + permissions + #""version":"\#(version)"}"#
    return (Data(manifest.utf8), code)
}

// A module's notification through the notify service's grant check, as its run's call reaches
// it.
@MainActor
private func notify(
    from module: ModuleEntry, in core: HeimdallCore, title: String, body: String
) async {
    let calling = CallingModule(
        entry: module, isOn: { true }, allows: { core.granted($0, to: module) })
    _ = await core.notifyService.notify(title: title, body: body, for: calling)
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

// A Keychain read that gives a login, for the account usage poller. It runs no program.
private struct FakeLogin: CommandRunner {
    func run(_ command: Command) async -> ExecResult {
        ExecResult(
            .exited(0),
            stdout: #"{"claudeAiOauth":{"accessToken":"fake-access-token-for-tests","#
                + #""expiresAt":4102444800000}}"#)
    }
}

// A Keychain read that the user refuses. It runs no program.
private struct RefusedLogin: CommandRunner {
    func run(_ command: Command) async -> ExecResult { ExecResult(.exited(51)) }
}

// The account usage answer: 10% of the 5-hour window and 95.4% of the 7-day window.
private struct AccountAnswer: UsageFetcher {
    static let body = Data(
        """
        {"five_hour":{"utilization":10,"resets_at":"2100-01-01T00:00:00+00:00"},\
        "seven_day":{"utilization":95.4,"resets_at":"2100-01-07T00:00:00+00:00"}}
        """.utf8)

    func fetch(token: String, timeout: Duration) async -> UsageResponse? {
        UsageResponse(status: 200, body: Self.body)
    }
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

// Run the body with a new scope, then finish the scope, also when the body throws.
@MainActor
private func withShell(
    environment: [String: String] = [:], noClaude: Bool = false,
    clock: any Clock<Duration> = ContinuousClock(), livePlugin: Bool = false,
    moduleHost: String? = nil, moduleHostProblem: HostProblem? = nil,
    notifier: (any Notifier)? = nil, poller: AccountPoller? = nil, leftJob: Bool = false,
    layoutMode: LayoutMode = .panels, headless: Bool = true,
    starting: @MainActor (Shell.Start, AppServices) async throws -> Shell.Start = { start, _ in
        start
    },
    _ body: (ShellScope) async throws -> Void
) async throws {
    let scope = try await ShellScope(
        environment: environment, noClaude: noClaude, clock: clock, livePlugin: livePlugin,
        moduleHost: moduleHost, moduleHostProblem: moduleHostProblem, notifier: notifier,
        poller: poller, leftJob: leftJob, layoutMode: layoutMode, headless: headless,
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
            try await runner.beginSession(spec)
            await waitUntil { runner.error != nil }
            #expect(
                runner.error
                    == ActionRunner.startFailedText(name: spec.name, .trust(dir: folder)))
            #expect(scope.fake.commandRuns().filter { $0.hasPrefix("--bg ") }.count == 2)
            #expect(runner.starting.isEmpty)
            #expect(!scope.shell.reviews.trust.isAsking)
            #expect(runner.unsent.promptToShow() == "Look into it")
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
            #expect(shell.settingsState == .null)
            let notOpen = await shell.changeSettings(["interfaceScale": 120])
            #expect(notOpen == SettingsPatchRefusal.notOpen.message)
            await scope.services.start()
            await waitUntil { shell.settingsModel != nil }
            let model = try #require(shell.settingsModel)
            let store = try #require(scope.services.settings)
            #expect(model.store === store)
            #expect(model.opens == 1 && model.navigator.page == .keyboard)
            #expect(shell.waitingSettings == nil)
            #expect(model.links.appFinder != nil)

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
            #expect(await waitUntil { scope.shell.settingsModel != nil })
            let model = try #require(scope.shell.settingsModel)
            let store = try #require(scope.services.settings)
            try await store.edit { $0.startAtLogin = true }
            #expect(await waitUntil { model.links.loginItemProblem() == .needsApproval })
            model.links.onOpen()
            #expect(model.links.loginItemProblem() == .needsApproval)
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
            let manifest = #"{"framework":1,"id":"ideas","name":"Ideas","version":"1.0.0","#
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

    // A Load or a Reload that Bifrost cancelled, as Developer mode going off does, says nothing
    // in Settings: the Load ends as a closed picker does and the Reload has no text, while every
    // other refusal shows its own.
    @Test func aCancelledLoadOrReloadShowsNoText() {
        #expect(Shell.moduleLoad(nil) == .loaded)
        #expect(Shell.moduleLoad(.cancelled) == .cancelled)
        #expect(Shell.moduleLoad(.notAllowed) == .refused(LoadRefusal.notAllowed.text))
        #expect(Shell.reloadText(nil) == nil)
        #expect(Shell.reloadText(.cancelled) == nil)
        #expect(Shell.reloadText(.moreNotAllowed) == LoadRefusal.moreNotAllowed.text)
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
            #expect(await answer.value == false)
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

    // A refused box notification gives one row in the Event log, also after a second refusal.
    @Test func aRefusedNotificationGivesOneLineInTheEventLog() async throws {
        try await withShell { scope in
            scope.shell.alerts.refused()
            scope.shell.alerts.refused()
            await waitUntil { !scope.services.eventLog.entries.isEmpty }
            // The gap of the batcher ends on the clock of the services, so a second line would
            // be in the entries now.
            await scope.services.eventLog.batchTimer?.value
            #expect(
                scope.services.eventLog.entries.map(\.record) == [EventLog.notificationRefused])
            #expect(scope.services.eventLog.entries.first?.run?.count == 2)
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
            #expect(shell.live.notice == .loading)
            await waitUntil { !body.hintButton.isHidden }
            #expect(!body.hintButton.isHidden)
            await scope.services.start()
            await waitUntil { shell.live.notice.isOn }
            #expect(shell.live.notice == .on(sessions: 0))
            await waitUntil { body.hintButton.isHidden }
            #expect(body.hintButton.isHidden)
            #expect(await shell.runPluginAction(.disable, skills: false) == nil)
            #expect(shell.live.notice == .off)
            await waitUntil { !body.hintButton.isHidden }
            #expect(!body.hintButton.isHidden)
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
    // problem, and the button shows the dot. With a test home that does not ask for it, no Setup
    // dialog opens. The state of the test port gives the two statuses.
    @Test func theLiveModelGetsTheControlsAndGivesTheDot() async throws {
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
            #expect(live.status?.error == "claude was not found.")
            #expect(live.skillsStatus?.skills.count == 8)
            let found = await scope.shell.runPluginAction(.install, skills: false)
            #expect(found == "claude was not found.")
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
            #expect(live.status?.error == LiveTexts.claudeStillNotFound)
            #expect(live.skillsStatus?.error == LiveTexts.claudeStillNotFound)
            #expect(live.skillsStatus?.skills.count == 8)
            #expect(services.sessions.status == .claudeNotFound)

            try FileManager.default.createSymbolicLink(
                atPath: scope.fake.folder.appending("home/claude"),
                withDestinationPath: scope.fake.claude)
            async let first: Void = live.press(.retry, .live, confirm: nil)
            async let second: Void = live.press(.retry, .skills, confirm: nil)
            _ = await (first, second)
            #expect(services.liveSources != nil)
            #expect(live.status?.error != LiveTexts.claudeStillNotFound)
            #expect(await waitUntil { services.sessions.loaded })
            #expect(services.sessions.rows.count == 2)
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
            services.onReviewsClick(.newRequest(try #require(PRKey(text: "Owner/Repo#7"))))
            #expect(shell.reviewWindow == nil)
            #expect(shell.window.isOpen)
            #expect(shell.layout.layout.topFrame?.active == .reviews)
            let settings = try #require(services.settings)
            _ = try await settings.edit { $0.reviewsWatch = true }
            #expect(await waitUntil { parts.store != nil })
            await parts.settled()
            // The idle stop knows which session is up in the PR Workspace.
            let session = try #require(SessionID(FakeClaude.alpha.sessionId))
            shell.reviewChat = session
            #expect(parts.rounds?.sessions.shown == session.text)
            shell.reviewChat = nil
            #expect(parts.rounds?.sessions.shown == nil)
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
            shell.settingsLinks().reviews.confirmPushMerges()
            #expect(parts.mergePushConsent == true)
            shell.settingsLinks().reviews.confirmFixCI()
            #expect(parts.ciConsent == true)
            let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
            shell.reviews.proposals.open(pr)
            #expect(shell.layout.layout.frame(of: .answer) != nil)
            _ = try await settings.edit { $0.reviewsWatch = false }
            #expect(await waitUntil { parts.store == nil })
            #expect(shell.layout.layout.frame(of: .answer) == nil)
            #expect(shell.reviews.proposals.flow == nil)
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
            #expect(shown.frames.contains { $0.panels.contains(chat) })
            await withCheckedContinuation { done in scope.shell.quit { done.resume() } }
            let saved = await UIStateStore.open(
                file: scope.plan.uiStateFile, clock: ManualClock(), log: Recorder<StoreEvent>())
            #expect(saved.state.current == shown)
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
            #expect(shell.layout.layout.frame(of: .chat(alpha)) != nil)
            await waitUntil { !FileManager.default.fileExists(atPath: old) }
            let store = try #require(scope.services.settings)
            _ = try await store.edit { $0.slashCommands = ["/review"] }
            #expect(runner.context(FakeClaude.alpha.sessionId).slashFavourites == ["/review"])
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
            shell.layout.apply(.open(.dailyUpdate))
            #expect(shell.layout.layout.snapshot == snapshot)
            #expect(shell.fixed.front == .panel(.dailyUpdate))
            #expect(shell.chats.focusedSession == nil)
            // Closing the tab brings the chat and its focus back.
            shell.layout.apply(.close(.dailyUpdate))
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
            #expect(links.layoutMode() == .panels)
            shell.layout.apply(.open(.eventLog))
            links.requestLayoutMode(.fixed)
            #expect(shell.layout.router == nil)
            #expect(await waitUntil { shell.layout.router === shell.fixed })
            #expect(links.layoutMode() == .fixed)
            #expect(shell.fixed.opened.isEmpty)
            shell.layout.apply(.open(.settings))
            #expect(shell.fixed.opened.isEmpty)
            shell.setLayoutMode(.fixed)
            links.requestLayoutMode(.panels)
            #expect(await waitUntil { shell.layout.router == nil })
            #expect(links.layoutMode() == .panels)
            #expect(scope.uiStore.state.layoutMode == .panels)
            #expect(shell.layout.layout.topFrame?.active == .eventLog)
            #expect(store.settings == BifrostSettings.Settings())
        }
        try await withShell(layoutMode: .fixed) { scope in
            let shell = scope.shell
            let links = shell.settingsLinks()
            #expect(links.layoutMode() == .fixed)
            shell.layout.apply(.open(.dailyUpdate))
            shell.layout.apply(.open(.eventLog))
            shell.fixed.showFront(.panel(.dailyUpdate))
            #expect(shell.layout.layout.frame(of: .dailyUpdate) == nil)
            let body = try #require(shell.dailyUpdate.panels.body(for: .dailyUpdate))
            links.requestLayoutMode(.panels)
            #expect(await waitUntil { shell.layout.router == nil })
            // Every tab comes back as a panel with the body it had, the front one on top.
            #expect(shell.layout.layout.frame(of: .eventLog) != nil)
            #expect(shell.layout.layout.topFrame?.active == .dailyUpdate)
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
            let load = Task { await shell.modules.load(folder: folder) }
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
            #expect(pick.module == "ideas")
            let heimdall = try #require(shell.heimdall)
            #expect(!heimdall.picker.connected())
            #expect(await heimdall.picker.channels("ideas") == .failure(.notConnected))
            // The settings haven't opened here, so the open waits with the row it goes to.
            heimdall.picker.openSettings()
            #expect(shell.waitingSettings?.target == SettingsTarget(.modules(.slack)))
        }
    }

    // A build with the module host has Heimdall's panel, whose body comes from its own part on
    // the core's desk. A build with no host has neither the core nor the panel.
    @Test func heimdallsPanelHasItsBody() async throws {
        try await withShell { scope in
            #expect(scope.shell.modules.core == nil)
            #expect(scope.shell.heimdall == nil)
        }
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let heimdall = try #require(shell.heimdall)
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
            #expect(await shell.testHomeState(testHome: nil) == [:])
            let state = await shell.testHomeState(testHome: scope.fake.home)
            let fields: [String: JSONValue] = [
                "windowNumber": .int(shell.window.window.windowNumber),
                "heimdall": ["current": .null, "channelsLoaded": .bool(false)], "slack": .null,
            ]
            #expect(state == fields)
        }
        try await withShell { scope in
            #expect(await scope.shell.testHomeState(testHome: nil) == [:])
            let state = await scope.shell.testHomeState(testHome: scope.fake.home)
            #expect(state["heimdall"] == .null)
            #expect(state["windowNumber"] == .int(scope.shell.window.window.windowNumber))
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
            #expect(shell.heimdallLinks.notificationsOn())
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

    // With Notifications off in Settings, a module's notification shows nothing, whether it comes
    // through the core or straight to the shell's link, and before the settings open it's off.
    @Test func notificationsOffShowNothing() async throws {
        let notifier = FakeNotifier()
        try await withShell(moduleHost: Self.noHost, notifier: notifier) { scope in
            let shell = scope.shell
            #expect(!shell.heimdallLinks.notificationsOn())
            await scope.services.start()
            let store = try #require(scope.services.settings)
            try await store.edit { $0.notifications = false }
            let module = try await scope.loadModule("ideas", asks: [("notify", "To say hello.")])
            let core = try #require(shell.modules.core)
            #expect(!shell.heimdallLinks.notificationsOn())
            #expect(core.granted(.notify, to: module))
            await notify(from: module, in: core, title: "Hello", body: "")
            shell.heimdallLinks.notify("ideas", "Ideas: Hello", "")
            #expect(!notifier.shown.contains { $0.source == .module(id: "ideas") })
        }
    }

    // A module's session list comes from the rows of the session list, each with its short id,
    // which the core needs to leave out the sessions Discuss started. Its usage is the session
    // usage while there are no account values, and a service's times are whole milliseconds. A
    // test home checks no status page, so the list of services is empty.
    @Test func theSessionSummariesComeFromTheRows() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let links = scope.shell.heimdallLinks
            #expect(links.sessions().isEmpty)
            #expect(links.usage() == nil)
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 2 }
            let rows = scope.services.sessions.rows
            let summaries = links.sessions()
            #expect(summaries.map(\.id) == rows.map(\.sessionId))
            #expect(summaries.map(\.shortId) == rows.map { $0.shortId?.text })
            #expect(Set(summaries.compactMap(\.shortId)) == ["5a0e0001", "5a0e0002"])
            #expect(summaries.map(\.name) == rows.map(\.name))
            #expect(summaries.map(\.state) == rows.map(\.state))
            #expect(summaries.map(\.folder) == rows.map(\.cwd))
            #expect(summaries.map(\.branch) == rows.map(\.branch))
            #expect(summaries.map(\.lastActivity) == rows.map(\.lastActivity))

            let registry = try #require(scope.services.registry)
            let now = Int(Date().timeIntervalSince1970 * 1000)
            let limits = RateLimits(
                fiveHour: RateWindow(usedPercent: 94.6, resetsAt: now + 3_600_000))
            registry.pushLive(
                .usage(
                    sessionId: FakeClaude.alpha.sessionId, at: now,
                    LiveUsage(rateLimits: limits)))
            await waitUntil { links.usage() != nil }
            let usage = try #require(links.usage())
            #expect(usage.source == "session")
            #expect(usage.fiveHour == UsageWindow(usedPercent: 95, resetsAt: now + 3_600_000))
            #expect(usage.sevenDay == nil)

            #expect(await links.serviceStatus().isEmpty)
            let at = Date(timeIntervalSince1970: 1_800_000_000.5)
            let status = ServiceStatus(
                id: .github, level: .minor, since: at,
                incidents: [
                    Incident(name: "Slow", impact: .minor, status: "investigating", startedAt: at)
                ], checkedAt: at)
            let incident = IncidentSummary(
                name: "Slow", impact: "minor", status: "investigating",
                startedAt: 1_800_000_000_500)
            #expect(
                Shell.serviceSummaries([status]) == [
                    ServiceSummary(
                        id: "github", name: "GitHub", level: "minor", since: 1_800_000_000_500,
                        checkedAt: 1_800_000_000_500, incidents: [incident])
                ])
        }
    }

    // Settings > Modules reaches Heimdall's core: each row shows its tier, the permissions with
    // their reasons and whether each grant counts, and the module jobs group. A switch turned off
    // takes the grant away at once, and one turned on asks in Heimdall's panel and only counts
    // after Allow. The model and the cap reach the record. A Bifrost Dev build that names a host
    // it hasn't built says so, and has no core.
    @Test func settingsLinksReachTheCore() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let core = try #require(shell.modules.core)
            let links = shell.settingsLinks().modules
            #expect(links.hostProblem() == nil)
            _ = try await scope.loadModule(
                "ideas",
                asks: [
                    ("notify", "To say hello."), ("llm-jobs", "To sum up."),
                    ("llm-jobs-auto", "To sum up each morning."),
                ])
            #expect(shell.layout.layout.frame(of: .heimdall) == nil)
            // llm-jobs-auto only counts with llm-jobs, so its switch is off and can't change
            // while llm-jobs is off.
            func permissions(_ notify: Bool, jobs: Bool = true) -> [ModulePermissionRow] {
                [
                    ModulePermissionRow(
                        id: "notify", title: ModulePermission.notify.title,
                        reason: "To say hello.", on: notify),
                    ModulePermissionRow(
                        id: "llm-jobs", title: ModulePermission.jobs.title,
                        reason: "To sum up.", on: jobs),
                    ModulePermissionRow(
                        id: "llm-jobs-auto", title: ModulePermission.jobsAuto.title,
                        reason: "To sum up each morning.", on: jobs, enabled: jobs),
                ]
            }
            let row = try #require(links.rows().first)
            #expect(row.tier == "Standard")
            #expect(row.permissions == permissions(true))
            #expect(row.jobs == ModuleJobsRow(model: .standard, cap: 50, usedToday: 0))

            links.setPermission("ideas", "notify", false)
            #expect(links.rows().first?.permissions == permissions(false))
            links.setPermission("ideas", "notify", true)
            await waitUntil { core.desk.current != nil }
            #expect(shell.layout.layout.frame(of: .heimdall) != nil)
            let item = try #require(core.desk.current)
            guard case .approval(let approval) = item.kind else {
                Issue.record("The switch didn't ask for approval.")
                return
            }
            #expect(approval.kind == .switchedOn && approval.new == [.notify])
            #expect(links.rows().first?.permissions == permissions(false))
            core.desk.answer(true, item: item.id)
            await waitUntil { links.rows().first?.permissions == permissions(true) }
            #expect(shell.layout.layout.frame(of: .heimdall) == nil)

            links.setModel("ideas", .haiku)
            links.setDailyCap("ideas", 7)
            #expect(links.rows().first?.jobs == ModuleJobsRow(model: .haiku, cap: 7, usedToday: 0))

            links.setPermission("ideas", "llm-jobs", false)
            #expect(links.rows().first?.permissions == permissions(true, jobs: false))
        }
        for problem in [HostProblem.notBuilt, .notBundled] {
            try await withShell(moduleHostProblem: problem) { scope in
                #expect(scope.shell.settingsLinks().modules.hostProblem() == problem.text)
                #expect(scope.shell.modules.core == nil)
            }
        }
    }

    // The daily cap for all modules in Settings > Modules reaches Heimdall's core: it starts at
    // the standard 200 with nothing used, a cap from the field reaches the core, and nil puts the
    // standard back. Settings' cap fields take the same ranges as Heimdall.
    @Test func theCapInAllReachesTheCore() async throws {
        #expect(ModulesRows.dailyCaps == CallLimits.standard.dailyCapRange)
        #expect(ModulesRows.dailyCapsInAll == CallLimits.standard.dailyCapInAllRange)
        try await withShell(moduleHost: Self.noHost) { scope in
            let core = try #require(scope.shell.modules.core)
            let links = scope.shell.settingsLinks().modules
            await core.waitForOpen()
            #expect(links.jobsInAll() == (used: 0, cap: 200))
            links.setDailyCapInAll(350)
            #expect(core.jobsInAll() == (used: 0, cap: 350))
            #expect(links.jobsInAll() == (used: 0, cap: 350))
            links.setDailyCapInAll(nil)
            #expect(links.jobsInAll().cap == 200)
            await core.waitForWrites()
            #expect(!links.capInAllUnsaved())
            let folder = scope.services.supportFolder.appending(path: "Modules")
                .path(percentEncoded: false)
            let mode = { (bits: Int) in
                try FileManager.default.setAttributes(
                    [.posixPermissions: bits], ofItemAtPath: folder)
            }
            try mode(0o500)
            defer { try? mode(0o700) }
            links.setDailyCapInAll(5)
            #expect(await waitUntil { links.capInAllUnsaved() })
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

    // Module jobs run in this support folder's own folder in the temporary folder: its name and
    // a short hash of its full path, so two homes whose support folders have the same name never
    // share one. The core empties it at the start, so a job a quit cut short leaves nothing.
    @Test func theJobRootIsThisSupportFoldersOwn() async throws {
        let temporary = URL(filePath: "/private/tmp/t", directoryHint: .isDirectory)
        let a = URL(
            filePath: "/Volumes/a/Application Support/Bifrost Native Dev",
            directoryHint: .isDirectory)
        let b = URL(
            filePath: "/Volumes/b/Application Support/Bifrost Native Dev",
            directoryHint: .isDirectory)
        let rootA = Shell.jobsRoot(support: a, temporary: temporary)
        #expect(
            rootA.path(percentEncoded: false)
                == "/private/tmp/t/bifrost-module-jobs/Bifrost Native Dev-33150c1caa46/")
        #expect(
            Shell.jobsRoot(support: b, temporary: temporary).path(percentEncoded: false)
                == "/private/tmp/t/bifrost-module-jobs/Bifrost Native Dev-dca24e3def56/")
        let noSlash = URL(filePath: "/Volumes/a/Application Support/Bifrost Native Dev")
        #expect(Shell.jobsRoot(support: noSlash, temporary: temporary) == rootA)

        try await withShell(moduleHost: Self.noHost, leftJob: true) { scope in
            let root = scope.jobsRoot.path(percentEncoded: false)
            #expect(root.hasPrefix(scope.temporary.path(percentEncoded: false)))
            await scope.shell.modules.waitForOpen()
            #expect(!FileManager.default.fileExists(atPath: root))
        }
    }

    // A build with no module host makes no Modules folder and doesn't touch the job root, even
    // with Developer mode on.
    @Test func aBuildWithNoHostMakesNoModuleFolders() async throws {
        try await withShell(leftJob: true) { scope in
            await scope.services.start()
            var settings = BifrostSettings.Settings()
            settings.developerMode = true
            scope.shell.apply(settings)
            await scope.shell.modules.waitForOpen()
            let modules = scope.services.supportFolder.appending(path: "Modules")
            #expect(!FileManager.default.fileExists(atPath: modules.path(percentEncoded: false)))
            let left = scope.jobsRoot.appending(path: "ideas/left.txt")
            #expect(FileManager.default.fileExists(atPath: left.path(percentEncoded: false)))
        }
    }

    // MARK: - Installed modules

    // Install from folder… asks for the folder with the install texts and asks in Heimdall's
    // panel, and the module it installs is listed and runs with Developer mode off, as it's
    // only for authors (user decision, 2026-12-07). Its row shows its version and its folder
    // with "~", and Remove takes it off the list.
    @Test func installedModulesNeedNoDeveloperMode() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let core = try #require(shell.modules.core)
            shell.apply(BifrostSettings.Settings())
            #expect(shell.modules.developerOn == false)
            let links = shell.settingsLinks().modules
            let source = try scope.writeModule(moduleFiles("demo", version: "1.0.0"), to: "demo")
            let picks = Picks(folder: source)
            shell.pickFolder = { picks.pick($0, $1) }
            let install = Task { await links.installFromFolder() }
            await waitUntil { core.desk.current != nil }
            #expect(shell.layout.layout.frame(of: .heimdall) != nil)
            let item = try #require(core.desk.current)
            core.desk.answer(true, item: item.id)
            #expect(await install.value == .loaded)
            let texts = [ModulesRows.installPickerMessage, ModulesRows.installPickerButton]
            #expect(picks.asked == texts)
            #expect(shell.modules.entry("demo")?.isDev == false)
            #expect(links.rows().isEmpty)
            #expect(
                links.installed() == [
                    InstalledModuleRow(
                        id: "demo", name: "Demo", version: "1.0.0", source: "~/code/demo")
                ])
            #expect(shell.modules.notice(of: "demo") == nil)
            // A refused install comes back as its text, and a cancelled picker as nothing.
            #expect(
                await links.installFromFolder()
                    == .refused(InstallRefusal.alreadyInstalled("demo").text ?? ""))
            picks.folder = nil
            #expect(await links.installFromFolder() == .cancelled)
            links.remove("demo")
            #expect(await waitUntil { links.installed().isEmpty })
        }
    }

    // An entry this build can't use gets a row that says so, under its id when it gives no name.
    @Test func aHeldModuleGetsARowOfItsOwn() {
        let held = HeldModule(
            id: "notes", name: nil, version: nil, folder: "/Users/test/code/notes",
            why: .unreadable)
        let row = Shell.heldRow(held)
        #expect(row.id == "notes" && row.name == "notes" && row.held)
        #expect(row.version.isEmpty && row.source.isEmpty && row.tier.isEmpty)
        #expect(row.problem == ModulesRows.held && row.permissions.isEmpty)
        let dev = Shell.heldDevRow(held, home: "/Users/test")
        #expect(dev.id == "notes" && dev.name == "notes" && dev.held)
        #expect(dev.folder == "~/code/notes" && dev.problem == ModulesRows.held)
    }

    // A build with no module host makes no installed modules, no code host and no watcher, so
    // there's nothing to check and no Modules folder, and the installed links do nothing.
    @Test func aBuildWithNoHostMakesNoInstallerAndNoCheck() async throws {
        try await withShell { scope in
            let shell = scope.shell
            #expect(shell.installed == nil)
            let links = shell.settingsLinks().modules
            #expect(links.installed().isEmpty)
            #expect(await links.installFromFolder() == .cancelled)
            #expect(await links.installFromGitHub() == .cancelled)
            #expect(!shell.dialogs.isOpen)
            await links.checkForUpdates()
            #expect(await links.update("demo") == nil)
            #expect(await links.goBack("demo") == nil)
            await shell.modules.waitForOpen()
            let modules = scope.services.supportFolder.appending(path: "Modules")
            #expect(!FileManager.default.fileExists(atPath: modules.path(percentEncoded: false)))
            #expect(scope.parts.hostsMade == 0 && scope.parts.watchers.isEmpty)
            #expect(scope.parts.host.calls == 0)
        }
    }

    // A second copy of Bifrost, with the first a real process of its own that holds the modules'
    // lock. After 4 s it starts with no modules, says why in Settings, and opens none of their
    // files: opening one sets the mode of its folder back, and the core empties the job folders.
    // Once the first is killed the next start gets the lock, and its files open as usual.
    @Test func aSecondCopyRunsNoModulesAndOpensNoneOfTheirFiles() async throws {
        let clock = ManualClock()
        let marks = try TemporaryFolder()
        defer { marks.remove() }
        let names = ["heimdall.json", "installed.json", "dev-modules.json"]
        let kept = Data(#"{"version":1,"modules":{}}"#.utf8)
        var (first, start): (OtherCopy?, Shell.Start?) = (nil, nil)
        try await withShell(
            clock: clock, moduleHost: Self.noHost, leftJob: true,
            starting: { asked, services in
                start = asked
                let copy = try await OtherCopy.start(
                    support: services.supportFolder, marks: marks.url)
                first = copy
                #expect(copy.pid != getpid())
                let taking = Task { await asked.holdingModules(for: services) }
                let end = TaskEnd(taking)
                await waitUntil {
                    clock.advance(by: .milliseconds(100))
                    return end.ended
                }
                let folder = services.supportFolder.appending(path: "Modules")
                for name in names { try kept.write(to: folder.appending(path: name)) }
                #expect(chmod(folder.path(percentEncoded: false), 0) == 0)
                return await taking.value
            }
        ) { scope in
            let (shell, copy) = (scope.shell, try #require(first))
            let support = scope.services.supportFolder
            let folder = support.appending(path: "Modules").path(percentEncoded: false)
            defer { chmod(folder, 0o700) }
            var info = stat()
            #expect(shell.modules.core == nil && shell.installed == nil && shell.heimdall == nil)
            #expect(shell.slackAccount == nil && !shell.modules.isAvailable)
            let links = shell.settingsLinks().modules
            #expect(!links.available())
            #expect(links.hostProblem() == ModulesRows.otherCopyHint)
            #expect(
                ModulesRows.otherCopyHint
                    == "Modules were running in another copy of Bifrost when this one opened. Quit "
                    + "that one if it's still open, then open this one again to use them here.")
            // A panel from a saved layout gives the same reason rather than asking for a module
            // that's installed to be added again.
            #expect(shell.modules.notice(of: "ideas")?.text == ModulesRows.otherCopyHint)
            await shell.modules.waitForOpen()
            await shell.modules.waitForWrites()
            #expect(stat(folder, &info) == 0 && info.st_mode & 0o777 == 0)
            let stamps = support.appending(path: "module-grants").path(percentEncoded: false)
            #expect(!FileManager.default.fileExists(atPath: stamps))
            let left = scope.jobsRoot.appending(path: "ideas/left.txt")
            #expect(FileManager.default.fileExists(atPath: left.path(percentEncoded: false)))

            #expect(chmod(folder, 0o700) == 0)
            await copy.kill()
            let next = try #require(await start?.holdingModules(for: scope.services))
            #expect(next.moduleHost == Self.noHost && next.moduleHostProblem == nil)
            #expect(next.modulesLock != nil)
            for name in names {
                #expect(try Data(contentsOf: URL(filePath: "\(folder)/\(name)")) == kept)
            }
            #expect(chmod(folder, 0) == 0)
            _ = await HeimdallStore.open(folder: support)
            #expect(stat(folder, &info) == 0 && info.st_mode & 0o777 == 0o700)
        }
    }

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

    // A build with no host never waits for the lock, nor makes the Modules folder to take it.
    @Test func aBuildWithNoHostTakesNoLock() async throws {
        try await withShell(starting: { await $0.holdingModules(for: $1) }) { scope in
            #expect(scope.shell.settingsLinks().modules.hostProblem() == nil)
            let modules = scope.services.supportFolder.appending(path: "Modules")
            #expect(!FileManager.default.fileExists(atPath: modules.path(percentEncoded: false)))
        }
    }

    // The hub hears which panel has the focus: in Panels the focused frame's active panel, and
    // none after a click on the canvas's background, and in Fixed the front tab, and none while
    // the chat is in front. It hears the window's key state too.
    @Test func theFocusedModulePanelReachesTheHub() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let hub = shell.modules
            let ideas = PanelID.module(id: "ideas", panel: "main")
            shell.layout.apply(.open(ideas))
            #expect(hub.focusedPanel == ideas)
            shell.layout.apply(.open(.eventLog))
            #expect(hub.focusedPanel == .eventLog)
            shell.layout.apply(.dropFocus)
            #expect(hub.focusedPanel == nil)
            let frame = try #require(shell.layout.layout.frame(of: ideas))
            shell.layout.apply(.focus(frame.id))
            #expect(hub.focusedPanel == ideas)
            shell.window.onKeyChange?(false)
            #expect(!hub.windowIsKey)
            shell.window.onKeyChange?(true)
            #expect(hub.windowIsKey)

            shell.setLayoutMode(.fixed)
            #expect(shell.fixed.front == .chat && hub.focusedPanel == nil)
            shell.layout.apply(.open(ideas))
            #expect(shell.fixed.front == .panel(ideas))
            #expect(hub.focusedPanel == ideas)
            shell.layout.apply(.open(.dailyUpdate))
            #expect(hub.focusedPanel == .dailyUpdate)
            shell.fixed.showFront(.panel(ideas))
            #expect(hub.focusedPanel == ideas)
            shell.fixed.showFront(.chat)
            #expect(hub.focusedPanel == nil)
            shell.fixed.showFront(.panel(ideas))
            #expect(hub.focusedPanel == ideas)

            // Back in Panels the front tab opens last, so its frame is on top with the focus.
            shell.layout.apply(.close(ideas))
            #expect(hub.focusedPanel == .dailyUpdate)
            shell.setLayoutMode(.panels)
            #expect(shell.layout.layout.focusedFrame?.active == .dailyUpdate)
            #expect(hub.focusedPanel == .dailyUpdate)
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
            #expect(!shell.modules.windowIsKey)
            shell.window.onKeyChange?(true)
            #expect(shell.modules.windowIsKey)
        }
        try await withShell(moduleHost: Self.noHost) { scope in
            #expect(scope.shell.modules.windowIsKey)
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
            #expect(scope.parts.watchers.count == 1)
            #expect(scope.parts.watchers.first?.folders == [dev.folder])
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
            #expect(shell.sideBar.modulePanels() == demo + [ideas])

            shell.apply(BifrostSettings.Settings())
            #expect(shell.sideBar.modulePanels() == demo)
            #expect(scope.parts.watchers.first?.folders.isEmpty == true)
        }
    }

    // A click on an installed module's notification shows the closed window again and opens the
    // module's first panel, with Developer mode off.
    @Test func aNotificationClickOpensAnInstalledModulesPanel() async throws {
        let notifier = FakeNotifier()
        try await withShell(moduleHost: Self.noHost, notifier: notifier) { scope in
            let shell = scope.shell
            await scope.services.start()
            let store = try #require(scope.services.settings)
            try await store.edit { $0.notifications = true }
            shell.apply(store.settings)
            let files = moduleFiles(
                "demo", version: "1.0.0",
                panels: [("main", "Demo", "list"), ("inbox", "Inbox", nil)],
                asks: [("notify", "To say what's due.")])
            let module = try await scope.installModule(
                "demo", from: scope.writeModule(files, to: "demo"))
            #expect(shell.modules.developerOn == false)
            let core = try #require(shell.modules.core)
            await notify(from: module, in: core, title: "Hello", body: "Two due today")
            let note = AlertNote(
                title: "Demo: Hello", body: "Two due today", source: .module(id: "demo"))
            let index = try #require(notifier.shown.firstIndex(of: note))
            shell.window.window.close()
            notifier.click(index)
            #expect(shell.window.isOpen)
            #expect(shell.layout.layout.frame(of: .module(id: "demo", panel: "main")) != nil)
            #expect(shell.layout.layout.frame(of: .module(id: "demo", panel: "inbox")) == nil)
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
            let installed = try #require(shell.installed)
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
            #expect(installed.updates["demo"] == .upToDate)
        }
    }

    // Install from GitHub… opens the install dialog, where a refusal keeps it open with its
    // reason. A ready release closes the dialog and only then asks in Heimdall's panel, and the
    // install's outcome comes back to Settings: in, refused when the user doesn't allow it, or
    // cancelled when the dialog closes without a ready release.
    @Test func aReadyReleaseClosesTheDialogAndAsksInHeimdallsPanel() async throws {
        try await withShell(moduleHost: Self.noHost) { scope in
            let shell = scope.shell
            let core = try #require(shell.modules.core)
            let host = scope.parts.host
            try host.serve(tag: "v1.2.0", files: moduleFiles("demo", version: "1.2.0"))
            let links = shell.settingsLinks().modules

            let install = Task { await links.installFromGitHub() }
            let dialog = try await Self.installDialog(shell)
            dialog.type("not a repository")
            await dialog.install()
            #expect(dialog.refusal == InstallRefusal.release(.notARepo).text)
            #expect(host.calls == 0 && shell.dialogs.isOpen)
            dialog.type("example-owner/demo-module")
            await dialog.install()
            #expect(!shell.dialogs.isOpen)
            await waitUntil { core.desk.current != nil }
            #expect(shell.layout.layout.frame(of: .heimdall) != nil)
            let item = try #require(core.desk.current)
            guard case .approval(let approval) = item.kind else {
                Issue.record("Heimdall's panel shows something else.")
                return
            }
            #expect(approval.kind == .install && approval.module == "demo")
            #expect(approval.version == "1.2.0")
            core.desk.answer(true, item: item.id)
            #expect(await install.value == .loaded)
            #expect(links.installed().map(\.source) == ["example-owner/demo-module"])

            try host.serve(tag: "v1.0.0", files: moduleFiles("other", version: "1.0.0"))
            let refused = Task { await links.installFromGitHub() }
            let second = try await Self.installDialog(shell)
            second.type("example-owner/other-module")
            await second.install()
            await waitUntil { core.desk.current != nil }
            let other = try #require(core.desk.current)
            core.desk.answer(false, item: other.id)
            #expect(await refused.value == .refused(InstallRefusal.notAllowed.text ?? ""))

            let cancelled = Task { await links.installFromGitHub() }
            let third = try await Self.installDialog(shell)
            third.type("example-owner/demo-module")
            await third.install()
            #expect(third.refusal == InstallRefusal.alreadyInstalled("demo").text)
            shell.dialogs.escape()
            #expect(await cancelled.value == .cancelled)
            #expect(links.installed().map(\.id) == ["demo"])
        }
    }

    // The install dialog once it shows.
    private static func installDialog(_ shell: Shell) async throws -> InstallModuleDialogModel {
        await waitUntil { shell.dialogs.isOpen }
        guard case .installModule(let model) = shell.dialogs.dialog else {
            throw DialogMissing()
        }
        return model
    }

    private struct DialogMissing: Error {}

    // How an update state reads on the module's row, the steps of the install dialog, how an
    // install ends in Settings and how a source reads. A failed update whose offer stays keeps
    // its button with the reason, and a refusal with no text says nothing.
    @Test func theInstalledRowsReadTheirStates() throws {
        let offline = InstallRefusal.release(.offline)
        let reason = try #require(offline.text)
        let moved = try #require(InstallRefusal.tagMoved("v1.3.0").text)
        let available = UpdateState.available(version: "1.3.0")
        let waiting = UpdateState.needsAllow(version: "1.3.0", count: 2)
        let line = ModulesRows.needsAllow(version: "1.3.0", count: 2, current: "1.2.0")
        let rows: [(UpdateState, UpdateRow?)] = [
            (.checking(offer: available), .checking), (.upToDate, .upToDate),
            (available, .available("1.3.0")), (waiting, .needsAllow(line)),
            (.refused(.tagMoved("v1.3.0")), .problem(moved)), (.failed(offline), .problem(reason)),
            (.failed(.cancelled), nil),
            (
                .retry(offline, offer: available),
                .retry(version: "1.3.0", needsAllow: nil, problem: reason)
            ),
            (
                .retry(offline, offer: waiting),
                .retry(version: "1.3.0", needsAllow: line, problem: reason)
            ),
            (.retry(.cancelled, offer: available), .available("1.3.0")),
        ]
        for (state, row) in rows {
            #expect(Shell.updateRow(state, current: "1.2.0") == row, "\(state)")
        }
        #expect(Shell.installStep(.lookingForRelease) == .lookingForRelease)
        #expect(Shell.installStep(.downloading) == .downloading)
        #expect(Shell.installLoad(nil) == .loaded)
        #expect(Shell.installLoad(.cancelled) == .cancelled)
        #expect(Shell.installLoad(.notAllowed) == .refused(InstallRefusal.notAllowed.text ?? ""))
        // A busy module's install shows its text, and an update's busy refusal shows on the row.
        let busy = "Bifrost is already working on this module, try again when it's done."
        #expect(Shell.installLoad(.busy) == .refused(busy))
        #expect(Shell.updateRow(.retry(.busy, offer: available), current: "1.2.0")
            == .retry(version: "1.3.0", needsAllow: nil, problem: busy))
        let repo = try #require(GitHubRepo.parse("example-owner/demo-module"))
        let home = "/Users/someone"
        #expect(Shell.source(.github(repo), home: home) == "example-owner/demo-module")
        #expect(
            Shell.source(.folder(path: "/Users/someone/code/de\u{202E}mo"), home: home)
                == "~/code/demo")
        #expect(Shell.source(.folder(path: "/opt/demo"), home: home) == "/opt/demo")
    }

    // A module's usage is the account values while they're fresh, as the Usage HUD reads them,
    // with each window's percent rounded.
    @Test func theUsageComesFromTheAccountWhileItsFresh() async throws {
        let poller = AccountPoller(
            runner: FakeLogin(), fetcher: AccountAnswer(), clock: ManualClock(), now: Date.init,
            log: Recorder<AccountUsageEvent>())
        try await withShell(moduleHost: Self.noHost, poller: poller) { scope in
            let links = scope.shell.heimdallLinks
            #expect(links.usage() == nil)
            poller.start()
            await poller.pollTask?.value
            let fetchedAt = try #require(poller.value?.fetchedAt)
            #expect(
                links.usage()
                    == UsageSummary(
                        source: "account", updatedAt: fetchedAt,
                        fiveHour: UsageWindow(usedPercent: 10, resetsAt: 4_102_444_800_000),
                        sevenDay: UsageWindow(usedPercent: 95, resetsAt: 4_102_963_200_000)))
        }
    }

    // The Usage HUD's button gets its amber dot once two answers show that the spend went up.
    @Test func aRiseOfTheSpendGivesTheUsageDot() async throws {
        let clock = ManualClock()
        let poller = AccountPoller(
            runner: FakeLogin(), fetcher: RisingSpend(), clock: clock,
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
            #expect(dot?.text == SideBarView.usageAttention)
            #expect(dot?.colour == Look.needsYou)
            poller.stop()
            #expect(scope.shell.sideBar.dot(.usageHud) == nil)
        }
    }

    // A Discuss session that launches but whose start then fails never shows to a module, as
    // its short id is kept the moment it launches, and the error line says why it didn't start,
    // as Heimdall's panel has closed the request. The start's wait for its row runs out on the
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
            await shell.modules.waitForOpen()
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
            #expect(refusal == .notStarted(shortId: "5a0e0009"))
            #expect(core.desk.current == nil)
            #expect(shell.runner?.error?.hasSuffix(refusal.message) == true)

            var late = FakeClaude.gamma
            late.sessionId = "5a0e0009-0000-4000-8000-000000000009"
            late.id = "5a0e0009"
            try scope.fake.setAgents([FakeClaude.alpha, FakeClaude.beta, late])
            let registry = try #require(scope.services.registry)
            #expect(await registry.checkActive() == .applied)
            await waitUntil {
                scope.services.sessions.rows.contains { $0.shortId?.text == "5a0e0009" }
            }
            #expect(shell.heimdallLinks.sessions().contains { $0.shortId == "5a0e0009" })
            #expect(!core.bifrostDataService.listed().contains { $0.shortId == "5a0e0009" })
        }
    }
}

// The folder picker a test answers in place of the system's: it keeps the message and button it
// was given, and gives the folder, or nil as a cancelled picker does.
@MainActor
private final class Picks {
    var folder: URL?
    var asked: [String] = []

    init(folder: URL?) {
        self.folder = folder
    }

    func pick(_ message: String, _ button: String) -> URL? {
        asked = [message, button]
        return folder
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
            shell.window.window.close()
            #expect(shell.chats.terminal(id.text) === chat)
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
            #expect(shell.chats.sessionIds == [id.text])
            review.window.close()
            #expect(shell.chats.sessionIds.isEmpty && shell.reviewChat == nil)
        }
    }

    // With no pull requests there's nothing to open, and the window that's closed says nothing.
    @Test func theTestPortOnlyOpensAPullRequestOfTheList() async throws {
        try await withShell { scope in
            let shell = scope.shell
            let refusal = shell.openTestReview("Owner/Repo#7", tab: "files")
            #expect(refusal == "Owner/Repo#7 isn't in the list of the review window")
            #expect(shell.reviewWindow == nil && shell.reviewWindowState == .null)
            shell.openReviewWindow()
            let state = try #require(shell.reviewWindowState.object)
            #expect(state["pr"] == .null && state["tab"] == "overview")
            #expect(state["groups"]?.object?["forReview"] == .int(0))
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
            #expect(shell.layout.layout.topFrame?.active == .reviews)
            _ = try await settings.edit { $0.reviewsWatch = true }
            shell.sideBar.openReviews()
            let review = try #require(shell.reviewWindow)
            let pr = try #require(PRKey(text: "Owner/Repo#7"))
            shell.reviews.links.openWindow(pr)
            #expect(shell.reviewWindow === review && review.page.pr == pr)
            #expect(shell.reviews.links.windowKey() == "\u{2318}P")
            _ = try await settings.edit { $0.reviewsButtonOpensWindow = false }
            #expect(!shell.sideBar.opensReviewWindow())
            _ = try await settings.edit { $0.reviewsWatch = false }
            await services.reviews?.closeForQuit().value
        }
    }

    // A click on an alert goes the same way, at the pull request it's about. What only the main
    // window can answer still goes there.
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
            #expect(review.page.pr == pr)
            services.onReviewsClick(.draftReady(next))
            #expect(review.page.pr == next && review.page.section == .overview)
            services.onReviewsClick(.newRequests(4))
            #expect(review.page.pr == next && shell.layout.layout == closed)
            services.onReviewsClick(.needsYou(pr, questions: 1))
            #expect(review.page.pr == next)
            #expect(shell.layout.layout.topFrame?.active == .reviews)
            shell.layout.apply(.close(.reviews))
            _ = try await settings.edit { $0.reviewsButtonOpensWindow = false }
            services.onReviewsClick(.newRequest(pr))
            #expect(review.page.pr == next)
            #expect(shell.layout.layout.topFrame?.active == .reviews)
            _ = try await settings.edit { $0.reviewsWatch = false }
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
            #expect(front.changes == [true, false])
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
            #expect(scope.shell.front == .other(closable: true))
            let layout = scope.shell.layout.layout
            #expect(scope.shell.runInFront(.closePanel))
            #expect(scope.shell.layout.layout == layout)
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
            #expect(shell.explainModel.card?.state == .asking)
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
            #expect(model.opens == 1)
            model.navigator.search("flash")
            shell.openHelp(.shortcuts)
            #expect(!model.navigator.isSearching && model.navigator.page == .keyboard)
            shell.openReviewWindow()
            try #require(shell.reviewWindow).page.links.openSettings()
            #expect(model.navigator.page == .pullRequests)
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
            #expect(shell.front == .other(closable: true))
            #expect(shell.settingsSheetWindow === window)
            // An entry of the Event log opens the row it names, and every name it uses is a row.
            shell.openSettingsFromEventLog(at: GeneralRow.startAtLogin.rawValue)
            #expect(model.navigator.marked == SettingsTarget(.general(.startAtLogin)))
            for name in ["Live details", "Slack", GeneralRow.accountUsage.rawValue] {
                #expect(SettingsRow.all.contains { $0.name == name }, "\(name)")
            }
            model.navigator.back()
            #expect(shell.layout.layout.frame(of: .eventLog) != nil)
            let layout = shell.layout.layout
            #expect(shell.runInFront(.closePanel))
            #expect(shell.layout.layout == layout)
            shell.detach()
        }
    }
}
