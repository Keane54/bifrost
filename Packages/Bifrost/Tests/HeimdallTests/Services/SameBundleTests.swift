import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// One module bundle on a Bifrost with a later call and on one without it. The bundle in
// Fixtures/SameBundle/built is built with a client made against a test baseline of v1.7.0's
// surface, so Slack sits above that baseline and bifrost.slack.history is only there when the
// Bifrost it runs on lists it. The first suite checks the folder and the Load refusal in the test
// sandbox. The second runs the bundle in the real module host, so like the old clients it can't run
// in the test sandbox (RealModuleHost says why), and scripts/module-host-check/old-clients.sh runs
// it, as check.sh's old-clients step does.

// The fixture, which modules/framework/test/same-bundle.ts builds and same-bundle.test.ts there
// holds to this tree. Its README says more.
enum SameBundle {
    static let id = "same-bundle-check"
    // Every file built holds, as the framework's build writes them.
    static let files: Set<String> = ["bifrost-module.json", "module.js", "sample-data.json"]
    static let rebuild = "node modules/framework/test/same-bundle.ts"

    static func folder() throws -> URL {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return fixtures.appending(path: "SameBundle", directoryHint: .isDirectory)
    }

    static func built() throws -> URL {
        try folder().appending(path: "built", directoryHint: .isDirectory)
    }

    // The codeSha256 the built manifest records, which every Load holds module.js to.
    static func codeSha256() throws -> String {
        let data = try Data(contentsOf: built().appending(path: ModuleFolder.manifestName))
        guard case .object(let fields) = try JSONDecoder().decode(WireValue.self, from: data),
            case .string(let hash)? = fields["codeSha256"]
        else { throw Unreadable() }
        return hash
    }

    // This build's own inventory, HostInventory.current, with Slack taken out and nothing else
    // changed, so it keeps jobs 2 and links. No older Bifrost sent it, as none before Slack sent
    // an inventory at all.
    static let withoutSlack = HostInventory(
        capabilities: HostInventory.current.capabilities.filter { $0.key != "slack" })

    // A copy of built in the folder given, with requires added to its manifest when there's one
    // and nothing else changed, so module.js and its codeSha256 stay the bundle's own.
    static func copy(into folder: TemporaryFolder, named name: String, requires: [String: Int]?)
        throws -> URL
    {
        let copy = URL(filePath: folder.appending(name), directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: built(), to: copy)
        guard let requires else { return copy }
        let file = copy.appending(path: ModuleFolder.manifestName)
        guard
            case .object(var fields) = try JSONDecoder().decode(
                WireValue.self, from: Data(contentsOf: file))
        else { throw Unreadable() }
        fields["requires"] = .object(requires.mapValues { .number(Double($0)) })
        try JSONEncoder().encode(WireValue.object(fields)).write(to: file)
        return copy
    }

    struct Unreadable: Error {}
}

// A requires above the inventory it meets, and the Event log line Bifrost writes for it.
struct RequiresAbove: Sendable, CustomTestStringConvertible {
    let inventory: HostInventory
    let requires: [String: Int]
    let line: String

    var testDescription: String { line }

    static let all = [
        RequiresAbove(
            inventory: SameBundle.withoutSlack, requires: ["slack": 1],
            line: "same-bundle-check 1.0.0 incompatible. Requires slack@1 (unavailable)."),
        RequiresAbove(
            inventory: .current, requires: ["slack": slackLater],
            line: "same-bundle-check 1.0.0 incompatible. \(needsLaterSlack)"),
    ]
}

