import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostApp
@testable import BifrostDictation
@testable import BifrostFoundation
@testable import BifrostSessions
@testable import Heimdall

// What the tests of the shell and of its modules share: the services in the home of the fake
// claude, a code host and a folder watcher that never reach GitHub or FSEvents, made-up modules,
// and a login with an answer for the account usage.

extension StartPlan {
    // The start of a development build in the home of the fake.
    static func inHome(of fake: FakeClaude) throws -> StartPlan {
        let identity = try #require(AppIdentity(bundleID: "com.example.app.native-dev"))
        let folders = DataFolders(identity: identity, home: fake.home)
        try folders.create()
        return StartPlan(
            identity: identity, home: fake.home, realHome: fake.realHome, testHome: true,
            folders: folders)
    }
}

extension AppServices {
    // The services of that start, with the mod and the skills folders of the repo. noClaude leaves
    // claude out of their PATH, and with no runner or notifier it's the runner of the fake and a
    // recorder.
    static func make(
        _ plan: StartPlan, fake: FakeClaude, engine: FakeSpeechEngine = FakeSpeechEngine(),
        noClaude: Bool = false, runner: (any CommandRunner)? = nil,
        clock: any Clock<Duration> = ContinuousClock(), notifier: (any Notifier)? = nil,
        poller: AccountPoller? = nil, saveSteps: WriteSteps = .system
    ) throws -> AppServices {
        var environment = fake.environment
        if noClaude { environment["PATH"] = "\(fake.folder.appending("home")):/usr/bin:/bin" }
        let resources = try Repo.root().appending(path: "App/Bifrost/Resources")
        return AppServices(
            plan: plan, home: fake.home, environment: environment, runner: runner ?? fake.runner,
            processes: FakeProcessInspector(), ptySpawner: SystemPTYSpawner(), clock: clock,
            speechEngine: { _ in engine }, notifier: notifier ?? RecordingNotifier(),
            poller: poller, modSource: resources.appending(path: "live-mod"),
            skillsSource: resources.appending(path: "bifrost-skills"), saveSteps: saveSteps)
    }
}

// A test with the modules in it, in the whole shell or on their own.
@MainActor
protocol ModuleScope {
    var home: URL { get }
    var modules: ShellModules { get }

    func setDeveloperMode(_ on: Bool)
}

extension ModuleScope {
    // Writes a module called Ideas into a folder of the test home, turns Developer mode on, loads
    // the module and allows what it asks for in Heimdall's panel. panels names its panels, and
    // asks gives each permission's id and reason.
    func loadModule(
        _ id: String, panels: [String] = ["main"], asks: [(String, String)] = []
    ) async throws -> ModuleEntry {
        let folder = home.appending(path: "code/\(id)", directoryHint: .isDirectory)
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
        setDeveloperMode(true)
        let core = try #require(modules.core)
        let load = Task { await modules.hub.dev.load(folder: folder) }
        if !asks.isEmpty {
            await waitUntil { core.desk.current != nil }
            let item = try #require(core.desk.current)
            core.desk.answer(true, item: item.id)
        }
        #expect(await ended(load) == nil)
        return try #require(modules.hub.entry(id))
    }

    // Writes a module's two files into a folder of the test home, as an author's build would.
    func writeModule(_ files: (manifest: Data, code: Data), to name: String) throws -> URL {
        let folder = home.appending(path: "code/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.manifest.write(to: folder.appending(path: ModuleFolder.manifestName))
        try files.code.write(to: folder.appending(path: ModuleFolder.codeName))
        return folder
    }

    // Installs the module in the folder and allows it in Heimdall's panel, which asks every
    // time, then gives its entry as the hub runs it.
    func installModule(_ id: String, from folder: URL) async throws -> ModuleEntry {
        let installed = try #require(modules.installed)
        let core = try #require(modules.core)
        let install = Task { await installed.installFromFolder(folder) }
        await waitUntil { core.desk.current != nil }
        let item = try #require(core.desk.current)
        core.desk.answer(true, item: item.id)
        #expect(await install.value == nil)
        return try #require(modules.hub.entry(id))
    }
}

// The code host the installs, updates and checks read GitHub through. It serves one
// scripted latest release for any repo, gives every repo the same id and counts every call.
final class ScriptedHost: CodeHost {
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
final class QuietWatcher: FolderWatching {
    private(set) var folders: Set<String> = []

    func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        self.folders = folders
    }

    func stop() { folders = [] }
}

// What the modules make in a build with the module host, counted: the code host and the watchers.
@MainActor
final class RecordingParts {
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
func moduleFiles(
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
func notify(
    from module: ModuleEntry, in core: HeimdallCore, title: String, body: String
) async {
    let calling = CallingModule(
        entry: module, isOn: { true }, allows: { core.granted($0, to: module) })
    _ = await core.notifyService.notify(title: title, body: body, for: calling)
}

// A Keychain read that gives a login, for the account usage poller. It runs no program.
struct ShellLogin: CommandRunner {
    func run(_ command: Command) async -> ExecResult {
        ExecResult(
            .exited(0),
            stdout: #"{"claudeAiOauth":{"accessToken":"fake-access-token-for-tests","#
                + #""expiresAt":4102444800000}}"#)
    }
}

// The account usage answer: 10% of the 5-hour window and 95.4% of the 7-day window.
struct AccountAnswer: UsageFetcher {
    static let body = Data(
        """
        {"five_hour":{"utilization":10,"resets_at":"2100-01-01T00:00:00+00:00"},\
        "seven_day":{"utilization":95.4,"resets_at":"2100-01-07T00:00:00+00:00"}}
        """.utf8)

    func fetch(token: String, timeout: Duration) async -> UsageResponse? {
        UsageResponse(status: 200, body: Self.body)
    }
}
