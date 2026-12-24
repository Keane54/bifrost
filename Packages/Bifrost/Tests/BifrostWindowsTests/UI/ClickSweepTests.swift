import AppKit
import BifrostChat
import BifrostChatTestSupport
import BifrostFoundation
import BifrostReviews
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// Does a click reach what somebody would see there? Each test goes over the whole window in steps,
// with AppKit's own routing (RealClicks), and compares who got each event with the panel in front
// at that point. What's in front comes from the layout, never from a hit test. docs/behaviour/
// windows.md has the rule. The single cases are in CanvasTests, BackgroundPressTests and
// ReviewsPanelTests, where MouseDriver stands in for AppKit.
@MainActor
@Suite("clicks where somebody sees them", .serialized, .testTimeLimit, .tags(.window))
struct ClickSweepTests {
    // The points of a sweep, off the whole numbers so none is on the edge of a frame.
    private static func points(every step: Double) -> [CGPoint] {
        stride(from: 5.5, to: 800, by: step).flatMap { y in
            stride(from: 5.5, to: 1200, by: step).map { CGPoint(x: $0, y: y) }
        }
    }

    // The frame in front at a point of the canvas, or nil on the background. One layout unit is
    // one point here.
    private static func seen(_ point: CGPoint, _ layout: WindowLayout) -> LayoutFrame? {
        layout.shownFrames.last { frame in
            let r = frame.rect
            return CGRect(x: r.x, y: r.y, width: r.w, height: r.h).contains(point)
        }
    }

    // True where the point is surely on the body of the frame: clear of the title bar and of the
    // handles at the edges.
    private static func isOnBody(_ point: CGPoint, _ frame: LayoutFrame) -> Bool {
        let r = frame.rect
        return CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
            .inset(by: FrameView.cornerSize, top: TitleBarView.height + 2).contains(point)
    }

    // Four panels that cover each other, two of them stacked at first. A press comes to the panel
    // in front of it and brings that panel to the front, so the order keeps changing on the way.
    // Nobody else hears a thing, and a press on the background takes the focus from them all. The
    // layout may change once for each press: two frames that hand a press back and forth change it
    // until the app runs out of stack, so the canvas only hears of the first few.
    @Test(arguments: RealClicks.Button.allCases)
    func everyClickReachesThePanelInFront(_ button: RealClicks.Button) throws {
        let f = CanvasFixture()
        defer { f.close() }
        f.open("settings", at: rect(60, 50, 500, 400))
        let stack = f.open("watchlist", at: rect(300, 180, 500, 400))
        f.open("event-log", at: rect(150, 330, 450, 380))
        let back = f.open("performance", at: rect(650, 60, 400, 300))
        f.model.apply(.stack(back, onto: stack))
        f.model.apply(.activate(panel("watchlist")))
        f.open("selected-item", at: rect(650, 60, 400, 300))
        let clicks = try RealClicks(f.window, menu: f.canvas.bifrostMenu)
        defer { clicks.close() }
        var changes = 0
        let forward = f.model.onChange
        f.model.onChange = { change in
            changes += 1
            if changes <= 8 { forward?(change) }
        }
        var heard: [PanelID: Int] = f.bodies.views.mapValues(\.heard)
        for point in Self.points(every: 23) {
            // A left press on a title bar button waits for a release of its own.
            if button == .left, f.mouse.hitView(at: point, in: f.canvas) is NSControl { continue }
            let front = Self.seen(point, f.model.layout)
            changes = 0
            try clicks.click(button, at: point, in: f.canvas)
            let place = "\(button) at \(point), on \(front?.active.text ?? "the background")"
            expectEqual(f.model.layout.focusedFrame?.id, front?.id, "\(place): the focus")
            // The start and the end of a drag count as changes too.
            #expect(changes <= 4, "\(place): \(changes) changes of the layout")
            for (panel, body) in f.bodies.views {
                let new = body.heard - heard[panel, default: 0]
                heard[panel] = body.heard
                guard let front, panel == front.active else {
                    expectEqual(new, 0, "\(place): \(panel.text) heard \(new) events")
                    continue
                }
                if Self.isOnBody(point, front) {
                    expectEqual(new, button.events.count, "\(place): heard \(new) events")
                }
            }
            if front == nil {
                #expect(f.window.firstResponder === f.window, "\(place): the keys")
            } else if button == .left, let front, Self.isOnBody(point, front) {
                #expect(f.window.firstResponder === f.bodies.views[front.active], "\(place): keys")
            }
        }
    }

