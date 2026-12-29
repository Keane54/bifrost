// The rows of the Event log (docs/behaviour/panels.md, The Event log panel): an NSTableView with
// the newest entry first. A row has the time, a mark for what went wrong, the session and the
// text. With no session the text takes that column too. A click opens the row, and its details
// (EventLogDetailView) show under it.
//
// - The table has one table column. Each cell (EventLogCell) puts the parts of its row in place.
//   The table reuses the cells, and it makes only the cells of the visible rows.
// - The table never takes the first responder and gives each key to the next responder. It has
//   no selection. A right-click on a row copies it.
// - New entries come in at the top. Only somebody who looks at the top with no row open sees them
//   push the rest down. For anybody else the row they look at stays where it is.
// - The panel gives a new EventLogInput at each change of a value that the table shows. A value
//   equal to the last one does nothing. The entries of the log change at most once each 250 ms
//   (EventBatcher), so a flood of events reloads the table at most once each 250 ms.
import AppKit
import BifrostFoundation
import BifrostLook

// The values that the rows show.
package struct EventLogInput: Equatable, Sendable {
    // The entries of the log, the oldest first.
    package var entries: [LogEntry]
    // The name of each session row by row ID (LogView.names).
    package var names: [String: String]
    package var filter: LogFilter
    package var metrics: CanvasMetrics

    package init(
        entries: [LogEntry], names: [String: String], filter: LogFilter, metrics: CanvasMetrics
    ) {
        self.entries = entries
        self.names = names
        self.filter = filter
        self.metrics = metrics
    }
}

