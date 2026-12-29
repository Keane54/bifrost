// The list of an Overview (docs/behaviour/overview.md): the headings and the rows under them, in
// one table (user decision, 2026-11-16: an NSTableView, which reuses its views for a live list).
//
// - Nothing moves while the pointer is over the list. The rows keep their places and only say
//   something else, until the pointer leaves or somebody does something (OverviewModel.settled).
// - The selection is SelectionModel's. The table's own only follows it, for VoiceOver, and the row
//   views draw it.
// - This view takes the keyboard at a click. It has the Overview rows mark, so the Bifrost keys act
//   on its rows. A key that none of them took comes to keyDown.
// - One TimerSlot changes the ages, and rests while nobody can see the panel (Sight).
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import SwiftUI

// What the list of one Overview shows.
package struct OverviewInput: Equatable, Sendable {
    package var list: OverviewList
    package var rows: [String: SessionRow]
    package var starting: [StartingSession]
    package var pulls: String?
    package var arePullsDismissed: Bool
    // True until the session list has loaded.
    package var listStarts: Bool
    package var spot: OverviewSpot?
    package var settled: Int
    package var metrics: CanvasMetrics

    @MainActor
    package init(model: OverviewModel, panel: PanelID, look: PanelLook) {
        list = model.list(panel)
        rows = Dictionary(model.sessions.rows.map { ($0.sessionId, $0) }) { first, _ in first }
        starting = model.starting()
        pulls = model.pulls?.text
        arePullsDismissed = model.arePullsDismissed
        listStarts = model.sessions.status == .starting
        spot = model.selectedSpot
        settled = model.settled
        metrics = look.metrics
    }
}

