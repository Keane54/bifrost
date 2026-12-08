import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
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
            secrets: {
                seen.record("secrets")
                return []
            },
            openHeimdall: { seen.record("openHeimdall") },
            closeHeimdall: { seen.record("closeHeimdall") })
    }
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
        core = HeimdallCore(
            supportFolder: Self.support(of: folder), jobsRoot: Self.jobsRoot(of: folder),
            links: links.links, clock: clock, log: { _ in })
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

    func module(
        _ id: String, name: String = "Demo", asks: [ModulePermission] = [],
        suggests: JobSuggestion? = nil
    ) -> ModuleEntry {
        let manifest = ModuleManifest(
            id: id, name: name, framework: 1, panels: [ModulePanel(id: "main", title: name)],
            permissions: asks.map { PermissionRequest(permission: $0, reason: "To try it.") },
            suggests: suggests)
        return DevModule(manifest: manifest, folder: folder.appending(id), sha256: "").entry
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

    func call(_ router: any CallRouter, _ name: String, _ args: [String: WireValue] = [:]) async
        -> CallOutcome
    {
        await router.answer(name: name, args: .object(args))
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
        #expect(ApprovalView.rows(approval).first?.terms == "Up to 500 jobs a day, with Opus.")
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
        let terms = ApprovalView.rows(approval).first?.terms
        #expect(terms == "Up to 400 jobs a day, with the default model.")
        #expect(rig.answer(true))
        await ended(switched)
        #expect(core.policy(raised).cap == 400)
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
}
