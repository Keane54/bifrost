import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// bifrost-data's own service over the fake links HeimdallCoreTests uses, whose session rows a test
// sets and which write down every link the service used. A desk of the test's own stands in for
// the core's: the Discuss sessions to hide, and a start under way, which a test holds at a gate.
// Each call goes through bifrost-data's generated serve with the module as the router hands it
// over, whose switches a test can turn off while the call waits.

// The run's switch and the module's switches in Settings.
@MainActor
private final class Switches {
    var isOn = true
    var granted: Set<ModulePermission> = [.readSessions, .readUsage, .readServiceStatus]
}

// The module as the router hands it over: on while the run's switch is, and holding a permission
// while that's on too, as the core's policy reads the grant.
@MainActor
private func demo(_ switches: Switches = Switches()) -> CallingModule {
    let manifest = ModuleManifest(
        id: "demo", name: "Demo", framework: 1, panels: [ModulePanel(id: "main", title: "Demo")],
        permissions: [ModulePermission.readSessions, .readUsage, .readServiceStatus].map {
            PermissionRequest(permission: $0, reason: "To show it.")
        })
    let entry = ModuleEntry(
        manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
    return CallingModule(
        entry: entry, isOn: { switches.isOn },
        allows: { switches.isOn && switches.granted.contains($0) })
}

// What the service asks of the core: the row ids and short ids of the sessions Discuss started,
// and the start that's under way, which waits counts the waits for.
@MainActor
private final class Desk {
    var hidden: Set<String> = []
    var start: Task<Void, Never>?
    private(set) var waits = 0

    func waitForStart() async {
        waits += 1
        await start?.value
    }
}

@MainActor
private struct DataRig {
    let links = LinkCalls()
    let desk = Desk()
    let service: BifrostDataService

    init() {
        let desk = desk
        service = BifrostDataService(
            links: links.links, hidden: { desk.hidden }, hide: { desk.hidden.insert($0) },
            waitForStart: { await desk.waitForStart() })
    }

    // The service beside a sample run's others, as ModuleCall takes them.
    var services: CapabilityServices {
        let samples = CapabilityServices.samples(
            data: SampleData(), limits: .standard, clock: ManualClock(), log: { _ in })
        return CapabilityServices(
            storage: samples.storage, notify: samples.notify, bifrostData: service,
            jobs: samples.jobs, discuss: samples.discuss, slack: samples.slack,
            links: samples.links)
    }

    func call(_ call: BifrostDataCall, for module: CallingModule) async
        -> Result<WireValue, CallRefusal>
    {
        await call.serve(with: service, for: module)
    }
}

private func row(_ name: String, id: String, short: String? = nil, at time: Int) -> SessionSummary {
    SessionSummary(
        id: id, shortId: short, name: name, state: .idle, folder: "/Users/example/\(id)",
        branch: nil, lastActivity: time)
}

// The names in a sessions.list answer, in its order.
private func names(_ answer: Result<WireValue, CallRefusal>) -> [String] {
    guard case .success(.array(let rows)) = answer else { return [] }
    return rows.compactMap { row in
        guard case .object(let fields) = row, case .string(let name)? = fields["name"] else {
            return nil
        }
        return name
    }
}

// The names in a sessions.list answer through a router, in its order.
private func names(_ outcome: CallOutcome) -> [String] {
    guard case .value(let answer) = outcome else { return [] }
    return names(.success(answer))
}

// A row with the given activity time, as the session list hands it over.
private func session(_ name: String, at time: Int, id: String? = nil) -> SessionSummary {
    SessionSummary(
        id: id ?? "id-\(name)", shortId: nil, name: name, state: .working, folder: "/tmp/repo",
        branch: nil, lastActivity: time)
}

@MainActor
@Suite("Bifrost data service", .testTimeLimit, .waitsForCleanup)
struct BifrostDataServiceTests {
    // A session Discuss started never shows, whether it's known by the short id it launched with
    // or by its row id, and the rest come newest first.
    @Test func hiddenDiscussSessionsNeverShow() async {
        let rig = DataRig()
        rig.links.rows = [
            row("No short id", id: "row-c", at: 1),
            row("Started", id: "row-new", short: "abcd1234", at: 4),
            row("Other", id: "row-b", short: "bbbb0000", at: 2),
            row("Recorded", id: "row-old", at: 3),
        ]
        rig.desk.hidden = ["abcd1234", "row-old"]
        expectEqual(names(await rig.call(.sessions, for: demo())), ["Other", "No short id"])
    }

    // A Discuss start whose id couldn't be read can have a session up all the same. The first new
    // row with its name in its folder is taken for it and kept hidden by its id, so a rename
    // doesn't bring it back, while a row that was there before, one in another folder and a later
    // one with the same name are the user's own.
    @Test func aStartThatGaveNoIDIsKnownByItsNameAndFolder() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let path = folder.url.path(percentEncoded: false)
        func made(_ id: String, _ name: String = "Demo: Look", in folder: String? = nil)
            -> SessionSummary
        {
            SessionSummary(
                id: id, shortId: nil, name: name, state: .idle, folder: folder ?? path,
                branch: nil, lastActivity: 1)
        }
        let spec = try NewSessionSpec.check(
            cwd: path, name: "Demo: Look", model: .standard, permissionMode: nil,
            prompt: "Look at this", worktree: false
        ).get()
        let rig = DataRig()
        let own = made("row-own")
        rig.service.hideStart(spec, besides: [own.id])
        rig.links.rows = [own, made("row-far", in: "/Users/example/other")]
        expectEqual(rig.service.listed().map(\.id), ["row-own", "row-far"])
        rig.links.rows = [own, made("row-new")]
        expectEqual(rig.service.listed().map(\.id), ["row-own"])
        rig.links.rows = [own, made("row-new", "Renamed"), made("row-later")]
        expectEqual(rig.service.listed().map(\.id), ["row-own", "row-later"])
    }

    // A list asked for while a Discuss start is under way waits for it, so the rows are never
    // read in the gap between the session's launch and its record.
    @Test func aStartUnderWayIsWaitedForBeforeTheRowsAreRead() async {
        let rig = DataRig()
        let gate = TestGate()
        defer { gate.openAll() }
        rig.links.rows = [
            row("Started", id: "row-new", short: "abcd1234", at: 2),
            row("Other", id: "row-b", at: 1),
        ]
        let desk = rig.desk
        desk.start = Task { @MainActor in
            await gate.pass()
            desk.hidden = ["abcd1234"]
        }
        #expect(await gate.waitUntilHolding(1))
        let list = Task { @MainActor in await rig.call(.sessions, for: demo()) }
        #expect(await waitUntil { desk.waits == 1 })
        expectEqual(rig.links.rowReads, 0)
        gate.openAll()
        expectEqual(names(await ended(list)), ["Other"])
        expectEqual(rig.links.rowReads, 1)
    }

    // Calls that wait their turn, the lists behind a Discuss start and the others on the main
    // actor, while the user turns their permission off or the module goes off, are refused by the
    // check around every service, and what a list read meanwhile goes no further.
    @Test func aSwitchTurnedOffWhileTheCallWaitedIsRefused() async {
        let rig = DataRig()
        let gate = TestGate()
        defer { gate.openAll() }
        rig.links.rows = [row("Notes", id: "row-a", at: 1)]
        rig.desk.start = Task { await gate.pass() }
        #expect(await gate.waitUntilHolding(1))
        let (revoked, stopped) = (Switches(), Switches())
        let services = rig.services
        let ask = { (call: BifrostDataCall, switches: Switches) in
            Task { @MainActor in
                await ModuleCall.bifrostData(call).serve(with: services, module: demo(switches))
            }
        }
        let lists = [ask(.sessions, revoked), ask(.sessions, stopped)]
        #expect(await waitUntil { rig.desk.waits == 2 })
        let others = [
            ask(.usage, revoked), ask(.usage, stopped), ask(.serviceStatus, revoked),
            ask(.serviceStatus, stopped),
        ]
        revoked.granted = []
        stopped.isOn = false
        gate.openAll()

        let refusals: [CallRefusal] = [
            .notAllowed, .moduleOff, .notAllowed, .moduleOff, .notAllowed, .moduleOff,
        ]
        for (call, refusal) in zip(lists + others, refusals) {
            await expectEqual(ended(call), .failure(refusal))
        }
        // Only the two lists had got as far as reading.
        expectEqual(rig.links.seen.values, ["sessions", "sessions"])
    }

    // The list is cut at 200 rows, dropping the oldest.
    @Test func twoHundredAndOneRowsComeBackAsTwoHundred() async {
        let rig = DataRig()
        rig.links.rows = (1...201).map { row("Row \($0)", id: "row-\($0)", at: $0) }
        let listed = names(await rig.call(.sessions, for: demo()))
        expectEqual(listed.count, SessionSummary.listRows)
        #expect(listed.first == "Row 201" && listed.last == "Row 2")
    }

    // Rows too big to fit the host's line together are dropped from the oldest, so the newest
    // that fit come back rather than a refusal.
    @Test func rowsPastTheLineAreDropped() async throws {
        let rig = DataRig()
        let long = String(repeating: "x", count: 4_000)
        rig.links.rows = (10...29).map { row("\($0) \(long)", id: "row-\($0)", at: $0) }
        let answer = await rig.call(.sessions, for: demo())
        let one = try JSONFile.encode(rig.links.rows[0].wire, form: .compact).count
        // The brackets, each row and a comma between rows.
        let fit = (SessionSummary.listBytes - 1) / (one + 1)
        #expect(fit > 0 && fit < rig.links.rows.count)
        expectEqual(names(answer), (10...29).reversed().prefix(fit).map { "\($0) \(long)" })
        let sent = try JSONFile.encode(try #require(try? answer.get()), form: .compact).count
        #expect(sent <= SessionSummary.listBytes)
    }

    // A sample run's answers are the file's, in its order, with a null usage as the answer
    // before Bifrost has read any, and no-sample-data for a call the file has no answer for.
    @Test func samplesGiveTheFilesAnswers() async {
        let rows = [
            Session(name: "Site", state: "idle", folder: "/Users/example/site", branch: nil),
            Session(
                name: "Notes", state: "working", folder: "/Users/example/notes", branch: "main"),
        ]
        let samples = BifrostDataSamples(sessions: rows, usage: .some(nil), serviceStatus: nil)
        let module = demo()
        let sessions = await BifrostDataCall.sessions.serve(with: samples, for: module)
        expectEqual(sessions, .success(.array(rows.map(\.wire))))
        await expectEqual(BifrostDataCall.usage.serve(with: samples, for: module), .success(.null))
        let services = await BifrostDataCall.serviceStatus.serve(with: samples, for: module)
        expectEqual(services, .failure(.noSampleData))
    }

    // MARK: Newest first and cut

    @Test func sessionsAreCappedNewestFirst() async {
        let rig = DataRig()
        let all = (0..<250).map { session("s\($0)", at: 1_000 + $0) }
        rig.links.rows = all.shuffled()
        let newest = (50..<250).reversed().map { all[$0].wire }
        await expectEqual(rig.call(.sessions, for: demo()), .success(.array(newest)))
    }

    // Sessions with the same activity time come in the order of their ids, so the list is the
    // same every time.
    @Test func sessionsWithTheSameTimeKeepTheirIDOrder() async {
        let rig = DataRig()
        let rows = [
            session("b", at: 5, id: "2"), session("a", at: 5, id: "1"),
            session("c", at: 9, id: "3"),
        ]
        rig.links.rows = rows
        let expected = WireValue.array([rows[2].wire, rows[1].wire, rows[0].wire])
        await expectEqual(rig.call(.sessions, for: demo()), .success(expected))
    }

    // 200 rows with long names, folders and branches would be far over the host's line cap, so
    // the oldest are dropped until the answer fits, and the list comes back cut short rather
    // than refused as call-too-large. One more row wouldn't have fitted.
    @Test func aLongSessionListIsCutToFitTheLine() async throws {
        let rig = DataRig()
        let all = (0..<200).map { index in
            SessionSummary(
                id: "id-\(index)", shortId: nil,
                name: "\(index) " + String(repeating: "n", count: 2_000),
                state: .working, folder: "/" + String(repeating: "f", count: 1_023),
                branch: String(repeating: "b", count: 255), lastActivity: index)
        }
        rig.links.rows = all
        let newest = all.reversed().map(\.wire)
        guard case .success(.array(let rows)) = await rig.call(.sessions, for: demo()) else {
            Issue.record("sessions.list didn't answer with a list.")
            return
        }
        #expect(!rows.isEmpty)
        #expect(rows.count < 200)
        expectEqual(rows, Array(newest.prefix(rows.count)))
        let result = HostMessage.result(id: Int(Int32.max), outcome: .value(.array(rows)))
        #expect(try result.encoded().count <= HostLimits.lineBytes)
        let oneMore = WireValue.array(Array(newest.prefix(rows.count + 1)))
        #expect(try JSONFile.encode(oneMore, form: .compact).count > SessionSummary.listBytes)
    }

    // MARK: Through the core

    // A session Discuss started is known by its short id from its launch, so its row never
    // shows, whatever its row id turns out to be.
    @Test(.tags(.realProcess)) func discussSessionsArentListed() async throws {
        try TestSandbox.require()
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
        expectEqual(asked, .value(.null))
        let item = try #require(rig.core.desk.current)
        let start = await rig.core.desk.startDiscuss(
            prompt: "Look at this", folder: rig.work, item: item.id)
        expectEqual(start, .started("row-new"))
        expectEqual(names(await rig.call(router, "sessions.list")), ["Other", "No short id"])

        // A start that reports no launch still gives its row id, which hides the row too.
        rig.links.launch = nil
        rig.links.started = .success("row-late")
        rig.links.rows.append(row("Late", id: "row-late", short: "cccc1111", at: 4))
        let again = await rig.call(router, "discuss.request", ["title": .string("Again")])
        expectEqual(again, .value(.null))
        let next = try #require(rig.core.desk.current)
        let late = await rig.core.desk.startDiscuss(
            prompt: "Look again", folder: rig.work, item: next.id)
        expectEqual(late, .started("row-late"))
        expectEqual(names(await rig.call(router, "sessions.list")), ["Other", "No short id"])
    }

    // R15: a list asked for while a Discuss start is under way waits for it, so it never reads
    // the rows in the gap between the launch and the record.
    @Test(.tags(.realProcess)) func aListDuringADiscussStartNeverShowsIt() async throws {
        try TestSandbox.require()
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
        expectEqual(asked, .value(.null))
        let item = try #require(rig.core.desk.current)
        let (desk, work) = (rig.core.desk, rig.work)
        let start = Task { await desk.startDiscuss(prompt: "Look", folder: work, item: item.id) }
        #expect(await gate.waitUntilHolding(1))
        // The start has read them once itself, to know its own row from the ones before it.
        let reads = rig.links.rowReads
        let list = Task { await router.answer(name: "sessions.list", args: .object([:])) }
        try await Task.sleep(for: .milliseconds(200))
        expectEqual(rig.links.rowReads, reads)
        gate.openAll()
        await expectEqual(ended(start), .started("row-new"))
        expectEqual(names(await ended(list)), ["Other"])
    }

    // F1: a session's name, folder and branch reach the module with no hidden character, so a
    // module that shows them never pauses on one.
    @Test(.tags(.realProcess)) func theSessionListComesCleaned() async throws {
        try TestSandbox.require()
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
        await expectEqual(rig.call(router, "sessions.list"), .value(.array([row])))
    }
}
