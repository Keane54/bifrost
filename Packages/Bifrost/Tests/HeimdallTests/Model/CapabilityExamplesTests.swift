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

    // A fresh router for each example, as storage and the wait between Discuss requests carry
    // from one call to the next. The manifest asks for the example's grants and the sample file is
    // read as Bifrost reads sample-data.json, so a sample Bifrost would turn down fails here.
    private func answer(_ example: CapabilityExample) async throws -> CallOutcome {
        let manifest = ModuleManifest(
            id: "demo-module", name: "Demo", framework: 1,
            panels: [ModulePanel(id: "main", title: "Demo")],
            permissions: example.grants.map {
                PermissionRequest(permission: $0, reason: "To try it.")
            })
        var data = SampleData()
        if let envelope = example.sampleData {
            data = try SampleData.parse(JSONEncoder().encode(envelope), limits: .standard).get()
        }
        let clock = ManualClock()
        let services = SampleServices(
            manifest: manifest, data: data,
            storage: SampleStorage(data.storage, limits: .standard), limits: .standard,
            clock: clock, isOn: { true }, log: { _ in })
        let router = HeimdallRouter(services: services, limits: .standard, clock: clock)
        return await router.answer(name: example.call, args: example.args)
    }

    private func shown(_ example: CapabilityExample) -> String {
        "\(example.capability): \(example.name ?? example.call)"
    }
}
