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
// while that's on too, as CoreServices reads the grant.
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
            links: links.links, hidden: { desk.hidden },
            waitForStart: { await desk.waitForStart() })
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

@MainActor
@Suite("Bifrost data service", .testTimeLimit)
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
        #expect(names(await rig.call(.sessions, for: demo())) == ["Other", "No short id"])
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
        #expect(rig.links.rowReads == 0)
        gate.openAll()
        #expect(names(await ended(list)) == ["Other"])
        #expect(rig.links.rowReads == 1)
    }

    // Calls that wait their turn, the lists behind a Discuss start and the others on the main
    // actor, while the user turns their permission off or the module goes off, get the empty
    // answers they always have, never not-allowed, and Bifrost's data isn't even read.
    @Test func aSwitchTurnedOffWhileTheCallWaitedDoesNothing() async {
        let rig = DataRig()
        let gate = TestGate()
        defer { gate.openAll() }
        rig.links.rows = [row("Notes", id: "row-a", at: 1)]
        rig.desk.start = Task { await gate.pass() }
        #expect(await gate.waitUntilHolding(1))
        let (revoked, stopped) = (Switches(), Switches())
        let ask = { (call: BifrostDataCall, switches: Switches) in
            Task { @MainActor in await rig.call(call, for: demo(switches)) }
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

        for list in lists { #expect(await ended(list) == .success(.array([]))) }
        let empty: [WireValue] = [.null, .null, .array([]), .array([])]
        for (call, answer) in zip(others, empty) { #expect(await ended(call) == .success(answer)) }
        #expect(rig.links.seen.values.isEmpty)
    }

    // The list is cut at 200 rows, dropping the oldest.
    @Test func twoHundredAndOneRowsComeBackAsTwoHundred() async {
        let rig = DataRig()
        rig.links.rows = (1...201).map { row("Row \($0)", id: "row-\($0)", at: $0) }
        let listed = names(await rig.call(.sessions, for: demo()))
        #expect(listed.count == SessionSummary.listRows)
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
        #expect(names(answer) == (10...29).reversed().prefix(fit).map { "\($0) \(long)" })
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
        #expect(sessions == .success(.array(rows.map(\.wire))))
        #expect(await BifrostDataCall.usage.serve(with: samples, for: module) == .success(.null))
        let services = await BifrostDataCall.serviceStatus.serve(with: samples, for: module)
        #expect(services == .failure(.noSampleData))
    }
}
