// Module tabs in the Fixed layout's strip (user decision, 2026-12-07): a tab has no title bar, so
// the front panel's badges and actions sit at the right end of the strip, a press on an action
// runs it, and a module's title, which is its own text, stays inside its tab. The tests go through
// the hub and the layout model, as the app does, and each has its own window, which is never
// ordered front.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Observation
import SwiftUI
import Testing

@testable import BifrostWindows

private let notes = PanelID.module(id: "notes", panel: "main")
private let inbox = PanelID.module(id: "notes", panel: "inbox")

// A part that makes the module panels and gives the Notes panel its title, two badges, and
// Update then Refresh while an update waits, which read observed values, as the module panels
// do. It's at the file's level, as the Observable macro can't extend a private type nested in
// the suite.
@MainActor
@Observable
private final class ModulePart: PanelBodiesPart {
    @ObservationIgnored private var bodies: [PanelID: NSView] = [:]
    var badges = ["Standard", "Sample data"]
    var updateWaits = true
    // How many times Update and Refresh ran.
    @ObservationIgnored private(set) var updates = 0
    @ObservationIgnored private(set) var refreshes = 0
    @ObservationIgnored private(set) var inboxRefreshes = 0

    func body(for panel: PanelID) -> NSView? {
        guard panel.kind == .module else { return nil }
        if let view = bodies[panel] { return view }
        let view = NSView()
        bodies[panel] = view
        return view
    }

    func title(for panel: PanelID) -> String? {
        panel == notes ? "Main" : panel == inbox ? "Inbox" : nil
    }

    func moduleName(for panel: PanelID) -> String? { panel.kind == .module ? "Notes" : nil }

    func icon(for panel: PanelID) -> String? { panel == inbox ? "eye" : nil }

    func titleBadges(for panel: PanelID) -> [String] { panel == notes ? badges : [] }

    func titleActions(for panel: PanelID) -> [TitleAction] {
        if panel == inbox {
            return [
                TitleAction(label: "Refresh", key: "refresh") { [weak self] in
                    self?.inboxRefreshes += 1
                }
            ]
        }
        guard panel == notes else { return [] }
        let refresh = TitleAction(label: "Refresh", key: "refresh") { [weak self] in
            self?.refreshes += 1
        }
        guard updateWaits else { return [refresh] }
        let update = TitleAction(label: "Update", key: "update", strong: true) { [weak self] in
            self?.updates += 1
        }
        return [update, refresh]
    }

    func releaseBody(for panel: PanelID) { bodies[panel] = nil }
}

// How much a view draws inside its own height and how much hangs into a band of clear space
// below it, counted in pixels with any ink.
@MainActor
private func ink(of content: some View, band: Int = 80) throws -> (inside: Int, below: Int) {
    let view = VStack(spacing: 0) {
        content
        Color.clear.frame(height: CGFloat(band))
    }
    .frame(width: 300)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    let image = try #require(renderer.cgImage)
    let pixels = Snapshot.pixels(image)
    var inside = 0
    var below = 0
    for y in 0..<image.height {
        for x in 0..<image.width where pixels[(y * image.width + x) * 4 + 3] > 0 {
            if y < image.height - band { inside += 1 } else { below += 1 }
        }
    }
    return (inside, below)
}

@MainActor
@Suite("the Fixed layout's tab strip", .serialized, .testTimeLimit, .tags(.window))
struct FixedTabStripTests {
    // The width of the strip in the tests, in points at the scale 100.
    private static let width = 640.0

