import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The router over a fake set of services that records every call it gets, with a manual clock
// for the caps. Nothing here reaches a real store, session or job.

private let token = "ghp_" + String(repeating: "A", count: 36)
private let secret = "literal-secret-1"
private let done = WireValue.object(["text": .string("done")])

// The module every call comes from, which the fake hands each capability's service.
private let demo = ModuleEntry(
    manifest: ModuleManifest(
        id: "demo", name: "Demo", framework: 1, panels: [ModulePanel(id: "main", title: "Demo")],
        permissions: []),
    folder: "/tmp/demo", codeSha256: "", manifestSha256: nil, origin: .dev)

// Records each thing the router asks, in order: "isOn", "has <permission>", the service with its
// main argument, and "secrets". Every permission is allowed unless a test says otherwise.
private final class FakeServices: ModuleServices {
    struct State {
        var on = true
        var allowed = Set(ModulePermission.allCases)
        // The module goes off just after this event, as if its last panel closed right then.
        var offAfter: String?
        // The calling task is cancelled just after this event, as the runtime cancels its call
        // tasks when the run ends.
        var cancelAfter: String?
        var events: [String] = []
        var stored: [String: WireValue] = [:]
        var setAnswer: Result<Void, CallRefusal> = .success(())
        var sessions: [SessionSummary] = []
        var usage: UsageSummary?
        var services: [ServiceSummary] = []
        var jobAnswer: Result<WireValue, CallRefusal> = .success(done)
        var discussAnswer: Result<Void, CallRefusal> = .success(())
        var secrets: [String] = []
        // The Slack channels the user chose, and what every Slack call answers.
        var chosen: Set<String> = []
        var slackAnswer: Result<WireValue, CallRefusal> = .success(.array([]))
    }

    private let state = Mutex(State())

    var events: [String] { state.withLock { $0.events } }

    func change(_ edit: (inout State) -> Void) {
        state.withLock { edit(&$0) }
    }

    fileprivate func record<T: Sendable>(_ event: String, _ read: (inout State) -> T) -> T {
        let (value, cancel) = state.withLock { s in
            s.events.append(event)
            let value = read(&s)
            if s.offAfter == event { s.on = false }
            return (value, s.cancelAfter == event)
        }
        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
        return value
    }

    @MainActor func isOn() -> Bool { record("isOn") { $0.on } }

    func has(_ permission: ModulePermission) async -> Bool {
        record("has \(permission.rawValue)") { $0.allowed.contains(permission) }
    }

    // A fixed module, as the router only hands it on.
    @MainActor func calling() -> CallingModule {
        CallingModule(entry: demo, isOn: { true }, allows: { _ in true })
    }

    @MainActor var storage: any StorageCalls { FakeStorage(self) }

    @MainActor var notify: any NotifyCalls { FakeNotify(self) }

    @MainActor func sessions() async -> Result<[SessionSummary], CallRefusal> {
        record("sessions") { .success($0.sessions) }
    }

    @MainActor func usage() async -> Result<UsageSummary?, CallRefusal> {
        record("usage") { .success($0.usage) }
    }

    @MainActor func serviceStatus() async -> Result<[ServiceSummary], CallRefusal> {
        record("serviceStatus") { .success($0.services) }
    }

    @MainActor func job(_ request: JobRequest) async -> Result<WireValue, CallRefusal> {
        record("job \(request.prompt)") { $0.jobAnswer }
    }

    @MainActor func discuss(_ request: DiscussRequest) async -> Result<Void, CallRefusal> {
        record("discuss \(request.title)") { $0.discussAnswer }
    }

    func hasChannel(_ id: String) async -> Bool {
        record("hasChannel \(id)") { $0.chosen.contains(id) }
    }

    @MainActor func slackChannels() async -> Result<WireValue, CallRefusal> {
        record("slackChannels") { $0.slackAnswer }
    }

    @MainActor func slackHistory(_ channel: String, limit: Int) async
        -> Result<WireValue, CallRefusal>
    {
        record("slackHistory \(channel) \(limit)") { $0.slackAnswer }
    }

    @MainActor func slackThread(_ channel: String, ts: String) async
        -> Result<WireValue, CallRefusal>
    {
        record("slackThread \(channel) \(ts)") { $0.slackAnswer }
    }

    @MainActor func slackUser(_ id: String) async -> Result<WireValue, CallRefusal> {
        record("slackUser \(id)") { $0.slackAnswer }
    }

    func secrets() async -> [String] { record("secrets") { $0.secrets } }
}

