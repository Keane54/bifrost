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
            openHeimdall: { seen.record("openHeimdall") },
            closeHeimdall: { seen.record("closeHeimdall") },
            openInBrowser: { [opened] url in
                seen.record("openInBrowser")
                opened.record(url)
                return self.browserOpens
            })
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
// killed.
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
        let tail =
            sleeps
            ? "exec /bin/sleep 60"
            : #"printf '%s' '{"type":"result","is_error":false,"result":"hi"}'"#
        let script = """
            #!/bin/sh
            printf '%s\\n' "$@" >> '\(folder.appending("claude-args"))'
            /bin/cat > /dev/null
            echo $$ > '\(folder.appending("claude-pid"))'
            \(tail)

            """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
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
}

@MainActor
private struct CoreRig {
    let folder: TemporaryFolder
    let clock = ManualClock()
    let links = LinkCalls()
    // Every line the core writes to the Event log.
    let lines = Recorder<String>()
    let claude: FakeJobClaude
    let core: HeimdallCore
    // A folder a Discuss session can start in.
    let work: URL

    // A sleeping CLI holds every job until it's killed.
    init(sleepingCLI: Bool = false) throws {
        let folder = try TemporaryFolder()
        let claude = try FakeJobClaude(in: folder, sleeps: sleepingCLI)
        links.claude = claude.runner
        self.folder = folder
        self.claude = claude
        let lines = lines
        core = HeimdallCore(
            supportFolder: Self.support(of: folder), jobsRoot: Self.jobsRoot(of: folder),
            links: links.links, clock: clock, log: { lines.record($0) })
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
        HeimdallCore(
            supportFolder: Self.support(of: folder), jobsRoot: Self.jobsRoot(of: folder),
            links: links.links, clock: clock, log: { _ in })
    }

