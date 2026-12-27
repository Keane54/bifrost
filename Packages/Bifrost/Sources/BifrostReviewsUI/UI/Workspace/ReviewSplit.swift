// The panels of the review window (docs/behaviour/review-window.md, "The bar and the panels"): the
// pull requests at the left, the open one in the middle and Notes at the right, the files at the
// left of the code, and the session under it or at its side (SessionSplit). They're the Mac's own
// split views, which remember the dividers and the folds. Bifrost adds which ones have to go when
// there's no room for the code (PanelRoom), and that a panel that goes gives the focus back.
import AppKit
import BifrostLook
import SwiftUI

@MainActor
final class ReviewSplit: NSSplitViewController {
    let page: ReviewPage
    let bar = ReviewBarState()
    let list: PRListController
    let content: ReviewContent
    let main: ReviewMain
    let listItem: NSSplitViewItem
    var notesItem: NSSplitViewItem { main.panels.notesItem }
    var session: SessionSplit { main.panels.session }
    private var filesItem: NSSplitViewItem { content.files.listItem }
    // What you've chosen, whatever there's room for.
    private(set) var wants = PanelRoom(list: true, files: true, notes: false)
    // The ones you've asked for while there was no room.
    private var pinned = PanelRoom(list: false, files: false, notes: false)
    // Every panel is away while you read. It lies over what you've chosen.
    private(set) var isCodeOnly = false
    private var isArranging = false
    private var arrangedWidth: CGFloat = 0
    // The session ended while you were in it.
    var onSessionEnded: () -> Void = {}
    // The panels that were folded when this was last looked at.
    private var folded: Set<ObjectIdentifier> = []
    private var panels: [NSSplitViewItem] { [listItem, filesItem, notesItem] }

    // remembers: macOS keeps the dividers and the folds in the app's defaults. Off in a test.
    init(page: ReviewPage, remembers: Bool) {
        self.page = page
        list = PRListController(page: page, bar: bar)
        content = ReviewContent(page: page, remembers: remembers)
        main = ReviewMain(page: page, bar: bar, content: content, remembers: remembers)
        listItem = NSSplitViewItem(viewController: list)
        listItem.canCollapse = true
        listItem.minimumThickness = 280
        listItem.maximumThickness = 480
        // A split opens each panel as wide as its view is by then, unless macOS remembers another
        // width.
        list.view.setFrameSize(NSSize(width: PanelRoom.list, height: 800))
        // A wider window is for what's beside it.
        listItem.holdingPriority = .init(260)
        super.init(nibName: nil, bundle: nil)
        splitView = HairSplitView()
        let middle = NSSplitViewItem(viewController: main)
        middle.minimumThickness = 300
        splitViewItems = [listItem, middle]
        if remembers { splitView.autosaveName = "review-window" }
        list.onLeave = { [weak self] in self?.focusContent() }
        content.files.list.onLeave = { [weak self] in self?.focusContent() }
        page.focusCode = { [weak self] in self?.focusContent() }
        page.writing.leave = { [weak self] in self?.focusContent() }
        page.writing.hasKeyboard = { [weak self] id in
            (self?.view.window?.firstResponder as? WritingTextView)?.box == id
        }
        page.files.onDrawn = { [weak self] in self?.content.focusCodeIfFree() }
        page.toggleFiles = { [weak self] in
            guard let self else { return }
            toggle(filesItem)
        }
        page.togglePanel = { [weak self] in
            guard let self else { return }
            toggle(notesItem)
        }
        page.toggleOnlyCode = { [weak self] in self?.toggleCodeOnly() }
        folded = foldedNow
        // A divider can fold a panel as well.
        for split in [splitView, content.files.splitView, main.panels.splitView] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(resized),
                name: NSSplitView.didResizeSubviewsNotification, object: split)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - The panels

    func toggle(_ item: NSSplitViewItem) {
        let opens = item.isCollapsed
        if item === listItem {
            wants.list = opens
            isCodeOnly = false
            pinned.list = false
            pinned.list = opens && !room.list
        } else if item === notesItem {
            wants.notes = opens
            isCodeOnly = false
        } else {
            wants.files = opens
            isCodeOnly = false
            pinned.files = false
            pinned.files = opens && !room.files
        }
        arrange()
    }

    // Leaves only the code, or brings back what you'd chosen.
    func toggleCodeOnly() {
        guard isCodeOnly || place != .other else { return }
        isCodeOnly.toggle()
        arrange()
    }

