import AppKit
import BifrostLook
import BifrostTestSupport
import Observation
import Testing

@testable import BifrostLayout
@testable import BifrostWindows

// A part that makes the module panels and gives the cards panel two badges and an action, which
// read observed values, as the module panels do. It's at the file's level, as the
// Observable macro can't extend a private type nested in the suite.
@MainActor
@Observable
private final class ActionPart: PanelBodiesPart {
    @ObservationIgnored private var bodies: [PanelID: NSView] = [:]
    var badges = ["Standard", "Dev"]
    var label = "Refresh"
    var strong = false
    // How many times the action ran.
    @ObservationIgnored private(set) var runs = 0

    func body(for panel: PanelID) -> NSView? {
        guard panel.kind == .module else { return nil }
        if let view = bodies[panel] { return view }
        let view = NSView()
        bodies[panel] = view
        return view
    }

    func title(for panel: PanelID) -> String? {
        panel == TitleActionTests.cards ? "Ideas" : nil
    }

    func titleBadges(for panel: PanelID) -> [String] {
        panel == TitleActionTests.cards ? badges : []
    }

    func titleAction(for panel: PanelID) -> TitleAction? {
        guard panel == TitleActionTests.cards else { return nil }
        return TitleAction(label: label, strong: strong) { [weak self] in self?.runs += 1 }
    }

    func releaseBody(for panel: PanelID) { bodies[panel] = nil }
}

// A panel part can put one action in its title bar, as a module panel puts Refresh there. It sits
// after the active panel's badges and right before the lock, and a click runs it. When the bar is
// too narrow for it whole, it moves into the Panel menu. The tests go through the hub and the
// canvas, as the app does. Each test has its own window, which is never ordered front.
@MainActor
@Suite("title actions", .serialized, .testTimeLimit, .tags(.window))
struct TitleActionTests {
    static let cards = PanelID.module(id: "cards", panel: "main")
    private static let waiting = "Refresh \u{00B7} 2 waiting"