@MainActor
package final class EventLogRowsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let cellID = NSUserInterfaceItemIdentifier("event-log-row")

    package let scrollView = NSScrollView()
    package let table = EventLogTable()
    // A test gives its own.
    package var pasteboard = NSPasteboard.general
    package var links = EventLogLinks()
    package var now: () -> Int = { Date.now.millisecondsSince1970 }
    // "Show around this time" of the row with this ID.
    package var onAround: (Int) -> Void = { _ in }
    package private(set) var input: EventLogInput?
    // The entries of the filter, the oldest first. Row 0 of the table shows the last one.
    package private(set) var shown: [LogEntry] = []
    // The ID of the entry whose details show. It stays the same when the entry happens again.
    package private(set) var openID: Int?
    package let detail = EventLogDetailView()
    // The cell of the open row. It's always the same one, so a click on its buttons that has begun
    // ends on them.
    private let openCell = EventLogCell(frame: .zero)
    private var detailWidth: CGFloat = 0
    #if DEBUG
    // The number of reloads of the table. A test counts them.
    package private(set) var reloads = 0
    #endif

    override package init(frame: NSRect) {
        super.init(frame: frame)
        let column = NSTableColumn(identifier: Self.cellID)
        table.intercellSpacing = .zero
        // The name of the column for accessibility. The table has no header.
        column.title = "Events"
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.rowMenu = { [weak self] in self?.menu(row: $0) }
        table.target = self
        table.action = #selector(clicked)
        table.dataSource = self
        table.delegate = self
        openCell.addSubview(detail)
        detail.onAction = { [weak self] in self?.run($0) }
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    override package func layout() {
        super.layout()
        scrollView.frame = bounds
        table.sizeLastColumnToFit()
        // Another width can give the texts of the details more lines or fewer.
        if detailWidth != table.bounds.width, let openRow {
            table.noteHeightOfRows(withIndexesChanged: [openRow])
        }
    }

    package func apply(_ new: EventLogInput) {
        guard new != input else { return }
        let old = input
        let isSame = old?.filter == new.filter
        // The place comes from the rows as they are before the change.
        let place = isSame ? place() : nil
        input = new
        if old?.metrics != new.metrics { table.rowHeight = height(EventLogLook.rowHeight) }
        // The names only change what a search finds.
        if old?.entries != new.entries || !isSame || !new.filter.search.isEmpty {
            shown = new.filter.apply(to: new.entries, names: new.names)
        }
        // An entry that left the log or the filter takes its details with it.
        if openRow == nil { openID = nil }
        reload()
        if let place { put(back: place) } else if old != nil, !isSame { scroll(to: 0) }
    }

    private func reload() {
        showDetail()
        table.reloadData()
        #if DEBUG
        reloads += 1
        #endif
    }

    // The entry of a row of the table: the newest first.
    package func entry(atRow row: Int) -> LogEntry? {
        let index = shown.count - 1 - row
        return shown.indices.contains(index) ? shown[index] : nil
    }

    private func row(ofID id: Int) -> Int? {
        shown.lastIndex { $0.id == id }.map { shown.count - 1 - $0 }
    }

    package var openRow: Int? { openID.flatMap(row(ofID:)) }

    // MARK: - The place

    // A row that can be seen with the ones after it, as the first can go or move to the top when it
    // happens again, and how far it is from the top of what can be seen.
    private struct Place {
        var entries: [LogEntry]
        var offset: CGFloat
    }

    // nil at the top with no row open, where new entries should show.
    private func place() -> Place? {
        let sight = scrollView.contentView.bounds
        let seen = table.rows(in: sight)
        guard seen.length > 0 else { return nil }
        var first = seen.location
        if let openRow, NSLocationInRange(openRow, seen) {
            first = openRow
        } else if sight.minY < 1 {
            return nil
        }
        let entries = (first..<NSMaxRange(seen)).compactMap(entry(atRow:))
        return Place(entries: entries, offset: table.rect(ofRow: first).minY - sight.minY)
    }

    private func put(back place: Place) {
        for old in place.entries {
            // The open row counts wherever it went.
            guard let row = row(ofID: old.id), old.id == openID || entry(atRow: row)?.seq == old.seq
            else { continue }
            return scroll(to: table.rect(ofRow: row).minY - place.offset)
        }
    }

    private func scroll(to y: CGFloat) {
        let clip = scrollView.contentView
        let end = shown.isEmpty ? 0 : table.rect(ofRow: shown.count - 1).maxY
        clip.scroll(to: NSPoint(x: 0, y: min(max(0, y), max(0, end - clip.bounds.height))))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - The open row

    @objc private func clicked() {
        let row = table.clickedRow
        guard let entry = entry(atRow: row) else { return }
        // A click in the details isn't one on the row.
        if entry.id == openID, let event = NSApp.currentEvent {
            let point = table.convert(event.locationInWindow, from: nil)
            if point.y > table.rect(ofRow: row).minY + height(EventLogLook.rowHeight) { return }
        }
        open(entry.id == openID ? nil : entry.id)
    }

    // Show the details of an entry, or of none.
    package func open(_ id: Int?) {
        guard id != openID else { return }
        let top = scrollView.contentView.bounds.minY
        openID = id
        guard input != nil else { return }
        reload()
        scroll(to: top)
        if let openRow { table.scrollRowToVisible(openRow) }
    }

    // Bring the open row to the middle, so what came before and after it shows as well.
    package func centreOpenRow() {
        guard let openRow else { return }
        layoutSubtreeIfNeeded()
        scroll(to: table.rect(ofRow: openRow).midY - scrollView.contentView.bounds.height / 2)
    }

    private func showDetail() {
        guard let input, let openRow, let entry = entry(atRow: openRow) else { return }
        let new = LogDetail(entry, names: input.names, under: input.filter.level, now: now())
        var actions: [LogAction] = []
        if let about = new.about, let label = new.aboutLabel, links.canOpen(about) {
            actions.append(.go(about, label))
        }
        if let setting = new.setting { actions.append(.setting(setting)) }
        let row = content(entry, input)
        detail.show(
            new, actions: actions + [.around, .copy], metrics: input.metrics,
            isInRow: { EventLogCell.showsAll(row, width: $0, metrics: input.metrics) })
    }

    private func content(_ entry: LogEntry, _ input: EventLogInput) -> EventLogCellContent {
        EventLogCellContent(entry, names: input.names, under: input.filter.level, now: now())
    }

    private func run(_ action: LogAction) {
        switch action {
        case .go(let about, _): links.open(about)
        case .setting(let name): links.openSetting(name)
        case .around: if let openID { onAround(openID) }
        case .copy: if let text = detail.detail?.copied { copy(text) }
        }
    }

    // MARK: - The menu

    // The menu of a row. Each item holds its text as it was at the click, as new entries move the
    // rows while the menu is open.
    package func menu(row: Int) -> NSMenu? {
        guard let input, let entry = entry(atRow: row) else { return nil }
        let menu = NSMenu()
        let (names, level) = (input.names, input.filter.level)
        let texts = [
            ("Copy this line", LogView.copied(entry, names: names, under: level)),
            ("Copy the details", LogDetail(entry, names: names, under: level, now: now()).copied),
        ]
        for (title, text) in texts {
            let item = menu.addItem(
                withTitle: title, action: #selector(copyText(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = text
        }
        return menu
    }

    @objc private func copyText(_ item: NSMenuItem) {
        if let text = item.representedObject as? String { copy(text) }
    }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - The data source and the delegate

    private func height(_ units: Double) -> CGFloat {
        (input?.metrics ?? CanvasMetrics(interfaceScale: 100)).points(units)
    }

    package func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let line = height(EventLogLook.rowHeight)
        guard openID != nil, entry(atRow: row)?.id == openID else { return line }
        detailWidth = tableView.bounds.width
        return line + detail.height(width: detailWidth)
    }

    package func tableView(
        _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? {
        guard let input, let entry = entry(atRow: row) else { return nil }
        let isOpen = entry.id == openID
        var cell = openCell
        // The open cell has no name, so the table never gives it to another row.
        if !isOpen {
            let used = table.makeView(withIdentifier: Self.cellID, owner: nil) as? EventLogCell
            cell = used ?? EventLogCell(frame: .zero)
            cell.identifier = Self.cellID
        }
        cell.show(
            content(entry, input),
            detail: isOpen ? detail : nil, metrics: input.metrics)
        return cell
    }

    // The table never selects a row.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    package func selectionShouldChange(in tableView: NSTableView) -> Bool { false }
}

// The content of one row: its time and its texts.
package struct EventLogCellContent: Equatable, Sendable {
    package var time: String
    package var row: LogRow
    package var isEvent: Bool

    package init(
        _ entry: LogEntry, names: [String: String], under level: LogFilter.Level = .everything,
        now: Int
    ) {
        time = LogView.time(entry.at, now: now)
        row = LogView.row(entry, names: names, under: level)
        isEvent = if case .event = entry.kind { true } else { false }
    }
}

// The view of one row: its parts as labels, and the details under them while it's open.
@MainActor
package final class EventLogCell: NSTableCellView {
    package let time = EventLogCell.label()
    package let mark = NSImageView()
    package let session = EventLogCell.label()
    package let text = EventLogCell.label()
    package let count = EventLogCell.label()
    private var metrics = CanvasMetrics(interfaceScale: 100)
    private var shownMark: LogMark?
    private weak var detail: NSView?

    override package init(frame: NSRect) {
        super.init(frame: frame)
        mark.imageScaling = .scaleNone
        for view in [time, mark, session, text, count] as [NSView] { addSubview(view) }
        textField = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    private static func label() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.drawsBackground = false
        label.isBordered = false
        label.isSelectable = false
        label.refusesFirstResponder = true
        return label
    }

    package func show(
        _ content: EventLogCellContent, detail: NSView? = nil, metrics: CanvasMetrics
    ) {
        if self.metrics != metrics { shownMark = nil }
        self.metrics = metrics
        self.detail = detail
        let name = Fonts.look(.name, metrics: metrics)
        let second = Fonts.look(.second, metrics: metrics)
        let row = content.row
        let colour =
            row.mark == .over
            ? EventLogLook.dim : content.isEvent ? EventLogLook.event : EventLogLook.line
        set(time, content.time, second, EventLogLook.dim)
        set(session, row.session ?? "", second, EventLogLook.dim)
        set(text, row.text, name, colour)
        set(count, row.count ?? "", second, EventLogLook.dim)
        session.isHidden = row.session == nil
        count.isHidden = row.count == nil
        show(row.mark)
        needsLayout = true
        needsDisplay = true
    }

    private func show(_ new: LogMark) {
        guard new != shownMark else { return }
        shownMark = new
        mark.isHidden = new == .none
        let word =
            switch new {
            case .error: "Error"
            case .warning: "Warning"
            case .over: "Works again"
            case .none: ""
            }
        mark.image = EventLogLook.sign(new, metrics: metrics, word: word)
    }

    private func set(_ label: NSTextField, _ value: String, _ font: NSFont, _ colour: TokenColour) {
        if label.font != font { label.font = font }
        if label.stringValue != value { label.stringValue = value }
        if label.textColor != colour.nsColor { label.textColor = colour.nsColor }
    }

    // The line under the row. An open one has the stripe and the tint of a selected row, and its
    // details are on the surface of a side bar.
    override package func draw(_ dirtyRect: NSRect) {
        let line = metrics.points(1)
        let end = NSRect(x: 0, y: bounds.maxY - line, width: bounds.width, height: line)
        guard detail != nil else {
            EventLogLook.rowLine.nsColor.setFill()
            return end.fill(using: .sourceOver)
        }
        let (row, rest) = bounds.divided(
            atDistance: metrics.points(EventLogLook.rowHeight), from: .minYEdge)
        EventLogLook.open.nsColor.setFill()
        row.fill(using: .sourceOver)
        EventLogLook.detail.nsColor.setFill()
        rest.fill()
        EventLogLook.edge.nsColor.setFill()
        end.fill(using: .sourceOver)
        EventLogLook.stripe.nsColor.setFill()
        NSRect(x: 0, y: 0, width: metrics.points(Look.stripe), height: bounds.height)
            .fill(using: .sourceOver)
    }

    override package func layout() {
        super.layout()
        let line = metrics.points(EventLogLook.rowHeight)
        let gap = metrics.points(EventLogLook.gap)
        let columns = LogColumns(width: bounds.width, metrics: metrics)
        let inset = EventLogLook.labelInset
        // The small text stands on the line of the text it belongs to.
        let top = ((line - text.intrinsicContentSize.height) / 2).rounded()
        let baseline = top + text.firstBaselineOffsetFromTop
        func place(_ label: NSTextField, x: CGFloat, width: CGFloat) {
            label.frame = NSRect(
                x: x - inset, y: baseline - label.firstBaselineOffsetFromTop,
                width: max(0, width) + 2 * inset, height: label.intrinsicContentSize.height)
        }
        time.isHidden = columns.time == nil
        place(time, x: columns.padding, width: columns.time ?? 0)
        mark.frame = NSRect(
            x: columns.mark, y: 0, width: metrics.points(EventLogLook.markWidth), height: line)
        var x = columns.text
        if !session.isHidden {
            place(session, x: x, width: columns.session)
            x += columns.session + gap
        }
        place(text, x: x, width: bounds.width - columns.padding - endWidth - x)
        place(
            count, x: bounds.width - columns.padding - endWidth + gap, width: endWidth - gap)
        detail?.frame = NSRect(
            x: 0, y: line, width: bounds.width, height: max(0, bounds.height - line))
    }

    // What the count takes from the text, with the space before it.
    private var endWidth: CGFloat {
        guard !count.isHidden else { return 0 }
        return Self.width(count.stringValue, .second, metrics) + metrics.points(EventLogLook.gap)
    }

    private static func width(
        _ text: String, _ role: Look.Role, _ metrics: CanvasMetrics
    ) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: Fonts.look(role, metrics: metrics)]).width
            .rounded(.up)
    }

    // Whether a row this wide shows all of its text, so its details needn't say it again.
    static func showsAll(
        _ content: EventLogCellContent, width: CGFloat, metrics: CanvasMetrics
    ) -> Bool {
        let columns = LogColumns(width: width, metrics: metrics)
        let gap = metrics.points(EventLogLook.gap)
        let session = content.row.session == nil ? 0 : columns.session + gap
        let count = content.row.count.map { Self.width($0, .second, metrics) + gap } ?? 0
        return columns.text + session + Self.width(content.row.text, .name, metrics) + count
            <= width - columns.padding
    }
}

// The table of the rows. It never takes the first responder, and it gives each key to the next
// responder.
@MainActor
package final class EventLogTable: PassiveTableView {
    // The menu of a row for a right-click.
    var rowMenu: (Int) -> NSMenu? = { _ in nil }

    override package func menu(for event: NSEvent) -> NSMenu? {
        rowMenu(row(at: convert(event.locationInWindow, from: nil)))
    }

    override package init() {
        super.init()
        headerView = nil
        cornerView = nil
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        allowsColumnReordering = false
        allowsColumnResizing = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
