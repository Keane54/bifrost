import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The runtime on the fake host in the test sandbox. A ManualClock keeps the hello wait and the
// watchdog still until a test moves it, and every wait for a run is bounded with ended().

private let manifest = ModuleManifest(
    id: "test-module", name: "Test", framework: 1,
    panels: [ModulePanel(id: "main", title: "Main")])

private func moduleCode(_ bytes: Data) -> ModuleCode {
    ModuleCode(bytes: bytes, sha256: ModuleCode.sha256(of: bytes))
}

// A batch that draws the main panel with one Text that says "hi", and the ops it comes out as.
private let panelBatch =
    #"{"ops":[["create",1,"Panel",{"id":"main"}],["create",2,"Text",{}],["text",3,"hi"],"#
    + #"["append",2,3],["append",1,2],["append",0,1]],"type":"batch"}"#
private let panelOps: [ScreenOp] = [
    .create(1, .panel, ["id": .string("main")]), .create(2, .text, [:]), .text(3, "hi"),
    .place(parent: 2, child: 3, before: nil), .place(parent: 1, child: 2, before: nil),
    .place(parent: 0, child: 1, before: nil),
]

private func callLine(_ id: Int) -> String {
    #"{"args":{},"id":\#(id),"name":"storage.get","type":"call"}"#
}

// A router that never answers. It waits until the run ends and cancels it, so the task group can
// still finish.
private struct SilentCalls: CallRouter {
    func answer(name: String, args: WireValue) async -> CallOutcome {
        try? await Task.sleep(for: .seconds(3_600))
        return .value(.null)
    }
}

// A router that records each call and answers only once its gate opens, then says so.
private final class GatedCalls: CallRouter {
    let calls = Recorder<String>()
    let gate = TestSignal()
    let answered = TestSignal()

    func answer(name: String, args: WireValue) async -> CallOutcome {
        calls.record(name)
        _ = await gate.value(within: testWaitLimit)
        answered.send()
        return .value(.string("late"))
    }
}

// A router that records the name of each call and holds them all, however many there are, until the
// test opens the gate.
private final class HeldCalls: CallRouter {
    let calls = Recorder<String>()
    let gate = TestGate()

    func answer(name: String, args: WireValue) async -> CallOutcome {
        calls.record(name)
        await gate.pass()
        return .value(.null)
    }
}

// A router that records the name of each call and answers it with null.
private struct RecordedCalls: CallRouter {
    let calls = Recorder<String>()

    func answer(name: String, args: WireValue) async -> CallOutcome {
        calls.record(name)
        return .value(.null)
    }
}

// A router that answers every call with the same value.
private struct FixedAnswer: CallRouter {
    let value: WireValue

    func answer(name: String, args: WireValue) async -> CallOutcome {
        .value(value)
    }
}

// The module's own storage on a test folder, behind the real router. The first call to ask finds a
// forget that's still running, held at the gate, and every later one finds none, as happens when
// the forget ends between the two. So the first call really waits, and nothing in storage itself
// holds up the calls behind it.
@MainActor
private final class HeldStorage {
    let support: TemporaryFolder
    let gate = TestGate()
    var isOn = true
    private(set) var asked = 0
    private var made: StorageService?

    init() throws { support = try TemporaryFolder() }

    var service: StorageService {
        if let made { return made }
        let service = StorageService(
            supportFolder: support.url, limits: .standard, clock: ManualClock(),
            isForgetting: { [weak self] _ in self?.forgetting() })
        made = service
        return service
    }

    func router() -> HeimdallRouter {
        sampleRouter(storage: service, isOn: { self.isOn })
    }

    func remove() {
        gate.openAll()
        support.remove()
    }

    private func forgetting() -> Task<Void, Never>? {
        asked += 1
        guard asked == 1 else { return nil }
        let gate = gate
        return Task { await gate.pass() }
    }
}

// Storage in memory whose first call waits at the gate, for the real host's tests, which run
// outside the test sandbox and so write no files.
@MainActor
private final class HeldSamples: StorageCalls {
    let gate = TestGate()
    private let samples = StorageSamples(SampleStorage([:], limits: .standard))
    private var asked = 0

    func get(key: String, for module: CallingModule) async -> Result<WireValue, CallRefusal> {
        await firstWaits()
        return await samples.get(key: key, for: module)
    }

    func set(key: String, value: WireValue, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        await firstWaits()
        return await samples.set(key: key, value: value, for: module)
    }

    private func firstWaits() async {
        asked += 1
        if asked == 1 { await gate.pass() }
    }
}

// The real router over the storage given, with a sample for everything else, for a module that
// may show notifications.
@MainActor
private func sampleRouter(
    storage: any StorageCalls, isOn: @escaping @MainActor @Sendable () -> Bool = { true }
) -> HeimdallRouter {
    let asking = ModuleManifest(
        id: manifest.id, name: manifest.name, framework: 1, panels: manifest.panels,
        permissions: [PermissionRequest(permission: .notify, reason: "To try it.")])
    let samples = CapabilityServices.samples(
        data: SampleData(), limits: .standard, clock: ManualClock(), log: { _ in })
    return HeimdallRouter(
        policy: .sample(manifest: asking, data: SampleData(), isOn: isOn),
        services: CapabilityServices(
            storage: storage, notify: samples.notify, bifrostData: samples.bifrostData,
            jobs: samples.jobs, discuss: samples.discuss, slack: samples.slack,
            links: samples.links),
        limits: .standard, clock: ManualClock())
}

private func storageLine(_ id: Int, set value: String) -> String {
    #"{"args":{"key":"draft","value":\#(value)},"id":\#(id),"name":"storage.set","type":"call"}"#
}

private func storageGetLine(_ id: Int) -> String {
    #"{"args":{"key":"draft"},"id":\#(id),"name":"storage.get","type":"call"}"#
}

private func resultLine(_ id: Int, _ value: String = "null") -> String {
    #"{"id":\#(id),"type":"result","value":\#(value)}"#
}

private let helloLine =
    #"{"protocol":3,"selfTest":{"fds":"closed","lookup":"denied","read":"denied","#
    + #""socket":"denied","spawn":"denied","write":"denied"},"type":"hello"}"#

// A host made of the script alone, for a host that goes wrong before its hello.
private func scriptHost(_ script: String, named name: String, in folder: TemporaryFolder)
    throws -> ModuleRuntime
{
    let path = folder.appending(name)
    try script.write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return ModuleRuntime(
        manifest: manifest, code: moduleCode(Data("render()".utf8)), hostPath: path,
        environment: .current, limits: .standard, relay: ScreenRelay(wake: {}),
        clock: ManualClock(), log: { _ in })
}

// One runtime on a fake host in its own folder, with a manual clock and a recorded log.
private struct Rig {
    let folder: TemporaryFolder
    let fake: FakeModuleHost
    let clock = ManualClock()
    let log = Recorder<String>()
    let relay = ScreenRelay(wake: {})
    let runtime: ModuleRuntime

    init(
        protocol version: Int = HostReply.protocolVersion, selfTestPassed: Bool = true,
        sendsHello: Bool = true, answersPings: Bool = true, afterCode: String = "",
        code: ModuleCode = moduleCode(Data("render()".utf8)), limits: ModuleLimits = .standard,
        router: any CallRouter = UnavailableCalls()
    ) throws {
        folder = try TemporaryFolder()
        fake = try FakeModuleHost(
            in: folder, protocol: version, selfTestPassed: selfTestPassed,
            sendsHello: sendsHello, answersPings: answersPings, afterCode: afterCode)
        let log = self.log
        runtime = ModuleRuntime(
            manifest: manifest, code: code, hostPath: fake.path,
            environment: HostEnvironment(locale: "en-GB", timeZone: "Europe/London"),
            limits: limits, relay: relay, router: router, clock: clock,
            log: { log.record($0) }, records: .reasons(log))
    }

    func start() -> Task<RuntimeEnd, Never> {
        Task { [runtime] in await runtime.run() }
    }

    func received(_ line: String) -> Bool {
        (try? fake.received().contains(line)) == true
    }

    // Makes the file the fake's waitForFile(_:) or handOver(first:then:) waits for.
    func make(_ name: String) -> Bool {
        FileManager.default.createFile(atPath: folder.appending(name), contents: Data())
    }
}

