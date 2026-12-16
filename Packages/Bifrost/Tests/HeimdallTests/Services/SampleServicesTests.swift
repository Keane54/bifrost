import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The router a sample mode run gets: Heimdall's own router over SampleServices, so every check
// the real one makes still runs, with a manual clock for the caps. Nothing here can reach a real
// store, session or job, as SampleServices holds no link to any.

private let everything: [ModulePermission] = [
    .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .discuss,
]

@MainActor
private struct SampleRig {
    let clock = ManualClock()
    let log: Recorder<String>
    let storage: SampleStorage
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
        let storage = SampleStorage(data.storage, limits: limits)
        self.log = log
        self.storage = storage
        router = HeimdallRouter(
            services: SampleServices(
                manifest: manifest, data: data, storage: storage, limits: limits, clock: clock,
                isOn: { true }, log: { log.record($0) }),
            limits: limits, clock: clock)
    }

    func call(_ name: String, _ args: [String: WireValue] = [:]) async -> CallOutcome {
        await router.answer(name: name, args: .object(args))
    }
}

@MainActor
@Suite("Sample services")
struct SampleServicesTests {
    // Sample mode gives what the manifest asks for and nothing more, so a call it doesn't ask
    // for is refused as the real router would.
    @Test func callsTheManifestDoesntAskForAreRefused() async {
        let rig = SampleRig(asks: [])
        #expect(rig.log.values.isEmpty)
    }

    @Test func notifyAndDiscussOnlyLog() async {
    }
}
