import AppKit
import BifrostLook
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostWindows

// A panel part can give its panel's title and the badges after it, so a module panel shows the
// title from its manifest and a "Dev" badge. The badges sit right after the title or the tabs,
// before the lock, and they follow the active tab. The tests go through the hub and the canvas,
// as the app does. Each test has its own window, which is never ordered front.
@MainActor
@Suite("title badges", .serialized, .tags(.window))
struct TitleBadgeTests {
    private static let cards = PanelID.module(id: "cards", panel: "main")
    private static let notes = PanelID.module(id: "notes", panel: "main")

    // A part that makes the module panels and gives a title and a badge only for the cards
    // panel, as the part of a dev module will.
    @MainActor
    private final class ModulePart: PanelBodiesPart {
        private var bodies: [PanelID: NSView] = [:]
        var cardsTitle = "Cards"

        func body(for panel: PanelID) -> NSView? {
            guard panel.kind == .module else { return nil }
            if let view = bodies[panel] { return view }
            let view = NSView()
            bodies[panel] = view
            return view
        }

        func title(for panel: PanelID) -> String? {
            panel == TitleBadgeTests.cards ? cardsTitle : nil
        }

        func titleBadges(for panel: PanelID) -> [String] {
            panel == TitleBadgeTests.cards ? ["Dev"] : []
        }

        func releaseBody(for panel: PanelID) { bodies[panel] = nil }
    }

    // A later part that gives a title and a badge for every panel but makes no body.
    @MainActor
    private final class NamingPart: PanelBodiesPart {
        func body(for panel: PanelID) -> NSView? { nil }
        func title(for panel: PanelID) -> String? { "Named later" }
        func titleBadges(for panel: PanelID) -> [String] { ["Later"] }
        func releaseBody(for panel: PanelID) {}
    }

