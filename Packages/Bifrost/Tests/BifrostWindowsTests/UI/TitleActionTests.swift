import AppKit
import BifrostChatTestSupport
import BifrostLook
import BifrostTestSupport
import Observation
import Testing

@testable import BifrostLayout
@testable import BifrostWindows

// A part that makes the module panels and gives the cards panel two badges, Refresh, and Update
// before it while one waits, which read observed values, as the module panels do. It's at the
// file's level, as the Observable macro can't extend a private type nested in the suite.
@MainActor
@Observable
private final class ActionPart: PanelBodiesPart {
    @ObservationIgnored private var bodies: [PanelID: NSView] = [:]
    var badges = ["Standard", "Dev"]
    var label = "Refresh"
    var strong = false
    var updateWaits = false
    // How many times Refresh and Update ran.
    @ObservationIgnored private(set) var runs = 0
    @ObservationIgnored private(set) var updates = 0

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

    func titleActions(for panel: PanelID) -> [TitleAction] {
        guard panel == TitleActionTests.cards else { return [] }
        let refresh = TitleAction(label: label, key: "refresh", strong: strong) {
            [weak self] in self?.runs += 1
        }
        guard updateWaits else { return [refresh] }
        let update = TitleAction(label: "Update", key: "update", strong: true) {
            [weak self] in self?.updates += 1
        }
        return [update, refresh]
    }

    func releaseBody(for panel: PanelID) { bodies[panel] = nil }
}

// A part with a single action, which the part's default gives as a list of one.
@MainActor
private final class OneActionPart: PanelBodiesPart {
    func body(for panel: PanelID) -> NSView? { nil }

    func titleAction(for panel: PanelID) -> TitleAction? {
        panel == TitleActionTests.cards ? TitleAction(label: "Go") {} : nil
    }

    func releaseBody(for panel: PanelID) {}
}