// The panels signal's line for the list, and the refresh signal's line.
private func panelsLine(_ ids: [String]) -> String {
    let list = ids.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"name":"panels","type":"signal","value":[\#(list)]}"#
}

private let refreshLine = #"{"name":"refresh","type":"signal","value":null}"#

// An event whose line is exactly the host's cap.
private func eventAtTheCap(_ handler: Int) throws -> ModuleEvent {
    let bare = try HostMessage.event(handler: handler, value: .string(""), seq: nil).encoded()
    let fill = String(repeating: "a", count: HostLimits.lineBytes - bare.count)
    return ModuleEvent(handler: handler, value: .string(fill))
}

// Numbers the lists of aNewerListIsNeverOvertaken as they're set. The number and the set happen
// under one lock, so a higher number is always set later.
private final class ListOrder: Sendable {
    private let count = Mutex(0)

    func setNext(on runtime: ModuleRuntime) {
        count.withLock { count in
            count += 1
            runtime.setPanels(["list-\(count)"])
        }
    }
}

// True when the pid is gone, reaped as well as ended.
private func isGone(_ pid: pid_t) -> Bool {
    let result = kill(pid, 0)
    let code = errno
    return result == -1 && code == ESRCH
}

@MainActor
@Suite("module runtime", .testTimeLimit, .tags(.realProcess))
struct ModuleRuntimeTests {
    init() throws { try TestSandbox.require() }

    // MARK: Starting

    @Test func theFirstBatchReachesTheRelay() async throws {
        let rig = try Rig(afterCode: FakeModuleHost.lines([panelBatch]))
        defer { rig.folder.remove() }
        await expectEqual(rig.runtime.attach().generation, 1)
        let run = rig.start()
        #expect(await waitUntil { rig.relay.hasPending })
        let taken = rig.relay.take()
        expectEqual(taken.map { $0.generation }, [1])
        expectEqual(taken.map { $0.batch }, [CheckedBatch(ops: panelOps)])
        try expectEqual(rig.fake.received().first, FakeModuleHost.codeLine("render()"))
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    @Test func codeThatDoesntMatchItsHashNeverStarts() async throws {
        let rig = try Rig(
            code: ModuleCode(
                bytes: Data("render()".utf8), sha256: ModuleCode.sha256(of: Data("old()".utf8))))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .failedToStart(.codeChanged))
        #expect(!rig.fake.started)
    }

    // Load refuses both before it records a hash, so matching bytes like these weren't recorded
    // by Load.
    @Test func codeThatIsntUTF8OrIsEmptyNeverStarts() async throws {
        for bytes in [Data([0x61, 0xff, 0x62]), Data()] {
            let rig = try Rig(code: moduleCode(bytes))
            defer { rig.folder.remove() }
            await expectEqual(ended(rig.start()), .failedToStart(.codeChanged))
            #expect(!rig.fake.started)
        }
    }

    // A 4 MB module.js of quotes passes its own cap, but escaped it's over the code line's.
    @Test func codeOverItsCapsNeverStarts() async throws {
        let quotes = Data(repeating: UInt8(ascii: "\""), count: 4 * 1_048_576)
        let tooBig = Data(repeating: UInt8(ascii: "a"), count: 4 * 1_048_576 + 1)
        for bytes in [quotes, tooBig] {
            let rig = try Rig(code: moduleCode(bytes))
            defer { rig.folder.remove() }
            await expectEqual(ended(rig.start()), .failedToStart(.codeTooLarge))
            #expect(!rig.fake.started)
        }
    }

    // A host from before signals says protocol 1, and it never gets the code.
    @Test func aHelloOfAnotherProtocolStopsBeforeTheCode() async throws {
        let rig = try Rig(protocol: 1)
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .failedToStart(.protocolMismatch(1)))
        try expectEqual(rig.fake.received(), [])
    }

    @Test func aFailedSelfTestStopsBeforeTheCode() async throws {
        let rig = try Rig(selfTestPassed: false)
        defer { rig.folder.remove() }
        let probes = SelfTestResult(
            fds: .closed, read: .allowed, socket: .denied, spawn: .denied, write: .denied,
            lookup: .denied)
        await expectEqual(ended(rig.start()), .failedToStart(.selfTest(probes)))
        try expectEqual(rig.fake.received(), [])
    }

    @Test func noHelloWithinFiveSecondsFails() async throws {
        let rig = try Rig(sendsHello: false)
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .seconds(5))
        await expectEqual(ended(run), .failedToStart(.noHello))
        try expectEqual(rig.fake.received(), [])
    }

    // Only the sandbox and the engine have exit codes of their own before the hello.
    @Test func aHostThatEndsBeforeItsHelloFailsToStart() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let cases: [(code: Int, failure: StartFailure)] = [(71, .sandbox), (1, .noHello)]
        for (code, failure) in cases {
            let runtime = try scriptHost(
                "#!/bin/sh\nexit \(code)\n", named: "host-\(code)", in: folder)
            await expectEqual(ended(Task { await runtime.run() }), .failedToStart(failure))
        }
    }

    // The first line must be a hello under the line cap, and the host is killed when it isn't.
    @Test func aFirstLineThatIsntAHelloFails() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let scripts = [
            "#!/bin/sh\necho '{\"id\":1,\"type\":\"pong\"}'\nexec /bin/sleep 60\n",
            "#!/usr/bin/perl\n$| = 1; print 'x' x (2 * 1048576); sleep 60;\n",
        ]
        for (index, script) in scripts.enumerated() {
            let runtime = try scriptHost(script, named: "host-\(index)", in: folder)
            await expectEqual(ended(Task { await runtime.run() }), .failedToStart(.badHello))
        }
    }

    @Test func aMissingHostFailsToSpawn() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let runtime = ModuleRuntime(
            manifest: manifest, code: moduleCode(Data("render()".utf8)),
            hostPath: folder.appending("missing"), environment: .current, limits: .standard,
            relay: ScreenRelay(wake: {}), clock: ManualClock(), log: { _ in })
        await expectEqual(ended(Task { await runtime.run() }), .failedToStart(.spawn(ENOENT)))
    }

    // I1, through the real spawn: a descriptor Bifrost left open on exec doesn't reach the host,
    // or its self-test would fail and the module would never run.
    @Test func theHostGetsNoDescriptorOfBifrost() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.lines([FakeModuleHost.logLine("ran")])
                + FakeModuleHost.exit(0))
        defer { rig.folder.remove() }
        let canary = open(rig.folder.appending("canary"), O_CREAT | O_RDWR, 0o600)
        try #require(canary >= 0)
        defer { close(canary) }
        expectEqual(fcntl(canary, F_GETFD) & FD_CLOEXEC, 0)
        await expectEqual(ended(rig.start()), .crashed(.exited(0)))
        #expect(rig.log.values.contains("ran"))
    }

    // MARK: Screen batches

    @Test func aBadBatchPausesAndKillsTheHost() async throws {
        let script = #"{"ops":[["create",1,"Script",{}]],"type":"batch"}"#
        let rig = try Rig(afterCode: FakeModuleHost.lines([script]))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .paused(.unknownBlock("Script")))
        let pid = try #require(try rig.fake.pid())
        #expect(isGone(pid))
    }

    // I3 and T1a: a decode this deep would run the actor's stack dry.
    @Test func aDeeplyNestedLineIsRefusedBeforeDecoding() async throws {
        let deep = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
        let line =
            #"{"ops":[["create",1,"Panel",{"id":"main","x":"# + deep + #"}]],"type":"batch"}"#
        let rig = try Rig(afterCode: FakeModuleHost.lines([line]))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .paused(.nestedTooDeep))
    }

    @Test func aLineOverTheCapPauses() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.raw(
                String(repeating: "x", count: 2 * 1_048_576), newline: false))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .paused(.lineTooLong))
    }

    // A line that isn't JSON at all is refused like a bad batch, while JSON that isn't a reply is
    // a host that broke the protocol.
    @Test func aLineThatIsntAReplyEndsTheRun() async throws {
        let cases: [(String, RuntimeEnd)] = [
            ("not json", .paused(.notJSON)),
            (#"{"type":"surprise"}"#, .protocolFault("bad-reply")),
        ]
        for (line, end) in cases {
            let rig = try Rig(afterCode: FakeModuleHost.lines([line]))
            defer { rig.folder.remove() }
            await expectEqual(ended(rig.start()), end)
        }
    }

    // The clock doesn't move, so the bucket never refills: 20,000 ops go through and the next
    // batch is refused.
    @Test func aFloodIsCutByTheRateCap() async throws {
        let flood =
            #"{"ops":["#
            + Array(repeating: #"["setText",3,"b"]"#, count: 100).joined(separator: ",")
            + #"],"type":"batch"}"#
        let rig = try Rig(
            afterCode: FakeModuleHost.lines([panelBatch] + Array(repeating: flood, count: 300)))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .paused(.tooFast))
    }

    // T1e
    @Test func aTruncatedLastLineIsDropped() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.raw(panelBatch, newline: false) + FakeModuleHost.exit(0))
        defer { rig.folder.remove() }
        _ = await rig.runtime.attach()
        await expectEqual(ended(rig.start()), .crashed(.exited(0)))
        #expect(!rig.relay.hasPending)
    }

    @Test func aDetachedRuntimeKeepsItsShadow() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.lines([panelBatch, FakeModuleHost.logLine("sent")]))
        defer { rig.folder.remove() }
        _ = await rig.runtime.attach()
        await rig.runtime.detach()
        let run = rig.start()
        #expect(await waitUntil { rig.log.values.contains("sent") })
        #expect(!rig.relay.hasPending)
        let attach = await rig.runtime.attach()
        expectEqual(attach.generation, 2)
        expectEqual(attach.snapshot, CheckedBatch(ops: panelOps))
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // MARK: Calls and events

    @Test func aCallGetsTheFixedRefusal() async throws {
        let rig = try Rig(afterCode: FakeModuleHost.lines([callLine(1)]))
        defer { rig.folder.remove() }
        let run = rig.start()
        let refusal =
            #"{"error":{"code":"not-available-yet","message":"This call isn't available in "#
            + #"this version of Bifrost."},"id":1,"type":"result"}"#
        #expect(await waitUntil { rig.received(refusal) })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    @Test func thirtyTwoCallsCanWait() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.lines(
                (1...32).map(callLine) + [FakeModuleHost.logLine("sent")]),
            router: SilentCalls())
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.log.values.contains("sent") })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A host never sends an id that's still waiting, or one outside the protocol's range.
    @Test func aBadCallIDIsAFault() async throws {
        let cases = [[callLine(1), callLine(1)], [callLine(0)], [callLine(2_147_483_648)]]
        for lines in cases {
            let rig = try Rig(afterCode: FakeModuleHost.lines(lines), router: SilentCalls())
            defer { rig.folder.remove() }
            await expectEqual(ended(rig.start()), .protocolFault("bad-call-id"))
        }
    }

    // The host checks a call's name and args with the same caps before it sends the line, so a
    // call that fails them here means the host has gone wrong, and the router never sees it. One
    // right at the caps still gets through, so an honest host never trips this.
    @Test func aCallTheHostWouldNeverSendIsAFault() async throws {
        func line(_ name: String, _ args: String) -> String {
            #"{"args":\#(args),"id":1,"name":"\#(name)","type":"call"}"#
        }
        // Args that take this many bytes once encoded, as one string under "key".
        func args(bytes: Int) -> String {
            #"{"key":""# + String(repeating: "a", count: bytes - 10) + #""}"#
        }
        let cases = [
            line(String(repeating: "n", count: 65), "{}"), line("", "{}"),
            line("storage.get", "[1]"), line("storage.get", #""x""#),
            line("storage.get", args(bytes: 33_000)),
        ]
        for (index, call) in cases.enumerated() {
            let router = RecordedCalls()
            let rig = try Rig(afterCode: FakeModuleHost.lines([call]), router: router)
            defer { rig.folder.remove() }
            await expectEqual(ended(rig.start()), .protocolFault("bad-call"), "case \(index)")
            expectEqual(router.calls.values, [], "case \(index)")
        }
        let router = RecordedCalls()
        let name = String(repeating: "n", count: HostLimits.callNameCharacters)
        let rig = try Rig(
            afterCode: FakeModuleHost.lines([line(name, args(bytes: HostLimits.callArgsBytes))]),
            router: router)
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { router.calls.values == [name] })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    @Test func aSecondHelloIsAFault() async throws {
        let rig = try Rig(afterCode: FakeModuleHost.lines([helloLine]))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .protocolFault("second-hello"))
    }

    // An answer whose line the host would refuse, for its length or its depth, goes out as a
    // call-too-large refusal instead.
    @Test func aResultTheHostWouldRefuseIsRefusedHere() async throws {
        var deep = WireValue.null
        for _ in 0..<HostLimits.nesting { deep = .array([deep]) }
        let refusal =
            #"{"error":{"code":"call-too-large","message":"The answer to this call is too "#
            + #"large to send to the module."},"id":1,"type":"result"}"#
        for value in [WireValue.string(String(repeating: "a", count: 70_000)), deep] {
            let rig = try Rig(
                afterCode: FakeModuleHost.lines([callLine(1)]), router: FixedAnswer(value: value))
            defer { rig.folder.remove() }
            let run = rig.start()
            #expect(await waitUntil { rig.received(refusal) })
            await rig.runtime.stop()
            await expectEqual(ended(run), .stopped)
        }
    }

    // A number that isn't finite has no JSON form, so the module hears that rather than that the
    // answer was too large.
    @Test func anAnswerWithNoJSONFormIsABadAnswer() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.lines([callLine(1)]),
            router: FixedAnswer(value: .number(.nan)))
        defer { rig.folder.remove() }
        let run = rig.start()
        let refusal =
            #"{"error":{"code":"bad-answer","message":"The answer to this call couldn't be "#
            + #"sent to the module."},"id":1,"type":"result"}"#
        #expect(await waitUntil { rig.received(refusal) })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // The run waits for its router, and an answer that comes once the run has ended is dropped,
    // even while a child of the host still reads its stdin.
    @Test func aResultAfterTheEndIsDropped() async throws {
        let router = GatedCalls()
        let rig = try Rig(
            afterCode: FakeModuleHost.handOver(first: [callLine(1)], then: []), router: router)
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { router.calls.values == ["storage.get"] })
        rig.runtime.kill()
        router.gate.send()
        #expect(await router.answered.wait(for: "the answer"))
        #expect(rig.make("go"))
        await expectEqual(ended(run), .stopped)
        expectEqual(rig.fake.late(), [])
    }

    @Test func aHostPastTheCallCapIsStopped() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.lines((1...33).map(callLine)), router: SilentCalls())
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .protocolFault("too-many-calls"))
    }

    // A module's storage calls are handled in the order they came, whatever the first one waits
    // for, so the newest save of a key is the one that stays, and a get sees every set and remove
    // before it. A call to anything else goes past them. The host sends the rest only once the
    // first call waits, so without an order they'd all overtake it.
    @Test func storageCallsAreHandledInTheOrderTheyCame() async throws {
        let storage = try HeldStorage()
        defer { storage.remove() }
        let notify =
            #"{"args":{"title":"Saved"},"id":7,"name":"notify","type":"call"}"#
        let rig = try Rig(
            afterCode: FakeModuleHost.lines([storageLine(1, set: #""ab""#)])
                + FakeModuleHost.waitForFile("go")
                + FakeModuleHost.lines([
                    storageLine(2, set: "null"), storageGetLine(3),
                    storageLine(4, set: #""abc""#), storageGetLine(5), notify,
                ]),
            router: storage.router())
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await storage.gate.waitUntilHolding())
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.received(resultLine(7)) })

        storage.gate.open()
        let results = [
            resultLine(7), resultLine(1), resultLine(2), resultLine(3), resultLine(4),
            resultLine(5, #""abc""#),
        ]
        #expect(await waitUntil { (1...5).allSatisfy { id in
            (try? rig.fake.received())?.contains { $0.hasPrefix(#"{"id":\#(id),"#) } == true
        } })
        try expectEqual(rig.fake.received().filter { $0.contains(#""type":"result""#) }, results)
        let kept = try #require(await storage.service.storage(for: manifest.id, while: { true }))
        await expectEqual(kept.get("draft"), .string("abc"))
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A stop ends the run however many storage calls wait behind a held one, and none of them
    // stores anything, as the module's off by then.
    @Test func aStopDropsTheStorageCallsThatWait() async throws {
        let storage = try HeldStorage()
        defer { storage.remove() }
        let rig = try Rig(
            afterCode: FakeModuleHost.lines(
                (1...5).map { storageLine($0, set: "\($0)") } + [FakeModuleHost.logLine("sent")]),
            router: storage.router())
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await storage.gate.waitUntilHolding())
        #expect(await waitUntil { rig.log.values.contains("sent") })

        storage.isOn = false
        await rig.runtime.stop()
        storage.gate.open()
        await expectEqual(ended(run), .stopped)
        await expectEqual(storage.service.hasData(module: manifest.id), false)
    }

    // Only the first storage call reaches the router until it's answered, and once the run has
    // ended the ones in line never do.
    @Test func aStorageCallInLineNeverOutlivesTheRun() async throws {
        let router = HeldCalls()
        defer { router.gate.openAll() }
        let rig = try Rig(
            afterCode: FakeModuleHost.lines(
                (1...5).map(callLine) + [FakeModuleHost.logLine("sent")]),
            router: router)
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await router.gate.waitUntilHolding())
        #expect(await waitUntil { rig.log.values.contains("sent") })
        await rig.runtime.stop()
        router.gate.openAll()
        await expectEqual(ended(run), .stopped)
        expectEqual(router.calls.values, ["storage.get"])
    }

    @Test func anEventGoesOutWithItsHandlerAndSeq() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let event = ModuleEvent(handler: 3, value: .string("ab"), seq: 2)
        #expect(!rig.runtime.send(event))
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        #expect(rig.runtime.send(event))
        let line = #"{"handler":3,"seq":2,"type":"event","value":"ab"}"#
        #expect(await waitUntil { rig.received(line) })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
        #expect(!rig.runtime.send(event))
    }

    // RF2: a line the host would refuse would end it, so the event is dropped here instead.
    @Test func anEventOverTheHostCapIsDropped() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        let paste = String(repeating: "a", count: 70_000)
        #expect(!rig.runtime.send(ModuleEvent(handler: 3, value: .string(paste))))
        var deep = WireValue.null
        for _ in 0..<HostLimits.nesting { deep = .array([deep]) }
        #expect(!rig.runtime.send(ModuleEvent(handler: 3, value: deep)))
        #expect(rig.runtime.send(ModuleEvent(handler: 4, value: .null)))
        #expect(await waitUntil { rig.received(#"{"handler":4,"type":"event","value":null}"#) })
        #expect(try rig.fake.received().allSatisfy { !$0.contains(#""handler":3"#) })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A signal whose line the host would refuse, for its length or its depth, is dropped here
    // like an event, as the line would end the host.
    @Test func aSignalGoesOutAsItsLine() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        let long = WireValue.string(String(repeating: "a", count: 70_000))
        var deep = WireValue.null
        for _ in 0..<HostLimits.nesting { deep = .array([deep]) }
        #expect(!rig.runtime.signal("refresh", value: long))
        #expect(!rig.runtime.signal("refresh", value: deep))
        #expect(rig.runtime.signal("refresh"))
        let line = #"{"name":"refresh","type":"signal","value":null}"#
        #expect(await waitUntil { rig.received(line) })
        try expectEqual(rig.fake.received().filter { $0.contains(#""type":"signal""#) }, [line])
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
        #expect(!rig.runtime.signal("refresh"))
    }

    // A signal can't go ahead of the code line, so it's refused until the code has gone, here
    // for a host that never says hello.
    @Test func aSignalBeforeTheCodeIsRefused() async throws {
        let rig = try Rig(sendsHello: false)
        defer { rig.folder.remove() }
        #expect(!rig.runtime.signal("refresh"))
        let run = rig.start()
        #expect(await waitUntil { rig.fake.started })
        #expect(!rig.runtime.signal("refresh"))
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .seconds(5))
        await expectEqual(ended(run), .failedToStart(.noHello))
        try expectEqual(rig.fake.received(), [])
    }

    // MARK: Panels and focus

    // A list set before the run goes straight after the code line, ahead of anything else, and a
    // list set while the module runs goes at once.
    @Test func thePanelsSignalFollowsTheCodeLine() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        rig.runtime.setPanels(["main"])
        let run = rig.start()
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        let codeLine = FakeModuleHost.codeLine("render()")
        try expectEqual(rig.fake.received(), [codeLine, panelsLine(["main"])])
        rig.runtime.setPanels([])
        #expect(await waitUntil { rig.received(panelsLine([])) })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A hundred lists from four tasks race the start. Each one is numbered as it's set, so the
    // module must hear them in rising order whichever side of the code line each one lands, and
    // the last it hears is the last one set.
    @Test func aNewerListIsNeverOvertaken() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let (runtime, order) = (rig.runtime, ListOrder())
        let run = rig.start()
        await withDiscardingTaskGroup { group in
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<25 {
                        order.setNext(on: runtime)
                        await Task.yield()
                    }
                }
            }
        }
        let lists = (1...100).map { panelsLine(["list-\($0)"]) }
        #expect(await waitUntil { rig.received(lists[99]) })
        // Lines leave in the order they're offered, so once a later signal arrives every list
        // offered before it has too.
        #expect(runtime.signal("refresh"))
        #expect(await waitUntil { rig.received(refreshLine) })
        let heard = try rig.fake.received().compactMap { lists.firstIndex(of: $0) }
        #expect(!heard.isEmpty)
        #expect(zip(heard, heard.dropFirst()).allSatisfy { $0 < $1 })
        expectEqual(heard.last, 99)
        await runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A host that stops reading fills the outbox, which turns the list away, so the runtime owes
    // it: it goes once there's room, ahead of the next signal or at the watchdog's next tick,
    // even with nothing else to send. The outbox holds two lines, so the list and the signal fit
    // in it together.
    @Test(arguments: [false, true])
    func aListTheOutboxTurnedAwayGoesLater(byTick: Bool) async throws {
        var limits = ModuleLimits.standard
        limits.outboxLines = 2
        let rig = try Rig(afterCode: FakeModuleHost.waitForFile("go"), limits: limits)
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        // Each event's line is the host's cap, so with its line feed it's a byte more than an
        // unread pipe holds (64 KB on macOS): while the host reads nothing, the pump can never
        // finish the first, and the outbox's two places then stay full, three events in all. A
        // send can be refused sooner, while the pump has yet to take the first, or before the
        // runtime takes events at all, a moment after the host has the code line, so the fill
        // waits for all three, and the list set after them is owed for certain.
        let events = try (1...4).map(eventAtTheCap)
        var sent = 0
        #expect(
            await waitUntil {
                while sent < 3, rig.runtime.send(events[sent]) { sent += 1 }
                return sent == 3
            })
        #expect(!rig.runtime.send(events[3]))
        rig.runtime.setPanels(["main"])
        #expect(rig.make("go"))
        #expect(await waitUntil { (try? rig.fake.received().count) == 1 + sent })
        #expect(!rig.received(panelsLine(["main"])))
        if byTick {
            #expect(await rig.clock.waitForSleepers(1))
            rig.clock.advance(by: limits.footprintPoll)
            #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        } else {
            #expect(rig.runtime.signal("refresh"))
            #expect(await waitUntil { rig.received(refreshLine) })
            try expectEqual(rig.fake.received().suffix(2), [panelsLine(["main"]), refreshLine])
        }
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A module that stops reading its answers still has every save it sent stored, as only the
    // router's part of a storage call waits for the one before it. The host fills the outbox by
    // reading nothing, so no answer can go out until it reads again, and then each goes in order.
    @Test func aSaveNeverWaitsForAnAnswerToBeSent() async throws {
        var limits = ModuleLimits.standard
        limits.outboxLines = 1
        let storage = try HeldStorage()
        defer { storage.remove() }
        storage.gate.openAll()
        let rig = try Rig(
            afterCode: FakeModuleHost.waitForFile("go")
                + FakeModuleHost.lines((1...3).map { storageLine($0, set: "\($0)") })
                + FakeModuleHost.waitForFile("read"),
            limits: limits, router: storage.router())
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        let events = try (1...3).map(eventAtTheCap)
        var sent = 0
        #expect(
            await waitUntil {
                while sent < 2, rig.runtime.send(events[sent]) { sent += 1 }
                return sent == 2
            })
        #expect(!rig.runtime.send(events[2]))
        #expect(rig.make("go"))
        #expect(await waitUntil { storage.asked == 3 })
        let kept = try #require(await storage.service.storage(for: manifest.id, while: { true }))
        await expectEqual(kept.get("draft"), .number(3))
        #expect(try rig.fake.received().filter { $0.contains(#""type":"result""#) }.isEmpty)

        #expect(rig.make("read"))
        #expect(await waitUntil { rig.received(resultLine(3)) })
        try expectEqual(
            rig.fake.received().filter { $0.contains(#""type":"result""#) },
            (1...3).map { resultLine($0) })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    @Test func theFocusSignalNamesThePanel() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        #expect(!rig.runtime.focus("main"))
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        #expect(rig.runtime.focus("main"))
        let line = #"{"name":"focus","type":"signal","value":"main"}"#
        #expect(await waitUntil { rig.received(line) })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
        #expect(!rig.runtime.focus("main"))
    }

    // A broken host can send a log line as long as a whole line, and only the host's own cap of
    // it reaches the log, cut between two scalars.
    @Test func aLogLineIsCutAtTheHostCap() async throws {
        let euros = String(repeating: "\u{20AC}", count: 2_000)
        let rig = try Rig(afterCode: FakeModuleHost.lines([FakeModuleHost.logLine(euros)]))
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { !rig.log.values.isEmpty })
        expectEqual(rig.log.values, [String(repeating: "\u{20AC}", count: 1_365)])
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // The clock stands still, so three lines get through and two are dropped. A second later
    // there's room for one more, and the count of the dropped ones goes first.
    @Test func logLinesAreRateLimited() async throws {
        var limits = ModuleLimits.standard
        limits.logBurst = 3
        limits.logPerSecond = 1
        let burst = ["one", "two", "three", "four", "five"].map(FakeModuleHost.logLine)
        let rig = try Rig(
            afterCode: FakeModuleHost.lines(burst + [panelBatch])
                + FakeModuleHost.waitForFile("go")
                + FakeModuleHost.lines([FakeModuleHost.logLine("six")]),
            limits: limits)
        defer { rig.folder.remove() }
        _ = await rig.runtime.attach()
        let run = rig.start()
        #expect(await waitUntil { rig.relay.hasPending })
        expectEqual(rig.log.values, ["one", "two", "three"])
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .seconds(1))
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.log.values.count == 5 })
        let dropped = "Dropped 2 log lines because the module sent them too fast."
        expectEqual(rig.log.values, ["one", "two", "three", dropped, "six"])
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A count goes ahead of a line that gets through, but no sooner than a second after the last
    // count, so a module that logs in a loop can't fill the log with counts. The setText batches
    // only mark where the fake has got to.
    @Test func theDroppedCountIsWrittenAtMostOnceASecond() async throws {
        var limits = ModuleLimits.standard
        limits.logBurst = 1
        limits.logPerSecond = 4
        let mark = #"{"ops":[["setText",3,"x"]],"type":"batch"}"#
        let log = FakeModuleHost.logLine
        let rig = try Rig(
            afterCode: FakeModuleHost.lines([log("a"), log("b"), panelBatch])
                + FakeModuleHost.waitForFile("1") + FakeModuleHost.lines([log("c"), log("d"), mark])
                + FakeModuleHost.waitForFile("2") + FakeModuleHost.lines([log("e"), log("f"), mark])
                + FakeModuleHost.waitForFile("3") + FakeModuleHost.lines([log("g"), mark]),
            limits: limits)
        defer { rig.folder.remove() }
        _ = await rig.runtime.attach()
        let run = rig.start()
        let one = "Dropped 1 log line because the module sent it too fast."
        let two = "Dropped 2 log lines because the module sent them too fast."
        let steps: [(advance: Duration, log: [String])] = [
            (.zero, ["a"]), (.milliseconds(250), ["a", one, "c"]),
            (.milliseconds(250), ["a", one, "c", "e"]),
            (.milliseconds(750), ["a", one, "c", "e", two, "g"]),
        ]
        for (index, step) in steps.enumerated() {
            if index > 0 {
                #expect(await rig.clock.waitForSleepers(1))
                rig.clock.advance(by: step.advance)
                #expect(rig.make("\(index)"))
            }
            #expect(await waitUntil { rig.relay.hasPending })
            _ = rig.relay.take()
            expectEqual(rig.log.values, step.log, "step \(index)")
        }
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    // A count still waiting when the run ends goes to the log then, ahead of the line that says
    // how the run ended and the stderr tail.
    @Test func aRunThatEndsWritesItsDroppedCount() async throws {
        let lines = (1...500).map { FakeModuleHost.logLine("line \($0)") }
        let rig = try Rig(
            afterCode: FakeModuleHost.lines(lines)
                + FakeModuleHost.crash(signal: SIGSEGV, stderr: "boom\n"))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .crashed(.signalled(SIGSEGV)))
        expectEqual(rig.log.values.count, 103)
        let dropped = "Dropped 400 log lines because the module sent them too fast."
        expectEqual(
            rig.log.values.suffix(3),
            [dropped, "Stopped unexpectedly with signal 11.", "Host stderr:\nboom"])
    }

    // MARK: How a run ends

    // A refused batch, a broken protocol and a start that never got going each say why in the
    // log, with the code, so whoever wrote the module can find what went wrong. A name the module
    // sent reaches it cleaned and cut to 64 scalars. Only a stop, the module ending well, says
    // nothing.
    @Test func anEndLogsWhy() async throws {
        let long = "Bad\u{202E}" + String(repeating: "x", count: 300)
        let cut = "Bad" + String(repeating: "x", count: 61)
        let cases: [(String, RuntimeEnd, String)] = [
            (
                #"{"ops":[["create",1,"Script",{}]],"type":"batch"}"#,
                .paused(.unknownBlock("Script")),
                "Paused because Bifrost refused a change it sent: unknown-block Script."
            ),
            (
                #"{"ops":[["create",1,"\#(long)",{}]],"type":"batch"}"#,
                .paused(.unknownBlock(cut)),
                "Paused because Bifrost refused a change it sent: unknown-block \(cut)."
            ),
            (
                #"{"type":"surprise"}"#, .protocolFault("bad-reply"),
                "Stopped because of a protocol error: bad-reply."
            ),
        ]
        for (line, end, logged) in cases {
            let rig = try Rig(afterCode: FakeModuleHost.lines([line]))
            defer { rig.folder.remove() }
            await expectEqual(ended(rig.start()), end)
            expectEqual(rig.log.values, [logged])
        }
        let changed = try Rig(
            code: ModuleCode(
                bytes: Data("render()".utf8), sha256: ModuleCode.sha256(of: Data("old()".utf8))))
        defer { changed.folder.remove() }
        await expectEqual(ended(changed.start()), .failedToStart(.codeChanged))
        expectEqual(changed.log.values, ["Couldn't start: code-changed."])
        let probes = SelfTestResult(
            fds: .closed, read: .allowed, socket: .denied, spawn: .denied, write: .denied,
            lookup: .denied)
        expectEqual(
            RuntimeEnd.failedToStart(.selfTest(probes)).logLine,
            "Couldn't start: self-test fds=closed read=allowed socket=denied spawn=denied "
                + "write=denied lookup=denied.")
        #expect(RuntimeEnd.stopped.logLine == nil)
        for end in [RuntimeEnd.crashed(.exited(1)), .overMemory(1), .hung, .busy] {
            #expect(end.logLine != nil, "\(end)")
        }
    }

    @Test func aCrashEndsWithItsSignal() async throws {
        let rig = try Rig(
            afterCode: FakeModuleHost.crash(signal: SIGSEGV, stderr: "the host fell over\n"))
        defer { rig.folder.remove() }
        await expectEqual(ended(rig.start()), .crashed(.signalled(SIGSEGV)))
        #expect(rig.log.values.contains { $0.contains("the host fell over") })
    }

    @Test func exitCodesMapToTheirEnds() async throws {
        let cases: [(Int32, RuntimeEnd)] = [
            (71, .failedToStart(.sandbox)), (74, .failedToStart(.engine)),
            (73, .protocolFault("bad-line")), (0, .crashed(.exited(0))),
        ]
        for (code, end) in cases {
            let rig = try Rig(afterCode: FakeModuleHost.exit(code))
            defer { rig.folder.remove() }
            await expectEqual(ended(rig.start()), end, "exit \(code)")
        }
    }

    @Test func aHostOverTheMemoryCapIsKilled() async throws {
        var limits = ModuleLimits.standard
        limits.footprintBytes = 48 * 1_048_576
        let rig = try Rig(afterCode: FakeModuleHost.allocate(megabytes: 96), limits: limits)
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.log.values.contains("allocated") })
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .milliseconds(250))
        let end = await ended(run)
        guard case .overMemory(let footprint) = end else {
            Issue.record("The run ended \(end)")
            return
        }
        #expect(footprint > 48 * 1_048_576)
    }

    // The tick reads the host's usage once and keeps it, so the kill's footprint and the kept
    // usage come from the same read, and the usage is still there once the host has gone.
    @Test func theWatchdogStillKillsOverTheCap() async throws {
        var limits = ModuleLimits.standard
        limits.footprintBytes = 48 * 1_048_576
        let rig = try Rig(afterCode: FakeModuleHost.allocate(megabytes: 96), limits: limits)
        defer { rig.folder.remove() }
        #expect(rig.runtime.hostUsage == nil)
        let run = rig.start()
        #expect(await waitUntil { rig.log.values.contains("allocated") })
        #expect(rig.runtime.hostUsage == nil)
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .milliseconds(250))
        let end = await ended(run)
        guard case .overMemory(let footprint) = end else {
            Issue.record("The run ended \(end)")
            return
        }
        let usage = try #require(rig.runtime.hostUsage)
        expectEqual(usage.footprint, footprint)
        #expect(usage.cpuTime > .zero)
        #expect(rig.runtime.pid == nil)
    }

    // The watchdog ticks once a second here, which is on time, so the sixth tick finds the fifth
    // missed pong.
    @Test func aHostThatStopsAnsweringIsKilled() async throws {
        let rig = try Rig(answersPings: false)
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        for _ in 0..<6 {
            #expect(await rig.clock.waitForSleepers(1))
            rig.clock.advance(by: .seconds(1))
        }
        await expectEqual(ended(run), .hung)
    }

    // Real hosts answer every ping, so ten seconds of ticks leave the host running. Each step
    // waits until the fake has the ping, by when its pong is on the way.
    @Test func answeredPingsKeepTheHostRunning() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        for id in 1...10 {
            guard await rig.clock.waitForSleepers(1) else { break }
            rig.clock.advance(by: .seconds(1))
            guard await waitUntil({ rig.received(#"{"id":\#(id),"type":"ping"}"#) }) else { break }
        }
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
    }

    @Test func stopKillsAndReapsTheHost() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        let pid = try #require(rig.runtime.pid)
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
        #expect(rig.runtime.pid == nil)
        #expect(isGone(pid))
    }

    // The hub pauses a module whose panels can't keep up, from outside the run.
    @Test func pauseEndsTheRunPaused() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        let pid = try #require(rig.runtime.pid)
        rig.runtime.pause(.screenBacklog)
        await expectEqual(ended(run), .paused(.screenBacklog))
        #expect(isGone(pid))
        expectEqual(
            rig.log.values, ["Paused because Bifrost refused a change it sent: screen-backlog."])
    }

    // A pause that lands before the run gets to the spawn ends it there, and it's logged the
    // same as one that lands later.
    @Test func aPauseBeforeTheHostStartsIsLogged() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        rig.runtime.pause(.screenBacklog)
        await expectEqual(ended(rig.start()), .paused(.screenBacklog))
        #expect(!rig.fake.started)
        expectEqual(
            rig.log.values, ["Paused because Bifrost refused a change it sent: screen-backlog."])
    }

    // Task 11 stops every module at once from the main actor, with no wait for the actors.
    @Test func killEndsTheRunAsStopped() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        let pid = try #require(rig.runtime.pid)
        rig.runtime.kill()
        await expectEqual(ended(run), .stopped)
        #expect(isGone(pid))
    }

    // A stop ends stdout the same way a crash would, and it mustn't read as one: the host's stderr
    // stays out of the log.
    @Test func aStopLogsNoCrash() async throws {
        let rig = try Rig(
            afterCode: #"print STDERR "a warning from the host\n"; "#
                + FakeModuleHost.lines([FakeModuleHost.logLine("ready")]))
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.log.values.contains("ready") })
        await rig.runtime.stop()
        await expectEqual(ended(run), .stopped)
        expectEqual(rig.log.values, ["ready"])
    }

    // The read can be waiting when the run ends, and the line that then wakes it reaches neither
    // the router nor the screen. A child of the host keeps stdout open, so it can still send
    // lines after the kill.
    @Test func aLineAfterTheEndIsDropped() async throws {
        let router = GatedCalls()
        router.gate.send()
        let rig = try Rig(
            afterCode: FakeModuleHost.handOver(
                first: [FakeModuleHost.logLine("handed over")], then: [callLine(1), panelBatch]),
            router: router)
        defer { rig.folder.remove() }
        _ = await rig.runtime.attach()
        let run = rig.start()
        #expect(await waitUntil { rig.log.values.contains("handed over") })
        rig.runtime.kill()
        #expect(rig.make("go"))
        await expectEqual(ended(run), .stopped)
        expectEqual(router.calls.values, [])
        #expect(!rig.relay.hasPending)
    }

    @Test func aCancelledRunEndsStopped() async throws {
        let rig = try Rig()
        defer { rig.folder.remove() }
        let run = rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        let pid = try #require(rig.runtime.pid)
        run.cancel()
        await expectEqual(ended(run), .stopped)
        #expect(isGone(pid))
        expectEqual(rig.log.values, [])
    }
}

