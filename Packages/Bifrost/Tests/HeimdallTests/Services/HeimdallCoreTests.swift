import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// Heimdall's core on real stores in a test folder, with fake links and a fake CLI. Most tests
// call a router straight, as a run would, and the first goes through a hub and the fake host.
// Nothing here starts a real session or the real CLI.

// What the fake links give and what they saw. A test changes them as it goes. seen names every
// link the core used, in order, so a test can say none was.
@MainActor
final class LinkCalls {
    var notificationsOn = true
    private(set) var notes: [[String]] = []
    var rows: [SessionSummary] = []
    private(set) var rowReads = 0
    // The short id a Discuss start reports as launched, and what it gives back. When set, the
    // start waits at startGate before its launch.
    var launch: String? = "abcd1234"
    var started: Result<String, ActionRefusal> = .success("row-new")
    var startGate: TestGate?
    var claude: ClaudeRunner?
    let seen = Recorder<String>()
    // Every link handed to the browser, and whether the browser takes it.
    let opened = Recorder<URL>()
    var browserOpens = true
    // The secrets Bifrost holds, which a test can change as a refresh would.
    let secretList = SecretList()
    // Runs as the desk opens Heimdall's panel, so a test can have the panel close in that turn.
    var onOpen: (@MainActor () -> Void)?
    // Where the reasons of the Event log's records go, next to the lines of the part under test.
    var log: Recorder<String>?

    var links: HeimdallLinks {
        let seen = seen
        return HeimdallLinks(
            notificationsOn: {
                seen.record("notificationsOn")
                return self.notificationsOn
            },
            notify: {
                seen.record("notify")
                self.notes.append([$0, $1, $2])
            },
            sessions: {
                seen.record("sessions")
                self.rowReads += 1
                return self.rows
            },
            usage: {
                seen.record("usage")
                return nil
            },
            serviceStatus: {
                seen.record("serviceStatus")
                return []
            },
            startSession: { _, launched in
                seen.record("startSession")
                await self.startGate?.pass()
                if let launch = self.launch { launched(launch) }
                return self.started
            },
            claude: {
                seen.record("claude")
                return self.claude
            },
            secrets: { [secretList] in
                seen.record("secrets")
                return secretList.values
            },
            openHeimdall: {
                seen.record("openHeimdall")
                self.onOpen?()
            },
            closeHeimdall: { seen.record("closeHeimdall") },
            openInBrowser: { [opened] url in
                seen.record("openInBrowser")
                opened.record(url)
                return self.browserOpens
            },
            records: LogWriter(
                record: { record in
                    if let log = self.log { LogWriter.reasons(log).record(record) }
                }, worked: { _ in }))
    }
}

// The secrets the fake links hand out, which a test sets from the main actor and the core reads
// from anywhere.
final class SecretList: Sendable {
    private let list = Mutex<[String]>([])

    var values: [String] { list.withLock { $0 } }

    func set(_ secrets: [String]) { list.withLock { $0 = secrets } }
}

// A stand-in for the CLI of module jobs. It adds its arguments to claude-args, one a line, reads
// its stdin, writes its pid to claude-pid, then prints a result, or sleeps as itself until it's
// killed. For --version it only prints one. Every fake shares the one script (SharedScript),
// linked into the test's folder as bin/claude, so the Mac's endpoint scanner checks it once rather
// than once a test. It takes its folder from the path it was started through, and sleeps when
// claude-sleeps is there.
struct FakeJobClaude {
    let path: String
    let runner: ClaudeRunner
    private let folder: TemporaryFolder

    init(in folder: TemporaryFolder, sleeps: Bool = false) throws {
        self.folder = folder
        for name in ["bin", "home"] {
            try FileManager.default.createDirectory(
                atPath: folder.appending(name), withIntermediateDirectories: true)
        }
        path = folder.appending("bin/claude")
        if sleeps { try Data().write(to: URL(filePath: folder.appending("claude-sleeps"))) }
        try Self.script.get().link(at: path)
        runner = ClaudeRunner(
            path: path,
            baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": folder.appending("home")],
            runner: ProcessRunner())
    }

    // Every argument of every run so far.
    var arguments: [String] {
        guard let data = FileManager.default.contents(atPath: folder.appending("claude-args"))
        else { return [] }
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n").dropLast()
    }

    // The pid of the latest run, once it's read its stdin.
    var pid: pid_t? {
        FileManager.default.contents(atPath: folder.appending("claude-pid"))
            .flatMap { pid_t(String(decoding: $0, as: UTF8.self).trimmed()) }
    }

    // The script every fake links to, written and started once in the run. A job's arguments
    // start with -p, so --warm only ever comes from that first start.
    private static let script = Result {
        try SharedScript(
            "claude",
            text: """
                #!/bin/sh
                [ "$1" = --warm ] && exit 0
                [ "$1" = --version ] && echo '2.1.318 (Claude Code)' && exit 0
                folder=${0%/bin/claude}
                printf '%s\\n' "$@" >> "$folder/claude-args"
                /bin/cat > /dev/null
                echo $$ > "$folder/claude-pid"
                [ -e "$folder/claude-sleeps" ] && exec /bin/sleep 60
                printf '%s\\n' '\(SealedEvents.start)'
                printf '%s' '{"type":"result","is_error":false,"result":"hi"}'

                """, warm: ["--warm"])
    }
}

// A core on real stores in a test folder of its own, which the capability services' tests use
// too, for the tests of what left the core for each service.
@MainActor
struct CoreRig {
    let folder: TemporaryFolder
    let clock = ManualClock()
    let links = LinkCalls()
    // Every line the core writes to the Event log.
    let lines = Recorder<String>()
    let claude: FakeJobClaude
    // The core's own Slack account, or nil for a core with no Slack.
    let account: SlackAccount?
    let core: HeimdallCore
    // The other cores the rig made, whose stores save into its folder too.
    let others = Recorder<HeimdallCore>()
    // A folder a Discuss session can start in.
    let work: URL

    // A sleeping CLI holds every job until it's killed.
    // slack connects the core to the example workspace, once account has opened.
    init(sleepingCLI: Bool = false, slack: Bool = false) throws {
        let folder = try TemporaryFolder()
        let claude = try FakeJobClaude(in: folder, sleeps: sleepingCLI)
        links.claude = claude.runner
        self.folder = folder
        self.claude = claude
        let lines = lines
        account = try slack ? Self.account(in: folder.url.appending(path: "slack"), clock) : nil
        core = HeimdallCore(
            supportFolder: Self.support(of: folder), jobsRoot: Self.jobsRoot(of: folder),
            links: links.links, slack: account.map { SlackParts(account: $0) }, clock: clock,
            log: { lines.record($0) })
        core.lists.developerOn = true
        work = folder.url.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    static func support(of folder: TemporaryFolder) -> URL {
        folder.url.appending(path: "support", directoryHint: .isDirectory)
    }

    static func jobsRoot(of folder: TemporaryFolder) -> URL {
        folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory)
    }

    // Another core on the same folders, as Bifrost would make at its next launch. The test
    // stops it.
    func anotherCore() -> HeimdallCore {
        let made = HeimdallCore(
            supportFolder: Self.support(of: folder), jobsRoot: Self.jobsRoot(of: folder),
            links: links.links, clock: clock, log: { _ in })
        others.record(made)
        made.lists.developerOn = true
        return made
    }

    // Stops the core, then takes the folder away once every core the rig made has finished its
    // stores' last saves, as a quit waits for them, so none lands after it's gone.
    func remove() {
        core.stopAll()
        let cores = [core] + others.values
        folder.remove { for each in cores { await each.waitForWrites() } }
    }

    // hosts go on open-links when the module asks for it.
    func module(
        _ id: String, name: String = "Demo", asks: [ModulePermission] = [],
        suggests: JobSuggestion? = nil, hosts: [String] = []
    ) -> ModuleEntry {
        let manifest = ModuleManifest(
            id: id, name: name, framework: 1, panels: [ModulePanel(id: "main", title: name)],
            permissions: asks.map {
                PermissionRequest(
                    permission: $0, reason: "To try it.", hosts: $0 == .openLinks ? hosts : [])
            },
            suggests: suggests)
        return DevModule(manifest: manifest, folder: folder.appending(id), sha256: "").entry
    }

    // Lists the modules as the hub would, so the core finds them by id.
    func list(_ entries: ModuleEntry...) {
        core.lists.list(entries)
    }