    // The strip on a Fixed model that routes the layout, with the module part in the hub and no
    // picked session, in a window of the strip's size. The accessibility tree is on, so the tests
    // find the badges and the actions and press them.
    @MainActor
    private final class Shown {
        let rows = FakeRowSource()
        let selection: SelectionModel
        let folder: TemporaryFolder
        let store: UIStateStore
        let layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1200, h: 800)))
        let part = ModulePart()
        let bodies: PanelBodiesHub
        let look = PanelLook()
        let model: FixedLayoutModel
        let window: NSWindow
        let host: NSView

        init() async throws {
            UITestApp.prepare()
            selection = SelectionModel(list: .reading(rows))
            folder = try TemporaryFolder()
            store = await UIStateStore.open(
                file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
                log: Recorder<StoreEvent>())
            model = FixedLayoutModel(selection: selection, store: store)
            layout.router = model
            bodies = PanelBodiesHub(parts: [part], look: look, rows: { [] })
            let rect = NSRect(x: 0, y: 0, width: FixedTabStripTests.width, height: 28)
            host = PassiveHostingView(
                rootView: FixedTabStrip(model: model, bodies: bodies, look: look)
                    .environment(\.accessibilityEnabled, true))
            host.frame = rect
            window = SnapshotWindow(
                contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSView(frame: rect)
            window.contentView?.addSubview(host)
        }

        deinit { folder.remove() }

        // The strip as the view shows it, reading the same model and bodies.
        var strip: FixedTabStrip { FixedTabStrip(model: model, bodies: bodies, look: look) }

        // Lays the strip out until the condition holds. SwiftUI applies a change in a later turn
        // of the run loop.
        @discardableResult
        func render(
            sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
        ) async -> Bool {
            await waitUntil(sourceLocation: sourceLocation) {
                host.layoutSubtreeIfNeeded()
                return condition()
            }
        }

        // The accessibility element whose label or value is the text, or nil.
        // SwiftUI's elements answer the accessibility calls without declaring the protocol, so
        // the walk asks each one as AnyObject.
        func element(_ text: String) -> AnyObject? {
            var next: [AnyObject] = [host]
            while let item = next.popLast() {
                let value: Any? = item.accessibilityValue?() ?? nil
                let label = item.accessibilityLabel?() ?? nil
                if label == text || value as? String == text { return item }
                next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
            }
            return nil
        }

        func press(_ text: String) -> Bool {
            element(text)?.accessibilityPerformPress?() ?? false
        }

        // The columns of the strip, in points from the left, with anything drawn on the title
        // colour, which the strip's top right corner shows.
        func inkColumns() throws -> Set<Int> {
            host.layoutSubtreeIfNeeded()
            let image = try #require(Snapshot.image(of: host, background: .black))
            let pixels = Snapshot.pixels(image)
            let corner = (image.width - 1) * 4
            let title = Array(pixels[corner..<corner + 3])
            var columns: Set<Int> = []
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let at = (y * image.width + x) * 4
                    let gaps = (0..<3).map { abs(Int(pixels[at + $0]) - Int(title[$0])) }
                    if gaps.contains(where: { $0 > 8 }) { columns.insert(x / Snapshot.scale) }
                }
            }
            return columns
        }

        func close() { window.close() }
    }

    // A module tab in front shows its badges then its actions at the right end of the strip,
    // after the tabs and inside the strip's right space, as its title bar would. A panel or the
    // chat in front shows none, and a change of the module's state shows at once.
    @Test func theFrontModuleTabShowsItsBadgesAndActions() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.layout.apply(.open(.dailyUpdate))
        #expect(s.strip.badges.isEmpty)
        #expect(s.strip.actions.isEmpty)
        // With the module's tab open and the Daily update in front, the strip draws the tabs alone.
        s.layout.apply(.open(notes))
        s.strip.tabs[1].show()
        #expect(await s.render { s.element("Refresh") == nil })
        let tabsEnd = try s.inkColumns().max() ?? 0
        s.strip.tabs[2].show()
        expectEqual(s.strip.tabs.map(\.title), [FixedTexts.chatTab, "Daily update", "Notes: Main"])
        expectEqual(s.strip.badges, ["Standard", "Sample data"])
        expectEqual(s.strip.actions.map(\.label), ["Update", "Refresh"])
        expectEqual(s.strip.actions.map(\.strong), [true, false])
        #expect(await s.render { s.element("Refresh") != nil })
        for text in ["Standard", "Sample data", "Update"] { #expect(s.element(text) != nil) }
        // The badges and actions draw after the tabs, up to the strip's right space of 12.
        let shown = try s.inkColumns()
        let right = Int(Self.width) - Int(TitleBarView.trailingSpace)
        #expect(shown.contains { $0 > tabsEnd })
        #expect(abs((shown.max() ?? 0) - (right - 1)) <= 1)

        // The Daily update in front leaves the end empty.
        s.strip.tabs[1].show()
        #expect(s.strip.badges.isEmpty)
        #expect(s.strip.actions.isEmpty)
        #expect(await s.render { s.element("Refresh") == nil && s.element("Standard") == nil })
        #expect(try s.inkColumns().allSatisfy { $0 <= tabsEnd })

        // Back in front, the module's actions follow its state: here its update has gone.
        s.strip.tabs[2].show()
        s.part.updateWaits = false
        expectEqual(s.strip.actions.map(\.label), ["Refresh"])
        #expect(await s.render { s.element("Update") == nil && s.element("Refresh") != nil })
        s.strip.tabs[0].show()
        #expect(s.strip.badges.isEmpty)
        #expect(s.strip.actions.isEmpty)
    }

    // A press on an action at the end of the strip runs that action of the front panel. The
    // strip asks the bodies again at the press, as a title bar does, so an action read before its
    // update went, or before another tab came to the front, runs nothing.
    @Test func anActionOnTheStripRunsIt() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.layout.apply(.open(notes))
        #expect(await s.render { s.element("Update") != nil })
        #expect(s.press("Update"))
        expectEqual(s.part.updates, 1)
        expectEqual(s.part.refreshes, 0)
        #expect(s.press("Refresh"))
        expectEqual(s.part.refreshes, 1)
        expectEqual(s.part.updates, 1)

        let update = try #require(s.strip.actions.first { $0.key == "update" })
        let refresh = try #require(s.strip.actions.first { $0.key == "refresh" })
        s.part.updateWaits = false
        update.run()
        expectEqual(s.part.updates, 1)
        refresh.run()
        expectEqual(s.part.refreshes, 2)
        s.layout.apply(.open(.dailyUpdate))
        refresh.run()
        expectEqual(s.part.refreshes, 2)
    }

    // A press runs the action of the panel that was drawn. With the Notes tab drawn in front and
    // the Inbox tab brought to the front, Notes' Refresh runs nothing, not even for Inbox, which
    // has a Refresh with the same key.
    @Test func aPressRunsTheActionOfTheDrawnPanelOnly() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.layout.apply(.open(notes))
        s.layout.apply(.open(inbox))
        s.strip.tabs.first { $0.id == notes.text }?.show()
        let refresh = try #require(s.strip.actions.first { $0.key == "refresh" })
        s.strip.tabs.first { $0.id == inbox.text }?.show()
        refresh.run()
        expectEqual(s.part.refreshes, 0)
        expectEqual(s.part.inboxRefreshes, 0)
        // Inbox's own Refresh, drawn while it is in front, runs Inbox's.
        try #require(s.strip.actions.first { $0.key == "refresh" }).run()
        expectEqual(s.part.inboxRefreshes, 1)
        expectEqual(s.part.refreshes, 0)
    }

    // A module's tab reads "module: panel" and shows the panel's icon, the chat's tab shows the
    // chat icon, and the other built-in tabs keep their titles and have no icon.
    @Test func tabsHaveTheirLabelsAndIcons() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.layout.apply(.open(.dailyUpdate))
        s.layout.apply(.open(notes))
        s.layout.apply(.open(inbox))
        let tabs = s.strip.tabs
        expectEqual(
            tabs.map(\.title),
            [FixedTexts.chatTab, "Daily update", "Notes: Main", "Notes: Inbox"])
        expectEqual(tabs[0].icon, .messageSquare)
        #expect(tabs[1].icon == nil)
        expectEqual(tabs[2].icon, .puzzle)
        expectEqual(tabs[3].icon, .eye)
    }

    // A module's title is its own text, so a pile of combining marks under its letters is cut at
    // the bottom of its tab rather than hanging over the chat header below the strip. The test
    // draws the real tab, so a plain Text in its place would fail it, and a long title stays
    // inside the tab's widest width.
    @Test func aModuleTitleStaysInsideItsTab() throws {
        // Four letters with 40 marks under each, far more than a manifest's title takes.
        let marks = String(repeating: "a" + String(repeating: "\u{0316}", count: 40), count: 4)
        let font = Font(Fonts.ui(12, weight: .regular) as CTFont)
        let loose = try ink(of: Text(marks).font(font))
        #expect(loose.inside > 0 && loose.below > 0)
        let metrics = PanelLook().metrics
        let tab = FixedTab(
            id: "x", title: marks, icon: .puzzle, front: false, show: {}, close: {})
        let title = try ink(
            of: FixedTabView(tab: tab, metrics: metrics).frame(height: 28).font(font))
        #expect(title.inside > 0)
        expectEqual(title.below, 0)
    }

    // One very long title takes no more than the tab's widest width, so the next tab stays.
    @Test func aLongTitleCannotTakeTheStrip() throws {
        let metrics = PanelLook().metrics
        let long = String(repeating: "Long title ", count: 40)
        let tab = FixedTab(id: "x", title: long, icon: nil, front: false, show: {}, close: nil)
        let renderer = ImageRenderer(
            content: HStack(spacing: 0) { FixedTabView(tab: tab, metrics: metrics) }
                .frame(width: 1000, height: 28, alignment: .leading))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let pixels = Snapshot.pixels(image)
        var last = 0
        for y in 0..<image.height {
            for x in 0..<image.width where pixels[(y * image.width + x) * 4 + 3] > 0 {
                last = max(last, x)
            }
        }
        #expect(last > 0 && Double(last) <= metrics.points(FixedTabView.maxWidth) + 1)
    }
}