// A module whose first line says what __bifrostEnvironment holds: its keys, whether it's frozen
// all the way down, and the inventory, or null when there's none.
private let environmentProbe = Data(
    """
    const frozen = (value) => typeof value !== 'object' || value === null ||
      (Object.isFrozen(value) && Object.values(value).every(frozen));
    const environment = globalThis.__bifrostEnvironment;
    console.log('environment ' + JSON.stringify({
      keys: Object.keys(environment), frozen: frozen(environment),
      inventory: environment.inventory === undefined ? null : environment.inventory,
    }));
    """.utf8)

// A module whose first line says how dates, numbers and a sort come out when the module gives no
// locale, or a list with none in it, beside the same calls given the locale __bifrostEnvironment
// holds, or null for a locale JavaScript turns down.
private let localeProbe = Data(
    """
    const day = new Date(Date.UTC(2026, 11, 21, 15, 5));
    const seen = (locale) => {
      try {
        return {
          date: day.toLocaleDateString(locale), time: day.toLocaleTimeString(locale),
          whole: day.toLocaleString(locale), number: (1234567.891).toLocaleString(locale),
          percent: (0.256).toLocaleString(locale, { style: 'percent', minimumFractionDigits: 1 }),
          big: 1234567n.toLocaleString(locale),
          list: [1234.5, day].toLocaleString(locale),
          typed: new Float64Array([1234.5]).toLocaleString(locale),
          month: new Intl.DateTimeFormat(locale, { month: 'long' }).format(day),
          sorted: [...'z\u{E4}Za\u{E9}eo'].sort((a, b) => a.localeCompare(b, locale)).join(''),
          upper: 'i'.toLocaleUpperCase(locale), lower: 'I'.toLocaleLowerCase(locale),
        };
      } catch {
        return null;
      }
    };
    const { locale } = __bifrostEnvironment;
    const [plain, given] = [seen(undefined), seen(locale)];
    const intl = Intl.DateTimeFormat().resolvedOptions().locale;
    const [empty, holes] = [seen([]), seen([,])];
    console.log('locale ' + JSON.stringify({ locale, plain, given, intl, empty, holes }));
    """.utf8)

