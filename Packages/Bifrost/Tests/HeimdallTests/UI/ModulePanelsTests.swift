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

@MainActor
private func panelStyle() -> PanelStyle {
    PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: ThemeTokens.defaultTransparency)
}

// The fake crashes when its code line holds CRASH, and draws "hi" otherwise.
private let crashOrDraw =
    "if (index($line, 'CRASH') >= 0) { exit 1; } "
    + FakeModuleHost.lines([HubRig.drawLine(text: "hi")])

// A module's call line, as the host sends it.
private func callLine(_ id: Int, _ name: String, _ args: String) -> String {
    #"{"args":\#(args),"id":\#(id),"name":"\#(name)","type":"call"}"#
}

// The fake asks for two module jobs, which wait for Refresh as the module has no llm-jobs-auto.
private let twoJobs = FakeModuleHost.lines([
    callLine(1, "llm.job", #"{"prompt":"Sum up"}"#),
    callLine(2, "llm.job", #"{"prompt":"Sum up again"}"#),
])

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
@Suite("Module panels", .testTimeLimit, .tags(.window, .realProcess))
struct ModulePanelsTests {
    init() throws { try TestSandbox.require() }

    // A loaded module's panel has the title from its manifest, its tier badge before the Dev
    // badge, and Refresh in its title bar.
    @Test func aModulePanelHasItsTierAndDevBadges() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let folder = try rig.moduleFolder(
            "ideas", panels: [("main", "Ideas"), ("side", "Side")], code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        #expect(panels.title(for: mainPanel) == "Ideas")
        #expect(panels.title(for: .module(id: "ideas", panel: "side")) == "Side")
        #expect(panels.titleBadges(for: mainPanel) == ["Standard", "Dev"])
        #expect(panels.titleAction(for: mainPanel)?.label == "Refresh")
        // A panel of a module that isn't loaded keeps the canvas's own title, Module, and has no
        // badge or action.
        let stray = PanelID.module(id: "notes", panel: "main")
        #expect(panels.title(for: stray) == nil)
        #expect(panels.titleBadges(for: stray) == [])
        #expect(panels.titleAction(for: stray) == nil)
        // So does a loaded module's panel once Developer mode is off.
        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        #expect(panels.title(for: mainPanel) == nil)
        #expect(panels.titleBadges(for: mainPanel) == [])
        #expect(panels.titleAction(for: mainPanel) == nil)
        // Every other panel is another part's.
        #expect(panels.body(for: .settings) == nil)
        #expect(panels.title(for: .settings) == nil)
        #expect(panels.titleBadges(for: .settings) == [])
        #expect(panels.titleAction(for: .settings) == nil)
    }

    // Refresh shows how many of the module's jobs wait for it, in the strong look while any do.
    @Test func refreshReadsTheWaitingCount() async throws {
        let rig = try HubRig(afterCode: twoJobs)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.jobs], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        let panels = ModulePanels(hub: hub, style: panelStyle)
        let idle = try #require(panels.titleAction(for: mainPanel))
        #expect(idle.label == "Refresh")
        #expect(!idle.strong)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.waiting("ideas") == 2 })
        let waiting = try #require(panels.titleAction(for: mainPanel))
        #expect(waiting.label == "Refresh \u{00B7} 2 waiting")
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
        let action = try #require(panels.titleAction(for: mainPanel))
        action.run()
        #expect(hub.waiting("ideas") == 0)
        #expect(panels.titleAction(for: mainPanel)?.label == "Refresh")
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
        #expect(await rig.hub.load(folder: folder) == nil)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(ModulePanelView(hub: rig.hub, module: "ideas", panel: "main", style: panelStyle))
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        await shown.render { shown.element(ModuleNotice.crashed.text) != nil }
        let reload = try #require(shown.element("Reload"))
        #expect(reload.role == NSAccessibility.Role.button)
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

    // The body the canvas gets: once it's in a window it draws the module, and a pick in its
    // Select reaches the host as an event line.
    @Test func aClickReachesTheHostAsAnEvent() async throws {
        let select =
            #"{"ops":[["create",1,"Panel",{"id":"main"}],["create",2,"Select",{"onChange":"#
            + #"{"$fn":8},"options":[{"label":"Apple","value":"a"},{"label":"Banana","#
            + #""value":"b"}],"value":"a"}],["append",1,2],["append",0,1]],"type":"batch"}"#
        let rig = try HubRig(afterCode: FakeModuleHost.lines([select]))
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        UITestApp.prepare()
        let panels = ModulePanels(hub: rig.hub, style: panelStyle)
        let body = try #require(panels.body(for: mainPanel))
        #expect(panels.body(for: mainPanel) === body)
        #expect(body.identifier == FocusMark.control)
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
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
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
        #expect(session.shown == [mainPanel])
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
        #expect(rig.text() == "first")

        around.isHidden = false
        #expect(await waitUntil { session.shown == [mainPanel] })
        #expect(await rig.frames { rig.text() == "later" })
        body.removeFromSuperview()
        #expect(session.shown.isEmpty)
        panels.releaseBody(for: mainPanel)
    }
}
