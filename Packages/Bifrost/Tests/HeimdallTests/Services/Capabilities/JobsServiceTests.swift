import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// jobs' own service over a CLI that never starts: a command runner of the test's own stands in
// for it under the real JobRun, so each run's folder under the job root is real, and the run
// waits until the test answers it or its job is cancelled. Each call goes through jobs' generated
// serve with the module as the router hands it over, whose switches a test can turn off while the
// call waits, and each module's policy is the test's own, as the core's reads its record.

// Stands in for the CLI under JobRun. Each run waits until the test answers it, or its task is
// cancelled, which ends it as the real runner ends a cancelled command.
private final class FakeCLI: CommandRunner, Sendable {
    private struct Held {
        let id: Int
        let reply: CheckedContinuation<ExecResult, Never>
    }

    private struct State {
        var started: [String] = []
        var held: [Held] = []
        var cancelled: Set<Int> = []
        var nextID = 0
    }

    private let state = Mutex(State())

    // The folder of every run that's started, in order.
    var started: [String] { state.withLock { $0.started } }
    // The runs still waiting for an answer.
    var running: Int { state.withLock { $0.held.count } }

    func run(_ command: Command) async -> ExecResult {
        // A job asks for the version before its run, which isn't a run of its own.
        if command.arguments == ["--version"] {
            return ExecResult(.exited(0), stdout: "2.1.318 (Claude Code)")
        }
        let id = state.withLock { s in
            s.nextID += 1
            return s.nextID
        }
        let folder = command.directory ?? ""
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                let early = state.withLock { s in
                    s.started.append(folder)
                    if s.cancelled.contains(id) { return true }
                    s.held.append(Held(id: id, reply: reply))
                    return false
                }
                if early { reply.resume(returning: ExecResult(.cancelled)) }
            }
        } onCancel: {
            let held = state.withLock { s -> Held? in
                guard let index = s.held.firstIndex(where: { $0.id == id }) else {
                    s.cancelled.insert(id)
                    return nil
                }
                return s.held.remove(at: index)
            }
            held?.reply.resume(returning: ExecResult(.cancelled))
        }
    }

    // Answers the oldest run still waiting with what the CLI prints for this text.
    func answer(_ text: String) {
        let held = state.withLock { s -> Held? in s.held.isEmpty ? nil : s.held.removeFirst() }
        if held == nil { Issue.record("No run is waiting.") }
        let result = WireValue.object([
            "type": .string("result"), "is_error": .bool(false), "result": .string(text),
        ])
        let stdout = (try? JSONFile.encode(result, form: .compact)).map {
            String(decoding: $0, as: UTF8.self)
        }
        held?.reply.resume(
            returning: ExecResult(.exited(0), stdout: "\(SealedEvents.start)\n\(stdout ?? "")"))
    }
}

// Each module's policy, which the queue reads, and the modules each count was for.
@MainActor
private final class Policies {
    var policies: [String: JobPolicy] = [:]
    var counted: [String] = []
    private(set) var reads = 0

    func policy(_ module: String) -> JobPolicy? {
        reads += 1
        return policies[module]
    }

    func count(_ module: String) {
        counted.append(module)
        policies[module]?.usedToday += 1
    }

    // The module holds llm-jobs, and with auto llm-jobs-auto, so its jobs start without a
    // Refresh.
    func allow(_ module: String, auto: Bool = true) {
        policies[module] = JobPolicy(
            allowed: true, auto: auto, model: .standard, cap: 50, usedToday: 0)
    }
}

// The run's switch and the module's llm-jobs switch in Settings.
@MainActor
private final class Switches {
    var isOn = true
    var granted = true
}