// Storage's calls, recorded with the rest.
@MainActor
private final class FakeStorage: StorageCalls {
    private let services: FakeServices

    init(_ services: FakeServices) {
        self.services = services
    }

    func get(key: String, for module: CallingModule) async -> Result<WireValue, CallRefusal> {
        services.record("storage.get \(key)") { .success($0.stored[key] ?? .null) }
    }

    func set(key: String, value: WireValue, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        services.record("storage.set \(key)") { s in
            if case .success = s.setAnswer { s.stored[key] = value }
            return s.setAnswer
        }
    }
}

// Notifications, recorded with the rest.
@MainActor
private final class FakeNotify: NotifyCalls {
    private let services: FakeServices

    init(_ services: FakeServices) {
        self.services = services
    }

    func notify(title: String, body: String, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        services.record("notify \(title)") { _ in .success(()) }
    }
}

private struct Rig {
    let clock = ManualClock()
    let services = FakeServices()
    let router: HeimdallRouter

    init() {
        router = HeimdallRouter(services: services, limits: .standard, clock: clock)
    }

    func call(_ name: String, _ args: [String: WireValue] = [:]) async -> CallOutcome {
        await router.answer(name: name, args: .object(args))
    }
}

private func refused(_ refusal: CallRefusal) -> CallOutcome { refusal.outcome }

private func session(_ name: String, at time: Int, id: String? = nil) -> SessionSummary {
    SessionSummary(
        id: id ?? "id-\(name)", shortId: nil, name: name, state: .working, folder: "/tmp/repo",
        branch: nil, lastActivity: time)
}

// The args of the calls the tests make, each good for its call.
private let setArgs: [String: WireValue] = ["key": .string("k"), "value": .number(1)]
private let getArgs: [String: WireValue] = ["key": .string("k")]
private let notifyArgs: [String: WireValue] = ["title": .string("Hello")]
private let jobArgs: [String: WireValue] = ["prompt": .string("Sum up")]
private let discussArgs: [String: WireValue] = ["title": .string("Look")]
private let channelID = "C0123ABCD"
private let otherID = "C0123WXYZ"
private let stamp = "1733740000.000100"

@Suite("Heimdall router")
struct HeimdallRouterTests {
    // Each row fails at one check, and the services see nothing past it: not the permission
    // when the module's off or the call's unknown, and never the service or the secrets.
    @Test func theChecksRunInOrder() async {
        struct Row {
            let on: Bool
            let allowed: Bool
            let name: String
            let refusal: CallRefusal
            let events: [String]
        }
        let rows = [
            Row(on: false, allowed: false, name: "no.such.call", refusal: .moduleOff,
                events: ["isOn"]),
            Row(on: true, allowed: false, name: "no.such.call", refusal: .unknownCall,
                events: ["isOn"]),
            Row(on: true, allowed: false, name: "notify", refusal: .notAllowed,
                events: ["isOn", "has notify"]),
            Row(on: true, allowed: true, name: "notify", refusal: .badInput,
                events: ["isOn", "has notify"]),
        ]
        for row in rows {
            let rig = Rig()
            rig.services.change {
                $0.on = row.on
                $0.allowed = row.allowed ? [.notify] : []
            }
            #expect(await rig.call(row.name, ["title": .number(5)]) == refused(row.refusal))
            #expect(rig.services.events == row.events, "\(row.refusal)")
        }
    }

    @Test func storageNeedsNoPermission() async {
        let rig = Rig()
        rig.services.change { $0.allowed = [] }
        #expect(await rig.call("storage.set", setArgs) == .value(.null))
        #expect(await rig.call("storage.get", getArgs) == .value(.number(1)))
        #expect(!rig.services.events.contains { $0.hasPrefix("has ") })
    }

    @Test func aPermissionTheUserHasntAllowedIsRefused() async {
        let rig = Rig()
        rig.services.change { $0.allowed.remove(.notify) }
        #expect(await rig.call("notify", notifyArgs) == refused(.notAllowed))
        #expect(rig.services.events == ["isOn", "has notify"])
    }