@MainActor
package final class OverviewRowsView: NSView, NSTableViewDataSource, NSTableViewDelegate,
    SessionRowsPointer
{
    package static let looking = "Looking for your sessions…"

    // What a row of the table is.
    package enum Entry: Hashable {
        // The line between two groups.
        case gap(SessionGroup)
        case heading(SessionGroup)
        case spot(OverviewSpot, in: SessionGroup)
    }

    package let panel: PanelID
    private let model: OverviewModel
    // The key filter of the window, for the hold keys of a row click (D8).
    private let filter: () -> WindowKeyFilter?
    package let scrollView = NSScrollView()
    package let table = OverviewTable()
    package let buttons = NSHostingView(rootView: AnyView(EmptyView()))
    package let empty: PassiveHostingView<OverviewEmpty>
    package private(set) var input: OverviewInput?
    // What's drawn. While the pointer is over the list that can be older than the input.
    package private(set) var entries: [Entry] = []
    private var shown: OverviewList?
    private var shownRows: [String: SessionRow] = [:]
    // What the longest project in the list needs, in layout units.
    private var project = 0.0
    // The rows as they were last drawn.
    private var drawnShape = OverviewShape(list: 0, group: .idle)
    private var isHeld = false
    private let ageTimer: TimerSlot
    private lazy var sight = Sight(of: self) { [weak self] seen in
        if seen { self?.ageTick() } else { self?.ageTimer.stop() }
    }
    // The pointer in the coordinates of the window while it's over the list, the row under it, and
    // the one with the button down.
    private var pointer: NSPoint?
    private var pointed: Entry?
    private var pressed: Entry?

    // Tells the line at the bottom whether the keys act on these rows.
    var onFocus: (Bool) -> Void = { _ in }

    package init(
        panel: PanelID, model: OverviewModel, look: PanelLook,
        filter: @escaping () -> WindowKeyFilter?
    ) {
        self.panel = panel
        self.model = model
        self.filter = filter
        ageTimer = TimerSlot(clock: model.clock)
        empty = PassiveHostingView(rootView: OverviewEmpty(model: model, look: look))
        super.init(frame: .zero)
        identifier = FocusMark.overviewRows(panel)
        table.rows = self
        table.pointer = self
        table.dataSource = self
        table.delegate = self
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        addSubview(scrollView)
        empty.isHidden = true
        addSubview(empty)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appLeft), name: NSApplication.didResignActiveNotification,
            object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    // MARK: - The keyboard

    override package var acceptsFirstResponder: Bool { true }
    // The rows are not in the Tab loop of the window. A click or the focus key focuses them.
    override package var canBecomeKeyView: Bool { false }

    override package func mouseDown(with event: NSEvent) { focus() }

    override package func keyDown(with event: NSEvent) {
        guard let key = KeyEvent(event, isComposing: false), let move = RowsMove(key) else {
            return super.keyDown(with: event)
        }
        model.settle()
        settle()
        switch move {
        case .fold: model.fold(panel)
        case .unfold: model.unfold(panel)
        case .pageUp, .pageDown, .top, .bottom: scroll(move)
        }
    }

    // Cmd+Z in the Edit menu.
    @objc package func undo(_ sender: Any?) { model.undoMark() }

    override package func becomeFirstResponder() -> Bool {
        onFocus(true)
        refreshLooks(hasKeyboard: true)
        return super.becomeFirstResponder()
    }

    override package func resignFirstResponder() -> Bool {
        onFocus(false)
        refreshLooks(hasKeyboard: false)
        return super.resignFirstResponder()
    }

    private var hasKeyboard: Bool { window?.firstResponder === self }

    package func focus() {
        guard let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    // MARK: - The view

    override package func layout() {
        super.layout()
        if scrollView.frame != bounds { scrollView.frame = bounds }
        empty.frame = bounds
        guard input != nil else { return }
        if shape(.idle) != drawnShape { draw(reloads: false) }
    }

    // The panel is in no window.
    package func stop() {
        ageTimer.stop()
        pressed = nil
        hover(at: nil)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sight.followWindow()
    }

    override package func viewDidHide() {
        super.viewDidHide()
        sight.look()
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        sight.look()
    }

    // MARK: - What it shows

    package func apply(_ new: OverviewInput) {
        guard new != input else { return }
        let old = input
        input = new
        let isRescaled = old?.metrics != new.metrics
        if old?.settled != new.settled { isHeld = false }
        settle(reloads: isRescaled)
        // Only a selection that moved scrolls. What arrives never does.
        if new.spot != old?.spot, let spot = new.spot { reveal(spot) }
    }

    // Show what's there now, unless the pointer is over the list. Then the rows stay, with one that
    // left the session list as it was last.
    private func settle(reloads: Bool = false) {
        guard let input else { return }
        if isHeld, shown != nil {
            shownRows.merge(input.rows) { _, new in new }
        } else {
            shown = input.list
            shownRows = input.rows
            project = longestProject()
        }
        draw(reloads: reloads)
    }

    // The same few projects are in many rows, so each is only measured once.
    private func longestProject() -> Double {
        let now = model.nowMilliseconds
        let sections = shown?.sections.filter { !$0.isFolded } ?? []
        let lines = sections.flatMap { section in
            section.spots.compactMap { line(.spot($0, in: section.group), now: now) }
        }
        let look: [NSAttributedString.Key: Any] = [
            .font: Fonts.look(.name, metrics: metrics), .kern: Look.Role.name.tracking,
        ]
        let widths = Dictionary(uniqueKeysWithValues: Set(lines.map(\.project)).map {
            ($0, ($0 as NSString).size(withAttributes: look).width.rounded(.up))
        })
        return lines.map { line in
            (widths[line.project] ?? 0) / metrics.points(1)
                + (line.watch == nil ? 0 : OverviewShape.eye + OverviewShape.eyeGap)
        }.max() ?? 0
    }

    private func draw(reloads: Bool) {
        guard let shown, let input else { return }
        var entries: [Entry] = []
        for section in shown.sections {
            if !entries.isEmpty { entries.append(.gap(section.group)) }
            entries.append(.heading(section.group))
            if section.isFolded { continue }
            entries += section.spots.map { .spot($0, in: section.group) }
        }
        let old = drawnShape
        drawnShape = shape(.idle)
        // At another width a row can have another height.
        if entries != self.entries || reloads || drawnShape.width != old.width {
            let place = firstInView()
            self.entries = entries
            table.reloadData()
            if let place { keep(place) }
        } else {
            refreshLines()
        }
        showSelection(input.spot)
        empty.isHidden = !entries.isEmpty
        follow(isNew: true)
        scheduleAge()
    }

    // MARK: - What stays where it was

    // The first row in view and how far it's scrolled past, or nil at the very top, where what's
    // new should show.
    private func firstInView() -> (entries: [Entry], past: CGFloat)? {
        let top = scrollView.contentView.bounds.minY
        guard top > 0 else { return nil }
        let first = table.row(at: NSPoint(x: 1, y: top + headingHeight + 1))
        guard entries.indices.contains(first) else { return nil }
        return (Array(entries[first...]), top - table.rect(ofRow: first).minY)
    }

    // Put it back at its height, or else the next one that's still there.
    private func keep(_ place: (entries: [Entry], past: CGFloat)) {
        for (number, entry) in place.entries.enumerated() {
            guard let row = entries.firstIndex(of: entry) else { continue }
            return scroll(
                to: table.rect(ofRow: row).minY + (number == 0 ? place.past : -headingHeight))
        }
    }

    private func scroll(to y: CGFloat) {
        let clip = scrollView.contentView
        let target = clip.constrainBoundsRect(
            NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)
        ).origin
        guard target != clip.bounds.origin else { return }
        clip.scroll(to: target)
        scrollView.reflectScrolledClipView(clip)
    }

    // Scroll as little as it takes to show the row below the heading that stays at the top.
    private func reveal(_ spot: OverviewSpot) {
        guard let row = entries.firstIndex(where: { Self.spot(of: $0) == spot }) else { return }
        let place = table.rect(ofRow: row)
        let shown = scrollView.contentView.bounds
        let isHeading = Self.isHeading(entries[row])
        let top = place.minY - (isHeading ? 0 : headingHeight)
        if top < shown.minY {
            scroll(to: top)
        } else if place.maxY > shown.maxY {
            scroll(to: place.maxY - shown.height)
        }
    }

    private func scroll(_ move: RowsMove) {
        let shown = scrollView.contentView.bounds
        let page = max(0, shown.height - headingHeight)
        switch move {
        case .pageUp: scroll(to: shown.minY - page)
        case .pageDown: scroll(to: shown.minY + page)
        case .top: scroll(to: 0)
        case .bottom: scroll(to: table.frame.height)
        case .fold, .unfold: break
        }
        follow()
    }

    // MARK: - The ages

    private func scheduleAge() {
        let now = model.nowMilliseconds
        let steps = entries.compactMap { line($0, now: now)?.since }
            .map { OverviewFormat.ageStep($0, now: now) }
        guard sight.isSeen, let step = steps.min() else { return ageTimer.stop() }
        ageTimer.start(after: step) { [weak self] in self?.ageTick() }
    }

    private func ageTick() {
        refreshLines()
        scheduleAge()
    }

    // MARK: - The rows

    package static let headingUnits = 28.0
    private var metrics: CanvasMetrics { input?.metrics ?? CanvasMetrics(interfaceScale: 100) }
    private var headingHeight: CGFloat { metrics.points(Self.headingUnits).rounded() }

    private static func isHeading(_ entry: Entry) -> Bool {
        if case .heading = entry { true } else { false }
    }

    private static func spot(of entry: Entry) -> OverviewSpot? {
        switch entry {
        case .gap: nil
        case .heading(let group): .group(group)
        case .spot(let spot, _): spot
        }
    }

    package func shape(_ group: SessionGroup) -> OverviewShape {
        OverviewShape(list: bounds.width / metrics.points(1), group: group, project: project)
    }

    package func line(_ entry: Entry, now: Int) -> OverviewLine? {
        guard case .spot(let spot, _) = entry else { return nil }
        switch spot {
        case .row(let id): return shownRows[id].map { OverviewLine($0, now: now) }
        case .trust:
            return input?.starting.first { $0.refused != nil }.map(OverviewLine.init)
        case .start(let id):
            return input?.starting.first { $0.id == id }.map(OverviewLine.init)
        case .pulls:
            return OverviewLine(
                pulls: input?.pulls ?? "", isDismissed: input?.arePullsDismissed == true)
        case .group: return nil
        }
    }

    private func content(_ entry: Entry) -> AnyView {
        let style = PanelStyle(metrics: metrics, transparency: 0, isSoft: true)
        let width = entry == pointed && buttons.superview != nil ? buttons.frame.width : 0
        switch entry {
        case .gap: return AnyView(EmptyView())
        case .heading(let group):
            // The number is that of now, also while the rows stay.
            let count = input?.list.sections.first { $0.group == group }?.spots.count ?? 0
            return AnyView(
                GroupHeading(
                    group.title, count: "(\(count))", isFolded: isFolded(group), style: style,
                    left: OverviewShape.left
                )
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits([.isHeader, .isButton])
                .accessibilityValue(isFolded(group) ? "Collapsed" : "Expanded"))
        case .spot(_, let group):
            guard let line = line(entry, now: model.nowMilliseconds) else {
                return AnyView(EmptyView())
            }
            return AnyView(
                OverviewLineView(line: line, shape: shape(group), style: style, buttons: width))
        }
    }

    package func isFolded(_ group: SessionGroup) -> Bool {
        shown?.sections.first { $0.group == group }?.isFolded == true
    }

    // How often the rows in view were drawn again, for a test.
    package private(set) var drawn = 0

    // Draw the rows in view again. SwiftUI only draws what changed in each.
    private func refreshLines() {
        drawn += 1
        table.enumerateAvailableRowViews { view, index in
            guard self.entries.indices.contains(index) else { return }
            (view as? OverviewRowView)?.host?.rootView = self.content(self.entries[index])
        }
        refreshLooks()
    }

    private func refreshLooks(hasKeyboard: Bool? = nil) {
        let hasKeyboard = hasKeyboard ?? self.hasKeyboard
        table.enumerateAvailableRowViews { view, index in
            guard self.entries.indices.contains(index) else { return }
            let entry = self.entries[index]
            let spot = Self.spot(of: entry)
            (view as? OverviewRowView)?.look = OverviewRowLook(
                isSelected: spot != nil && spot == self.input?.spot, hasKeyboard: hasKeyboard,
                isPointed: entry == self.pointed, isPressed: entry == self.pressed)
        }
    }

    private func showSelection(_ spot: OverviewSpot?) {
        let row = spot.flatMap { spot in entries.firstIndex { Self.spot(of: $0) == spot } }
        let wanted = row.map { IndexSet(integer: $0) } ?? IndexSet()
        if table.selectedRowIndexes != wanted {
            table.selectRowIndexes(wanted, byExtendingSelection: false)
        }
        refreshLooks()
    }

    // MARK: - The pointer

    private func entry(at point: NSPoint) -> Entry? {
        let row =
            table.floatingRow(at: point) {
                self.entries.indices.contains($0)
                    && Self.isHeading(self.entries[$0])
            } ?? table.row(at: point)
        return entries.indices.contains(row) ? entries[row] : nil
    }

    // The pointer moved over the list, or left it.
    func hover(at windowPoint: NSPoint?) {
        pointer = windowPoint
        if windowPoint == nil {
            isHeld = false
            settle()
        } else {
            isHeld = true
            follow()
        }
    }

    // Somebody went to another app and left the pointer here.
    @objc private func appLeft() {
        guard isHeld else { return }
        isHeld = false
        settle()
    }

    // The buttons are on the row under the pointer. isNew: the rows have changed since.
    private func follow(isNew: Bool = false) {
        let entry = pointer.flatMap { self.entry(at: table.convert($0, from: nil)) }
        guard isNew || entry != pointed else { return }
        pointed = entry
        // After a click on a button the next row is under the pointer, and it isn't there yet.
        let row = entry.flatMap(entries.firstIndex)
            .flatMap { table.rowView(atRow: $0, makeIfNecessary: true) }
        if let row, let view = entry.flatMap(rowButtons) {
            buttons.rootView = AnyView(view)
            if buttons.superview !== row { row.addSubview(buttons) }
            let width = buttons.fittingSize.width.rounded(.up)
            let place = entry.map(buttonsPlace) ?? (end: 0, top: 0)
            buttons.frame = NSRect(
                x: row.bounds.width - place.end - width, y: place.top, width: width,
                height: row.bounds.height - place.top)
            buttons.autoresizingMask = [.minXMargin]
        } else {
            buttons.removeFromSuperview()
        }
        refreshLines()
    }

    // How far the buttons stay from the right and from the top of the row. They're at the end of
    // the words, and those are on the second line when there is one.
    private func buttonsPlace(_ entry: Entry) -> (end: CGFloat, top: CGFloat) {
        guard case .spot(_, let group) = entry, let line = line(entry, now: model.nowMilliseconds)
        else {
            // The chevron of a heading stays.
            return (metrics.points(26), 0)
        }
        let shape = shape(group)
        return (metrics.points(shape.afterWords(line)), metrics.points(shape.buttonsTop))
    }

    private func rowButtons(_ entry: Entry) -> OverviewRowButtons? {
        let style = PanelStyle(metrics: metrics, transparency: 0, isSoft: true)
        if entry == .heading(.newResponse) {
            return OverviewRowButtons(
                words: .init(title: "Mark all as read") { [model] in model.markAllRead() },
                isInHeading: true, style: style)
        }
        guard case .spot(let spot, _) = entry else { return nil }
        let action = model.attentionAction(spot)
        let open: String? =
            switch spot {
            case .trust, .pulls: "Open"
            case .row(let id): shownRows[id].flatMap { $0.canOpen ? $0.openLabel : nil }
            case .group, .start: nil
            }
        let mark = { [model, panel] in model.mark(spot, in: panel) }
        let tip = action.map { model.tip($0) }
        var buttons = OverviewRowButtons(style: style)
        switch action {
        case .restore: buttons.words = .init(title: "Restore", tip: tip, run: mark)
        case .dismiss, .markRead:
            buttons.mark = .init(action: action ?? .dismiss, tip: tip ?? "", run: mark)
        default: break
        }
        if model.list(panel).group(of: spot) == .attention, let open {
            buttons.words = .init(title: open) { [model, panel] in
                model.select(spot)
                model.open(spot, in: panel)
            }
        }
        return buttons.words == nil && buttons.mark == nil ? nil : buttons
    }

    // A press on a row claims a held hold key for it (D8).
    package func press(at point: NSPoint) {
        focus()
        pressed = entry(at: point)
        refreshLooks()
        if case .spot(.row(let id), _) = pressed { filter()?.rowPress(id) }
    }

    package func dragged(to point: NSPoint, event: NSEvent) {}

    // On the row of the press it's a click.
    package func release(at point: NSPoint, clicks: Int) {
        let pressed = pressed
        self.pressed = nil
        refreshLooks()
        guard let pressed, entry(at: point) == pressed else { return }
        switch pressed {
        case .gap, .spot(.start, _), .spot(.group, _): break
        case .heading(let group): model.toggleFold(panel, group)
        case .spot(.row(let id), _): model.rowClicked(id, clicks: clicks, filter: filter())
        case .spot(let spot, _):
            model.select(spot)
            if clicks == 2 { model.open(spot, in: panel) }
        }
    }

    // The row menu at the point. It doesn't change the selection (D6).
    package func rightClick(at point: NSPoint) {
        focus()
        guard case .spot(.row(let id), _) = entry(at: point), let row = input?.rows[id] else {
            return
        }
        model.showRowMenu(row, convert(point, from: table), self)
    }

    // The same from VoiceOver, at the left of the bottom of the row.
    private func showMenu(_ entry: Entry) {
        guard case .spot(.row(let id), _) = entry, let row = input?.rows[id],
            let place = entries.firstIndex(of: entry)
        else { return }
        let rect = table.rect(ofRow: place)
        model.showRowMenu(row, convert(NSPoint(x: rect.minX, y: rect.maxY), from: table), self)
    }

    // MARK: - The table's questions

    package func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch entries[row] {
        case .gap: metrics.points(1).rounded(.up)
        case .heading: headingHeight
        case .spot(_, let group): metrics.points(shape(group).height).rounded()
        }
    }

    package func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        Self.isHeading(entries[row])
    }

    package func tableView(
        _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? { nil }

    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let entry = entries[row]
        // The last one of a group has the line between the groups under it.
        var hasLine = false
        if entries.indices.contains(row + 1), case .spot = entries[row + 1] { hasLine = true }
        let view = OverviewRowView(entry: entry, metrics: metrics, hasLine: hasLine)
        view.host?.rootView = content(entry)
        view.showMenu = { [weak self] in self?.showMenu(entry) }
        return view
    }

    package func tableView(_ tableView: NSTableView, didAdd row: NSTableRowView, forRow: Int) {
        refreshLooks()
    }

    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    package func selectionShouldChange(in tableView: NSTableView) -> Bool { false }
}

