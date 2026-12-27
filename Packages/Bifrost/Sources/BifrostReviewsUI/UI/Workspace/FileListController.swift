// The files of the open pull request, at the left of its code (docs/behaviour/review-window.md,
// "Files"). A click goes to the file, and the marked one is the file you're reading.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
final class FileListController: NSViewController {
    let page: ReviewPage
    let search = SearchBox(
        "Filter files", placeholder: "Filter files", symbol: "line.3.horizontal.decrease")
    let list = RowTable()
    // Return, or Esc in an empty filter, gives the focus to the code.
    var onLeave: () -> Void = {}
    private var follow: Task<Void, Never>?
    private var followHere: Task<Void, Never>?
    // The file that's marked, and the one the list was last scrolled to.
    private var marked: String?
    private var revealed: String?
    private var files: FilesPage { page.files }

    init(page: ReviewPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit {
        follow?.cancel()
        followHere?.cancel()
    }

    // Everything the drawn list depends on, but for the file you're reading. That's followed by
    // itself, as each step of a scroll touches it and none of this has to be made again for that.
    private struct Seen: Sendable, Equatable {
        var rows: FileList.Shown
        var filter: String
        var isShown: Bool
        var isSince: Bool
        var folders: [String: Bool]
        var marks: [String: FileMarks]

        @MainActor
        init(_ page: ReviewPage) {
            let files = page.files
            rows = files.rows
            filter = files.filter
            isShown = files.changes == .shown
            isSince = files.isSince
            folders = files.folders
            marks = FileMarks.all(page)
        }
    }

    override func loadView() {
        search.onType = { [weak self] in self?.files.filter = $0 }
        search.onLeave = { [weak self] in self?.onLeave() }
        search.onGo = { [weak self] in self?.goToFirst() }
        list.table.setAccessibilityLabel("Files")
        list.onSelect = { [weak self] _, last in
            guard let self else { return }
            // A click below the last row. The file you're in stays marked.
            if let last { files.go(to: last) } else { refresh() }
        }
        list.onReturn = { [weak self] in self?.onLeave() }
        // The next file can be in a folder that's folded, where the table can't go.
        list.onStuck = { [weak self] step in
            guard let self else { return }
            let next = files.rows.neighbour(step, of: files.reading.fileInView)
            if let next { files.go(to: next) }
        }
        let view = Background()
        for part in [search, list] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            search.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            list.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.view = view
        refresh()
        let changes = Observations { [page] in Seen(page) }
        follow = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
        let places = Observations { [page] in page.files.reading.fileInView }
        followHere = Task { [weak self] in
            for await here in places where here != self?.marked { self?.refresh() }
        }
    }

    private final class Background: NSView {
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() { layer?.backgroundColor = SoftLook.sideBar.cgColor }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }
    }

    func refresh() {
        let (seen, here) = (Seen(page), files.reading.fileInView)
        marked = here
        search.field.isEnabled = seen.isShown
        // Another pull request starts without a filter. One you're typing is left alone.
        if search.field.currentEditor() == nil || seen.filter.isEmpty { search.show(seen.filter) }
        list.show(Self.rows(page, seen.marks))
        list.select(here.map { [$0] } ?? [])
        // It follows you, and nothing else moves it.
        if here != revealed, list.canScroll {
            revealed = here
            if let here { list.scroll(to: here) }
        }
    }

    // Return or the down arrow in the filter.
    private func goToFirst() {
        files.filter = search.field.stringValue
        refresh()
        view.window?.makeFirstResponder(list.table)
        if let first = files.rows.rows.first?.path { files.go(to: first) }
    }

    // MARK: - The rows

    // With more files than this the folders start folded, apart from the one you're in, and each
    // says what's left in it.
    static let many = 40

    static func rows(_ page: ReviewPage) -> [TableRow] { rows(page, FileMarks.all(page)) }