@MainActor
@Suite("Same bundle fixture", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct SameBundleFixtureTests {
    init() throws { try TestSandbox.require() }

    // built holds exactly the files a build writes, and Bifrost loads it as a dev module with its
    // sample data on a Bifrost with Slack and on one without, as it has no requires. The README
    // gives the command that rebuilds it.
    @Test func theFixtureLoadsOnEitherBifrost() async throws {
        let built = try SameBundle.built()
        let listed = try FileManager.default.contentsOfDirectory(
            atPath: built.path(percentEncoded: false))
        expectEqual(Set(listed.filter { $0 != ".DS_Store" }), SameBundle.files)
        for inventory in [HostInventory.current, SameBundle.withoutSlack] {
            let dev = try await DevFolder.load(built, limits: .standard, inventory: inventory).get()
            #expect(dev.manifest.id == SameBundle.id && dev.manifest.requires == nil)
            expectEqual(dev.manifest.permissions.map(\.permission), [.slackRead])
        }
        _ = try await DevFolder.sampleData(
            in: ModuleFolder.path(of: built), limits: .standard
        ).get()
        let readme = try String(
            contentsOf: SameBundle.folder().appending(path: "README.md"), encoding: .utf8)
        #expect(readme.contains(SameBundle.rebuild))
    }

    // A copy of the bundle whose requires is above the inventory, with nothing else changed, is
    // refused at Load with the approved Event log line, before Bifrost asks anything or starts a
    // host, though the module's panel is already open. The bundle as it is then loads on the same
    // Bifrost and its host starts at once, so the open panel would have started the copy.
    @Test(arguments: RequiresAbove.all)
    func aCopyThatRequiresMoreIsRefusedBeforeAnyHostStarts(_ above: RequiresAbove) async throws {
        let rig = try HubRig(inventory: above.inventory)
        defer { rig.remove() }
        let hub = rig.hub
        hub.panelOpened(.module(id: SameBundle.id, panel: "main"))
        let copy = try SameBundle.copy(into: rig.folder, named: "copy", requires: above.requires)
        let refusal = await hub.dev.load(folder: copy)
        guard case .needsNewerBifrost(let incompatibility)? = refusal else {
            Issue.record("Not refused for its requires: \(String(describing: refusal))")
            return
        }
        expectEqual(refusal?.text, "Incompatible with this version of Bifrost.")
        expectEqual(incompatibility.logLine, above.line)
        expectEqual(rig.log.values.filter { $0 == above.line }.count, 1)
        #expect(try rig.core.desk.current == nil)
        #expect(hub.lists.modules.isEmpty && !rig.saved(SameBundle.id))
        #expect(!rig.fake.started)

        let same = try SameBundle.copy(into: rig.folder, named: "same", requires: nil)
        #expect(try await rig.loadAllowing(same) == nil)
        #expect(await waitUntil { rig.fake.started })
    }
}

// MARK: The real host

// The sample Slack service, recording each call that reaches it.
@MainActor
final class CountedSlack: SlackCalls {
    private let samples: any SlackCalls
    let reached = Recorder<String>()
    // Whether slack-read is allowed, and whether it still is once a history has got this far.
    var allowed: Bool
    private let staysAllowed: Bool

    init(_ samples: any SlackCalls, grant: SameBundleRun.Grant) {
        self.samples = samples
        allowed = grant != .refused
        staysAllowed = grant == .allowed
    }

    func channels(for module: CallingModule) async -> Result<[SlackChannel], CallRefusal> {
        reached.record("slack.channels")
        return await samples.channels(for: module)
    }

    func history(channel: String, limit: Int, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        reached.record("slack.history \(channel) \(limit)")
        allowed = staysAllowed
        return await samples.history(channel: channel, limit: limit, for: module)
    }

    func thread(channel: String, ts: String, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        reached.record("slack.thread \(channel) \(ts)")
        return await samples.thread(channel: channel, ts: ts, for: module)
    }

    func user(id: String, for module: CallingModule) async -> Result<SlackUser?, CallRefusal> {
        reached.record("slack.user \(id)")
        return await samples.user(id: id, for: module)
    }
}

// Bifrost's end of the pipe on a build with the inventory given. Each call the host sends is
// recorded as it arrives, with its args, before anything answers it. A call that inventory
// doesn't list gets the unknown-call an older Bifrost gives a name it doesn't know, and the rest go
// on to Heimdall's router.
struct PlayedBifrost: CallRouter {
    let inventory: HostInventory
    let router: any CallRouter
    let crossed = Recorder<String>()

    func answer(name: String, args: WireValue) async -> CallOutcome {
        crossed.record("\(name) \(compactJSON(args))")
        guard inventory.capabilities.values.contains(where: { $0.calls[name] != nil }) else {
            return CallRefusal.unknownCall.outcome
        }
        return await router.answer(name: name, args: args)
    }
}

extension CallPolicy {
    // The policy with one permission the user only allows while allowed says so, though the
    // manifest asks for it, so the router turns its calls down with not-allowed the rest of the
    // time.
    func without(
        _ permission: ModulePermission,
        unless allowed: @escaping @MainActor @Sendable () -> Bool
    ) -> CallPolicy {
        let (has, calling) = (self.has, self.calling)
        return CallPolicy(
            isOn: isOn,
            has: { asked in
                if asked == permission, await !allowed() { return false }
                return await has(asked)
            },
            hasTarget: hasTarget, secrets: secrets,
            calling: {
                let module = calling()
                return CallingModule(
                    entry: module.entry, isOn: module.isOn,
                    allows: { ($0 != permission || allowed()) && module.allows($0) })
            })
    }
}

// What one run of the bundle gave: the module's reports by step and their order, every call that
// crossed the pipe as Bifrost's end got it, every call that reached the sample Slack service, the
// panel's texts, the SHA-256 of the code that ran, and how the run ended once the test stopped it.
struct SameBundleRun: Sendable {
    // Whether the user allows slack-read, or turns it off while a history is on its way.
    enum Grant { case allowed, refused, lostMeanwhile }

    static let prefix = "same-bundle "

    let reports: [String: [String: WireValue]]
    let steps: [String]
    let crossed: [String]
    let slack: [String]
    let texts: [String]
    let codeSha256: String
    let log: [String]
    let end: RuntimeEnd?

    // The names of the calls that crossed, in order.
    var names: [String] { crossed.map { String($0.prefix { $0 != " " }) } }

    // The bundle loaded as Bifrost loads a dev module and run in sample mode, as OldClientRun runs
    // an old client, with the inventory given on its code line and the router playing that
    // Bifrost, with slack-read allowed, not allowed, or turned off while a history is read. The
    // run goes until the module reports done or ends by itself, then the test reads the panel and
    // stops it.
    @MainActor
    static func run(on inventory: HostInventory, grant: Grant = .allowed, host: String)
        async throws -> SameBundleRun
    {
        var dev = try await DevFolder.load(
            SameBundle.built(), limits: .standard, inventory: inventory
        ).get()
        dev.sampleData = true
        let entry = dev.entry
        let code = try await ModuleFolder.code(of: entry, limits: .standard).get()
        let data = try await DevFolder.sampleData(in: entry.folder, limits: .standard).get()
        let clock = ManualClock()
        let samples = CapabilityServices.samples(
            data: data, limits: .standard, clock: clock, log: { _ in })
        let slack = CountedSlack(samples.slack, grant: grant)
        let services = CapabilityServices(
            storage: samples.storage, notify: samples.notify, bifrostData: samples.bifrostData,
            jobs: samples.jobs, discuss: samples.discuss, slack: slack, links: samples.links)
        let policy = CallPolicy.sample(
            manifest: dev.manifest, data: data, entry: entry, isOn: { true }
        ).without(.slackRead, unless: { slack.allowed })
        let router = HeimdallRouter(
            policy: policy, services: services, limits: .standard, clock: clock)
        let played = PlayedBifrost(inventory: inventory, router: router)
        let log = Recorder<String>()
        let runtime = ModuleRuntime(
            manifest: dev.manifest, code: code, hostPath: host,
            environment: HostEnvironment(locale: "en-GB", timeZone: "Europe/London"),
            inventory: inventory, limits: .standard, relay: ScreenRelay(wake: {}),
            router: played, clock: clock, log: { log.record($0) }, records: .reasons(log))
        runtime.setPanels(dev.manifest.panels.map(\.id))
        let ends = Recorder<RuntimeEnd>()
        let ended = TestSignal()
        Task {
            ends.record(await runtime.run())
            ended.send()
        }
        await waitUntil { reports(in: log.values).steps.contains("done") || ended.sent }
        let panel = await runtime.attach().snapshot.ops
        await runtime.stop()
        await ended.wait(for: "the end of the bundle's run")
        let found = reports(in: log.values)
        return SameBundleRun(
            reports: found.reports, steps: found.steps, crossed: played.crossed.values,
            slack: slack.reached.values,
            texts: panel.compactMap { op in
                if case .text(_, let text) = op { text } else { nil }
            },
            codeSha256: ModuleCode.sha256(of: code.bytes), log: log.values, end: ends.values.first)
    }

    // The module's reports by step, and the steps in the order it reported them. A line that
    // isn't one, such as the runtime's own, is left out.
    static func reports(in lines: [String])
        -> (reports: [String: [String: WireValue]], steps: [String])
    {
        var found: [String: [String: WireValue]] = [:]
        var steps: [String] = []
        for line in lines where line.hasPrefix(prefix) {
            guard
                let value = try? JSONDecoder().decode(
                    WireValue.self, from: Data(line.dropFirst(prefix.count).utf8)),
                case .object(var fields) = value, case .string(let step)? = fields["step"]
            else { continue }
            fields["step"] = nil
            found[step] = fields
            steps.append(step)
        }
        return (found, steps)
    }

    // The run was the committed bundle, byte for byte, and went on until the test stopped it,
    // with the module reporting what it saw at each step and nothing failing.
    func checkRan(_ middle: String, sourceLocation: SourceLocation = #_sourceLocation) {
        expectEqual(
            codeSha256, (try? SameBundle.codeSha256()), "the code that ran isn't the bundle's",
            sourceLocation: sourceLocation)
        #expect(
            end == .stopped && steps == ["client", middle, "done"],
            "the run ended \(String(describing: end)) with log \(log)",
            sourceLocation: sourceLocation)
    }

    // What the module reported at a step, as compact JSON with sorted keys.
    func check(_ step: String, is json: String, sourceLocation: SourceLocation = #_sourceLocation) {
        expectEqual(
            compactJSON(reports[step].map(WireValue.object)), compactJSON(wire(json)),
            "what the module saw at \(step)", sourceLocation: sourceLocation)
    }
}

