// The list at the left of the review window: its own part of the bar, a search that's there while
// you use it, and the groups (docs/behaviour/review-window.md, "The list").
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
final class PRListController: NSViewController {
    static let signInCommand = "gh auth login -s workflow"

    let page: ReviewPage
    let bar: ReviewBarState
    let search = SearchBox("Search pull requests")
    let list = RowTable(look: RowLook(line: SoftLook.listLine, stripe: Look.accent))
    // Leaving the search, or Return in the list, gives the focus back to the content.
    var onLeave: () -> Void = {}
    private let box = QueueSearch()
    private var belowSearch: NSLayoutConstraint?
    private var belowBar: NSLayoutConstraint?
    private var follow: Task<Void, Never>?
    // The pull request the list was last scrolled to.
    private var revealed: PRKey?
    // The width the heights of the rows were worked out for.
    private var width: CGFloat = 0
    private var height: CGFloat = 0

    init(page: ReviewPage, bar: ReviewBarState) {
        self.page = page
        self.bar = bar
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit { follow?.cancel() }

    override func loadView() {
        search.onType = { [page] in page.search = $0 }
        search.closes = true
        search.onLeave = { [weak self] in self?.closeSearch() }
        search.onGo = { [weak self] in self?.openFirst() }
        // The focus is still on its way then, and hiding the box would send it somewhere else.
        search.onEnd = { [weak self] in Task { self?.showSearch() } }
        list.table.setAccessibilityLabel("Pull requests")
        list.onSelect = { [weak self] _, last in
            guard let self else { return }
            if let row = page.queue.rows.first(where: { Self.id($0.id) == last }) {
                page.open(row.id)
            } else {
                // A click below the last row. The open one stays marked.
                refresh()
            }
        }
        list.onReturn = { [weak self] in self?.onLeave() }
        list.onPointer = { [weak self] in self?.page.pointer(isOverList: $0) }
        list.onPointed = { [weak self] in self?.page.pointer(isOn: $0) }
        let top = BarHost(rootView: AnyView(EmptyView()))
        top.rootView = AnyView(
            QueueBar(
                page: page, state: bar, box: box,
                search: { [weak self] in self?.toggleSearch() },
                filter: { [weak self, weak top] in
                    guard let self, let top else { return }
                    QueueMenu.open(QueueMenu.menu(page) { self.bar.run($0) }, under: top)
                }))
        // As wide as the list also when it's empty, or it would hold the list at its narrowest.
        let chips = NSHostingView(
            rootView: FilterChips(page: page, box: box).frame(maxWidth: .infinity))
        let foot = NSHostingView(rootView: QueueFoot(page: page))
        for view in [chips, foot] as [NSView] {
            view.setContentHuggingPriority(.required, for: .vertical)
            // What's in them never decides how wide the list is.
            view.setContentHuggingPriority(.init(1), for: .horizontal)
            view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        }
        chips.sizingOptions = .intrinsicContentSize
        foot.sizingOptions = .intrinsicContentSize
        let view = FilledView(SoftLook.sideBar)
        for part in [top, search, chips, list, foot] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        for part in [top, chips, list, foot] as [NSView] {
            part.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            part.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        belowSearch = chips.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8)
        belowBar = chips.topAnchor.constraint(equalTo: top.bottomAnchor)
        belowBar?.isActive = true
        search.isHidden = true
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor),
            top.heightAnchor.constraint(equalToConstant: BarLook.height),
            search.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            // A band has a line on top, which lies on the one under the bar.
            list.topAnchor.constraint(equalTo: chips.bottomAnchor, constant: -1),
            list.bottomAnchor.constraint(equalTo: foot.topAnchor),
            foot.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.view = view
        refresh()
        let changes = Observations { [page] in page.listSeen }
        follow = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
    }

    // A row's height depends on where its title breaks.
    override func viewDidLayout() {
        super.viewDidLayout()
        let size = list.contentView.bounds.size
        // Only what's there instead of a list is as high as the view.
        guard size.width != width || size.height != height && QueueRows.isEmpty(page) else {
            return
        }
        (width, height) = (size.width, size.height)
        refresh()
    }

    // Shows the list of now. A list that says the same changes nothing at all.
    func refresh() {
        search.show(page.search)
        showSearch()
        list.show(
            QueueRows.make(page, height: height) { QueueRows.narrow($0, width: self.width) })
        list.select(page.pr.map { [Self.id($0)] } ?? [])
        // Only when another one opens, and never because of a poll.
        if page.pr != revealed, list.canScroll {
            revealed = page.pr
            if let pr = page.pr { list.scroll(to: Self.id(pr)) }
        }
    }

    // MARK: - The search

    func focusSearch() {
        showSearch(true)
        search.focus()
    }

    // The button opens it and closes it.
    func toggleSearch() {
        if box.isOpen { closeSearch() } else { focusSearch() }
    }

    private func closeSearch() {
        page.search = ""
        onLeave()
        refresh()
    }