    private static func rows(_ page: ReviewPage, _ marks: [String: FileMarks]) -> [TableRow] {
        let files = page.files
        let shown = files.rows
        let here = files.reading.fileInView
        var rows: [TableRow] = []
        var ids: Set<String> = []
        for group in FileGroup.all(shown.rows) {
            // The same folder can come again, further down.
            var id = "folder:\(group.title)"
            while !ids.insert(id).inserted { id += "'" }
            let isMany = shown.total > many
            let isOpen =
                !files.filter.isEmpty
                || files.folders[id]
                    ?? (!isMany || group.rows.contains { $0.path == here })
            let left = group.rows.count { $0.counts && $0.viewed != .yes }
            let folder = FolderRow.Looks(
                title: group.title, isOpen: isOpen,
                left: isMany && group.counts ? left : nil, total: group.rows.count)
            rows.append(
                TableRow(
                    id: id, height: 32, isSelectable: false, shows: folder,
                    view: { [weak files] in
                        AnyView(FolderRow(looks: folder) { files?.folders[id] = !isOpen })
                    }))
            guard isOpen else { continue }
            for row in group.rows {
                let looks = FileListRow.Looks(
                    path: row.path, showsFolder: !group.isFolder,
                    state: row.counts ? FilesText.ViewedState(row.viewed) : nil,
                    marks: marks[row.path] ?? [], added: row.added, removed: row.removed,
                    isHere: row.path == here)
                rows.append(
                    TableRow(
                        id: row.path, height: 26, shows: looks,
                        view: { [weak files] in
                            AnyView(FileListRow(looks: looks) { files?.toggleViewed(row.path) })
                        },
                        menu: { [weak files] in files.map { menu(row, $0) } }))
            }
        }
        if files.isSince, files.filter.isEmpty, let text = FilesText.unchanged(shown) {
            let count = shown.unchanged
            rows.append(
                TableRow(
                    id: "unchanged", height: 40, isSelectable: false, shows: text,
                    view: { [weak files] in
                        AnyView(UnchangedRow(count: count, tip: text) { files?.load(.all) })
                    }))
        }
        return rows
    }

    private static func menu(_ row: FileList.Row, _ files: FilesPage) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if row.counts {
            menu.addItem(
                .running(FilesText.ViewedState(row.viewed).act) { files.toggleViewed(row.path) })
            let folder = files.folder(of: row.path)
            let name = FileName(row.path).folder
            if folder.count > 1 {
                menu.addItem(
                    .running(
                        name.isEmpty
                            ? "Mark top folder as viewed"
                            : "Mark \u{201c}\(FileName(name).name)\u{201d} as viewed"
                    ) { files.markViewed(folder) })
            }
            if files.hasUpdate(row) {
                let isOnly = files.sinceViewed.contains(row.path)
                menu.addItem(
                    .running(isOnly ? "View all changes" : "View changes since viewed") {
                        files.showSinceViewed(row.path, !isOnly)
                        files.go(to: row.path)
                    })
            }
            menu.addItem(.separator())
        }
        menu.addItem(.running("Copy path") { files.links.copy(row.path) })
        return menu
    }
}

// The files under one heading: the ones of a folder, or the ones you can pass over.
private struct FileGroup {
    var title: String
    var isFolder: Bool
    var counts = true
    var rows: [FileList.Row] = []

    static func all(_ rows: [FileList.Row]) -> [FileGroup] {
        var groups: [FileGroup] = []
        for row in rows {
            var group = FileGroup(title: "", isFolder: false)
            switch row.part {
            case .source, .tests, .docs:
                let folder = FileName(row.path).folder
                group.title = folder.isEmpty ? "Top folder" : folder
                group.isFolder = true
            case .generated: group.title = "Generated"
            case .noLongerChanged:
                group.title = "No longer changed"
                group.counts = false
            }
            if groups.last?.title != group.title || groups.last?.isFolder != group.isFolder {
                groups.append(group)
            }
            groups[groups.count - 1].rows.append(row)
        }
        return groups
    }
}

// What stands beside the name of a file: something's said or found in it, or you've written there.
struct FileMarks: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let conversation = FileMarks(rawValue: 1)
    static let finding = FileMarks(rawValue: 2)
    static let draft = FileMarks(rawValue: 4)

    @MainActor
    static func all(_ page: ReviewPage) -> [String: FileMarks] {
        var marks: [String: FileMarks] = [:]
        for card in page.writing.cards + page.findings.cards {
            switch WritingCardID(card.id) {
            case .conversation(let id):
                guard page.writing.thread(id)?.thread.isResolved == false else { continue }
                marks[card.path, default: []].insert(.conversation)
            case .finding: marks[card.path, default: []].insert(.finding)
            case .note: marks[card.path, default: []].insert(.draft)
            case .privateNote, .refusal, .explain, nil: break
            }
        }
        return marks
    }

    var words: [String] {
        [
            contains(.conversation) ? "open conversation" : nil,
            contains(.finding) ? "finding from Huginn" : nil,
            contains(.draft) ? "comment in your draft" : nil,
        ].compactMap(\.self)
    }
}

