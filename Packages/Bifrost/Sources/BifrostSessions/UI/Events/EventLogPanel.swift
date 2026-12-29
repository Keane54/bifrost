// The body of the Event log panel (docs/behaviour/panels.md, The Event log panel): the bar with
// the filters, the search and the count on top, then the rows (EventLogRowsView), or a text when
// no entry shows.
//
// - Three native menus: which kind, where from, and one session or pull request. They and the
//   search all have to fit (LogFilter). Each item holds its value, so a choice never depends on the
//   place of the item. While the last menu is open its list does not change: AppKit asks for the
//   items of now just before each open (menuNeedsUpdate(_:)), and a change while it's closed shows
//   at once. A choice stays in it after its last entry leaves the log, so the menu always shows it.
// - The filter outlives the body, so a panel that closes and opens again shows the same. What
//   somebody picks in the first menu is there after a restart too.
// - A link from another panel (EventLogModel.show) sets the filter so that its entry shows, and
//   opens it. When there's none any more, a line under the bar says so until the next change.
// - While the body is in a window, it follows the log, the names of the session rows, the state
//   of Live details and the Interface scale with Observations. The log changes at most once each
//   250 ms (EventBatcher), and a change of a row that does not change its name gives an equal
//   value, so a flood of events gives at most one update each 250 ms. Out of a window the body
//   follows nothing.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import Observation

// The values of the body that come from outside it.
package struct EventLogState: Equatable, Sendable {
    // The entries of the log, the oldest first.
    package var entries: [LogEntry]
    // The safe name of each session row by row ID (LogView.names).
    package var names: [String: String]
    // True while Live details is on.
    package var liveOn: Bool
    // The entry that a link asked for and that the panel hasn't shown yet.
    package var asked: LogAsk?
    package var metrics: CanvasMetrics

    package init(
        entries: [LogEntry], names: [String: String], liveOn: Bool, asked: LogAsk? = nil,
        metrics: CanvasMetrics
    ) {
        self.entries = entries
        self.names = names
        self.liveOn = liveOn
        self.asked = asked
        self.metrics = metrics
    }
}

// The filter of the panel, which stays for the run.
@MainActor
package final class EventLogChoice {
    package var filter: LogFilter
    // Keeps what was picked in the first menu.
    let keep: (LogFilter.Level) -> Void

    package init(
        level: LogFilter.Level = LogFilter().level,
        keep: @escaping (LogFilter.Level) -> Void = { _ in }
    ) {
        filter = LogFilter(level: level)
        self.keep = keep
    }
}

