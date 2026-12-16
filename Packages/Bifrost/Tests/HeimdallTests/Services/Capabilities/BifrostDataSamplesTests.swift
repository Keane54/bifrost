import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Bifrost's data in a sample mode run, through Heimdall's own router over SampleServices, so every
// check the real one makes still runs, with a manual clock for the caps. Nothing here can reach a
// real session, as SampleServices holds no link to any.

private let everything: [ModulePermission] = [
    .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .discuss,
]

private let session = SessionSummary(
    id: "sample-0", shortId: nil, name: "Fix the page", state: .working, folder: "/tmp/site",
    branch: "main", lastActivity: 1)
private let usage = UsageSummary(
    source: "account", updatedAt: 5, fiveHour: UsageWindow(usedPercent: 42, resetsAt: nil),
    sevenDay: nil)
private let service = ServiceSummary(
    id: "api", name: "API", level: "none", since: nil, checkedAt: 9, incidents: [])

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
@Suite("Bifrost data samples")
struct BifrostDataSamplesTests {
    @Test func answersComeFromTheFile() async {
        let data = SampleData(sessions: [session], usage: .some(usage), serviceStatus: [service])
        let rig = SampleRig(data: data)
        #expect(await rig.call("sessions.list") == .value(.array([session.wire])))
        #expect(await rig.call("usage.get") == .value(usage.wire))
        #expect(await rig.call("serviceStatus.get") == .value(.array([service.wire])))

        // The file's null is usage.get's answer before Bifrost has read any usage.
        let none = SampleRig(data: SampleData(usage: .some(nil)))
        #expect(await none.call("usage.get") == .value(.null))
    }

    // Sample mode gives what the manifest asks for and nothing more, so a read it doesn't ask
    // for is refused as the real router would.
    @Test func callsTheManifestDoesntAskForAreRefused() async {
        let data = SampleData(sessions: [session], usage: .some(usage), serviceStatus: [service])
        let rig = SampleRig(asks: [], data: data)
        let refused = CallRefusal.notAllowed.outcome
        #expect(await rig.call("sessions.list") == refused)
        #expect(await rig.call("usage.get") == refused)
        #expect(await rig.call("serviceStatus.get") == refused)
        #expect(rig.log.values.isEmpty)
    }

    // R28: each read the file has no answer for is refused with no-sample-data.
    @Test func aMissingAnswerIsNoSampleData() async {
        let rig = SampleRig()
        let missing = CallRefusal.noSampleData.outcome
        #expect(await rig.call("sessions.list") == missing)
        #expect(await rig.call("usage.get") == missing)
        #expect(await rig.call("serviceStatus.get") == missing)
    }
}