    private var place: PanelRoom.Page {
        // One commit has the room of Files, so nothing moves when you go from one to the other.
        if page.isPageOpen, !page.steps.isOpen { return .fix }
        guard page.showsFiles || page.steps.isOpen else { return .other }
        return page.files.choices.sideBySide ? .codeSideBySide : .code
    }

    // The panel at the right is only there beside the code.
    private var isCode: Bool { place == .code || place == .codeSideBySide }

    private var room: PanelRoom {
        let window = Double(view.bounds.width)
        let usual = PanelRoom.usual(window)
        return PanelRoom(
            wants: wants, page: place, reading: isCodeOnly, pinned: pinned, width: window,
            listWidth: width(list, usual.list), filesWidth: width(content.files.list, usual.files),
            notesWidth: PanelRoom.notes, session: sessionWidth ?? 0)
    }

    // How wide the session can be at the side. The two lists make room for it, unless you've asked
    // for one that had gone. nil: there's no room.
    private var roomAtSide: Double? {
        let window = Double(view.bounds.width)
        let usual = PanelRoom.usual(window)
        let room =
            window - (pinned.list && wants.list ? usual.list : 0)
            - (pinned.files && wants.files && place != .other ? usual.files : 0)
            - (wants.notes && isCode ? PanelRoom.notes : 0) - SessionSplit.leastCode
        return room < SessionSplit.leastWidth
            ? nil : min(room, page.files.choices.sessionWidth ?? SessionSplit.usualWidth)
    }

    // nil: it's under the code, or not there.
    private var sessionWidth: Double? {
        guard page.session != nil, page.files.choices.sessionIsBeside == true else { return nil }
        return roomAtSide
    }

    // Folds what there's no room for, and brings the rest back. It's asked when the window gets
    // another width and when you go somewhere else, and never while you drag a divider.
    func arrange() {
        guard !isArranging else { return }
        if place == .other { isCodeOnly = false }
        guard view.bounds.width > 0 else { return }
        isArranging = true
        defer { isArranging = false }
        arrangedWidth = view.bounds.width
        let usual = PanelRoom.usual(Double(view.bounds.width))
        let room = room
        let atSide = sessionWidth
        fold(listItem, !room.list || page.showsTable)
        fold(filesItem, !room.files)
        fold(notesItem, !room.notes || page.pr == nil)
        size(
            listItem, in: splitView, to: usual.list, from: PanelRoom.lists + PanelRoom.oldLists)
        size(filesItem, in: content.files.splitView, to: usual.files, from: PanelRoom.fileLists)
        let sessionPlace = SessionPlace(
            isBeside: atSide != nil, canMove: atSide != nil || roomAtSide != nil)
        if page.sessionPlace != sessionPlace { page.sessionPlace = sessionPlace }
        let hadFocus = session.pane.hasFocus
        session.show(page.session?.id, width: atSide)
        if hadFocus, !session.pane.hasFocus {
            focusContent()
            // Closing it yourself, or going somewhere else, forgets it.
            if page.session == nil, let pr = page.pr, page.openSessions[pr] != nil {
                onSessionEnded()
            }
        }
        returnFocus()
        tell()
    }

    private func fold(_ item: NSSplitViewItem, _ isFolded: Bool) {
        if item.isCollapsed != isFolded { item.isCollapsed = isFolded }
    }

    // A large window has room for wider lists. One you've dragged keeps the width you gave it.
    private func size(
        _ item: NSSplitViewItem, in split: NSSplitView, to usual: Double, from known: [Double]
    ) {
        // Moving the divider of a folded one would open it.
        guard !item.isCollapsed,
            let width = item.viewController.viewIfLoaded.map({ Double($0.frame.width) }),
            width != usual, known.contains(width)
        else { return }
        // On its own, setPosition leaves a list that gets narrower 20 too wide.
        let limits = (item.minimumThickness, item.maximumThickness)
        item.minimumThickness = usual
        item.maximumThickness = usual
        split.setPosition(usual, ofDividerAt: 0)
        item.minimumThickness = limits.0
        item.maximumThickness = limits.1
    }

    // One you've made wider yourself doesn't have to go for that.
    private func width(_ panel: NSViewController, _ usual: Double) -> Double {
        let width = panel.viewIfLoaded.map { Double($0.frame.width) } ?? 0
        return width > 0 ? min(width, usual) : usual
    }