// A module that tries every function it can reach with a locale JavaScript turns down, and logs the
// ones that read it, each with the argument it was in.
private let localeWalk = Data(
    """
    const bad = 'not a tag!';
    const receivers = [undefined, new Date(0), 1, 1n, [1], new Uint8Array([1]), 'a'];
    const reads = (f, at) => receivers.some((receiver) => [Reflect.apply, Reflect.construct].some(
      (run) => [undefined, { type: 'region' }].some((options) => {
        const args = at === 0 ? [bad, options] : ['b', bad, options];
        try {
          if (run === Reflect.apply) run(f, receiver, args);
          else run(f, args);
        } catch (error) {
          return error instanceof RangeError && error.message.includes('invalid language tag');
        }
        return false;
      })));
    const own = /^(set|clear)Timeout$|^queueMicrotask$|^console$|^__bifrost/;
    const seen = new Set();
    const found = [];
    const walk = (value, path) => {
      if (Object(value) !== value || seen.has(value)) return;
      seen.add(value);
      if (typeof value === 'function') {
        const at = [0, 1].find((index) => reads(value, index));
        if (at !== undefined) found.push(`${path.join('.')} ${at}`);
      }
      for (const key of Reflect.ownKeys(value)) {
        if (path.length === 0 && own.test(String(key))) continue;
        const property = Object.getOwnPropertyDescriptor(value, key);
        for (const next of [property.value, property.get, property.set]) {
          walk(next, [...path, String(key)]);
        }
      }
    };
    walk(Object.getPrototypeOf(Uint8Array), ['TypedArray']);
    walk(globalThis, []);
    console.log('walk ' + JSON.stringify({ found: found.sort() }));
    """.utf8)

