import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The generic router over a fake policy and a fake set of services that record every call they
// get, with a manual clock for the caps. Nothing here reaches a real store, session or job.

private let token = "ghp_" + String(repeating: "A", count: 36)
private let secret = "literal-secret-1"
private let done = WireValue.object(["text": .string("done")])

// The module every call comes from, which the fake hands each capability's service.
private let demo = ModuleEntry(
    manifest: ModuleManifest(
        id: "demo", name: "Demo", framework: 1, panels: [ModulePanel(id: "main", title: "Demo")],
        permissions: []),
    folder: "/tmp/demo", codeSha256: "", manifestSha256: nil, origin: .dev)

// Records each thing the router asks, in order: "isOn", "has <permission>", "hasChannel <id>" for
// a chosen target, the service with its main argument, and "secrets". Every permission is allowed
// unless a test says otherwise. It gives the router a policy and a set of services that record
// here.
private final class FakeServices: Sendable {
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
        // The Slack channels the user chose, what each Slack call answers, and the refusal every
        // Slack call gives instead when there's one.
        var chosen: Set<String> = []
        var slackChannels: [SlackChannel] = []
        var slackPage = SlackPage(messages: [], fetchedAt: nil, pending: false)
        var slackUser: SlackUser?
        var slackRefusal: CallRefusal?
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

    // The run's policy. The only target a call has is a Slack channel, and the module the
    // services see is a fixed one, as the router only hands it on.
    var policy: CallPolicy {
        CallPolicy(
            isOn: { self.record("isOn") { $0.on } },
            has: { permission in
                self.record("has \(permission.rawValue)") { $0.allowed.contains(permission) }
            },
            hasTarget: { target in
                self.record("hasChannel \(target.value)") { $0.chosen.contains(target.value) }
            },
            secrets: { self.record("secrets") { $0.secrets } },
            calling: { CallingModule(entry: demo, isOn: { true }, allows: { _ in true }) })
    }

    var services: CapabilityServices {
        CapabilityServices(
            storage: FakeStorage(self), notify: FakeNotify(self),
            bifrostData: FakeBifrostData(self), jobs: FakeJobs(self), discuss: FakeDiscuss(self),
            slack: FakeSlack(self), links: LinksSamples())
    }
}

// Storage's calls, recorded with the rest.
@MainActor
private final class FakeStorage: StorageCalls {
    private let services: FakeServices

    nonisolated init(_ services: FakeServices) {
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

    nonisolated init(_ services: FakeServices) {
        self.services = services
    }

    func notify(title: String, body: String, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        services.record("notify \(title)") { _ in .success(()) }
    }
}

// Bifrost's data, recorded with the rest. The sessions come in the order the test gives them, as
// the real service has already put them newest first.
@MainActor
private final class FakeBifrostData: BifrostDataCalls {
    private let services: FakeServices

    nonisolated init(_ services: FakeServices) {
        self.services = services
    }

    func sessions(for module: CallingModule) async -> Result<[Session], CallRefusal> {
        services.record("sessions") { .success($0.sessions.map(\.answer)) }
    }

    func usage(for module: CallingModule) async -> Result<UsageSummary?, CallRefusal> {
        services.record("usage") { .success($0.usage) }
    }

    func serviceStatus(for module: CallingModule) async -> Result<[ServiceSummary], CallRefusal> {
        services.record("serviceStatus") { .success($0.services) }
    }
}

// Module jobs, recorded with the rest. The answer a test gives is a job's answer as the module
// gets it.
@MainActor
private final class FakeJobs: JobsCalls {
    private let services: FakeServices

    nonisolated init(_ services: FakeServices) {
        self.services = services
    }

    func job(prompt: String, input: String, json: Bool, for module: CallingModule) async
        -> Result<JobAnswer, CallRefusal>
    {
        services.record("job \(prompt)") { s in
            s.jobAnswer.flatMap { JobAnswer(wire: $0).map { .success($0) } ?? .failure(.jobFailed) }
        }
    }
}

// Discuss's call, recorded with the rest.
@MainActor
private final class FakeDiscuss: DiscussCalls {
    private let services: FakeServices

    nonisolated init(_ services: FakeServices) {
        self.services = services
    }

    func discuss(title: String, cards: [DiscussCard], for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        services.record("discuss \(title)") { $0.discussAnswer }
    }
}

// Slack's calls, recorded with the rest, each giving the test's answer for it or the refusal.
@MainActor
private final class FakeSlack: SlackCalls {
    private let services: FakeServices

    nonisolated init(_ services: FakeServices) {
        self.services = services
    }

    func channels(for module: CallingModule) async -> Result<[SlackChannel], CallRefusal> {
        services.record("slackChannels") { s in
            s.slackRefusal.map { .failure($0) } ?? .success(s.slackChannels)
        }
    }