    // What you've chosen, for macOS to remember.
    func restore() {
        session.show(nil, width: nil)
        isArranging = true
        fold(listItem, !wants.list)
        fold(filesItem, !wants.files)
        fold(notesItem, !wants.notes)
        // macOS only writes it down after a layout, and there's none once the window has gone.
        view.layoutSubtreeIfNeeded()
        isArranging = false
    }

    // The bars show what's there.
    private func tell() {
        if bar.isListHidden != listItem.isCollapsed { bar.isListHidden = listItem.isCollapsed }
        if page.showsPanel == notesItem.isCollapsed { page.showsPanel = !notesItem.isCollapsed }
        if page.showsOnlyCode != isCodeOnly { page.showsOnlyCode = isCodeOnly }
        if page.showsFileList == filesItem.isCollapsed {
            page.showsFileList = !filesItem.isCollapsed
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // macOS has put back what it remembered.
        wants = PanelRoom(
            list: !listItem.isCollapsed, files: !filesItem.isCollapsed,
            notes: !notesItem.isCollapsed)
    }

    // The window has another size. It isn't done during the layout, as a panel that folds in the
    // middle of one has no width of its own any more and comes back as wide as it may be.
    func windowResized() {
        if view.bounds.width != arrangedWidth { arrange() }
    }

    // MARK: - The focus

    @objc private func resized(_ note: Notification) {
        guard !isArranging else { return }
        // Somebody dragged a divider all the way, or back.
        if view.bounds.width == arrangedWidth, foldedNow != folded {
            if changed(listItem) { wants.list = !listItem.isCollapsed }
            if changed(filesItem) { wants.files = !filesItem.isCollapsed }
            if changed(notesItem) { wants.notes = !notesItem.isCollapsed }
            tell()
        }
        returnFocus()
    }

    private func changed(_ item: NSSplitViewItem) -> Bool {
        item.isCollapsed != folded.contains(ObjectIdentifier(item))
    }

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
        view.window?.makeFirstResponder(
            page.showsTable ? main.all.list.table : content.focusTarget)
    }

    func focusSearch() {
        guard !page.showsTable else { return main.search.focus() }
        if listItem.isCollapsed { toggle(listItem) }
        list.focusSearch()
    }
}

// A split with a line of 1 between its panels.
final class HairSplitView: NSSplitView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isVertical = true
        dividerStyle = .thin
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var dividerColor: NSColor { Look.hairline.nsColor }
}

// Everything beside the queue: its bar, the open pull request with Notes, and the table of all of
// them, which takes the place of both.
@MainActor
final class ReviewMain: NSViewController {
    let page: ReviewPage
    let bar: ReviewBarState
    let panels: NotesSplit
    let all: AllPullRequests
    let search = SearchBox("Search pull requests")

    init(page: ReviewPage, bar: ReviewBarState, content: ReviewContent, remembers: Bool) {
        self.page = page
        self.bar = bar
        panels = NotesSplit(page: page, content: content, remembers: remembers)
        all = AllPullRequests(page: page)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        search.onType = { [page] in page.search = $0 }
        search.onLeave = { [weak self] in self?.focusTable() }
        search.onGo = { [weak self] in self?.focusTable() }
        let top = BarHost(rootView: AnyView(ReviewBar(page: page, state: bar, search: search)))
        // It's as high as what it says, so without that there's nothing.
        let notice = NSHostingView(rootView: DraftNotice(page: page))
        notice.sizingOptions = [.intrinsicContentSize]
        notice.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let view = FilledView(SoftLook.page)
        addChild(panels)
        addChild(all)
        for part in [top, notice, panels.view, all.view] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            part.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            part.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        for part in [panels.view, all.view] {
            part.topAnchor.constraint(equalTo: notice.bottomAnchor).isActive = true
            part.bottomAnchor.constraint(equalTo: view.bottomAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor),
            top.heightAnchor.constraint(equalToConstant: BarLook.height),
            notice.topAnchor.constraint(equalTo: top.bottomAnchor),
        ])
        all.view.isHidden = true
        self.view = view
    }

    private func focusTable() { view.window?.makeFirstResponder(all.list.table) }

    func show(table isUp: Bool) {
        guard all.view.isHidden == isUp else { return }
        all.view.isHidden = !isUp
        panels.view.isHidden = isUp
        view.layoutSubtreeIfNeeded()
        all.show(isUp)
    }
}

// The open pull request with the session, and Notes at its right.
@MainActor
final class NotesSplit: NSSplitViewController {
    let notesItem: NSSplitViewItem
    let session: SessionSplit