// A panel part can put actions in its title bar, as a module panel puts Refresh there, with Update
// before it while an update waits. They sit after the active panel's badges and right before the
// lock, and a click runs the one clicked. An action the bar hasn't room for whole moves into the
// Panel menu, the first one first. The tests go through the hub and the canvas, as the app does.
// Each test has its own window, which is never ordered front.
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

    // An action's row of the Panel menu, named by its key.
    private func actionRow(_ label: String, key: String = "refresh") -> MenuRow {
        .item(MenuItemSpec(id: "action:\(key)", label: label))
    }

    // The labels of the actions that show in the bar, and of those in the Panel menu.
    private func inBar(_ bar: TitleBarView) -> [String] { bar.shownActions.map(\.text) }
    private func inMenu(_ bar: TitleBarView) -> [String] { bar.actionsInMenu.map(\.text) }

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
        expectEqual(f.hub.titleActions(for: Self.cards).map(\.label), ["Refresh"])
        #expect(f.hub.titleActions(for: panel("settings")).isEmpty)
        expectEqual(bar.actionButtons.count, 1)
        let action = try #require(bar.actionButtons.first)
        #expect(!action.isHidden)
        #expect(bar.actionsInMenu.isEmpty)
        expectEqual(action.text, "Refresh")
        expectEqual(bar.badgeViews.map(\.text), ["Standard", "Dev"])
        let badge = try #require(bar.badgeViews.last)
        let shown = place(action, in: bar)
        let lock = place(bar.lockView, in: bar)
        #expect(shown.minX > place(badge, in: bar).maxX + TitleBarView.spacing)
        #expect(abs(shown.maxX + TitleBarView.spacing - lock.minX) <= 0.5)
        #expect(abs(shown.width - action.intrinsicContentSize.width) <= 0.5)
        #expect(abs(shown.midY - TitleBarView.height / 2) <= 0.5)
        expectEqual(action.textFont.pointSize, 10)
        expectEqual(action.textColour, ThemeTokens.text)
        expectEqual(action.edgeColour, TitleActionButton.edge)
        expectEqual(action.radius, 3)
        expectEqual(action.bounds.height, 16)
        expectEqual(action.textOrigin.x, 6)
        var parts: [NSView] = [try #require(bar.titleLabel)]
        parts += bar.badgeViews as [NSView]
        parts += [action, bar.lockView]
        parts += [bar.menuButton, bar.minimiseButton, bar.closeButton]
        expectEqual(bar.accessibilityParts, parts)
        expectEqual(action.accessibilityRole(), .button)
        expectEqual(action.accessibilityLabel(), "Refresh")

        // At the scale 150, each size is half as big again.
        bar.apply(metrics: CanvasMetrics(interfaceScale: 150), transparency: 15)
        bar.layoutSubtreeIfNeeded()
        expectEqual(action.textFont.pointSize, 15)
        expectEqual(action.radius, 4.5)
        expectEqual(action.bounds.height, 24)
        expectEqual(action.textOrigin.x, 9)
        bar.apply(metrics: CanvasMetrics(interfaceScale: 100), transparency: 15)

        // In a stack the action is the active panel's, so it goes while another tab is active.
        f.model.apply(.lock(id, false))
        f.model.apply(.open(panel("settings")))
        let settings = try #require(f.model.layout.frame(of: panel("settings"))).id
        f.model.apply(.stack(settings, onto: id))
        let stack = try #require(f.model.layout.frame(of: Self.cards)).id
        f.model.apply(.activate(panel("settings")))
        let tabs = try f.view(stack).titleBar
        #expect(tabs.actionButtons.isEmpty)
        #expect(tabs.actionsInMenu.isEmpty)
        #expect(!tabs.accessibilityParts.contains { $0 is TitleActionButton })
        f.model.apply(.activate(Self.cards))
        f.canvas.layoutSubtreeIfNeeded()
        expectEqual(inBar(tabs), ["Refresh"])
    }

    // A part that gives one action through titleAction gives it as a list of one, keyed by its
    // label.
    @Test func aSingleActionIsAListOfOne() {
        let hub = PanelBodiesHub(parts: [OneActionPart()], look: PanelLook(), rows: { [] })
        expectEqual(hub.titleActions(for: Self.cards).map(\.label), ["Go"])
        expectEqual(hub.titleActions(for: Self.cards).map(\.key), ["Go"])
        #expect(hub.titleActions(for: panel("settings")).isEmpty)
    }

    // A click on the action, which the frame's hit test gives to it, runs it once. A panel with
    // no action shows none.
    @Test func aClickRunsTheAction() throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: 560)
        let action = try #require(f.view(id).titleBar.actionButtons.first)
        let centre = f.canvas.convert(
            NSPoint(x: action.bounds.midX, y: action.bounds.midY), from: action)
        #expect(f.mouse.hitView(at: centre, in: f.canvas) === action)
        action.performClick(nil)
        expectEqual(f.part.runs, 1)

        f.model.apply(.open(panel("settings")))
        let settings = try #require(f.model.layout.frame(of: panel("settings"))).id
        let bar = try f.view(settings).titleBar
        #expect(bar.actionButtons.isEmpty)
        #expect(bar.actionsInMenu.isEmpty)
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
        let action = try #require(bar.actionButtons.first)
        let before = action.intrinsicContentSize.width
        f.part.label = Self.waiting
        f.part.strong = true
        #expect(await waitUntil { action.text == Self.waiting })
        #expect(action.strong)
        expectEqual(action.textColour, ThemeTokens.textStrong)
        expectEqual(action.edgeColour, TitleActionButton.strongEdge)
        expectEqual(action.accessibilityLabel(), Self.waiting)
        f.canvas.layoutSubtreeIfNeeded()
        let shown = place(action, in: bar)
        #expect(shown.width > before)
        #expect(abs(shown.width - action.intrinsicContentSize.width) <= 0.5)
        let lock = place(bar.lockView, in: bar)
        #expect(abs(shown.maxX + TitleBarView.spacing - lock.minX) <= 0.5)
        f.part.label = "Refresh"
        f.part.strong = false
        #expect(await waitUntil { action.text == "Refresh" })
        expectEqual(action.textColour, ThemeTokens.text)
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
        expectEqual(f.model.layout.frame(of: Self.cards)?.rect.w, width)
        let bar = try f.view(id).titleBar
        let spacing = TitleBarView.spacing
        #expect(inBar(bar).isEmpty)
        expectEqual(inMenu(bar), ["Refresh"])
        #expect(!bar.accessibilityParts.contains { $0 is TitleActionButton })
        for badge in bar.badgeViews {
            #expect(abs(place(badge, in: bar).width - badge.intrinsicContentSize.width) <= 0.5)
        }
        let badge = try #require(bar.badgeViews.last)
        #expect(place(badge, in: bar).maxX + spacing <= place(bar.menuButton, in: bar).minX + 0.5)
        let title = try #require(bar.titleLabel?.superview)
        #expect(place(title, in: bar).width < title.intrinsicContentSize.width)

        let lock = MenuRow.checkbox(MenuItemSpec(id: "lock", label: "Lock"), checked: false)
        bar.menuButton.performClick(nil)
        let rows = try f.driver.root.list.state.rows
        expectEqual(rows, [actionRow("Refresh"), .separator, lock])
        try f.driver.click(f.driver.row(0))
        expectEqual(f.part.runs, 1)
        #expect(!f.canvas.bifrostMenu.isOpen)

        for (label, wide) in [("Refresh", 260.0), (Self.waiting, 330.0)] {
            f.part.label = label
            f.canvas.reloadTitles()
            f.model.apply(.setRect(id, rect(100, 100, wide, 300)))
            f.canvas.layoutSubtreeIfNeeded()
            expectEqual(inBar(bar), [label], "\(label)")
            #expect(bar.actionsInMenu.isEmpty, "\(label)")
            let button = try #require(bar.actionButtons.first)
            let shown = place(button, in: bar)
            let full = button.intrinsicContentSize.width
            #expect(abs(shown.width - full) <= 0.5, "\(label)")
            #expect(shown.minX >= place(badge, in: bar).maxX + spacing - 0.5, "\(label)")
            #expect(shown.maxX + spacing <= place(bar.menuButton, in: bar).minX + 0.5, "\(label)")
            bar.menuButton.performClick(nil)
            let rows = try f.driver.root.list.state.rows
            expectEqual(rows, [lock], "\(label)")
            f.canvas.bifrostMenu.close()
        }
        // Refresh · 2 waiting needs more than 260, so there it's in the menu again.
        f.model.apply(.setRect(id, rect(100, 100, 260, 300)))
        f.canvas.layoutSubtreeIfNeeded()
        #expect(inBar(bar).isEmpty)
        expectEqual(inMenu(bar), [Self.waiting])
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
        expectEqual(bar.badgeViews.map(\.text), ["Standard"])
        expectInside(bar)
        expectEqual(inMenu(bar), ["Refresh"])
        var parts: [NSView] = [try #require(bar.titleLabel)]
        parts += bar.badgeViews as [NSView]
        parts += [bar.lockView]
        parts += [bar.menuButton, bar.minimiseButton, bar.closeButton]
        expectEqual(bar.accessibilityParts, parts)

        f.model.apply(.lock(id, false))
        f.canvas.layoutSubtreeIfNeeded()
        expectEqual(bar.badgeViews.map(\.text), ["Standard", "Dev"])
        expectInside(bar)

        f.part.badges = ["Permissive", "Dev"]
        f.canvas.reloadTitles()
        f.canvas.layoutSubtreeIfNeeded()
        expectEqual(bar.badgeViews.map(\.text), ["Permissive"])
        expectInside(bar)
        f.model.apply(.setRect(id, rect(100, 100, 300, 300)))
        f.canvas.layoutSubtreeIfNeeded()
        expectEqual(bar.badgeViews.map(\.text), ["Permissive", "Dev"])
        expectInside(bar)
    }

    // A label that grows past the room moves the action into the Panel menu with no resize, and
    // back when it shrinks: at 300, Refresh needs 258 and Refresh · 2 waiting 330.
    @Test func aLongerLabelMovesTheActionToTheMenu() async throws {
        let f = Canvas()
        defer { f.close() }
        let id = try f.open(width: 300)
        let bar = try f.view(id).titleBar
        expectEqual(inBar(bar), ["Refresh"])
        f.part.label = Self.waiting
        #expect(await waitUntil { inMenu(bar) == [Self.waiting] })
        #expect(inBar(bar).isEmpty)
        f.part.label = "Refresh"
        #expect(await waitUntil { inBar(bar) == ["Refresh"] })
        #expect(bar.actionsInMenu.isEmpty)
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
        expectEqual(inBar(bar), ["Refresh"])
        bar.menuButton.performClick(nil)
        var rows = try f.driver.root.list.state.rows
        expectEqual(rows, [lockRow(checked: false)])

        try f.driver.click(f.driver.row(0))
        expectEqual(f.model.layout.frame(of: Self.cards)?.locked, true)
        expectEqual(inMenu(bar), ["Refresh"])
        rows = try f.driver.root.list.state.rows
        expectEqual(rows, [actionRow("Refresh"), .separator, lockRow(checked: true)])

        f.part.label = Self.waiting
        f.canvas.reloadTitles()
        try f.driver.click(f.driver.row(2))
        expectEqual(f.model.layout.frame(of: Self.cards)?.locked, false)
        expectEqual(inMenu(bar), [Self.waiting])
        rows = try f.driver.root.list.state.rows
        expectEqual(rows, [actionRow(Self.waiting), .separator, lockRow(checked: false)])
        try f.driver.click(f.driver.row(0))
        expectEqual(f.part.runs, 1)
        #expect(!f.canvas.bifrostMenu.isOpen)
    }

    // While an update waits, Update sits before Refresh, one gap apart, both at their full width
    // and Update in the strong look (decision 3, 2026-12-07). VoiceOver has them in that order
    // between the badges and the lock. A click runs the one clicked, and once the update's gone
    // Refresh keeps its button and a click on the old Update button, or a press with its key,
    // runs nothing.
    @Test func updateSitsBeforeRefreshAndEachRunsItsOwn() async throws {
        let f = Canvas()
        defer { f.close() }
        f.part.updateWaits = true
        let id = try f.open(width: 560)
        f.model.apply(.lock(id, true))
        let bar = try f.view(id).titleBar
        expectEqual(inBar(bar), ["Update", "Refresh"])
        #expect(bar.actionsInMenu.isEmpty)
        let update = bar.actionButtons[0]
        let refresh = bar.actionButtons[1]
        #expect(update.strong)
        expectEqual(update.textColour, ThemeTokens.textStrong)
        expectEqual(update.edgeColour, TitleActionButton.strongEdge)
        #expect(!refresh.strong)
        let spacing = TitleBarView.spacing
        let badge = try #require(bar.badgeViews.last)
        #expect(place(update, in: bar).minX > place(badge, in: bar).maxX + spacing)
        let lock = place(bar.lockView, in: bar)
        #expect(abs(place(update, in: bar).maxX + spacing - place(refresh, in: bar).minX) <= 0.5)
        #expect(abs(place(refresh, in: bar).maxX + spacing - lock.minX) <= 0.5)
        for button in [update, refresh] {
            let width = place(button, in: bar).width
            #expect(abs(width - button.intrinsicContentSize.width) <= 0.5)
        }
        var parts: [NSView] = [try #require(bar.titleLabel)]
        parts += bar.badgeViews as [NSView]
        parts += [update, refresh, bar.lockView]
        parts += [bar.menuButton, bar.minimiseButton, bar.closeButton]
        expectEqual(bar.accessibilityParts, parts)
        let centre = f.canvas.convert(
            NSPoint(x: update.bounds.midX, y: update.bounds.midY), from: update)
        #expect(f.mouse.hitView(at: centre, in: f.canvas) === update)

        update.performClick(nil)
        #expect(f.part.updates == 1 && f.part.runs == 0)
        refresh.performClick(nil)
        #expect(f.part.updates == 1 && f.part.runs == 1)

        f.part.updateWaits = false
        #expect(await waitUntil { inBar(bar) == ["Refresh"] })
        expectEqual(bar.actionButtons.count, 1)
        #expect(bar.actionButtons.first === refresh)
        #expect(update.superview == nil)
        update.performClick(nil)
        f.canvas.performAction(of: id, key: "update")
        expectEqual(f.part.updates, 1)
        f.canvas.performAction(of: id, key: "refresh")
        expectEqual(f.part.runs, 2)
    }

    // Update is the first to give way on a narrow bar (decision 3, 2026-12-07). At the narrowest
    // frame (200) with no badge, Refresh alone fits and Update goes into the Panel menu above
    // Lock, where choosing it runs it. A longer Refresh doesn't fit either, so it follows Update
    // into the menu, in order. With a tier badge, Refresh alone fits from about 226 and both from
    // about 278, so at 240 only Update is in the menu, at 300 both are in the bar, and at 200 both
    // are in the menu while the badge stays whole and Close stays inside the frame.
    @Test func theUpdateGivesWayFirstOnANarrowBar() throws {
        let f = Canvas()
        defer { f.close() }
        f.part.badges = []
        f.part.updateWaits = true
        let id = try f.open(width: Geometry.minSize.w)
        let bar = try f.view(id).titleBar
        expectEqual(bar.actionButtons.map(\.text), ["Update", "Refresh"])
        expectEqual(inBar(bar), ["Refresh"])
        expectEqual(inMenu(bar), ["Update"])
        expectInside(bar)
        let refresh = place(bar.actionButtons[1], in: bar)
        #expect(refresh.maxX + TitleBarView.spacing <= place(bar.menuButton, in: bar).minX + 0.5)
        #expect(!bar.accessibilityParts.contains(bar.actionButtons[0]))
        bar.menuButton.performClick(nil)
        var rows = try f.driver.root.list.state.rows
        expectEqual(
            rows, [actionRow("Update", key: "update"), .separator, lockRow(checked: false)])
        try f.driver.click(f.driver.row(0))
        #expect(f.part.updates == 1 && f.part.runs == 0)
        #expect(!f.canvas.bifrostMenu.isOpen)

        f.part.label = Self.waiting
        f.canvas.reloadTitles()
        f.canvas.layoutSubtreeIfNeeded()
        #expect(inBar(bar).isEmpty)
        expectEqual(inMenu(bar), ["Update", Self.waiting])
        bar.menuButton.performClick(nil)
        rows = try f.driver.root.list.state.rows
        expectEqual(
            rows,
            [
                actionRow("Update", key: "update"), actionRow(Self.waiting), .separator,
                lockRow(checked: false),
            ])
        try f.driver.click(f.driver.row(1))
        #expect(f.part.updates == 1 && f.part.runs == 1)

        f.part.label = "Refresh"
        f.part.badges = ["Standard"]
        f.canvas.reloadTitles()
        let widths: [(Double, [String], [String])] = [
            (240, ["Refresh"], ["Update"]), (300, ["Update", "Refresh"], []),
            (Geometry.minSize.w, [], ["Update", "Refresh"]),
        ]
        for (width, shown, menu) in widths {
            f.model.apply(.setRect(id, rect(100, 100, width, 300)))
            f.canvas.layoutSubtreeIfNeeded()
            expectEqual(inBar(bar), shown, "\(width)")
            expectEqual(inMenu(bar), menu, "\(width)")
            expectEqual(bar.badgeViews.map(\.text), ["Standard"], "\(width)")
            expectInside(bar)
        }
    }
}
