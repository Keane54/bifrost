import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviewsUI
@testable import BifrostWindows

// The clicks of somebody who goes down the Reviews panel, with AppKit's own routing (RealClicks),
// as ClickSweepTests of BifrostWindows does it for the canvas.
@MainActor
@Suite("clicks on the rows of Reviews", .serialized, .testTimeLimit, .tags(.window))
struct ReviewsPanelClickTests {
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