    func remove() {
        core.stopAll()
        folder.remove()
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
        core.listed = { id in entries.first { $0.id == id } }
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
    // no picker shows.
    func save(_ channels: [String]?) -> Bool {
        guard let item = core.desk.current, case .channels = item.kind else { return false }
        core.desk.answerPick(channels, item: item.id)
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
        let slackFolder = folder.url.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: slackFolder, withIntermediateDirectories: true)
        let connection = SlackConnection(
            teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
            teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: nil,
            connectedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try JSONFile.write(
            JSONFile.encode(SlackConnectionFile(connection: connection)),
            to: SlackConnectionFile.url(in: slackFolder))
        let account = SlackAccount(
            variant: .development, support: slackFolder, store: MemorySecretStore(),
            web: FakeSlackWeb(), openInBrowser: { _ in false }, clock: clock,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, log: { _ in })
        await account.waitForOpen()
        return account
    }

    // A core of its own on Slack's parts, in folders of its own. The test stops it.
    func slackCore(_ parts: SlackParts) -> HeimdallCore {
        HeimdallCore(
            supportFolder: folder.url.appending(path: "connected", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/connected", directoryHint: .isDirectory),
            links: links.links, slack: parts, clock: clock, log: { _ in })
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
        core.listed = { $0 == module.id ? module : nil }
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
// update hook records what it's handed.
@MainActor
private struct SlackBed {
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
    // The updates for a change of connection: Slack connecting, or a Disconnect or sign-out.
    let connections = Recorder<[String]>()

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
            clock: rig.clock, now: { SlackBed.now }, log: { lines.record($0) })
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
        let (updates, connections) = (updates, connections)
        core.onSlackUpdate = { channels, connection in
            updates.record(channels)
            if connection { connections.record(channels) }
        }
        let demo = rig.module("demo", asks: [.slackRead])
        self.demo = demo
        core.listed = { $0 == "demo" ? demo : nil }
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

// The Event log lines about links, in order.
private func linkLines(_ lines: Recorder<String>) -> [String] {
    lines.values.filter { $0.contains("link to") }
}

// How many times something was asked, from the main actor.
@MainActor
private final class Count {
    var value = 0
}

// True once Slack has signed the account out, so it needs connecting again.
@MainActor
private func isSignedOut(_ account: SlackAccount) -> Bool {
    guard case .needsConnect = account.state else { return false }
    return true
}

// The ts of each message in a Slack page's answer, in order.
private func stamps(_ outcome: CallOutcome) -> [String] {
    guard case .value(.object(let page)) = outcome, case .array(let messages)? = page["messages"]
    else { return [] }
    return messages.compactMap { message in
        guard case .object(let fields) = message, case .string(let ts)? = fields["ts"] else {
            return nil
        }
        return ts
    }
}

private func row(_ name: String, id: String, short: String?, at time: Int) -> SessionSummary {
    SessionSummary(
        id: id, shortId: short, name: name, state: .idle, folder: "/tmp/repo", branch: nil,
        lastActivity: time)
}

// The names in a sessions.list answer, newest first.
private func names(_ outcome: CallOutcome) -> [String] {
    guard case .value(.array(let rows)) = outcome else { return [] }
    return rows.compactMap { row in
        guard case .object(let fields) = row, case .string(let name)? = fields["name"] else {
            return nil
        }
        return name
    }
}

@MainActor
@Suite("Heimdall's core", .testTimeLimit, .tags(.realProcess))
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
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(.module(id: "ideas", panel: "main"))
        #expect(await waitUntil { rig.received(#"{"id":2,"type":"result","value":1}"#) })
        #expect(rig.received(#"{"id":1,"type":"result","value":null}"#))
    }

    @Test func aCallCantReachAnotherModulesStorage() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let alpha = rig.core.router(for: rig.module("alpha"), isOn: { true })
        let beta = rig.core.router(for: rig.module("beta"), isOn: { true })
        for (router, value) in [(alpha, 1.0), (beta, 2.0)] {
            let set = await rig.call(
                router, "storage.set", ["key": .string("k"), "value": .number(value)])
            #expect(set == .value(.null))
        }
        #expect(await rig.call(alpha, "storage.get", ["key": .string("k")]) == .value(.number(1)))
        #expect(await rig.call(beta, "storage.get", ["key": .string("k")]) == .value(.number(2)))
    }

    // A session Discuss started is known by its short id from its launch, so its row never
    // shows, whatever its row id turns out to be.
    @Test func discussSessionsArentListed() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.readSessions, .discuss])
        #expect(await rig.allow(demo))
        rig.links.rows = [
            row("Started", id: "row-new", short: "abcd1234", at: 3),
            row("Other", id: "row-b", short: "bbbb0000", at: 2),
            row("No short id", id: "row-c", short: nil, at: 1),
        ]
        let router = rig.core.router(for: demo, isOn: { true })
        let asked = await rig.call(router, "discuss.request", ["title": .string("Look")])
        #expect(asked == .value(.null))
        let item = try #require(rig.core.desk.current)
        let start = await rig.core.desk.startDiscuss(
            prompt: "Look at this", folder: rig.work, item: item.id)
        #expect(start == .started("row-new"))
        #expect(names(await rig.call(router, "sessions.list")) == ["Other", "No short id"])

        // A start that reports no launch still gives its row id, which hides the row too.
        rig.links.launch = nil
        rig.links.started = .success("row-late")
        rig.links.rows.append(row("Late", id: "row-late", short: "cccc1111", at: 4))
        let again = await rig.call(router, "discuss.request", ["title": .string("Again")])
        #expect(again == .value(.null))
        let next = try #require(rig.core.desk.current)
        let late = await rig.core.desk.startDiscuss(
            prompt: "Look again", folder: rig.work, item: next.id)
        #expect(late == .started("row-late"))
        #expect(names(await rig.call(router, "sessions.list")) == ["Other", "No short id"])
    }

    // R15: a list asked for while a Discuss start is under way waits for it, so it never reads
    // the rows in the gap between the launch and the record.
    @Test func aListDuringADiscussStartNeverShowsIt() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        rig.links.startGate = gate
        let demo = rig.module("demo", asks: [.readSessions, .discuss])
        #expect(await rig.allow(demo))
        rig.links.rows = [
            row("Started", id: "row-new", short: "abcd1234", at: 2),
            row("Other", id: "row-b", short: "bbbb0000", at: 1),
        ]
        let router = rig.core.router(for: demo, isOn: { true })
        let asked = await rig.call(router, "discuss.request", ["title": .string("Look")])
        #expect(asked == .value(.null))
        let item = try #require(rig.core.desk.current)
        let (desk, work) = (rig.core.desk, rig.work)
        let start = Task { await desk.startDiscuss(prompt: "Look", folder: work, item: item.id) }
        #expect(await gate.waitUntilHolding(1))
        let list = Task { await router.answer(name: "sessions.list", args: .object([:])) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.links.rowReads == 0)
        gate.openAll()
        #expect(await ended(start) == .started("row-new"))
        #expect(names(await ended(list)) == ["Other"])
    }

    @Test func notifyGoesOutWithTheModulesName() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.notify])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        let args: [String: WireValue] = ["title": .string("Hello"), "body": .string("Done.")]
        #expect(await rig.call(router, "notify", args) == .value(.null))
        #expect(rig.links.notes == [["demo", "Demo: Hello", "Done."]])
        rig.links.notificationsOn = false
        #expect(await rig.call(router, "notify", args) == .value(.null))
        #expect(rig.links.notes.count == 1)
    }

    // The model the user picked wins over the manifest's suggestion, and the job counts against
    // today's cap.
    @Test func aJobUsesTheRecordedModel() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module(
            "demo", asks: [.jobs, .jobsAuto], suggests: JobSuggestion(model: .sonnet))
        #expect(await rig.allow(demo))
        rig.core.setModel(.haiku, module: "demo")
        let router = rig.core.router(for: demo, isOn: { true })
        let answer = await rig.call(router, "llm.job", ["prompt": .string("Sum up")])
        #expect(answer == .value(.object(["text": .string("hi")])))
        let arguments = rig.claude.arguments
        let model = try #require(arguments.firstIndex(of: "--model"))
        #expect(arguments.dropFirst(model + 1).first == "haiku")
        #expect(rig.core.record("demo").jobsToday == 1)
        #expect(rig.core.policy(demo).usedToday == 1)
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
        #expect(approval.kind == .switchedOn)
        #expect(approval.new == [.notify])
        #expect(approval.permissions.map(\.permission) == [.notify, .readUsage])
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
        #expect(second == first)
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
        #expect(approval.new == [.readUsage])
        #expect(rig.answer(false))
        await ended(other)
        #expect(rig.core.desk.held == 0)
        #expect(!rig.core.granted(.readUsage, to: demo))

        let again = rig.core.setPermission(.readUsage, on: true, module: "demo")
        #expect(again != other)
        #expect(await waitUntil { rig.core.desk.current != nil })
        #expect(rig.answer(true))
        await ended(again)
        #expect(rig.core.granted(.readUsage, to: demo))
    }

    // llm-jobs switched off ends a job that waits for Refresh at once.
    @Test func turningJobsOffEndsTheWaitingJobs() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.jobs])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        let job = Task {
            await router.answer(name: "llm.job", args: .object(["prompt": .string("Sum up")]))
        }
        #expect(await waitUntil { rig.core.jobs.waiting("demo") == 1 })
        rig.core.setPermission(.jobs, on: false, module: "demo")
        #expect(await ended(job) == CallRefusal.jobCancelled.outcome)
        #expect(rig.core.jobs.waiting("demo") == 0)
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
        #expect(rig.core.record("demo") == ModuleRecord())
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
        #expect(rig.core.record("demo") == ModuleRecord())
    }

    // A storage call that comes while the module's forgotten waits for the forget, then gets
    // nothing unless the module's on again, and an on module finds its old values gone.
    @Test func aStorageCallDuringAForgetWaitsForIt() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let alpha = rig.core.router(for: rig.module("alpha"), isOn: { true })
        let set = await rig.call(alpha, "storage.set", ["key": .string("k"), "value": .number(1)])
        #expect(set == .value(.null))
        await rig.core.waitForWrites()
        let folder = try #require(
            ModuleStorage.folder(for: "alpha", in: CoreRig.support(of: rig.folder)))
        #expect(fileExists(folder.appending(path: "storage.json").path(percentEncoded: false)))
        let core = rig.core
        let forget = core.startForget("alpha")
        let off = Task { await core.storage(for: "alpha", while: { false }) == nil }
        #expect(await ended(off))
        await ended(forget)
        #expect(!fileExists(folder.path(percentEncoded: false)))
        #expect(await rig.call(alpha, "storage.get", ["key": .string("k")]) == .value(.null))
    }

    @Test func turningDiscussOffDropsItsRequest() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.discuss])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        let asked = await rig.call(router, "discuss.request", ["title": .string("Look")])
        #expect(asked == .value(.null))
        #expect(rig.core.desk.current != nil)
        rig.core.setPermission(.discuss, on: false, module: "demo")
        #expect(rig.core.desk.current == nil)
    }

    // llm-jobs-auto turned back on frees a job that was waiting for Refresh.
    @Test func turningAutoBackOnFreesTheWaitingJobs() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.jobs, .jobsAuto])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        rig.core.setPermission(.jobsAuto, on: false, module: "demo")
        let job = Task {
            await router.answer(name: "llm.job", args: .object(["prompt": .string("Sum up")]))
        }
        #expect(await waitUntil { rig.core.jobs.waiting("demo") == 1 })
        let switched = rig.core.setPermission(.jobsAuto, on: true, module: "demo")
        #expect(await waitUntil { rig.core.desk.current != nil })
        #expect(rig.answer(true))
        await ended(switched)
        #expect(await waitUntil { rig.core.jobs.waiting("demo") == 0 })
        #expect(await ended(job) == .value(.object(["text": .string("hi")])))
    }

    // A run empties its job folder again at its end, so forget waits for the module's jobs to
    // end before it takes the folder away.
    @Test func forgetEndsTheJobBeforeItsFolderGoes() async throws {
        let rig = try CoreRig(sleepingCLI: true)
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.jobs, .jobsAuto])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        let job = Task {
            await router.answer(name: "llm.job", args: .object(["prompt": .string("Sum up")]))
        }
        #expect(await waitUntil { rig.claude.pid != nil })
        let cli = try #require(rig.claude.pid)
        await rig.core.forget("demo")
        #expect(await ended(job) == CallRefusal.jobCancelled.outcome)
        // Once the run has ended too, nothing has brought the folder back.
        let folder = CoreRig.jobsRoot(of: rig.folder).appending(path: "demo")
        #expect(!fileExists(folder.path(percentEncoded: false)))
        #expect(await waitUntil { hostGone(cli) })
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
        #expect(next.record("demo") == ModuleRecord())
        next.setPermission(.notify, on: false, module: "demo")
        let router = next.router(for: demo, isOn: { true })
        let answer = await rig.call(router, "notify", ["title": .string("Hello")])
        #expect(answer == CallRefusal.notAllowed.outcome)
        #expect(rig.links.notes.isEmpty)
        await next.waitForWrites()

        let third = rig.anotherCore()
        defer { third.stopAll() }
        #expect(await third.has(.notify, in: demo) == false)
        #expect(third.record("demo").grants.removed == [.notify])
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
        #expect(ApprovalView.rows(approval).first?.new == true)
        #expect(ApprovalView.rows(approval).first?.note == "Up to 500 jobs a day, with Opus.")
        // While it asks, and after Don't allow, the jobs keep what the user allowed.
        #expect(core.policy(raised).cap == 5 && core.policy(raised).model == .haiku)
        #expect(rig.answer(false))
        #expect(await ended(denied) == .denied)
        #expect(core.policy(first).cap == 5 && core.policy(first).model == .haiku)
        #expect(core.record("demo").suggests == JobSuggestion(model: .haiku, dailyCap: 5))

        let allowed = Task { await core.approve(raised, kind: .reload) }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(rig.answer(true))
        #expect(await ended(allowed))
        #expect(core.policy(raised).cap == 500 && core.policy(raised).model == .opus)

        let lower = rig.module(
            "demo", asks: [.jobs], suggests: JobSuggestion(model: .opus, dailyCap: 20))
        #expect(await core.ask(lower, kind: .reload) == .allowed)
        #expect(core.desk.current == nil)
        // Another model asks, even the default one.
        let other = rig.module("demo", asks: [.jobs], suggests: JobSuggestion(dailyCap: 20))
        let asked = Task { await core.ask(other, kind: .reload) }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(rig.answer(false))
        #expect(await ended(asked) == .denied)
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
        #expect(approval.notes == "Fixes the due date.")
        #expect(rig.answer(false))
        #expect(await ended(update) == .denied)

        let plain = Task {
            await core.ask(version(rig.module("plain")), kind: .update, update: notes)
        }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(rig.answer(true))
        #expect(await ended(plain) == .allowed)
        // A Reload that asks for nothing new still never shows.
        #expect(await core.ask(old, kind: .reload) == .allowed)
        #expect(core.desk.current == nil)
    }

    // I2: the cap and model under llm-jobs, with the standard cap and the default model for what
    // the manifest leaves out.
    @Test func theJobTermsReadAsALine() {
        #expect(
            ApprovalView.jobTerms(JobTerms(nil, standardCap: 50))
                == "Up to 50 jobs a day, with the default model.")
        #expect(
            ApprovalView.jobTerms(JobTerms(JobSuggestion(model: .haiku), standardCap: 50))
                == "Up to 50 jobs a day, with Haiku.")
        #expect(
            ApprovalView.jobTerms(JobTerms(JobSuggestion(dailyCap: 1), standardCap: 50))
                == "Up to 1 job a day, with the default model.")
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
        #expect(core.record("demo").suggests == JobSuggestion(dailyCap: 5))
        _ = core.router(for: raised, isOn: { true })
        let switched = core.setPermission(.jobs, on: true, module: "demo")
        #expect(await waitUntil { core.desk.current != nil })
        guard case .approval(let approval)? = core.desk.current?.kind else {
            Issue.record("The switch didn't ask.")
            return
        }
        let terms = ApprovalView.rows(approval).first?.note
        #expect(terms == "Up to 400 jobs a day, with the default model.")
        #expect(rig.answer(true))
        await ended(switched)
        #expect(core.policy(raised).cap == 400)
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
        #expect(shown.tier == .permissive)
        #expect(
            ApprovalView.rows(shown).last?.note
                == "Links to example.com and *.example.org open straight away, and any other "
                + "link asks you first. *.example.org includes any subdomain of example.org. "
                + PermissionNotes.bestEffort)
        #expect(rig.answer(true))
        #expect(await ended(allowed))
        #expect(rig.core.record("links").hosts == hosts)
        #expect(rig.core.record("links").allowedHosts(in: links.manifest) == hosts)

        let bare = rig.module("bare", asks: [.openLinks])
        #expect(await rig.allow(bare))
        #expect(rig.core.record("bare").hosts == [])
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
        #expect(rows.map(\.new) == [true, false])
        #expect(rows.first?.title == ModulePermission.openLinks.title)
        #expect(
            rows.first?.note
                == "Links to example.com and b.example open straight away, and any other link "
                + "asks you first. \(PermissionNotes.bestEffort)")
        #expect(rig.answer(false))
        #expect(await ended(denied) == .denied)
        #expect(core.record("demo").hosts == ["example.com"])
        #expect(core.record("demo").allowedHosts(in: wider.manifest) == ["example.com"])

        let allowed = Task { await core.approve(wider, kind: .reload) }
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        #expect(await ended(allowed))
        #expect(core.record("demo").hosts == ["example.com", "b.example"])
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
        #expect(core.record("demo").hosts == ["b.example"])
        let back = Task { await core.ask(both, kind: .reload) }
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.approval?.new == [.openLinks])
        #expect(rig.answer(false))
        #expect(await ended(back) == .denied)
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
        #expect(core.record("demo").hosts == ["example.com"])
        #expect(core.record("demo").allowedHosts(in: first.manifest) == nil)

        let moved = rig.module("demo", asks: [.openLinks], hosts: ["c.example"])
        #expect(await core.approve(moved, kind: .reload))
        #expect(core.desk.current == nil)
        #expect(core.record("demo").hosts == ["example.com"])
        _ = core.router(for: moved, isOn: { true })
        let switched = core.setPermission(.openLinks, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        let approval = try #require(rig.approval)
        #expect(approval.kind == .switchedOn && approval.new == [.openLinks])
        #expect(
            ApprovalView.rows(approval).first?.note
                == "Links to c.example open straight away, and any other link asks you first. "
                + PermissionNotes.bestEffort)
        #expect(rig.answer(true))
        await ended(switched)
        #expect(core.record("demo").hosts == ["c.example"])
        #expect(core.record("demo").allowedHosts(in: moved.manifest) == ["c.example"])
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
        #expect(core.channels(of: "demo") == [valid[2], valid[0], valid[1]] + valid[3..<20])
        #expect(core.channels(of: "demo").count == 20)
        core.setChannels([], module: "demo")
        #expect(core.channels(of: "demo") == [])
        #expect(core.channels(of: "other") == [])
    }

    // heimdall.json holds each module's channels as ids, with nothing else about them, and a
    // later launch reads them back.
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
        #expect(record["channels"] as? [String] == ["C0TEST0001", "C0TEST0002"])
        #expect(
            Set(record.keys)
                == [
                    "grants", "suggests", "model", "dailyCap", "jobDay", "jobsToday", "channels",
                    "hosts",
                ])
        let next = rig.anotherCore()
        defer { next.stopAll() }
        await next.waitForOpen()
        #expect(next.channels(of: "demo") == ["C0TEST0001", "C0TEST0002"])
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
        #expect(core.channels(of: "demo") == ["C0TEST0001"])

        #expect(await rig.allow(other))
        core.setChannels(["C0TEST0002"], module: "other")
        #expect(await core.approve(rig.module("other", asks: [.notify]), kind: .reload))
        #expect(core.channels(of: "other") == [])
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
        #expect(core.channels(of: "demo") == ["C0TEST0001"])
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
        #expect(try #require(await shown(load(fresh))).slackConnected == false)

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
        #expect(
            ApprovalView.rows(empty).first?.note
                == "Connect Slack in Settings > Modules, then choose the channels.")
    }

    // MARK: The channel picker

    // An Allow that gives slack-read to a module with no channels chosen puts the picker up
    // after the approval, with the module's name and source and nothing ticked, and Save keeps
    // the channels and tells the module.
    @Test func allowingSlackReadOpensThePicker() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let told = rig.told()
        let demo = rig.module("demo", asks: [.notify, .slackRead])
        rig.list(demo)
        let approval = Task { await core.approve(demo, kind: .load) }
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        #expect(await ended(approval))
        let pick = try #require(rig.picker)
        #expect(
            pick
                == ChannelPick(
                    module: "demo", moduleName: "Demo", source: demo.source, chosen: [],
                    ownApp: false))
        #expect(core.desk.held == 1)
        #expect(rig.save(["C0TEST0002", "C0TEST0001"]))
        #expect(await waitUntil { core.channels(of: "demo") == ["C0TEST0002", "C0TEST0001"] })
        #expect(told.values == ["demo: C0TEST0002,C0TEST0001"])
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
        #expect(core.channels(of: "demo") == [])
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
        core.canAsk = { $0 != .dev }
        core.allow(late)
        #expect(core.record("late").grants.has(.slackRead, in: late.manifest))
        #expect(core.desk.current == nil)
        await ended(core.chooseChannels(for: "late"))
        #expect(core.desk.current == nil)
    }

    // Cancel keeps the channels the module had, and the module hears nothing.
    @Test func cancelKeepsTheOldChannels() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        await core.waitForOpen()
        core.setChannels(["C0TEST0001"], module: "demo")
        #expect(await rig.allow(demo))
        #expect(core.desk.current == nil)
        let told = rig.told()
        let choosing = core.chooseChannels(for: "demo")
        #expect(rig.picker?.chosen == ["C0TEST0001"])
        #expect(rig.save(nil))
        await ended(choosing)
        #expect(core.channels(of: "demo") == ["C0TEST0001"])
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
        #expect(await waitUntil { core.channels(of: "demo") == ["C0TEST0001"] })
        let first = core.chooseChannels(for: "demo")
        let second = core.chooseChannels(for: "demo")
        #expect(first == second)
        #expect(core.desk.held == 1)
        #expect(rig.save(nil))
        await ended(first)
        let third = core.chooseChannels(for: "demo")
        #expect(third != first)
        #expect(core.desk.held == 1)
        #expect(rig.save(nil))
        await ended(third)

        await ended(core.chooseChannels(for: "quiet"))
        await ended(core.chooseChannels(for: "ghost"))
        core.setPermission(.slackRead, on: false, module: "demo")
        await ended(core.chooseChannels(for: "demo"))
        #expect(core.desk.current == nil)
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
        core.desk.answerPick(["C0TEST0001"], item: item)
        #expect(core.channels(of: "demo") == [])
        #expect(core.record("demo") == ModuleRecord())
    }

    // slack-read turned off takes the module's picker off the desk and tells the module the
    // channels it can't read now. Turned back on with channels kept, the module hears it has
    // them again, and with none the picker comes up after the Allow.
    @Test func slackReadOffTakesThePickerAndOnBringsItBack() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let core = rig.core
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        #expect(await rig.allow(demo))
        #expect(rig.save(["C0TEST0001"]))
        #expect(await waitUntil { core.channels(of: "demo") == ["C0TEST0001"] })
        let told = rig.told()
        let choosing = core.chooseChannels(for: "demo")
        #expect(rig.picker?.chosen == ["C0TEST0001"])
        core.setPermission(.slackRead, on: false, module: "demo")
        #expect(core.desk.current == nil)
        await ended(choosing)
        #expect(told.values == ["demo: C0TEST0001"])

        let kept = core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        await ended(kept)
        #expect(core.desk.current == nil)
        #expect(told.values == ["demo: C0TEST0001", "demo: C0TEST0001"])

        core.setPermission(.slackRead, on: false, module: "demo")
        core.setChannels([], module: "demo")
        let empty = core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { rig.approval != nil })
        #expect(rig.answer(true))
        await ended(empty)
        #expect(rig.picker?.module == "demo")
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
        core.listed = { $0 == "demo" ? demo : nil }
        let approval = Task { await core.approve(demo, kind: .load) }
        #expect(await waitUntil { core.desk.current != nil })
        core.desk.answer(true, item: try #require(core.desk.current?.id))
        #expect(await ended(approval))
        let item = try #require(core.desk.current?.id)
        #expect(core.isSlackConnected)
        let list = await core.publicChannels()
        #expect(
            list
                == .success([
                    SlackChannel(id: "C0TEST0001", name: "general"),
                    SlackChannel(id: "C0TEST0002", name: "random"),
                ]))
        core.desk.answerPick(["C0TEST0001"], item: item)
        #expect(await waitUntil { core.channelName("C0TEST0001") == "general" })
        #expect(core.channelName("C0TEST0002") == nil)
        await account.onDisconnect()
        #expect(core.channelName("C0TEST0001") == nil)

        await core.waitForWrites()
        let next = rig.slackCore(SlackParts(account: account, reader: reader))
        defer { next.stopAll() }
        await next.waitForOpen()
        #expect(next.channels(of: "demo") == ["C0TEST0001"])
        #expect(next.channelName("C0TEST0001") == nil)
        #expect(await rig.core.publicChannels() == .failure(.notConnected))
        #expect(web.calls(.conversationsList).count == 1)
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
        guard case .success = await core.publicChannels() else {
            Issue.record("The picker's list didn't load.")
            return
        }
        await account.onDisconnect()
        #expect(!core.isSlackConnected)
        account.onConnect()
        #expect(core.isSlackConnected)
        core.desk.answerPick(["C0TEST0001"], item: item.id)
        #expect(await waitUntil { core.channels(of: "demo") == ["C0TEST0001"] })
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
        let loading = Task { await core.publicChannels() }
        #expect(await gate.waitUntilHolding(1))
        await account.onDisconnect()
        gate.open()
        #expect(await ended(loading) == .failure(.notConnected))
        #expect(await core.publicChannels() == .failure(.notConnected))
        #expect(web.calls(.conversationsList).count == 1)
        core.desk.answerPick(["C0TEST0001"], item: item.id)
        #expect(await waitUntil { core.channels(of: "demo") == ["C0TEST0001"] })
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
        core.listed = { $0 == "demo" ? demo : nil }
        await core.waitForOpen()
        core.setChannels(["C0TEST0001"], module: "demo")
        #expect(try await rig.allowing(demo, on: core) == nil)
        let choosing = core.chooseChannels(for: "demo")
        let item = try #require(core.desk.current?.id)
        #expect(core.channelName("C0TEST0001") == nil)
        guard case .success = await core.publicChannels() else {
            Issue.record("The picker's list didn't load.")
            return
        }
        #expect(core.channelName("C0TEST0001") == "general")
        #expect(core.channelName("C0TEST0002") == nil)
        core.desk.answerPick(nil, item: item)
        await ended(choosing)
        #expect(core.channelName("C0TEST0001") == "general")
        #expect(core.channels(of: "demo") == ["C0TEST0001"])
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
        #expect(notConnected.slackConnected == false)
        #expect(
            ApprovalView.rows(notConnected).first?.note
                == "Connect Slack in Settings > Modules, then choose the channels.")
        #expect(try #require(await shown(rig.core, quiet)).slackConnected == nil)

        let account = try await rig.connectedAccount()
        let connected = rig.slackCore(SlackParts(account: account))
        defer { connected.stopAll() }
        let approval = try #require(await shown(connected, reads))
        #expect(approval.slackConnected == true)
        #expect(ApprovalView.rows(approval).first?.note == "You'll choose the channels next.")
    }

    // F1: a session's name, folder and branch reach the module with no hidden character, so a
    // module that shows them never pauses on one.
    @Test func theSessionListComesCleaned() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.readSessions])
        #expect(await rig.allow(demo))
        rig.links.rows = [
            SessionSummary(
                id: "row-a", shortId: "aaaa0000", name: "Fix\u{202E} it\u{200B}", state: .idle,
                folder: "/tmp/re\u{2066}po", branch: "main\u{FEFF}", lastActivity: 1)
        ]
        let router = rig.core.router(for: demo, isOn: { true })
        let row = WireValue.object([
            "branch": .string("main"), "folder": .string("/tmp/repo"), "name": .string("Fix it"),
            "state": .string("idle"),
        ])
        #expect(await rig.call(router, "sessions.list") == .value(.array([row])))
    }

    // MARK: Slack calls

    // Each Slack call answers from the reader in its own shape: the chosen channels Slack still
    // has, by name, which Settings then names too; a channel's newest messages with when Bifrost
    // read them; a thread's parent and replies; and a user's name. Each read writes its
    // Permissive line, and the hub hears the channel whose messages the read changed.
    @Test func slackCallsAnswerFromTheReader() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let channel = SlackFixtures.channel
        let ts = SlackFixtures.ts
        bed.web.answer(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
        bed.web.answer(
            .conversationsHistory,
            SlackFixtures.page([
                SlackFixtures.message(3, replies: 2), SlackFixtures.message(2),
                SlackFixtures.message(1),
            ]))
        bed.web.answer(
            .conversationsReplies,
            SlackFixtures.page([
                SlackFixtures.message(3, replies: 2), SlackFixtures.message(4, thread: ts(3)),
                SlackFixtures.message(5, thread: ts(3)),
            ]))
        bed.web.answer(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))

        let general = SlackChannel(id: channel, name: "general")
        #expect(await bed.call("slack.channels") == .value(.array([general.wire])))
        #expect(bed.core.channelName(channel) == "general")
        let history = await bed.call("slack.history", ["channel": .string(channel)])
        #expect(stamps(history) == [ts(3), ts(2), ts(1)])
        guard case .value(.object(let page)) = history else {
            Issue.record("slack.history didn't give a page.")
            return
        }
        #expect(page["fetchedAt"] == .number(1_800_000_000_000))
        #expect(page["pending"] == .bool(false))
        #expect(await waitUntil { bed.updates.values.contains([channel]) })
        #expect(bed.connections.values.isEmpty)
        let thread = await bed.call(
            "slack.thread", ["channel": .string(channel), "ts": .string(ts(3))])
        #expect(stamps(thread) == [ts(3), ts(4), ts(5)])
        #expect(
            await bed.call("slack.user", ["id": .string(SlackFixtures.author)])
                == .value(
                    .object(["id": .string(SlackFixtures.author), "name": .string("user-a")])))
        #expect(
            bed.permissive == [
                "demo: listed its Slack channels.", "demo: read Slack channel \(channel).",
                "demo: read a Slack thread in \(channel).",
                "demo: looked up Slack users.",
            ])
        await bed.stop()
    }

    // Whatever a module reads, the Event log names the module, what it read and where, and never
    // holds a message's text, a channel's name or a user's.
    @Test func aLogLineHoldsNoMessageText() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let channel = SlackFixtures.channel
        let texts = ["Lunch at the usual place?", "Yes, see you there.", "Running late"]
        bed.web.answer(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "team-chat")))
        bed.web.answer(
            .conversationsHistory,
            SlackFixtures.page([
                SlackFixtures.message(3, text: texts[0], replies: 1),
                SlackFixtures.message(2, text: texts[2]),
            ]))
        bed.web.answer(
            .conversationsReplies,
            SlackFixtures.page([
                SlackFixtures.message(3, text: texts[0], replies: 1),
                SlackFixtures.message(4, text: texts[1], thread: SlackFixtures.ts(3)),
            ]))
        bed.web.answer(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-b"))
        _ = await bed.call("slack.channels")
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        _ = await bed.call(
            "slack.thread", ["channel": .string(channel), "ts": .string(SlackFixtures.ts(3))])
        #expect(
            await bed.call("slack.user", ["id": .string(SlackFixtures.author)]) != .value(.null))
        #expect(bed.permissive.count == 4)
        for line in bed.lines.values {
            for text in texts + ["team-chat", "user-b"] {
                #expect(!line.contains(text), "\(line)")
            }
        }
        await bed.stop()
    }

    // A channel the user didn't choose is refused before the reader is asked, so Slack hears
    // nothing about it and the reader keeps nothing for it.
    @Test func aChannelThatWasntChosenIsRefused() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let other = SlackFixtures.otherChannel
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let refused = CallRefusal.channelNotChosen.outcome
        #expect(await bed.call("slack.history", ["channel": .string(other)]) == refused)
        #expect(
            await bed.call(
                "slack.thread", ["channel": .string(other), "ts": .string(SlackFixtures.ts(1))])
                == refused)
        #expect(bed.web.calls.isEmpty)
        #expect(await bed.reader.cachedCount(other) == 0)
        #expect(bed.permissive.isEmpty)
        await bed.stop()
    }

    // A channel the user unticks is refused from the next call on, though the reader still holds
    // its messages.
    @Test func untickingAChannelRefusesTheNextCall() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let first = await bed.call("slack.history", ["channel": .string(other)])
        #expect(stamps(first) == [SlackFixtures.ts(1)])
        bed.core.setChannels([channel], module: "demo")
        #expect(
            await bed.call("slack.history", ["channel": .string(other)])
                == CallRefusal.channelNotChosen.outcome)
        #expect(bed.web.calls(.conversationsHistory).count == 1)
        await bed.stop()
    }

    // Slack not connected is slack-not-connected, and the reader isn't asked: in a build with no
    // Slack, once Slack has signed Bifrost out, and from the moment a Disconnect starts, while
    // the account still says it's connected. A sign-out and a Disconnect each tell the hub every
    // channel any module reads, and so does the next connect, after which reads work again.
    @Test func aDisconnectedSlackRefusesWithItsCode() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let channel = SlackFixtures.channel
        let history: [String: WireValue] = ["channel": .string(channel)]
        let user: [String: WireValue] = ["id": .string(SlackFixtures.author)]
        let notConnected = CallRefusal.slackNotConnected.outcome
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        await rig.core.waitForOpen()
        rig.core.setChannels([channel], module: "demo")
        #expect(await rig.allow(demo))
        let noSlack = rig.core.router(for: demo, isOn: { true })
        #expect(await rig.call(noSlack, "slack.channels") == notConnected)
        #expect(await rig.call(noSlack, "slack.history", history) == notConnected)

        // The keychain has no sign-in for this workspace, so the reader's first token signs
        // Slack out.
        let signedOut = try await SlackBed(rig, named: "signed-out", accountTokens: true)
        #expect(await signedOut.call("slack.history", history) == notConnected)
        #expect(await waitUntil { isSignedOut(signedOut.account) })
        #expect(signedOut.updates.values == [[channel]])
        #expect(signedOut.connections.values == [[channel]])
        #expect(await signedOut.call("slack.user", user) == notConnected)
        #expect(signedOut.web.calls.isEmpty)
        await signedOut.stop()

        let bed = try await SlackBed(rig, named: "going")
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        await bed.account.onDisconnect()
        #expect(bed.core.isSlackConnected == false)
        #expect(await bed.call("slack.history", history) == notConnected)
        #expect(bed.web.calls.isEmpty)
        bed.account.onConnect()
        #expect(bed.updates.values == [[channel], [channel]])
        #expect(bed.connections.values == [[channel], [channel]])
        #expect(stamps(await bed.call("slack.history", history)) == [SlackFixtures.ts(1)])
        await bed.stop()
    }

    // M1: channel names that haven't come within the reader's 30 s wait are Bifrost waiting its
    // turn, not Slack failing, so slack.channels says too-fast rather than call-failed, which the
    // framework takes as the end of the read until Refresh. The lookup goes on, so the next ask
    // has the name.
    @Test func channelNamesStillComingSayTooFast() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let channel = SlackFixtures.channel
        bed.web.answer(
            .conversationsInfo, .rateLimited(.seconds(40)),
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
        let call = Task { await bed.call("slack.channels") }
        #expect(await waitUntil { bed.web.calls(.conversationsInfo).count == 1 })
        rig.clock.advance(by: .seconds(30))
        #expect(await ended(call) == CallRefusal.tooFast.outcome)
        rig.clock.advance(by: .seconds(10))
        #expect(await waitUntil { bed.web.calls(.conversationsInfo).count == 2 })
        let general = SlackChannel(id: channel, name: "general")
        #expect(await bed.call("slack.channels") == .value(.array([general.wire])))
        #expect(bed.web.calls(.conversationsInfo).count == 2)
        await bed.stop()
    }

    // Slack's own failure reaches the module as call-failed with the usual message, and the
    // method and Slack's code go to the Event log only. Nothing was read, so there's no
    // Permissive line.
    @Test func aSlackFailureIsCallFailedWithTheDetailInTheLogOnly() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        bed.web.answer(.conversationsHistory, SlackFixtures.failure("channel_not_found"))
        let outcome = await bed.call("slack.history", ["channel": .string(SlackFixtures.channel)])
        #expect(outcome == CallRefusal.callFailed.outcome)
        let line = "Slack: conversations.history failed (channel_not_found)."
        #expect(bed.lines.values.contains(line))
        #expect(bed.permissive.isEmpty)
        await bed.stop()
    }

    // R3: 50 messages of 4,000 units of text that takes three bytes a unit would be far over
    // the host's line cap, so the page keeps the newest that fit, and the module gets a page
    // rather than call-too-large. One more message wouldn't have fitted.
    @Test func aLongPageIsCutToFitTheLine() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig, budget: .ownApp)
        let text = String(repeating: "\u{20AC}", count: SlackMessage.textUnits)
        let messages = (0..<50).map { SlackFixtures.message(60 - $0, text: text) }
        bed.web.answer(.conversationsHistory, SlackFixtures.page(messages))
        let answer = await bed.call(
            "slack.history", ["channel": .string(SlackFixtures.channel), "limit": .number(50)])
        let kept = stamps(answer)
        #expect(!kept.isEmpty && kept.count < 50)
        #expect(kept.first == SlackFixtures.ts(60))
        let line = HostMessage.result(id: Int(Int32.max), outcome: answer)
        #expect(try line.encoded().count <= HostLimits.lineBytes)
        let one = SlackMessage(
            ts: SlackFixtures.ts(1), user: SlackFixtures.author, text: text, threadTs: nil,
            replies: 0, edited: false)
        let size = try JSONFile.encode(one.wire, form: .compact).count
        guard case .value(let value) = answer else { return }
        #expect(try JSONFile.encode(value, form: .compact).count + size + 1 > SlackPage.answerBytes)
        await bed.stop()
    }

    // R4: a module that looks up 1,000 users it has never read about gets null for each, Slack
    // hears nothing, and the Event log gets one line.
    @Test func aThousandUserLookupsLogOneLine() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        for index in 0..<1_000 {
            // The call cap lets 100 through a second.
            if index > 0, index % 100 == 0 { rig.clock.advance(by: .seconds(1)) }
            let id = String(format: "U%09d", index)
            #expect(await bed.call("slack.user", ["id": .string(id)]) == .value(.null))
        }
        #expect(bed.web.calls(.usersInfo).isEmpty)
        #expect(bed.permissive == ["demo: looked up Slack users."])
        await bed.stop()
    }

    // R8: a module whose run has ended stops the reader working for it. Its read that waits for
    // Slack's budget is dropped, so nothing reaches Slack once the budget allows it.
    @Test func aStoppedModuleLeavesNothingQueued() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let first = await bed.call("slack.history", ["channel": .string(channel)])
        #expect(stamps(first) == [SlackFixtures.ts(1)])
        let waiting = await bed.call("slack.history", ["channel": .string(other)])
        guard case .value(.object(let page)) = waiting else {
            Issue.record("The second read didn't give a page.")
            return
        }
        #expect(page["pending"] == .bool(true))
        bed.core.moduleStopped("demo")
        await bed.core.waitForReader()
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(bed.reader))
        #expect(bed.web.calls(.conversationsHistory).count == 1)
        await bed.stop()
    }

    // Turning slack-read off stops the reader working for the module, as a run ending does. Its
    // read that waits for Slack's budget is dropped, so nothing reaches Slack once the budget
    // allows it.
    @Test func slackReadTurnedOffLeavesNothingQueued() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        let waiting = await bed.call("slack.history", ["channel": .string(other)])
        guard case .value(.object(let page)) = waiting else {
            Issue.record("The second read didn't give a page.")
            return
        }
        #expect(page["pending"] == .bool(true))
        bed.core.setPermission(.slackRead, on: false, module: "demo")
        await bed.core.waitForReader()
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(bed.reader))
        #expect(bed.web.calls(.conversationsHistory).count == 1)
        await bed.stop()
    }

    // A read that loses its channel or slack-read while the reader works for it is refused when
    // the reader answers, with no Permissive line: an untick gives channel-not-chosen and the
    // switch turned off gives not-allowed, for each call that reads Slack.
    @Test func aReadThatLosesItsAccessMeanwhileIsRefused() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let ts = SlackFixtures.ts
        let history: [String: WireValue] = ["channel": .string(channel)]
        let thread: [String: WireValue] = ["channel": .string(channel), "ts": .string(ts(3))]
        let user: [String: WireValue] = ["id": .string(SlackFixtures.author)]
        let cases: [(SlackMethod, String, [String: WireValue], Bool, CallRefusal)] = [
            (.conversationsHistory, "slack.history", history, true, .channelNotChosen),
            (.conversationsHistory, "slack.history", history, false, .notAllowed),
            (.conversationsReplies, "slack.thread", thread, true, .channelNotChosen),
            (.conversationsInfo, "slack.channels", [:], false, .notAllowed),
            (.usersInfo, "slack.user", user, false, .notAllowed),
        ]
        for (index, (method, name, args, untick, refusal)) in cases.enumerated() {
            // One channel when the switch goes off, so the channel list needs one lookup.
            let chosen = untick ? [channel, other] : [channel]
            let bed = try await SlackBed(rig, named: "held-\(index)", chosen: chosen)
            let parent = SlackFixtures.message(3, replies: 1)
            bed.web.always(.conversationsHistory, SlackFixtures.page([parent]))
            bed.web.always(
                .conversationsReplies,
                SlackFixtures.page([parent, SlackFixtures.message(4, thread: ts(3))]))
            bed.web.always(
                .conversationsInfo,
                SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
            bed.web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
            // A thread or a user needs the channel read first, so the reader holds the parent
            // and its author.
            if method == .conversationsReplies || method == .usersInfo {
                _ = await bed.call("slack.history", history)
            }
            let lines = bed.permissive.count
            let gate = TestGate()
            defer { gate.openAll() }
            bed.web.hold(method, at: gate)
            let reading = Task { await bed.call(name, args) }
            #expect(await gate.waitUntilHolding(1), "\(name)")
            if untick {
                bed.core.setChannels([other], module: "demo")
            } else {
                bed.core.setPermission(.slackRead, on: false, module: "demo")
            }
            gate.openAll()
            #expect(await ended(reading) == refusal.outcome, "\(name)")
            #expect(bed.permissive.count == lines, "\(name)")
            await bed.stop()
        }
    }

    // A read inside the reader when its channel is unticked and ticked again is dropped there,
    // and the module gets channel-not-chosen rather than slack-not-connected while Slack's
    // connected, so it asks again once it hears about the channel. One the reader drops as the
    // run stops is module-off.
    @Test func aReadDroppedInsideTheReaderSaysWhy() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let history: [String: WireValue] = ["channel": .string(channel)]
        for stops in [false, true] {
            let bed = try await SlackBed(rig, named: "dropped-\(stops)", chosen: [channel, other])
            bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
            let gate = TestGate()
            defer { gate.openAll() }
            bed.tokens.holdBudget(at: gate)
            let reading = Task { await bed.call("slack.history", history) }
            #expect(await gate.waitUntilHolding(1))
            if stops {
                bed.core.moduleStopped("demo")
            } else {
                bed.core.setChannels([other], module: "demo")
                bed.core.setChannels([channel, other], module: "demo")
            }
            await bed.core.waitForReader()
            gate.openAll()
            let refusal: CallRefusal = stops ? .moduleOff : .channelNotChosen
            #expect(await ended(reading) == refusal.outcome)
            #expect(stamps(await bed.call("slack.history", history)) == [SlackFixtures.ts(1)])
            await bed.stop()
        }
    }

    // R4(b): a module that loses a channel can't look up the people it only saw there, even
    // though the reader still knows their names.
    @Test func aChannelLeftTakesItsPeopleWithIt() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        bed.web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        let user: [String: WireValue] = ["id": .string(SlackFixtures.author)]
        let userA = WireValue.object([
            "id": .string(SlackFixtures.author), "name": .string("user-a"),
        ])
        #expect(await bed.call("slack.user", user) == .value(userA))
        bed.core.setChannels([other], module: "demo")
        #expect(await bed.call("slack.user", user) == .value(.null))
        #expect(bed.web.calls(.usersInfo).count == 1)
        await bed.stop()
    }

    // A Slack call waits for what's been handed to the reader before it, so a run's stop that's
    // slow to arrive can't overtake the next run's first read and drop it: the read waits until
    // the stop has landed, and its fetch then stays queued and runs once the budget allows.
    @Test func aReadAfterAStopWaitsForIt() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        // This read spends the minute's history budget.
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        let checks = Count()
        let router = bed.core.router(
            for: bed.demo,
            isOn: {
                checks.value += 1
                return true
            })
        let gate = TestGate()
        defer { gate.openAll() }
        bed.core.toReader { _ in await gate.pass() }
        bed.core.moduleStopped("demo")
        #expect(await gate.waitUntilHolding(1))
        let reading = Task {
            await router.answer(name: "slack.history", args: .object(["channel": .string(other)]))
        }
        let end = TaskEnd(reading)
        // The router's two checks that the module's on come just before the service starts, and
        // the read can't end while the stop ahead of it is held.
        #expect(await waitUntil { checks.value >= 2 })
        #expect(!end.ended)
        gate.open()
        guard case .value(.object(let page)) = await ended(reading) else {
            Issue.record("The read after the stop didn't give a page.")
            return
        }
        #expect(page["pending"] == .bool(true))
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(bed.reader))
        #expect(bed.web.calls(.conversationsHistory).count == 2)
        await bed.stop()
    }

    // MARK: Links

    // A web link to a host the user allowed opens straight away, a plain name only itself and a
    // wildcard what's under it, with its Event log line once the browser has it, and nothing goes
    // on the desk.
    @Test func anAllowedHostOpensStraightAway() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com", "*.example.org"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let links = try ["https://example.com/a", "https://docs.example.org/b"].map {
            try #require(LinkRule.web($0))
        }
        for link in links {
            #expect(rig.core.canOpenLink(.web(link), module: demo))
            rig.core.openLink(.web(link), module: demo)
        }
        #expect(await waitUntil { rig.links.opened.values.count == 2 })
        #expect(rig.links.opened.values == links)
        #expect(rig.core.desk.current == nil)
        #expect(
            await waitUntil {
                linkLines(rig.lines).sorted() == [
                    "demo: opened a link to docs.example.org.",
                    "demo: opened a link to example.com.",
                ]
            })
    }

    // Any other host puts the confirm on the desk with the whole link and nothing opens until the
    // user's Open link, which opens exactly that link. So does a module whose open-links names no
    // host, and a wildcard's own domain.
    @Test func anyOtherHostAsks() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["*.example.org"])
        let bare = rig.module("bare", asks: [.openLinks])
        rig.list(demo, bare)
        #expect(await rig.allow(demo))
        #expect(await rig.allow(bare))
        var opened: [URL] = []
        for (module, text) in [(demo, "https://example.org/a?b=c"), (bare, "https://example.com/")]
        {
            let link = try #require(LinkRule.web(text))
            rig.core.openLink(.web(link), module: module)
            let want = LinkAsk(
                module: module.id, moduleName: "Demo", source: module.source, url: link)
            #expect(rig.core.desk.current?.kind == .link(want))
            #expect(rig.links.opened.values == opened)
            rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
            opened.append(link)
            #expect(await waitUntil { rig.links.opened.values == opened })
            #expect(rig.core.desk.current == nil)
        }
    }

    // Cancel, or a close of the panel, opens nothing.
    @Test func cancelOpensNothing() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let link = try #require(LinkRule.web("https://example.com/"))
        rig.core.openLink(.web(link), module: demo)
        rig.core.desk.answerLink(false, item: try #require(rig.core.desk.current?.id))
        rig.core.openLink(.web(link), module: demo)
        #expect(rig.core.desk.current != nil)
        rig.core.desk.panelClosed()
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(!rig.links.seen.values.contains("openInBrowser"))
    }

    // A module without open-links, or with it turned off, has its web links off: a press puts
    // nothing on the desk, opens nothing and writes no line, and turning it off takes a confirm
    // that's showing off the desk (R11).
    @Test func withoutOpenLinksAWebLinkIsOff() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let quiet = rig.module("quiet", asks: [.notify])
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(quiet, demo)
        #expect(await rig.allow(quiet))
        #expect(await rig.allow(demo))
        let allowed = try #require(LinkRule.web("https://example.com/"))
        let other = try #require(LinkRule.web("https://other.example/"))
        #expect(!rig.core.canOpenLink(.web(other), module: quiet))
        rig.core.openLink(.web(other), module: quiet)
        #expect(rig.core.desk.current == nil)

        rig.core.openLink(.web(other), module: demo)
        #expect(rig.core.desk.current != nil)
        rig.core.setPermission(.openLinks, on: false, module: "demo")
        #expect(rig.core.desk.current == nil)
        #expect(!rig.core.canOpenLink(.web(allowed), module: demo))
        rig.core.openLink(.web(allowed), module: demo)
        rig.core.openLink(.web(other), module: demo)
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(linkLines(rig.lines) == ["demo: asked to open a link to other.example."])
    }

    // A Reload whose manifest no longer asks for open-links takes the module's waiting link
    // confirm off the desk, so an Open link pressed on it afterwards opens nothing.
    @Test func allowDropsAWaitingLinkConfirm() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks])
        rig.list(demo)
        #expect(await rig.allow(demo))
        rig.core.openLink(.web(try #require(LinkRule.web("https://example.com/"))), module: demo)
        let confirm = try #require(rig.core.desk.current)
        let other = Task {
            await rig.core.desk.ask(
                ApprovalRequest(
                    module: "other", name: "Other", source: "/tmp/other", tier: .standard,
                    permissions: [PermissionRequest(permission: .notify, reason: "To say.")],
                    new: [.notify], kind: .load))
        }
        #expect(await waitUntil { rig.core.desk.held == 2 })
        let narrower = rig.module("demo", asks: [.notify])
        rig.list(narrower)
        rig.core.allow(narrower)
        #expect(rig.core.desk.current?.id != confirm.id)
        #expect(rig.core.desk.held == 1)
        rig.core.desk.answerLink(true, item: confirm.id)
        rig.core.desk.answer(false, item: try #require(rig.core.desk.current?.id))
        #expect(await ended(other) == false)
        await rig.core.waitForBrowser()
        #expect(rig.links.opened.values.isEmpty)
        #expect(!rig.core.record("demo").grants.allowed.contains(.openLinks))
    }

    // A link holding a token of a known form or one of Bifrost's own secrets is refused, even to
    // an allowed host: Heimdall's notice says so when the desk is free, and the Event log names
    // the host only.
    @Test func aLinkHoldingATokenIsRefused() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let own = "bifrost-own-secret-4815"
        rig.links.secretList.set([own])
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        for text in ["https://example.com/?t=\(token)", "https://example.com/?k=\(own)"] {
            rig.core.openLink(.web(try #require(LinkRule.web(text))), module: demo)
            #expect(rig.core.desk.current?.kind == .linkRefused(moduleName: "Demo"))
            rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        }
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(
            linkLines(rig.lines) == [
                "demo: a link to example.com wasn't opened, as it held what looks like a secret."
            ])
        #expect(rig.lines.values.allSatisfy { !$0.contains(token) && !$0.contains(own) })
    }

    // R12: Open link runs the rule again with the secrets as they are now, and needs the module
    // still listed with open-links, so a secret that came in while the confirm showed is refused
    // and a module removed meanwhile opens nothing.
    @Test func openLinkChecksAgain() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let link = try #require(LinkRule.web("https://example.com/?k=bifrost-new-secret-1"))
        rig.core.openLink(.web(link), module: demo)
        rig.links.secretList.set(["bifrost-new-secret-1"])
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        #expect(rig.core.desk.current?.kind == .linkRefused(moduleName: "Demo"))
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))

        rig.links.secretList.set([])
        rig.core.openLink(.web(link), module: demo)
        rig.core.listed = { _ in nil }
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
    }

    // A press while the desk shows anything else asks nothing, opens nothing and writes no line,
    // as a DiscussButton's press does, while a link to an allowed host still opens.
    @Test func aPressWhileTheDeskIsBusyAsksNothing() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let other = ApprovalRequest(
            module: "other", name: "Other", source: "/tmp/other", tier: .standard,
            permissions: [PermissionRequest(permission: .notify, reason: "To say.")],
            new: [.notify], kind: .load)
        let waiting = Task { await rig.core.desk.ask(other) }
        #expect(await waitUntil { rig.core.desk.current != nil })
        let busy = try #require(rig.core.desk.current)
        rig.core.openLink(.web(try #require(LinkRule.web("https://other.example/"))), module: demo)
        #expect(rig.core.desk.current == busy)
        #expect(rig.core.desk.held == 1)
        let allowed = try #require(LinkRule.web("https://example.com/"))
        rig.core.openLink(.web(allowed), module: demo)
        #expect(await waitUntil { rig.links.opened.values == [allowed] })
        #expect(await waitUntil { linkLines(rig.lines) == ["demo: opened a link to example.com."] })
        rig.core.desk.answer(false, item: busy.id)
        #expect(await ended(waiting) == false)
    }

    // A link to a Slack message opens straight away, built by Heimdall from the workspace's own
    // address, with the thread for a reply, and writes its line naming the channel.
    @Test func aSlackLinkIsBuiltByHeimdall() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let (channel, ts) = (SlackFixtures.channel, SlackFixtures.ts)
        let message = SourceLinkTarget.slack(channel: channel, ts: ts(5), thread: nil)
        let reply = SourceLinkTarget.slack(channel: channel, ts: ts(6), thread: ts(5))
        #expect(bed.core.canOpenLink(message, module: bed.demo))
        bed.core.openLink(message, module: bed.demo)
        bed.core.openLink(reply, module: bed.demo)
        #expect(await waitUntil { rig.links.opened.values.count == 2 })
        let stamp = { (n: Int) in ts(n).filter { $0 != "." } }
        #expect(
            rig.links.opened.values.map(\.absoluteString) == [
                "\(SlackFixtures.teamURL)archives/\(channel)/p\(stamp(5))",
                "\(SlackFixtures.teamURL)archives/\(channel)/p\(stamp(6))"
                    + "?thread_ts=\(ts(5))&cid=\(channel)",
            ])
        #expect(bed.core.desk.current == nil)
        let line = "demo: opened a Slack message in \(channel)."
        #expect(await waitUntil { bed.lines.values.contains(line) })
        await bed.stop()
    }

    // A Slack message in a channel the user didn't choose for the module does nothing.
    @Test func aSlackLinkForAChannelNotChosenDoesNothing() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let link = SourceLinkTarget.slack(
            channel: SlackFixtures.otherChannel, ts: SlackFixtures.ts(5), thread: nil)
        #expect(!bed.core.canOpenLink(link, module: bed.demo))
        bed.core.openLink(link, module: bed.demo)
        await bed.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(bed.core.desk.current == nil)
        await bed.stop()
    }

    // With slack-read off, or from the start of a Disconnect, a Slack message does nothing, and
    // once both are back it opens again.
    @Test func aSlackLinkWithSlackReadOffDoesNothing() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let link = SourceLinkTarget.slack(
            channel: SlackFixtures.channel, ts: SlackFixtures.ts(5), thread: nil)
        bed.core.setPermission(.slackRead, on: false, module: "demo")
        #expect(!bed.core.canOpenLink(link, module: bed.demo))
        bed.core.openLink(link, module: bed.demo)
        let turnOn = bed.core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { bed.core.desk.current != nil })
        bed.core.desk.answer(true, item: try #require(bed.core.desk.current?.id))
        await turnOn.value
        #expect(bed.core.canOpenLink(link, module: bed.demo))

        await bed.account.onDisconnect()
        #expect(!bed.core.canOpenLink(link, module: bed.demo))
        bed.core.openLink(link, module: bed.demo)
        await bed.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        bed.account.onConnect()
        bed.core.openLink(link, module: bed.demo)
        #expect(await waitUntil { rig.links.opened.values.count == 1 })
        await bed.stop()
    }

    // Each open, ask and refusal writes its Event log line, once a minute at most for the same
    // module, part and host, and an open that the browser turns down writes none. The test waits
    // for each open to come back from the fake browser, so the turned-down one has had its
    // chance to write a line before the check, and the open after it, a minute on, shows the
    // minute's limit isn't what kept it out.
    @Test func eachOpenAskAndRefusalIsLogged() async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let open = try #require(LinkRule.web("https://example.com/a"))
        let ask = try #require(LinkRule.web("https://other.example/b"))
        let refused = try #require(LinkRule.web("https://example.com/?t=\(token)"))
        for _ in 0..<2 {
            rig.core.openLink(.web(open), module: demo)
            rig.core.openLink(.web(ask), module: demo)
            rig.core.desk.answerLink(false, item: try #require(rig.core.desk.current?.id))
            rig.core.openLink(.web(refused), module: demo)
            rig.core.desk.answerLink(false, item: try #require(rig.core.desk.current?.id))
        }
        await rig.core.waitForBrowser()
        #expect(rig.links.opened.values.count == 2)
        // The ask and the refusal write theirs in the press's turn, and the open once the
        // browser has it.
        let lines = [
            "demo: asked to open a link to other.example.",
            "demo: a link to example.com wasn't opened, as it held what looks like a secret.",
            "demo: opened a link to example.com.",
        ]
        #expect(linkLines(rig.lines) == lines)
        rig.clock.advance(by: .seconds(61))
        rig.links.browserOpens = false
        rig.core.openLink(.web(open), module: demo)
        await rig.core.waitForBrowser()
        #expect(rig.links.opened.values.count == 3)
        #expect(linkLines(rig.lines) == lines)
        rig.links.browserOpens = true
        rig.core.openLink(.web(open), module: demo)
        await rig.core.waitForBrowser()
        #expect(linkLines(rig.lines) == lines + ["demo: opened a link to example.com."])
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
        #expect(await rig.call(demoRouter, "llm.job", job) == hi)
        #expect(await rig.call(otherRouter, "llm.job", job) == hi)
        #expect(rig.core.jobsInAll() == (used: 2, cap: 2))
        let policy = rig.core.policy(demo)
        #expect(policy.usedToday == 1 && policy.cap == 50)
        #expect(policy.usedTodayInAll == 2 && policy.capInAll == 2)
        let refused = CallRefusal.bifrostJobCapReached.outcome
        #expect(await rig.call(demoRouter, "llm.job", job) == refused)
        #expect(await rig.call(otherRouter, "llm.job", job) == refused)
        #expect(rig.core.record("demo").jobsToday == 1)
        #expect(rig.core.record("other").jobsToday == 1)
        rig.core.setDailyCapInAll(3)
        #expect(await rig.call(otherRouter, "llm.job", job) == hi)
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
        #expect(await rig.call(router, "llm.job", job) == hi)
        await rig.core.forget("demo")
        #expect(rig.core.record("demo") == ModuleRecord())
        #expect(rig.core.jobsInAll() == (used: 1, cap: 1))

        #expect(await rig.allow(demo))
        let again = rig.core.router(for: demo, isOn: { true })
        #expect(rig.core.policy(demo).usedToday == 0)
        #expect(await rig.call(again, "llm.job", job) == CallRefusal.bifrostJobCapReached.outcome)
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
        #expect(rig.core.jobsInAll().cap == 200)
        for cap in [0, -1, 1_001, Int.max] {
            rig.core.setDailyCapInAll(cap)
            #expect(rig.core.jobsInAll().cap == 200, "\(cap)")
        }
        rig.core.setDailyCapInAll(1_000)
        #expect(rig.core.jobsInAll().cap == 1_000)
        rig.core.setDailyCapInAll(1)
        rig.core.setDailyCapInAll(1_001)
        #expect(rig.core.jobsInAll().cap == 1)
        rig.core.setDailyCapInAll(nil)
        #expect(rig.core.jobsInAll().cap == 200)
        await rig.core.waitForWrites()

        let next = rig.anotherCore()
        defer { next.stopAll() }
        // The store opens in a task, so it can't be open yet in this turn.
        next.setDailyCapInAll(7)
        next.setDailyCapInAll(0)
        await next.waitForOpen()
        #expect(next.jobsInAll().cap == 7)
        await next.waitForWrites()
        let file = HeimdallStore.file(in: CoreRig.support(of: rig.folder))
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        #expect((object as? [String: Any])?["dailyCapInAll"] as? Int == 7)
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

        let next = rig.anotherCore()
        defer { next.stopAll() }
        await next.waitForOpen()
        #expect(next.jobsInAll() == (used: 0, cap: 3))
        let demo = rig.module("demo", asks: [.jobs, .jobsAuto])
        let router = next.router(for: demo, isOn: { true })
        let answer = await rig.call(router, "llm.job", ["prompt": .string("Sum up")])
        #expect(answer == .value(.object(["text": .string("hi")])))
        #expect(next.jobsInAll() == (used: 1, cap: 3))
        await next.waitForWrites()
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let inAll = (object as? [String: Any])?["jobsInAll"] as? [String: Any]
        #expect(inAll?["day"] as? String == JobsService.today())
        #expect(inAll?["count"] as? Int == 1)
    }
}
