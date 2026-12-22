// The menu of a row in the review window's list: a right-click on it. Only what can act now is in
// it.
import AppKit
import BifrostReviews

@MainActor
enum PRRowMenu {
    static func menu(_ row: PRQueueRow, links: ReviewPageLinks) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(
            .running("Open on GitHub") { links.openOnGitHub(row.id) })
        menu.addItem(
            .running("Copy Link") { links.copy(row.id.webURL.absoluteString) })
        guard !row.actions.isEmpty else { return menu }
        menu.addItem(.separator())
        for action in row.actions {
            menu.addItem(
                .running(title(action)) { links.run(command(action, row.id)) })
        }
        return menu
    }

    private static func title(_ action: PRQueueRow.Action) -> String {
        switch action {
        case .review: "Review with Agent"
        case .cancelReview: "Cancel Agent Review"
        case .snooze: "Snooze"
        case .endSnooze: "End Snooze"
        case .clear: "Remove from List"
        }
    }

    private static func command(_ action: PRQueueRow.Action, _ pr: PRKey) -> ReviewsCommand {
        switch action {
        case .review: .review(pr)
        case .cancelReview: .cancelReview(pr)
        case .snooze: .pause(pr)
        case .endSnooze: .endPause(pr)
        case .clear: .clear([pr])
        }
    }
}

extension NSMenuItem {
    // An item that runs a closure. The item keeps what runs it, as a target is only a weak link.
    @MainActor
    static func running(_ title: String, _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let target = MenuRun(run)
        let item = NSMenuItem(title: title, action: #selector(MenuRun.chosen), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }
}

@MainActor
private final class MenuRun: NSObject {
    private let run: @MainActor () -> Void

    init(_ run: @escaping @MainActor () -> Void) { self.run = run }

    @objc func chosen() { run() }
}
