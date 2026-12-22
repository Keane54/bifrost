// The list of pull requests at the left of the review window: a search field, the groups, and when
// Bifrost last looked (docs/behaviour/review-window.md, "The list").
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import BifrostSessions
import SwiftUI

@MainActor
final class PRListController: NSViewController, NSSearchFieldDelegate {
    static let signInCommand = "gh auth login -s workflow"

    let page: ReviewPage
    let search = NSSearchField()
    let list = RowTable(style: .sourceList)
    // Esc in an empty search field, or Return in the list, gives the focus back to the content.
    var onLeave: () -> Void = {}
    private var follow: Task<Void, Never>?

    init(page: ReviewPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit { follow?.cancel() }

    override func loadView() {
        search.placeholderString = "Search"
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searched)
        search.delegate = self
        list.table.setAccessibilityLabel("Pull requests")
        list.onSelect = { [weak self] _, last in
            guard let page = self?.page else { return }
            if let row = page.queue.rows.first(where: { Self.id($0.id) == last }) {
                page.open(row.id)
            }
        }
        list.onReturn = { [weak self] in self?.onLeave() }
        list.onPointer = { [weak self] in self?.page.pointer(isOverList: $0) }
        let foot = NSHostingView(rootView: PRListFoot(page: page))
        let view = NSView()
        for part in [search, list, foot] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -10),
            list.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            list.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: foot.topAnchor),
            foot.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            foot.heightAnchor.constraint(equalToConstant: 32),
        ])
        self.view = view
        refresh()
        let changes = Observations { [page] in page.listSeen }
        follow = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
    }

    // Shows the list of now. A list that says the same changes nothing at all.
    func refresh() {
        list.show(Self.rows(page))
        list.select(page.pr.map { [Self.id($0)] } ?? [])
    }

    // MARK: - The search

    @objc private func searched() {
        page.search = search.stringValue
    }

    func focusSearch() {
        view.window?.makeFirstResponder(search)
    }

    func control(
        _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
    ) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)) where search.stringValue.isEmpty:
            onLeave()
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            searched()
            refresh()
            if let first = page.queue.rows.first?.id { page.open(first) }
            view.window?.makeFirstResponder(list.table)
            return true
        default: return false
        }
    }

    // MARK: - The rows

    // GitHub can write one repository in two cases, and it's the same row then.
    static func id(_ pr: PRKey) -> String { pr.text.lowercased() }

    static func rows(_ page: ReviewPage) -> [TableRow] {
        let list = page.list
        let queue = page.queue
        if let note = note(list, isEmpty: queue.rows.isEmpty, isSearch: !page.search.isEmpty) {
            return [
                TableRow(
                    id: "note", height: 120, isSelectable: false, shows: note,
                    view: { AnyView(PRListNote(note: note, page: page)) })
            ]
        }
        var rows: [TableRow] = []
        for group in queue.groups {
            let isEmptyFirst =
                group.id == .needsAttention && group.rows.isEmpty && page.search.isEmpty
            guard !group.rows.isEmpty || isEmptyFirst else { continue }
            let head = PRListHead(
                group: group.id, count: group.id == .needsAttention ? queue.attention : nil,
                isFolded: group.id.startsFolded ? page.isFolded(group.id) : nil)
            rows.append(
                TableRow(
                    id: "group:\(group.id)", height: 28, isSelectable: false, shows: head,
                    view: { AnyView(PRListHeadView(head: head) { page.fold(group.id) }) }))
            if isEmptyFirst {
                rows.append(
                    TableRow(
                        id: "nothing", height: 28, isSelectable: false, shows: "nothing",
                        view: { AnyView(PRListNothing()) }))
            }
            if head.isFolded == true { continue }
            for row in group.rows {
                let shown = PRListRow(
                    row: row, isOpen: row.id == page.pr, now: page.now, zone: page.zone)
                rows.append(
                    TableRow(
                        id: id(row.id), height: 62, shows: shown.texts,
                        view: { AnyView(PRListRowView(shown: shown)) },
                        // What can act is read at the click, as it changes no word of the row.
                        menu: {
                            page.list.queue[row.id].map { PRRowMenu.menu($0, links: page.links) }
                        }))
            }
        }
        return rows
    }

    private static func note(
        _ list: ReviewList, isEmpty: Bool, isSearch: Bool
    ) -> PRListNote.Note? {
        switch list.phase {
        case .off: return .off
        case .noClaude: return .text(ReviewsPanelModel.noClaudeText)
        case .refused(let error): return .text(error.message)
        case .starting: return .text(ReviewsPanelModel.checkingText)
        case .on: break
        }
        if list.lastPoll == nil {
            switch list.problem {
            case .notLoggedIn: return .signedOut
            case .notInstalled: return .text("GitHub CLI isn\u{2019}t installed")
            case nil: return .text(ReviewsPanelModel.checkingText)
            default: return .text("Couldn\u{2019}t reach GitHub")
            }
        }
        guard isEmpty else { return nil }
        return isSearch ? .text("No matches") : .none(account: list.account)
    }
}

// MARK: - What the rows show

struct PRListHead: Hashable {
    var group: PRGroup
    var count: String?
    // nil: this one doesn't fold.
    var isFolded: Bool?
}