    // The approval that shows, or nil.
    var approval: ApprovalRequest? {
        guard case .approval(let approval)? = core.desk.current?.kind else { return nil }
        return approval
    }

    // Approves the module as the user would, pressing Allow when the approval shows.
    func allow(_ module: ModuleEntry) async -> Bool {
        let core = core
        let approval = Task { await core.approve(module, kind: .load) }
        if !module.manifest.permissions.isEmpty {
            guard await waitUntil({ core.desk.current != nil }), let item = core.desk.current
            else { return false }
            core.desk.answer(true, item: item.id)
        }
        return await ended(approval)
    }

    // The answer the approval that shows gets, or false when there's none.
    func answer(_ allow: Bool) -> Bool {
        guard let item = core.desk.current, case .approval = item.kind else { return false }
        core.desk.answer(allow, item: item.id)
        return true
    }

    // The channel picker that shows, or nil.
    var picker: ChannelPick? {
        guard case .channels(let pick)? = core.desk.current?.kind else { return nil }
        return pick
    }

    // Saves the channels in the picker that shows, or with nil cancels it, or gives false when
    // no picker shows. They're saved for the example workspace.
    func save(_ channels: [String]?) -> Bool {
        guard let item = core.desk.current, case .channels = item.kind else { return false }
        core.desk.answerPick(channels.map { PickedChannels($0) }, item: item.id)
        return true
    }

    // Every change of channels the core tells the hub about, as "module: C…,C…".
    func told() -> Recorder<String> {
        let told = Recorder<String>()
        core.onChannelsChanged = { told.record("\($0): \($1.joined(separator: ","))") }
        return told
    }

    // A Slack account connected to the example workspace from a slack.json of its own, in the
    // folder of that name, which holds no token, as Bifrost would read it at a launch.
    func connectedAccount(in name: String = "slack") async throws -> SlackAccount {
        let account = try Self.account(in: folder.url.appending(path: name), clock)
        await account.waitForOpen()
        return account
    }