// A module that describes the built-ins that take a locale in all the ways a module could look at
// them, apart from the locale they use.
private let builtInShapes = Data(
    """
    const attempt = (run) => {
      try {
        return String(run());
      } catch (error) {
        return error.constructor.name;
      }
    };
    const shape = (owner, name) => {
      const { value, ...flags } = Object.getOwnPropertyDescriptor(owner, name);
      return {
        flags, name: value.name, length: value.length, type: typeof value,
        keys: Reflect.ownKeys(value).map(String).sort(),
        parent: Object.getPrototypeOf(value) === Function.prototype,
        made: attempt(() => typeof new value()),
        called: attempt(() => typeof value()),
        wrong: attempt(() => value.call({ toString: () => 'x' }, 'en')),
        german: attempt(() => value.call(name === 'localeCompare' ? 'a' : 1234.5, 'de')),
      };
    };
    const shapes = {};
    const typed = Object.getPrototypeOf(Uint8Array.prototype);
    for (const [owner, names] of Object.entries({
      Date: ['toLocaleString', 'toLocaleDateString', 'toLocaleTimeString'],
      Number: ['toLocaleString'], BigInt: ['toLocaleString'], Array: ['toLocaleString'],
      String: ['localeCompare', 'toLocaleLowerCase', 'toLocaleUpperCase'],
    })) for (const name of names) {
      shapes[`${owner}.${name}`] = shape(globalThis[owner].prototype, name);
    }
    shapes.typed = shape(typed, 'toLocaleString');
    const options = { DisplayNames: { type: 'region' } };
    for (const name of Object.getOwnPropertyNames(Intl)) {
      const Made = Intl[name];
      if (typeof Made.supportedLocalesOf !== 'function') continue;
      const Sub = class extends Made { extra() { return 'extra'; } };
      const [made, sub] = [new Made('de', options[name]), new Sub('de', options[name])];
      const { value, ...flags } = Object.getOwnPropertyDescriptor(Made.prototype, 'constructor');
      shapes[name] = {
        ...shape(Intl, name), constructorFlags: flags, constructorIsIt: value === Made,
        instance: made instanceof Made, madeBy: made.constructor === Made,
        prototype: Object.getPrototypeOf(made) === Made.prototype,
        sub: [sub instanceof Sub, sub instanceof Made, sub.extra(), sub.constructor === Sub],
        german: [made, sub].map((each) => each.resolvedOptions().locale),
        supported: [Made.supportedLocalesOf(), Sub.supportedLocalesOf(['de', 'zz'])],
        tag: Object.prototype.toString.call(made),
      };
    }
    shapes.nothing = attempt(() => String.prototype.localeCompare.call(null, 'a'));
    shapes.symbol = attempt(() => 'a'.localeCompare(Symbol('b')));
    shapes.missing = 'undefined'.localeCompare();
    shapes.boxed = Object(1).toLocaleString('en');
    shapes.zero = (-0).toLocaleString('en');
    shapes.lists = [['de'], ['zz', 'de'], new Intl.Locale('de'), [''], [undefined], null, '']
      .map((list) => attempt(() => [
        (1234.5).toLocaleString(list), 'a'.localeCompare('b', list),
        new Intl.DateTimeFormat(list).resolvedOptions().locale,
      ].join(' ')));
    shapes.canonical = [Intl.getCanonicalLocales(), attempt(() => new Intl.Locale())];
    for (const [name, value] of Object.entries(shapes)) {
      console.log(`shape ${name} ${JSON.stringify(value)}`);
    }
    console.log('shaped');
    """.utf8)