    func history(channel: String, limit: Int, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        services.record("slackHistory \(channel) \(limit)") { s in
            s.slackRefusal.map { .failure($0) } ?? .success(s.slackPage)
        }
    }

    func thread(channel: String, ts: String, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        services.record("slackThread \(channel) \(ts)") { s in
            s.slackRefusal.map { .failure($0) } ?? .success(s.slackPage)
        }
    }

    func user(id: String, for module: CallingModule) async -> Result<SlackUser?, CallRefusal> {
        services.record("slackUser \(id)") { s in
            s.slackRefusal.map { .failure($0) } ?? .success(s.slackUser)
        }
    }
}

private struct Rig {
    let clock = ManualClock()
    let services = FakeServices()
    let router: HeimdallRouter

    init(limits: CallLimits = .standard) {
        router = HeimdallRouter(
            policy: services.policy, services: services.services, limits: limits, clock: clock)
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
            await expectEqual(rig.call(row.name, ["title": .number(5)]), refused(row.refusal))
            expectEqual(rig.services.events, row.events, "\(row.refusal)")
        }
    }

    // The whole chain, one row for each place a call can be refused, each with a call and a state
    // that would fail every check after that place too: the module off, nothing allowed, no
    // channel chosen and Slack not connected, unless the row needs a check before it to pass. So
    // each refusal can only come from its own check, and the services see exactly the checks
    // before it, in order. The last row passes them all and goes through the filter.
    //
    // One pair isn't told apart: the chosen target before the call's own bucket. A call's target
    // and bucket come from its spec through the generated ModuleCall, not from this fake, and no
    // spec gives a call both (Slack's reads have a target, storage.set and notify a bucket), so no
    // call can fail both here. A spec that gives one both needs a row here for that order.
    @Test func theRouterKeepsItsCheckOrder() async {
        struct Row {
            let name: String
            let args: [String: WireValue]
            let limits: CallLimits
            let edit: (inout FakeServices.State) -> Void
            let outcome: CallOutcome
            let events: [String]
        }
        func doomed(_ state: inout FakeServices.State) {
            state.on = false
            state.allowed = []
            state.chosen = []
            state.slackRefusal = .slackNotConnected
            state.secrets = [secret]
        }
        var noCalls = CallLimits.standard
        noCalls.callBurst = 0
        var noNotes = CallLimits.standard
        noNotes.notifyBurst = 0
        let bad: [String: WireValue] = ["channel": .string("general")]
        let good: [String: WireValue] = ["channel": .string(channelID)]
        let chose = "hasChannel \(channelID)"
        let asked = ["isOn", "has slack-read"]
        let empty = SlackPage(messages: [], fetchedAt: nil, pending: false)
        let rows = [
            Row(
                name: "no.such.call", args: [:], limits: noCalls, edit: { doomed(&$0) },
                outcome: refused(.tooFast), events: []),
            Row(
                name: "no.such.call", args: [:], limits: .standard, edit: { doomed(&$0) },
                outcome: refused(.moduleOff), events: ["isOn"]),
            Row(
                name: "no.such.call", args: [:], limits: .standard,
                edit: {
                    doomed(&$0)
                    $0.on = true
                }, outcome: refused(.unknownCall), events: ["isOn"]),
            Row(
                name: "slack.history", args: bad, limits: .standard,
                edit: {
                    doomed(&$0)
                    $0.on = true
                }, outcome: refused(.notAllowed), events: asked),
            Row(
                name: "slack.history", args: bad, limits: .standard,
                edit: {
                    doomed(&$0)
                    $0.on = true
                    $0.allowed = [.slackRead]
                }, outcome: refused(.badInput), events: asked),
            Row(
                name: "slack.history", args: good, limits: .standard,
                edit: {
                    doomed(&$0)
                    $0.on = true
                    $0.allowed = [.slackRead]
                    $0.offAfter = chose
                }, outcome: refused(.channelNotChosen), events: asked + [chose]),
            Row(
                name: "notify", args: notifyArgs, limits: noNotes,
                edit: {
                    doomed(&$0)
                    $0.on = true
                    $0.allowed = [.notify]
                    $0.offAfter = "has notify"
                }, outcome: refused(.tooFast), events: ["isOn", "has notify"]),
            Row(
                name: "slack.history", args: good, limits: .standard,
                edit: {
                    doomed(&$0)
                    $0.on = true
                    $0.allowed = [.slackRead]
                    $0.chosen = [channelID]
                    $0.offAfter = chose
                }, outcome: refused(.moduleOff), events: asked + [chose, "isOn"]),
            Row(
                name: "slack.history", args: good, limits: .standard,
                edit: {
                    doomed(&$0)
                    $0.on = true
                    $0.allowed = [.slackRead]
                    $0.chosen = [channelID]
                }, outcome: refused(.slackNotConnected),
                events: asked + [chose, "isOn", "slackHistory \(channelID) 30"]),
            Row(
                name: "slack.history", args: good, limits: .standard,
                edit: {
                    doomed(&$0)
                    $0.on = true
                    $0.allowed = [.slackRead]
                    $0.chosen = [channelID]
                    $0.slackRefusal = nil
                }, outcome: .value(empty.wire),
                events: asked + [chose, "isOn", "slackHistory \(channelID) 30", "secrets"]),
        ]
        for (place, row) in rows.enumerated() {
            let rig = Rig(limits: row.limits)
            rig.services.change(row.edit)
            await expectEqual(rig.call(row.name, row.args), row.outcome, "row \(place)")
            expectEqual(rig.services.events, row.events, "row \(place)")
        }
    }

