import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Storage in a sample mode run, through Heimdall's own router over SampleServices, so every check
// the real one makes still runs, with a manual clock for the caps. Nothing here can reach a real
// store, as the run's storage only lives in memory.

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
@Suite("Storage samples")
struct StorageSamplesTests {
    @Test func answersComeFromTheFile() async {
        let rig = SampleRig(data: SampleData(storage: ["count": .number(3)]))
        #expect(await rig.call("storage.get", ["key": .string("count")]) == .value(.number(3)))
    }

    // Storage needs no permission, so a manifest that asks for nothing still reaches it.
    @Test func callsTheManifestDoesntAskForAreRefused() async {
        let rig = SampleRig(asks: [])
        #expect(await rig.call("storage.get", ["key": .string("k")]) == .value(.null))
        #expect(rig.log.values.isEmpty)
    }

    // A set lands in memory for the rest of the run and keeps the real storage's cap, and a new
    // storage made from the file, as the next run's is, starts from the file again.
    @Test func storageStaysInMemory() async {
        var limits = CallLimits.standard
        limits.storageBytes = 30
        let data = SampleData(storage: ["count": .number(3)])
        let rig = SampleRig(data: data, limits: limits)
        let count: [String: WireValue] = ["key": .string("count")]
        #expect(
            await rig.call("storage.set", ["key": .string("count"), "value": .number(4)])
                == .value(.null))
        #expect(await rig.call("storage.get", count) == .value(.number(4)))
        // {"count":4,"note":"0123456789"} is 31 bytes, one over the cap.
        let note: [String: WireValue] = ["key": .string("note"), "value": .string("0123456789")]
        #expect(await rig.call("storage.set", note) == CallRefusal.storageFull.outcome)
        #expect(await rig.call("storage.get", ["key": .string("note")]) == .value(.null))
        // Taking the count out makes room, as null removes a key.
        #expect(
            await rig.call("storage.set", ["key": .string("count"), "value": .null])
                == .value(.null))
        #expect(await rig.call("storage.set", note) == .value(.null))
        #expect(await rig.call("storage.get", count) == .value(.null))

        let next = SampleStorage(data.storage, limits: limits)
        #expect(next.get("count") == .number(3))
        #expect(next.get("note") == .null)
    }
}