@MainActor
@Suite(
    "Same bundle in the real host", .serialized, .testTimeLimit, .waitsForCleanup,
    .tags(.realProcess),
    .enabled(
        if: RealModuleHost.path != nil,
        "Needs a built host outside the test sandbox (scripts/module-host-check/old-clients.sh)"))
struct SameBundleRealHostTests {
    private static let history = #"slack.history {"channel":"C0123ABCD","limit":10}"#

    // What the client sees on this build, with Slack at the revision this build has.
    private static func clientWithSlack() throws -> String {
        let slack = try #require(HostInventory.current.capabilities["slack"])
        return #"{"history":true,"listed":true,"revision":\#(slack.revision)}"#
    }

    // On a Bifrost whose inventory has no Slack, the client leaves history off bifrost.slack
    // altogether, so the module falls back to the messages it already loaded, kept in its
    // storage, and the panel says that's all it searched. Only that storage read crosses the
    // pipe, and no Slack call does.
    @Test func withoutSlackTheFallbackRunsAndNoSlackCallCrosses() async throws {
        let run = try await SameBundleRun.run(
            on: SameBundle.withoutSlack, host: RealModuleHost.require())
        run.checkRan("fallback")
        run.check("client", is: #"{"history":false,"listed":false,"revision":null}"#)
        run.check("fallback", is: #"{"count":2}"#)
        expectEqual(run.crossed, [#"storage.get {"key":"read-messages"}"#])
        #expect(run.names.filter { $0.hasPrefix("slack.") }.isEmpty)
        #expect(run.slack.isEmpty)
        expectEqual(
            run.texts,
            [
                "Slack unavailable. Searched 2 saved messages.", "One of them mentions release.",
                "Release notes are in the doc.",
            ])
    }

    // On this build's own inventory the same bundle has history, so exactly one slack.history
    // crosses the pipe and reaches the sample Slack service, the module keeps what it read, and the
    // fallback's storage read never happens.
    @Test func withSlackOneHistoryReachesTheSampleService() async throws {
        let run = try await SameBundleRun.run(on: .current, host: RealModuleHost.require())
        run.checkRan("read")
        run.check("client", is: try Self.clientWithSlack())
        run.check("read", is: #"{"ok":true,"count":4}"#)
        expectEqual(run.names, ["slack.history", "storage.set"])
        expectEqual(run.crossed.first, Self.history)
        expectEqual(run.slack, ["slack.history C0123ABCD 10"])
        #expect(run.reports["fallback"] == nil && !run.names.contains("storage.get"))
        expectEqual(
            run.texts,
            [
                "Searched the newest 4 messages in the channel.", "2 of them mention release.",
                "The release build is green, so I'll tag it after lunch.",
                "Release notes are in the doc.",
            ])
    }

    // With slack-read not allowed, the call is still on bifrost.slack, as the client never looks
    // at grants. It crosses the pipe, the router turns it down with not-allowed before the sample
    // service hears it, the module shows the refusal, and nothing falls back.
    @Test func withoutSlackReadTheCallIsRefusedAndNothingFallsBack() async throws {
        let run = try await SameBundleRun.run(
            on: .current, grant: .refused, host: RealModuleHost.require())
        run.checkRan("read")
        run.check("client", is: try Self.clientWithSlack())
        run.check("read", is: #"{"ok":false,"code":"not-allowed","callError":true}"#)
        expectEqual(run.crossed, [Self.history])
        #expect(run.slack.isEmpty)
        #expect(run.reports["fallback"] == nil)
        expectEqual(run.texts, ["Couldn't read the channel: not-allowed."])
    }

    // With slack-read turned off while the read is on its way, the service has the messages, but
    // the module gets the same refusal as if it had never been allowed, so it has nothing to keep.
    @Test func slackReadTurnedOffDuringTheReadLosesItsAnswer() async throws {
        let run = try await SameBundleRun.run(
            on: .current, grant: .lostMeanwhile, host: RealModuleHost.require())
        run.checkRan("read")
        run.check("read", is: #"{"ok":false,"code":"not-allowed","callError":true}"#)
        expectEqual(run.crossed, [Self.history])
        expectEqual(run.slack, ["slack.history C0123ABCD 10"])
        expectEqual(run.texts, ["Couldn't read the channel: not-allowed."])
    }
}