    @Test func storageNeedsNoPermission() async {
        let rig = Rig()
        rig.services.change { $0.allowed = [] }
        await expectEqual(rig.call("storage.set", setArgs), .value(.null))
        await expectEqual(rig.call("storage.get", getArgs), .value(.number(1)))
        #expect(!rig.services.events.contains { $0.hasPrefix("has ") })
    }

    @Test func aPermissionTheUserHasntAllowedIsRefused() async {
        let rig = Rig()
        rig.services.change { $0.allowed.remove(.notify) }
        await expectEqual(rig.call("notify", notifyArgs), refused(.notAllowed))
        expectEqual(rig.services.events, ["isOn", "has notify"])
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
            await expectEqual(rig.call(name, args), outcome, "\(name)")
            #expect(rig.services.events.contains(event), "\(name)")
        }
        rig.services.change { $0.usage = nil }
        await expectEqual(rig.call("usage.get"), .value(.null))
    }

    // A service's own refusal goes back to the module as it is, and there's nothing to filter.
    @Test func aServiceRefusalGoesBackAsItIs() async {
        let rig = Rig()
        rig.services.change {
            $0.setAnswer = .failure(.storageFull)
            $0.jobAnswer = .failure(.jobCapReached)
            $0.discussAnswer = .failure(.discussOpen)
        }
        await expectEqual(rig.call("storage.set", setArgs), refused(.storageFull))
        await expectEqual(rig.call("llm.job", jobArgs), refused(.jobCapReached))
        await expectEqual(rig.call("discuss.request", discussArgs), refused(.discussOpen))
        #expect(!rig.services.events.contains("secrets"))
    }

    // The clock stands still, so of 101 calls sent together one comes back too-fast at once rather
    // than waiting for room, and it reaches nothing. A second later there's room for 100 again.
    // They go together, as one after another each would wait for its own turn on the main actor
    // behind every other test.
    @Test func aCallFloodIsRefusedNotQueued() async {
        let rig = Rig()
        for flood in 1...2 {
            let calls = (0..<101).map { _ in
                Task { await rig.call("storage.get", getArgs) }
            }
            var outcomes: [CallOutcome] = []
            for call in calls { outcomes.append(await call.value) }
            expectEqual(outcomes.count { $0 == .value(.null) }, 100)
            expectEqual(outcomes.count { $0 == refused(.tooFast) }, 1)
            expectEqual(rig.services.events.count { $0 == "storage.get k" }, 100 * flood)
            expectEqual(rig.services.events.count { $0 == "isOn" }, 200 * flood)
            rig.clock.advance(by: .seconds(1))
        }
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
        expectEqual(sets.last, refused(.tooFast))
        #expect(notes.prefix(10).allSatisfy { $0 == .value(.null) })
        expectEqual(notes.last, refused(.tooFast))
        expectEqual(rig.services.events.count { $0 == "storage.set k" }, 10)
        expectEqual(rig.services.events.count { $0 == "notify Hello" }, 10)
        await expectEqual(rig.call("storage.get", getArgs), .value(.number(1)))
        rig.clock.advance(by: .seconds(1))
        await expectEqual(rig.call("storage.set", setArgs), .value(.null))
        await expectEqual(rig.call("notify", notifyArgs), refused(.tooFast))
        rig.clock.advance(by: .seconds(5))
        await expectEqual(rig.call("notify", notifyArgs), .value(.null))
        await expectEqual(rig.call("notify", notifyArgs), refused(.tooFast))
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
        await expectEqual(
            rig.call("storage.get", ["key": .string("token")]), .value(.string(token)))
        #expect(!rig.services.events.contains("secrets"))
        let masked = session("fix *** now", at: 1)
        await expectEqual(rig.call("sessions.list"), .value(.array([masked.wire])))
        await expectEqual(
            rig.call("llm.job", jobArgs),
            .value(.object(["text": .string("use ***")])))
        expectEqual(rig.services.events.count { $0 == "secrets" }, 2)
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
            await expectEqual(rig.call(name, args), refused(.moduleOff), "\(name)")
            let checks = after == "isOn" ? ["isOn", "isOn"] : ["isOn", after, "isOn"]
            expectEqual(rig.services.events, checks, "\(name)")
        }
        for (name, args, after) in rows {
            let rig = Rig()
            rig.services.change { $0.cancelAfter = after }
            // A task of its own, so the cancel never reaches the test.
            let outcome = await Task { await rig.call(name, args) }.value
            expectEqual(outcome, refused(.moduleOff), "\(name) cancelled")
            let checks = after == "isOn" ? ["isOn"] : ["isOn", after]
            expectEqual(rig.services.events, checks, "\(name) cancelled")
        }
    }

    // MARK: Slack

    // A channel the user didn't choose is refused straight after the parse, before the reader
    // is asked anything, and so is a direct message's id, which nobody can choose. A module
    // without slack-read isn't asked about its channels at all.
    @Test func aChannelThatWasntChosenIsRefused() async {
        let rig = Rig()
        rig.services.change { $0.chosen = [channelID] }
        let history: [String: WireValue] = ["channel": .string(otherID)]
        let thread: [String: WireValue] = ["channel": .string(otherID), "ts": .string(stamp)]
        await expectEqual(rig.call("slack.history", history), refused(.channelNotChosen))
        await expectEqual(rig.call("slack.thread", thread), refused(.channelNotChosen))
        expectEqual(
            rig.services.events,
            [
                "isOn", "has slack-read", "hasChannel \(otherID)", "isOn", "has slack-read",
                "hasChannel \(otherID)",
            ])

        let direct = Rig()
        await expectEqual(
            direct.call("slack.history", ["channel": .string("D0123ABCD")]),
            refused(.channelNotChosen))
        expectEqual(
            direct.services.events, ["isOn", "has slack-read", "hasChannel D0123ABCD"])

        let quiet = Rig()
        quiet.services.change { $0.allowed.remove(.slackRead) }
        await expectEqual(
            quiet.call("slack.history", ["channel": .string(channelID)]),
            refused(.notAllowed))
        expectEqual(quiet.services.events, ["isOn", "has slack-read"])
    }

    // Each Slack call with good args reaches its own service, and only the two that read a
    // channel ask whether it was chosen. The answer is that service's in the call's shape, and
    // its refusal goes back as it is.
    @Test func eachSlackCallReachesItsService() async {
        let rig = Rig()
        let general = SlackChannel(id: channelID, name: "general")
        let page = SlackPage(
            messages: [
                SlackMessage(
                    ts: stamp, user: "U0123ABCD", text: "Lunch?", threadTs: nil, replies: 0,
                    edited: false)
            ], fetchedAt: 1_733_740_100_000, pending: false)
        let user = SlackUser(id: "U0123ABCD", name: "user-a")
        rig.services.change {
            $0.chosen = [channelID]
            $0.slackChannels = [general]
            $0.slackPage = page
            $0.slackUser = user
        }
        let calls: [(String, [String: WireValue], WireValue, [String])] = [
            ("slack.channels", [:], .array([general.wire]), ["slackChannels"]),
            (
                "slack.history", ["channel": .string(channelID)], page.wire,
                ["hasChannel \(channelID)", "slackHistory \(channelID) 30"]
            ),
            (
                "slack.history", ["channel": .string(channelID), "limit": .number(5)], page.wire,
                ["hasChannel \(channelID)", "slackHistory \(channelID) 5"]
            ),
            (
                "slack.thread", ["channel": .string(channelID), "ts": .string(stamp)], page.wire,
                ["hasChannel \(channelID)", "slackThread \(channelID) \(stamp)"]
            ),
            ("slack.user", ["id": .string("U0123ABCD")], user.wire, ["slackUser U0123ABCD"]),
        ]
        for (name, args, answer, events) in calls {
            rig.services.change { $0.events = [] }
            await expectEqual(rig.call(name, args), .value(answer), "\(name)")
            let between = rig.services.events.filter { $0 != "isOn" && !$0.hasPrefix("has ") }
            expectEqual(between, events + ["secrets"], "\(name)")
        }
        rig.services.change { $0.slackRefusal = .slackNotConnected }
        await expectEqual(rig.call("slack.channels"), refused(.slackNotConnected))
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
            $0.slackPage = page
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
        expectEqual(answer, .value(masked.wire))
    }
}
