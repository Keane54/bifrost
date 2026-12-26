import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The hub tells Bifrost's health log of a host the watchdog stopped, and of nothing else. Each
// rig runs one dev module on the fake host in the test's own folder, with a manual clock that
// keeps the watchdog still until a test moves it, and records what the hub hands its health log.
@MainActor
private struct HealthRig {
    let folder: TemporaryFolder
    let fake: FakeModuleHost
    let clock = ManualClock()
    let health = Recorder<HealthEvent>()
    let log = Recorder<String>()
    let hub: ModuleHub

    init(
        answersPings: Bool = true, afterCode: String, limits: ModuleLimits = .standard
    ) throws {
        folder = try TemporaryFolder()
        fake = try FakeModuleHost(in: folder, answersPings: answersPings, afterCode: afterCode)
        let (health, log) = (self.health, self.log)
        let config = ModuleHubConfig(
            hostPath: fake.path, storeFolder: HubRig.support(of: folder), limits: limits,
            environment: { HostEnvironment(locale: "en-GB", timeZone: "Europe/London") },
            health: { health.record($0) })
        hub = ModuleHub(
            config: config, developerMode: { true }, open: { _ in }, close: { _ in },
            clock: clock, ticker: ManualTicker(), log: { log.record($0) })
        hub.setDeveloperMode(true)
    }

    // Loads the ideas module from a folder of its own and opens its panel, which starts it.
    func start() async throws {
        let module = URL(filePath: folder.appending("ideas"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: module, withIntermediateDirectories: false)
        let manifest =
            #"{"framework":1,"id":"ideas","name":"Ideas","panels":[{"id":"main","title":"Ideas"}],"#
            + #""permissions":[],"version":"1.0.0"}"#
        try Data(manifest.utf8).write(to: module.appending(path: ModuleFolder.manifestName))
        try Data("draw()".utf8).write(to: module.appending(path: ModuleFolder.codeName))
        #expect(await hub.dev.load(folder: module) == nil)
        hub.panelOpened(ideasPanel)
    }

    // Stops the hub, and takes the folder away once its stores have saved, as a quit waits.
    func remove() {
        hub.stopAll()
        let hub = hub
        folder.remove { await hub.waitForWrites() }
    }
}

private let ideasPanel = PanelID.module(id: "ideas", panel: "main")

@MainActor
@Suite("Module hub health", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubHealthTests {
    init() throws { try TestSandbox.require() }

    @Test func aMemoryKillGoesToTheHealthLog() async throws {
        var limits = ModuleLimits.standard
        limits.footprintBytes = 48 * 1_048_576
        let rig = try HealthRig(afterCode: FakeModuleHost.allocate(megabytes: 96), limits: limits)
        defer { rig.remove() }
        try await rig.start()
        #expect(await waitUntil { rig.log.values.contains("ideas: allocated") })
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .milliseconds(250))
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .overMemory })
        let events = rig.health.values
        try #require(events.count == 1)
        guard case .moduleStopped("ideas", .memory(let footprint), let cpuTime?) = events[0] else {
            Issue.record("The health log heard \(events)")
            return
        }
        #expect(footprint > 48 * 1_048_576)
        #expect(cpuTime > .zero)
    }

    // The watchdog ticks once a second here, so the sixth tick finds the fifth missed pong.
    @Test func aHangKillGoesToTheHealthLog() async throws {
        let rig = try HealthRig(answersPings: false, afterCode: "")
        defer { rig.remove() }
        try await rig.start()
        #expect(await waitUntil { rig.fake.hasCode })
        for _ in 0..<6 {
            #expect(await rig.clock.waitForSleepers(1))
            rig.clock.advance(by: .seconds(1))
        }
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .hung })
        let events = rig.health.values
        try #require(events.count == 1)
        guard case .moduleStopped("ideas", .hang, let cpuTime?) = events[0] else {
            Issue.record("The health log heard \(events)")
            return
        }
        #expect(cpuTime > .zero)
    }

    // The hub reports in the same turn as it sets the notice, so once the notice shows, a report
    // would have come.
    @Test func aCrashOrAPauseDoesnt() async throws {
        let crash = try HealthRig(afterCode: FakeModuleHost.exit(1))
        defer { crash.remove() }
        try await crash.start()
        #expect(await waitUntil { crash.hub.notice(of: "ideas") == .crashed })
        #expect(crash.health.values.isEmpty)

        let pause = try HealthRig(afterCode: FakeModuleHost.lines([HubRig.badLine]))
        defer { pause.remove() }
        try await pause.start()
        #expect(await waitUntil { pause.hub.notice(of: "ideas") == .paused })
        #expect(pause.health.values.isEmpty)
    }
}
