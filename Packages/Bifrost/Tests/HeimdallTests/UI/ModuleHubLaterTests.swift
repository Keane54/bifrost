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
        await expectEqual(rig.hub.dev.load(folder: folder), typo)
        try rig.writeManifest(id: "ideas", in: folder)
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        try rig.writeManifest(id: "ideas", entries: [laterEntry()], in: folder)
        await expectEqual(rig.hub.dev.reload("ideas"), typo)
        expectEqual(rig.hub.problem(of: "ideas"), typo)
        #expect(!rig.log.values.contains { $0.contains("incompatible") })
        try rig.writeManifest(
            id: "ideas", entries: [laterEntry()], requires: laterRequires, in: folder)
        guard case .needsNewerBifrost(let found)? = await rig.hub.dev.reload("ideas") else {
            Issue.record("The Reload wasn't incompatible")
            return
        }
        expectEqual(found.unmet.map(\.capability), ["slack"])
        expectEqual(found.permissions, [laterPermission])
    }

    // An optional one loads, starts and says so in the Event log, and a Reload of the same
    // manifest doesn't say it again.
    @Test func anUnknownOptionalPermissionLoadsAndStarts() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder(
            "ideas", entries: [laterEntry(optional: true)], code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(await rig.hub.dev.reload("ideas") == nil)
        #expect(await waitUntil { rig.pids.count == 2 })
        let line = "ideas: calendar-read is optional and isn't available in this version."
        expectEqual(rig.log.values.filter { $0 == line }.count, 1)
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
        expectEqual(next.lists.modules.map(\.id), ["demo"])
        next.panelOpened(demoPanel)
        guard case .needsNewerBifrost(let found)? = next.notice(of: "demo") else {
            Issue.record("The start wasn't refused as incompatible")
            return
        }
        expectEqual(found.permissions, [laterPermission])
        #expect(!rig.fake.started)
    }

    // An entry this build can't use never runs, whichever list it's in: it isn't one of the hub's
    // modules, its panel says why without a host being spawned, no Load can take its id, a Remove
    // takes a dev one off its list, and an installed one keeps its panel as Developer mode goes
    // off.
    @Test func aHeldModuleNeverStarts() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        #expect(try await rig.install(prepared()) == nil)
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        let support = HubRig.support(of: rig.folder)
        for name in [StoreText.installed, StoreText.dev] {
            let entries = try StoreText.entries(name, in: support).map {
                $0.setting(["manifest", "theme"], to: "dark")
                    .setting(["manifest", "requires"], to: ["slack": .number(Double(slackLater))])
            }
            try StoreText.write(["version": 1, "modules": .array(entries)], as: name, in: support)
        }
        let next = rig.anotherHub(installs: true)
        defer { next.stopAll() }
        await next.waitForOpen()
        #expect(next.lists.modules.isEmpty)
        expectEqual(next.lists.heldDev.map(\.id), ["ideas"])
        for (id, panel) in [("demo", demoPanel), ("ideas", mainPanel)] {
            next.panelOpened(panel)
            guard case .needsNewerBifrost? = next.notice(of: id) else {
                Issue.record("\(id) doesn't say it's incompatible")
                continue
            }
            #expect(next.sessions[id]?.run == nil && next.sessions[id]?.runtime == nil)
            let line = "\(id == "demo" ? "demo 1.2.0" : "ideas 1.0.0") incompatible. "
                + needsLaterSlack
            #expect(rig.log.values.contains(line))
        }
        #expect(!rig.fake.started)
        await expectEqual(next.dev.load(folder: folder), .duplicate("ideas"))
        try rig.writeManifest(id: "demo", in: folder)
        await expectEqual(next.dev.load(folder: folder), .duplicate("demo"))
        next.remove("ideas")
        #expect(next.lists.heldDev.isEmpty)
        await next.waitForWrites()
        #expect(try StoreText.entries(StoreText.dev, in: support).isEmpty)
        try expectEqual(StoreText.entries(StoreText.installed, in: support).count, 1)
        next.setDeveloperMode(false)
        #expect(!rig.calls.closed.contains(demoPanel))
    }
}
