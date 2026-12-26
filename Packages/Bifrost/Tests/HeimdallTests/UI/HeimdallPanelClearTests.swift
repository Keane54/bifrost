import AppKit
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import SwiftUI
import Testing

@testable import Heimdall

// The offer to clear a module's stored data in Heimdall's panel. The panel's own tests keep their
// helpers private, so this file has its own small desk, panel and style, on a manual clock that
// times how long the offer has shown.

@MainActor
private func panelStyle() -> PanelStyle {
    PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: ThemeTokens.defaultTransparency)
}

@MainActor
private final class ClearPanel {
    let clock = ManualClock()
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("bifrost-heimdall-\(UUID().uuidString)"))
    private(set) var desk: HeimdallDesk!
    private(set) var panels: HeimdallPanels!

    init() {
        desk = HeimdallDesk(
            limits: .standard, clock: clock, roots: { [] },
            startSession: { _, _ in .failure(.startGaveNoId) }, recordSession: { _ in },
            open: {},
            // Closing Heimdall's panel releases its body, as the canvas does.
            close: { [unowned self] in self.panels.releaseBody(for: .heimdall) },
            refusesFolder: { _, _ in true })
        panels = HeimdallPanels(
            desk: desk, style: { panelStyle() }, chooseFolder: { nil }, home: "/Users/test",
            clock: clock, pasteboard: pasteboard)
    }

    func end() { pasteboard.releaseGlobally() }

    // Offers in a task of its own, as the core does, and comes back once it's on the desk.
    func offer(_ ask: ClearDataAsk) async -> Task<Bool, Never> {
        let desk = desk!
        let held = desk.held
        let task = Task { await desk.offerClear(ask) }
        await waitUntil { desk.held == held + 1 }
        return task
    }
}

private let ideas = ClearDataAsk(
    module: "ideas", moduleName: "Ideas", source: "/Users/test/code/ideas-module/dist",
    permission: .slackRead)

// The panel's Return key, as the window gets it.
@MainActor
private func returnKey(in window: NSWindow) throws -> NSEvent {
    try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
}

extension HeimdallPanelTests {
    // The offer shows the approved texts word for word, with the module's id and where it came
    // from under the heading, and the folder as the panel shows it.
    @Test func theClearOfferShowsItsTexts() async throws {
        expectEqual(ClearDataView.heading("Ideas"), "Clear Ideas's stored data?")
        expectEqual(
            ClearDataView.intro("Ideas"),
            "Ideas may have saved messages from Slack. Clearing deletes everything it "
                + "stored, settings included.")
        expectEqual(ClearDataView.keep, "Keep")
        expectEqual(ClearDataView.clear, "Clear data")
        let rig = ClearPanel()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ClearDataDetails(
                ask: ideas, source: rig.panels.shown(folder: ideas.source), style: panelStyle()))
        await shown.render { shown.element("Clear Ideas's stored data?") != nil }
        #expect(shown.element("ideas \u{00B7} ~/code/ideas-module/dist") != nil)
        #expect(
            shown.element(
                "Ideas may have saved messages from Slack. Clearing deletes everything it "
                    + "stored, settings included.") != nil)
    }

    // Keep and Clear data each answer the desk once the offer has shown long enough for a click
    // to count, so the second click of a double-click clears nothing. Clear data isn't the
    // default button, so Return clears nothing either.
    @Test func keepAndClearDataAnswerTheDesk() async throws {
        let rig = ClearPanel()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        let kept = await rig.offer(ideas)
        let first = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(ClearDataView.keep) != nil && rig.panels.seenItem == first
        }
        #expect(try #require(shown.element(ClearDataView.clear)).press())
        expectEqual(rig.desk.current?.id, first)
        rig.clock.advance(by: HeimdallPanels.settle)
        _ = shown.window.performKeyEquivalent(with: try returnKey(in: shown.window))
        await shown.render { true }
        expectEqual(rig.desk.current?.id, first)
        #expect(try #require(shown.element(ClearDataView.keep)).press())
        #expect(rig.desk.current == nil)
        #expect(!(await ended(kept)))

        let cleared = await rig.offer(ideas)
        let second = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(ClearDataView.clear) != nil && rig.panels.seenItem == second
        }
        rig.clock.advance(by: HeimdallPanels.settle)
        #expect(try #require(shown.element(ClearDataView.clear)).press())
        #expect(rig.desk.current == nil)
        #expect(await ended(cleared))
    }

    // Closing Heimdall's panel while the offer shows keeps the data.
    @Test func closingThePanelKeepsTheData() async throws {
        let rig = ClearPanel()
        defer { rig.end() }
        let offer = await rig.offer(ideas)
        _ = rig.panels.body(for: .heimdall)
        rig.panels.releaseBody(for: .heimdall)
        #expect(rig.desk.current == nil)
        #expect(!(await ended(offer)))
    }
}
