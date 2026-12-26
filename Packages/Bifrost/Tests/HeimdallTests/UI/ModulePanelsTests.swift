import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostTestSupport
import SwiftUI
import Testing

@testable import Heimdall

// The module panels on a hub that runs the fake host. The notice tests draw ModulePanelView
// through the blocks' fixture, which turns accessibility on, and the event test hosts a real
// panel body in a window, as the canvas does.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let demoPanel = PanelID.module(id: "demo", panel: "main")

@MainActor
private func panelStyle() -> PanelStyle {
    PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: ThemeTokens.defaultTransparency)
}

// The fake crashes when its code line holds CRASH, and draws "hi" otherwise.
private let crashOrDraw =
    "if (index($line, 'CRASH') >= 0) { exit 1; } "
    + FakeModuleHost.lines([HubRig.drawLine(text: "hi")])

// The fake runs on without drawing anything when its code line holds BLANK, and draws "hi"
// otherwise.
private let blankOrDraw =
    "if (index($line, 'BLANK') < 0) { "
    + FakeModuleHost.lines([HubRig.drawLine(text: "hi")]) + " }"

// A module's call line, as the host sends it.
private func callLine(_ id: Int, _ name: String, _ args: String) -> String {
    #"{"args":\#(args),"id":\#(id),"name":"\#(name)","type":"call"}"#
}

