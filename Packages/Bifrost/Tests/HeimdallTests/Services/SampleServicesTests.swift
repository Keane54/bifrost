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

private let textJob: [String: WireValue] = ["prompt": .string("Sum up")]
private let jsonJob: [String: WireValue] = ["prompt": .string("Sum up"), "json": .bool(true)]

@MainActor
@Suite("Sample services")
struct SampleServicesTests {
    @Test func answersComeFromTheFile() async {
        let data = SampleData(
            storage: ["count": .number(3)], sessions: [session], usage: .some(usage),
            serviceStatus: [service], jobText: "A sample answer.",
            jobJSON: .object(["items": .array([.number(1)])]))
        let rig = SampleRig(data: data)
        #expect(await rig.call("storage.get", ["key": .string("count")]) == .value(.number(3)))
        #expect(await rig.call("sessions.list") == .value(.array([session.wire])))
        #expect(await rig.call("usage.get") == .value(usage.wire))
        #expect(await rig.call("serviceStatus.get") == .value(.array([service.wire])))
        #expect(
            await rig.call("llm.job", textJob)
                == .value(.object(["text": .string("A sample answer.")])))
        #expect(
            await rig.call("llm.job", jsonJob)
                == .value(.object(["json": .object(["items": .array([.number(1)])])])))

        // The file's null is usage.get's answer before Bifrost has read any usage.
        let none = SampleRig(data: SampleData(usage: .some(nil)))
        #expect(await none.call("usage.get") == .value(.null))
    }

    // Sample mode gives what the manifest asks for and nothing more, so a call it doesn't ask
    // for is refused as the real router would, while storage needs no permission.
    @Test func callsTheManifestDoesntAskForAreRefused() async {
        let data = SampleData(
            sessions: [session], usage: .some(usage), serviceStatus: [service], jobText: "Hi")
        let rig = SampleRig(asks: [], data: data)
        let refused = CallRefusal.notAllowed.outcome
        #expect(await rig.call("notify", ["title": .string("Hello")]) == refused)
        #expect(await rig.call("sessions.list") == refused)
        #expect(await rig.call("usage.get") == refused)
        #expect(await rig.call("serviceStatus.get") == refused)
        #expect(await rig.call("llm.job", textJob) == refused)
        #expect(await rig.call("discuss.request", ["title": .string("Look")]) == refused)
        #expect(await rig.call("storage.get", ["key": .string("k")]) == .value(.null))
        #expect(rig.log.values.isEmpty)
    }

    // R28: each read the file has no answer for is refused with no-sample-data, and so is a job
    // of the kind it has no answer for.
    @Test func aMissingAnswerIsNoSampleData() async {
        let rig = SampleRig()
        let missing = CallRefusal.noSampleData.outcome
        #expect(
            missing
                == .refused(
                    code: "no-sample-data",
                    message: "sample-data.json has no answer for this call."))
        #expect(await rig.call("sessions.list") == missing)
        #expect(await rig.call("usage.get") == missing)
        #expect(await rig.call("serviceStatus.get") == missing)
        #expect(await rig.call("llm.job", textJob) == missing)
        #expect(await rig.call("llm.job", jsonJob) == missing)

        let textOnly = SampleRig(data: SampleData(jobText: "Hi"))
        #expect(await textOnly.call("llm.job", jsonJob) == missing)
        let jsonOnly = SampleRig(data: SampleData(jobJSON: .null))
        #expect(await jsonOnly.call("llm.job", textJob) == missing)
        #expect(await jsonOnly.call("llm.job", jsonJob) == .value(.object(["json": .null])))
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

    // Neither reaches anyone: each gives the module null and leaves one line in the Event log.
    @Test func notifyAndDiscussOnlyLog() async {
        let rig = SampleRig()
        #expect(
            await rig.call("notify", ["title": .string("Hello"), "body": .string("There")])
                == .value(.null))
        #expect(await rig.call("discuss.request", ["title": .string("Look")]) == .value(.null))
        #expect(
            rig.log.values == [
                "Sample data: a notification, Hello", "Sample data: a Discuss request, Look",
            ])
    }

    // With no desk to hold it to one request at a time, a repeat within discussCooldown is
    // refused discuss-too-soon and leaves no line, so a module asking in a loop can't flood the
    // Event log. Once the wait's over it's taken again, and the wait starts afresh from there.
    @Test func aRepeatedDiscussWaitsForTheCooldown() async {
        let rig = SampleRig()
        let ask: [String: WireValue] = ["title": .string("Look")]
        let tooSoon = CallRefusal.discussTooSoon.outcome
        #expect(await rig.call("discuss.request", ask) == .value(.null))
        #expect(await rig.call("discuss.request", ask) == tooSoon)
        rig.clock.advance(by: CallLimits.standard.discussCooldown - .milliseconds(1))
        #expect(await rig.call("discuss.request", ask) == tooSoon)
        rig.clock.advance(by: .milliseconds(1))
        #expect(await rig.call("discuss.request", ask) == .value(.null))
        #expect(await rig.call("discuss.request", ask) == tooSoon)
        let line = "Sample data: a Discuss request, Look"
        #expect(rig.log.values == [line, line])
    }
}