extension OverviewRowsView: NSMenuItemValidation {
    package func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(undo(_:)) || model.canUndo
    }
}

// A key that no Bifrost key took: it scrolls, or folds the group of the selected row. One with
// Command, Control or Option does nothing.
package enum RowsMove: Equatable {
    case pageUp, pageDown, top, bottom, fold, unfold

    package init?(_ key: KeyEvent) {
        guard key.isDown, key.modifiers.isDisjoint(with: [.command, .control, .option]),
            case .named(let name) = key.key
        else { return nil }
        switch name {
        case .pageUp: self = .pageUp
        case .pageDown: self = .pageDown
        case .home: self = .top
        case .end: self = .bottom
        case .space: self = key.modifiers.contains(.shift) ? .pageUp : .pageDown
        case .arrowLeft: self = .fold
        case .arrowRight: self = .unfold
        default: return nil
        }
    }
}

// Tells the rows view where the pointer is.
@MainActor
package final class OverviewTable: SessionRowsTable {
    weak var rows: OverviewRowsView?
    private var hoverArea: NSTrackingArea?

    override package init() {
        super.init()
        headerView = nil
        cornerView = nil
        floatsGroupRows = true
        columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // The buttons of the row under the pointer take their own clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard let buttons = rows?.buttons, let row = buttons.superview else { return hit }
        return buttons.hitTest(row.convert(point, from: superview)) ?? hit
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override package func mouseMoved(with event: NSEvent) {
        rows?.hover(at: event.locationInWindow)
    }

    override package func mouseEntered(with event: NSEvent) {
        rows?.hover(at: event.locationInWindow)
    }

    override package func mouseExited(with event: NSEvent) { rows?.hover(at: nil) }

    // A scroll moves the rows under the pointer.
    override package func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        rows?.hover(at: event.locationInWindow)
    }
}

