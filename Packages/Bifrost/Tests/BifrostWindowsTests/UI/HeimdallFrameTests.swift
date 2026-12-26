import AppKit
import BifrostChatTestSupport
import BifrostLook
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostWindows

// Heimdall's frame is the one place a module can't reach, so while Heimdall's panel is the active
// tab of a frame its top line is purple and its whole border is purple at 55 %, whether or not the
// frame is on top. On top its glow is purple rather than cyan, and the fill follows the focus like
// every other frame. Once another tab of the stack is active the frame looks like any other.
@MainActor
@Suite("Heimdall's frame", .serialized, .testTimeLimit, .tags(.window))
struct HeimdallFrameTests {
    private let strongEdge = TokenColour(r: 1, g: 1, b: 1, a: 0.3).cgColor

    private var dimAccent: CGColor {
        var accent = ThemeTokens.accent
        accent.a = 0.35
        return accent.cgColor
    }

    @Test func theHeimdallFrameIsPurpleOnlyWhileItsTabIsActive() throws {
        let f = CanvasFixture(settings: CanvasSettings(panelTransparency: 20))
        defer { f.close() }
        let heimdall = f.open("heimdall", at: rect(100, 100, 520, 520))
        let watchlist = f.open("watchlist", at: rect(700, 100, 400, 300))
        f.canvas.layoutSubtreeIfNeeded()

        // Behind the watchlist it keeps the purple line and border, with no glow and the fill of a
        // lower frame.
        func purple(_ id: FrameID, top: Bool) {
            let view = f.view(id)
            let fill =
                top ? ThemeTokens.panelFocus(transparency: 20) : ThemeTokens.panel(transparency: 20)
            expectEqual(view.look.fill, fill.cgColor)
            expectEqual(view.look.border, ThemeTokens.heimdallEdge.cgColor)
            expectEqual(view.look.topLine, ThemeTokens.heimdall.cgColor)
            expectEqual(view.look.glow, 0)
            expectEqual(view.heimdallGlowLayer.opacity, (top ? 1 : 0))
            expectEqual(view.heimdallGlowFrame, view.glowFrame)
        }
        func plain(_ id: FrameID, top: Bool) {
            let view = f.view(id)
            expectEqual(view.look.border, (top ? strongEdge : ThemeTokens.panelEdge.cgColor))
            expectEqual(view.look.topLine, (top ? ThemeTokens.accent.cgColor : dimAccent))
            expectEqual(view.look.glow, (top ? 1 : 0))
            expectEqual(view.heimdallGlowLayer.opacity, 0)
        }
        purple(heimdall, top: false)
        plain(watchlist, top: true)
        #expect(f.view(heimdall).heimdallGlowFrame.width > 0)

        // On top it has the focus fill and the purple glow, never the cyan one.
        f.model.apply(.focus(heimdall))
        purple(heimdall, top: true)
        plain(watchlist, top: false)

        // Stacked under the watchlist's tab it's an ordinary frame, and purple again once
        // Heimdall's tab is active.
        f.model.apply(.stack(watchlist, onto: heimdall))
        let stack = try #require(f.model.layout.frame(of: .heimdall))
        expectEqual(stack.panels.count, 2)
        f.model.apply(.activate(panel("watchlist")))
        expectEqual(f.model.layout.frame(of: .heimdall)?.active, panel("watchlist"))
        plain(stack.id, top: true)
        f.model.apply(.activate(.heimdall))
        purple(stack.id, top: true)
    }
}
