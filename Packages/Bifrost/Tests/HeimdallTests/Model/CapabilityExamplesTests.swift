import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Replays every example the capability specs give through Heimdall's own router over the sample
// services, as a module's call in sample mode would go, so the specs are held to what Bifrost
// answers today. Until a capability's code moves behind its spec, a failure here means the spec is
// wrong rather than the code. capability-examples.test.ts replays the same examples through the
// framework's harness.

// Every call of every spec core.json lists, by its capability, as the generated code names them.
// A spec that's listed but missing here fails the coverage check, as its examples name a
// capability this doesn't have.
private let specCalls: [String: [String]] = [
    "storage": StorageCall.Name.allCases.map(\.rawValue),
    "notify": NotifyCall.Name.allCases.map(\.rawValue),
    "bifrost-data": BifrostDataCall.Name.allCases.map(\.rawValue),
    "jobs": JobsCall.Name.allCases.map(\.rawValue),
    "discuss": DiscussCall.Name.allCases.map(\.rawValue),
    "slack": SlackCall.Name.allCases.map(\.rawValue),
]

@MainActor
@Suite("Capability examples")
struct CapabilityExamplesTests {
    @Test func everyExampleGivesItsAnswerOrRefusal() async throws {
        var ran = 0
        for example in CapabilityExamples.all {
            let outcome = try await answer(example)
            switch example.outcome {
            case .answer(let value):
                #expect(outcome == .value(value), "\(shown(example))")
            case .refused(let code):
                #expect(outcome == CallRefusal(rawValue: code)?.outcome, "\(shown(example))")
            }
            ran += 1
        }
        #expect(ran == CapabilityExamples.all.count)
    }

    // Each call has at least one example that answers and one that's refused, so an empty or
    // lopsided list can't pass the replay above. An unknown-call example can name a call outside
    // its spec, so it counts for no call.
    @Test func everyCallHasAnAnswerAndARefusal() {
        let examples = CapabilityExamples.all
        #expect(Set(examples.map(\.capability)) == Set(specCalls.keys))
        for (capability, calls) in specCalls {
            #expect(!calls.isEmpty, "\(capability)")
            for call in calls {
                let own = examples.filter {
                    $0.capability == capability && isExactly($0.call, call)
                }
                let answers = own.filter {
                    if case .answer = $0.outcome { true } else { false }
                }
                #expect(!answers.isEmpty, "\(call) has no example that answers")
                #expect(answers.count < own.count, "\(call) has no example that's refused")
            }
        }
    }

    // The router still builds its own buckets for sets and notifications until it takes them from
    // CallBucket, so this holds the two together meanwhile: eleven of each call go at once, then
    // more as the clock moves on, and each call is too-fast exactly when the generated bucket the
    // test takes from alongside it has nothing left.
    @Test func theGeneratedBucketsAnswerAsTheRoutersOwn() async {
        let clock = ManualClock()
        let router = sampleRouter(grants: [.notify], clock: clock)
        let now = Timeline(clock).now
        let calls: [(bucket: CallBucket, name: String, args: WireValue)] = [
            (.sets, "storage.set", .object(["key": .string("k"), "value": .number(1)])),
            (.notifications, "notify", .object(["title": .string("Hello")])),
        ]
        var buckets = calls.map { $0.bucket.bucket(.standard) }
        var (passed, refused) = (0, 0)
        let steps: [(Duration, Int)] = [
            (.zero, 11), (.milliseconds(500), 6), (.seconds(1), 2), (.seconds(5), 2),
            (.seconds(6), 2),
        ]
        for (step, count) in steps {
            clock.advance(by: step)
            for _ in 0..<count {
                for (place, call) in calls.enumerated() {
                    let took = buckets[place].take(1, at: now())
                    let outcome = await router.answer(name: call.name, args: call.args)
                    let wanted = took ? CallOutcome.value(.null) : CallRefusal.tooFast.outcome
                    #expect(outcome == wanted, "\(call.name) after \(step)")
                    if took { passed += 1 } else { refused += 1 }
                }
            }
        }
        #expect(passed > 0 && refused > 0)
    }

    // A fresh router for each example, as storage and the wait between Discuss requests carry
    // from one call to the next. The manifest asks for the example's grants and the sample file is
    // read as Bifrost reads sample-data.json, so a sample Bifrost would turn down fails here.
    private func answer(_ example: CapabilityExample) async throws -> CallOutcome {
        var data = SampleData()
        if let envelope = example.sampleData {
            data = try SampleData.parse(JSONEncoder().encode(envelope), limits: .standard).get()
        }
        let router = sampleRouter(grants: example.grants, data: data, clock: ManualClock())
        return await router.answer(name: example.call, args: example.args)
    }

    // A router over the sample services of a module whose manifest asks for grants.
    private func sampleRouter(
        grants: [ModulePermission], data: SampleData = SampleData(), clock: ManualClock
    ) -> HeimdallRouter {
        let manifest = ModuleManifest(
            id: "demo-module", name: "Demo", framework: 1,
            panels: [ModulePanel(id: "main", title: "Demo")],
            permissions: grants.map { PermissionRequest(permission: $0, reason: "To try it.") })
        let services = SampleServices(
            manifest: manifest, data: data,
            storage: SampleStorage(data.storage, limits: .standard), limits: .standard,
            clock: clock, isOn: { true }, log: { _ in })
        return HeimdallRouter(services: services, limits: .standard, clock: clock)
    }

    private func shown(_ example: CapabilityExample) -> String {
        "\(example.capability): \(example.name ?? example.call)"
    }
}
