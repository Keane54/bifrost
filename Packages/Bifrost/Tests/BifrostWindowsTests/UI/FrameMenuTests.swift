import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostLayout
@testable import BifrostWindows

// The Panel menu of a frame (FrameMenu, docs/behaviour/menu.md): a Bifrost menu below the menu
// button, with Lock for each frame, and for an Overview also its details and what's dismissed. The
// Overview tests give the canvas a real Overview model, as the app does.
@Suite("Panel menu", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct FrameMenuTests {
    private static let overview = panel("overview:1")

    // The canvas with a frame of the Settings panel, and a driver for the Bifrost menu of the
    // canvas. addOverview() also gives the canvas the Overview model and a frame of overview:1.
    @MainActor
    private final class Parts {
        let fixture: CanvasFixture
        let driver: MenuDriver
        let frame: FrameID
        private(set) var overviewFrame: FrameID?
        private(set) var overviews: OverviewModel?
        private var folder: TemporaryFolder?
        let source = FakeRowSource()

        init(scale: Int = 100) {
            fixture = CanvasFixture.inBifrostWindow(
                settings: CanvasSettings(interfaceScale: scale))
            driver = MenuDriver(menu: fixture.canvas.bifrostMenu)
            frame = fixture.open("settings", at: rect(100, 100, 400, 300))
        }

        // The Overview model of the app on the canvas, over a UI store in a temporary folder,
        // and a frame of overview:1 below the Settings frame.
        func addOverview() async throws {
            let folder = try TemporaryFolder()
            self.folder = folder
            let store = await UIStateStore.open(
                file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
                log: Recorder<StoreEvent>())
            let sessions = SessionListModel.reading(source)
            let model = OverviewModel(
                store: store, sessions: sessions, selection: SelectionModel(list: sessions),
                layout: fixture.model, clock: ManualClock(),
                now: { Date(timeIntervalSince1970: 0) })
            overviewFrame = fixture.open("overview:1", at: rect(100, 450, 600, 300))
            fixture.canvas.overviews = model
            overviews = model
        }

        var button: TitleButton { fixture.view(frame).titleBar.menuButton }
        var menu: BifrostMenu { fixture.canvas.bifrostMenu }

        // The button rect in screen coordinates.
        var buttonRect: NSRect {
            fixture.window.convertToScreen(button.convert(button.bounds, to: nil))
        }

        // The Panel menu of the Overview frame, as its menu button opens it.
        func showOverviewMenu() throws {
            let id = try #require(overviewFrame)
            fixture.view(id).titleBar.menuButton.performClick(nil)
        }

        func close() {
            menu.close()
            fixture.close()
            folder?.remove()
        }
    }

    @Test func thePanelMenuHasLockAndStaysOpenAfterAChange() throws {
        let p = Parts()
        defer { p.close() }
        p.button.performClick(nil)
        #expect(p.menu.isOpen)
        let root = try p.driver.root
        let lock = MenuRow.checkbox(MenuItemSpec(id: "lock", label: "Lock"), checked: false)
        expectEqual(root.list.state.rows, [lock])
        expectEqual(root.frame.width, 208)
        // Lock locks the frame, and the menu stays open with the check on.
        try p.driver.click(p.driver.row(0))
        expectEqual(p.fixture.frame(p.frame)?.locked, true)
        #expect(p.menu.isOpen)
        try expectEqual(p.driver.row(0).accessibilityValue() as? NSNumber, 1)
        // The keys change it too.
        try p.driver.key("Down")
        try p.driver.key("Space")
        expectEqual(p.fixture.frame(p.frame)?.locked, false)
        #expect(p.menu.isOpen)
        try expectEqual(p.driver.row(0).accessibilityValue() as? NSNumber, 0)
    }

    @Test func anOverviewMenuHasItsDetails() async throws {
        let p = Parts()
        defer { p.close() }
        try await p.addOverview()
        try p.showOverviewMenu()
        let details = MenuRow.checkbox(
            MenuItemSpec(id: "details", label: "Details"), checked: false)
        let lock = MenuRow.checkbox(MenuItemSpec(id: "lock", label: "Lock"), checked: false)
        try expectEqual(p.driver.root.list.state.rows, [details, lock])
        try p.driver.click(p.driver.row(0))
        #expect(try #require(p.overviews).config(Self.overview).showsDetails)
        p.menu.close()
        // The menu of another panel has only Lock.
        p.button.performClick(nil)
        try expectEqual(p.driver.root.list.state.rows, [lock])
    }

    // With folder tabs there are no buttons, so a right-click between the tabs has what those do.
    // There's no room for the details then.
    @Test func theStripOfFolderTabsHasTheMenu() async throws {
        let p = Parts()
        defer { p.close() }
        try await p.addOverview()
        let look = OverviewLook(style: .tabs)
        p.overviews?.overviewLook = look
        p.fixture.model.apply(.list(look.list))
        let id = try #require(p.overviewFrame)
        let point = p.fixture.canvas.convert(NSPoint(x: 400, y: 466), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: p.fixture.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        p.fixture.view(id).rightMouseDown(with: event)
        try expectEqual(
            p.driver.root.list.state.rows, FrameMenu.rows(locked: false, hasButtons: true))
        // After Lock and a line.
        try p.driver.click(p.driver.row(2))
        expectEqual(p.fixture.frame(id)?.minimised, true)
    }

    // It's only there while something is dismissed, and it brings back all of it at once.
    @Test func restoreDismissedBringsThemBack() async throws {
        let p = Parts()
        defer { p.close() }
        try await p.addOverview()
        var rows = [
            overviewRow(1, "ledger", .testQuestion(now: 1)),
            overviewRow(2, "search", .testApproval(now: 1)),
        ]
        rows[0].isDismissed = true
        rows[1].isDismissed = true
        p.source.apply(rows: rows, error: nil)
        try p.showOverviewMenu()
        let restore = try #require(try p.driver.root.list.state.rows.first)
        expectEqual(restore, .item(MenuItemSpec(id: "restore", label: "Restore dismissed (2)")))
        try p.driver.click(p.driver.row(0))
        expectEqual(p.source.rows.map(\.isDismissed), [false, false])
        #expect(!p.menu.isOpen)
    }

    @Test func aPressOutsideOrEscClosesThePanelMenu() throws {
        let p = Parts()
        defer { p.close() }
        p.button.performClick(nil)
        try p.driver.key("Escape")
        #expect(!p.menu.isOpen)
        // A press on the canvas closes the menu and goes on to the canvas.
        p.button.performClick(nil)
        let outside = try MenuDriver.press(at: NSPoint(x: 50, y: 50), in: p.fixture.window)
        #expect(p.menu.handleMouse(outside) === outside)
        #expect(!p.menu.isOpen)
        // A press on the menu button closes the menu, and the button does not get it.
        p.button.performClick(nil)
        let centre = p.button.convert(
            NSPoint(x: p.button.bounds.midX, y: p.button.bounds.midY), to: nil)
        let onButton = try MenuDriver.press(at: centre, in: p.fixture.window)
        #expect(p.menu.handleMouse(onButton) == nil)
        #expect(!p.menu.isOpen)
    }

    // The Panel menu opens at the press of its button, so a drag from the press to Lock and a
    // release there change Lock. A release on the button chooses nothing.
    @Test func aPressOnTheButtonADragAndAReleaseChooseARow() throws {
        let p = Parts()
        defer { p.close() }
        let window = p.fixture.window
        let centre = p.button.convert(
            NSPoint(x: p.button.bounds.midX, y: p.button.bounds.midY), to: nil)
        p.button.mouseDown(with: try MenuDriver.press(at: centre, in: window))
        #expect(p.menu.isOpen)
        // The button shows the press tint until the release.
        #expect(p.button.isHighlighted)
        let up = try MenuDriver.mouse(.leftMouseUp, at: centre, in: window)
        _ = p.menu.handleMouse(up)
        p.button.mouseUp(with: up)
        #expect(!p.button.isHighlighted)
        #expect(p.menu.isOpen)
        expectEqual(p.fixture.frame(p.frame)?.locked, false)
        // The window is at the origin of the screen, so a screen point is a point of the window.
        let lock = try p.driver.screenCentre(of: p.driver.row(0))
        _ = p.menu.handleMouse(try MenuDriver.mouse(.leftMouseDragged, at: lock, in: window))
        _ = p.menu.handleMouse(try MenuDriver.mouse(.leftMouseUp, at: lock, in: window))
        expectEqual(p.fixture.frame(p.frame)?.locked, true)
        #expect(p.menu.isOpen)
    }

    // At the Interface scale 150, the menu is 312 points wide (208 units), and its top is 6
    // points (4 units) under the button. AppKit puts a window on whole pixels, so a place can
    // move by up to half a point.
    @Test func thePanelMenuOpensBelowTheButtonAtItsRightEdge() throws {
        let p = Parts(scale: 150)
        defer { p.close() }
        p.button.performClick(nil)
        let frame = try p.driver.root.frame
        let button = p.buttonRect
        expectEqual(frame.width, 312)
        #expect(abs(frame.maxX - button.maxX) <= 0.5)
        #expect(abs(frame.maxY - (button.minY - 6)) <= 0.5)
    }
}
