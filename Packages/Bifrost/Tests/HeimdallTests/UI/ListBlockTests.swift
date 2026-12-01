import BifrostLook
import BifrostTestSupport
import SwiftUI
import Testing

@testable import Heimdall

@MainActor
@Suite("List block", .tags(.window))
struct ListBlockTests {
    // A module can hang thousands of rows on one List, and the list should only build the ones
    // a 560 by 420 panel shows, which is about 20 lines of text.
    @Test func aListBuildsOnlyVisibleRows() async throws {
        var blocks: [ScreenOp] = [.create(2, .list, [:])]
        for row in 0..<1_000 {
            let id = 3 + row * 2
            blocks += textBlock(id, .text, ["Row \(row)"])
            blocks.append(.place(parent: 2, child: id, before: nil))
        }
        let shown = ShownBlocks(panelHolding(blocks, top: [2]), width: 560, height: 420)
        defer { shown.close() }
        let panel = try #require(shown.mirror.panel("main"))
        let style = PanelStyle(
            metrics: CanvasMetrics(interfaceScale: 100),
            transparency: ThemeTokens.defaultTransparency)
        shown.show(PanelContentView(panel: panel, style: style, limits: .standard))
        await shown.render { shown.rowsAppeared > 0 }
        // A few more layout turns, so any row the list was going to build has had its chance.
        for _ in 0..<10 {
            shown.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(shown.rowsAppeared < 100)
    }
}