    // A canvas of 1200 by 800 points at the scale 100 with the hub of the app, the action part and
    // no session rows, and a driver for its Bifrost menu. The layout model gives each change to
    // the canvas, as the shell does.
    @MainActor
    private final class Canvas {
        let model = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1, h: 1)))
        let part = ActionPart()
        let hub: PanelBodiesHub
        let canvas: CanvasView
        let window: NSWindow
        let mouse: MouseDriver
        let driver: MenuDriver

        init() {
            UITestApp.prepare()
            hub = PanelBodiesHub(parts: [part], look: PanelLook(), rows: { [] })
            canvas = CanvasView(model: model, bodies: hub, settings: CanvasSettings())
            canvas.bifrostMenu.visibleFrame = { _ in MenuDriver.screen }
            let rect = NSRect(x: 0, y: 0, width: 1200, height: 800)
            window = SnapshotBifrostWindow(
                contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            mouse = MouseDriver(window: window)
            driver = MenuDriver(menu: canvas.bifrostMenu)
            model.onChange = { [canvas] change in canvas.modelChanged(change) }
            canvas.frame = rect
            window.contentView = canvas
        }

        // Open the cards panel in a new frame of the width. The result is the frame.
        func open(width: Double) throws -> FrameID {
            model.apply(.open(TitleActionTests.cards))
            let id = try #require(model.layout.frame(of: TitleActionTests.cards)).id
            model.apply(.setRect(id, rect(100, 100, width, 300)))
            return id
        }

        // The view of a frame, laid out.
        func view(_ id: FrameID) throws -> FrameView {
            canvas.layoutSubtreeIfNeeded()
            return try #require(canvas.frameView(id))
        }

        func close() {
            canvas.bifrostMenu.close()
            window.close()
        }
    }

    // A frame in the coordinates of the title bar.
    private func place(_ view: NSView, in bar: TitleBarView) -> CGRect {
        bar.convert(view.bounds, from: view)
    }

    // The Lock row of the Panel menu.
    private func lockRow(checked: Bool) -> MenuRow {
        .checkbox(MenuItemSpec(id: "lock", label: "Lock"), checked: checked)
    }

    // The action's row of the Panel menu.
    private func actionRow(_ label: String) -> MenuRow {
        .item(MenuItemSpec(id: "action", label: label))
    }

    // Close ends the row's inset of 12 before the bar's right edge, so it's inside the frame, and
    // each badge that shows has its full width.
    private func expectInside(
        _ bar: TitleBarView, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let close = place(bar.closeButton, in: bar)
        let end = close.maxX + TitleBarView.trailingSpace
        #expect(abs(end - bar.bounds.width) <= 0.5, sourceLocation: sourceLocation)
        for badge in bar.badgeViews {
            let width = place(badge, in: bar).width
            #expect(
                abs(width - badge.intrinsicContentSize.width) <= 0.5,
                sourceLocation: sourceLocation)
        }
    }

    // The action sits after the badges and the space after them, one gap before the lock, at its
    // own full width. It's text size 10 in the text colour inside an edge of 1 in white at 18 %,
    // with a corner radius of 3 and a height of 16, and its text starts 6 in, all in layout
    // units. It's a button between the badges and the lock for VoiceOver, and it follows the
    // active tab of a stack.
    @Test func theActivePanelsActionShowsAfterItsBadges() throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: 560)
        f.model.apply(.lock(id, true))
        let bar = try f.view(id).titleBar
        #expect(f.hub.titleAction(for: Self.cards)?.label == "Refresh")
        #expect(f.hub.titleAction(for: panel("settings")) == nil)
        let action = bar.actionButton
        #expect(!action.isHidden)
        #expect(!bar.actionInMenu)
        #expect(action.text == "Refresh")
        #expect(bar.badgeViews.map(\.text) == ["Standard", "Dev"])
        let badge = try #require(bar.badgeViews.last)
        let shown = place(action, in: bar)
        let lock = place(bar.lockView, in: bar)
        #expect(shown.minX > place(badge, in: bar).maxX + TitleBarView.spacing)
        #expect(abs(shown.maxX + TitleBarView.spacing - lock.minX) <= 0.5)
        #expect(abs(shown.width - action.intrinsicContentSize.width) <= 0.5)
        #expect(abs(shown.midY - TitleBarView.height / 2) <= 0.5)
        #expect(action.textFont.pointSize == 10)
        #expect(action.textColour == ThemeTokens.text)
        #expect(action.edgeColour == TitleActionButton.edge)
        #expect(action.radius == 3)
        #expect(action.bounds.height == 16)
        #expect(action.textOrigin.x == 6)
        var parts: [NSView] = [try #require(bar.titleLabel)]
        parts += bar.badgeViews as [NSView]
        parts += [action, bar.lockView]
        parts += bar.buttons as [NSView]
        #expect(bar.accessibilityParts == parts)
        #expect(action.accessibilityRole() == .button)
        #expect(action.accessibilityLabel() == "Refresh")

        // At the scale 150, each size is half as big again.
        bar.apply(metrics: CanvasMetrics(interfaceScale: 150), transparency: 15)
        bar.layoutSubtreeIfNeeded()
        #expect(action.textFont.pointSize == 15)
        #expect(action.radius == 4.5)
        #expect(action.bounds.height == 24)
        #expect(action.textOrigin.x == 9)
        bar.apply(metrics: CanvasMetrics(interfaceScale: 100), transparency: 15)

        // In a stack the action is the active panel's, so it goes while another tab is active.
        f.model.apply(.lock(id, false))
        f.model.apply(.open(panel("settings")))
        let settings = try #require(f.model.layout.frame(of: panel("settings"))).id
        f.model.apply(.stack(settings, onto: id))
        let stack = try #require(f.model.layout.frame(of: Self.cards)).id
        f.model.apply(.activate(panel("settings")))
        let tabs = try f.view(stack).titleBar
        #expect(tabs.actionButton.isHidden)
        #expect(!tabs.actionInMenu)
        #expect(!tabs.accessibilityParts.contains(tabs.actionButton))
        f.model.apply(.activate(Self.cards))
        f.canvas.layoutSubtreeIfNeeded()
        #expect(!tabs.actionButton.isHidden)
        #expect(tabs.actionButton.text == "Refresh")
    }

    // A click on the action, which the frame's hit test gives to it, runs it once. A panel with
    // no action shows none.
    @Test func aClickRunsTheAction() throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: 560)
        let action = try f.view(id).titleBar.actionButton
        let centre = f.canvas.convert(
            NSPoint(x: action.bounds.midX, y: action.bounds.midY), from: action)
        #expect(f.mouse.hitView(at: centre, in: f.canvas) === action)
        action.performClick(nil)
        #expect(f.part.runs == 1)

        f.model.apply(.open(panel("settings")))
        let settings = try #require(f.model.layout.frame(of: panel("settings"))).id
        let bar = try f.view(settings).titleBar
        #expect(bar.actionButton.isHidden)
        #expect(!bar.actionInMenu)
    }

    // The label reads observed values, so a new label and the strong look show by themselves:
    // the strong text colour and an edge of white at 35 %. The wider action still sits whole
    // before the lock.
    @Test func theLabelFollowsItsObservedValue() async throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: 560)
        f.model.apply(.lock(id, true))
        let bar = try f.view(id).titleBar
        let action = bar.actionButton
        let before = action.intrinsicContentSize.width
        f.part.label = Self.waiting
        f.part.strong = true
        #expect(await waitUntil { action.text == Self.waiting })
        #expect(action.strong)
        #expect(action.textColour == ThemeTokens.textStrong)
        #expect(action.edgeColour == TitleActionButton.strongEdge)
        #expect(action.accessibilityLabel() == Self.waiting)
        f.canvas.layoutSubtreeIfNeeded()
        let shown = place(action, in: bar)
        #expect(shown.width > before)
        #expect(abs(shown.width - action.intrinsicContentSize.width) <= 0.5)
        let lock = place(bar.lockView, in: bar)
        #expect(abs(shown.maxX + TitleBarView.spacing - lock.minX) <= 0.5)
        f.part.label = "Refresh"
        f.part.strong = false
        #expect(await waitUntil { action.text == "Refresh" })
        #expect(action.textColour == ThemeTokens.text)
    }

    // At the narrowest frame (200) the two badges and Refresh need 258, so Refresh moves into the
    // Panel menu above Lock, with a line between, while the badges stay whole and clear of the
    // buttons as the title gives way. Choosing it there runs it and closes the menu. Once the bar
    // has room for it whole, at 260 for Refresh and 330 for Refresh · 2 waiting, it's back in the
    // bar and the menu has only Lock.
    @Test func theActionFitsTheNarrowestFrame() throws {
        let f = Canvas()
        defer { f.close() }
        let width = Geometry.minSize.w
        let id = try f.open(width: width)
        #expect(f.model.layout.frame(of: Self.cards)?.rect.w == width)
        let bar = try f.view(id).titleBar
        let spacing = TitleBarView.spacing
        #expect(bar.actionButton.isHidden)
        #expect(bar.actionInMenu)
        #expect(!bar.accessibilityParts.contains(bar.actionButton))
        for badge in bar.badgeViews {
            #expect(abs(place(badge, in: bar).width - badge.intrinsicContentSize.width) <= 0.5)
        }
        let badge = try #require(bar.badgeViews.last)
        #expect(place(badge, in: bar).maxX + spacing <= place(bar.menuButton, in: bar).minX + 0.5)
        let title = try #require(bar.titleLabel?.superview)
        #expect(place(title, in: bar).width < title.intrinsicContentSize.width)

        let lock = MenuRow.checkbox(MenuItemSpec(id: "lock", label: "Lock"), checked: false)
        bar.menuButton.performClick(nil)
        let refresh = MenuRow.item(MenuItemSpec(id: "action", label: "Refresh"))
        let rows = try f.driver.root.list.state.rows
        #expect(rows == [refresh, .separator, lock])
        try f.driver.click(f.driver.row(0))
        #expect(f.part.runs == 1)
        #expect(!f.canvas.bifrostMenu.isOpen)

        for (label, wide) in [("Refresh", 260.0), (Self.waiting, 330.0)] {
            f.part.label = label
            f.canvas.reloadTitles()
            f.model.apply(.setRect(id, rect(100, 100, wide, 300)))
            f.canvas.layoutSubtreeIfNeeded()
            #expect(!bar.actionButton.isHidden, "\(label)")
            #expect(!bar.actionInMenu, "\(label)")
            let shown = place(bar.actionButton, in: bar)
            let full = bar.actionButton.intrinsicContentSize.width
            #expect(abs(shown.width - full) <= 0.5, "\(label)")
            #expect(shown.minX >= place(badge, in: bar).maxX + spacing - 0.5, "\(label)")
            #expect(shown.maxX + spacing <= place(bar.menuButton, in: bar).minX + 0.5, "\(label)")
            bar.menuButton.performClick(nil)
            let rows = try f.driver.root.list.state.rows
            #expect(rows == [lock], "\(label)")
            f.canvas.bifrostMenu.close()
        }
        // Refresh · 2 waiting needs more than 260, so there it's in the menu again.
        f.model.apply(.setRect(id, rect(100, 100, 260, 300)))
        f.canvas.layoutSubtreeIfNeeded()
        #expect(bar.actionButton.isHidden)
        #expect(bar.actionInMenu)
    }

    // On a locked frame at 200 the two badges and the lock need 214 of the bar's 198, so the Dev
    // badge gives way and the tier badge stays whole, with Close inside the frame. VoiceOver lists
    // only the badge that shows. Unlocked, both fit again. A Permissive module's badges need 210
    // at 200 even unlocked, so its Dev badge gives way there too, and comes back with room.
    @Test func theDevBadgeGivesWayOnTheNarrowestFrame() throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: Geometry.minSize.w)
        f.model.apply(.lock(id, true))
        let bar = try f.view(id).titleBar
        #expect(bar.badgeViews.map(\.text) == ["Standard"])
        expectInside(bar)
        #expect(bar.actionInMenu)
        var parts: [NSView] = [try #require(bar.titleLabel)]
        parts += bar.badgeViews as [NSView]
        parts += [bar.lockView]
        parts += bar.buttons as [NSView]
        #expect(bar.accessibilityParts == parts)

        f.model.apply(.lock(id, false))
        f.canvas.layoutSubtreeIfNeeded()
        #expect(bar.badgeViews.map(\.text) == ["Standard", "Dev"])
        expectInside(bar)

        f.part.badges = ["Permissive", "Dev"]
        f.canvas.reloadTitles()
        f.canvas.layoutSubtreeIfNeeded()
        #expect(bar.badgeViews.map(\.text) == ["Permissive"])
        expectInside(bar)
        f.model.apply(.setRect(id, rect(100, 100, 300, 300)))
        f.canvas.layoutSubtreeIfNeeded()
        #expect(bar.badgeViews.map(\.text) == ["Permissive", "Dev"])
        expectInside(bar)
    }

    // A label that grows past the room moves the action into the Panel menu with no resize, and
    // back when it shrinks: at 300, Refresh needs 258 and Refresh · 2 waiting 330.
    @Test func aLongerLabelMovesTheActionToTheMenu() async throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: 300)
        let bar = try f.view(id).titleBar
        #expect(!bar.actionButton.isHidden)
        f.part.label = Self.waiting
        #expect(await waitUntil { bar.actionInMenu })
        #expect(bar.actionButton.isHidden)
        f.part.label = "Refresh"
        #expect(await waitUntil { !bar.actionButton.isHidden })
        #expect(!bar.actionInMenu)
    }

    // The lock takes room too: at 260 Refresh fits in an unlocked bar, but a locked one needs
    // 274, so Lock in the open Panel menu moves the action into the menu, which lists it at once.
    // The menu reads the action each time, so after an unlock it shows the new label, still in
    // the menu as Refresh · 2 waiting needs 330, and choosing it runs it.
    @Test func lockInTheOpenMenuMovesTheAction() throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: 260)
        let bar = try f.view(id).titleBar
        #expect(!bar.actionButton.isHidden)
        bar.menuButton.performClick(nil)
        var rows = try f.driver.root.list.state.rows
        #expect(rows == [lockRow(checked: false)])

        try f.driver.click(f.driver.row(0))
        #expect(f.model.layout.frame(of: Self.cards)?.locked == true)
        #expect(bar.actionInMenu)
        rows = try f.driver.root.list.state.rows
        #expect(rows == [actionRow("Refresh"), .separator, lockRow(checked: true)])

        f.part.label = Self.waiting
        f.canvas.reloadTitles()
        try f.driver.click(f.driver.row(2))
        #expect(f.model.layout.frame(of: Self.cards)?.locked == false)
        #expect(bar.actionInMenu)
        rows = try f.driver.root.list.state.rows
        #expect(rows == [actionRow(Self.waiting), .separator, lockRow(checked: false)])
        try f.driver.click(f.driver.row(0))
        #expect(f.part.runs == 1)
        #expect(!f.canvas.bifrostMenu.isOpen)
    }
}
