import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The hub's side of modules only a later Bifrost knows all of: a Load, a Reload and a start.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let demoPanel = PanelID.module(id: "demo", panel: "main")

@MainActor
@Suite("Module hub, later modules", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubLaterTests {
    init() throws { try TestSandbox.require() }

    // In development a permission Bifrost doesn't know is most likely a typo, so a Load and a
    // Reload name it, unless the module also requires something this build doesn't have.
    @Test func loadNamesAPermissionItDoesntKnow() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let typo = LoadRefusal.manifest(.unknownPermission(laterPermission))
        let folder = try rig.moduleFolder("later", entries: [laterEntry()], code: "draw()")
        #expect(await rig.hub.load(folder: folder) == typo)
        try rig.writeManifest(id: "ideas", in: folder)
        #expect(await rig.hub.load(folder: folder) == nil)
        try rig.writeManifest(id: "ideas", entries: [laterEntry()], in: folder)
        #expect(await rig.hub.reload("ideas") == typo)
        #expect(rig.hub.problem(of: "ideas") == typo)
        #expect(!rig.log.values.contains { $0.contains("incompatible") })
        try rig.writeManifest(
            id: "ideas", entries: [laterEntry()], requires: laterRequires, in: folder)
        guard case .needsNewerBifrost(let found)? = await rig.hub.reload("ideas") else {
            Issue.record("The Reload wasn't incompatible")
            return
        }
        #expect(found.unmet.map(\.capability) == ["slack"])
        #expect(found.permissions == [laterPermission])
    }

    // An optional one loads, starts and says so in the Event log, and a Reload of the same
    // manifest doesn't say it again.
    @Test func anUnknownOptionalPermissionLoadsAndStarts() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder(
            "ideas", entries: [laterEntry(optional: true)], code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(await rig.hub.reload("ideas") == nil)
        #expect(await waitUntil { rig.pids.count == 2 })
        let line = "ideas: calendar-read is optional and isn't available in this version."
        #expect(rig.log.values.filter { $0 == line }.count == 1)
    }

    // A module a later Bifrost installed with a permission it can't do without keeps its record
    // here, but its start spawns nothing and says it's incompatible.
    @Test func aStartWithAnUnknownRequiredPermissionSpawnsNothing() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        #expect(try await rig.install(preparedByALaterBifrost()) == nil)
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        let next = rig.anotherHub(installs: true)
        defer { next.stopAll() }
        await next.waitForOpen()
        #expect(next.modules.map(\.id) == ["demo"])
        next.panelOpened(demoPanel)
        guard case .needsNewerBifrost(let found)? = next.notice(of: "demo") else {
            Issue.record("The start wasn't refused as incompatible")
            return
        }
        #expect(found.permissions == [laterPermission])
        #expect(!rig.fake.started)
    }
}