    // The cursor is the one thing AppKit can't be asked for here, as it follows the real pointer.
    // So the view in front gets a cursor update as AppKit gives one, and what it leaves unused
    // must not reach a panel behind it, whose I-beam would show through.
    @Test func noCursorUpdateReachesAPanelBehind() throws {
        let f = CanvasFixture()
        defer { f.close() }
        f.open("settings", at: rect(60, 50, 500, 400))
        f.open("watchlist", at: rect(300, 180, 500, 400))
        f.open("event-log", at: rect(150, 330, 450, 380))
        let clicks = try RealClicks(f.window)
        defer { clicks.close() }
        for point in Self.points(every: 23) {
            let front = Self.seen(point, f.model.layout)?.active
            let before = f.bodies.views.mapValues(\.heard)
            f.mouse.send(.cursorUpdate, at: point, in: f.canvas)
            for (panel, body) in f.bodies.views where panel != front {
                expectEqual(body.heard, before[panel], "\(panel.text) behind \(point)")
            }
        }
    }

    // Two chats with a program that reads the mouse, as Claude Code does, and a plain panel over
    // both. Each session hears the clicks on its own terminal, and none that belong to what covers
    // it. A left click gives the keys to the terminal under it.
    @Test func aTerminalHearsOnlyTheClicksOnIt() async throws {
        let ids = [FakeSession.first, FakeSession.second]
        let chat = try ChatFixture(
            renderer: .cg, rows: { home in ids.map { FakeSession.row($0, folder: home) } },
            fakePTY: true)
        try chat.writeScreen("\u{1b}[2J\u{1b}[H\u{1b}[?1000h\u{1b}[?1006h")
        chat.open(ids[0], at: rect(50, 50, 600, 450))
        chat.open(ids[1], at: rect(400, 250, 600, 450))
        for id in ids { await chat.waitForAttach(id) }
        let cover = chat.openPanel(panel("settings"), at: rect(300, 180, 350, 250))
        // macOS keeps a window with a title bar on the screen, so the canvas moves to one without.
        let window = SnapshotWindow(
            contentRect: chat.canvas.frame, styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        chat.window.contentView = NSView()
        window.contentView = chat.canvas
        let clicks = try RealClicks(window)
        // The reports that each session got, two for a click. An event that a test makes has no
        // button number, so SwiftTerm reports them all as button 0. They get to the session a
        // moment after the click, so the counts are compared once, at the end.
        var expected = ids.map { _ in 0 }
        func reports(_ id: String) -> Int {
            String(decoding: chat.input(id), as: UTF8.self)
                .components(separatedBy: "\u{1b}[<0;").count - 1
        }
        for point in Self.points(every: 47) {
            // A click on a chat brings it to the front, over the panel that covers it.
            chat.model.apply(.focus(cover))
            let front = Self.seen(point, chat.model.layout)
            let index = ids.firstIndex { front?.active == chat.panel($0) }
            if let index {
                // The terminal can be smaller than its panel, by less than a cell. A click on the
                // rest of the panel isn't for the session.
                let view = try chat.terminal(ids[index]).view
                let place = view.convert(point, from: chat.canvas)
                guard view.bounds.insetBy(dx: 20, dy: 20).contains(place) else { continue }
                expected[index] += 4
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    try clicks.send(type, at: point, in: chat.canvas)
                }
                #expect(window.firstResponder === view, "\(point): the keys")
            }
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                try clicks.send(type, at: point, in: chat.canvas)
            }
        }
        await waitUntil { zip(ids, expected).allSatisfy { reports($0) >= $1 } }
        // A click that both got, or the wrong one, makes the counts differ.
        expectEqual(ids.map(reports), expected)
        // Both terminals had their share, so the sweep did go over them.
        #expect(expected.allSatisfy { $0 > 40 }, "\(expected)")
        clicks.close()
        chat.canvas.removeFromSuperview()
        window.close()
        await chat.close()
    }

    // Down the Reviews panel, a right-click opens the menu of each row in turn, as they're drawn,
    // and an item of that menu acts on that row. Under the panel in front there's no menu. All of
    // it again once another tab of its frame was in front, and once the panel in front has moved.
    @Test func everyRowOpensItsOwnMenu() async throws {
        let p = try ReviewRows(count: 8)
        let f = CanvasFixture()
        defer { f.close() }
        f.bodies.given[.reviews] = p.host
        f.open("watchlist", at: rect(40, 40, 700, 500))
        let reviews = f.open("reviews", at: rect(200, 100, 600, 600))
        let cover = f.open("event-log", at: rect(560, 60, 400, 700))
        let clicks = try RealClicks(f.window, menu: p.menu)
        defer { clicks.close() }

        // The PR numbers whose menus open down the panel at an x, each one once, in order.
        func menus(x: Double) async throws -> [Int] {
            await p.drawn()
            var numbers: [Int] = []
            for y in stride(from: 105.5, to: 700, by: 20) {
                // A press below the last row brings Reviews to the front.
                f.model.apply(.focus(cover))
                try clicks.send(.rightMouseDown, at: CGPoint(x: x, y: y), in: f.canvas)
                guard p.menu.isOpen else { continue }
                // "Open on GitHub" is the second item of every row.
                let list = try #require(p.menu.panels.first).list
                let item = list.rowViews[1]
                let centre = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
                try clicks.send(.leftMouseDown, at: centre, in: item)
                try clicks.send(.leftMouseUp, at: centre, in: item)
                #expect(!p.menu.isOpen)
                await waitUntil { p.opened.count == 1 }
                let number = try #require(p.takeOpened())
                if numbers.last != number { numbers.append(number) }
            }
            return numbers
        }

        let all = Array(1...8)
        try await expectEqual(menus(x: 400.5), all)
        #expect(try await menus(x: 600.5).isEmpty)
        let settings = f.open("settings", at: rect(900, 700, 200, 90))
        f.model.apply(.stack(settings, onto: reviews))
        #expect(p.host.window == nil)
        f.model.apply(.activate(.reviews))
        f.model.apply(.focus(cover))
        try await expectEqual(menus(x: 400.5), all)
        f.model.apply(.setRect(cover, rect(900, 60, 280, 300)))
        try await expectEqual(menus(x: 600.5), all)

        // A press outside an open menu only closes it: the terminal behind doesn't hear it.
        let behind = try #require(f.bodies.views[panel("watchlist")])
        let heard = behind.heard
        try clicks.send(.rightMouseDown, at: CGPoint(x: 400.5, y: 300.5), in: f.canvas)
        #expect(p.menu.isOpen)
        try clicks.send(.leftMouseDown, at: CGPoint(x: 100.5, y: 300.5), in: f.canvas)
        #expect(!p.menu.isOpen && behind.heard == heard)
        try clicks.send(.leftMouseDown, at: CGPoint(x: 100.5, y: 300.5), in: f.canvas)
        expectEqual(behind.heard, heard + 1)
    }
}

