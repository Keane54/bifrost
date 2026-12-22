// The panels of the review window (docs/behaviour/review-window.md, "Panels"): the pull requests at
// the left, the open one in the middle and Notes at the right, and the files at the left of the
// code. They're the Mac's own split views, which fold the lists when the window gets narrow and
// remember the dividers and the folds. Bifrost only adds that a panel that goes gives the focus
// back.
import AppKit
import BifrostLook
import SwiftUI

@MainActor
final class ReviewSplit: NSSplitViewController {
    let page: ReviewPage
    let list: PRListController
    let content: ReviewContent
    let listItem: NSSplitViewItem
    let notesItem: NSSplitViewItem
    // The panels that were open before Code Only folded them, while it's on.
    private var beforeCodeOnly: [NSSplitViewItem]?
    // The panels that were folded when this was last looked at.
    private var folded: Set<ObjectIdentifier> = []
    private var panels: [NSSplitViewItem] { [listItem, content.files.listItem, notesItem] }

    // remembers: macOS keeps the dividers and the folds in the app's defaults. Off in a test.
    init(page: ReviewPage, remembers: Bool) {
        self.page = page
        list = PRListController(page: page)
        content = ReviewContent(page: page, remembers: remembers)
        listItem = NSSplitViewItem(sidebarWithViewController: list)
        listItem.minimumThickness = 220
        listItem.maximumThickness = 400
        let notes = NSHostingController(rootView: NotesView())
        notes.sizingOptions = []
        notesItem = NSSplitViewItem(inspectorWithViewController: notes)
        notesItem.minimumThickness = 260
        notesItem.maximumThickness = 460
        notesItem.isCollapsed = true
        super.init(nibName: nil, bundle: nil)
        let middle = NSSplitViewItem(viewController: content)
        middle.minimumThickness = 480
        splitViewItems = [listItem, middle, notesItem]
        if remembers { splitView.autosaveName = "review-window" }
        list.onLeave = { [weak self] in self?.focusContent() }
        folded = foldedNow
        // A divider can fold a panel as well, and so can a narrow window.
        for split in [splitView, content.files.splitView] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(resized),
                name: NSSplitView.didResizeSubviewsNotification, object: split)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - The panels

    var isCodeOnly: Bool { beforeCodeOnly != nil }

    func toggle(_ item: NSSplitViewItem) {
        beforeCodeOnly = nil
        set(item, isFolded: !item.isCollapsed)
    }

    // Folds all three, and brings back the ones that were open.
    func toggleCodeOnly() {
        if let open = beforeCodeOnly {
            beforeCodeOnly = nil
            open.forEach { set($0, isFolded: false) }
        } else {
            beforeCodeOnly = panels.filter { !$0.isCollapsed }
            panels.forEach { set($0, isFolded: true) }
        }
    }

    func set(_ item: NSSplitViewItem, isFolded: Bool) {
        guard item.isCollapsed != isFolded else { return }
        item.isCollapsed = isFolded
        returnFocus()
    }

    // The toolbar's button and the menu both come here.
    override func toggleSidebar(_ sender: Any?) { toggle(listItem) }

    // MARK: - The focus

    @objc private func resized(_ note: Notification) { returnFocus() }

    private var foldedNow: Set<ObjectIdentifier> {
        Set(panels.filter(\.isCollapsed).map(ObjectIdentifier.init))
    }

    // The focus of a panel that has gone goes to the content. AppKit has often taken it off the
    // panel by now and left it with the window, where no arrow key does anything.
    private func returnFocus() {
        let now = foldedNow
        defer { folded = now }
        guard !now.isSubset(of: folded), let window = view.window else { return }
        let isInPanel =
            (window.firstResponder as? NSView).map { focus in
                panels.contains {
                    $0.isCollapsed && focus.isDescendant(of: $0.viewController.view)
                }
            } ?? false
        if isInPanel || window.firstResponder === window { focusContent() }
    }

    func focusContent() {
        view.window?.makeFirstResponder(content.focusTarget)
    }

    func focusSearch() {
        beforeCodeOnly = nil
        set(listItem, isFolded: false)
        list.focusSearch()
    }
}

// The three views of the open pull request. Each stays as it was while another one shows.
@MainActor
final class ReviewContent: NSViewController {
    let page: ReviewPage
    let files: FilesSplit
    private let overview: NSViewController
    private let checks: NSViewController
    private(set) var section: ReviewSection?

    init(page: ReviewPage, remembers: Bool) {
        self.page = page
        files = FilesSplit(page: page, remembers: remembers)
        let overview = NSHostingController(rootView: OverviewView(page: page))
        let checks = NSHostingController(rootView: ChecksView(page: page))
        overview.sizingOptions = []
        checks.sizingOptions = []
        self.overview = overview
        self.checks = checks
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        for child in [overview, files, checks] {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
        show(page.section)
    }

    private func controller(_ section: ReviewSection) -> NSViewController {
        switch section {
        case .overview: overview
        case .files: files
        case .checks: checks
        }
    }

    func show(_ new: ReviewSection) {
        guard new != section else { return }
        let hadFocus = section.map { holdsFocus(controller($0).view) } ?? false
        section = new
        for one in ReviewSection.allCases { controller(one).view.isHidden = one != new }
        if hadFocus { view.window?.makeFirstResponder(focusTarget) }
    }

    private func holdsFocus(_ view: NSView) -> Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    // The code when it shows, or else the view itself, whose keys go up to the window.
    var focusTarget: NSView? {
        section == .files ? files.code : nil
    }
}

// Files: the list at the left and the code beside it.
@MainActor
final class FilesSplit: NSSplitViewController {
    let list: FileListController
    let listItem: NSSplitViewItem
    private let viewer: NSViewController

    init(page: ReviewPage, remembers: Bool) {
        list = FileListController(page: page)
        listItem = NSSplitViewItem(contentListWithViewController: list)
        listItem.minimumThickness = 180
        listItem.maximumThickness = 420
        listItem.canCollapse = true
        let viewer = NSHostingController(rootView: FilesView(page: page))
        viewer.sizingOptions = []
        self.viewer = viewer
        super.init(nibName: nil, bundle: nil)
        let code = NSSplitViewItem(viewController: viewer)
        code.minimumThickness = 300
        splitViewItems = [listItem, code]
        if remembers { splitView.autosaveName = "review-window-files" }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // The view of the code that takes the keys, once there's code.
    var code: NSView? { Self.find(DiffList.identifier, in: viewer.view) }

    private static func find(_ id: NSUserInterfaceItemIdentifier, in view: NSView) -> NSView? {
        if view.identifier == id { return view }
        for child in view.subviews {
            if let found = find(id, in: child) { return found }
        }
        return nil
    }
}

private struct NotesView: View {
    var body: some View {
        Text("No notes")
            .foregroundStyle(ThemeTokens.textDim.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
