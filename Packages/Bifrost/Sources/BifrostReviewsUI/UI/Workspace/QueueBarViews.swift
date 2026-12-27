// The bar over the list of the review window (docs/behaviour/review-window.md, "The list").
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import BifrostWindows
import SwiftUI

// Whether the search is there, for its button and for the chips under it.
@MainActor
@Observable
final class QueueSearch {
    var isOpen = false
}

struct QueueBar: View {
    let page: ReviewPage
    let state: ReviewBarState
    let box: QueueSearch
    let search: () -> Void
    let filter: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            BarButton("Search", "magnifyingglass", key: "/", isOn: box.isOpen, run: search)
            BarButton(
                "Filter", "line.3.horizontal.decrease", isOn: page.onlyNew || page.repo != nil,
                run: filter)
        }
        .padding(.trailing, Self.side)
        .modifier(BarSurface(state: state))
    }

    static let side: CGFloat = 8
}

// What Filter opens: what to leave in the list, and what else there is to do with it.
@MainActor
enum QueueMenu {
    static func menu(_ page: ReviewPage, run: @escaping (ReviewCommand) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func pick(_ title: String, isOn: Bool, _ run: @escaping @MainActor () -> Void) {
            let item = NSMenuItem.running(title, run)
            item.state = isOn ? .on : .off
            menu.addItem(item)
        }
        pick("New", isOn: page.onlyNew) { page.onlyNew.toggle() }
        for repo in page.list.queue.repos {
            let isOn = page.repo == repo.name
            pick(repo.title, isOn: isOn) { page.repo = isOn ? nil : repo.name }
        }
        menu.addItem(.separator())
        // The keys only act from here while the menu is up. The window has them otherwise.
        func add(_ title: String, _ command: ReviewCommand, isOn: Bool = true) -> NSMenuItem {
            let item = NSMenuItem.running(title, isOn: isOn) { run(command) }
            item.keyEquivalent = command.key.map(String.init) ?? ""
            item.keyEquivalentModifierMask = []
            menu.addItem(item)
            return item
        }
        _ = add(
            "All pull requests", .allPullRequests,
            isOn: page.pr != nil && !page.list.queue.rows.isEmpty)
        _ = add("Hide list", .pullRequests)
        let list = page.list
        let refresh = add("Refresh", .refresh, isOn: list.phase == .on && !list.isRefreshing)
        if list.phase == .on, let poll = list.lastPoll {
            refresh.badge = NSMenuItemBadge(string: page.clock(poll))
        }
        return menu
    }

    // Under the button, which is the last one of the bar.
    static func open(_ menu: NSMenu, under bar: NSView) {
        let place = NSPoint(
            x: bar.bounds.maxX - QueueBar.side - menu.size.width,
            y: bar.isFlipped ? bar.bounds.maxY - 4 : bar.bounds.minY + 4)
        menu.popUp(positioning: nil, at: place, in: bar)
    }
}

// Brings back a list that's hidden, from the bar over the pull request.
struct ListButton: View {
    let state: ReviewBarState

    var body: some View {
        BarButton("Pull requests", "sidebar.leading", key: "Q") { state.run(.pullRequests) }
    }
}

struct LookAgainButton: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        let updated = QueueFoot.updated(page.list, now: page.now, zone: page.zone)
        BarButton("Refresh", "arrow.clockwise", tip: updated.map { "\($0). Refresh" }) {
            state.run(.refresh)
        }
        .disabled(page.list.phase != .on || page.list.isRefreshing)
    }
}
