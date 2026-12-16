import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Notifications in a sample mode run, through Heimdall's own router over SampleServices, so every
// check the real one makes still runs, with a manual clock for the caps. A notification only goes
// to the Event log, as SampleServices holds no link to the real notifier.

private let everything: [ModulePermission] = [
    .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .discuss,
]

@MainActor
private struct SampleRig {
    let clock = ManualClock()
    let log: Recorder<String>
    let router: HeimdallRouter

    init(
        asks: [ModulePermission] = everything, data: SampleData = SampleData(),
        limits: CallLimits = .standard
    ) {
        let manifest = ModuleManifest(
            id: "ideas", name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")],
            permissions: asks.map { PermissionRequest(permission: $0, reason: "To try it.") })
        let log = Recorder<String>()
        self.log = log
        router = HeimdallRouter(
            services: SampleServices(
                manifest: manifest, data: data,
                storage: SampleStorage(data.storage, limits: limits), limits: limits,
                clock: clock, isOn: { true }, log: { log.record($0) }),
            limits: limits, clock: clock)
    }

    func call(_ name: String, _ args: [String: WireValue] = [:]) async -> CallOutcome {
        await router.answer(name: name, args: .object(args))
    }
}

@MainActor
@Suite("Notify samples")
struct NotifySamplesTests {
    // Sample mode gives what the manifest asks for and nothing more, so a notification it doesn't
    // ask for is refused as the real router would.
    @Test func callsTheManifestDoesntAskForAreRefused() async {
        let rig = SampleRig(asks: [])
        let refused = CallRefusal.notAllowed.outcome
        #expect(await rig.call("notify", ["title": .string("Hello")]) == refused)
        #expect(rig.log.values.isEmpty)
    }

    // A notification reaches no one: it gives the module null and leaves one line in the Event
    // log.
    @Test func notifyAndDiscussOnlyLog() async {
        let rig = SampleRig()
        #expect(
            await rig.call("notify", ["title": .string("Hello"), "body": .string("There")])
                == .value(.null))
        #expect(rig.log.values == ["Sample data: a notification, Hello"])
    }
}