// The fake asks for two module jobs, which wait for Refresh as the module has no llm-jobs-auto.
private let twoJobs = FakeModuleHost.lines([
    callLine(1, "llm.job", #"{"prompt":"Sum up"}"#),
    callLine(2, "llm.job", #"{"prompt":"Sum up again"}"#),
])

// The labels of the panel's title bar actions, in order.
@MainActor
private func labels(_ panels: ModulePanels, _ panel: PanelID = mainPanel) -> [String] {
    panels.titleActions(for: panel).map(\.label)
}

// Writes the two files of the demo module at the version into its source folder, as an author's
// new build would.
private func write(_ version: String, asks: [ModulePermission] = [], to folder: URL) throws {
    let bytes = moduleBytes(version, asks: asks)
    try bytes.manifest.write(to: folder.appending(path: ModuleFolder.manifestName))
    try bytes.code.write(to: folder.appending(path: ModuleFolder.codeName))
}

// The first AppKit view of the type under the view.
@MainActor
private func firstView<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
    var next: [NSView] = [root]
    while let view = next.popLast() {
        if let found = view as? T { return found }
        next += view.subviews
    }
    return nil
}

@MainActor
@Suite("Module panels", .testTimeLimit, .waitsForCleanup, .tags(.window, .realProcess))
struct ModulePanelsTests {
    init() throws { try TestSandbox.require() }

    // A loaded module's panel has the title from its manifest, its tier badge before the Dev
    // badge, and Refresh alone in its title bar.
    @Test func aModulePanelHasItsTierAndDevBadges() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let folder = try rig.moduleFolder(
            "ideas", panels: [("main", "Ideas"), ("side", "Side")], code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        expectEqual(panels.title(for: mainPanel), "Ideas")
        expectEqual(panels.title(for: .module(id: "ideas", panel: "side")), "Side")
        expectEqual(panels.titleBadges(for: mainPanel), ["Standard", "Dev"])
        expectEqual(labels(panels), ["Refresh"])
        #expect(rig.hub.updateAvailable("ideas") == nil)
        // A panel of a module that isn't loaded keeps the canvas's own title, Module, and its
        // icon, and has no badge or action.
        let stray = PanelID.module(id: "notes", panel: "main")
        #expect(panels.title(for: stray) == nil)
        #expect(panels.icon(for: stray) == nil)
        expectEqual(panels.titleBadges(for: stray), [])
        expectEqual(labels(panels, stray), [])
        // So does a loaded module's panel once Developer mode is off.
        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        #expect(panels.title(for: mainPanel) == nil)
        #expect(panels.icon(for: mainPanel) == nil)
        expectEqual(panels.titleBadges(for: mainPanel), [])
        expectEqual(labels(panels), [])
        // Every other panel is another part's.
        #expect(panels.body(for: .settings) == nil)
        #expect(panels.title(for: .settings) == nil)
        #expect(panels.icon(for: .settings) == nil)
        expectEqual(panels.titleBadges(for: .settings), [])
        expectEqual(labels(panels, .settings), [])
    }

    // A panel shows the icon its manifest names, as an IconName raw value the side bar and the
    // minimised frame can show, and the icon a panel names is one of Bifrost's own.
    @Test func aModulePanelHasItsManifestIcon() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let folder = try rig.moduleFolder(
            "ideas", panels: [("main", "Ideas"), ("side", "Side")], code: "draw()")
        let manifest =
            #"{"framework":1,"id":"ideas","name":"Ideas","panels":[{"icon":"list","id":"main","#
            + #""title":"Ideas"},{"icon":"message-square","id":"side","title":"Side"}],"#
            + #""permissions":[],"version":"1.0.0"}"#
        try Data(manifest.utf8).write(to: folder.appending(path: ModuleFolder.manifestName))
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        expectEqual(panels.icon(for: mainPanel), "list")
        expectEqual(panels.icon(for: .module(id: "ideas", panel: "side")), "message-square")
        expectEqual(IconName(rawValue: "message-square"), .messageSquare)
        #expect(ModuleIcons.names.allSatisfy { IconName(rawValue: $0) != nil })
    }

    // A panel whose manifest names no icon shows the puzzle, and so does a panel id the manifest
    // doesn't name, of a module that's listed.
    @Test func aPanelWithNoIconShowsThePuzzle() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        expectEqual(panels.icon(for: mainPanel), IconName.puzzle.rawValue)
        expectEqual(panels.icon(for: .module(id: "ideas", panel: "gone")), IconName.puzzle.rawValue)
    }

    // An installed module's panel has its tier badge alone, as it isn't in development, and keeps
    // it with Developer mode off, where a dev module's panels lose theirs. The dev module beside
    // it has the Dev badge.
    @Test func installedPanelsHaveNoDevBadge() async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        #expect(try await rig.install(prepared(asks: [.notify])) == nil)
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        expectEqual(panels.title(for: demoPanel), "Demo")
        expectEqual(panels.titleBadges(for: demoPanel), ["Standard"])
        expectEqual(labels(panels, demoPanel), ["Refresh"])
        expectEqual(panels.titleBadges(for: mainPanel), ["Standard", "Dev"])
        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        expectEqual(panels.titleBadges(for: demoPanel), ["Standard"])
        expectEqual(panels.titleBadges(for: mainPanel), [])
    }

    // In sample mode a dev module's Sample data badge takes the Dev badge's place, so the bar
    // never has both (decision 4, 2026-12-07), and Dev comes back when the switch goes off.
    @Test func sampleModeShowsTheSampleBadge() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        let panels = ModulePanels(hub: hub, style: panelStyle)
        expectEqual(panels.titleBadges(for: mainPanel), ["Standard", "Dev"])
        hub.dev.setSampleData(true, for: "ideas")
        expectEqual(hub.entry("ideas")?.sampleData, true)
        expectEqual(panels.titleBadges(for: mainPanel), ["Standard", "Sample data"])
        expectEqual(labels(panels), ["Refresh"])
        hub.dev.setSampleData(false, for: "ideas")
        expectEqual(panels.titleBadges(for: mainPanel), ["Standard", "Dev"])
    }

    // Update sits before Refresh only while an installed module's update waits (decision 3,
    // 2026-12-07), in the strong look. A check that finds a newer version in a folder install's
    // folder brings it, Not now on a version that asks for more keeps it until the user reviews
    // it, and a check that finds nothing newer takes it away. A dev module never has it.
    @Test func updateShowsBeforeRefreshOnlyWhileOneWaits() async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        let (hub, installed) = (rig.hub, try rig.installs)
        let source = try installFolder("demo-source", in: rig.folder, bytes: moduleBytes("1.0.0"))
        #expect(try await rig.answering { await installed.installFromFolder(source) } == nil)
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        let panels = ModulePanels(hub: hub, style: panelStyle)
        expectEqual(labels(panels, demoPanel), ["Refresh"])

        try write("1.1.0", asks: [.notify], to: source)
        await installed.checkForUpdates()
        expectEqual(hub.updateAvailable("demo"), "1.1.0")
        let actions = panels.titleActions(for: demoPanel)
        expectEqual(actions.map(\.label), ["Update", "Refresh"])
        expectEqual(actions.map(\.key), ["Update", "Refresh"])
        expectEqual(actions.map(\.strong), [true, false])
        expectEqual(labels(panels), ["Refresh"])
        #expect(hub.updateAvailable("ideas") == nil)

        try await expectEqual(rig.answering(false) { await installed.update("demo") }, .cancelled)
        expectEqual(installed.updates["demo"], .needsAllow(version: "1.1.0", count: 1))
        expectEqual(hub.updateAvailable("demo"), "1.1.0")
        expectEqual(labels(panels, demoPanel), ["Update", "Refresh"])

        try write("1.0.0", to: source)
        await installed.checkForUpdates()
        expectEqual(installed.updates["demo"], .upToDate)
        #expect(hub.updateAvailable("demo") == nil)
        expectEqual(labels(panels, demoPanel), ["Refresh"])
    }

    // A press of Update goes to the hub, which starts the update, so Heimdall's panel asks about
    // the new version, and once the user says Update the module's on it and Update goes.
    @Test func updatesPressReachesTheHub() async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        let (hub, core, installed) = (rig.hub, try rig.core, try rig.installs)
        let source = try installFolder("demo-source", in: rig.folder, bytes: moduleBytes("1.0.0"))
        #expect(try await rig.answering { await installed.installFromFolder(source) } == nil)
        try write("1.1.0", to: source)
        await installed.checkForUpdates()
        let panels = ModulePanels(hub: hub, style: panelStyle)
        let update = try #require(panels.titleActions(for: demoPanel).first)
        expectEqual(update.label, "Update")
        #expect(core.desk.current == nil)

        update.run()
        #expect(await waitUntil { core.desk.current != nil })
        let item = try #require(core.desk.current)
        guard case .approval(let approval) = item.kind else {
            Issue.record("Heimdall's panel shows something else.")
            return
        }
        expectEqual(approval.kind, .update)
        expectEqual(approval.module, "demo")
        expectEqual(approval.version, "1.1.0")
        expectEqual(approval.fromVersion, "1.0.0")
        core.desk.answer(true, item: item.id)
        #expect(await waitUntil { hub.entry("demo")?.manifest.version.text == "1.1.0" })
        #expect(await waitUntil { hub.updateAvailable("demo") == nil })
        expectEqual(labels(panels, demoPanel), ["Refresh"])
    }

    // Refresh shows how many of the module's jobs wait for it, in the strong look while any do.
    @Test func refreshReadsTheWaitingCount() async throws {
        let rig = try HubRig(afterCode: twoJobs)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.jobs], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        let panels = ModulePanels(hub: hub, style: panelStyle)
        expectEqual(panels.titleActions(for: mainPanel).count, 1)
        let idle = try #require(panels.titleActions(for: mainPanel).first)
        expectEqual(idle.label, "Refresh")
        expectEqual(idle.key, "Refresh")
        #expect(!idle.strong)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.waiting("ideas") == 2 })
        let waiting = try #require(panels.titleActions(for: mainPanel).first)
        expectEqual(waiting.label, "Refresh \u{00B7} 2 waiting")
        expectEqual(waiting.key, "Refresh")
        #expect(waiting.strong)
    }

    // A press of Refresh goes to the hub: the module hears the refresh signal and its waiting
    // jobs run, so the label goes back to Refresh.
    @Test func refreshReachesTheHub() async throws {
        let rig = try HubRig(afterCode: twoJobs)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.jobs], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        let panels = ModulePanels(hub: hub, style: panelStyle)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.waiting("ideas") == 2 })
        let action = try #require(panels.titleActions(for: mainPanel).first)
        action.run()
        expectEqual(hub.waiting("ideas"), 0)
        expectEqual(labels(panels), ["Refresh"])
        let signal = #"{"name":"refresh","type":"signal","value":null}"#
        #expect(await waitUntil { rig.received(signal) })
        for id in [1, 2] {
            let result = #"{"id":\#(id),"type":"result","value":{"text":"hi"}}"#
            #expect(await waitUntil { rig.received(result) })
        }
    }

    @Test func aNoticeShowsItsTextAndButton() async throws {
        let rig = try HubRig(afterCode: crashOrDraw)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "CRASH()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(ModulePanelView(hub: rig.hub, module: "ideas", panel: "main", style: panelStyle))
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        await shown.render { shown.element(ModuleNotice.crashed.text) != nil }
        let reload = try #require(shown.element("Reload"))
        expectEqual(reload.role, NSAccessibility.Role.button)
        #expect(shown.element("Resume") == nil)

        // Reload reads the rebuilt module.js and the module runs, so the notice goes.
        try rig.writeCode("draw()", in: folder)
        #expect(reload.press())
        #expect(await rig.frames { rig.text() == "hi" })
        await shown.render { shown.element(ModuleNotice.crashed.text) == nil }
        #expect(shown.element("Reload") == nil)

        // A panel of a module that isn't loaded has the notice and no button.
        let stray = ShownBlocks([])
        defer { stray.close() }
        stray.show(ModulePanelView(hub: rig.hub, module: "notes", panel: "main", style: panelStyle))
        rig.hub.panelOpened(.module(id: "notes", panel: "main"))
        await stray.render { stray.element(ModuleNotice.notLoaded.text) != nil }
        #expect(stray.elements.allSatisfy { $0.role != NSAccessibility.Role.button })
    }

    // A stopped module starts afresh once its last panel closes, so with two of them open the
    // notice says to close both, and with one left it's about that one.
    @Test func aStoppedModuleWithSeveralPanelsSaysToCloseThemAll() async throws {
        let rig = try HubRig(afterCode: crashOrDraw)
        defer { rig.remove() }
        let folder = try rig.moduleFolder(
            "ideas", panels: [("main", "Main"), ("side", "Side")], code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(ModulePanelView(hub: rig.hub, module: "ideas", panel: "main", style: panelStyle))
        let side = PanelID.module(id: "ideas", panel: "side")
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "hi" })
        for notice in [ModuleNotice.stoppedAgain, .stoppedOnUnknown] {
            rig.hub.panelOpened(side)
            rig.hub.sessions["ideas"]?.notice = notice
            await shown.render { shown.element(notice.text(panels: 2)) != nil }
            rig.hub.panelClosed(side)
            await shown.render { shown.element(notice.text) != nil }
            #expect(notice.text != notice.text(panels: 2))
        }
    }

    // A module whose code throws can run on with nothing in its panel. After 10 seconds the panel
    // offers a Reload, while the run goes on, and the notice goes once the module draws.
    @Test func aPanelLeftBlankOffersReload() async throws {
        let rig = try HubRig(afterCode: blankOrDraw)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "BLANK()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(ModulePanelView(hub: rig.hub, module: "ideas", panel: "main", style: panelStyle))
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        await shown.render { rig.hub.mirror(of: "ideas")?.generation == 1 }
        // Once the host has its code, the watchdog sleeps and so does the panel.
        #expect(await waitUntil { rig.fake.hasCode })
        #expect(await rig.clock.waitForSleepers(2))
        #expect(shown.element("Reload") == nil)
        rig.clock.advance(by: .seconds(10))
        await shown.render { shown.element(ModuleNotice.crashed.text) != nil }
        #expect(rig.hub.notice(of: "ideas") == nil)

        try rig.writeCode("draw()", in: folder)
        #expect(try #require(shown.element("Reload")).press())
        #expect(await rig.frames { rig.text() == "hi" })
        await shown.render { shown.element(ModuleNotice.crashed.text) == nil }
    }

    // The body the canvas gets: once it's in a window it draws the module, and a pick in its
    // Select reaches the host as an event line.
    @Test func aClickReachesTheHostAsAnEvent() async throws {
        let select =
            #"{"ops":[["create",1,"Panel",{"id":"main"}],["create",2,"Select",{"onChange":"#
            + #"{"$fn":8},"options":[{"label":"Apple","value":"a"},{"label":"Banana","#
            + #""value":"b"}],"value":"a"}],["append",1,2],["append",0,1]],"type":"batch"}"#
        let rig = try HubRig(afterCode: FakeModuleHost.lines([select]))
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        UITestApp.prepare()
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        let body = try #require(panels.body(for: mainPanel))
        #expect(panels.body(for: mainPanel) === body)
        expectEqual(body.identifier, FocusMark.control)
        let frame = NSRect(x: 0, y: 0, width: 560, height: 420)
        let window = BlockTestWindow(
            contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSView(frame: frame)
        body.frame = frame
        window.contentView?.addSubview(body)

        var menu: NSPopUpButton?
        #expect(
            await rig.frames {
                body.layoutSubtreeIfNeeded()
                menu = firstView(NSPopUpButton.self, in: body)
                return menu != nil
            })
        let picker = try #require(menu)
        picker.selectItem(at: 1)
        picker.sendAction(picker.action, to: picker.target)
        #expect(await waitUntil { rig.received(#"{"handler":8,"type":"event","value":"b"}"#) })

        // The canvas takes the body out of the window, then releases it, and the module stops.
        body.removeFromSuperview()
        panels.releaseBody(for: mainPanel)
        #expect(rig.hub.mirror(of: "ideas") == nil)
    }

    // Review Focus 5: a minimised frame hides a view around the body rather than taking it out
    // of the window. The host tells the hub, which detaches the module, and when the frame shows
    // again the body draws the tree as the shadow holds it, with the batch it missed.
    @Test func aHiddenBodyDetachesAndRedrawsWhenItShows() async throws {
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([HubRig.drawLine(text: "first")])
                + FakeModuleHost.waitForFile("go")
                + FakeModuleHost.lines([
                    #"{"ops":[["setText",3,"later"]],"type":"batch"}"#,
                    FakeModuleHost.logLine("sent"),
                ]))
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        UITestApp.prepare()
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        let body = try #require(panels.body(for: mainPanel))
        let frame = NSRect(x: 0, y: 0, width: 560, height: 420)
        let window = BlockTestWindow(
            contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSView(frame: frame)
        // The frame view around the body, as the canvas has one.
        let around = NSView(frame: frame)
        window.contentView?.addSubview(around)
        body.frame = frame
        around.addSubview(body)
        let session = try #require(rig.hub.sessions["ideas"])
        expectEqual(session.shown, [mainPanel])
        #expect(await rig.frames { rig.text() == "first" })

        around.isHidden = true
        #expect(await waitUntil { session.shown.isEmpty })
        #expect(!session.attached)
        // The detach reaches the runtime in a task, so the batch is only sent once it has.
        await session.screen?.value
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.log.values.contains("ideas: sent") })
        for _ in 0..<10 {
            rig.ticker.fire()
            try await Task.sleep(for: .milliseconds(10))
        }
        expectEqual(rig.text(), "first")

        around.isHidden = false
        #expect(await waitUntil { session.shown == [mainPanel] })
        #expect(await rig.frames { rig.text() == "later" })
        body.removeFromSuperview()
        #expect(session.shown.isEmpty)
        panels.releaseBody(for: mainPanel)
    }
}
