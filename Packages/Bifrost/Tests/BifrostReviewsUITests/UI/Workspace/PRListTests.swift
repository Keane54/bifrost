import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLook
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI
@testable import BifrostWindows

// The list at the left of the review window (docs/behaviour/review-window.md, "The list"): the
// search that comes and goes, how high a row is, and what's in the menu of Filter.
@Suite("the list", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct PRListTests {
    private let workspace: Workspace
    private let review: ReviewWindow
    private var page: ReviewPage { workspace.page }
    private var list: PRListController { review.split.list }
    // Where the rows start, from the top of the list.
    private var top: CGFloat {
        review.window.layoutIfNeeded()
        return list.view.bounds.height - list.list.frame.maxY
    }

    init() throws {
        workspace = try Workspace()
        review = workspace.window()
    }

    @Test func theSearchIsThereWhileYouUseIt() async throws {
        defer { review.window.close() }
        let without = top
        #expect(list.search.isHidden && without == BarLook.height - 1)
        try review.press("/")
        #expect(!list.search.isHidden && list.search.hasKeyboard && top > without)
        try review.press("2")
        expectEqual(page.search, "2")
        // Esc takes the text with it, and the keys are the window's again.
        try review.press("Escape")
        #expect(list.search.isHidden && page.search.isEmpty && top == without)
        try review.press("4")
        expectEqual(page.section, .checks)
        // Its button does the same, both ways.
        list.toggleSearch()
        #expect(!list.search.isHidden && list.search.hasKeyboard)
        try review.press("2")
        list.toggleSearch()
        #expect(list.search.isHidden && page.search.isEmpty)
    }

    @Test func aSearchYouLeaveStaysOnlyWithText() async throws {
        defer { review.window.close() }
        try review.press("/")
        #expect(review.window.makeFirstResponder(list.list.table))
        await review.settle { list.search.isHidden }
        // The keyboard still goes where you sent it.
        #expect(review.window.firstResponder === list.list.table)
        try review.press("/")
        try review.press("2")
        #expect(review.window.makeFirstResponder(list.list.table))
        await review.settle { list.list.rows.count { $0.isSelectable } == 1 }
        #expect(!list.search.isHidden)
        // As Clear search does where nothing's found.
        page.search = ""
        await review.settle { list.search.isHidden }
    }

    // The table never lays out a row that's out of sight, so what's worked out has to be right.
    @Test func aRowIsAsHighAsItIsDrawn() throws {
        defer { review.window.close() }
        let words = "Move every amount from decimal numbers to whole minor units in the API"
        // GitHub takes the space off the end of a title.
        let titles = (24...words.count).map { String(words.prefix($0)) }
            .filter { !$0.hasSuffix(" ") }
        for width in stride(from: 280.0, through: 352, by: 8) {
            for text in titles {
                var row = try Workspace.row(1, .forReview)
                row.title = text
                func shape() -> QueueRowShape {
                    QueueRowShape(
                        QueueRow(row, isOpen: false, now: Workspace.now, zone: .gmt), width: width)
                }
                let seen = shape()
                let drawn = NSHostingView(rootView: QueueRowView(shape: seen).frame(width: width))
                expectEqual(drawn.fittingSize.height, seen.height)
                let title = NSHostingView(
                    rootView: Text(row.title).font(QueueLook.font(.name))
                        .tracking(QueueLook.tracking)
                        .lineHeight(.exact(points: QueueLook.titleLine))
                        .frame(width: width - QueueLook.left - QueueLook.right))
                let lines = (title.fittingSize.height / QueueLook.titleLine).rounded()
                expectEqual(seen.titleLines, min(2, Int(lines)))
                row.isNew = true
                expectEqual(shape().height, seen.height)
            }
        }
    }

    // Each heading has the colour of its group, and it's quieter where it isn't your move. The same
    // thin line comes before each one, and the last row before it has no line of its own.
    @Test func aLineEndsEachGroup() throws {
        defer { review.window.close() }
        workspace.source.list.queue = PRQueue([
            try Workspace.row(1, .forReview), try Workspace.row(2, .forReview),
            try Workspace.row(3, .readyToMerge), try Workspace.row(4, .waiting),
            try Workspace.row(5, .merged), try Workspace.row(6, .closed),
        ])
        func rows() -> [BifrostReviewsUI.TableRow] {
            QueueRows.make(page) { QueueRows.narrow($0, width: 320) }
        }
        func lines() -> [CGFloat?] { rows().filter { $0.id.hasPrefix("line:") }.map(\.height) }
        let tints = rows().filter(\.isHeading).compactMap(\.tint)
        expectEqual(
            tints.map(\.colour),
            [Look.asked, Look.passed, Look.waiting, Look.merged, Look.failed])
        #expect(tints[1].start > tints[2].start && tints[2] != tints[3])
        expectEqual(lines(), [1, 1, 1, 1])
        // Merged and Closed start folded.
        #expect(rows().first?.isHeading == true && rows().last?.isHeading == true)
        expectEqual(rows().filter(\.isSelectable).map(\.hasLine), [true, false, false, false])
        page.fold(.readyToMerge)
        expectEqual(lines(), [1, 1, 1, 1])
        // The table of all pull requests has none.
        let wide = QueueRows.make(page, isWide: true) { QueueRows.wide($0, width: 1280) }
        #expect(!wide.contains { $0.id.hasPrefix("line:") || $0.tint != nil || !$0.hasLine })
    }

    // An empty box closes when it loses the keyboard. If a press on the button did that, the click
    // would open it again.
    @Test func aClickClosesAnEmptySearch() async throws {
        defer { review.window.close() }
        let list = PRListController(page: page, bar: ReviewBarState())
        let window = SnapshotWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.view
        list.onLeave = { [weak window] in window?.makeFirstResponder(nil) }
        let clicks = try RealClicks(window)
        defer { clicks.close() }
        window.layoutIfNeeded()
        let button = CGPoint(x: 320 - 48, y: list.view.isFlipped ? 20 : 580)
        for isOpen in [true, false, true] {
            try clicks.click(.left, at: button, in: list.view)
            await waitUntil { list.search.isHidden != isOpen }
            // Whatever the click still has to do is done after a turn or two.
            for _ in 0..<5 { await Task.yield() }
            #expect(list.search.isHidden != isOpen && list.search.hasKeyboard == isOpen)
        }
    }

    @Test func theMenuOfFilter() async throws {
        defer { review.window.close() }
        let other = try #require(PRKey(text: "Owner/web-shop#7"))
        workspace.source.list.queue = PRQueue([
            try Workspace.row(1),
            PRQueueRow(
                id: other, group: .waiting, title: "Change 7", reason: PRReason("Checks running")),
        ])
        var ran: [ReviewCommand] = []
        func menu() -> NSMenu { QueueMenu.menu(page) { ran.append($0) } }
        func press(_ title: String) {
            let menu = menu()
            menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
        }
        func on() -> [String] { menu().items.filter { $0.state == .on }.map(\.title) }
        expectEqual(
            menu().items.map(\.title),
            ["New", "repo", "web-shop", "", "All pull requests", "Hide list", "Refresh"])
        press("web-shop")
        #expect(page.repo == other.repo && on() == ["web-shop"])
        press("repo")
        #expect(page.repo?.name == "repo" && on() == ["repo"])
        press("repo")
        press("New")
        #expect(page.repo == nil && page.onlyNew && on() == ["New"])
        for title in ["All pull requests", "Hide list", "Refresh"] { press(title) }
        expectEqual(ran, [.allPullRequests, .pullRequests, .refresh])
        expectEqual(menu().items.last?.badge?.stringValue, "12:00")
        workspace.source.list.isRefreshing = true
        expectEqual(menu().items.last?.isEnabled, false)
    }
}