// The module as the router hands it over: on while the run's switch is, and holding llm-jobs
// while that's on too, as the core's policy reads the grant.
@MainActor
private func module(_ id: String, _ switches: Switches = Switches()) -> CallingModule {
    let manifest = ModuleManifest(
        id: id, name: "Demo", framework: 1, panels: [ModulePanel(id: "main", title: "Demo")],
        permissions: [PermissionRequest(permission: .jobs, reason: "To sum up notes.")])
    let entry = ModuleEntry(
        manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
    return CallingModule(
        entry: entry, isOn: { switches.isOn },
        allows: { switches.isOn && switches.granted && $0 == .jobs })
}

@MainActor
private struct JobsRig {
    let folder: TemporaryFolder
    let root: URL
    let cli = FakeCLI()
    let policies = Policies()
    let records = Recorder<LogRecord>()
    let service: JobsService

    // hasClaude is false for a Mac with no Claude Code on it. With a search, Bifrost only knows
    // about it once the search is let through.
    init(hasClaude: Bool = true, search: TestGate? = nil) throws {
        folder = try TemporaryFolder()
        root = folder.url.appending(path: "jobs", directoryHint: .isDirectory)
        var links = HeimdallLinks.none
        let runner = ClaudeRunner(path: "/bin/false", baseEnvironment: [:], runner: cli)
        let looked = Mutex(search == nil)
        links.claude = { hasClaude && looked.withLock { $0 } ? runner : nil }
        links.claudeSearch = {
            await search?.pass()
            looked.withLock { $0 = true }
        }
        links.records = LogWriter(
            record: { [records] in records.record($0) }, worked: { _ in })
        let policies = policies
        policies.allow("demo")
        policies.allow("other")
        policies.allow("quiet", auto: false)
        service = JobsService(
            limits: .standard, clock: ManualClock(), root: root, links: links,
            policy: { policies.policy($0) }, count: { policies.count($0) }, log: { _ in })
    }

    func remove() {
        service.stopAll()
        folder.remove()
    }

    // Asks for a job in a task of its own, as a module's call does, through the generated serve.
    func ask(_ module: CallingModule, json: Bool = false)
        -> Task<Result<WireValue, CallRefusal>, Never>
    {
        let service = service
        return Task { @MainActor in
            await JobsCall.job(prompt: "Sum up my notes.", input: "", json: json)
                .serve(with: service, for: module)
        }
    }

    // The module's folder under the job root, as JobRun names it.
    func jobFolder(_ id: String) -> String {
        root.appending(path: id, directoryHint: .notDirectory).path(percentEncoded: false)
    }
}

private func text(_ text: String) -> Result<WireValue, CallRefusal> {
    .success(.object(["text": .string(text)]))
}

@MainActor
@Suite("Jobs service", .testTimeLimit, .waitsForCleanup)
struct JobsServiceTests {
    // A text job gives the CLI's text and a JSON job its one value, as the module gets them.
    @Test func aJobsAnswerComesBackAsTheModuleGetsIt() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let words = rig.ask(module("demo"))
        #expect(await waitUntil { rig.cli.running == 1 })
        rig.cli.answer("Three notes need a reply.")
        await expectEqual(ended(words), text("Three notes need a reply."))
        let value = rig.ask(module("demo"), json: true)
        #expect(await waitUntil { rig.cli.running == 1 })
        rig.cli.answer(#"{"count": 3}"#)
        await expectEqual(ended(value), .success(.object(["json": .object(["count": .number(3)])])))
        expectEqual(rig.policies.counted, ["demo", "demo"])
        expectEqual(rig.cli.started, [rig.jobFolder("demo"), rig.jobFolder("demo")])
    }

    // With no Claude Code nothing runs and nothing counts, and the Event log says why once for
    // each module, however often it asks.
    @Test func aJobWithNoClaudeCodeSaysSoAndDoesntCount() async throws {
        let rig = try JobsRig(hasClaude: false)
        defer { rig.remove() }
        for id in ["demo", "demo", "other"] {
            await expectEqual(ended(rig.ask(module(id))), .failure(.jobFailed), "\(id)")
        }
        #expect(rig.policies.counted.isEmpty && rig.cli.started.isEmpty)
        expectEqual(rig.records.values.map(\.task.about), [.module("demo"), .module("other")])
        #expect(rig.records.values.allSatisfy { $0.fault == .outside && $0.why != nil })
    }

    // The modules start before Bifrost has looked for Claude Code, so a job that's asked for by
    // then waits. It only fails when there's none, and one that's turned off meanwhile isn't
    // started.
    @Test func aJobAskedForAsBifrostOpensWaitsForTheSearch() async throws {
        for hasClaude in [true, false] {
            let search = TestGate()
            let rig = try JobsRig(hasClaude: hasClaude, search: search)
            defer { rig.remove() }
            let job = rig.ask(module("demo"))
            await search.waitUntilHolding(1)
            #expect(rig.records.values.isEmpty && rig.policies.counted.isEmpty)
            search.open()
            if hasClaude {
                #expect(await waitUntil { rig.cli.running == 1 })
                rig.cli.answer("Three notes need a reply.")
                await expectEqual(ended(job), text("Three notes need a reply."))
                #expect(rig.records.values.isEmpty)
            } else {
                await expectEqual(ended(job), .failure(.jobFailed))
                expectEqual(rig.records.values.map(\.task.about), [.module("demo")])
            }
        }
        let (search, switches) = (TestGate(), Switches())
        let rig = try JobsRig(search: search)
        defer { rig.remove() }
        let job = rig.ask(module("demo", switches))
        await search.waitUntilHolding(1)
        switches.granted = false
        search.open()
        await expectEqual(ended(job), .failure(.notAllowed))
        #expect(rig.cli.started.isEmpty)
    }

    // llm-jobs turned off cancels the module's running job and ends the one waiting for a
    // Refresh, while another module's job and any other switch go on as they were.
    @Test func turningLLMJobsOffCancelsTheModulesJobs() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let running = rig.ask(module("quiet"))
        #expect(await waitUntil { rig.service.waiting("quiet") == 1 })
        rig.service.refresh("quiet")
        #expect(await waitUntil { rig.cli.running == 1 })
        let waiting = rig.ask(module("quiet"))
        #expect(await waitUntil { rig.service.waiting("quiet") == 1 })
        let other = rig.ask(module("other"))
        #expect(await waitUntil { rig.cli.running == 2 })

        rig.service.revoked(.jobsAuto, module: "quiet")
        rig.service.revoked(.notify, module: "quiet")
        #expect(rig.cli.running == 2 && rig.service.waiting("quiet") == 1)
        rig.service.revoked(.jobs, module: "quiet")
        await expectEqual(ended(running), .failure(.jobCancelled))
        await expectEqual(ended(waiting), .failure(.jobCancelled))
        #expect(rig.cli.running == 1 && rig.service.waiting("quiet") == 0)
        rig.cli.answer("Done.")
        await expectEqual(ended(other), text("Done."))
        expectEqual(rig.cli.started, [rig.jobFolder("quiet"), rig.jobFolder("other")])
    }

    // A run's end cancels the module's jobs, and a second end, as a Remove of a running module
    // sends, does nothing more. The module's next run queues its jobs as usual.
    @Test func aRunsEndCancelsItsJobs() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let job = rig.ask(module("demo"))
        #expect(await waitUntil { rig.cli.running == 1 })
        rig.service.runEnded(module: "other")
        expectEqual(rig.cli.running, 1)
        rig.service.runEnded(module: "demo")
        rig.service.runEnded(module: "demo")
        await expectEqual(ended(job), .failure(.jobCancelled))
        expectEqual(rig.cli.running, 0)

        let next = rig.ask(module("demo"))
        #expect(await waitUntil { rig.cli.running == 1 })
        rig.cli.answer("Done.")
        await expectEqual(ended(next), text("Done."))
    }

    // A job folder that can't be deleted gets a record, at a Remove and at the start.
    @Test func aFolderThatStaysIsReported() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let folder = rig.root.appending(path: "demo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("left".utf8).write(to: folder.appending(path: "left.txt"))
        func setMode(_ mode: Int) throws {
            try FileManager.default.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: rig.jobFolder("demo"))
        }
        try setMode(0o500)
        defer { try? setMode(0o700) }
        await rig.service.forget(module: "demo")
        expectEqual(rig.records.values.map(\.task.about), [.module("demo")])
        await rig.service.emptyRoot()
        expectEqual(rig.records.values.map(\.task.about), [.module("demo"), nil])
        #expect(rig.records.values.allSatisfy { $0.detail != nil })
        #expect(fileExists(rig.jobFolder("demo")))

        try setMode(0o700)
        await rig.service.forget(module: "demo")
        #expect(!fileExists(rig.jobFolder("demo")) && rig.records.values.count == 2)
    }

    // A Remove's forget waits for the module's runs to end before it takes its folder away, as a
    // run empties its folder again as it ends, and leaves every other module's folder alone.
    @Test func forgetWaitsForRunsThenEmptiesTheFolder() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let other = rig.jobFolder("other")
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: URL(filePath: "\(other)/notes.txt"))
        let job = rig.ask(module("demo"))
        #expect(await waitUntil { rig.cli.running == 1 })
        #expect(fileExists(rig.jobFolder("demo")))

        let forgotten = TestSignal()
        let service = rig.service
        let forget = Task { @MainActor in
            await service.forget(module: "demo")
            forgotten.send()
        }
        #expect(await !forgotten.value(within: .milliseconds(200)))
        #expect(fileExists(rig.jobFolder("demo")))
        rig.cli.answer("Done.")
        await expectEqual(ended(job), text("Done."))
        await ended(forget)
        #expect(!fileExists(rig.jobFolder("demo")))
        #expect(fileExists("\(other)/notes.txt"))
    }

    // An id Load wouldn't take never names a folder, so its forget removes nothing: not the job
    // root, not the folder above it, and not another module's folder or file its path reaches,
    // whatever case the disk ignores.
    @Test func aForgetOfABadIDRemovesNothing() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let other = rig.jobFolder("other")
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: URL(filePath: "\(other)/notes.txt"))
        let beside = rig.folder.appending("beside.txt")
        try Data("kept".utf8).write(to: URL(filePath: beside))
        for id in ["..", ".", "", "a/b", "other/..", "other/notes.txt", "Other"] {
            await rig.service.forget(module: id)
            #expect(fileExists("\(other)/notes.txt"), "\(id)")
        }
        #expect(fileExists(beside))
    }

    // The quit ends every job, running or waiting, and refuses any later one without starting
    // the CLI.
    @Test func stopAllEndsEverything() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let jobs = [rig.ask(module("demo")), rig.ask(module("other"))]
        #expect(await waitUntil { rig.cli.running == 2 })
        let waiting = rig.ask(module("quiet"))
        #expect(await waitUntil { rig.service.waiting("quiet") == 1 })

        rig.service.stopAll()
        for job in jobs + [waiting] { await expectEqual(ended(job), .failure(.jobCancelled)) }
        await expectEqual(ended(rig.ask(module("demo"))), .failure(.jobCancelled))
        rig.service.refresh("quiet")
        expectEqual(rig.cli.started.count, 2)
        expectEqual(rig.cli.running, 0)
    }

    // Calls that wait their turn on the main actor while the user turns llm-jobs off or the
    // module goes off are refused with not-allowed, as they always have been, and never reach
    // the queue, so nothing starts or counts.
    @Test func aSwitchTurnedOffWhileTheCallWaitedDoesNothing() async throws {
        let rig = try JobsRig()
        defer { rig.remove() }
        let (revoked, stopped) = (Switches(), Switches())
        let calls = [rig.ask(module("demo", revoked)), rig.ask(module("other", stopped))]
        revoked.granted = false
        stopped.isOn = false

        for call in calls { await expectEqual(ended(call), .failure(.notAllowed)) }
        expectEqual(rig.policies.reads, 0)
        #expect(rig.policies.counted.isEmpty)
        #expect(rig.cli.started.isEmpty)
        #expect(rig.service.waiting("demo") == 0 && rig.service.waiting("other") == 0)
    }

    // A sample run answers each kind of job from the file on its own, with a null JSON answer as
    // an answer, and no-sample-data for the kind the file has none of.
    @Test func samplesAnswerEachKindOfJobOnItsOwn() async {
        let words = JobsSamples(text: "Done.", json: nil)
        let demo = module("demo")
        let ask = { (samples: JobsSamples, json: Bool) in
            await JobsCall.job(prompt: "Sum it up.", input: "", json: json)
                .serve(with: samples, for: demo)
        }
        await expectEqual(ask(words, false), text("Done."))
        await expectEqual(ask(words, true), .failure(.noSampleData))
        let value = JobsSamples(text: nil, json: .null)
        await expectEqual(ask(value, true), .success(.object(["json": .null])))
        await expectEqual(ask(value, false), .failure(.noSampleData))
    }

    // MARK: Through the core

    // The model the user picked wins over the manifest's suggestion, and the job counts against
    // today's cap.
    @Test(.tags(.realProcess)) func aJobUsesTheRecordedModel() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module(
            "demo", asks: [.jobs, .jobsAuto], suggests: JobSuggestion(model: .sonnet))
        #expect(await rig.allow(demo))
        rig.core.setModel(.haiku, module: "demo")
        let router = rig.core.router(for: demo, isOn: { true })
        let answer = await rig.call(router, "llm.job", ["prompt": .string("Sum up")])
        expectEqual(answer, .value(.object(["text": .string("hi")])))
        let arguments = rig.claude.arguments
        let model = try #require(arguments.firstIndex(of: "--model"))
        expectEqual(arguments.dropFirst(model + 1).first, "haiku")
        expectEqual(rig.core.record("demo").jobsToday, 1)
        expectEqual(rig.core.policy(demo).usedToday, 1)
    }

    // llm-jobs switched off ends a job that waits for Refresh at once.
    @Test(.tags(.realProcess)) func turningJobsOffEndsTheWaitingJobs() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.jobs])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        let job = Task {
            await router.answer(name: "llm.job", args: .object(["prompt": .string("Sum up")]))
        }
        #expect(await waitUntil { rig.core.jobsService.waiting("demo") == 1 })
        rig.core.setPermission(.jobs, on: false, module: "demo")
        await expectEqual(ended(job), CallRefusal.jobCancelled.outcome)
        expectEqual(rig.core.jobsService.waiting("demo"), 0)
    }

    // llm-jobs-auto turned back on frees a job that was waiting for Refresh.
    @Test(.tags(.realProcess)) func turningAutoBackOnFreesTheWaitingJobs() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.jobs, .jobsAuto])
        #expect(await rig.allow(demo))
        let router = rig.core.router(for: demo, isOn: { true })
        rig.core.setPermission(.jobsAuto, on: false, module: "demo")
        let job = Task {
            await router.answer(name: "llm.job", args: .object(["prompt": .string("Sum up")]))
        }
        #expect(await waitUntil { rig.core.jobsService.waiting("demo") == 1 })
        let switched = rig.core.setPermission(.jobsAuto, on: true, module: "demo")
        #expect(await waitUntil { rig.core.desk.current != nil })
        #expect(rig.answer(true))
        await ended(switched)
        #expect(await waitUntil { rig.core.jobsService.waiting("demo") == 0 })
        await expectEqual(ended(job), .value(.object(["text": .string("hi")])))
    }

    // A run empties its job folder again at its end, so forget waits for the module's jobs to
    // end before it takes the folder away.
    @Test(.tags(.realProcess)) func forgetEndsTheJobBeforeItsFolderGoes() async throws {
        try TestSandbox.require()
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
        await expectEqual(ended(job), CallRefusal.jobCancelled.outcome)
        // Once the run has ended too, nothing has brought the folder back.
        let folder = CoreRig.jobsRoot(of: rig.folder).appending(path: "demo")
        #expect(!fileExists(folder.path(percentEncoded: false)))
        #expect(await waitUntil { hostGone(cli) })
    }
}
