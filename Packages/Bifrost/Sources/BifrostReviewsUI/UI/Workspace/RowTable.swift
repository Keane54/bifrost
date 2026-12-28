// The rows of the review window's lists, and of its plain diff: an NSTableView whose rows are
// SwiftUI views (docs/behaviour/review-window.md, "What never moves"). The table does the moving,
// the selecting and the keys. This view only sees to it that new rows disturb nothing: a change
// takes out and puts in the rows that differ and leaves the others alone, so the focus, the
// selection and the row at the top stay where they were.
//
// The rows go from edge to edge and look like the rebuilt windows (LookRow), and
// a heading stays at the top while its rows go by.
import AppKit
import BifrostLook
import SwiftUI

struct TableRow: Equatable {
    let id: String
    // nil: as high as its view.
    var height: CGFloat?
    var isSelectable = true
    // It stands above the rows after it, and stays at the top while they go by.
    var isHeading = false
    // nil: a heading is a plain band.
    var tint: HeadingTint?
    // Whether it has the list's line under it.
    var hasLine = true
    // What the view shows. A row with the same one isn't drawn again.
    var shows: AnyHashable
    var view: @MainActor () -> AnyView
    var menu: (@MainActor () -> NSMenu?)?

    static func == (left: TableRow, right: TableRow) -> Bool {
        left.id == right.id && left.height == right.height
            && left.isSelectable == right.isSelectable && left.isHeading == right.isHeading
            && left.tint == right.tint && left.hasLine == right.hasLine
            && left.shows == right.shows
    }
}

// The colour of a heading: an edge at its left, and a fade over the rest of it from start to end.
// The numbers are how much of the colour there is.
struct HeadingTint: Equatable {
    var colour: TokenColour
    var edge: Double
    var start: Double
    var end: Double
}

// How the rows of one list differ from the ones of another.
struct RowLook {
    // The thin line under every row but a heading. nil: there's none.
    var line: TokenColour?
    // At the left of the selected row while the keyboard is somewhere else.
    var stripe = Look.accentQuiet
}

