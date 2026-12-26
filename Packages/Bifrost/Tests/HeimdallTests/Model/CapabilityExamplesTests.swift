import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Replays every example the capability specs give through Heimdall's own generic router over a
// sample run's policy and samples, as a module's call in sample mode goes, so the specs are held
// to what Bifrost answers. capability-examples.test.ts replays the same examples through the
// framework's harness.

@MainActor
@Suite("Capability examples")
struct CapabilityExamplesTests {
    @Test func everyExampleGivesItsAnswerOrRefusal() async throws {
        var ran = 0
        for example in CapabilityExamples.all {
            let outcome = try await answer(example)
            switch example.outcome {
            case .answer(let value):
                expectEqual(outcome, .value(value), "\(shown(example))")
            case .refused(let code):
                expectEqual(outcome, CallRefusal(rawValue: code)?.outcome, "\(shown(example))")
            }
            ran += 1
        }
        expectEqual(ran, CapabilityExamples.all.count)
    }

    // Each call has at least one example that answers and one that's refused, so an empty or
    // lopsided list can't pass the replay above. An unknown-call example can name a call outside
    // its spec, so it counts for no call.
    @Test func everyCallHasAnAnswerAndARefusal() {
        let examples = CapabilityExamples.all
        expectEqual(Set(examples.map(\.capability)), Set(CapabilityExamples.calls.keys))
        for (capability, calls) in CapabilityExamples.calls {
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

    // Every call this build's inventory lists reaches its capability's sample through the router,
    // so no example of one comes back unknown-call or not-available-yet and each has one that
    // answers, while an example the router doesn't know names a call the inventory leaves out.
    @Test func everyListedCallReachesItsSample() async throws {
        let listed = HostInventory.current.capabilities.mapValues { Array($0.calls.keys) }
        var answered: Set<String> = []
        for example in CapabilityExamples.all {
            let outcome = try await answer(example)
            let unknown = outcome == CallRefusal.unknownCall.outcome
            let calls = listed[example.capability] ?? []
            guard calls.contains(where: { isExactly($0, example.call) }) else {
                #expect(unknown, "\(shown(example)) isn't in the inventory")
                continue
            }
            #expect(!unknown, "\(shown(example))")
            #expect(outcome != CallRefusal.notAvailableYet.outcome, "\(shown(example))")
            if case .value = outcome { answered.insert(example.call) }
        }
        expectEqual(answered, Set(listed.values.joined()))
    }

    // The router keeps a bucket for each CallBucket, so this holds the router's to the generated
    // ones: eleven of each call go at once, then more as the clock moves on, and each call is
    // too-fast exactly when the generated bucket the test takes from alongside it has nothing
    // left.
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
                    expectEqual(outcome, wanted, "\(call.name) after \(step)")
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

    // The generic router over a sample run's policy and samples, for a module whose manifest asks
    // for grants.
    private func sampleRouter(
        grants: [ModulePermission], data: SampleData = SampleData(), clock: ManualClock
    ) -> HeimdallRouter {
        let manifest = ModuleManifest(
            id: "demo-module", name: "Demo", framework: 1,
            panels: [ModulePanel(id: "main", title: "Demo")],
            permissions: grants.map { PermissionRequest(permission: $0, reason: "To try it.") })
        return HeimdallRouter(
            policy: .sample(manifest: manifest, data: data, isOn: { true }),
            services: .samples(data: data, limits: .standard, clock: clock, log: { _ in }),
            limits: .standard, clock: clock)
    }

    private func shown(_ example: CapabilityExample) -> String {
        "\(example.capability): \(example.name ?? example.call)"
    }
}