// A module with one text field and a button. It logs each event with its seq, and answers an edit
// by giving the field the text in capitals with the seq it came with as valueSeq.
private let fieldEcho = Data(
    """
    globalThis.__bifrostOnEvent = (handler, value, seq) => {
      if (handler === 1) {
        __bifrostSend([['update', 2, { value: value.toUpperCase(), valueSeq: seq ?? null }]]);
      }
      console.log(`${handler} ${JSON.stringify(value)} ${seq}`);
    };
    __bifrostSend([
      ['create', 1, 'Panel', { id: 'main' }],
      ['create', 2, 'TextField', { label: 'Name', value: '', onChange: { $fn: 1 } }],
      ['create', 3, 'Button', { label: 'Clear', onPress: { $fn: 2 } }],
      ['append', 1, 2], ['append', 1, 3], ['append', 0, 1],
    ]);
    console.log('drawn');
    """.utf8)

// A module that makes 33 calls at once, logs each one that's refused as it happens, and says how
// many went each way once they've all settled.
private let callFlood = Data(
    """
    let refused = 0;
    const calls = Array.from({ length: 33 }, (_, index) =>
      __bifrostCall('sessions.list').catch((error) => {
        refused += 1;
        console.log(`refused ${index + 1} ${error.code}`);
      }));
    Promise.all(calls).then(() => {
      console.log(`settled ${calls.length - refused} answered, ${refused} refused`);
    });
    """.utf8)