// The Reviews panel with rows of My PRs, numbered from 1, and what its menus open.
@MainActor
private final class ReviewRows {
    let menu: BifrostMenu
    let host: ReviewsHost
    private let panels: ReviewsPanels
    private let opener = FakeOpener()
    private let numbers: [PRKey]
    private var taken = 0

    init(count: Int) throws {
        UITestApp.prepare()
        let look = PanelLook()
        let menu = BifrostMenu(look: look, tooltips: TooltipController(), clock: ManualClock())
        menu.appNotifications = NotificationCenter()
        self.menu = menu
        numbers = try (1...count).map { try #require(PRKey(text: "owner-a/repo-a#\($0)")) }
        let polled = Date(timeIntervalSince1970: 1_794_312_000)
        var snapshot = ReviewsSnapshot(phase: .on, lastPoll: polled)
        snapshot.mine = numbers.map { pr in
            ReviewRow(
                id: pr, state: .mine(.pending, .waiting), repo: pr.repo.name,
                title: "Add the cache", review: RowText.status(.pending, cut: false),
                status: RowText.claude(.waiting))
        }
        let links = ReviewsPanelLinks()
        links.snapshot = { snapshot }
        panels = ReviewsPanels(
            links: links, opener: opener, look: look, menu: { menu }, clock: ManualClock(),
            now: { polled }, zone: .gmt)
        host = try #require(panels.body(for: .reviews) as? ReviewsHost)
        host.rootView.model.tab = .mine
    }

    // Wait until the list drew its rows, as it does a moment after the panel comes back.
    func drawn() async {
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return numbers.allSatisfy { host.rootView.frames.isPlaced($0) }
        }
    }

    var opened: ArraySlice<FakeOpener.Call> { opener.calls.dropFirst(taken) }

    // The number of the PR that the last choice opened on GitHub.
    func takeOpened() -> Int? {
        defer { taken = opener.calls.count }
        guard case .browse(let address)? = opened.last else { return nil }
        return address.split(separator: "/").last.flatMap { Int($0) }
    }
}

extension CGRect {
    fileprivate func inset(by side: Double, top: Double) -> CGRect {
        CGRect(
            x: minX + side, y: minY + top, width: width - 2 * side, height: height - top - side)
    }
}