    // Each call with good args reaches its own service, and the answer is that service's in the
    // call's shape: null for the ones that only do something.
    @Test func eachCallReachesItsService() async {
        let rig = Rig()
        let usage = UsageSummary(source: "account", updatedAt: 5, fiveHour: nil, sevenDay: nil)
        let service = ServiceSummary(
            id: "api", name: "API", level: "none", since: nil, checkedAt: 7, incidents: [])
        let row = session("Fix the build", at: 1)
        rig.services.change {
            $0.usage = usage
            $0.services = [service]
            $0.sessions = [row]
        }
        let calls: [(String, [String: WireValue], CallOutcome, String)] = [
            ("storage.set", setArgs, .value(.null), "storage.set k"),
            ("storage.get", getArgs, .value(.number(1)), "storage.get k"),
            ("notify", notifyArgs, .value(.null), "notify Hello"),
            ("sessions.list", [:], .value(.array([row.wire])), "sessions"),
            ("usage.get", [:], .value(usage.wire), "usage"),
            ("serviceStatus.get", [:], .value(.array([service.wire])), "serviceStatus"),
            ("llm.job", jobArgs, .value(done), "job Sum up"),
            ("discuss.request", discussArgs, .value(.null), "discuss Look"),
        ]
        for (name, args, outcome, event) in calls {
            #expect(await rig.call(name, args) == outcome, "\(name)")
            #expect(rig.services.events.contains(event), "\(name)")
        }
        rig.services.change { $0.usage = nil }
        #expect(await rig.call("usage.get") == .value(.null))
    }

    // A service's own refusal goes back to the module as it is, and there's nothing to filter.
    @Test func aServiceRefusalGoesBackAsItIs() async {
        let rig = Rig()
        rig.services.change {
            $0.setAnswer = .failure(.storageFull)
            $0.jobAnswer = .failure(.jobCapReached)
            $0.discussAnswer = .failure(.discussOpen)
        }
        #expect(await rig.call("storage.set", setArgs) == refused(.storageFull))
        #expect(await rig.call("llm.job", jobArgs) == refused(.jobCapReached))
        #expect(await rig.call("discuss.request", discussArgs) == refused(.discussOpen))
        #expect(!rig.services.events.contains("secrets"))
    }

    // The clock stands still, so the 101st call comes back too-fast at once rather than waiting
    // for room, and it reaches nothing. A second later there's room for 100 again.
    @Test func aCallFloodIsRefusedNotQueued() async {
        let rig = Rig()
        var outcomes: [CallOutcome] = []
        for _ in 0..<101 { outcomes.append(await rig.call("storage.get", getArgs)) }
        #expect(outcomes.prefix(100).allSatisfy { $0 == .value(.null) })
        #expect(outcomes.last == refused(.tooFast))
        #expect(rig.services.events.count { $0 == "storage.get k" } == 100)
        #expect(rig.services.events.count { $0 == "isOn" } == 200)
        rig.clock.advance(by: .seconds(1))
        var again: [CallOutcome] = []
        for _ in 0..<101 { again.append(await rig.call("storage.get", getArgs)) }
        #expect(again.prefix(100).allSatisfy { $0 == .value(.null) })
        #expect(again.last == refused(.tooFast))
    }

    // Ten sets and ten notifications go at once, and the 11th of each is too-fast while other
    // calls still pass. Sets come back within a second, and a notification 6 s later, one at a
    // time.
    @Test func setsAndNotificationsHaveTheirOwnCaps() async {
        let rig = Rig()
        var sets: [CallOutcome] = []
        var notes: [CallOutcome] = []
        for _ in 0..<11 {
            sets.append(await rig.call("storage.set", setArgs))
            notes.append(await rig.call("notify", notifyArgs))
        }
        #expect(sets.prefix(10).allSatisfy { $0 == .value(.null) })
        #expect(sets.last == refused(.tooFast))
        #expect(notes.prefix(10).allSatisfy { $0 == .value(.null) })
        #expect(notes.last == refused(.tooFast))
        #expect(rig.services.events.count { $0 == "storage.set k" } == 10)
        #expect(rig.services.events.count { $0 == "notify Hello" } == 10)
        #expect(await rig.call("storage.get", getArgs) == .value(.number(1)))
        rig.clock.advance(by: .seconds(1))
        #expect(await rig.call("storage.set", setArgs) == .value(.null))
        #expect(await rig.call("notify", notifyArgs) == refused(.tooFast))
        rig.clock.advance(by: .seconds(5))
        #expect(await rig.call("notify", notifyArgs) == .value(.null))
        #expect(await rig.call("notify", notifyArgs) == refused(.tooFast))
    }

