import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Module jobs in a sample mode run, through Heimdall's own router over SampleServices, so every
// check the real one makes still runs, with a manual clock for the caps. Nothing here can reach
// the CLI, as SampleServices holds no link to it.

private let everything: [ModulePermission] = [
    .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .discuss,
]

private let textJob: [String: WireValue] = ["prompt": .string("Sum up")]
private let jsonJob: [String: WireValue] = ["prompt": .string("Sum up"), "json": .bool(true)]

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
@Suite("Jobs samples")
struct JobsSamplesTests {
    @Test func answersComeFromTheFile() async {
        let data = SampleData(
            jobText: "A sample answer.", jobJSON: .object(["items": .array([.number(1)])]))
        let rig = SampleRig(data: data)
        #expect(
            await rig.call("llm.job", textJob)
                == .value(.object(["text": .string("A sample answer.")])))
        #expect(
            await rig.call("llm.job", jsonJob)
                == .value(.object(["json": .object(["items": .array([.number(1)])])])))
    }

    // Sample mode gives what the manifest asks for and nothing more, so a job it doesn't ask for
    // is refused as the real router would.
    @Test func callsTheManifestDoesntAskForAreRefused() async {
        let rig = SampleRig(asks: [], data: SampleData(jobText: "Hi"))
        let refused = CallRefusal.notAllowed.outcome
        #expect(await rig.call("llm.job", textJob) == refused)
        #expect(rig.log.values.isEmpty)
    }

    // R28: a job of a kind the file has no answer for is refused with no-sample-data.
    @Test func aMissingAnswerIsNoSampleData() async {
        let rig = SampleRig()
        let missing = CallRefusal.noSampleData.outcome
        #expect(
            missing
                == .refused(
                    code: "no-sample-data",
                    message: "sample-data.json has no answer for this call."))
        #expect(await rig.call("llm.job", textJob) == missing)
        #expect(await rig.call("llm.job", jsonJob) == missing)

        let textOnly = SampleRig(data: SampleData(jobText: "Hi"))
        #expect(await textOnly.call("llm.job", jsonJob) == missing)
        let jsonOnly = SampleRig(data: SampleData(jobJSON: .null))
        #expect(await jsonOnly.call("llm.job", textJob) == missing)
        #expect(await jsonOnly.call("llm.job", jsonJob) == .value(.object(["json": .null])))
    }
}