private struct FolderRow: View {
    struct Looks: Hashable {
        var title: String
        var isOpen: Bool
        // What's still to view in it, where the list is long enough to say so.
        var left: Int?
        var total: Int
    }

    let looks: Looks
    let fold: () -> Void

    var body: some View {
        Button(action: fold) {
            HStack(spacing: 5) {
                Chevron(isOpen: looks.isOpen, size: 9)
                Text(withoutHiddenCharacters(looks.title)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                if let left = looks.left {
                    if left == 0 {
                        Image(systemName: "checkmark").imageScale(.small)
                            .foregroundStyle(Look.accent.color)
                    } else {
                        Text("\(left) of \(looks.total)").monospacedDigit().layoutPriority(1)
                    }
                }
            }
            .font(WritingLook.text(.second))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
        }
        .buttonStyle(WordButtonStyle())
        .frame(maxHeight: .infinity, alignment: .bottom)
        .help(looks.title)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(looks.isOpen ? "Expanded" : "Collapsed")
    }
}

// Points down when what's under it is there.
struct Chevron: View {
    let isOpen: Bool
    var size = 10.0

    var body: some View {
        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
            .font(.system(size: size, weight: .medium)).frame(width: 12)
            .foregroundStyle(SoftLook.faint.color)
            .accessibilityHidden(true)
    }
}

private struct FileListRow: View {
    struct Looks: Hashable {
        var path: String
        var showsFolder: Bool
        // nil: it isn't one you can view.
        var state: FilesText.ViewedState?
        var marks: FileMarks
        var added: Int
        var removed: Int
        var isHere: Bool
    }

    let looks: Looks
    let mark: () -> Void

    var body: some View {
        let name = FileName(withoutHiddenCharacters(looks.path))
        let isQuiet = !looks.isHere && (looks.state == .viewed || looks.state == nil)
        HStack(spacing: 5) {
            if let state = looks.state {
                Button(action: mark) {
                    ViewedIcon(state: state).frame(width: 16, height: 22).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("\(state.word). \(state.act)")
                .accessibilityLabel(state.word)
                .accessibilityHint(state.act)
            } else {
                Color.clear.frame(width: 16)
            }
            HStack(spacing: 0) {
                if looks.showsFolder, !name.folder.isEmpty {
                    Text(name.folder + "/").truncationMode(.head)
                        .foregroundStyle(SoftLook.second.color)
                }
                Text(name.name).truncationMode(.tail).layoutPriority(1)
                    .foregroundStyle((isQuiet ? SoftLook.second : SoftLook.text).color)
            }
            Spacer(minLength: 0)
            Group {
                if looks.marks.contains(.conversation) {
                    Image(systemName: "bubble.left").foregroundStyle(SoftLook.second.color)
                }
                if looks.marks.contains(.finding) { AgentMark(size: 12) }
                if looks.marks.contains(.draft) {
                    Image(systemName: "pencil").fontWeight(.bold)
                        .foregroundStyle(SoftLook.second.color)
                }
            }
            .font(.system(size: 11))
            .accessibilityHidden(true)
            SizeText(added: looks.added, removed: looks.removed)
                .font(WritingLook.text(.second)).fixedSize()
        }
        .lineLimit(1)
        .font(WritingLook.name)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .help(tip)
    }

    private var tip: String {
        ([withoutHiddenCharacters(looks.path)]
            + looks.marks.words.map { $0.prefix(1).uppercased() + $0.dropFirst() })
            .joined(separator: "\n")
    }
}

private struct UnchangedRow: View {
    let count: Int
    let tip: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Chevron(isOpen: false, size: 9)
                Text("Unchanged")
                Spacer(minLength: 0)
                Text("\(count)").monospacedDigit()
            }
            .font(WritingLook.name)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
        }
        .buttonStyle(WordButtonStyle())
        .frame(maxHeight: .infinity, alignment: .bottom)
        .help("\(tip). Show all changes")
        .accessibilityLabel(tip)
    }
}