    // The same account before it's opened.
    private static func account(in slackFolder: URL, _ clock: ManualClock) throws -> SlackAccount {
        try FileManager.default.createDirectory(at: slackFolder, withIntermediateDirectories: true)
        let connection = SlackConnection(
            teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
            teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: nil,
            connectedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try JSONFile.write(
            JSONFile.encode(SlackConnectionFile(connection: connection)),
            to: SlackConnectionFile.url(in: slackFolder))
        return SlackAccount(
            variant: .development, support: slackFolder, store: MemorySecretStore(),
            web: FakeSlackWeb(), openInBrowser: { _ in false }, clock: clock,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, log: { _ in })
    }

    // A core of its own on Slack's parts, in folders of its own. The test stops it.
    func slackCore(_ parts: SlackParts) -> HeimdallCore {
        let made = HeimdallCore(
            supportFolder: folder.url.appending(path: "connected", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/connected", directoryHint: .isDirectory),
            links: links.links, slack: parts, clock: clock, log: { _ in })
        others.record(made)
        made.lists.developerOn = true
        return made
    }

    // Slack's fake, whose channel list holds general and random.
    static func listingWeb() -> FakeSlackWeb {
        let web = FakeSlackWeb()
        web.always(
            .conversationsList,
            SlackFixtures.list([
                SlackFixtures.channelObject("C0TEST0001", name: "general"),
                SlackFixtures.channelObject("C0TEST0002", name: "random"),
            ]))
        return web
    }

    // A core of its own on a connected account and a reader on the web, with its account. The
    // test stops it.
    func readingCore(_ web: FakeSlackWeb) async throws -> (HeimdallCore, SlackAccount) {
        let account = try await connectedAccount()
        let reader = SlackReader(
            tokens: FakeTokens(), web: web, clock: clock,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, log: { _ in })
        return (slackCore(SlackParts(account: account, reader: reader)), account)
    }

    // Allows the module on the core, pressing Allow, and gives the desk item that shows after,
    // which for a module with slack-read and no channels is its picker.
    func allowing(_ module: ModuleEntry, on core: HeimdallCore) async throws -> DeskItem? {
        core.lists.list(module)
        let approval = Task { await core.approve(module, kind: .load) }
        #expect(await waitUntil { core.desk.current != nil })
        core.desk.answer(true, item: try #require(core.desk.current?.id))
        #expect(await ended(approval))
        return core.desk.current
    }

    func call(_ router: any CallRouter, _ name: String, _ args: [String: WireValue] = [:]) async
        -> CallOutcome
    {
        await router.answer(name: name, args: .object(args))
    }
}

// A core of its own that reads Slack for demo, which asks for slack-read and is allowed with its
// channels chosen, and demo's router, with its account and its store in folders of the name. The
// reader reads a fake Slack on the rig's clock, with fake tokens or, with accountTokens, the
// account's own, as the app's does. The core and the reader write to the one log, and the hub's
// update hook records what it's handed. The slack service's tests use it too.
@MainActor
struct SlackBed {
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    let rig: CoreRig
    let web: FakeSlackWeb
    let account: SlackAccount
    // The reader's tokens and budget, unless it uses the account's.
    let tokens: FakeTokens
    let reader: SlackReader
    let core: HeimdallCore
    let demo: ModuleEntry
    let router: any CallRouter
    let lines = Recorder<String>()
    let updates = Recorder<[String]>()
    // The workspace of each change of connection: Slack connecting, or a Disconnect or sign-out.
    let connections = Recorder<String?>()

    init(
        _ rig: CoreRig, named name: String = "reads", chosen: [String] = [SlackFixtures.channel],
        budget: SlackBudget = .unlisted, accountTokens: Bool = false
    ) async throws {
        self.rig = rig
        let lines = lines
        let web = FakeSlackWeb(clock: rig.clock)
        let account = try await rig.connectedAccount(in: "\(name)-slack")
        let tokens = FakeTokens(budget: budget)
        let reader = SlackReader(
            tokens: accountTokens ? account : tokens, web: web,
            clock: rig.clock, now: { SlackBed.now }, log: { lines.record($0) },
            records: .reasons(lines))
        account.onDisconnect = { [weak reader] in await reader?.forgetAll() }
        self.web = web
        self.account = account
        self.tokens = tokens
        self.reader = reader
        core = HeimdallCore(
            supportFolder: rig.folder.url.appending(path: name, directoryHint: .isDirectory),
            jobsRoot: rig.folder.url.appending(path: "jobs/\(name)", directoryHint: .isDirectory),
            links: rig.links.links, slack: SlackParts(account: account, reader: reader),
            clock: rig.clock, log: { lines.record($0) })
        rig.others.record(core)
        let (updates, connections) = (updates, connections)
        core.slackService.onUpdate = { updates.record($0) }
        core.slackService.onConnection = { connections.record($0) }
        let demo = rig.module("demo", asks: [.slackRead])
        self.demo = demo
        core.lists.list(demo)
        await core.waitForOpen()
        core.setChannels(chosen, module: "demo")
        core.allow(demo)
        router = core.router(for: demo, isOn: { true })
    }

    func call(_ name: String, _ args: [String: WireValue] = [:]) async -> CallOutcome {
        await router.answer(name: name, args: .object(args))
    }

    // The Event log lines of demo's Slack reads.
    var permissive: [String] { lines.values.filter { $0.hasPrefix("demo: ") } }

    func stop() async {
        core.stopAll()
        await reader.stop()
    }
}

@MainActor
@Suite("Heimdall's core", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct HeimdallCoreTests {
    init() throws { try TestSandbox.require() }

    // The module sets a key, waits for the answer, then reads it back, and both answers reach the
    // host.
    @Test func aCallReachesTheServiceAndTheAnswerComesBack() async throws {
        let set = #"{"args":{"key":"k","value":1},"id":1,"name":"storage.set","type":"call"}"#
        let get = #"{"args":{"key":"k"},"id":2,"name":"storage.get","type":"call"}"#
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([set])
                + FakeModuleHost.waitForLine(#""id":1,"type":"result""#)
                + FakeModuleHost.lines([get]))
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(.module(id: "ideas", panel: "main"))
        #expect(await waitUntil { rig.received(#"{"id":2,"type":"result","value":1}"#) })
        #expect(rig.received(#"{"id":1,"type":"result","value":null}"#))
    }

    // R21: a switch turned back on asks first, with that permission marked, and only Allow
    // turns it on. Turning one off is immediate.
    @Test func turningAPermissionBackOnAsksFirst() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify, .readUsage])
        #expect(await rig.allow(demo))
        _ = rig.core.router(for: demo, isOn: { true })
        rig.core.setPermission(.notify, on: false, module: "demo")
        #expect(!rig.core.granted(.notify, to: demo))
        #expect(rig.core.desk.current == nil)

        let denied = rig.core.setPermission(.notify, on: true, module: "demo")
        #expect(await waitUntil { rig.core.desk.current != nil })
        let shown = try #require(rig.core.desk.current)
        guard case .approval(let approval) = shown.kind else {
            Issue.record("The desk shows \(shown.kind)")
            return
        }
        expectEqual(approval.kind, .switchedOn)
        expectEqual(approval.new, [.notify])
        expectEqual(approval.permissions.map(\.permission), [.notify, .readUsage])
        #expect(rig.answer(false))
        await ended(denied)
        #expect(!rig.core.granted(.notify, to: demo))

        let allowed = rig.core.setPermission(.notify, on: true, module: "demo")
        #expect(await waitUntil { rig.core.desk.current != nil })
        #expect(rig.answer(true))
        await ended(allowed)
        #expect(rig.core.granted(.notify, to: demo))
        #expect(rig.core.granted(.readUsage, to: demo))
    }

    // A second press of the same switch while its approval shows gives back the ask that's
    // waiting, so the desk holds one approval for it and one Allow answers both presses. Another
    // permission's switch still asks on its own, and once an ask is answered the switch asks again.
    @Test func aSwitchAsksOnceWhileItsApprovalWaits() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify, .readUsage])
        #expect(await rig.allow(demo))
        _ = rig.core.router(for: demo, isOn: { true })
        rig.core.setPermission(.notify, on: false, module: "demo")
        rig.core.setPermission(.readUsage, on: false, module: "demo")

        let first = rig.core.setPermission(.notify, on: true, module: "demo")
        #expect(await waitUntil { rig.core.desk.current != nil })
        let second = rig.core.setPermission(.notify, on: true, module: "demo")
        expectEqual(second, first)
        let other = rig.core.setPermission(.readUsage, on: true, module: "demo")
        #expect(other != first)
        #expect(await waitUntil { rig.core.desk.held == 2 })
        #expect(rig.answer(true))
        await ended(second)
        #expect(rig.core.granted(.notify, to: demo))

        #expect(await waitUntil { rig.core.desk.held == 1 })
        let shown = try #require(rig.core.desk.current)
        guard case .approval(let approval) = shown.kind else {
            Issue.record("The desk shows \(shown.kind)")
            return
        }
        expectEqual(approval.new, [.readUsage])
        #expect(rig.answer(false))
        await ended(other)
        expectEqual(rig.core.desk.held, 0)
        #expect(!rig.core.granted(.readUsage, to: demo))

        let again = rig.core.setPermission(.readUsage, on: true, module: "demo")
        #expect(again != other)
        #expect(await waitUntil { rig.core.desk.current != nil })
        #expect(rig.answer(true))
        await ended(again)
        #expect(rig.core.granted(.readUsage, to: demo))
    }

    // A Reload while the approval waits can bring a version that has stopped asking for the
    // permission. The Allow gives nothing then, or a later version would have it without asking.
    @Test func aSwitchGivesNothingTheModuleStoppedAskingFor() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify, .readUsage])
        #expect(await rig.allow(demo))
        _ = rig.core.router(for: demo, isOn: { true })
        rig.core.setPermission(.notify, on: false, module: "demo")
        let switched = rig.core.setPermission(.notify, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        let without = rig.module("demo", asks: [.readUsage])
        #expect(await rig.core.approve(without, kind: .reload))
        _ = rig.core.router(for: without, isOn: { true })
        #expect(rig.answer(true))
        await ended(switched)
        expectEqual(rig.core.record("demo").grants.allowed, [.readUsage])
        #expect(!rig.core.granted(.notify, to: demo))
    }

    // A Reload while the approval waits can bring other job terms or other hosts than the ones it
    // shows. Its Allow gives nothing yet: the switch asks again with those of now.
    @Test(arguments: [ModulePermission.jobs, .openLinks])
    func aSwitchAsksAgainWhenItsTermsChange(_ permission: ModulePermission) async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        func version(cap: Int, host: String) -> ModuleEntry {
            rig.module(
                "demo", asks: [permission],
                suggests: permission == .jobs ? JobSuggestion(dailyCap: cap) : nil, hosts: [host])
        }
        let old = version(cap: 5, host: "example.com")
        #expect(await rig.allow(old))
        _ = core.router(for: old, isOn: { true })
        core.setPermission(permission, on: false, module: "demo")
        let switched = core.setPermission(permission, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        let new = version(cap: 400, host: "c.example")
        #expect(await core.approve(new, kind: .reload))
        _ = core.router(for: new, isOn: { true })
        #expect(rig.answer(true))
        #expect(await waitUntil { rig.approval != nil })
        #expect(!core.granted(permission, to: new))
        let shown = try #require(rig.approval)
        #expect(shown.kind == .switchedOn && shown.new == [permission])
        expectEqual(shown.permissions, new.manifest.permissions)
        #expect(rig.answer(true))
        await ended(switched)
        #expect(core.granted(permission, to: new))
        if permission == .jobs {
            expectEqual(shown.jobs?.cap, 400)
            expectEqual(core.policy(new).cap, 400)
        } else {
            expectEqual(core.record("demo").hosts, ["c.example"])
        }
    }

    // MARK: Fix round 1

    // A switch's Allow that lands as the module's being forgotten turns nothing on.
    @Test func aSwitchAllowedAsTheModuleGoesTurnsNothingOn() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify])
        #expect(await rig.allow(demo))
        _ = rig.core.router(for: demo, isOn: { true })
        rig.core.setPermission(.notify, on: false, module: "demo")
        let switched = rig.core.setPermission(.notify, on: true, module: "demo")
        #expect(await waitUntil { rig.core.desk.current != nil })
        #expect(rig.answer(true))
        let forget = rig.core.startForget("demo")
        await ended(switched)
        await ended(forget)
        expectEqual(rig.core.record("demo"), ModuleRecord())
    }

    // Removing a module answers No to the approval its switch is waiting on.
    @Test func forgetAnswersASwitchsApprovalNo() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify])
        #expect(await rig.allow(demo))
        _ = rig.core.router(for: demo, isOn: { true })
        rig.core.setPermission(.notify, on: false, module: "demo")
        let switched = rig.core.setPermission(.notify, on: true, module: "demo")
        #expect(await waitUntil { rig.core.desk.current != nil })
        await rig.core.forget("demo")
        #expect(rig.core.desk.current == nil)
        await ended(switched)
        expectEqual(rig.core.record("demo"), ModuleRecord())
    }

    @Test func turningDiscussOffDropsItsRequest() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.discuss])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        let asked = await rig.call(router, "discuss.request", ["title": .string("Look")])
        expectEqual(asked, .value(.null))
        #expect(rig.core.desk.current != nil)
        rig.core.setPermission(.discuss, on: false, module: "demo")
        #expect(rig.core.desk.current == nil)
    }

    // A switch turned off before heimdall.json opens is in the record before any call reads
    // it, and on disk once waitForWrites ends.
    @Test func aChangeBeforeTheStoreOpensComesFirst() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify])
        #expect(await rig.allow(demo))
        await rig.core.waitForWrites()

        let next = rig.anotherCore()
        defer { next.stopAll() }
        // The store opens in a task, so it can't be open yet in this turn.
        expectEqual(next.record("demo"), ModuleRecord())
        next.setPermission(.notify, on: false, module: "demo")
        let router = next.router(for: demo, isOn: { true })
        let answer = await rig.call(router, "notify", ["title": .string("Hello")])
        expectEqual(answer, CallRefusal.notAllowed.outcome)
        #expect(rig.links.notes.isEmpty)
        await next.waitForWrites()

        let third = rig.anotherCore()
        defer { third.stopAll() }
        await expectEqual(third.has(.notify, in: demo), false)
        expectEqual(third.record("demo").grants.removed, [.notify])
    }

    // MARK: Final fix

    // I2: a Reload whose manifest suggests a higher daily cap or another model asks for llm-jobs
    // again, marked New and with the new cap and model on it, and the module's jobs keep the ones
    // the user allowed until they allow the new. A lower cap with the same model asks nothing.
    @Test func aRaisedJobSuggestionAsksAgain() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let first = rig.module(
            "demo", asks: [.jobs], suggests: JobSuggestion(model: .haiku, dailyCap: 5))
        #expect(await rig.allow(first))
        #expect(core.policy(first).cap == 5 && core.policy(first).model == .haiku)

        let raised = rig.module(
            "demo", asks: [.jobs], suggests: JobSuggestion(model: .opus, dailyCap: 500))
        let denied = Task { await core.ask(raised, kind: .reload) }
        #expect(await waitUntil { core.desk.current != nil })
        guard case .approval(let approval)? = core.desk.current?.kind else {
            Issue.record("The desk shows \(String(describing: core.desk.current))")
            return
        }
        #expect(approval.kind == .reload && approval.new == [.jobs])
        expectEqual(ApprovalView.rows(approval).first?.new, true)
        expectEqual(ApprovalView.rows(approval).first?.note, "Up to 500 jobs a day, with Opus.")
        // While it asks, and after Don't allow, the jobs keep what the user allowed.
        #expect(core.policy(raised).cap == 5 && core.policy(raised).model == .haiku)
        #expect(rig.answer(false))
        await expectEqual(ended(denied), .denied)
        #expect(core.policy(first).cap == 5 && core.policy(first).model == .haiku)
        expectEqual(core.record("demo").suggests, JobSuggestion(model: .haiku, dailyCap: 5))

        let allowed = Task { await core.approve(raised, kind: .reload) }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(rig.answer(true))
        #expect(await ended(allowed))
        #expect(core.policy(raised).cap == 500 && core.policy(raised).model == .opus)

        let lower = rig.module(
            "demo", asks: [.jobs], suggests: JobSuggestion(model: .opus, dailyCap: 20))
        await expectEqual(core.ask(lower, kind: .reload), .allowed(PermissionChoice()))
        #expect(core.desk.current == nil)
        // Another model asks, even the default one.
        let other = rig.module("demo", asks: [.jobs], suggests: JobSuggestion(dailyCap: 20))
        let asked = Task { await core.ask(other, kind: .reload) }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(rig.answer(false))
        await expectEqual(ended(asked), .denied)
    }

    // Every update asks to be confirmed, even one that asks for nothing new, and its approval
    // carries the new version, the one it replaces and the release's notes. A module that asks
    // for no permissions at all asks too.
    @Test func anUpdateAskAlwaysShowsAndCarriesItsVersions() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let old = rig.module("demo", asks: [.notify])
        #expect(await rig.allow(old))
        let newer = try #require(ModuleVersion.parse("1.3.0"))
        func version(_ entry: ModuleEntry) -> ModuleEntry {
            var entry = entry
            let manifest = entry.manifest
            entry.manifest = ModuleManifest(
                id: manifest.id, name: manifest.name, framework: manifest.framework,
                panels: manifest.panels, permissions: manifest.permissions, version: newer)
            return entry
        }
        let notes = UpdateInfo(from: "1.2.0", notes: "Fixes the due date.")
        let update = Task { await core.ask(version(old), kind: .update, update: notes) }
        #expect(await waitUntil { core.desk.current != nil })
        guard case .approval(let approval)? = core.desk.current?.kind else {
            Issue.record("The desk shows \(String(describing: core.desk.current))")
            return
        }
        #expect(approval.kind == .update && approval.new.isEmpty)
        #expect(approval.version == "1.3.0" && approval.fromVersion == "1.2.0")
        expectEqual(approval.notes, "Fixes the due date.")
        #expect(rig.answer(false))
        await expectEqual(ended(update), .denied)

        let plain = Task {
            await core.ask(version(rig.module("plain")), kind: .update, update: notes)
        }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(rig.answer(true))
        await expectEqual(ended(plain), .allowed(PermissionChoice()))
        // A Reload that asks for nothing new still never shows.
        await expectEqual(core.ask(old, kind: .reload), .allowed(PermissionChoice()))
        #expect(core.desk.current == nil)
    }

    // I2: the cap and model under llm-jobs, with the standard cap and the default model for what
    // the manifest leaves out.
    @Test func theJobTermsReadAsALine() {
        expectEqual(
            ApprovalView.jobTerms(JobTerms(nil, standardCap: 50)),
            "Up to 50 jobs a day, with the default model.")
        expectEqual(
            ApprovalView.jobTerms(JobTerms(JobSuggestion(model: .haiku), standardCap: 50)),
            "Up to 50 jobs a day, with Haiku.")
        expectEqual(
            ApprovalView.jobTerms(JobTerms(JobSuggestion(dailyCap: 1), standardCap: 50)),
            "Up to 1 job a day, with the default model.")
    }

    // I2: with llm-jobs turned off a Reload's new suggestion asks nothing and isn't taken, and
    // turning llm-jobs back on shows it and takes it with the Allow.
    @Test func aJobSuggestionWaitsForTheSwitchWhileJobsAreOff() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let first = rig.module("demo", asks: [.jobs], suggests: JobSuggestion(dailyCap: 5))
        #expect(await rig.allow(first))
        core.setPermission(.jobs, on: false, module: "demo")
        let raised = rig.module("demo", asks: [.jobs], suggests: JobSuggestion(dailyCap: 400))
        #expect(await core.approve(raised, kind: .reload))
        expectEqual(core.record("demo").suggests, JobSuggestion(dailyCap: 5))
        _ = core.router(for: raised, isOn: { true })
        let switched = core.setPermission(.jobs, on: true, module: "demo")
        #expect(await waitUntil { core.desk.current != nil })
        guard case .approval(let approval)? = core.desk.current?.kind else {
            Issue.record("The switch didn't ask.")
            return
        }
        let terms = ApprovalView.rows(approval).first?.note
        expectEqual(terms, "Up to 400 jobs a day, with the default model.")
        #expect(rig.answer(true))
        await ended(switched)
        expectEqual(core.policy(raised).cap, 400)
    }

    // Turning llm-jobs back on gives what its approval shows, as an Allow does, so a higher cap or
    // another model picked in Settings before goes. A lower cap and the model it shows stay.
    @Test func turningJobsBackOnGivesOnlyWhatTheAskShows() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.jobs], suggests: JobSuggestion(dailyCap: 5))
        #expect(await rig.allow(demo))
        _ = core.router(for: demo, isOn: { true })
        let picks: [(cap: Int, model: ModelChoice, gives: Int)] = [
            (500, .opus, 5), (3, .standard, 3),
        ]
        for pick in picks {
            core.setDailyCap(pick.cap, module: "demo")
            core.setModel(pick.model, module: "demo")
            #expect(core.policy(demo).cap == pick.cap && core.policy(demo).model == pick.model)
            core.setPermission(.jobs, on: false, module: "demo")
            let switched = core.setPermission(.jobs, on: true, module: "demo")
            #expect(await waitUntil { rig.approval != nil })
            expectEqual(rig.approval?.jobs, JobTerms(demo.manifest.suggests, standardCap: 20))
            #expect(rig.answer(true))
            await ended(switched)
            let policy = core.policy(demo)
            #expect(policy.allowed && policy.cap == pick.gives && policy.model == .standard)
        }
    }

    // MARK: Slack's channels and open-links' hosts

    // An Allow keeps the hosts the approval showed: the ones open-links names, none when it names
    // none, and nil for a module that doesn't ask for it.
    @Test func allowKeepsTheHostsTheUserSaw() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let hosts = ["example.com", "*.example.org"]
        let links = rig.module("links", asks: [.notify, .openLinks], hosts: hosts)
        let allowed = Task { await rig.core.approve(links, kind: .load) }
        #expect(await waitUntil { rig.approval != nil })
        let shown = try #require(rig.approval)
        expectEqual(shown.tier, .permissive)
        expectEqual(
            ApprovalView.rows(shown).last?.note,
            "Links to example.com and *.example.org open straight away, and any other "
                + "link asks you first. *.example.org includes any subdomain of example.org. "
                + PermissionNotes.bestEffort)
        #expect(rig.answer(true))
        #expect(await ended(allowed))
        expectEqual(rig.core.record("links").hosts, hosts)
        expectEqual(rig.core.record("links").allowedHosts(in: links.manifest), hosts)

        let bare = rig.module("bare", asks: [.openLinks])
        #expect(await rig.allow(bare))
        expectEqual(rig.core.record("bare").hosts, [])
        let quiet = rig.module("quiet", asks: [.notify])
        #expect(await rig.allow(quiet))
        #expect(rig.core.record("quiet").hosts == nil)
    }

    // A Reload whose open-links names a host the user hasn't allowed asks again with only
    // open-links marked New. Don't allow keeps the hosts they allowed, of which only those the
    // manifest still names count, and Allow takes the new list.
    @Test func aReloadThatAddsAHostAsksAgain() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let first = rig.module("demo", asks: [.notify, .openLinks], hosts: ["example.com"])
        #expect(await rig.allow(first))
        let wider = rig.module(
            "demo", asks: [.notify, .openLinks], hosts: ["example.com", "b.example"])
        let denied = Task { await core.ask(wider, kind: .reload) }
        #expect(await waitUntil { rig.approval != nil })
        let approval = try #require(rig.approval)
        #expect(approval.kind == .reload && approval.new == [.openLinks])
        let rows = ApprovalView.rows(approval)
        expectEqual(rows.map(\.new), [true, false])
        expectEqual(rows.first?.title, ModulePermission.openLinks.title)
        expectEqual(
            rows.first?.note,
            "Links to example.com and b.example open straight away, and any other link "
                + "asks you first. \(PermissionNotes.bestEffort)")
        #expect(rig.answer(false))
        await expectEqual(ended(denied), .denied)
        expectEqual(core.record("demo").hosts, ["example.com"])
        expectEqual(core.record("demo").allowedHosts(in: wider.manifest), ["example.com"])

        let allowed = Task { await core.approve(wider, kind: .reload) }
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        #expect(await ended(allowed))
        expectEqual(core.record("demo").hosts, ["example.com", "b.example"])
    }

    // A Reload that names fewer hosts asks nothing and keeps only those, so one that brings a
    // dropped host back asks for it again.
    @Test func aReloadThatDropsAHostDoesntAsk() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let both = rig.module("demo", asks: [.openLinks], hosts: ["example.com", "b.example"])
        #expect(await rig.allow(both))
        let fewer = rig.module("demo", asks: [.openLinks], hosts: ["b.example"])
        #expect(await core.approve(fewer, kind: .reload))
        #expect(core.desk.current == nil)
        expectEqual(core.record("demo").hosts, ["b.example"])
        let back = Task { await core.ask(both, kind: .reload) }
        #expect(await waitUntil { rig.approval != nil })
        expectEqual(rig.approval?.new, [.openLinks])
        #expect(rig.answer(false))
        await expectEqual(ended(back), .denied)
    }

    // open-links turned off keeps its hosts in the record but none count, and a Reload meanwhile
    // asks nothing about it and changes nothing. Turning it back on asks with the manifest's
    // hosts as they are now, and the Allow takes exactly those, so hosts from before never come
    // back (R10).
    @Test func removingOpenLinksKeepsTheHostsForLater() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let first = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        #expect(await rig.allow(first))
        core.setPermission(.openLinks, on: false, module: "demo")
        expectEqual(core.record("demo").hosts, ["example.com"])
        #expect(core.record("demo").allowedHosts(in: first.manifest) == nil)

        let moved = rig.module("demo", asks: [.openLinks], hosts: ["c.example"])
        #expect(await core.approve(moved, kind: .reload))
        #expect(core.desk.current == nil)
        expectEqual(core.record("demo").hosts, ["example.com"])
        _ = core.router(for: moved, isOn: { true })
        let switched = core.setPermission(.openLinks, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        let approval = try #require(rig.approval)
        #expect(approval.kind == .switchedOn && approval.new == [.openLinks])
        expectEqual(
            ApprovalView.rows(approval).first?.note,
            "Links to c.example open straight away, and any other link asks you first. "
                + PermissionNotes.bestEffort)
        #expect(rig.answer(true))
        await ended(switched)
        expectEqual(core.record("demo").hosts, ["c.example"])
        expectEqual(core.record("demo").allowedHosts(in: moved.manifest), ["c.example"])
    }

    // setChannels keeps channel ids only, each once, and the first 20 in the order given.
    @Test func setChannelsTakesAtMostTwentyValidIDs() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        await core.waitForOpen()
        rig.list(rig.module("demo", asks: [.slackRead]))
        let valid = (0..<23).map { String(format: "C0TEST%04d", $0) }
        let given = ["D0123ABCD", valid[2], "G0123ABCD", "c0123abcd", valid[2], "#general"] + valid
        core.setChannels(given, module: "demo")
        expectEqual(core.kept("demo"), [valid[2], valid[0], valid[1]] + valid[3..<20])
        expectEqual(core.kept("demo").count, 20)
        core.setChannels([], module: "demo")
        expectEqual(core.kept("demo"), [])
        expectEqual(core.kept("other"), [])
    }

    // heimdall.json holds each module's channels as ids under their workspace's, with nothing else
    // about them, and a later launch reads them back.
    @Test func channelsAreKeptAsIDsOnly() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        #expect(await rig.allow(demo))
        core.setChannels(["C0TEST0001", "C0TEST0002"], module: "demo")
        await core.waitForWrites()
        let file = HeimdallStore.file(in: CoreRig.support(of: rig.folder))
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let modules = (object as? [String: Any])?["modules"] as? [String: Any]
        let record = try #require(modules?["demo"] as? [String: Any])
        let settings = try #require(record["settings"] as? [String: [String: [String: [String]]]])
        expectEqual(
            settings,
            [
                "slack-read": ["workspaces": ["T0EXAMPLE1": ["C0TEST0001", "C0TEST0002"]]]
            ])
        expectEqual(Set(record.keys), ["grants", "settings", "jobDay", "jobsToday"])
        let next = rig.anotherCore()
        defer { next.stopAll() }
        await next.waitForOpen()
        expectEqual(next.kept("demo"), ["C0TEST0001", "C0TEST0002"])
    }

    // A version that no longer asks for slack-read loses its channels with the grant, so a
    // later one that asks again starts from none. Turning slack-read off in Settings keeps them.
    @Test func aManifestThatDropsSlackReadDropsItsChannels() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let reads = rig.module("demo", asks: [.notify, .slackRead])
        let other = rig.module("other", asks: [.notify, .slackRead])
        rig.list(reads, other)
        #expect(await rig.allow(reads))
        core.setChannels(["C0TEST0001"], module: "demo")
        core.setPermission(.slackRead, on: false, module: "demo")
        #expect(await core.approve(rig.module("demo", asks: [.notify]), kind: .reload))
        expectEqual(core.kept("demo"), ["C0TEST0001"])

        #expect(await rig.allow(other))
        core.setChannels(["C0TEST0002"], module: "other")
        #expect(await core.approve(rig.module("other", asks: [.notify]), kind: .reload))
        expectEqual(core.kept("other"), [])
    }

    // Only a module that's listed or running and asks for slack-read gets channels, so a picker's
    // Save that lands after a Remove, while a forget is under way, or after Bifrost has stopped
    // leaves heimdall.json with no record for it.
    @Test func setChannelsNeedsAListedModuleThatReadsSlack() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        let quiet = rig.module("quiet", asks: [.notify])
        rig.list(demo, quiet)
        core.setChannels(["C0TEST0001"], module: "ghost")
        core.setChannels(["C0TEST0001"], module: "quiet")
        #expect(await rig.allow(demo))
        core.setChannels(["C0TEST0001"], module: "demo")
        expectEqual(core.kept("demo"), ["C0TEST0001"])
        let forgetting = core.startForget("demo")
        core.setChannels(["C0TEST0002"], module: "demo")
        await forgetting.value
        rig.list(quiet)
        core.setChannels(["C0TEST0003"], module: "demo")
        rig.list(demo, quiet)
        core.stopAll()
        core.setChannels(["C0TEST0004"], module: "demo")
        await core.waitForWrites()
        let file = HeimdallStore.file(in: CoreRig.support(of: rig.folder))
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let modules = try #require((object as? [String: Any])?["modules"] as? [String: Any])
        #expect(modules.isEmpty)
    }

    // The slack-read note says what comes after the Allow, so it only shows when the Allow gives
    // slack-read to a module with no channels chosen, which is when the picker follows: not on a
    // Reload where slack-read is already allowed, and not when it's turned back on with its
    // channels kept.
    @Test func theSlackNoteShowsOnlyWhenThePickerFollows() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        func shown(_ asking: Task<Void, Never>) async -> ApprovalRequest? {
            guard await waitUntil({ rig.approval != nil }), let approval = rig.approval else {
                return nil
            }
            #expect(rig.answer(false))
            await ended(asking)
            return approval
        }
        func load(_ module: ModuleEntry) -> Task<Void, Never> {
            Task { _ = await core.ask(module, kind: .load) }
        }
        let fresh = rig.module("fresh", asks: [.slackRead])
        try expectEqual(#require(await shown(load(fresh))).slackConnected, false)

        let demo = rig.module("demo", asks: [.notify, .slackRead])
        rig.list(demo)
        await core.waitForOpen()
        core.setChannels(["C0TEST0001"], module: "demo")
        #expect(try #require(await shown(load(demo))).slackConnected == nil)
        #expect(await rig.allow(demo))
        let more = rig.module("demo", asks: [.notify, .readUsage, .slackRead])
        let reload = Task { _ = await core.ask(more, kind: .reload) }
        let reloaded = try #require(await shown(reload))
        #expect(reloaded.new == [.readUsage] && reloaded.slackConnected == nil)

        core.setPermission(.slackRead, on: false, module: "demo")
        let kept = try #require(
            await shown(core.setPermission(.slackRead, on: true, module: "demo")))
        #expect(kept.kind == .switchedOn && kept.slackConnected == nil)
        core.setChannels([], module: "demo")
        let empty = try #require(
            await shown(core.setPermission(.slackRead, on: true, module: "demo")))
        #expect(empty.kind == .switchedOn && empty.slackConnected == false)
        expectEqual(
            ApprovalView.rows(empty).first?.note,
            "Connect Slack in Settings > Modules, then choose the channels.")
    }

    // MARK: The channel picker

    // An Allow that gives slack-read to a module with no channels chosen puts the picker up
    // after the approval, with the module's name and source, and Save keeps
    // the channels and tells the module.
    @Test func allowingSlackReadOpensThePicker() async throws {
        let rig = try CoreRig(slack: true)
        defer { rig.remove() }
        await rig.account?.waitForOpen()
        let core = rig.core
        let told = rig.told()
        let demo = rig.module("demo", asks: [.notify, .slackRead])
        rig.list(demo)
        let approval = Task { await core.approve(demo, kind: .load) }
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        #expect(await ended(approval))
        let pick = try #require(rig.picker)
        expectEqual(
            pick,
            ChannelPick(
                module: "demo", moduleName: "Demo", source: demo.source, ownApp: false))
        expectEqual(core.desk.held, 1)
        #expect(rig.save(["C0TEST0002", "C0TEST0001"]))
        #expect(await waitUntil { core.kept("demo") == ["C0TEST0002", "C0TEST0001"] })
        expectEqual(told.values, ["demo: C0TEST0002,C0TEST0001"])
        #expect(core.desk.current == nil)
    }

    // The picker only comes when slack-read goes from not allowed to allowed, so a Reload of a
    // module that already has it never brings it back, even when the user cancelled it and
    // chose nothing, and a Reload that asks for more doesn't either. A dev module that's allowed
    // while Developer mode is off gets no picker, and Choose channels… does nothing for it.
    @Test func aReloadOfAnAllowedModuleDoesntOpenThePicker() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        let more = rig.module("demo", asks: [.notify, .slackRead])
        rig.list(demo)
        #expect(await rig.allow(demo))
        #expect(rig.picker != nil)
        // The picker's own task, which has to end before the Reload, or the Reload would find
        // the cancelled picker still in choosing and open nothing whatever the grants say.
        let picking = core.chooseChannels(for: "demo")
        #expect(rig.save(nil))
        await ended(picking)
        expectEqual(core.kept("demo"), [])
        #expect(await core.approve(demo, kind: .reload))
        #expect(core.desk.current == nil)
        let asked = Task { await core.approve(more, kind: .reload) }
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        #expect(await ended(asked))
        #expect(core.desk.current == nil)
        #expect(core.record("demo").grants.has(.slackRead, in: more.manifest))

        let late = rig.module("late", asks: [.slackRead])
        rig.list(demo, late)
        core.lists.developerOn = false
        core.allow(late)
        #expect(core.record("late").grants.has(.slackRead, in: late.manifest))
        #expect(core.desk.current == nil)
        await ended(core.chooseChannels(for: "late"))
        #expect(core.desk.current == nil)
    }

    // Cancel keeps the channels the module had, and the module hears nothing.
    // Slack is connected, as a module hears nothing about its channels without it.
    @Test func cancelKeepsTheOldChannels() async throws {
        let rig = try CoreRig(slack: true)
        defer { rig.remove() }
        await rig.account?.waitForOpen()
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        await core.waitForOpen()
        core.setChannels(["C0TEST0001"], module: "demo")
        #expect(await rig.allow(demo))
        #expect(core.desk.current == nil)
        let told = rig.told()
        let choosing = core.chooseChannels(for: "demo")
        expectEqual(rig.picker?.module, "demo")
        #expect(rig.save(nil))
        await ended(choosing)
        expectEqual(core.kept("demo"), ["C0TEST0001"])
        #expect(told.values.isEmpty)
    }

    // A second Choose channels… while the module's picker is on the desk gives back the same
    // task and puts nothing more up, and once it's answered the next one is a picker of its own.
    // A module that isn't listed, or doesn't hold slack-read, gets none.
    @Test func aSecondChooseWhileOneShowsGivesTheSameTask() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        let quiet = rig.module("quiet", asks: [.notify])
        rig.list(demo, quiet)
        #expect(await rig.allow(quiet))
        #expect(await rig.allow(demo))
        #expect(rig.save(["C0TEST0001"]))
        #expect(await waitUntil { core.kept("demo") == ["C0TEST0001"] })
        let first = core.chooseChannels(for: "demo")
        let second = core.chooseChannels(for: "demo")
        expectEqual(first, second)
        expectEqual(core.desk.held, 1)
        #expect(rig.save(nil))
        await ended(first)
        let third = core.chooseChannels(for: "demo")
        #expect(third != first)
        expectEqual(core.desk.held, 1)
        #expect(rig.save(nil))
        await ended(third)
        await ended(core.chooseChannels(for: "quiet"))
        await ended(core.chooseChannels(for: "ghost"))
        core.setPermission(.slackRead, on: false, module: "demo")
        await ended(core.chooseChannels(for: "demo"))
        #expect(core.desk.current == nil)
    }

    // A picker the desk takes off again in the very turn it goes up, as a panel that closes as it
    // opens would, leaves nothing behind, so the next press of Choose channels puts up a picker of
    // its own rather than handing back the task of one that's ended (final review M9).
    @Test func aPickerAnsweredInItsOwnTurnLeavesNothingBehind() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        await core.waitForOpen()
        core.setChannels(["C0TEST0001"], module: "demo")
        #expect(await rig.allow(demo))
        #expect(core.desk.current == nil)
        rig.links.onOpen = { [weak core] in core?.desk.panelClosed() }
        await ended(core.chooseChannels(for: "demo"))
        #expect(core.desk.current == nil)
        rig.links.onOpen = nil
        #expect(
            await waitUntil {
                core.chooseChannels(for: "demo")
                return rig.picker?.module == "demo"
            })
        #expect(rig.save(nil))
    }

    // Removing the module takes its picker off the desk, the picker's task ends, and nothing
    // is kept for the module.
    @Test func removingTheModuleTakesThePickerOffTheDesk() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let choosing = core.chooseChannels(for: "demo")
        #expect(rig.picker != nil)
        let item = try #require(core.desk.current?.id)
        rig.list()
        await core.forget("demo")
        #expect(core.desk.current == nil)
        await ended(choosing)
        core.desk.savePick(["C0TEST0001"], item: item)
        expectEqual(core.kept("demo"), [])
        expectEqual(core.record("demo"), ModuleRecord())
    }

    // slack-read turned off takes the module's picker off the desk and tells the module the
    // channels it can't read now. Turned back on with channels kept, the module hears it has
    // them again, and with none the picker comes up after the Allow.
    @Test func slackReadOffTakesThePickerAndOnBringsItBack() async throws {
        let rig = try CoreRig(slack: true)
        defer { rig.remove() }
        await rig.account?.waitForOpen()
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        #expect(await rig.allow(demo))
        #expect(rig.save(["C0TEST0001"]))
        #expect(await waitUntil { core.kept("demo") == ["C0TEST0001"] })
        let told = rig.told()
        let choosing = core.chooseChannels(for: "demo")
        expectEqual(rig.picker?.module, "demo")
        core.setPermission(.slackRead, on: false, module: "demo")
        #expect(core.desk.current == nil)
        await ended(choosing)
        expectEqual(told.values, ["demo: C0TEST0001"])

        let kept = core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        await ended(kept)
        #expect(core.desk.current == nil)
        expectEqual(told.values, ["demo: C0TEST0001", "demo: C0TEST0001"])

        core.setPermission(.slackRead, on: false, module: "demo")
        core.setChannels([], module: "demo")
        let empty = core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        await ended(empty)
        expectEqual(rig.picker?.module, "demo")
    }

    // Settings names the channels the user saved in the picker this run, while Slack's
    // connected. The names live in memory only: a Disconnect forgets them, the next launch
    // doesn't have them, and heimdall.json holds only the ids. The picker's list comes from the
    // reader only while Slack's connected.
    @Test func savedChannelsGiveSettingsTheirNames() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let web = FakeSlackWeb()
        web.answer(
            .conversationsList,
            SlackFixtures.list([
                SlackFixtures.channelObject("C0TEST0001", name: "general"),
                SlackFixtures.channelObject("C0TEST0002", name: "random"),
            ]))
        let account = try await rig.connectedAccount()
        let reader = SlackReader(
            tokens: FakeTokens(), web: web, clock: rig.clock,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, log: { _ in })
        let core = rig.slackCore(SlackParts(account: account, reader: reader))
        defer { core.stopAll() }
        let demo = rig.module("demo", asks: [.slackRead])
        core.lists.list(demo)
        let approval = Task { await core.approve(demo, kind: .load) }
        #expect(await waitUntil { core.desk.current != nil })
        core.desk.answer(true, item: try #require(core.desk.current?.id))
        #expect(await ended(approval))
        let item = try #require(core.desk.current?.id)
        #expect(core.isSlackConnected)
        let list = await core.channelChoices(for: "demo")
        let listed = [
            SlackChannel(id: "C0TEST0001", name: "general"),
            SlackChannel(id: "C0TEST0002", name: "random"),
        ]
        expectEqual(
            list,
            .success(
                ChannelChoices(
                    workspace: SlackWorkspace(
                        id: SlackFixtures.teamID, name: SlackFixtures.teamName),
                    channels: listed, chosen: [])))
        core.desk.savePick(["C0TEST0001"], item: item)
        #expect(await waitUntil { core.channelName("C0TEST0001") == "general" })
        #expect(core.channelName("C0TEST0002") == nil)
        await account.onDisconnect()
        #expect(core.channelName("C0TEST0001") == nil)

        await core.waitForWrites()
        let next = rig.slackCore(SlackParts(account: account, reader: reader))
        defer { next.stopAll() }
        await next.waitForOpen()
        expectEqual(next.kept("demo"), ["C0TEST0001"])
        #expect(next.channelName("C0TEST0001") == nil)
        await expectEqual(rig.core.channelChoices(for: "demo"), .failure(.notConnected))
        expectEqual(web.calls(.conversationsList).count, 1)
    }

    // A channel the user unticked whose save failed doesn't come back with the Allow after the
    // restart. Nothing the ask doesn't show does: the approval says a choice of channels follows,
    // the picker comes up with nothing ticked, the old list reads nothing, the jobs run on the cap
    // and the model the approval showed rather than the ones picked before, and the hosts are the
    // ones it listed.
    @Test func anAllowAfterAFailedSaveGivesOnlyWhatTheAskShows() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (kept, unticked) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let support = rig.folder.url.appending(path: "connected", directoryHint: .isDirectory)
        try StoreText.writeGrants(
            [
                "demo": #"{"grants":{"allowed":["llm-jobs","open-links","slack-read"]},"#
                    + #""settings":{"llm-jobs":{"dailyCap":500,"model":"opus"},"#
                    + #""open-links":{"hosts":["old.example.com"]},"#
                    + #""slack-read":{"workspaces":{"T0EXAMPLE1":["#
                    + #""\#(kept)","\#(unticked)"]}}}}"#
            ], in: support)
        let store = await HeimdallStore.open(folder: support, steps: FailingSaves().steps)
        await ended(store.update("demo") { $0.channels = [kept] })
        expectEqual(store.taken["demo"]?.state, .unsaved)

        let web = FakeSlackWeb()
        web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(3)]))
        web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
        let (core, _) = try await rig.readingCore(web)
        defer { core.stopAll() }
        let demo = rig.module(
            "demo", asks: [.jobs, .openLinks, .slackRead], suggests: JobSuggestion(dailyCap: 5),
            hosts: ["example.com"])
        core.lists.list(demo)
        await core.waitForOpen()
        let ask = Task { await core.askAtStart(demo) }
        #expect(await waitUntil { core.desk.current != nil })
        guard let item = core.desk.current, case .approval(let approval) = item.kind else {
            Issue.record("The start didn't ask.")
            return
        }
        expectEqual(approval.slackConnected, true)
        expectEqual(approval.jobs, JobTerms(demo.manifest.suggests, standardCap: 20))
        core.desk.answer(true, item: item.id)
        #expect(await ended(ask))
        guard let picker = core.desk.current, case .channels = picker.kind else {
            Issue.record("No picker followed the Allow.")
            return
        }
        #expect(core.kept("demo").isEmpty)
        let router = core.router(for: demo, isOn: { true })
        let read = { (channel: String) in
            await rig.call(router, "slack.history", ["channel": .string(channel)])
        }
        await expectEqual(read(kept), CallRefusal.channelNotChosen.outcome)
        await expectEqual(read(unticked), CallRefusal.channelNotChosen.outcome)
        #expect(web.calls(.conversationsHistory).isEmpty)
        let policy = core.policy(demo)
        #expect(policy.cap == 5 && policy.model == .standard)
        expectEqual(core.record("demo").allowedHosts(in: demo.manifest), ["example.com"])

        core.desk.savePick([kept], item: picker.id)
        #expect(await waitUntil { core.kept("demo") == [kept] })
        guard case .value = await read(kept) else {
            Issue.record("The channel that was ticked can't be read.")
            return
        }
        await expectEqual(read(unticked), CallRefusal.channelNotChosen.outcome)
    }

    // A Disconnect or a sign-out forgets the list the picker loaded as well as the names, so a
    // Save after the next Connect has no names to keep from before it.
    @Test func aDisconnectForgetsThePickersList() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (core, account) = try await rig.readingCore(CoreRig.listingWeb())
        defer { core.stopAll() }
        let item = try #require(
            await rig.allowing(rig.module("demo", asks: [.slackRead]), on: core))
        guard case .success = await core.channelChoices(for: "demo") else {
            Issue.record("The picker's list didn't load.")
            return
        }
        await account.onDisconnect()
        #expect(!core.isSlackConnected)
        account.onConnect()
        #expect(core.isSlackConnected)
        core.desk.savePick(["C0TEST0001"], item: item.id)
        #expect(await waitUntil { core.kept("demo") == ["C0TEST0001"] })
        #expect(core.channelName("C0TEST0001") == nil)
    }

    // Slack counts as gone from the moment a Disconnect or a sign-out starts, while the account
    // still says it's connected as it revokes the tokens: a list that lands after that keeps
    // nothing, the picker can't load one, and a Save keeps no names, so none show after the
    // next Connect.
    @Test func nothingFromSlackIsKeptOnceADisconnectStarts() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let web = CoreRig.listingWeb()
        let gate = TestGate()
        defer { gate.openAll() }
        web.hold(.conversationsList, at: gate)
        let (core, account) = try await rig.readingCore(web)
        defer { core.stopAll() }
        let item = try #require(
            await rig.allowing(rig.module("demo", asks: [.slackRead]), on: core))
        let loading = Task { await core.channelChoices(for: "demo") }
        #expect(await gate.waitUntilHolding(1))
        await account.onDisconnect()
        gate.open()
        await expectEqual(ended(loading), .failure(.notConnected))
        await expectEqual(core.channelChoices(for: "demo"), .failure(.notConnected))
        expectEqual(web.calls(.conversationsList).count, 1)
        core.desk.savePick(["C0TEST0001"], item: item.id)
        #expect(await waitUntil { core.kept("demo") == ["C0TEST0001"] })
        account.onConnect()
        #expect(core.channelName("C0TEST0001") == nil)
    }

    // A picker's list names the channels its module already reads as soon as it loads, so after
    // a relaunch Choose channels… and Cancel still gives Settings the names. Only the module's
    // own channels are named, and only in memory.
    @Test func aPickersListNamesTheChannelsTheModuleReads() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (core, _) = try await rig.readingCore(CoreRig.listingWeb())
        defer { core.stopAll() }
        let demo = rig.module("demo", asks: [.slackRead])
        core.lists.list(demo)
        await core.waitForOpen()
        core.setChannels(["C0TEST0001"], module: "demo")
        #expect(try await rig.allowing(demo, on: core) == nil)
        let choosing = core.chooseChannels(for: "demo")
        let item = try #require(core.desk.current?.id)
        #expect(core.channelName("C0TEST0001") == nil)
        guard case .success = await core.channelChoices(for: "demo") else {
            Issue.record("The picker's list didn't load.")
            return
        }
        expectEqual(core.channelName("C0TEST0001"), "general")
        #expect(core.channelName("C0TEST0002") == nil)
        core.desk.answerPick(nil, item: item)
        await ended(choosing)
        expectEqual(core.channelName("C0TEST0001"), "general")
        expectEqual(core.kept("demo"), ["C0TEST0001"])
    }

    // An approval that asks for slack-read says whether Slack's connected, so it can say what
    // comes after the Allow, and one that doesn't ask for it says nothing either way.
    @Test func theApprovalKnowsWhetherSlackIsConnected() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        func shown(_ core: HeimdallCore, _ module: ModuleEntry) async -> ApprovalRequest? {
            let asked = Task { await core.ask(module, kind: .load) }
            guard await waitUntil({ core.desk.current != nil }),
                let item = core.desk.current, case .approval(let approval) = item.kind
            else { return nil }
            core.desk.answer(false, item: item.id)
            _ = await ended(asked)
            return approval
        }
        let reads = rig.module("reads", asks: [.slackRead])
        let quiet = rig.module("quiet", asks: [.notify])
        let notConnected = try #require(await shown(rig.core, reads))
        expectEqual(notConnected.slackConnected, false)
        expectEqual(
            ApprovalView.rows(notConnected).first?.note,
            "Connect Slack in Settings > Modules, then choose the channels.")
        #expect(try #require(await shown(rig.core, quiet)).slackConnected == nil)

        let account = try await rig.connectedAccount()
        let connected = rig.slackCore(SlackParts(account: account))
        defer { connected.stopAll() }
        let approval = try #require(await shown(connected, reads))
        expectEqual(approval.slackConnected, true)
        expectEqual(ApprovalView.rows(approval).first?.note, "You'll choose the channels next.")
    }

    // MARK: The cap for all modules

    // Every module's jobs count against the cap for all modules, so once two modules have
    // started the day's two, either one's next job is bifrost-job-cap-reached, while each is
    // well under its own cap. The policy carries the cap and the count, and a higher cap lets
    // the next job through.
    @Test func theCapInAllCountsEveryModulesJobs() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.jobs, .jobsAuto])
        let other = rig.module("other", asks: [.jobs, .jobsAuto])
        #expect(await rig.allow(demo))
        #expect(await rig.allow(other))
        #expect(rig.core.jobsInAll() == (used: 0, cap: 200))
        rig.core.setDailyCapInAll(2)
        let demoRouter = rig.core.router(for: demo, isOn: { true })
        let otherRouter = rig.core.router(for: other, isOn: { true })
        let job: [String: WireValue] = ["prompt": .string("Sum up")]
        let hi = CallOutcome.value(.object(["text": .string("hi")]))
        await expectEqual(rig.call(demoRouter, "llm.job", job), hi)
        await expectEqual(rig.call(otherRouter, "llm.job", job), hi)
        #expect(rig.core.jobsInAll() == (used: 2, cap: 2))
        let policy = rig.core.policy(demo)
        #expect(policy.usedToday == 1 && policy.cap == 50)
        #expect(policy.usedTodayInAll == 2 && policy.capInAll == 2)
        let refused = CallRefusal.bifrostJobCapReached.outcome
        await expectEqual(rig.call(demoRouter, "llm.job", job), refused)
        await expectEqual(rig.call(otherRouter, "llm.job", job), refused)
        expectEqual(rig.core.record("demo").jobsToday, 1)
        expectEqual(rig.core.record("other").jobsToday, 1)
        rig.core.setDailyCapInAll(3)
        await expectEqual(rig.call(otherRouter, "llm.job", job), hi)
        #expect(rig.core.jobsInAll() == (used: 3, cap: 3))
    }

    // A Remove takes the module's own count with its record but leaves the count for all
    // modules, which the next launch reads back, so removing a module and allowing it again
    // doesn't give its jobs back for the day.
    @Test func removingAModuleKeepsTheCountInAll() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.jobs, .jobsAuto])
        #expect(await rig.allow(demo))
        rig.core.setDailyCapInAll(1)
        let job: [String: WireValue] = ["prompt": .string("Sum up")]
        let router = rig.core.router(for: demo, isOn: { true })
        let hi = CallOutcome.value(.object(["text": .string("hi")]))
        await expectEqual(rig.call(router, "llm.job", job), hi)
        await rig.core.forget("demo")
        expectEqual(rig.core.record("demo"), ModuleRecord())
        #expect(rig.core.jobsInAll() == (used: 1, cap: 1))

        #expect(await rig.allow(demo))
        let again = rig.core.router(for: demo, isOn: { true })
        expectEqual(rig.core.policy(demo).usedToday, 0)
        await expectEqual(rig.call(again, "llm.job", job), CallRefusal.bifrostJobCapReached.outcome)
        await rig.core.waitForWrites()
        let next = rig.anotherCore()
        defer { next.stopAll() }
        await next.waitForOpen()
        #expect(next.jobsInAll() == (used: 1, cap: 1))
    }

    // A cap Settings wouldn't take changes nothing, the ends of the range are taken, and nil
    // goes back to the standard 200. A cap set before heimdall.json opens holds once it has, and
    // the cap reaches the file.
    @Test func aCapOutsideTheRangeIsIgnored() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        await rig.core.waitForOpen()
        expectEqual(rig.core.jobsInAll().cap, 200)
        for cap in [0, -1, 1_001, Int.max] {
            rig.core.setDailyCapInAll(cap)
            expectEqual(rig.core.jobsInAll().cap, 200, "\(cap)")
        }
        rig.core.setDailyCapInAll(1_000)
        expectEqual(rig.core.jobsInAll().cap, 1_000)
        rig.core.setDailyCapInAll(1)
        rig.core.setDailyCapInAll(1_001)
        expectEqual(rig.core.jobsInAll().cap, 1)
        rig.core.setDailyCapInAll(nil)
        expectEqual(rig.core.jobsInAll().cap, 200)
        await rig.core.waitForWrites()

        let next = rig.anotherCore()
        defer { next.stopAll() }
        // The store opens in a task, so it can't be open yet in this turn.
        next.setDailyCapInAll(7)
        next.setDailyCapInAll(0)
        await next.waitForOpen()
        expectEqual(next.jobsInAll().cap, 7)
        await next.waitForWrites()
        let file = HeimdallStore.file(in: CoreRig.support(of: rig.folder))
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        expectEqual((object as? [String: Any])?["dailyCapInAll"] as? Int, 7)
    }

    // Yesterday's count doesn't hold today's jobs back: with yesterday at the cap, today's first
    // job runs, and the count for all modules starts again from one under today's date.
    @Test func yesterdaysCountInAllHoldsNothingBack() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        await rig.core.waitForOpen()
        let grants = #"{"allowed":["llm-jobs","llm-jobs-auto"],"removed":[]}"#
        let demoRecord = #"{"grants":\#(grants),"jobDay":"2000-01-01","jobsToday":3}"#
        let counted = #"{"count":3,"day":"2000-01-01"}"#
        let text = #"{"dailyCapInAll":3,"jobsInAll":\#(counted),"modules":{"demo":\#(demoRecord)},"#
            + #""version":1}"#
        let file = HeimdallStore.file(in: CoreRig.support(of: rig.folder))
        try Data(text.utf8).write(to: file)
        try StoreText.stamp(["demo"], in: CoreRig.support(of: rig.folder))

        let next = rig.anotherCore()
        defer { next.stopAll() }
        await next.waitForOpen()
        #expect(next.jobsInAll() == (used: 0, cap: 3))
        let demo = rig.module("demo", asks: [.jobs, .jobsAuto])
        let router = next.router(for: demo, isOn: { true })
        let answer = await rig.call(router, "llm.job", ["prompt": .string("Sum up")])
        expectEqual(answer, .value(.object(["text": .string("hi")])))
        #expect(next.jobsInAll() == (used: 1, cap: 3))
        await next.waitForWrites()
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let inAll = (object as? [String: Any])?["jobsInAll"] as? [String: Any]
        expectEqual(inAll?["day"] as? String, JobsService.today())
        expectEqual(inAll?["count"] as? Int, 1)
    }
}
