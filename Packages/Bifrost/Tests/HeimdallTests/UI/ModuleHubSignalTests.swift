import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The panels and focus signals the hub sends, on real runtimes and the fake host. Lines leave a
// runtime in the order they're offered, so a test that needs to know nothing more came sends a
// refresh after it as a barrier: once that arrives, anything offered before it has too.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let sidePanel = PanelID.module(id: "ideas", panel: "side")
private let twoPanels = [("main", "Ideas"), ("side", "Side")]
private let refreshLine = #"{"name":"refresh","type":"signal","value":null}"#

private func panelsLine(_ ids: [String]) -> String {
    let list = ids.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"name":"panels","type":"signal","value":[\#(list)]}"#
}

private func focusLine(_ panel: String) -> String {
    #"{"name":"focus","type":"signal","value":"\#(panel)"}"#
}

// Sends what the notes module's host reads after its code line to notes.jsonl, so a test can tell
// its lines from the ideas module's, which stay in received.jsonl.
private let splitNotes = #"""
    if (index($line, 'notes()') >= 0) {
        open($received, '>>', "$folder/notes.jsonl") or die "notes: $!";
        select((select($received), $| = 1)[0]);
    }
    """#

extension HubRig {
    // Every whole line in the file of the test's folder: received.jsonl holds what the ideas
    // module's host read, and notes.jsonl what the notes module's did (splitNotes).
    fileprivate func lines(_ file: String = "received.jsonl") -> [String] {
        guard let data = FileManager.default.contents(atPath: folder.appending(file)) else {
            return []
        }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        lines.removeLast()
        return lines
    }

    // The panels and focus lines in the file, in the order they came.
    fileprivate func signals(_ file: String = "received.jsonl") -> [String] {
        lines(file).filter {
            $0.hasPrefix(#"{"name":"panels""#) || $0.hasPrefix(#"{"name":"focus""#)
        }
    }

    // Sends the module a refresh and waits for it to reach the file.
    fileprivate func barrier(_ id: String = "ideas", file: String = "received.jsonl") async
        -> Bool
    {
        let before = lines(file).filter { $0 == refreshLine }.count
        hub.refresh(id)
        return await waitUntil { lines(file).filter { $0 == refreshLine }.count == before + 1 }
    }
}

@MainActor
@Suite("Module hub, signals", .testTimeLimit, .tags(.realProcess))
struct ModuleHubSignalTests {
    init() throws { try TestSandbox.require() }

    // The list is in the manifest's order, whatever order the panels opened in.
    @Test func aSecondPanelSendsTheNewList() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.load(folder: folder) == nil)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["side"])) })
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        #expect(rig.signals() == [panelsLine(["side"]), panelsLine(["main", "side"])])
    }

    // Both panels open in one turn, so the start sends the two of them once.
    @Test func closingOneSendsTheSmallerList() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelClosed(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["side"])) })
        #expect(rig.signals() == [panelsLine(["main", "side"]), panelsLine(["side"])])
    }

    // A minimised panel keeps its body, so it's still open, before the start and after it.
    @Test func aMinimisedPanelStillCounts() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        hub.panelShown(mainPanel, true)
        hub.panelShown(sidePanel, false)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelShown(mainPanel, false)
        #expect(await rig.barrier())
        #expect(rig.signals() == [panelsLine(["main", "side"])])
    }

    // Two modules with a panel of the same name, so only the host a line reached tells which
    // module it went to.
    @Test func focusGoesToTheModuleOfTheFocusedPanel() async throws {
        let rig = try HubRig(afterCode: splitNotes)
        defer { rig.remove() }
        let hub = rig.hub
        let notesPanel = PanelID.module(id: "notes", panel: "main")
        #expect(await hub.load(folder: try rig.moduleFolder("ideas", code: "ideas()")) == nil)
        let notes = try rig.moduleFolder("notes", id: "notes", code: "notes()")
        #expect(await hub.load(folder: notes) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(notesPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        #expect(await waitUntil { rig.lines("notes.jsonl").contains(panelsLine(["main"])) })

        hub.panelFocused(notesPanel)
        #expect(await waitUntil { rig.lines("notes.jsonl").contains(focusLine("main")) })
        // Nothing goes for no panel or a panel that isn't a module's.
        hub.panelFocused(nil)
        hub.panelFocused(.eventLog)
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        #expect(await rig.barrier())
        #expect(await rig.barrier("notes", file: "notes.jsonl"))
        #expect(rig.signals() == [panelsLine(["main"]), focusLine("main")])
        #expect(rig.signals("notes.jsonl") == [panelsLine(["main"]), focusLine("main")])
    }

    @Test func theSameFocusTwiceSendsOnce() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        hub.panelFocused(mainPanel)
        hub.panelFocused(mainPanel)
        #expect(await rig.barrier())
        #expect(rig.signals() == [panelsLine(["main"]), focusLine("main")])
    }

    // A closed panel can't keep the focus, so the same panel opened and focused again tells the
    // module again.
    @Test func aPanelThatClosesLetsGoOfTheFocus() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelFocused(sidePanel)
        hub.panelClosed(sidePanel)
        hub.panelOpened(sidePanel)
        hub.panelFocused(sidePanel)
        #expect(await rig.barrier())
        #expect(
            rig.signals() == [
                panelsLine(["main", "side"]), focusLine("side"), panelsLine(["main"]),
                panelsLine(["main", "side"]), focusLine("side"),
            ])
    }

    // A paused module's host has gone, so the focus has nowhere to go. The notice comes once the
    // host has been reaped, so nothing can reach the file after it.
    @Test func focusOfAPausedModuleSendsNothing() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([HubRig.badLine]))
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.notice(of: "ideas") == .paused })
        hub.panelFocused(mainPanel)
        hub.windowKey(false)
        hub.windowKey(true)
        #expect(hub.notice(of: "ideas") == .paused)
        // The bad batch can end the host before it reads the panels line, so only the focus is
        // looked for.
        #expect(!rig.signals().contains(focusLine("main")))
    }

    // A panel that opens usually takes the focus before its module's code line, so the focus is
    // owed to the run and comes straight after the list it's about.
    @Test func aFocusBeforeTheStartComesAfterThePanels() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        #expect(await rig.barrier())
        #expect(rig.signals() == [panelsLine(["main"]), focusLine("main")])
    }

    // A Reload makes a new runtime for the same focused panel, which hears the focus again.
    @Test func aReloadTellsTheFocusAgain() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        try rig.writeCode("draw(2)", in: folder)
        #expect(await hub.reload("ideas") == nil)
        #expect(await waitUntil { rig.signals().count == 4 })
        #expect(await rig.barrier())
        #expect(
            rig.signals() == [
                panelsLine(["main"]), focusLine("main"), panelsLine(["main"]), focusLine("main"),
            ])
    }

    // A host that has stopped reading fills the outbox, which turns the focus away, so it's owed
    // and goes ahead of the next signal once there's room. A focus that has gone by then isn't
    // sent at all.
    @Test(arguments: [false, true])
    func aFocusTheOutboxTurnedAwayGoesLater(focusGone: Bool) async throws {
        var limits = ModuleLimits.standard
        limits.outboxLines = 2
        let rig = try HubRig(afterCode: FakeModuleHost.waitForFile("go"), limits: limits)
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.fake.hasCode })
        let runtime = try #require(hub.sessions["ideas"]?.runtime)
        // Each event is most of a line, so a few of them fill the pipe and then the outbox.
        let big = WireValue.string(String(repeating: "a", count: 60_000))
        var sent = 0
        while sent < 50, runtime.send(ModuleEvent(handler: sent + 1, value: big)) { sent += 1 }
        #expect(sent < 50)
        hub.panelFocused(mainPanel)
        if focusGone { hub.panelFocused(nil) }
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.lines().count >= 2 + sent })
        #expect(await rig.barrier())
        #expect(rig.signals() == [panelsLine(["main"])] + (focusGone ? [] : [focusLine("main")]))
        if !focusGone { #expect(rig.lines().suffix(2) == [focusLine("main"), refreshLine]) }
    }

    // While the window isn't key a new focus waits, and the window coming back sends it, as it
    // does the same focus again after a switch away.
    @Test func windowKeySendsFocusAgain() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelFocused(mainPanel)
        hub.windowKey(false)
        hub.panelFocused(sidePanel)
        #expect(await rig.barrier())
        #expect(rig.signals() == [panelsLine(["main", "side"]), focusLine("main")])
        hub.windowKey(true)
        hub.windowKey(true)
        hub.windowKey(false)
        hub.windowKey(true)
        #expect(await rig.barrier())
        #expect(
            rig.signals() == [
                panelsLine(["main", "side"]), focusLine("main"), focusLine("side"),
                focusLine("side"),
            ])
    }

    // Sample mode only changes where the calls go, so the signals reach the module as ever.
    @Test func theSignalsReachASampleModule() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        try Data(#"{"version":1}"#.utf8).write(to: folder.appending(path: SampleData.fileName))
        #expect(await hub.load(folder: folder) == nil)
        hub.setSampleData(true, for: "ideas")
        #expect(hub.entry("ideas")?.sampleData == true)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        #expect(hub.notice(of: "ideas") == nil)
    }
}