@MainActor
final class RowTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table: RowTableView
    private(set) var rows: [TableRow] = []
    private(set) var selection: Set<String> = []

    // A person changed the selection, with the row they went to last.
    var onSelect: (_ selection: Set<String>, _ last: String?) -> Void = { _, _ in }
    var onReturn: () -> Void = {}
    // A click on a row, also on the one that's selected already.
    var onClick: (_ id: String) -> Void = { _ in }
    // An arrow key that had no row to go to, with 1 for down and -1 for up.
    var onStuck: (_ step: Int) -> Void = { _ in }
    // The pointer came over the rows, moved there, or left them.
    var onPointer: (Bool) -> Void = { _ in }
    // Another row is under it now, or none.
    var onPointed: (_ id: String?) -> Void = { _ in }

    // Above 0 while this view changes the table itself, so none of it counts as a person's doing.
    private var changing = 0
    private let look: RowLook

    init(look: RowLook = RowLook()) {
        table = RowTableView()
        self.look = look
        super.init(frame: .zero)
        table.style = .plain
        table.headerView = nil
        // Letters belong to the window.
        table.allowsTypeSelect = false
        table.allowsColumnReordering = false
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.floatsGroupRows = true
        table.target = self
        table.action = #selector(clicked)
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
        // A second row with the same ID would make the table's count wrong.
        var ids: Set<String> = []
        let new = new.filter { ids.insert($0.id).inserted }
        guard new != rows else { return }
        let focus = window?.firstResponder
        let anchors = rowsInPlace()
        changing += 1
        let old = rows
        rows = new
        let moved = update(from: old)
        applySelection()
        layoutSubtreeIfNeeded()
        if let anchors { keep(anchors, of: old, besides: moved) }
        giveBack(focus)
        changing -= 1
        table.followPointer()
    }

    // The rows that went to another place, for the caller.
    private func update(from old: [TableRow]) -> Set<String> {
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
            var (resized, turned) = (IndexSet(), IndexSet())
            for (index, row) in rows.enumerated() {
                guard let was = before[row.id], old[was] != row else { continue }
                cell(at: index)?.rootView = row.view()
                let behind = table.rowView(atRow: index, makeIfNecessary: false) as? LookRow
                behind?.hasLine = row.hasLine
                if old[was].height != row.height || row.height == nil { resized.insert(index) }
                if old[was].isHeading != row.isHeading { turned.insert(index) }
            }
            if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
            // The table only asks what a row is when it's a new one.
            if !turned.isEmpty {
                table.removeRows(at: turned, withAnimation: [])
                table.insertRows(at: turned, withAnimation: [])
            }
        }
        return moved
    }

    private func cell(at index: Int) -> RowCell? {
        // A heading's view is in no column.
        if rows[index].isHeading {
            let row = table.rowView(atRow: index, makeIfNecessary: false)
            return row?.subviews.lazy.compactMap { $0 as? RowCell }.first
        }
        return table.view(atColumn: 0, row: index, makeIfNecessary: false) as? RowCell
    }

    // MARK: - What stays where it was

    // The rows you see and how far each is scrolled past, or nil at the very top, where a new first
    // row should be seen.
    private func rowsInPlace() -> [(index: Int, past: CGFloat)]? {
        let y = contentView.bounds.minY
        guard y > 0 else { return nil }
        let seen = table.rows(in: contentView.bounds)
        return (seen.lowerBound..<seen.upperBound).filter(rows.indices.contains).map {
            ($0, y - table.rect(ofRow: $0).minY)
        }
    }

    // Puts the first of them that's still there back at its height, or else the next one of all.
    // One that moved isn't followed to where it went.
    private func keep(
        _ anchors: [(index: Int, past: CGFloat)], of old: [TableRow], besides moved: Set<String>
    ) {
        let now = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        let past = Dictionary(anchors.map { ($0.index, $0.past) }) { first, _ in first }
        for index in old.indices[(anchors.first?.index ?? old.count)...] {
            guard !moved.contains(old[index].id), let place = now[old[index].id] else { continue }
            scroll(toY: table.rect(ofRow: place).minY + (past[index] ?? 0))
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

    // It has a place in the window, so a row can be brought into sight.
    var canScroll: Bool { contentView.bounds.height > 0 }

    // Brings the row into sight. The heading that stays at the top never covers it.
    func scroll(to id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        changing += 1
        layoutSubtreeIfNeeded()
        table.scrollRowToVisible(index)
        uncover(index)
        changing -= 1
        table.followPointer()
    }

    // The height of the heading that stands over a row once that's at the top.
    private func covered(above index: Int) -> CGFloat {
        guard !rows[index].isHeading,
            let heading = rows[..<index].lastIndex(where: \.isHeading)
        else { return 0 }
        return table.rect(ofRow: heading).height
    }

    private func uncover(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        let top = table.rect(ofRow: index).minY - covered(above: index)
        if top < contentView.bounds.minY { scroll(toY: top) }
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
        if changing == 0 { table.followPointer() }
    }

    override func tile() {
        super.tile()
        // The first layout and a new size show other rows without any scrolling.
        if changing == 0, window != nil { table.followPointer() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        table.followPointer()
    }

    // The arrow keys move the view too, but by going somewhere and not by scrolling.
    fileprivate func pressing(_ keys: () -> Void) {
        changing += 1
        keys()
        uncover(table.selectedRow)
        changing -= 1
        table.followPointer()
    }

    // MARK: - The table's questions

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        let row = rows[index]
        if let height = row.height { return height }
        let cell = RowCell(rootView: row.view())
        cell.frame.size.width = max(1, table.bounds.width)
        return max(1, cell.fittingSize.height)
    }

    func tableView(
        _ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int
    ) -> NSView? {
        RowCell(rootView: rows[index].view())
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow index: Int) -> Bool {
        rows[index].isSelectable && !rows[index].isHeading
    }

    func tableView(_ tableView: NSTableView, isGroupRow index: Int) -> Bool {
        rows[index].isHeading
    }

    func tableView(_ tableView: NSTableView, rowViewForRow index: Int) -> NSTableRowView? {
        let row = rows[index]
        let behind = LookRow(
            isHeading: row.isHeading, tint: row.tint, look: look, answers: row.isSelectable)
        behind.hasLine = row.hasLine
        return behind
    }

    @objc private func clicked() {
        if rows.indices.contains(table.clickedRow) { onClick(rows[table.clickedRow].id) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isOurs else { return }
        selection = Set(table.selectedRowIndexes.map { rows[$0].id })
        let last = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil
        onSelect(selection, last)
    }

    // An arrow key is a person's, though its scrolling isn't by hand.
    private var isOurs: Bool { changing > (table.isPressing ? 1 : 0) }

    // The heading that stands over other rows there, or nil.
    fileprivate func standing(at point: NSPoint) -> Int? {
        let top = table.row(at: NSPoint(x: 1, y: contentView.bounds.minY))
        guard rows.indices.contains(top),
            let heading = rows[...top].lastIndex(where: \.isHeading),
            let view = table.rowView(atRow: heading, makeIfNecessary: false), view.isFloating,
            view.convert(view.bounds, to: table).contains(point)
        else { return nil }
        return heading
    }

    fileprivate func menu(at point: NSPoint) -> NSMenu? {
        let index = standing(at: point) ?? table.row(at: point)
        return rows.indices.contains(index) ? rows[index].menu?() : nil
    }
}

// A row's SwiftUI view.
final class RowCell: NSHostingView<AnyView> {}

// What's behind it. It draws where you are and what's under the pointer, and a heading its
// band.
final class LookRow: NSTableRowView {
    private let isHeading: Bool
    private let tint: HeadingTint?
    private let look: RowLook
    private let answers: Bool
    fileprivate(set) var hasLine = true {
        didSet { if hasLine != oldValue { needsDisplay = true } }
    }
    fileprivate(set) var isPointedAt = false {
        didSet { if isPointedAt != oldValue { needsDisplay = true } }
    }

    init(isHeading: Bool, tint: HeadingTint?, look: RowLook, answers: Bool) {
        self.isHeading = isHeading
        self.tint = tint
        self.look = look
        self.answers = answers
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isEmphasized: Bool { didSet { needsDisplay = true } }

    override func drawBackground(in dirty: NSRect) {
        if isHeading, let tint {
            // Rows go by under it, so it's filled before the fade.
            fill(bounds, SoftLook.sideBar)
            NSGradient(
                starting: tint.colour.opacity(tint.start).nsColor,
                ending: tint.colour.opacity(tint.end).nsColor)?
                .draw(in: bounds, angle: 0)
            let edge = NSRect(x: 0, y: 0, width: 3, height: bounds.height)
            fill(edge, tint.colour.opacity(tint.edge))
            return
        }
        if isHeading {
            fill(bounds, SoftLook.band)
            fill(NSRect(x: 0, y: 0, width: bounds.width, height: 1), Look.hairline)
            fill(NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1), Look.hairline)
            return
        }
        if let line = look.line, answers, hasLine {
            fill(NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1), line)
        }
        if isPointedAt, answers, !isSelected { fill(bounds, Look.hover) }
    }

    override func drawSelection(in dirty: NSRect) {
        fill(bounds, isEmphasized ? Look.selected : Look.selectedQuiet)
        fill(
            NSRect(x: 0, y: 0, width: Look.stripe, height: bounds.height),
            isEmphasized ? Look.accent : look.stripe)
    }

    override func drawSeparator(in dirty: NSRect) {}

    private func fill(_ rect: NSRect, _ colour: TokenColour) {
        colour.nsColor.setFill()
        rect.fill(using: .sourceOver)
    }
}

final class RowTableView: NSTableView {
    fileprivate weak var owner: RowTable?
    fileprivate var isPressing = false
    private var pointerArea: NSTrackingArea?
    private weak var pointed: LookRow?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            owner?.onReturn()
            return
        }
        guard let owner, event.specialKey == .upArrow || event.specialKey == .downArrow else {
            super.keyDown(with: event)
            return
        }
        let before = selectedRow
        isPressing = true
        owner.pressing { super.keyDown(with: event) }
        isPressing = false
        if selectedRow == before { owner.onStuck(event.specialKey == .upArrow ? -1 : 1) }
    }

    // A heading that stands over other rows takes the click, and not the row under it.
    override func mouseDown(with event: NSEvent) {
        if owner?.standing(at: convert(event.locationInWindow, from: nil)) != nil { return }
        super.mouseDown(with: event)
    }

    // The rows have moved under a pointer that stands still.
    fileprivate func followPointer() {
        if pointed != nil, let window { point(at: window.mouseLocationOutsideOfEventStream) }
    }

    private func point(at place: NSPoint?) {
        let index = place.map { row(at: convert($0, from: nil)) } ?? -1
        let row = index < 0 ? nil : rowView(atRow: index, makeIfNecessary: false) as? LookRow
        guard row !== pointed else { return }
        pointed?.isPointedAt = false
        row?.isPointedAt = true
        pointed = row
        let rows = owner?.rows ?? []
        owner?.onPointed(row != nil && rows.indices.contains(index) ? rows[index].id : nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.menu(at: convert(event.locationInWindow, from: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) { owner?.onPointer(true) }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        point(at: event.locationInWindow)
        owner?.onPointer(true)
    }

    override func mouseExited(with event: NSEvent) {
        point(at: nil)
        owner?.onPointer(false)
    }
}