@MainActor
package final class EventLogPanel: NSView, NSMenuDelegate, NSSearchFieldDelegate {
    package static let anySource = "All categories"
    package static let anything = "Any session or PR"
    package static let noEvents = "No events yet."
    package static let noProblems = "No problems"
    package static let noMatches = "No results"
    package static let liveHint = "Session activity requires Live details."
    package static let openSettings = "Open Settings"
    package static let showEverything = "Show everything"
    package static let gone = "Details no longer available."
    package static let clear = "Clear the Event log…"
    package static let searchWord = "Search"

    package let rows = EventLogRowsView()
    package let levelMenu = LogMenu()
    package let sourceMenu = LogMenu()
    package let aboutMenu = LogMenu()
    package let search = LogSearchField()
    package let countLabel = NSTextField(labelWithString: "")
    package let more = TitleButton(label: "More")
    package let emptyText = NSTextField(wrappingLabelWithString: "")
    package let hintButton = LookButton("", small: true)
    package let goneText = NSTextField(wrappingLabelWithString: EventLogPanel.gone)
    package var links = EventLogLinks() {
        didSet { rows.links = links }
    }
    // The choices of the last menu, in their order.
    package private(set) var options: [LogOption] = []
    // True while that menu is open.
    private var menuOpen = false
    package private(set) var state: EventLogState?
    private let choice: EventLogChoice
    private let source: @MainActor @Sendable () -> EventLogState
    private let taken: @MainActor () -> Void
    private var following: Task<Void, Never>?

    package var filter: LogFilter { choice.filter }

    // source gives the values of now. It reads observable values, so the body follows them. taken
    // runs once the panel has shown what a link asked for.
    package init(
        choice: EventLogChoice = EventLogChoice(), taken: @escaping @MainActor () -> Void = {},
        source: @escaping @MainActor @Sendable () -> EventLogState
    ) {
        self.choice = choice
        self.taken = taken
        self.source = source
        super.init(frame: .zero)
        levelMenu.setAccessibilityLabel("Kind")
        sourceMenu.setAccessibilityLabel("Where from")
        aboutMenu.setAccessibilityLabel("Session or pull request")
        for level in LogFilter.Level.allCases { levelMenu.add(level.title, level) }
        sourceMenu.add(Self.anySource, nil)
        sourceMenu.shortWord = "All"
        aboutMenu.shortWord = "Any"
        for source in LogSource.allCases { sourceMenu.add(source.title, source) }
        aboutMenu.add(Self.anything, nil)
        for menu in [levelMenu, sourceMenu, aboutMenu] {
            menu.target = self
            menu.action = #selector(menuChose)
        }
        aboutMenu.menu?.delegate = self
        search.isBezeled = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.sendsWholeSearchString = false
        search.stringValue = filter.search
        search.delegate = self
        search.onFocus = { [weak self] in self?.searching = true }
        countLabel.textColor = EventLogLook.dim.nsColor
        for button in [more, hintButton] as [NSButton] {
            button.refusesFirstResponder = true
            button.target = self
        }
        more.action = #selector(showMore)
        hintButton.action = #selector(followHint)
        for text in [emptyText, goneText] {
            text.textColor = Look.text.nsColor
            text.isSelectable = false
            text.refusesFirstResponder = true
        }
        goneText.isHidden = true
        rows.onAround = { [weak self] in self?.showAround($0) }
        for view in [
            levelMenu, sourceMenu, aboutMenu, search, countLabel, more, goneText, rows, emptyText,
            hintButton,
        ] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit {
        following?.cancel()
    }

    override package var isFlipped: Bool { true }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            following?.cancel()
            following = nil
        } else {
            follow()
        }
    }

    private func follow() {
        guard following == nil else { return }
        let source = source
        let changes = Observations { source() }
        following = Task { [weak self] in
            for await state in changes { self?.apply(state) }
        }
    }

    // MARK: - The filter

    package func choose(_ new: LogFilter) {
        guard new != filter else { return }
        choice.filter = new
        goneText.isHidden = true
        if search.stringValue != new.search { search.stringValue = new.search }
        show()
    }

    @objc private func menuChose() {
        var new = filter
        new.level = levelMenu.value() ?? .everything
        new.source = sourceMenu.value()
        new.about = aboutMenu.value()
        // Not in choose, as a link into the log picks its own.
        if new.level != filter.level { choice.keep(new.level) }
        choose(new)
    }

    package func controlTextDidChange(_ notification: Notification) {
        var new = filter
        new.search = search.stringValue
        choose(new)
    }

    package func controlTextDidEndEditing(_ notification: Notification) { searching = false }

    // Esc empties the search first, and then gives the keys back to the window.
    package func control(
        _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
    ) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), search.stringValue.isEmpty
        else { return false }
        window?.makeFirstResponder(nil)
        return true
    }

    // Everything that happened around an entry, with the entry open in the middle.
    private func showAround(_ id: Int) {
        choose(LogFilter(level: .everything))
        rows.open(id)
        rows.centreOpenRow()
    }

    // MARK: - The menu of sessions and pull requests

    // AppKit asks for the items just before the menu opens: the menu gets the list of now.
    package func menuNeedsUpdate(_ menu: NSMenu) {
        guard let state else { return }
        showOptions(optionList(state))
    }

    package func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
    }

    // The action of a choice can come after the close, in the same turn of the main actor, so the
    // close changes no item. The next change or the next open gives the list of now.
    package func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
    }

    // What the log is about, then the choice when the log has no entry of it now.
    private func optionList(_ state: EventLogState) -> [LogOption] {
        var list = LogView.options(state.entries, names: state.names)
        if let about = filter.about, !list.contains(where: { $0.about == about }) {
            list.append(LogOption(about, label: LogView.label(about, names: state.names)))
        }
        return list
    }

    // The menu changes only when its list changes. A line parts the sessions, the pull requests
    // and the modules.
    private func showOptions(_ list: [LogOption]) {
        if list != options {
            options = list
            aboutMenu.empty()
            aboutMenu.add(Self.anything, nil)
            var place: Int?
            for option in list {
                if option.about.place != place { aboutMenu.menu?.addItem(.separator()) }
                place = option.about.place
                aboutMenu.add(option.label, option.about)
            }
        }
        aboutMenu.select(filter.about.map(AnyHashable.init))
    }

    // MARK: - The other buttons

    // The button under the empty text: the settings of Live details, or everything that the picked
    // session, pull request or module did.
    @objc private func followHint() {
        guard offersEverything else { return links.openLiveDetails() }
        var new = filter
        new.level = .everything
        choose(new)
    }

    // A session or a pull request with nothing wrong can still have a lot to show.
    private var offersEverything: Bool { filter.about != nil && filter.level != .everything }

    @objc private func showMore() {
        moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    // A small panel hides the search, so the menu opens it.
    package func moreMenu() -> NSMenu {
        let menu = NSMenu()
        if search.isHidden {
            menu.addItem(
                withTitle: Self.searchWord, action: #selector(showSearch), keyEquivalent: "")
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: Self.clear, action: #selector(clear), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }

    @objc private func showSearch() {
        searching = true
        layoutSubtreeIfNeeded()
        searching = window?.makeFirstResponder(search) == true
    }

    @objc private func clear() { links.clear() }

    // MARK: - What shows

    // A state equal to the last one does nothing: a change of a row that keeps its name gives an
    // equal state.
    private func apply(_ new: EventLogState) {
        guard new != state else { return }
        let old = state
        state = new
        if old?.metrics != new.metrics { applyMetrics(new.metrics) }
        show()
        if let asked = new.asked { show(asked, in: new) }
    }

    private func show(_ asked: LogAsk, in state: EventLogState) {
        guard let id = asked.entry else {
            taken()
            goneText.isHidden = false
            needsLayout = true
            return
        }
        // The entry comes with the next send of the batcher when it's that new.
        guard let entry = state.entries.last(where: { $0.id == id }) else { return }
        taken()
        // An earlier link can have left it, and choose does nothing when the filter stays the same.
        goneText.isHidden = true
        needsLayout = true
        choose(LogFilter(level: entry.severity == .info ? .everything : .problems))
        rows.open(id)
        rows.centreOpenRow()
    }

    private func show() {
        guard let state else { return }
        rows.apply(
            EventLogInput(
                entries: state.entries, names: state.names, filter: filter,
                metrics: state.metrics))
        if !menuOpen { showOptions(optionList(state)) }
        levelMenu.select(filter.level)
        sourceMenu.select(filter.source.map(AnyHashable.init))
        // What narrows the log down stands out from what doesn't.
        levelMenu.narrows = filter.level != LogFilter().level
        sourceMenu.narrows = filter.source != nil
        aboutMenu.narrows = filter.about != nil
        let shown = rows.shown.count
        countLabel.stringValue = filter.level.count(shown)
        rows.isHidden = shown == 0
        emptyText.isHidden = shown != 0
        // Without Live details no session writes here, so a log of them says how to get it.
        let isAboutSessions = filter.source == nil || filter.source == .sessions
        let hasEvents = filter.level == .everything || filter.level == .activity
        let needsLive =
            !state.liveOn && hasEvents && isAboutSessions && filter.about == nil
            && filter.search.isEmpty
        hintButton.isHidden = shown != 0 || !(needsLive || offersEverything)
        titleHint()
        // A picked session on its own reads like the whole log does.
        var unpicked = filter
        unpicked.about = nil
        emptyText.stringValue =
            needsLive
            ? Self.liveHint
            : LogFilter(level: filter.level) != unpicked
                ? Self.noMatches
                : hasEvents ? Self.noEvents : Self.noProblems
        needsLayout = true
    }

    private func applyMetrics(_ metrics: CanvasMetrics) {
        let font = Fonts.look(.name, metrics: metrics)
        for menu in [levelMenu, sourceMenu, aboutMenu] {
            menu.font = font
            menu.menu?.font = font
            menu.metrics = metrics
        }
        search.style(font, metrics)
        countLabel.font = Fonts.look(.second, metrics: metrics)
        goneText.font = Fonts.look(.note, metrics: metrics)
        emptyText.font = Fonts.look(.prose, metrics: metrics)
        hintButton.metrics = metrics
        let dots = EventLogLook.symbol(
            "ellipsis", size: 12, colours: [Look.second], metrics: metrics)
        if let dots { more.showImage(dots, size: metrics.points(14)) }
        needsDisplay = true
    }

    private func titleHint() {
        hintButton.title = offersEverything ? Self.showEverything : Self.openSettings
    }

    // MARK: - The layout

    private var metrics: CanvasMetrics { state?.metrics ?? CanvasMetrics(interfaceScale: 100) }
    // The edge of the search, for draw(_:), or nil while it makes room for the rows.
    private var searchBox: NSRect?
    private var barBottom: CGFloat = 0
    // True while the keyboard is in the search.
    private var searching = false {
        didSet { needsLayout = true }
    }

    override package func layout() {
        super.layout()
        let metrics = metrics
        let padding = LogColumns(width: bounds.width, metrics: metrics).padding
        let gap = metrics.points(EventLogLook.gap)
        let barGap = metrics.points(EventLogLook.barGap)
        let height = metrics.points(EventLogLook.controlHeight)
        // A search that's in use never goes.
        let isShort =
            bounds.height < metrics.points(EventLogLook.shortHeight) && !searching
            && filter.search.isEmpty
        search.isHidden = isShort
        countLabel.isHidden = isShort
        // The menus share the first line. The last one gets what the others leave.
        let moreX = bounds.width - padding - height + metrics.points(5)
        let end = isShort ? moreX - gap / 2 : bounds.width - padding
        let menus = [levelMenu, sourceMenu, aboutMenu]
        for menu in menus {
            menu.isNarrow = bounds.width < metrics.points(EventLogLook.narrowBar)
        }
        let widths = menus.map(\.intrinsicContentSize.width)
        let menuGap = min(
            metrics.points(EventLogLook.menuGap),
            max(
                metrics.points(EventLogLook.lineGap),
                (end - padding - widths.reduce(0, +)) / Double(menus.count - 1)))
        // Each one gets what it needs, as long as the ones after it keep room for a word.
        let least = metrics.points(EventLogLook.leastMenu)
        var x = padding
        for (index, menu) in menus.enumerated() {
            let rest = widths[(index + 1)...].reduce(0) { $0 + min($1, least) + menuGap }
            let width = min(widths[index], max(0, end - x - rest))
            menu.frame = NSRect(x: x, y: barGap, width: width, height: height)
            x = menu.frame.maxX + menuGap
        }
        // Then the search, with the count and the rest of the buttons at the end.
        let second = isShort ? barGap : barGap + height + metrics.points(EventLogLook.lineGap)
        more.frame = NSRect(x: moreX, y: second, width: height, height: height)
        searchBox = nil
        if !isShort { placeSearch(y: second, from: padding, to: moreX) }
        barBottom = second + height + barGap
        var y = barBottom + metrics.points(1)
        if !goneText.isHidden {
            goneText.frame = wrapped(goneText, y: y + gap)
            y = goneText.frame.maxY + gap
        }
        rows.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
        emptyText.frame = wrapped(emptyText, y: y + (isShort ? gap / 2 : padding))
        let hint = hintButton.intrinsicContentSize
        hintButton.frame = NSRect(
            x: padding, y: emptyText.frame.maxY + (isShort ? gap / 2 : gap), width: hint.width,
            height: hint.height)
        needsDisplay = true
    }

    private func placeSearch(y: CGFloat, from start: CGFloat, to end: CGFloat) {
        let gap = metrics.points(EventLogLook.gap)
        let height = metrics.points(EventLogLook.controlHeight)
        let inset = metrics.points(EventLogLook.inset)
        let count = countLabel.intrinsicContentSize
        let countWidth = count.width.rounded(.up) + 1
        // The search needs the room more than the count.
        let hasCount = end - start - countWidth - 2 * gap >= metrics.points(160)
        countLabel.isHidden = !hasCount
        countLabel.frame = NSRect(
            x: end - gap - countWidth, y: y + ((height - count.height) / 2).rounded(),
            width: countWidth, height: count.height)
        let boxEnd = (hasCount ? countLabel.frame.minX : end) - gap
        let box = NSRect(x: start, y: y, width: max(0, boxEnd - start), height: height)
        searchBox = box
        let own = min(height, search.intrinsicContentSize.height)
        search.frame = NSRect(
            x: box.minX + inset, y: y + ((height - own) / 2).rounded(),
            width: max(0, box.width - 2 * inset), height: own)
    }

    private func wrapped(_ text: NSTextField, y: CGFloat) -> NSRect {
        let padding = LogColumns(width: bounds.width, metrics: metrics).padding
        let inset = EventLogLook.labelInset
        let width = max(0, min(bounds.width - 2 * padding, metrics.points(620))) + 2 * inset
        text.preferredMaxLayoutWidth = width
        let size = text.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude))
        return NSRect(x: padding - inset, y: y, width: width, height: size.height.rounded(.up))
    }

    // The surface of the bar, the search, and the line under the bar. The search has the accent
    // while the keyboard is in it.
    override package func draw(_ dirtyRect: NSRect) {
        let line = metrics.points(1)
        EventLogLook.bar.nsColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: barBottom).fill()
        EventLogLook.edge.nsColor.setFill()
        NSRect(x: 0, y: barBottom, width: bounds.width, height: line).fill(using: .sourceOver)
        guard let searchBox else { return }
        Look.field.nsColor.setFill()
        searchBox.fill()
        (searching ? Look.accent : Look.controlEdge).nsColor.setStroke()
        let path = NSBezierPath(rect: searchBox.insetBy(dx: line / 2, dy: line / 2))
        path.lineWidth = line
        path.stroke()
    }
}

