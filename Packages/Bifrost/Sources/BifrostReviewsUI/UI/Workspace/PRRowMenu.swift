// The menu of a row in the review window's list: a right-click on it. Only what can act now is in
// it.
import AppKit
import BifrostReviews
import Foundation

@MainActor
enum PRRowMenu {
    // now: a snooze starts at the click, so its item says when it ends.
    // merge: opens the sheet of Merge. nil: it can't be merged from here now.
    static func menu(
        _ row: PRQueueRow, links: ReviewPageLinks, now: Date, merge: (@MainActor () -> Void)? = nil
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(
            .running("Open on GitHub", isOn: links.openOnGitHub != nil) {
                links.openOnGitHub?(row.id)
            })
        menu.addItem(
            .running("Copy link") { links.copy(row.id.webURL.absoluteString) })
        if let merge {
            menu.addItem(.separator())
            menu.addItem(.running(MergeWay.open, merge))
        }
        guard !row.actions.isEmpty else { return menu }
        menu.addItem(.separator())
        for action in row.actions {
            let name = title(action, until: now.addingTimeInterval(links.list().snooze))
            // There's no agent in a build that only reads, and it says so rather than do nothing.
            let isOff = links.readsOnly && [.review, .fullReview].contains(action)
            menu.addItem(
                .running(isOff ? "\(name) (off in this version)" : name, isOn: !isOff) {
                    links.run(command(action, row.id))
                })
        }
        return menu
    }

    private static func title(_ action: PRQueueRow.Action, until end: Date) -> String {
        switch action {
        case .review: "Review with Huginn"
        case .fullReview: ReviewsMenuItem.fullReview.label
        case .cancelReview: "Cancel Huginn\u{2019}s review"
        case .snooze: "Snooze until \(end.formatted(date: .omitted, time: .shortened))"
        case .endSnooze: "Unsnooze"
        case .clear: "Remove from list"
        }
    }

    private static func command(_ action: PRQueueRow.Action, _ pr: PRKey) -> ReviewsCommand {
        switch action {
        case .review: .review(pr)
        case .fullReview: .fullReview(pr)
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
    static func running(
        _ title: String, isOn: Bool = true, _ run: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let target = MenuRun(run)
        let item = NSMenuItem(title: title, action: #selector(MenuRun.chosen), keyEquivalent: "")
        item.target = target
        item.isEnabled = isOn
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