    // Bifrost's own data and a job's answer go out masked, and what the module gets is the
    // masked value. storage.get gives back exactly what the module stored, token and all, as it
    // only ever holds what the module already had (user decision, 2026-12-01).
    @Test func everyAnswerPassesTheFilter() async {
        let rig = Rig()
        rig.services.change {
            $0.secrets = [secret]
            $0.stored = ["token": .string(token)]
            $0.sessions = [session("fix \(secret) now", at: 1)]
            $0.jobAnswer = .success(.object(["text": .string("use \(token)")]))
        }
        #expect(await rig.call("storage.get", ["key": .string("token")]) == .value(.string(token)))
        #expect(!rig.services.events.contains("secrets"))
        let masked = session("fix *** now", at: 1)
        #expect(await rig.call("sessions.list") == .value(.array([masked.wire])))
        #expect(await rig.call("llm.job", jobArgs)
            == .value(.object(["text": .string("use ***")])))
        #expect(rig.services.events.count { $0 == "secrets" } == 2)
    }

    @Test func sessionsAreCappedNewestFirst() async {
        let rig = Rig()
        let all = (0..<250).map { session("s\($0)", at: 1_000 + $0) }
        rig.services.change { $0.sessions = all.shuffled() }
        let newest = (50..<250).reversed().map { all[$0].wire }
        #expect(await rig.call("sessions.list") == .value(.array(newest)))
    }

    // Sessions with the same activity time come in the order of their ids, so the list is the
    // same every time.
    @Test func sessionsWithTheSameTimeKeepTheirIDOrder() async {
        let rig = Rig()
        let rows = [
            session("b", at: 5, id: "2"), session("a", at: 5, id: "1"),
            session("c", at: 9, id: "3"),
        ]
        rig.services.change { $0.sessions = rows }
        let expected = WireValue.array([rows[2].wire, rows[1].wire, rows[0].wire])
        #expect(await rig.call("sessions.list") == .value(expected))
    }

    // The module goes off while its call waits, as when its last panel closes and its jobs are
    // cancelled: while its permission is looked up, or just after the first check for a call
    // that needs none. The router asks again as it starts the service, so nothing starts, a job
    // least of all. A call whose task is cancelled, as when the run ends with a crash or a
    // pause before the module's ticket moves on, stops at the same place without asking again.
    @Test func aModuleThatGoesOffWhileItsCallWaitsStartsNothing() async {
        let rows: [(String, [String: WireValue], String)] = [
            ("llm.job", jobArgs, "has llm-jobs"),
            ("notify", notifyArgs, "has notify"),
            ("discuss.request", discussArgs, "has discuss"),
            ("sessions.list", [:], "has read-sessions"),
            ("storage.set", setArgs, "isOn"),
        ]
        for (name, args, after) in rows {
            let rig = Rig()
            rig.services.change { $0.offAfter = after }
            #expect(await rig.call(name, args) == refused(.moduleOff), "\(name)")
            let checks = after == "isOn" ? ["isOn", "isOn"] : ["isOn", after, "isOn"]
            #expect(rig.services.events == checks, "\(name)")
        }
        for (name, args, after) in rows {
            let rig = Rig()
            rig.services.change { $0.cancelAfter = after }
            // A task of its own, so the cancel never reaches the test.
            let outcome = await Task { await rig.call(name, args) }.value
            #expect(outcome == refused(.moduleOff), "\(name) cancelled")
            let checks = after == "isOn" ? ["isOn"] : ["isOn", after]
            #expect(rig.services.events == checks, "\(name) cancelled")
        }
    }

    // MARK: Slack

    // A channel the user didn't choose is refused straight after the parse, before the reader
    // is asked anything, and a direct message's id never gets as far as the check. A module
    // without slack-read isn't asked about its channels at all.
    @Test func aChannelThatWasntChosenIsRefused() async {
        let rig = Rig()
        rig.services.change { $0.chosen = [channelID] }
        let history: [String: WireValue] = ["channel": .string(otherID)]
        let thread: [String: WireValue] = ["channel": .string(otherID), "ts": .string(stamp)]
        #expect(await rig.call("slack.history", history) == refused(.channelNotChosen))
        #expect(await rig.call("slack.thread", thread) == refused(.channelNotChosen))
        #expect(
            rig.services.events == [
                "isOn", "has slack-read", "hasChannel \(otherID)", "isOn", "has slack-read",
                "hasChannel \(otherID)",
            ])

        let direct = Rig()
        #expect(
            await direct.call("slack.history", ["channel": .string("D0123ABCD")])
                == refused(.badInput))
        #expect(direct.services.events == ["isOn", "has slack-read"])

        let quiet = Rig()
        quiet.services.change { $0.allowed.remove(.slackRead) }
        #expect(
            await quiet.call("slack.history", ["channel": .string(channelID)])
                == refused(.notAllowed))
        #expect(quiet.services.events == ["isOn", "has slack-read"])
    }

    // Each Slack call with good args reaches its own service, and only the two that read a
    // channel ask whether it was chosen.
    @Test func eachSlackCallReachesItsService() async {
        let rig = Rig()
        let answer = WireValue.object(["id": .string("U0123ABCD"), "name": .string("user-a")])
        rig.services.change {
            $0.chosen = [channelID]
            $0.slackAnswer = .success(answer)
        }
        let calls: [(String, [String: WireValue], [String])] = [
            ("slack.channels", [:], ["slackChannels"]),
            (
                "slack.history", ["channel": .string(channelID)],
                ["hasChannel \(channelID)", "slackHistory \(channelID) 30"]
            ),
            (
                "slack.history", ["channel": .string(channelID), "limit": .number(5)],
                ["hasChannel \(channelID)", "slackHistory \(channelID) 5"]
            ),
            (
                "slack.thread", ["channel": .string(channelID), "ts": .string(stamp)],
                ["hasChannel \(channelID)", "slackThread \(channelID) \(stamp)"]
            ),
            ("slack.user", ["id": .string("U0123ABCD")], ["slackUser U0123ABCD"]),
        ]
        for (name, args, events) in calls {
            rig.services.change { $0.events = [] }
            #expect(await rig.call(name, args) == .value(answer), "\(name)")
            let between = rig.services.events.filter { $0 != "isOn" && !$0.hasPrefix("has ") }
            #expect(between == events + ["secrets"], "\(name)")
        }
        rig.services.change { $0.slackAnswer = .failure(.slackNotConnected) }
        #expect(await rig.call("slack.channels") == refused(.slackNotConnected))
    }

    // Slack's text is untrusted, so a page goes through the secret filter like Bifrost's own
    // data: a token of a known form and the account's own access token both reach the module
    // masked.
    @Test func slackTextPassesTheFilter() async {
        let rig = Rig()
        let access = SlackFixtures.access[0]
        let messages = [
            SlackMessage(
                ts: "1733740060.000100", user: "U0123ABCD", text: "use \(token) for it",
                threadTs: nil, replies: 0, edited: false),
            SlackMessage(
                ts: "1733740000.000100", user: "U0123ABCD", text: "mine is \(access), shh",
                threadTs: nil, replies: 0, edited: false),
        ]
        let page = SlackPage(messages: messages, fetchedAt: 1_733_740_100_000, pending: false)
        rig.services.change {
            $0.chosen = [channelID]
            $0.secrets = [access]
            $0.slackAnswer = .success(page.wire)
        }
        let masked = SlackPage(
            messages: [
                SlackMessage(
                    ts: "1733740060.000100", user: "U0123ABCD", text: "use *** for it",
                    threadTs: nil, replies: 0, edited: false),
                SlackMessage(
                    ts: "1733740000.000100", user: "U0123ABCD", text: "mine is ***, shh",
                    threadTs: nil, replies: 0, edited: false),
            ], fetchedAt: 1_733_740_100_000, pending: false)
        let answer = await rig.call("slack.history", ["channel": .string(channelID)])
        #expect(answer == .value(masked.wire))
    }

    // 200 rows with long names, folders and branches would be far over the host's line cap, so
    // the oldest are dropped until the answer fits, and the list comes back cut short rather
    // than refused as call-too-large. One more row wouldn't have fitted.
    @Test func aLongSessionListIsCutToFitTheLine() async throws {
        let rig = Rig()
        let all = (0..<200).map { index in
            SessionSummary(
                id: "id-\(index)", shortId: nil,
                name: "\(index) " + String(repeating: "n", count: 2_000),
                state: .working, folder: "/" + String(repeating: "f", count: 1_023),
                branch: String(repeating: "b", count: 255), lastActivity: index)
        }
        rig.services.change { $0.sessions = all }
        let newest = all.reversed().map(\.wire)
        guard case .value(.array(let rows)) = await rig.call("sessions.list") else {
            Issue.record("sessions.list didn't answer with a list.")
            return
        }
        #expect(!rows.isEmpty)
        #expect(rows.count < 200)
        #expect(rows == Array(newest.prefix(rows.count)))
        let result = HostMessage.result(id: Int(Int32.max), outcome: .value(.array(rows)))
        #expect(try result.encoded().count <= HostLimits.lineBytes)
        let oneMore = WireValue.array(Array(newest.prefix(rows.count + 1)))
        #expect(try JSONFile.encode(oneMore, form: .compact).count > SessionSummary.listBytes)
    }
}