package struct OverviewRowLook: Equatable {
    var isSelected = false
    var hasKeyboard = false
    var isPointed = false
    var isPressed = false
}

// A row, with what's behind it.
@MainActor
package final class OverviewRowView: NSTableRowView {
    package let entry: OverviewRowsView.Entry
    private let metrics: CanvasMetrics
    private let hasLine: Bool
    package let host: PassiveHostingView<AnyView>?
    package var look = OverviewRowLook() {
        didSet { if look != oldValue { needsDisplay = true } }
    }
    var showMenu: () -> Void = {}

    init(entry: OverviewRowsView.Entry, metrics: CanvasMetrics, hasLine: Bool) {
        self.entry = entry
        self.metrics = metrics
        self.hasLine = hasLine
        if case .gap = entry {
            host = nil
        } else {
            host = PassiveHostingView(rootView: AnyView(EmptyView()))
        }
        super.init(frame: .zero)
        guard let host else { return }
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override package func accessibilityPerformShowMenu() -> Bool {
        showMenu()
        return true
    }

    override package func drawBackground(in dirtyRect: NSRect) {
        let point = metrics.points(1)
        switch entry {
        case .gap: fill(bounds, SoftLook.listGap)
        case .heading(let group):
            group.tint.draw(in: bounds, metrics: metrics)
            if look.isPressed { fill(bounds, Look.hover) }
            if look.isSelected {
                (look.hasKeyboard ? Look.accent : Look.accentQuiet).nsColor.setFill()
                bounds.frame(withWidth: point, using: .sourceOver)
            }
        case .spot:
            if hasLine {
                fill(
                    NSRect(x: 0, y: bounds.maxY - point, width: bounds.width, height: point),
                    Look.rowLine)
            }
            // As in the list of the PR Workspace.
            if look.isSelected {
                fill(bounds, look.hasKeyboard ? Look.selected : Look.selectedQuiet)
                fill(
                    NSRect(x: 0, y: 0, width: metrics.points(Look.stripe), height: bounds.height),
                    Look.accent)
            } else if look.isPointed {
                fill(bounds, Look.hover)
            }
        }
    }

    override package func drawSelection(in dirtyRect: NSRect) {}
    override package func drawSeparator(in dirtyRect: NSRect) {}

    private func fill(_ rect: NSRect, _ colour: TokenColour) {
        colour.nsColor.setFill()
        rect.fill(using: .sourceOver)
    }
}

extension SessionGroup {
    fileprivate var tint: HeadingTint {
        switch self {
        case .attention: .strong(Look.needsYou)
        case .error: .strong(Look.failed)
        case .newResponse: .strong(Look.new)
        case .working, .idle, .dismissed, .parked: .faint(SoftLook.second)
        }
    }
}

// What an Overview without a session has in the place of the list.
package struct OverviewEmpty: View {
    // It's always there, whatever its key is.
    private static let newSession = KeySlot("new-session:mod")

    let model: OverviewModel
    let look: PanelLook

    package var body: some View {
        let style = PanelStyle(metrics: look.metrics, transparency: 0, isSoft: true)
        Group {
            if model.sessions.status == .starting {
                Text(OverviewRowsView.looking).font(style.font(.name))
                    .foregroundStyle(SoftLook.second.color)
            } else {
                Button {
                    if let slot = Self.newSession { model.run(slot) }
                } label: {
                    HStack(spacing: style.points(7)) {
                        Text(ActionID.newSession.label)
                        if let key = Self.newSession.flatMap(model.shownKey) {
                            Text(key).foregroundStyle(SoftLook.second.color)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(LookButtonStyle(style: style, small: true))
                .focusable(false)
            }
        }
        .padding(.horizontal, style.points(16)).padding(.vertical, style.points(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