    // It's there while you're in it, and while it leaves something out of the list.
    private func showSearch(_ isWanted: Bool = false) {
        let isOpen = isWanted || search.hasKeyboard || !page.search.isEmpty
        guard isOpen != box.isOpen else { return }
        box.isOpen = isOpen
        search.isHidden = !isOpen
        // The one that goes first, as both can't hold at once.
        (isOpen ? belowBar : belowSearch)?.isActive = false
        (isOpen ? belowSearch : belowBar)?.isActive = true
    }

    private func openFirst() {
        refresh()
        if let first = page.queue.rows.first?.id { page.open(first) }
        view.window?.makeFirstResponder(list.table)
    }

    // GitHub can write one repository in two cases, and it's the same row then.
    static func id(_ pr: PRKey) -> String { pr.text.lowercased() }
}

// MARK: - The rows

// The rows of the list and of the table of all pull requests. They're the same ones in the same
// order, and only the table has the small headings of Waiting.
@MainActor
enum QueueRows {
    // How a row looks and how high it is.
    struct Made {
        var height: CGFloat
        var shows: AnyHashable
        var view: @MainActor () -> AnyView
    }

    static func narrow(_ row: QueueRow, width: CGFloat) -> Made {
        // It has no width before its first layout.
        let shape = QueueRowShape(row, width: width > 0 ? width : PanelRoom.list)
        return Made(
            height: shape.height, shows: shape, view: { AnyView(QueueRowView(shape: shape)) })
    }

    static func wide(_ row: QueueRow, width: CGFloat) -> Made {
        let shape = AllRowShape(row, columns: TableColumns(width: width > 0 ? width : 1280))
        return Made(
            height: shape.height, shows: shape, view: { AnyView(AllRowView(shape: shape)) })
    }

    static func heading(_ group: PRQueue.Group, _ page: ReviewPage) -> QueueHeading {
        QueueHeading(
            group: group.id, count: page.queue.count(group), new: group.new,
            isFolded: page.isFolded(group.id))
    }

    static func isEmpty(_ page: ReviewPage) -> Bool {
        note(page, page.list, page.queue) != nil
    }

    static func make(
        _ page: ReviewPage, isWide: Bool = false, height: CGFloat = 0, row make: (QueueRow) -> Made
    ) -> [TableRow] {
        let list = page.list
        let queue = page.queue
        if let note = note(page, list, queue) {
            return [
                TableRow(
                    id: "note", height: max(160, height.rounded(.down)), isSelectable: false,
                    shows: note,
                    view: { AnyView(QueueNote(note: note, page: page)) })
            ]
        }
        var rows: [TableRow] = []
        if list.queue.first == nil {
            rows.append(
                TableRow(
                    id: "nothing", height: 72, isSelectable: false, shows: queue.isPart,
                    view: { AnyView(NothingToDo(isPart: queue.isPart)) }))
        }
        let unsent = page.unsent
        var isAfterFolded: Bool?
        for group in queue.groups where !group.rows.isEmpty {
            let head = heading(group, page)
            let fold = { page.fold(group.id) }
            if !isWide, let isAfterFolded { rows.append(gap(before: group.id, isAfterFolded)) }
            isAfterFolded = head.isFolded
            rows.append(
                TableRow(
                    id: "group:\(group.id)",
                    height: isWide ? QueueLook.heading : QueueLook.band, isSelectable: false,
                    isHeading: true, tint: isWide ? nil : group.id.colour, shows: head,
                    view: {
                        isWide
                            ? AnyView(QueueHeadingView(heading: head, fold: fold))
                            : AnyView(QueueBand(heading: head, fold: fold))
                    }))
            if head.isFolded { continue }
            var wait: PRWait?
            for row in group.rows {
                if isWide, group.id == .waiting, let next = row.wait, next != wait {
                    wait = next
                    rows.append(small(WaitHeading(wait: next, count: queue.count(next))))
                }
                let made = make(
                    QueueRow(
                        row, isOpen: row.id == page.pr, unsent: unsent[row.id],
                        newCommits: row.id == page.pr ? page.files.newCommits : nil,
                        now: page.now, zone: page.zone))
                rows.append(
                    TableRow(
                        id: PRListController.id(row.id), height: made.height,
                        // The gap after the last one is all that ends a group of the list.
                        hasLine: isWide || row.id != group.rows.last?.id, shows: made.shows,
                        view: made.view,
                        // What can act is read at the click, as it changes no word of the row.
                        menu: { menu(row.id, page) }))
            }
        }
        return rows
    }

    private static func gap(before group: PRGroup, _ isAfterFolded: Bool) -> TableRow {
        TableRow(
            id: "gap:\(group)", height: isAfterFolded ? QueueLook.foldedGap : QueueLook.groupGap,
            isSelectable: false, shows: isAfterFolded,
            view: { AnyView(SoftLook.listGap.color.accessibilityHidden(true)) })
    }

