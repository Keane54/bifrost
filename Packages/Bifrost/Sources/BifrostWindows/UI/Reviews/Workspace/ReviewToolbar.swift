// The toolbar of the review window: the list's button, the three views, what's rarely needed, and
// the Notes button. The title beside them is the window's own.
import AppKit
import BifrostReviews

@MainActor
final class ReviewToolbar: NSObject, NSToolbarDelegate {
    private static let sections = NSToolbarItem.Identifier("review-sections")
    private static let more = NSToolbarItem.Identifier("review-more")
    private static let notes = NSToolbarItem.Identifier("review-notes")

    let toolbar = NSToolbar(identifier: "review-window")
    var run: (ReviewCommand) -> Void = { _ in }
    private weak var split: ReviewSplit?
    private let views: NSSegmentedControl
    private let moreItem = NSMenuToolbarItem(itemIdentifier: ReviewToolbar.more)

    init(split: ReviewSplit) {
        self.split = split
        views = NSSegmentedControl(
            labels: ReviewSection.allCases.map(\.title), trackingMode: .selectOne, target: nil,
            action: nil)
        super.init()
        views.target = self
        views.action = #selector(picked)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.sections]
    }

    func show(_ section: ReviewSection, isOpen: Bool) {
        views.isEnabled = isOpen
        views.selectedSegment =
            isOpen ? ReviewSection.allCases.firstIndex(of: section) ?? -1 : -1
        moreItem.isEnabled = isOpen
    }

    @objc private func picked() {
        run([.overview, .files, .checks][views.selectedSegment])
    }

    @objc private func toggleNotes() { run(.notes) }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.sections,
            .flexibleSpace, Self.more, .inspectorTrackingSeparator, .flexibleSpace, Self.notes,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar isInserted: Bool
    ) -> NSToolbarItem? {
        switch id {
        case Self.sections:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "View"
            item.view = views
            return item
        case Self.more:
            moreItem.label = "More"
            moreItem.toolTip = "More"
            moreItem.image = NSImage(
                systemSymbolName: "ellipsis", accessibilityDescription: "More")
            moreItem.showsIndicator = false
            moreItem.autovalidates = false
            let menu = NSMenu()
            menu.addItem(
                .running("Open on GitHub") { [weak self] in self?.run(.openOnGitHub) })
            menu.addItem(
                .running("Keyboard Shortcuts") { [weak self] in self?.run(.shortcuts) })
            moreItem.menu = menu
            return moreItem
        case Self.notes:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Notes"
            item.toolTip = "Notes"
            item.image = NSImage(
                systemSymbolName: "sidebar.trailing", accessibilityDescription: "Notes")
            item.isBordered = true
            item.autovalidates = false
            item.target = self
            item.action = #selector(toggleNotes)
            return item
        default: return nil
        }
    }
}
