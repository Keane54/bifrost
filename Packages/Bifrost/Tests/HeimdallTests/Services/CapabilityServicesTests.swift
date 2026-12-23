import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What each kind of run's router is made with. A sample run holds only samples, so nothing it
// asks can reach a real service, and a call's target only counts as chosen for the one permission
// that has targets a user chooses, on a real run and a sample one alike.

private let channel = "C0123ABCD"

private let sample = SampleData(slackChannels: [SlackChannel(id: channel, name: "team-chat")])

@MainActor
@Suite("Capability services", .waitsForCleanup)
struct CapabilityServicesTests {
    // Field by field, each service a sample run gets is that capability's sample, and every field
    // there is holds a sample, so a capability added later can't slip a real service into the
    // set. The sample policy beside it has no secrets to mask.
    @Test func aSampleRunHoldsNoRealService() async {
        let services = CapabilityServices.samples(
            data: sample, limits: .standard, clock: ManualClock(), log: { _ in })
        #expect(services.storage is StorageSamples)
        #expect(services.notify is NotifySamples)
        #expect(services.bifrostData is BifrostDataSamples)
        #expect(services.jobs is JobsSamples)
        #expect(services.discuss is DiscussSamples)
        #expect(services.slack is SlackSamples)
        #expect(services.links is LinksSamples)
        let fields = Mirror(reflecting: services).children.map { "\(type(of: $0.value))" }
        // Every capability has a service but ui, which is the blocks a module draws with.
        let named = Set(HostInventory.current.capabilities.keys).subtracting(["ui"])
        #expect(fields.count == named.count && services.all.count == named.count)
        #expect(fields.allSatisfy { $0.hasSuffix("Samples") }, "\(fields)")
        let manifest = ModuleManifest(
            id: "demo", name: "Demo", framework: 1,
            panels: [ModulePanel(id: "main", title: "Demo")],
            permissions: ModulePermission.allCases.map {
                PermissionRequest(permission: $0, reason: "To try it.")
            })
        let policy = CallPolicy.sample(manifest: manifest, data: sample, isOn: { true })
        #expect(await policy.secrets().isEmpty)
    }

    // A chosen Slack channel is a target the user chose, on a real run and in sample mode, but a
    // target of any other permission never is, open-links' hosts included, as nothing stores
    // targets a user chose for it, so a call naming one would be refused.
    @Test(.tags(.realProcess)) func anUnknownTargetIsRefused() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.slackRead, .openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        rig.core.setChannels([channel], module: demo.id)
        let real = rig.core.callPolicy(for: demo, isOn: { true })
        let sampled = CallPolicy.sample(manifest: demo.manifest, data: sample, isOn: { true })
        let chosen = CallTarget(permission: .slackRead, value: channel, refusal: .channelNotChosen)
        let host = CallTarget(permission: .openLinks, value: "example.com", refusal: .notAllowed)
        let other = CallTarget(permission: .notify, value: channel, refusal: .notAllowed)
        for (name, policy) in [("real", real), ("sample", sampled)] {
            #expect(await policy.hasTarget(chosen), "\(name)")
            #expect(!(await policy.hasTarget(host)), "\(name)")
            #expect(!(await policy.hasTarget(other)), "\(name)")
        }
    }
}