    private static func menu(_ pr: PRKey, _ page: ReviewPage) -> NSMenu? {
        guard let row = page.list.queue[pr] else { return nil }
        var merge: (@MainActor () -> Void)?
        if page.canMerge(pr) { merge = { page.mergePR(pr) } }
        return PRRowMenu.menu(row, links: page.links, now: Date(), merge: merge)
    }

    // The heading of Waiting stays at the top while its rows go by, and this one goes with them.
    private static func small(_ heading: WaitHeading) -> TableRow {
        TableRow(
            id: "wait:\(heading.wait)", height: QueueLook.smallHeading, isSelectable: false,
            shows: heading,
            view: { AnyView(WaitHeadingView(heading: heading)) })
    }

    private static func note(
        _ page: ReviewPage, _ list: ReviewList, _ queue: PRQueue
    ) -> QueueNote.Note? {
        switch list.phase {
        case .off: return .off
        case .noClaude: return .text(ReviewsSnapshot.noClaudeText)
        case .refused(let error): return .text(error.message)
        case .starting: return .text(ReviewsSnapshot.checkingText)
        case .on: break
        }
        if list.lastPoll == nil {
            switch list.problem {
            case .notLoggedIn: return .signedOut
            case .notInstalled: return .text("Bifrost can\u{2019}t find GitHub CLI")
            case nil: return .text(ReviewsSnapshot.checkingText)
            default: return .unreachable
            }
        }
        guard queue.rows.isEmpty else { return nil }
        if !page.search.isEmpty { return .noResults(page.search) }
        if page.repo != nil || page.onlyNew { return .noResults("") }
        return queue.isPart ? .text(NothingToDo.part) : .none(account: list.account)
    }
}

private struct NothingToDo: View {
    static let part = "Couldn\u{2019}t load the whole list"
    // GitHub gave a part of the list, so nobody knows that nothing does.
    let isPart: Bool

    var body: some View {
        Text(isPart ? Self.part : "Nothing needs attention")
            .font(QueueLook.font(isPart ? .name : .heading))
            .foregroundStyle(SoftLook.second.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// What stands in the place of the list.
struct QueueNote: View {
    enum Note: Hashable {
        case off, signedOut, unreachable
        case none(account: String?)
        // For what you searched for, or for the filter when that's empty.
        case noResults(String)
        case text(String)
    }

    let note: Note
    let page: ReviewPage

    var body: some View {
        VStack(spacing: 10) {
            Text(text).font(QueueLook.font(.heading)).multilineTextAlignment(.center)
            switch note {
            case .off: button("Open Settings") { page.links.openSettings() }
            case .signedOut:
                button("Copy command") { page.links.copy(PRListController.signInCommand) }
            case .unreachable: button("Try again") { page.links.run(.refresh) }
            case .noResults(let search):
                button(search.isEmpty ? "Show all" : "Clear search") {
                    if search.isEmpty { page.showAll() } else { page.search = "" }
                }
            case .none(let account?):
                Text("Signed in as \(account)").font(QueueLook.font(.second))
            case .none(nil), .text: EmptyView()
            }
        }
        .foregroundStyle(SoftLook.second.color)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func button(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run)
            .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
    }

    private var text: String {
        switch note {
        case .off: "Watch GitHub is off"
        case .signedOut: "GitHub CLI is signed out"
        case .unreachable: "Couldn\u{2019}t reach GitHub"
        case .none: "No pull requests"
        case .noResults(""): "No results"
        case .noResults(let search): "No results for \u{201c}\(search)\u{201d}"
        case .text(let text): text
        }
    }
}

// What the list is narrowed to, right above it, so it's never a mystery why a row is missing. A
// click takes it off.
struct FilterChips: View {
    let page: ReviewPage
    let box: QueueSearch

    var body: some View {
        if page.repo != nil || page.onlyNew {
            HStack(spacing: 4) {
                if let repo = page.repo {
                    let title = page.list.queue.repos.first { $0.name == repo }?.title ?? repo.name
                    chip(title) { page.repo = nil }
                }
                if page.onlyNew { chip("New") { page.onlyNew = false } }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            // The search has the same room under it.
            .padding(.top, box.isOpen ? 0 : 8)
            .padding(.bottom, 8)
        }
    }

    private func chip(_ title: String, _ remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").imageScale(.small)
            }
        }
        .buttonStyle(ChipStyle(isOn: true))
        .help("Remove this filter")
        .accessibilityLabel("\(title), remove this filter")
    }
}

struct ChipStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isOn: isOn)
    }

    private struct Face: View {
        let configuration: Configuration
        let isOn: Bool
        @State private var isPointed = false

        var body: some View {
            configuration.label
                .font(QueueLook.font(.name))
                .foregroundStyle((isOn || isPointed ? SoftLook.strong : SoftLook.second).color)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    (isOn ? Look.selected : isPointed ? Look.hover : nil)?.color ?? .clear
                )
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

// A view that's one colour, for behind a table.
final class FilledView: NSView {
    private let colour: TokenColour

    init(_ colour: TokenColour) {
        self.colour = colour
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = colour.cgColor }
}
