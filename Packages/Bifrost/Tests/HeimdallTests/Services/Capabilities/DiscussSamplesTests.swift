import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Discuss in a sample mode run, through Heimdall's own router over a sample run's policy and
// samples, so every check the real one makes still runs, with a manual clock for the wait after a
// request. Nothing here can reach the desk, as a sample's request only goes to the log.

private let everything: [ModulePermission] = [
    .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .discuss,
]

@MainActor
private struct SampleRig {
    let clock = ManualClock()
    let log: Recorder<String>
    let router: HeimdallRouter

    init(asks: [ModulePermission] = everything, data: SampleData = SampleData()) {
        let manifest = ModuleManifest(
            id: "ideas", name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")],
            permissions: asks.map { PermissionRequest(permission: $0, reason: "To try it.") })
        let log = Recorder<String>()
        self.log = log
        router = HeimdallRouter(
            policy: .sample(manifest: manifest, data: data, isOn: { true }),
            services: .samples(
                data: data, limits: .standard, clock: clock, log: { log.record($0) }),
            limits: .standard, clock: clock)
    }

    func call(_ name: String, _ args: [String: WireValue] = [:]) async -> CallOutcome {
        await router.answer(name: name, args: .object(args))
    }
}

@MainActor
@Suite("Discuss samples")
struct DiscussSamplesTests {
    // Sample mode gives what the manifest asks for and nothing more, so a request it doesn't ask
    // for is refused as the real router would, and writes nothing.
    @Test func callsTheManifestDoesntAskForAreRefused() async {
        let rig = SampleRig(asks: [])
        let refused = CallRefusal.notAllowed.outcome
        await expectEqual(rig.call("discuss.request", ["title": .string("Look")]), refused)
        #expect(rig.log.values.isEmpty)
    }

    // A request reaches no one: it gives the module null and leaves one line in the Event log.
    @Test func aDiscussRequestOnlyLogs() async {
        let rig = SampleRig()
        await expectEqual(rig.call("discuss.request", ["title": .string("Look")]), .value(.null))
        expectEqual(rig.log.values, ["Sample data: a Discuss request, Look"])
    }

    // With no desk to hold it to one request at a time, a repeat within discussCooldown is
    // refused discuss-too-soon and leaves no line, so a module asking in a loop can't flood the
    // Event log. Once the wait's over it's taken again, and the wait starts afresh from there.
    @Test func aRepeatedDiscussWaitsForTheCooldown() async {
        let rig = SampleRig()
        let ask: [String: WireValue] = ["title": .string("Look")]
        let tooSoon = CallRefusal.discussTooSoon.outcome
        await expectEqual(rig.call("discuss.request", ask), .value(.null))
        await expectEqual(rig.call("discuss.request", ask), tooSoon)
        rig.clock.advance(by: CallLimits.standard.discussCooldown - .milliseconds(1))
        await expectEqual(rig.call("discuss.request", ask), tooSoon)
        rig.clock.advance(by: .milliseconds(1))
        await expectEqual(rig.call("discuss.request", ask), .value(.null))
        await expectEqual(rig.call("discuss.request", ask), tooSoon)
        let line = "Sample data: a Discuss request, Look"
        expectEqual(rig.log.values, [line, line])
    }
}
