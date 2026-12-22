// The rows of the review window's lists, and of its plain diff: an NSTableView whose rows are
// SwiftUI views (docs/behaviour/review-window.md, "What never moves"). The table does the moving,
// the selecting and the keys. This view only sees to it that new rows disturb nothing: a change
// takes out and puts in the rows that differ and leaves the others alone, so the focus, the
// selection and the row at the top stay where they were.
import AppKit
import SwiftUI

struct TableRow: Equatable {
    let id: String
    // nil: as high as its view.
    var height: CGFloat?
    var isSelectable = true
    // The view stays while the row is there, also out of sight, with what's typed in it.
    var keepsView = false
    // What the view shows. A row with the same one isn't drawn again.
    var shows: AnyHashable
    var view: @MainActor () -> AnyView
    var menu: (@MainActor () -> NSMenu?)?

    static func == (left: TableRow, right: TableRow) -> Bool {
        left.id == right.id && left.height == right.height
            && left.isSelectable == right.isSelectable && left.keepsView == right.keepsView
            && left.shows == right.shows
    }
}

@MainActor
final class RowTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table: RowTableView
    private(set) var rows: [TableRow] = []
    private(set) var selection: Set<String> = []

    // A person changed the selection, with the row they went to last.
    var onSelect: (_ selection: Set<String>, _ last: String?) -> Void = { _, _ in }
    // What can be seen changed. The number is the points it was scrolled by hand.
    var onSight: (_ byHand: Double) -> Void = { _ in }
    var onReturn: () -> Void = {}
    // The pointer came over the rows, or left them.
    var onPointer: (Bool) -> Void = { _ in }

    private var kept: [String: RowCell] = [:]
    // Above 0 while this view changes the table itself, so none of it counts as a person's doing.
    private var changing = 0
    private var lastTop: CGFloat = 0

    init(style: NSTableView.Style, selectsMany: Bool = false) {
        table = RowTableView()
        super.init(frame: .zero)
        table.style = style
        table.headerView = nil
        table.allowsMultipleSelection = selectsMany
        // Letters belong to the window.
        table.allowsTypeSelect = false
        table.allowsColumnReordering = false
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.owner = self
        table.dataSource = self
        table.delegate = self
        documentView = table
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
            object: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - The rows

    func show(_ new: [TableRow]) {
        guard new != rows else { return }
        let focus = window?.firstResponder
        let top = topRow()
        changing += 1
        let old = rows
        rows = new
        update(from: old)
        let keeps = Set(new.lazy.filter(\.keepsView).map(\.id))
        kept = kept.filter { keeps.contains($0.key) }
        applySelection()
        layoutSubtreeIfNeeded()
        if let top { keep(top, of: old) }
        giveBack(focus)
        changing -= 1
        sightChanged(byHand: 0)
    }

    private func update(from old: [TableRow]) {
        let before = Dictionary(uniqueKeysWithValues: old.enumerated().map { ($1.id, $0) })
        let after = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        let stayed = old.map(\.id).filter { after[$0] != nil }
        let staying = rows.map(\.id).filter { before[$0] != nil }
        var moved: Set<String> = []
        if stayed != staying {
            for case .insert(_, let id, _) in staying.difference(from: stayed) { moved.insert(id) }
        }
        let gone = old.indices.filter { after[old[$0].id] == nil || moved.contains(old[$0].id) }
        let come = rows.indices.filter { before[rows[$0].id] == nil || moved.contains(rows[$0].id) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.beginUpdates()
            table.removeRows(at: IndexSet(gone), withAnimation: [])
            table.insertRows(at: IndexSet(come), withAnimation: [])
            table.endUpdates()
            var resized = IndexSet()
            for (index, row) in rows.enumerated() {
                guard let was = before[row.id], old[was] != row else { continue }
                cell(at: index)?.rootView = row.view()
                if old[was].height != row.height || row.height == nil { resized.insert(index) }
            }
            if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
        }
    }

    private func cell(at index: Int) -> RowCell? {
        kept[rows[index].id]
            ?? table.view(atColumn: 0, row: index, makeIfNecessary: false) as? RowCell
    }

    // MARK: - What stays where it was

    // The row at the top and how far it's scrolled past, or nil at the very top, where a new first
    // row should be seen.
    private func topRow() -> (index: Int, past: CGFloat)? {
        let y = contentView.bounds.minY
        guard y > 0 else { return nil }
        let index = table.row(at: NSPoint(x: 1, y: y))
        guard rows.indices.contains(index) else { return nil }
        return (index, y - table.rect(ofRow: index).minY)
    }

    // Puts that row back at its height, or the next one that's still there.
    private func keep(_ top: (index: Int, past: CGFloat), of old: [TableRow]) {
        let now = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        for index in old.indices[top.index...] {
            guard let place = now[old[index].id] else { continue }
            let past = index == top.index ? top.past : 0
            scroll(toY: table.rect(ofRow: place).minY + past)
            return
        }
    }

    private func scroll(toY y: CGFloat) {
        let most = max(0, table.frame.height - contentView.bounds.height)
        let target = min(max(0, y), most)
        guard target != contentView.bounds.minY else { return }
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: target))
        reflectScrolledClipView(contentView)
    }

    // A row that moved came out of the window for a moment, and its text box lost the focus.
    private func giveBack(_ focus: NSResponder?) {
        guard let window, let view = focus as? NSView, view.window === window,
            window.firstResponder !== view
        else { return }
        window.makeFirstResponder(view)
    }

    // MARK: - Going somewhere

    // Selects the rows without calling it a person's choice. A row that isn't there yet is
    // selected when it comes.
    func select(_ ids: Set<String>) {
        guard ids != selection else { return }
        selection = ids
        changing += 1
        applySelection()
        changing -= 1
    }

    private func applySelection() {
        let indexes = IndexSet(rows.indices.filter { selection.contains(rows[$0].id) })
        guard indexes != table.selectedRowIndexes else { return }
        table.selectRowIndexes(indexes, byExtendingSelection: false)
    }

    // Brings the row to the top, or only into sight.
    func scroll(to id: String, atTop: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        changing += 1
        layoutSubtreeIfNeeded()
        if atTop {
            scroll(toY: table.rect(ofRow: index).minY)
        } else {
            table.scrollRowToVisible(index)
        }
        changing -= 1
        sightChanged(byHand: 0)
    }

    // The rows that can be seen, with how many points of each. slack: how far beyond the edges.
    func inSight(slack: CGFloat = 0) -> [(row: TableRow, height: CGFloat)] {
        let visible = contentView.bounds.insetBy(dx: 0, dy: -slack)
        guard contentView.bounds.height > 0 else { return [] }
        let range = table.rows(in: visible)
        return (range.lowerBound..<range.upperBound).compactMap { index in
            guard rows.indices.contains(index) else { return nil }
            let height = table.rect(ofRow: index).intersection(visible).height
            return height > 0 ? (rows[index], height) : nil
        }
    }

    @objc private func boundsChanged(_ note: Notification) {
        guard changing == 0 else { return }
        sightChanged(byHand: Double(contentView.bounds.minY - lastTop))
    }

    private func sightChanged(byHand: Double) {
        lastTop = contentView.bounds.minY
        onSight(byHand)
    }

    override func tile() {
        super.tile()
        // The first layout and a new size show other rows without any scrolling.
        if changing == 0, window != nil { sightChanged(byHand: 0) }
    }

    // The arrow keys move the view too, but by going somewhere and not by scrolling.
    fileprivate func pressing(_ keys: () -> Void) {
        changing += 1
        keys()
        changing -= 1
        sightChanged(byHand: 0)
    }

    // MARK: - The table's questions

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        let row = rows[index]
        if let height = row.height { return height }
        let cell = kept[row.id] ?? RowCell(rootView: row.view())
        cell.frame.size.width = max(1, table.bounds.width)
        return max(1, cell.fittingSize.height)
    }

    func tableView(
        _ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int
    ) -> NSView? {
        let row = rows[index]
        if let cell = kept[row.id] { return cell }
        let cell = RowCell(rootView: row.view())
        guard row.keepsView else { return cell }
        kept[row.id] = cell
        cell.onHeight = { [weak self] in self?.heightChanged(row.id) }
        return cell
    }

    // Somebody typed another line into a box. What's below it moves, what's above doesn't.
    private func heightChanged(_ id: String) {
        guard changing == 0, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: [index])
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow index: Int) -> Bool {
        rows[index].isSelectable
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isOurs else { return }
        selection = Set(table.selectedRowIndexes.map { rows[$0].id })
        let last = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil
        onSelect(selection, last)
    }

    // An arrow key is a person's, though its scrolling isn't by hand.
    private var isOurs: Bool { changing > (table.isPressing ? 1 : 0) }

    fileprivate func menu(at point: NSPoint) -> NSMenu? {
        let index = table.row(at: point)
        return rows.indices.contains(index) ? rows[index].menu?() : nil
    }
}

// A row's SwiftUI view. It says when its height changes, as a box does while somebody types.
final class RowCell: NSHostingView<AnyView> {
    var onHeight: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onHeight?()
    }
}

final class RowTableView: NSTableView {
    fileprivate weak var owner: RowTable?
    fileprivate var isPressing = false
    private var pointerArea: NSTrackingArea?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            owner?.onReturn()
            return
        }
        guard let owner, event.specialKey == .upArrow || event.specialKey == .downArrow else {
            super.keyDown(with: event)
            return
        }
        isPressing = true
        owner.pressing { super.keyDown(with: event) }
        isPressing = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.menu(at: convert(event.locationInWindow, from: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) { owner?.onPointer(true) }

    override func mouseExited(with event: NSEvent) { owner?.onPointer(false) }
}