// A module that saves, removes and saves one key again without waiting for any of them, then reads
// it back, and says how each call went, in the order they settled. A notification it sends last
// says so when it's been answered.
private let quickSaves = Data(
    """
    const settled = [];
    const note = (answer) => { settled.push(answer); };
    const set = (value) => __bifrostCall('storage.set', { key: 'draft', value })
      .then(() => note('set ' + JSON.stringify(value)), (error) => note(error.code));
    const get = () => __bifrostCall('storage.get', { key: 'draft' })
      .then((value) => note('got ' + JSON.stringify(value)), (error) => note(error.code));
    Promise.all([set('ab'), get(), set(null), get(), set('abc'), get()])
      .then(() => console.log('saves ' + JSON.stringify({ settled })));
    __bifrostCall('notify', { title: 'Saved' }).then(() => console.log('notified'));
    """.utf8)

// A user's locale, with the day a module should show for it and, where macOS versions agree on
// them, the number and the time.
private struct LocaleCase: Sendable, CustomTestStringConvertible {
    let locale: String
    let date: String
    let number: String?
    var time: String?

    var testDescription: String { locale }

    static let all = [
        LocaleCase(locale: "en-GB", date: "21/12/2026", number: "1,234,567.891"),
        LocaleCase(
            locale: "de-DE", date: "21.12.2026", number: "1.234.567,891", time: "15:05:00"),
        LocaleCase(locale: "en-US", date: "12/21/2026", number: "1,234,567.891"),
        LocaleCase(
            locale: "en-IN", date: "21/12/2026", number: "12,34,567.891", time: "3:05:00 PM"),
        LocaleCase(locale: "en-NZ", date: "21/12/2026", number: "1,234,567.891"),
        LocaleCase(locale: "en-ZA", date: "2026/12/21", number: nil),
        LocaleCase(locale: "en-DE", date: "21.12.2026", number: "1.234.567,891"),
        LocaleCase(locale: "en-NL", date: "21/12/2026", number: "1.234.567,891"),
        LocaleCase(locale: "es-PE", date: "21/12/2026", number: "1,234,567.891"),
        LocaleCase(locale: "es-GT", date: "21/12/2026", number: "1,234,567.891"),
        // Swedish sorts its last letters after z, and Turkish has a capital of its own for i.
        LocaleCase(locale: "sv-SE", date: "2026-12-21", number: nil),
        LocaleCase(locale: "tr-TR", date: "21.12.2026", number: "1.234.567,891"),
    ]
}

@MainActor
@Suite(
    "Module runtime in the real host", .serialized, .testTimeLimit, .tags(.realProcess),
    .enabled(if: RealModuleHost.path != nil, "Needs a built host outside the test sandbox"))
struct ModuleRuntimeRealHostTests {
    // The code running as a module in the real host, with every line it logged.
    private struct Started {
        let runtime: ModuleRuntime
        let log: Recorder<String>
        let run: Task<RuntimeEnd, Never>

        // Stops the module, which has to have run until now.
        func stop(sourceLocation: SourceLocation = #_sourceLocation) async {
            await runtime.stop()
            await expectEqual(ended(run), .stopped, sourceLocation: sourceLocation)
        }
    }

    private func start(
        _ code: Data, locale: String = "en-GB", inventory: HostInventory? = .current,
        router: any CallRouter = UnavailableCalls()
    ) throws -> Started {
        let log = Recorder<String>()
        let host = try RealModuleHost.require()
        let runtime = ModuleRuntime(
            manifest: manifest, code: moduleCode(code), hostPath: host,
            environment: HostEnvironment(locale: locale, timeZone: "Europe/London"),
            inventory: inventory, limits: .standard, relay: ScreenRelay(wake: {}),
            router: router, clock: ManualClock(), log: { log.record($0) })
        return Started(runtime: runtime, log: log, run: Task { await runtime.run() })
    }

    // What a probe's line saw in the real host: the JSON after the prefix, once the module has
    // logged it. The module gets the locale and the inventory given.
    private func line(
        _ prefix: String, from probe: Data, locale: String = "en-GB",
        inventory: HostInventory? = .current, router: any CallRouter = UnavailableCalls()
    ) async throws -> [String: WireValue] {
        let module = try start(probe, locale: locale, inventory: inventory, router: router)
        let log = module.log
        #expect(await waitUntil { log.values.contains { $0.hasPrefix(prefix) } })
        await module.stop()
        let line = try #require(log.values.first { $0.hasPrefix(prefix) }, "\(log.values)")
        let json = Data(line.dropFirst(prefix.count).utf8)
        guard case .object(let fields) = try JSONDecoder().decode(WireValue.self, from: json)
        else { throw Unreadable() }
        return fields
    }

    private func firstLine(inventory: HostInventory?) async throws -> [String: WireValue] {
        try await line("environment ", from: environmentProbe, inventory: inventory)
    }

    private struct Unreadable: Error {}

    // The real host puts this build's inventory on __bifrostEnvironment before the module's first
    // line runs, exactly as the code line carries it and frozen all the way down, and a code line
    // with none, as a Bifrost from before the inventory sends, leaves the key out.
    @Test func theModulesFirstLineSeesTheInventory() async throws {
        let seen = try await firstLine(inventory: .current)
        let keys: WireValue = .array([.string("locale"), .string("timeZone"), .string("inventory")])
        expectEqual(seen["keys"], keys)
        expectEqual(seen["frozen"], .bool(true))
        expectEqual(seen["inventory"], HostInventory.current.wire)

        let older = try await firstLine(inventory: nil)
        expectEqual(older["keys"], .array([.string("locale"), .string("timeZone")]))
        expectEqual(older["frozen"], .bool(true))
        expectEqual(older["inventory"], .null)
    }

    // Dates, times, numbers and sorts come out in the user's locale when the module gives none, or
    // a list with none in it, the same as when it passes the locale itself. The host's self-test
    // has to pass before any of this runs.
    @Test(arguments: LocaleCase.all)
    fileprivate func theUsersLocaleIsTheDefault(_ user: LocaleCase) async throws {
        let seen = try await line("locale ", from: localeProbe, locale: user.locale)
        expectEqual(seen["locale"], .string(user.locale))
        expectEqual(seen["intl"], .string(user.locale))
        guard case .object(let given)? = seen["given"] else { throw Unreadable() }
        for way in ["plain", "empty", "holes"] {
            guard case .object(let left)? = seen[way] else { throw Unreadable() }
            for (name, value) in given { expectEqual(left[name], value, "\(way) \(name)") }
            expectEqual(left["date"], .string(user.date), "\(way)")
            if let number = user.number { expectEqual(left["number"], .string(number), "\(way)") }
            if let time = user.time { expectEqual(left["time"], .string(time), "\(way)") }
            if user.locale == "sv-SE" { expectEqual(left["sorted"], .string("ae\u{E9}ozZ\u{E4}")) }
            if user.locale == "tr-TR" { expectEqual(left["upper"], .string("\u{130}")) }
        }
    }

    // A locale that's empty, odd or unknown never stops a module starting. Dates and numbers then
    // come out in US English, as JavaScriptCore has them with no locale to go by, and the module
    // still gets the text as Bifrost sent it.
    @Test(arguments: ["", "not a locale!", "zz-ZZ", "en_GB", "e\u{301}n-GB", "x-private"])
    func aLocaleTheHostCantUseStillStartsTheModule(_ locale: String) async throws {
        let seen = try await line("locale ", from: localeProbe, locale: locale)
        expectEqual(seen["locale"], .string(locale))
        guard case .object(let plain)? = seen["plain"] else { throw Unreadable() }
        expectEqual(plain["date"], .string("12/21/2026"))
        expectEqual(plain["number"], .string("1,234,567.891"))
    }

    // A module can put its own function where Intl's is, and the plain calls still go to the one
    // that was there before its code ran, as JavaScriptCore's own do, both then and once the module
    // has put Intl's back.
    @Test func aModulesOwnFormatNeverReachesThePlainCalls() async throws {
        let probe = Data(
            """
            const plain = () => [(1234.5).toLocaleString(), 'a'.localeCompare('b')];
            const undo = [[Intl.NumberFormat, 'format'], [Intl.Collator, 'compare']].map(
              ([Made, name]) => {
                const own = Object.getOwnPropertyDescriptor(Made.prototype, name);
                Object.defineProperty(Made.prototype, name, { ...own, get: () => () => 7 });
                return () => Object.defineProperty(Made.prototype, name, own);
              });
            const during = plain();
            for (const each of undo) each();
            console.log('patched ' + JSON.stringify({ during, after: plain() }));
            """.utf8)
        let seen = try await line("patched ", from: probe, locale: "de-DE")
        let expected = WireValue.array([.string("1.234,5"), .number(-1)])
        expectEqual(seen["during"], expected)
        expectEqual(seen["after"], expected)
    }

