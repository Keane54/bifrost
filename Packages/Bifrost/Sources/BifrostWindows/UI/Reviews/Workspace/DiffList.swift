// The plain list that stands in for the code: a row for each line, with no colours for the language
// and no text that can be selected inside a line.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct DiffList: NSViewRepresentable {
    static let identifier = NSUserInterfaceItemIdentifier("review-code")

    let shown: DiffShown
    let jump: DiffJump?
    let tell: (DiffEvent) -> Void

    func makeCoordinator() -> DiffListKeeper { DiffListKeeper() }

    func makeNSView(context: Context) -> RowTable {
        let view = context.coordinator.view
        view.table.identifier = Self.identifier
        view.table.setAccessibilityLabel("Code")
        return view
    }

    func updateNSView(_ view: RowTable, context: Context) {
        context.coordinator.show(
            shown, jump: jump, size: context.environment.codeSize, tell: tell)
    }
}

@MainActor
final class DiffListKeeper {
    let view = RowTable(style: .plain, selectsMany: true)
    private var shown: DiffShown?
    private var tell: (DiffEvent) -> Void = { _ in }
    // What each row of a line is.
    private var places: [String: LinePlace] = [:]
    private var paths: [String: String] = [:]
    private var caret: LinePlace?
    private var lastJump: UUID?
    private var drawn: UUID?
    // The files it's asked for in this comparison and hasn't got yet.
    private var asked: Set<String> = []
    private var isUpdating = false

    init() {
        view.onSelect = { [weak self] rows, last in self?.moved(rows, last) }
        view.onSight = { [weak self] in self?.sight(byHand: $0) }
    }

    func show(
        _ new: DiffShown, jump: DiffJump?, size: Double, tell: @escaping (DiffEvent) -> Void
    ) {
        self.tell = tell
        isUpdating = true
        if new.comparison != shown?.comparison { asked = [] }
        for file in new.files where file.diff != nil || file.folded { asked.remove(file.path) }
        shown = new
        view.show(rows(new, size: size))
        if let jump, jump.id != lastJump {
            lastJump = jump.id
            go(to: jump)
        }
        isUpdating = false
        sight(byHand: 0)
    }

    // SwiftUI is in the middle of an update when the view is, and the page may not change then.
    private func say(_ event: DiffEvent) {
        guard isUpdating else {
            tell(event)
            return
        }
        Task { [weak self] in self?.tell(event) }
    }

    // MARK: - What a person did

    private func moved(_ rows: Set<String>, _ last: String?) {
        guard let last, let caret = places[last] else { return }
        self.caret = caret
        let lines = rows.compactMap { places[$0] }
        say(.moved(caret: caret, selection: lines.count > 1 ? Self.selection(lines) : []))
    }

    // One stretch for each file, on the new side unless there are only old lines.
    static func selection(_ lines: [LinePlace]) -> [FindingPlace] {
        Dictionary(grouping: lines, by: \.path).sorted { $0.key < $1.key }.compactMap {
            path, lines in
            let new = lines.filter { $0.side == .right }
            let side = new.isEmpty ? lines : new
            guard let first = side.map(\.line).min(), let last = side.map(\.line).max() else {
                return nil
            }
            return FindingPlace(
                path: path, line: last, side: side[0].side, startLine: first == last ? nil : first)
        }
    }

    private func go(to jump: DiffJump) {
        switch jump.to {
        case .file(let path): view.scroll(to: "file:\(path)", atTop: true)
        case .lines(let place):
            let ids = view.rows.map(\.id).filter { id in
                guard let line = places[id], line.path == place.path, line.side == place.side
                else { return false }
                return (place.startLine ?? place.line)...place.line ~= line.line
            }
            if let last = ids.last {
                view.select(Set(ids))
                view.scroll(to: last, atTop: false)
                moved(Set(ids), last)
            }
        }
        if jump.takesFocus { view.window?.makeFirstResponder(view.table) }
    }

    // MARK: - What can be seen

    private func sight(byHand: Double) {
        guard let shown, !isUpdating else { return }
        let rows = view.inSight()
        guard !rows.isEmpty else { return }
        var heights: [String: Double] = [:]
        for (row, height) in rows {
            if let path = paths[row.id] { heights[path, default: 0] += Double(height) }
        }
        let ids = Set(rows.map(\.row.id))
        let inSight = InSight(
            heights: heights, byHand: byHand,
            caret: caret.map { ids.contains(Self.id($0)) } ?? false,
            selection: view.selection.count > 1 && !view.selection.isDisjoint(with: ids))
        later(.inSight(inSight))
        let near = Set(
            view.inSight(slack: view.contentView.bounds.height).compactMap { paths[$0.row.id] })
        for file in shown.files
        where near.contains(file.path) && file.diff == nil && !file.folded {
            if asked.insert(file.path).inserted { later(.needs(path: file.path)) }
        }
        // A file that's folded or has nothing to draw is there too, only a loading one isn't.
        if drawn != shown.comparison, !ids.contains(where: { $0.hasPrefix("loading:") }) {
            drawn = shown.comparison
            later(.drawn(comparison: shown.comparison))
        }
    }

    // A new size comes in the middle of SwiftUI's layout, and scrolling doesn't. Neither needs its
    // answer at once.
    private func later(_ event: DiffEvent) {
        Task { [weak self] in self?.tell(event) }
    }

    // MARK: - The rows

    static func id(_ place: LinePlace) -> String {
        "line:\(place.path):\(place.side.rawValue):\(place.line)"
    }