    init(page: ReviewPage, content: ReviewContent, remembers: Bool) {
        session = SessionSplit(page: page, content: content)
        let notes = NSHostingController(rootView: PanelView(page: page))
        notes.sizingOptions = []
        notesItem = NSSplitViewItem(viewController: notes)
        notesItem.canCollapse = true
        notesItem.minimumThickness = PanelTabs.least
        notesItem.maximumThickness = 460
        notes.view.setFrameSize(NSSize(width: PanelRoom.notes, height: 800))
        notesItem.holdingPriority = .init(260)
        notesItem.isCollapsed = true
        super.init(nibName: nil, bundle: nil)
        splitView = HairSplitView()
        let middle = NSSplitViewItem(viewController: session)
        middle.minimumThickness = 300
        splitViewItems = [middle, notesItem]
        if remembers { splitView.autosaveName = "review-window-notes" }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

// The four views of the open pull request. Each stays as it was while another one shows.
@MainActor
final class ReviewContent: NSViewController {
    let page: ReviewPage
    let files: FilesSplit
    private let overview: NSViewController
    private let feedback: NSViewController
    private let checks: NSViewController
    // The page of a fix, of a resolved merge or of one commit, over whichever of the
    // four you came from.
    private let over: NSViewController
    private(set) var section: ReviewSection?
    private(set) var showsPage = false

    init(page: ReviewPage, remembers: Bool) {
        self.page = page
        files = FilesSplit(page: page, remembers: remembers)
        let overview = NSHostingController(rootView: OverviewView(page: page))
        let feedback = NSHostingController(rootView: FeedbackView(page: page))
        let checks = NSHostingController(rootView: ChecksView(page: page))
        let over = NSHostingController(
            rootView: PageOver(page: page).environment(page.sheetRoom))
        overview.sizingOptions = []
        feedback.sizingOptions = []
        checks.sizingOptions = []
        over.sizingOptions = []
        self.overview = overview
        self.feedback = feedback
        self.checks = checks
        self.over = over
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        for child in [overview, feedback, files, checks, over] {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: view.topAnchor),
                child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
        show(page.section, isPage: page.isPageOpen)
    }

    private func controller(_ section: ReviewSection) -> NSViewController {
        switch section {
        case .overview: overview
        case .feedback: feedback
        case .files: files
        case .checks: checks
        }
    }

    func show(_ new: ReviewSection, isPage: Bool) {
        guard new != section || isPage != showsPage else { return }
        let hadFocus =
            section.map { holdsFocus((showsPage ? over : controller($0)).view) } ?? false
        section = new
        showsPage = isPage
        for one in ReviewSection.allCases { controller(one).view.isHidden = isPage || one != new }
        over.view.isHidden = !isPage
        if hadFocus { view.window?.makeFirstResponder(focusTarget) }
        focusCodeIfFree()
    }

    // The keys move the caret as soon as there's code, unless the focus is in a list or a text box.
    // It's with the window itself after Overview, and when the code before went away.
    func focusCodeIfFree() {
        guard let window = view.window, window.firstResponder === window, let code = focusTarget
        else { return }
        window.makeFirstResponder(code)
    }

    private func holdsFocus(_ view: NSView) -> Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    // The code when it shows, or else the view itself, whose keys go up to the window.
    var focusTarget: NSView? {
        if showsPage { return FilesSplit.code(in: over.view) }
        return section == .files ? files.code : nil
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
        listItem = NSSplitViewItem(viewController: list)
        listItem.canCollapse = true
        listItem.minimumThickness = 180
        listItem.maximumThickness = 420
        list.view.setFrameSize(NSSize(width: PanelRoom.files, height: 800))
        listItem.holdingPriority = .init(260)
        let viewer = NSHostingController(rootView: FilesView(page: page))
        viewer.sizingOptions = []
        self.viewer = viewer
        super.init(nibName: nil, bundle: nil)
        splitView = HairSplitView()
        let code = NSSplitViewItem(viewController: viewer)
        // The narrowest window has room for this with every panel you can ask for beside it.
        code.minimumThickness = 160
        splitViewItems = [listItem, code]
        if remembers { splitView.autosaveName = "review-window-files" }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // The view of the code that takes the keys, once there's code.
    var code: NSView? { Self.code(in: viewer.view) }

    static func code(in view: NSView) -> NSView? { find(CodeView.identifier, in: view) }

    private static func find(_ id: NSUserInterfaceItemIdentifier, in view: NSView) -> NSView? {
        if view.identifier == id { return view }
        for child in view.subviews {
            if let found = find(id, in: child) { return found }
        }
        return nil
    }
}