    // Everything in this macOS's JavaScriptCore that takes a locale, found by trying each function
    // a module can reach. All of it uses the user's by default, which the test above checks for the
    // methods and this one for Intl, apart from supportedLocalesOf, getCanonicalLocales and
    // Intl.Locale, which have no default. One that's new here isn't in the host's prelude yet.
    @Test func everyBuiltInThatTakesALocaleIsKnown() async throws {
        let formats = [
            "Collator", "DateTimeFormat", "DisplayNames", "DurationFormat", "ListFormat",
            "NumberFormat", "PluralRules", "RelativeTimeFormat", "Segmenter",
        ]
        let methods = [
            "Array.prototype.toLocaleString 0", "BigInt.prototype.toLocaleString 0",
            "Date.prototype.toLocaleDateString 0", "Date.prototype.toLocaleString 0",
            "Date.prototype.toLocaleTimeString 0", "Number.prototype.toLocaleString 0",
            "String.prototype.localeCompare 1", "String.prototype.toLocaleLowerCase 0",
            "String.prototype.toLocaleUpperCase 0", "TypedArray.prototype.toLocaleString 0",
        ]
        let others = ["Intl.Locale 0", "Intl.getCanonicalLocales 0"]
        let intl = formats.flatMap { ["Intl.\($0) 0", "Intl.\($0).supportedLocalesOf 0"] }
        let walked = try await line("walk ", from: localeWalk, locale: "en-NZ")
        guard case .array(let found)? = walked["found"] else { throw Unreadable() }
        let known = (methods + others + intl).sorted().map(WireValue.string)
        expectEqual(found.sorted { "\($0)" < "\($1)" }, known.sorted { "\($0)" < "\($1)" })
        let probe = Data(
            """
            const options = { DisplayNames: { type: 'region' } };
            console.log('intl ' + JSON.stringify(Object.fromEntries(
              Object.getOwnPropertyNames(Intl).filter((name) => Intl[name].supportedLocalesOf)
                .map((name) => [name, [undefined, [], 'en-NZ'].map((locale) =>
                  new Intl[name](locale, options[name]).resolvedOptions().locale)]))));
            """.utf8)
        let seen = try await line("intl ", from: probe, locale: "en-NZ")
        expectEqual(seen.keys.sorted(), formats)
        for (name, locales) in seen {
            guard case .array(let ways) = locales else { throw Unreadable() }
            #expect(ways.count == 3 && ways.allSatisfy { $0 == ways.last }, "\(name) \(ways)")
        }
    }

    // Giving the built-ins the user's locale changes nothing else about them: a module sees what it
    // sees from JavaScriptCore's own, which is what it has when the host can't use the locale.
    @Test func theBuiltInsStillLookLikeThemselves() async throws {
        let own = try await shapes(locale: "")
        let host = try await shapes(locale: "en-NZ")
        expectEqual(own.count, 26)
        expectEqual(host, own)
        let format = try #require(host.first { $0.hasPrefix("shape DateTimeFormat ") })
        for part in [
            #""called":"object""#, #""constructorIsIt":true"#, #""german":["de","de"]"#,
            #""sub":[true,true,"extra",true]"#,
        ] { #expect(format.contains(part), "\(format)") }
    }

    private func shapes(locale: String) async throws -> [String] {
        let module = try start(builtInShapes, locale: locale)
        let log = module.log
        await waitUntil { log.values.contains("shaped") }
        await module.stop()
        return log.values.filter { $0.hasPrefix("shape ") }
    }

    // A field edit's seq reaches the module with its text, and comes back as the field's valueSeq,
    // which is how Bifrost tells the module's answer to the last edit from an older one. An event
    // that isn't an edit, such as a press, has no seq.
    @Test func aFieldEditsSeqComesBackAsTheFieldsValueSeq() async throws {
        let module = try start(fieldEcho)
        let log = module.log
        await waitUntil { log.values.contains("drawn") }
        #expect(module.runtime.send(ModuleEvent(handler: 1, value: .string("al"), seq: 7)))
        #expect(module.runtime.send(ModuleEvent(handler: 1, value: .string("ali"), seq: 8)))
        #expect(module.runtime.send(ModuleEvent(handler: 2, value: .null)))
        await waitUntil { log.values.count >= 4 }
        expectEqual(log.values, ["drawn", #"1 "al" 7"#, #"1 "ali" 8"#, "2 null undefined"])
        let fields = await module.runtime.attach().snapshot.ops.compactMap { op in
            if case .create(_, .textField, let props) = op { props } else { nil }
        }
        expectEqual(fields.map { $0["value"] }, [.string("ALI")])
        expectEqual(fields.map { $0["valueSeq"] }, [.number(8)])
        await module.stop()
    }

    // A body longer than this Bifrost takes, from a module that goes by the limit it's told, is
    // refused here and goes all the way to the notification on a Bifrost that has raised it. The
    // host and the runtime between them know nothing of the old cap.
    @Test func aBodyPastTheOldCapIsSentWhereTheLimitIsRaised() async throws {
        let probe = Data(
            """
            const { notifyBody } = __bifrostEnvironment.inventory.capabilities.notify.limits;
            const send = (length) => __bifrostCall(
              'notify', { title: `${length}`, body: 'a'.repeat(length) },
            ).then(() => 'sent', (error) => error.code);
            Promise.all([send(400), send(notifyBody), send(notifyBody + 1)]).then((answers) =>
              console.log('bodies ' + JSON.stringify({ notifyBody, answers })));
            """.utf8)
        let now = CallLimits.standard.notifyBody
        #expect(now < 400)
        for (most, answers) in [
            (now, ["bad-input", "sent", "bad-input"]), (500, ["sent", "sent", "bad-input"]),
        ] {
            var limits = CallLimits.standard
            limits.notifyBody = most
            var capabilities = HostInventory.current.capabilities
            let notify = try #require(capabilities["notify"])
            var told = notify.limits
            told["notifyBody"] = most
            capabilities["notify"] = HostInventory.Capability(
                revision: notify.revision, calls: notify.calls, limits: told)
            let asking = ModuleManifest(
                id: "test-module", name: "Test", framework: 1,
                panels: [ModulePanel(id: "main", title: "Main")],
                permissions: [PermissionRequest(permission: .notify, reason: "To try it.")])
            let data = try SampleData.parse(Data(#"{"version":1}"#.utf8), limits: limits).get()
            let clock = ManualClock()
            let shown = Recorder<String>()
            let router = HeimdallRouter(
                policy: .sample(manifest: asking, data: data, isOn: { true }),
                services: .samples(
                    data: data, limits: limits, clock: clock, log: { shown.record($0) }),
                limits: limits, clock: clock)
            let seen = try await line(
                "bodies ", from: probe, inventory: HostInventory(capabilities: capabilities),
                router: router)
            expectEqual(seen["notifyBody"], .number(Double(most)))
            expectEqual(seen["answers"], .array(answers.map(WireValue.string)), "\(most)")
            expectEqual(
                shown.values.count, answers.filter { $0 == "sent" }.count, "\(shown.values)")
        }
    }

    // Saves a module sends one after another without waiting are stored in that order, in the real
    // host too, and each get sees what was saved before it, while a call to anything else is
    // answered with the first save still held.
    @Test func quickSavesAreStoredInOrder() async throws {
        let storage = HeldSamples()
        defer { storage.gate.openAll() }
        let module = try start(quickSaves, router: sampleRouter(storage: storage))
        let log = module.log
        #expect(await waitUntil { log.values.contains("notified") })
        #expect(await storage.gate.waitUntilHolding())
        storage.gate.open()
        #expect(await waitUntil { log.values.count == 2 })
        expectEqual(
            log.values.last,
            #"saves {"settled":["set \"ab\"","got \"ab\"","set null","got null","#
                + #""set \"abc\"","got \"abc\""]}"#)
        await module.stop()
    }

    // A module can have 32 calls waiting at once. The host turns the 33rd down itself with
    // too-many-calls, so Bifrost never sees it, and the 32 still get their answers.
    @Test func theThirtyThirdCallInFlightIsTurnedDown() async throws {
        let router = HeldCalls()
        defer { router.gate.openAll() }
        let module = try start(callFlood, router: router)
        let log = module.log
        await router.gate.waitUntilHolding(32)
        router.gate.openAll()
        await waitUntil { log.values.contains { $0.hasPrefix("settled") } }
        expectEqual(log.values, ["refused 33 too-many-calls", "settled 32 answered, 1 refused"])
        expectEqual(router.calls.values, Array(repeating: "sessions.list", count: 32))
        await module.stop()
    }

    // Args can take 32 KB once they're on the call line, and the host turns down any over that
    // itself with call-too-large, so the module carries on and Bifrost never sees the call. That's
    // measured on the line and not on the module's own JSON, as Swift writes some numbers longer.
    @Test func anOversizedCallIsTurnedDown() async throws {
        let most = HostLimits.callArgsBytes
        let probe = Data(
            """
            const around = JSON.stringify({ key: 'a', value: '' }).length;
            const text = (length) => 'x'.repeat(length - around);
            const numbers = Array(6000).fill(1e-7);
            const set = (value) => __bifrostCall('storage.set', { key: 'a', value })
              .then(() => 'went', (error) => error.code);
            Promise.all([set(text(\(most))), set(text(\(most) + 1)), set(numbers)])
              .then((answers) => console.log('sizes ' + JSON.stringify({
                answers, own: JSON.stringify({ key: 'a', value: numbers }).length,
              })));
            """.utf8)
        let router = RecordedCalls()
        let seen = try await line("sizes ", from: probe, router: router)
        expectEqual(
            seen["answers"],
            .array(["went", "call-too-large", "call-too-large"].map(WireValue.string)))
        guard case .number(let own)? = seen["own"] else { throw Unreadable() }
        #expect(own < Double(most))
        expectEqual(router.calls.values, ["storage.set"])
    }
}