    // A canvas of 1200 by 800 points at the scale 100 with the hub of the app: the module part
    // and no session rows. The layout model gives each change to the canvas, as the shell does.
    @MainActor
    private final class Canvas {
        let model = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1, h: 1)))
        let part = ModulePart()
        let hub: PanelBodiesHub
        let canvas: CanvasView
        let window: NSWindow

        init() {
            UITestApp.prepare()
            hub = PanelBodiesHub(parts: [part], look: PanelLook(), rows: { [] })
            canvas = CanvasView(model: model, bodies: hub, settings: CanvasSettings())
            let rect = NSRect(x: 0, y: 0, width: 1200, height: 800)
            window = NSWindow(
                contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            model.onChange = { [canvas] change in canvas.modelChanged(change) }
            canvas.frame = rect
            window.contentView = canvas
        }

        // Open a panel in a new frame. The result is the frame.
        func open(_ panel: PanelID) throws -> FrameID {
            model.apply(.open(panel))
            return try #require(model.layout.frame(of: panel)).id
        }

        // The view of a frame, laid out.
        func view(_ id: FrameID) throws -> FrameView {
            canvas.layoutSubtreeIfNeeded()
            return try #require(canvas.frameView(id))
        }

        func close() { window.close() }
    }

    // A frame in the coordinates of the title bar.
    private func place(_ view: NSView, in bar: TitleBarView) -> CGRect {
        bar.convert(view.bounds, from: view)
    }

    // The rect of the title's text in the coordinates of the title bar. A text field draws its
    // text inside its alignment rect.
    private func text(of bar: TitleBarView) throws -> CGRect {
        let label = try #require(bar.titleLabel)
        return bar.convert(label.alignmentRect(forFrame: label.frame), from: label.superview)
    }

    // The first part that gives a title wins over the later parts and over PanelTitle. Every
    // other panel keeps the title of PanelTitle, a module panel that the part doesn't name too.
    @Test func aPartsTitleWinsOverTheFallback() throws {
        let f = Canvas()
        defer { f.close() }
        expectEqual(f.hub.title(for: Self.cards), "Cards")
        expectEqual(f.hub.title(for: Self.notes), "Module")
        expectEqual(f.hub.title(for: panel("settings")), "Settings")
        let bar = try f.view(f.open(Self.cards)).titleBar
        expectEqual(bar.titleLabel?.stringValue, "Cards")
        let joined = PanelBodiesHub(
            parts: [ModulePart(), NamingPart()], look: PanelLook(), rows: { [] })
        expectEqual(joined.title(for: Self.cards), "Cards")
        expectEqual(joined.titleBadges(for: Self.cards), ["Dev"])
        expectEqual(joined.title(for: panel("settings")), "Named later")
    }

    // The badge sits one gap after the title's own width, and the space after it takes the rest
    // of the room, up to the lock. It's text size 10 in the text colour on the hover fill, with
    // a corner radius of 3 and a line of 14 inside insets of 5 by 1, all in layout units.
    @Test func theActivePanelsBadgesShowAfterTheTitle() throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(Self.cards)
        f.model.apply(.lock(id, true))
        let bar = try f.view(id).titleBar
        expectEqual(f.hub.titleBadges(for: Self.cards), ["Dev"])
        expectEqual(bar.badgeViews.map(\.text), ["Dev"])
        let badge = try #require(bar.badgeViews.first)
        let shown = place(badge, in: bar)
        let textEnd = try text(of: bar).maxX
        #expect(abs(shown.minX - (textEnd + TitleBarView.textInset + TitleBarView.spacing)) <= 0.5)
        #expect(shown.maxX + TitleBarView.spacing < place(bar.lockView, in: bar).minX)
        #expect(abs(shown.midY - TitleBarView.height / 2) <= 0.5)
        expectEqual(badge.font.pointSize, 10)
        expectEqual(badge.attributes[.foregroundColor] as? NSColor, ThemeTokens.text.nsColor)
        expectEqual(badge.layer?.backgroundColor, ThemeTokens.hover.cgColor)
        expectEqual(badge.layer?.cornerRadius, 3)
        expectEqual(badge.bounds.height, 16)
        expectEqual(badge.textOrigin.x, 5)
        // At the scale 150, each size is half as big again.
        bar.apply(metrics: CanvasMetrics(interfaceScale: 150), transparency: 15)
        bar.layoutSubtreeIfNeeded()
        expectEqual(badge.font.pointSize, 15)
        expectEqual(badge.layer?.cornerRadius, 4.5)
        expectEqual(badge.bounds.height, 24)
        expectEqual(badge.textOrigin.x, 7.5)
    }

    // The capitals of the badge's text sit in the middle of its height as drawn, within half a
    // layout unit, at the scale 100 and 150. "Dev" has no descender, so its ink runs from the
    // cap height down to the baseline, and the ink's height shows the rows are the glyphs.
    @Test(arguments: [100, 150])
    func theBadgeTextIsCentredAsDrawn(scale: Int) throws {
        UITestApp.prepare()
        let metrics = CanvasMetrics(interfaceScale: scale)
        let badge = TitleBadgeView(text: "Dev")
        badge.apply(metrics: metrics)
        let rect = NSRect(origin: .zero, size: badge.intrinsicContentSize)
        let window = SnapshotWindow(
            contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = badge
        badge.layoutSubtreeIfNeeded()
        expectEqual(badge.bounds.height, metrics.points(16))
        let rep = try #require(badge.bitmapImageRepForCachingDisplay(in: badge.bounds))
        badge.cacheDisplay(in: badge.bounds, to: rep)
        let inked = (0..<rep.pixelsHigh).filter { y in
            (0..<rep.pixelsWide).contains { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        let top = try #require(inked.first)
        let bottom = try #require(inked.last)
        let pixels = CGFloat(rep.pixelsHigh) / badge.bounds.height
        let capHeight = badge.font.capHeight
        #expect(abs(CGFloat(bottom + 1 - top) / pixels - capHeight) <= 1)
        let centre = CGFloat(top + bottom + 1) / 2 / pixels
        #expect(abs(centre - badge.bounds.midY) <= metrics.points(0.5))
    }

    // On a narrow locked frame, a long title gives way so the badge stays clear of the lock and
    // the buttons, and so do the tabs of a stack with the module panel active.
    @Test func theBadgeStaysClearOfTheLockOnANarrowFrame() throws {
        let f = Canvas()
        defer { f.close() }
        f.part.cardsTitle = String(repeating: "Card title", count: 6)
        let id = try f.open(Self.cards)
        f.model.apply(.setRect(id, rect(100, 100, 220, 300)))
        f.model.apply(.lock(id, true))
        let bar = try f.view(id).titleBar
        let badge = try #require(bar.badgeViews.first)
        let lock = place(bar.lockView, in: bar)
        #expect(place(badge, in: bar).maxX + TitleBarView.spacing <= lock.minX + 0.5)
        let title = try #require(bar.titleLabel?.superview)
        #expect(place(title, in: bar).width < title.intrinsicContentSize.width)
        // A stack of two tabs with the module panel active.
        f.model.apply(.lock(id, false))
        let other = try f.open(panel("settings"))
        f.model.apply(.stack(other, onto: id))
        let stack = try #require(f.model.layout.frame(of: Self.cards)).id
        f.model.apply(.activate(Self.cards))
        f.model.apply(.setRect(stack, rect(100, 100, 220, 300)))
        f.model.apply(.lock(stack, true))
        let tabs = try f.view(stack).titleBar
        expectEqual(tabs.tabViews.count, 2)
        let tabBadge = try #require(tabs.badgeViews.first)
        let tabLock = place(tabs.lockView, in: tabs)
        #expect(place(tabBadge, in: tabs).maxX + TitleBarView.spacing <= tabLock.minX + 0.5)
        let strip = place(tabs.tabStrip, in: tabs)
        #expect(strip.width < tabs.tabStrip.intrinsicContentSize.width)
        #expect(place(tabBadge, in: tabs).minX >= strip.maxX + TitleBarView.spacing - 0.5)
    }

    // On a locked frame as narrow as a frame can be, the badge still shows at its full width
    // between a long title and the lock, as the title gives way, and so does a stack's badge
    // after its tabs.
    @Test func theBadgeShowsWholeOnTheNarrowestFrame() throws {
        let f = Canvas()
        defer { f.close() }
        f.part.cardsTitle = String(repeating: "Card title", count: 6)
        let width = Geometry.minSize.w
        let id = try f.open(Self.cards)
        f.model.apply(.setRect(id, rect(100, 100, width, 300)))
        f.model.apply(.lock(id, true))
        expectEqual(f.model.layout.frame(of: Self.cards)?.rect.w, width)
        let bar = try f.view(id).titleBar
        let title = try #require(bar.titleLabel?.superview)
        expectWholeBadge(in: bar, after: place(title, in: bar))
        f.model.apply(.lock(id, false))
        let other = try f.open(panel("settings"))
        f.model.apply(.stack(other, onto: id))
        let stack = try #require(f.model.layout.frame(of: Self.cards)).id
        f.model.apply(.activate(Self.cards))
        f.model.apply(.setRect(stack, rect(100, 100, width, 300)))
        f.model.apply(.lock(stack, true))
        let tabs = try f.view(stack).titleBar
        expectWholeBadge(in: tabs, after: place(tabs.tabStrip, in: tabs))
    }

    // The bar's first badge has its own full width, sits one gap after the part before it, and
    // leaves at least a gap before the lock.
    private func expectWholeBadge(
        in bar: TitleBarView, after part: CGRect,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard let badge = bar.badgeViews.first else {
            Issue.record("The bar shows no badge.", sourceLocation: sourceLocation)
            return
        }
        let shown = place(badge, in: bar)
        let lock = place(bar.lockView, in: bar)
        let gap = TitleBarView.spacing
        let full = badge.intrinsicContentSize.width
        #expect(abs(shown.width - full) <= 0.5, sourceLocation: sourceLocation)
        #expect(shown.minX >= part.maxX + gap - 0.5, sourceLocation: sourceLocation)
        #expect(shown.maxX + gap <= lock.minX + 0.5, sourceLocation: sourceLocation)
    }

    // A panel with no badge shows none, and its title takes the room up to the buttons, as it
    // did before badges.
    @Test func aPanelWithNoBadgeShowsNone() throws {
        let f = Canvas()
        defer { f.close() }
        for shown in [Self.notes, panel("settings")] {
            let bar = try f.view(f.open(shown)).titleBar
            #expect(bar.badgeViews.isEmpty)
            let end = place(bar.menuButton, in: bar).minX - TitleBarView.spacing
            let textEnd = try text(of: bar).maxX
            #expect(abs(textEnd - (end - TitleBarView.textInset)) <= 0.5)
        }
    }

    // In a stack, the badges are the active panel's: they show after the last tab while the
    // module panel is active, and go when another tab is. The tabs then take the room again.
    @Test func theBadgeFollowsTheActiveTab() throws {
        let f = Canvas()
        defer { f.close() }
        let a = try f.open(Self.cards)
        let b = try f.open(panel("settings"))
        f.model.apply(.stack(b, onto: a))
        let id = try #require(f.model.layout.frame(of: Self.cards)).id
        f.model.apply(.activate(Self.cards))
        let bar = try f.view(id).titleBar
        expectEqual(bar.tabViews.count, 2)
        let badge = try #require(bar.badgeViews.first)
        expectEqual(badge.text, "Dev")
        let last = try #require(bar.tabViews.last)
        let after = place(last, in: bar).maxX + TitleBarView.spacing
        #expect(abs(place(badge, in: bar).minX - after) <= 0.5)
        f.model.apply(.activate(panel("settings")))
        f.canvas.layoutSubtreeIfNeeded()
        #expect(bar.badgeViews.isEmpty)
        let end = place(bar.menuButton, in: bar).minX - TitleBarView.spacing
        #expect(abs(place(bar.tabStrip, in: bar).maxX - end) <= 0.5)
        f.model.apply(.activate(Self.cards))
        expectEqual(bar.badgeViews.map(\.text), ["Dev"])
    }

    // VoiceOver reads the badge after the title and before the lock, as static text, and the
    // frame lists it with its other parts.
    @Test func theBadgeIsInTheAccessibilityParts() throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(Self.cards)
        f.model.apply(.lock(id, true))
        let view = try f.view(id)
        let bar = view.titleBar
        let badge = try #require(bar.badgeViews.first)
        let title = try #require(bar.titleLabel)
        let expected: [NSView] = [
            title, badge, bar.lockView, bar.menuButton, bar.minimiseButton, bar.closeButton,
        ]
        expectEqual(bar.accessibilityParts, expected)
        #expect(badge.isAccessibilityElement())
        expectEqual(badge.accessibilityRole(), .staticText)
        expectEqual(badge.accessibilityValue() as? String, "Dev")
        let children = view.accessibilityChildren() ?? []
        #expect(children.contains { ($0 as AnyObject) === badge })
    }
}

