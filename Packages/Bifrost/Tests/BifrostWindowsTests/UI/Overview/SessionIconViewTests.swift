import AppKit
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostLook
@testable import BifrostWindows

// The icon of a session in the Watchlist and in Selected Item.
@Suite("session icon", .tags(.window))
@MainActor
struct SessionIconViewTests {
    init() { UITestApp.prepare() }

    private func icon(_ row: SessionRow, app: AppIcon? = nil) -> SessionIconView {
        let view = SessionIconView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        view.show(SessionIconLook(row: row, appIcon: app))
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test func theGlyphSaysWhatKindItIs() {
        let owned = icon(SessionRow.test())
        expectEqual(owned.look?.glyph, .mark)
        expectEqual(owned.accessibilityLabel(), "Owned session")
        // An external one with no app icon has the terminal glyph.
        let external = icon(SessionRow.test(kind: .external))
        expectEqual(external.look?.glyph, .terminal)
        expectEqual(external.look?.title, "External session")
        // A parked one has the mark in the parked colour, also an external one.
        let parked = icon(SessionRow.test(kind: .external, state: .parked))
        expectEqual(parked.look?.glyph, .mark)
        expectEqual(parked.glyphView.contentTintColor, ThemeTokens.parked.nsColor)
        expectEqual(parked.look?.title, "Parked session")
        // The icon of a terminal app keeps its own colours and has the name of the app.
        let image = NSImage(size: NSSize(width: 32, height: 32))
        let term = AppIcon(image: image, name: "Example Term")
        let app = icon(SessionRow.test(kind: .external), app: term)
        #expect(app.glyphView.image === image)
        #expect(app.glyphView.contentTintColor == nil)
        expectEqual(app.look?.title, "Example Term")
    }

    // An owned row that an app shows has the icon of that app in place of the mark: the icon of
    // Bifrost for a chat window, or the icon of a terminal app for a claude attach client. A
    // parked row keeps the mark, also with an app icon.
    @Test func anOwnedRowShowsTheIconOfItsApp() {
        let image = NSImage(size: NSSize(width: 32, height: 32))
        let bifrost = AppIcon(image: image, name: SessionAppIcons.bifrostName)
        let inChat = icon(SessionRow.test(), app: bifrost)
        expectEqual(inChat.look?.glyph, .app(image))
        expectEqual(inChat.look?.title, "Bifrost")
        #expect(inChat.glyphView.contentTintColor == nil)
        let warp = AppIcon(image: image, name: "Warp")
        expectEqual(icon(SessionRow.test(), app: warp).look?.title, "Warp")
        let parked = icon(SessionRow.test(state: .parked), app: warp)
        expectEqual(parked.look?.glyph, .mark)
        expectEqual(parked.look?.title, "Parked session")
    }
}