private struct PRListHeadView: View {
    let head: PRListHead
    let fold: () -> Void

    var body: some View {
        if let isFolded = head.isFolded {
            Button(action: fold) {
                HStack(spacing: 4) {
                    title
                    Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                        .imageScale(.small)
                        .foregroundStyle(ThemeTokens.textDim.color)
                    Spacer()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isFolded ? "Folded" : "Open")
        } else {
            HStack(spacing: 6) {
                title
                if let count = head.count, count != "0" {
                    Text(count).font(.subheadline).monospacedDigit()
                        .foregroundStyle(ThemeTokens.textDim.color)
                }
                Spacer()
            }
        }
    }

    private var title: some View {
        Text(head.group.title).font(.subheadline.weight(.semibold))
            .foregroundStyle(ThemeTokens.textDim.color)
    }
}

private struct PRListNothing: View {
    var body: some View {
        Text("Nothing needs attention")
            .foregroundStyle(ThemeTokens.textDim.color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PRListRow {
    // Only what's drawn, so a row isn't made again for a second that changes no word of it.
    struct Texts: Hashable {
        var place: String
        var who: String
        var title: String
        var why: String
        var tip: String
        var mark: PRQueueRow.Mark?
        var isWorking: Bool
        var isNew: Bool
    }

    let texts: Texts

    init(row: PRQueueRow, isOpen: Bool, now: Date, zone: TimeZone) {
        let others = row.others.map { $0.line(now: now, zone: zone) }
        texts = Texts(
            place: "\(row.id.repo.name) #\(row.id.number)", who: row.isYours ? "You" : row.author,
            title: row.title, why: row.reason.line(now: now, zone: zone),
            tip: ([row.title, row.reason.line(now: now, zone: zone)] + others)
                .joined(separator: "\n"),
            mark: row.mark, isWorking: row.isWorking, isNew: row.isNew && !isOpen)
    }
}

private struct PRListRowView: View {
    let shown: PRListRow

    var body: some View {
        let texts = shown.texts
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(texts.place).lineLimit(1).layoutPriority(1)
                Text(texts.who).lineLimit(1)
                Spacer(minLength: 0)
                marks
            }
            .font(.caption)
            .foregroundStyle(ThemeTokens.textDim.color)
            Text(texts.title).lineLimit(1).fontWeight(texts.isNew ? .semibold : .regular)
                .foregroundStyle(ThemeTokens.text.color)
            Text(texts.why).font(.caption).foregroundStyle(ThemeTokens.textDim.color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            if texts.isNew {
                Circle().fill(ThemeTokens.accent.color).frame(width: 6, height: 6)
                    .offset(x: -10)
                    .accessibilityLabel("New")
            }
        }
        .help(texts.tip)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var marks: some View {
        let texts = shown.texts
        if texts.isWorking {
            Image(systemName: "gearshape.arrow.triangle.2.circlepath")
                .accessibilityLabel("The agent is working")
        }
        switch texts.mark {
        case .failed:
            Image(systemName: "xmark").foregroundStyle(ThemeTokens.diffRemove.color)
                .accessibilityLabel("Checks failed")
        case .running:
            Image(systemName: "circle.dotted").accessibilityLabel("Checks running")
        case nil: EmptyView()
        }
    }
}

// What stands in the place of the list.
struct PRListNote: View {
    enum Note: Hashable {
        case off, signedOut
        case none(account: String?)
        case text(String)
    }

    let note: Note
    let page: ReviewPage

    var body: some View {
        VStack(spacing: 8) {
            Text(text).multilineTextAlignment(.center)
            switch note {
            case .off: Button("Open Settings") { page.links.openSettings() }
            case .signedOut:
                Button("Copy command") { page.links.copy(PRListController.signInCommand) }
            case .none(let account?):
                Text("Signed in as \(account)").font(.caption)
                    .foregroundStyle(ThemeTokens.textDim.color)
            case .none(nil), .text: EmptyView()
            }
        }
        .foregroundStyle(ThemeTokens.text.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var text: String {
        switch note {
        case .off: "Reviews is off"
        case .signedOut: "GitHub CLI is signed out"
        case .none: "No pull requests"
        case .text(let text): text
        }
    }
}

// When Bifrost last looked, with a button to look again.
struct PRListFoot: View {
    let page: ReviewPage

    var body: some View {
        let list = page.list
        HStack {
            if let text = Self.text(list, now: page.now, zone: page.zone) {
                Text(text).font(.caption).foregroundStyle(ThemeTokens.textDim.color).lineLimit(1)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { page.links.run(.refresh) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(ThemeTokens.textDim.color)
                    .disabled(list.isRefreshing)
                    .help("Refresh")
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func text(_ list: ReviewList, now: Date, zone: TimeZone) -> String? {
        guard list.phase == .on, let poll = list.lastPoll else { return nil }
        let time = TimeText.clockOrDay(
            poll.millisecondsSince1970, now: now.millisecondsSince1970, zone: zone)
        return list.problem == nil
            ? "Updated \(time)" : "Couldn\u{2019}t refresh. Showing \(time)."
    }
}
