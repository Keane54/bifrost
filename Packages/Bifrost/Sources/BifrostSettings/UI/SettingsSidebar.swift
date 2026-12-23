// The left side of the Settings window: the search field, and the list of the pages, with a line
// between their groups. While you search, Down and Up choose a result, Return opens it, and Esc
// clears the field and then closes the window. At the foot is what isn't on its default.
import AppKit
import BifrostLook

@MainActor
final class SettingsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate,
    NSTextFieldDelegate
{
    private enum Line: Equatable {
        // The number only tells the gaps apart.
        case gap(Int)
        case page(SettingsPage)
    }

    private let model: SettingsModel
    let box = SettingsSearchBox()
    var search: NSTextField { box.field }
    let table = NSTableView()
    // Lists what isn't on its default. It isn't there while everything is.
    let changed = SettingsRowButton(.changed)
    private var lines: [Line] = []
    private var warns = false
    // The list changes its selection to follow the page, which isn't a pick.
    private var isFollowing = false
    private var style: PanelStyle?
    // What grows with the Interface scale.
    private lazy var boxHeight = box.heightAnchor.constraint(equalToConstant: 26)
    private lazy var changedHeight = changed.heightAnchor.constraint(equalToConstant: 32)

    init(model: SettingsModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        search.delegate = self
        box.clear.target = self
        box.clear.action = #selector(clearSearch)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("page"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowSizeStyle = .custom
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.floatsGroupRows = false
        table.setAccessibilityLabel("Settings pages")
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        changed.toolTip = SettingsFinder.changesHelp
        changed.target = self
        changed.action = #selector(listChanges)
        // A stack closes the gap when the button isn't there.
        let list = NSStackView(views: [scroll, changed])
        list.orientation = .vertical
        list.spacing = 0
        let root = SettingsSurface(Look.sideBar)
        let strip = SettingsSurface(Look.raised, line: Look.hairline)
        for part in [strip, box, list] {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part)
        }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.topAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: SettingsLook.titleHeight),
            box.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: 10),
            box.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            box.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            list.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 10),
            list.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: list.widthAnchor),
            changed.widthAnchor.constraint(equalTo: list.widthAnchor),
            boxHeight, changedHeight,
        ])
        view = root
    }

    // selected is nil during a search, when no page shows. warns: Live details needs a look.
    func show(
        _ pages: [SettingsPage], selected: SettingsPage?, warns: Bool, query: String,
        changes: Int, listsChanges: Bool, isEnabled: Bool, style: PanelStyle
    ) {
        loadViewIfNeeded()
        isFollowing = true
        defer { isFollowing = false }
        let groups = SettingsPage.groups.map { $0.filter(pages.contains) }.filter { !$0.isEmpty }
        let next = groups.enumerated().flatMap { index, group in
            (index == 0 ? [] : [Line.gap(index)]) + group.map(Line.page)
        }
        let isNewSize = style.metrics != self.style?.metrics
        if next != lines || warns != self.warns || isNewSize {
            lines = next
            self.warns = warns
            self.style = style
            if isNewSize {
                let font = Fonts.look(.name, metrics: style.metrics)
                box.set(font: font)
                changed.font = font
                boxHeight.constant = style.points(26)
                changedHeight.constant = style.points(32)
            }
            table.reloadData()
        }
        if let row = selected.flatMap({ lines.firstIndex(of: .page($0)) }) {
            if table.selectedRow != row {
                table.selectRowIndexes([row], byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        } else {
            table.deselectAll(nil)
        }
        if search.stringValue != query, search.currentEditor()?.string != query {
            search.stringValue = query
        }
        box.clear.isHidden = query.isEmpty
        changed.isHidden = changes == 0
        changed.title = SettingsFinder.changesText(changes)
        changed.state = listsChanges ? .on : .off
        changed.isEnabled = isEnabled
        search.isEnabled = isEnabled
        box.clear.isEnabled = isEnabled
        box.alphaValue = isEnabled ? 1 : SettingsLook.off
        table.isEnabled = isEnabled
    }

    func focusSearch() {
        guard let window = view.window, search.currentEditor() == nil else { return }
        window.makeFirstResponder(search)
    }

    // The state follows the model, as a second click changes nothing.
    @objc private func listChanges() {
        model.navigator.listChanges()
        changed.state = .on
    }

    // MARK: - The search field

    func controlTextDidChange(_ notification: Notification) { searched() }

    func controlTextDidEndEditing(_ notification: Notification) { box.editEnded() }

    private func searched() { model.navigator.search(search.stringValue) }

    // The field gets the keyboard, so you can type the next word.
    @objc private func clearSearch() {
        model.navigator.search("")
        focusSearch()
    }

    func control(
        _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
    ) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !textView.hasMarkedText(), model.navigator.results != nil else { return false }
            model.navigator.moveChoice(by: selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
        case #selector(NSResponder.insertNewline(_:)):
            guard !textView.hasMarkedText() else { return false }
            openChoice()
        case #selector(NSResponder.cancelOperation(_:)):
            switch SettingsSearch.escape(
                value: search.stringValue, composing: textView.hasMarkedText())
            {
            case .ignore: return false
            case .clear: model.navigator.search("")
            case .close: view.window?.performClose(nil)
            }
        default: return false
        }
        return true
    }

    // Go to the chosen result, which is the best one until somebody moves.
    func openChoice() {
        guard let results = model.navigator.results,
            let chosen = model.navigator.chosen(in: results)
        else { return }
        model.follow(chosen)
    }

    // MARK: - The pages

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let isGap = if case .gap = lines[row] { true } else { false }
        let units = isGap ? SettingsLook.sidebarGap : SettingsLook.sidebarRow
        return style?.points(units) ?? CGFloat(units)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let isGap = if case .gap = lines[row] { true } else { false }
        return SettingsSidebarRow(isGap: isGap)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .page = lines[row] { true } else { false }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isFollowing, lines.indices.contains(table.selectedRow),
            case .page(let page) = lines[table.selectedRow]
        else { return }
        model.navigator.pick(page)
    }

    func tableView(
        _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? {
        guard case .page(let page) = lines[row] else { return nil }
        let cell = NSTableCellView()
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        let needsLook = page == .sessions && warns
        text.stringValue = page.title
        if let style { text.font = Fonts.look(.name, metrics: style.metrics) }
        cell.setAccessibilityLabel(needsLook ? "\(page.title), needs a look" : page.title)
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
        image.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(image)
        cell.imageView = image
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 18),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 10),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -28),
        ])
        if needsLook { addSign(to: cell) }
        return cell
    }

    private func addSign(to cell: NSView) {
        let sign = NSImageView()
        sign.image = NSImage(
            systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)
        sign.contentTintColor = Look.needsYou.nsColor
        sign.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(sign)
        NSLayoutConstraint.activate([
            sign.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            sign.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
        ])
    }
}