// A menu of the bar. Each item holds its value, and the one for everything holds none. The items
// go in through NSMenu, not through the add of a title to the button: that add removes an item
// with the same title, and two sessions can have the same name.
@MainActor
package final class LogMenu: NSPopUpButton {
    // What it says in a narrow bar while it leaves nothing out.
    var shortWord: String?
    var isNarrow = false {
        didSet { needsDisplay = true }
    }
    // True for a choice that leaves something out.
    var narrows = false {
        didSet { needsDisplay = true }
    }
    var metrics = CanvasMetrics(interfaceScale: 100) {
        didSet { needsDisplay = true }
    }

    package init() {
        super.init(frame: .zero, pullsDown: false)
        isBordered = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // The choice and a chevron, with no box round them.
    private var words: String {
        let own = titleOfSelectedItem ?? ""
        return isNarrow && !narrows ? shortWord ?? own : own
    }

    private func styled(_ words: String) -> NSAttributedString {
        NSAttributedString(
            string: words,
            attributes: [
                .font: Fonts.look(.name, metrics: metrics),
                .foregroundColor: (narrows ? Look.strong : Look.text).nsColor,
            ])
    }

    // The words that fit, so the chevron stays right behind them.
    private func fitting(_ width: CGFloat) -> NSAttributedString {
        var (left, shown) = (words, styled(words))
        while shown.size().width.rounded(.up) > width, !left.isEmpty {
            left.removeLast()
            shown = styled(left + "…")
        }
        return shown
    }

    private var chevronWidth: CGFloat { metrics.points(EventLogLook.chevronSize + 3).rounded(.up) }

    override package var intrinsicContentSize: NSSize {
        let size = styled(words).size()
        return NSSize(
            width: size.width.rounded(.up) + chevronWidth, height: size.height.rounded(.up))
    }

    override package func draw(_ dirtyRect: NSRect) {
        let words = fitting(max(0, bounds.width - chevronWidth))
        let size = words.size()
        words.draw(at: NSPoint(x: 0, y: ((bounds.height - size.height) / 2).rounded()))
        let chevron = EventLogLook.symbol(
            "chevron.down", size: EventLogLook.chevronSize, colours: [Look.second],
            metrics: metrics)
        guard let chevron else { return }
        chevron.draw(
            in: NSRect(
                x: size.width.rounded(.up) + metrics.points(3),
                y: ((bounds.height - chevron.size.height) / 2).rounded(),
                width: chevron.size.width, height: chevron.size.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func add(_ title: String, _ value: AnyHashable?) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = value
        menu?.addItem(item)
    }

    func empty() { menu?.removeAllItems() }

    package func value<Value: Hashable>() -> Value? {
        (selectedItem?.representedObject as? AnyHashable)?.base as? Value
    }

    package func select(_ value: AnyHashable?) {
        let index = itemArray.firstIndex {
            !$0.isSeparatorItem && $0.representedObject as? AnyHashable == value
        }
        if let index, index != indexOfSelectedItem { selectItem(at: index) }
    }
}

// The search of the bar, which says when it gets the keyboard, as its edge shows that.
@MainActor
package final class LogSearchField: NSSearchField {
    var onFocus: () -> Void = {}

    override package class var cellClass: AnyClass? {
        get { Cell.self }
        set {}
    }

    // Without a bezel AppKit puts the text you type over the whole field, the magnifier included,
    // so this keeps it where the text is.
    private final class Cell: NSSearchFieldCell {
        override func edit(
            withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?,
            event: NSEvent?
        ) {
            super.edit(
                withFrame: searchTextRect(forBounds: rect), in: view, editor: editor,
                delegate: delegate, event: event)
        }

        override func select(
            withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?,
            start: Int, length: Int
        ) {
            super.select(
                withFrame: searchTextRect(forBounds: rect), in: view, editor: editor,
                delegate: delegate, start: start, length: length)
        }
    }

    override package func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus() }
        return took
    }

    func style(_ font: NSFont, _ metrics: CanvasMetrics) {
        self.font = font
        // In single line mode the words hang from a fixed height at every Interface scale.
        usesSingleLineMode = false
        maximumNumberOfLines = 1
        cell?.wraps = false
        cell?.isScrollable = true
        textColor = Look.text.nsColor
        placeholderAttributedString = NSAttributedString(
            string: EventLogPanel.searchWord,
            attributes: [.font: font, .foregroundColor: Look.faint.nsColor])
        (cell as? NSSearchFieldCell)?.searchButtonCell?.image = EventLogLook.symbol(
            "magnifyingglass", size: 11, colours: [Look.second], metrics: metrics)
    }
}

// The body of the Event log panel in a frame: one part of the panel bodies.
@MainActor
package final class EventLogPanels: PanelBodiesPart {
    private let source: @MainActor @Sendable () -> EventLogState
    private let model: EventLogModel
    private let choice: EventLogChoice
    // The shell sets them once it has a window to open things in.
    package var links = EventLogLinks() {
        didSet { body?.links = links }
    }
    // The body while the panel is in a frame.
    private var body: EventLogPanel?

    // The body reads the entries of the log, the names of the rows of the session list (their
    // one place), the state of Live details and the Interface scale. liveOn and metrics read
    // observable values, so the body follows their changes.
    package init(
        model: EventLogModel, sessions: SessionListModel, choice: EventLogChoice = EventLogChoice(),
        liveOn: @escaping @MainActor @Sendable () -> Bool,
        metrics: @escaping @MainActor @Sendable () -> CanvasMetrics
    ) {
        self.model = model
        self.choice = choice
        let known = KnownNames()
        source = {
            EventLogState(
                entries: model.entries, names: LogView.names(sessions.rows, known: &known.names),
                liveOn: liveOn(), asked: model.asked, metrics: metrics())
        }
    }

    package func body(for panel: PanelID) -> NSView? {
        guard panel == .eventLog else { return nil }
        if let body { return body }
        let made = EventLogPanel(
            choice: choice, taken: { [model] in model.tookAsked() }, source: source)
        made.links = links
        body = made
        return made
    }

    package func releaseBody(for panel: PanelID) {
        guard panel == .eventLog else { return }
        body = nil
    }
}

// The safe form of each name of the last rows (LogView.names), so a change of a row that keeps its
// name does not make its safe form again.
@MainActor
private final class KnownNames {
    var names: [String: String] = [:]
}