    private func rows(_ shown: DiffShown, size: Double) -> [TableRow] {
        places = [:]
        paths = [:]
        var rows: [TableRow] = []
        let cards = Dictionary(grouping: shown.cards) { card in
            card.under.map(Self.id) ?? "file:\(card.path)"
        }
        let height = (size * 1.5).rounded()
        func add(_ row: TableRow, _ path: String) {
            paths[row.id] = path
            rows.append(row)
            for card in cards[row.id] ?? [] {
                let view = shown.card
                let id = "card:\(card.id)"
                paths[id] = path
                // The card's own view watches what it shows, so it isn't made again here.
                rows.append(
                    TableRow(
                        id: id, height: nil, isSelectable: false, keepsView: true, shows: card,
                        view: { view(card.id) }))
            }
        }
        for file in shown.files {
            let header = shown.header
            let path = file.path
            add(
                TableRow(
                    id: "file:\(path)", height: 32, isSelectable: false, shows: path,
                    view: { header(path) }), path)
            if file.folded { continue }
            guard let diff = file.diff else {
                add(
                    TableRow(
                        id: "loading:\(path)", height: 56, isSelectable: false, shows: path,
                        view: { AnyView(DiffNote(text: "Loading\u{2026}")) }), path)
                continue
            }
            for row in diff.rows(shown.layout, opened: file.opened) {
                add(self.row(row, diff, path, size: size, height: height), path)
            }
        }
        if let bar = shown.bar, let last = rows.lastIndex(where: { view.selection.contains($0.id) })
        {
            rows.insert(
                TableRow(
                    id: "bar", height: nil, isSelectable: false, keepsView: true, shows: "bar",
                    view: { bar }), at: last + 1)
        }
        return rows
    }

    private func row(
        _ row: DiffRow, _ diff: FileDiff, _ path: String, size: Double, height: CGFloat
    ) -> TableRow {
        switch row {
        case .line(let old, let new, let changed):
            let place =
                new.map { LinePlace(path: path, side: .right, line: $0) }
                ?? LinePlace(path: path, side: .left, line: old ?? 0)
            let line = DiffLine(
                old: old, new: new, changed: changed, size: size,
                oldText: old.map { diff.line($0, .left) },
                newText: new.map { diff.line($0, .right) })
            places[Self.id(place)] = place
            return TableRow(id: Self.id(place), height: height, shows: line) { [weak self] in
                AnyView(DiffLineView(line: line) { self?.pressed(place) })
            }
        case .gap(_, let new):
            return TableRow(
                id: "gap:\(path):\(new.upperBound)", height: 28, isSelectable: false, shows: new
            ) { [weak self] in
                AnyView(DiffGap(count: new.count) { self?.say(.open(path: path, lines: new)) })
            }
        case .message(let kind):
            let text = DiffNote.text(kind)
            return TableRow(
                id: "note:\(path)", height: 56, isSelectable: false, shows: text,
                view: { AnyView(DiffNote(text: text)) })
        }
    }

    private func pressed(_ place: LinePlace) {
        say(.pressed(FindingPlace(path: place.path, line: place.line, side: place.side)))
    }
}

// MARK: - The views of the rows

struct DiffLine: Hashable {
    var old: Int?
    var new: Int?
    var changed: Bool
    var size: Double
    var oldText: String?
    var newText: String?
}

private struct DiffLineView: View {
    let line: DiffLine
    let press: () -> Void

    private var isPair: Bool { line.changed && line.old != nil && line.new != nil }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: press) {
                HStack(spacing: 6) {
                    number(line.old)
                    number(line.new)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Comment on line \(line.new ?? line.old ?? 0)")
            if isPair {
                text(line.oldText, sign: "\u{2212}", ThemeTokens.diffRemoveTint)
                text(line.newText, sign: "+", ThemeTokens.diffAddTint)
            } else if line.changed {
                line.new == nil
                    ? text(line.oldText, sign: "\u{2212}", ThemeTokens.diffRemoveTint)
                    : text(line.newText, sign: "+", ThemeTokens.diffAddTint)
            } else {
                text(line.newText ?? line.oldText, sign: " ", nil)
            }
        }
        .font(.system(size: line.size, design: .monospaced))
        .frame(maxHeight: .infinity)
    }

    private func number(_ number: Int?) -> some View {
        Text(number.map(String.init) ?? "")
            .foregroundStyle(ThemeTokens.textDim.color)
            .frame(width: line.size * 3.2, alignment: .trailing)
    }

    private func text(_ text: String?, sign: String, _ tint: TokenColour?) -> some View {
        HStack(spacing: 6) {
            Text(sign).foregroundStyle(ThemeTokens.textDim.color)
            Text(verbatim: text ?? "").lineLimit(1).foregroundStyle(ThemeTokens.text.color)
            Spacer(minLength: 0)
        }
        .padding(.leading, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tint?.color ?? .clear)
    }
}

private struct DiffGap: View {
    let count: Int
    let open: () -> Void

    var body: some View {
        Button(count == 1 ? "Show 1 line" : "Show \(count) lines", action: open)
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(ThemeTokens.textDim.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DiffNote: View {
    let text: String

    static func text(_ kind: FileKind) -> String {
        switch kind {
        case .text: "No changes to show"
        case .binary: "Binary file"
        case .submodule: "Submodule"
        case .lfs(let size): "Stored with Git LFS, \(size.formatted(.byteCount(style: .file)))"
        case .tooLarge(let size): "Too large to show, \(size.formatted(.byteCount(style: .file)))"
        }
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(ThemeTokens.textDim.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
