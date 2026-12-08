// The title bar of a frame: the tabs of a stack, or else one title, then the badges of the active
// panel (TitleBadgeView), its actions (TitleActionButton), the lock glyph of a locked frame, the
// Panel menu button, Minimise and Close. The badges sit right after the title or the tabs, and the
// actions right before the lock. The title bar is 28 units high, on the title colour. Its parts are
// a row (a stack view) with a space of 4 at the left, 12 at the right and 4 between the parts.
// The sizes are in layout units, so they scale with the Interface scale setting. While the chat of
// the active panel listens, the mic and the level bar (DictationMeter) come first.
//
// A title can have a suffix after it, in the dim text colour: the name of the tab set of an
// Overview in brackets (OverviewTitle). The suffix is in the tab and in the title of the frame.
//
// A press on the title bar starts a move of the frame. A press on a tab of a stack can tear the tab
// out. A click on a tab activates it. The title bar gets the press and the drag of a tab: the tab
// views take no pointer input. So the drag goes on when a tear-out changes the tabs.
import AppKit
import BifrostDictation
import BifrostLayout
import BifrostLook

final class TitleBarView: NSView {
    // The sizes in layout units. The height of the title bar, the space before the first part
    // and after the last part of the row, and the space between two parts.
    static let height = Geometry.titleHeight
    static let leadingSpace = 4.0, trailingSpace = 12.0, spacing = 4.0
    // The side of a button, of the lock glyph and of the image of the Panel menu button.
    static let buttonSize = 24.0, lockSize = 12.0, iconSize = 16.0
    // The space between the edge of a tab (or of the title) and its text.
    static let textInset = 8.0
    // The size of the title text and of the glyphs of the buttons, and the height of a line.
    static let textSize = 12.0, glyphSize = 16.0, lineHeight = 16.0
    // The height of the line under the active tab.
    static let underline = 2.0

    // The panels, the titles, the suffixes, the badges and the actions of the active panel and
    // the lock that the title bar shows.
    private struct Content: Equatable {
        var panels: [PanelID]
        var active: PanelID
        var titles: [String]
        var suffixes: [String?]
        var badges: [String]
        var actions: [ActionLabel]
        var locked: Bool
    }

    weak var frameView: FrameView?
    // The row of the parts, from the left: the meter, the title or the tabs, the badges and the
    // space after them, the actions, the lock glyph and the three buttons. A hidden part takes no
    // space. With no badge the title or the tabs take the room the other parts leave. While
    // badges show, the space after them takes whatever room is left over, so they sit right after
    // the title or the last tab, and on a narrow frame the title or the tabs give way first.
    private let row = NSStackView()
    // The tab group of a stack. It is hidden for a frame with one panel.
    let tabStrip = TabStripView()
    var tabViews: [TabView] { tabStrip.tabs }
    // The title of a frame with one panel. It is hidden for a stack.
    private let title = TitleTextView()
    // The badges of the active panel, and the space after them. Both are hidden with no badge.
    private let badgeRow = NSStackView()
    private let badgeSpace = NSView()
    // A button for each action of the active panel, in order. One the bar hasn't room for whole
    // is hidden, as then it's in the Panel menu (actionsInMenu).
    private(set) var actionButtons: [TitleActionButton] = []
    let lockView = NSImageView()
    // The Panel menu opens at the press of its button.
    let menuButton: TitleButton = {
        let button = TitleButton(label: "Panel menu")
        button.actsOnPress = true
        return button
    }()
    let minimiseButton = TitleButton(label: "Minimise")
    let closeButton = TitleButton(label: "Close")
    // The mic and the level bar of a chat that listens.
    let meter = DictationMeter()

    private var metrics = CanvasMetrics(interfaceScale: 100)
    private var transparency = 15
    // The fixed sizes of the lock glyph and the buttons.
    private var sizes: [ScaledLength] = []
    // The content that shows, or nil before the first update.
    private var shown: Content?
    // The tab of the press that runs.
    private var pressedTab: TabView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = ThemeTokens.title.cgColor
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.detachesHiddenViews = true
        // A title bar that is too small for its parts cuts them off at the edge.
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        row.setClippingResistancePriority(.defaultLow, for: .vertical)
        row.frame = bounds
        row.autoresizingMask = [.width, .height]
        addSubview(row)
        tabStrip.isHidden = true
        badgeRow.orientation = .horizontal
        badgeRow.alignment = .centerY
        badgeRow.isHidden = true
        // A badge that gives way on a narrow frame is hidden, and takes no room.
        badgeRow.detachesHiddenViews = true
        badgeRow.setHuggingPriority(.defaultHigh, for: .horizontal)
        // The space takes the room the title or the tabs leave, as it costs nothing to stretch.
        // It never goes below zero, so on a narrow frame the title or the tabs give way and the
        // badges stay clear of the lock and the buttons.
        badgeSpace.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        badgeSpace.isHidden = true
        lockView.image = Icons.image(.lockGlyph)
        lockView.imageScaling = .scaleProportionallyUpOrDown
        lockView.contentTintColor = ThemeTokens.textDim.nsColor
        lockView.setAccessibilityLabel("Locked")
        lockView.setAccessibilityRole(.image)
        lockView.isHidden = true
        let parts: [NSView] = [meter, title, tabStrip, badgeRow, badgeSpace, lockView]
        for view in parts + buttons {
            row.addArrangedSubview(view)
        }
        // The title and the tabs fill the height, so the line under a tab is at the bottom.
        for view in [title, tabStrip] as [NSView] {
            view.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true
        }
        sizes =
            lockView.scaledSize(width: Self.lockSize, height: Self.lockSize)
            + buttons.flatMap { $0.scaledSize(width: Self.buttonSize, height: Self.buttonSize) }
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var buttons: [TitleButton] { [menuButton, minimiseButton, closeButton] }

    // The title of a frame with one panel, or nil for a stack.
    var titleLabel: NSTextField? { title.isHidden ? nil : title.label }

    // Every badge of the active panel, in order, and the ones that show: a narrow frame hides
    // the later ones (fitParts).
    private var allBadges: [TitleBadgeView] {
        badgeRow.arrangedSubviews.compactMap { $0 as? TitleBadgeView }
    }
    var badgeViews: [TitleBadgeView] { allBadges.filter { !$0.isHidden } }

    // The buttons of the actions that show in the bar.
    var shownActions: [TitleActionButton] { actionButtons.filter { !$0.isHidden } }

    // The actions of the active panel that the bar hasn't room for, in order, so the Panel menu
    // has them instead. They're always the first ones, as the first action gives way first.
    var actionsInMenu: [ActionLabel] {
        zip(shown?.actions ?? [], actionButtons).filter { $0.1.isHidden }.map { $0.0 }
    }

    // Show the panels of the frame. A stack shows one tab for each panel. A frame with one panel
    // shows its title. A panel with a suffix shows the suffix after its title, and the badges and
    // the actions of the active panel show after the title or the tabs. The same panels, titles,
    // suffixes, badges, actions and lock change nothing.
    func update(
        panels: [PanelID], active: PanelID, titles: [PanelID: String],
        suffixes: [PanelID: String] = [:], badges: [PanelID: [String]] = [:],
        actions: [PanelID: [ActionLabel]] = [:], locked: Bool
    ) {
        let content = Content(
            panels: panels, active: active, titles: panels.map { titles[$0] ?? $0.text },
            suffixes: panels.map { suffixes[$0] }, badges: badges[active] ?? [],
            actions: actions[active] ?? [], locked: locked)
        let badgesChanged = content.badges != shown?.badges
        guard content != shown else { return }
        shown = content
        if panels.count > 1 {
            let old = tabViews
            let style = tabStyle
            let tabs = panels.indices.map { index in
                let panel = panels[index]
                let tab = old.first { $0.panel == panel } ?? TabView(panel: panel, bar: self)
                tab.apply(style)
                tab.show(
                    title: content.titles[index], suffix: content.suffixes[index],
                    active: panel == active)
                return tab
            }
            tabStrip.show(tabs)
            // A new title gives its tab a new width. The row takes the new widths only after an
            // update of its constraints.
            tabStrip.tabsChanged()
            tabStrip.isHidden = false
            title.isHidden = true
        } else {
            tabStrip.show([])
            tabStrip.isHidden = true
            title.isHidden = false
            title.show(title: titles[active] ?? active.text, suffix: suffixes[active])
        }
        if badgesChanged { showBadges(content.badges) }
        showActions(content.actions)
        lockView.isHidden = !locked
        fitParts()
    }

    // Swap the badges for these, or hide them and their space for none.
    private func showBadges(_ texts: [String]) {
        for view in badgeRow.arrangedSubviews {
            badgeRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for text in texts {
            let badge = TitleBadgeView(text: text)
            badge.apply(metrics: metrics)
            badgeRow.addArrangedSubview(badge)
        }
        badgeRow.isHidden = texts.isEmpty
        badgeSpace.isHidden = texts.isEmpty
    }

    // Swap the action buttons for one for each of these, in order. A button whose action is still
    // there keeps its place in the row and only takes the new label, and the row changes only
    // when the actions themselves do. A new button is hidden until fitParts finds it room.
    private func showActions(_ labels: [ActionLabel]) {
        let old = actionButtons
        guard labels.map(\.key) != old.map(\.key) else {
            for (button, label) in zip(old, labels) { button.show(label) }
            return
        }
        var spare = old
        let buttons = labels.map { label in
            let kept = spare.firstIndex { $0.key == label.key }.map { spare.remove(at: $0) }
            let button = kept ?? makeActionButton()
            button.show(label)
            return button
        }
        for button in old { row.removeArrangedSubview(button) }
        for button in spare { button.removeFromSuperview() }
        var index = row.arrangedSubviews.firstIndex(of: lockView) ?? row.arrangedSubviews.count
        for button in buttons {
            row.insertArrangedSubview(button, at: index)
            index += 1
        }
        actionButtons = buttons
    }

    private func makeActionButton() -> TitleActionButton {
        let button = TitleActionButton()
        button.isHidden = true
        button.apply(metrics: metrics)
        button.target = self
        button.action = #selector(actionPressed(_:))
        return button
    }

    // Fit the badges and the actions into the bar, with the title or the tabs given none, so the
    // title gives way first. Then the badges give way from the end, the Dev or Sample data badge
    // before the tier, though the first always shows, so the lock and the buttons stay inside the
    // frame. The actions show only while they fit whole beside the badges that show, and they
    // give way from the first, so Update goes into the Panel menu before Refresh does, and an
    // action never takes room from the badges.
    private func fitParts() {
        let badges = allBadges
        var count = badges.count
        while count > 1 && neededWidth(badges: count, actions: 0) > bounds.width { count -= 1 }
        for (index, badge) in badges.enumerated() where badge.isHidden != (index >= count) {
            badge.isHidden = index >= count
        }
        let buttons = actionButtons
        var inBar = buttons.count
        while inBar > 0 && neededWidth(badges: count, actions: inBar) > bounds.width { inBar -= 1 }
        for (index, button) in buttons.enumerated() {
            let hidden = index < buttons.count - inBar
            if button.isHidden != hidden { button.isHidden = hidden }
        }
    }

    // The width the row needs with the first count badges and the last count actions: the
    // insets, each other part that shows at its own width, the title or the tabs at none, and a
    // gap between each two.
    private func neededWidth(badges count: Int, actions: Int) -> CGFloat {
        var widths: [CGFloat] = [0]
        if !meter.isHidden { widths.append(points(DictationMeter.width)) }
        if count > 0 {
            let badges = allBadges.prefix(count).map(\.intrinsicContentSize.width)
            let gaps = CGFloat(count - 1) * points(Self.spacing)
            widths += [badges.reduce(0, +) + gaps, 0]
        }
        widths += actionButtons.suffix(actions).map(\.intrinsicContentSize.width)
        if !lockView.isHidden { widths.append(points(Self.lockSize)) }
        widths += buttons.map { _ in points(Self.buttonSize) }
        return points(Self.leadingSpace + Self.trailingSpace) + widths.reduce(0, +)
            + CGFloat(widths.count - 1) * points(Self.spacing)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitParts()
    }

    // The scale and the panel transparency (the hover colour of the buttons).
    func apply(metrics: CanvasMetrics, transparency: Int) {
        self.metrics = metrics
        self.transparency = transparency
        restyle()
    }

    // Show the meter with the level, or hide it for nil.
    func showMeter(_ level: Double?) {
        let hidden = level == nil
        if let level { meter.show(level: level) }
        guard meter.isHidden != hidden else { return }
        meter.isHidden = hidden
        fitParts()
    }

    // The parts that show, for accessibility: the tab group or the title, the badges, the actions,
    // the lock glyph, then the three buttons.
    var accessibilityParts: [NSView] {
        var parts: [NSView] = meter.isHidden ? [] : [meter.bar]
        parts.append(titleLabel ?? tabStrip)
        parts += badgeViews as [NSView]
        parts += shownActions as [NSView]
        if !lockView.isHidden { parts.append(lockView) }
        return parts + buttons
    }

    // MARK: - The look

    private func points(_ value: Double) -> CGFloat { metrics.points(value) }

    private var tabStyle: TabView.Style {
        TabView.Style(
            font: Fonts.ui(points(Self.textSize), weight: .regular),
            textInset: points(Self.textInset), lineHeight: points(Self.lineHeight),
            underline: points(Self.underline), height: points(Self.height))
    }

    // The sizes and the fonts of the scale, and the hover colour of the buttons.
    private func restyle() {
        row.spacing = points(Self.spacing)
        badgeRow.spacing = points(Self.spacing)
        for badge in allBadges { badge.apply(metrics: metrics) }
        for button in actionButtons { button.apply(metrics: metrics) }
        row.edgeInsets = NSEdgeInsets(
            top: 0, left: points(Self.leadingSpace), bottom: 0, right: points(Self.trailingSpace))
        sizes.apply(metrics)
        meter.apply(metrics: metrics)
        let style = tabStyle
        title.apply(font: style.font, textInset: style.textInset, lineHeight: style.lineHeight)
        for tab in tabViews { tab.apply(style) }
        tabStrip.tabsChanged()
        let glyphFont = Fonts.ui(points(Self.glyphSize), weight: .regular)
        menuButton.showImage(Icons.image(.ellipsisVertical), size: points(Self.iconSize))
        minimiseButton.showGlyph("\u{2212}", font: glyphFont)
        closeButton.showGlyph("\u{00D7}", font: glyphFont)
        for button in buttons { button.transparency = transparency }
        fitParts()
    }

    // MARK: - Input

    // A button gets its press. Each other point of the title bar is the title bar.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let p = convert(point, from: superview)
        guard bounds.contains(p) else { return nil }
        return button(at: p) ?? self
    }

    // The button at a point in the coordinates of the title bar: an action or one of the three.
    func button(at p: CGPoint) -> NSButton? {
        let all: [NSButton] = actionButtons + [menuButton, minimiseButton, closeButton]
        return all.first {
            !$0.isHiddenOrHasHiddenAncestor && convert($0.bounds, from: $0).contains(p)
        }
    }

    // The tab at a point in the coordinates of the title bar.
    func tab(at p: CGPoint) -> TabView? {
        guard !tabStrip.isHidden else { return nil }
        return tabViews.first { convert($0.bounds, from: $0).contains(p) }
    }

    // A press on a tab of a stack can start a tear-out. Each other press starts a move.
    override func mouseDown(with event: NSEvent) {
        guard let frameView, let canvas = frameView.canvas else { return }
        canvas.focus(frameView.id)
        let tab = tab(at: convert(event.locationInWindow, from: nil))
        pressedTab = tab
        tab?.pressed = true
        _ = canvas.beginDrag(frameView.id, mode: tab.map { .tab($0.panel) } ?? .move, event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        frameView?.canvas?.dragged(event)
    }

    // A release ends the drag. A click on a tab that did not tear out activates the tab.
    override func mouseUp(with event: NSEvent) {
        let tab = pressedTab
        pressedTab = nil
        tab?.pressed = false
        guard let frameView, let canvas = frameView.canvas else { return }
        canvas.released(event)
        guard let tab,
            canvas.model.layout.frame(of: tab.panel)?.id == frameView.id,
            self.tab(at: convert(event.locationInWindow, from: nil))?.panel == tab.panel
        else { return }
        canvas.model.apply(.activate(tab.panel))
    }

    func activate(_ panel: PanelID) {
        frameView?.canvas?.model.apply(.activate(panel))
    }

    // A click on an action runs the action with its key as the panel gives it now.
    @objc private func actionPressed(_ sender: TitleActionButton) {
        guard let frameView else { return }
        frameView.canvas?.performAction(of: frameView.id, key: sender.key)
    }

    // The title bar is not an element of its own. Its parts are children of the frame.
    override func isAccessibilityElement() -> Bool { false }
}

// The title of a frame with one panel: one line of text, in the middle of the height, with the
// text inset at each side. The text truncates at its end. The title has the text colour, and its
// suffix the dim text colour. Its natural width is its text and the insets, so badges can sit
// right after it, but it takes all the room it's given and gives way first when there isn't
// enough. It clips the text to the bar's height, as a module names its own panels, and combining
// marks in a title could otherwise hang down into the panel.
final class TitleTextView: NSView {
    let label = NSTextField(labelWithString: "")
    private var textInset: CGFloat = 8
    private var lineHeight: CGFloat = 16
    private var title = ""
    private var suffix: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.usesSingleLineMode = true
        label.textColor = ThemeTokens.text.nsColor
        label.setAccessibilityRole(.staticText)
        addSubview(label)
        // The title stretches before any other part when there's room, and gives way first when
        // there isn't.
        setContentHuggingPriority(.init(2), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    func apply(font: NSFont, textInset: CGFloat, lineHeight: CGFloat) {
        if label.font != font {
            label.font = font
            showText()
        }
        self.textInset = textInset
        self.lineHeight = lineHeight
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func show(title: String, suffix: String?) {
        guard title != self.title || suffix != self.suffix else { return }
        self.title = title
        self.suffix = suffix
        showText()
        invalidateIntrinsicContentSize()
    }

    // The width of the text and its insets.
    override var intrinsicContentSize: NSSize {
        let font = label.font ?? Fonts.ui(12, weight: .regular)
        let text = (TitleText.joined(title, suffix) as NSString).size(withAttributes: [.font: font])
        return NSSize(
            width: text.width.rounded(.up) + textInset * 2, height: NSView.noIntrinsicMetric)
    }

    private func showText() {
        guard let suffix, let font = label.font else {
            label.stringValue = title
            return
        }
        label.attributedStringValue = TitleText.attributed(
            title, colour: ThemeTokens.text, suffix: suffix, font: font)
    }

    // The text starts at the inset. A text field draws its text inside its alignment rect.
    override func layout() {
        super.layout()
        label.frame = label.frame(
            forAlignmentRect: CGRect(
                x: textInset, y: (bounds.height - lineHeight) / 2,
                width: max(0, bounds.width - textInset * 2), height: lineHeight))
    }
}

// The tab group of a stack (role="tablist"): a tab group of radio buttons. The tabs are a row at
// the left. Each tab is as wide as its text and its insets while the tabs fit. When they do not
// fit, each tab gets less, in proportion to its width. The natural width of the strip is the
// width of its tabs, so badges can sit right after the last one.
final class TabStripView: NSView {
    private(set) var tabs: [TabView] = []
    private let tabRow = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        tabRow.orientation = .horizontal
        tabRow.alignment = .centerY
        tabRow.distribution = .fillProportionally
        tabRow.spacing = 0
        tabRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabRow)
        NSLayoutConstraint.activate([
            tabRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            tabRow.topAnchor.constraint(equalTo: topAnchor),
            tabRow.bottomAnchor.constraint(equalTo: bottomAnchor),
            tabRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
        // The strip stretches before any other part when there's room, and gives way first when
        // there isn't.
        setContentHuggingPriority(.init(2), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // Show the tabs in this order. A tab that is not in the list leaves the strip.
    func show(_ next: [TabView]) {
        guard next != tabs else { return }
        for tab in tabs where !next.contains(tab) {
            tabRow.removeArrangedSubview(tab)
            tab.removeFromSuperview()
        }
        // A new tab goes in at its place. A new order of the tabs that stay makes the row again.
        let staying = tabRow.arrangedSubviews
        if next.filter(staying.contains) == staying {
            for (index, tab) in next.enumerated() where !staying.contains(tab) {
                tabRow.insertArrangedSubview(tab, at: index)
            }
        } else {
            for view in staying {
                tabRow.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            for tab in next { tabRow.addArrangedSubview(tab) }
        }
        tabs = next
        tabsChanged()
    }

    // The width of a tab changed. The proportions of the row follow the new widths only after an
    // update of its constraints.
    func tabsChanged() {
        tabRow.needsUpdateConstraints = true
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let width = tabs.reduce(0) { $0 + $1.intrinsicContentSize.width }
        return NSSize(width: width, height: NSView.noIntrinsicMetric)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
    override func accessibilityChildren() -> [Any]? { tabs }
    override func accessibilityTabs() -> [Any]? { tabs }
    override func accessibilityValue() -> Any? { tabs.first(where: \.isActive) }
}

// One tab of a stack: the title in the UI font at 12, truncated, with the text inset at each
// side. The active tab has the strong text colour and a 2 unit line of that colour under it. The
// other tabs have the dim text colour, and the text colour under the pointer. A press gives the
// cyan tint. The label sits in a view that clips to the tab, as a module names its own panels and
// combining marks in a title could otherwise paint into the panel, while the tab itself doesn't
// clip, so its focus ring still draws round the outside.
final class TabView: NSView {
    // The font and the sizes of the scale, in points.
    struct Style: Equatable {
        var font: NSFont
        var textInset: CGFloat
        var lineHeight: CGFloat
        var underline: CGFloat
        var height: CGFloat
    }

    let panel: PanelID
    private(set) var title = ""
    // The dim text after the title, or nil.
    private(set) var suffix: String?
    private(set) var isActive = false
    private weak var bar: TitleBarView?
    private let label = NSTextField(labelWithString: "")
    private let textClip = TabTextClip()
    private let line = NSView()
    private var style = Style(
        font: .systemFont(ofSize: 12), textInset: 8, lineHeight: 16, underline: 2, height: 28)
    private var hovered = false {
        didSet { applyTextColour() }
    }
    var pressed = false {
        didSet { needsDisplay = true }
    }

    init(panel: PanelID, bar: TitleBarView) {
        self.panel = panel
        self.bar = bar
        super.init(frame: .zero)
        wantsLayer = true
        focusRingType = .exterior
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.usesSingleLineMode = true
        label.setAccessibilityElement(false)
        textClip.addSubview(label)
        addSubview(textClip)
        line.wantsLayer = true
        addSubview(line)
        // A tab is never wider than its text and its insets, and it gets narrower when the tabs
        // do not fit.
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        addHoverArea(.activeInKeyWindow)
        applyTextColour()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(title: String, suffix: String? = nil, active: Bool) {
        if title != self.title || suffix != self.suffix {
            self.title = title
            self.suffix = suffix
            applyTextColour()
            invalidateIntrinsicContentSize()
        }
        if active != isActive {
            isActive = active
            applyTextColour()
            needsDisplay = true
        }
    }

    func apply(_ style: Style) {
        guard style != self.style else { return }
        self.style = style
        if label.font != style.font {
            label.font = style.font
            applyTextColour()
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    // The whole text of the tab: the title, then the suffix after a space.
    private var text: String { TitleText.joined(title, suffix) }

    // The width of the text and its insets, and the height of the title bar.
    override var intrinsicContentSize: NSSize {
        let text = (text as NSString).size(withAttributes: [.font: style.font]).width
        return NSSize(width: text.rounded(.up) + style.textInset * 2, height: style.height)
    }

    // The text is in the middle of the height above the line. A text field draws its text inside
    // its alignment rect.
    override func layout() {
        super.layout()
        let above = max(0, bounds.height - style.underline)
        textClip.frame = bounds
        label.frame = label.frame(
            forAlignmentRect: CGRect(
                x: style.textInset, y: (above - style.lineHeight) / 2,
                width: max(0, bounds.width - style.textInset * 2), height: style.lineHeight))
        line.frame = CGRect(
            x: 0, y: bounds.height - style.underline, width: bounds.width,
            height: style.underline)
    }

    // The title has the colour of the state of the tab, and the suffix the dim text colour.
    private func applyTextColour() {
        let colour =
            isActive ? ThemeTokens.textStrong : hovered ? ThemeTokens.text : ThemeTokens.textDim
        label.textColor = colour.nsColor
        guard let suffix, let font = label.font else {
            label.stringValue = title
            return
        }
        label.attributedStringValue = TitleText.attributed(
            title, colour: colour, suffix: suffix, font: font)
    }

    // The fills of the state: the cyan tint during a press, and the line under the active tab.
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = pressed ? TitleButton.pressColour : nil
        line.layer?.backgroundColor = isActive ? ThemeTokens.textStrong.cgColor : nil
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
    }
    // MARK: - The keyboard

    // A tab gets the keyboard focus as a button does: with Full Keyboard Access on. Space and
    // Return activate it.
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool {
        NSApp.isFullKeyboardAccessEnabled && !isHiddenOrHasHiddenAncestor
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }

    override func keyDown(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == " " || event.keyCode == Self.returnKey,
            let bar
        else {
            super.keyDown(with: event)
            return
        }
        bar.activate(panel)
    }

    // The key code of the Return key.
    private static let returnKey: UInt16 = 36

    // MARK: - Accessibility: a radio button of the tab group

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { text }
    override func accessibilityValue() -> Any? { isActive ? 1 : 0 }
    override func isAccessibilitySelected() -> Bool { isActive }
    override func accessibilityChildren() -> [Any]? { [] }

    override func accessibilityPerformPress() -> Bool {
        guard let bar else { return false }
        bar.activate(panel)
        return true
    }
}

// The view a tab's label sits in, the size of the tab, which clips the label's text to it. It's
// flipped like the tab, so the label keeps the frame the tab works out for it.
private final class TabTextClip: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

// The text of a title with its suffix: the title in its colour, a space, then the suffix in the
// dim text colour. The text truncates at its end, as a plain title does.
@MainActor
enum TitleText {
    static func joined(_ title: String, _ suffix: String?) -> String {
        suffix.map { "\(title) \($0)" } ?? title
    }

    static func attributed(
        _ title: String, colour: TokenColour, suffix: String, font: NSFont
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: font, .foregroundColor: colour.nsColor, .paragraphStyle: paragraph,
            ])
        text.append(
            NSAttributedString(
                string: " \(suffix)",
                attributes: [
                    .font: font, .foregroundColor: ThemeTokens.textDim.nsColor,
                    .paragraphStyle: paragraph,
                ]))
        return text
    }
}

// A badge after the title of the active panel, for example "Dev" on a module that's in
// development: small text in the text colour on the hover fill, with rounded corners. The sizes
// are in layout units. The badge draws its own text rather than holding a text field, as a text
// field put "Dev" a few points away from where its font's metrics say the baseline goes, low at
// the default scale. VoiceOver reads the badge as static text after the title.
final class TitleBadgeView: NSView {
    // The text size, the height of the line, the corner radius, and the space between the edge
    // and the line at the sides and at the top and bottom.
    static let textSize = 10.0, lineHeight = 14.0, cornerRadius = 3.0
    static let sideInset = 5.0, endInset = 1.0

    let text: String
    private(set) var font = Fonts.ui(10, weight: .regular)
    private var metrics = CanvasMetrics(interfaceScale: 100)

    init(text: String) {
        self.text = text
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = ThemeTokens.hover.cgColor
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        apply(metrics: metrics)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func apply(metrics: CanvasMetrics) {
        self.metrics = metrics
        font = Fonts.ui(metrics.points(Self.textSize), weight: .regular)
        layer?.cornerRadius = metrics.points(Self.cornerRadius)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    // The font and the colour of the text.
    var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: ThemeTokens.text.nsColor]
    }

    // The width of the text and the height of a line, with the insets around them.
    override var intrinsicContentSize: NSSize {
        let width = (text as NSString).size(withAttributes: attributes).width
        return NSSize(
            width: width.rounded(.up) + metrics.points(Self.sideInset) * 2,
            height: metrics.points(Self.lineHeight) + metrics.points(Self.endInset) * 2)
    }

    // Where the text starts: the side inset from the left, and the top of its line placed so the
    // capitals are in the middle of the height (textTop).
    var textOrigin: CGPoint {
        CGPoint(x: metrics.points(Self.sideInset), y: Self.textTop(in: self, font: font))
    }

    // The top of a line of text in the view, placed so the capitals, from the baseline up to the
    // cap height, are in the middle of its height. Drawing puts the baseline one ascender below
    // this point, and the top goes to a whole pixel so the text stays sharp. The action uses it
    // too, so its text sits on the same line as the badges'.
    static func textTop(in view: NSView, font: NSFont) -> CGFloat {
        let baseline = view.bounds.midY + font.capHeight / 2
        let pixels = view.window?.backingScaleFactor ?? 1
        return ((baseline - font.ascender) * pixels).rounded() / pixels
    }

    override func draw(_ dirtyRect: NSRect) {
        (text as NSString).draw(at: textOrigin, withAttributes: attributes)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { text }
}

// What the title bar shows of a panel's action: its key, its label and whether it's strong. The
// closure that runs it stays with the panel bodies, as closures can't be compared, so a click asks
// them for the action with the key again (CanvasView.performAction).
struct ActionLabel: Equatable {
    var key: String
    var text: String
    var strong: Bool

    init(_ action: TitleAction) {
        key = action.key
        text = action.label
        strong = action.strong
    }
}

// The action of the active panel in the title bar, for example Refresh on a module panel: text at
// the badge's size inside a thin edge with rounded corners, so it reads as a button rather than
// another badge. It has the text colour and an edge of white at 18 %, or while it's strong the
// strong text colour and an edge at 35 %, as the approved mockup has them. The pointer gives it
// the hover fill and a press the cyan tint. It draws its own text with the capitals in the middle
// of its height, as a badge does, so the two sit on the same line. The sizes are in layout units.
final class TitleActionButton: NSButton {
    // The text size, the height of the line, the corner radius, the width of the edge and the
    // space between the edge and the text at each side.
    static let textSize = 10.0, lineHeight = 14.0, cornerRadius = 3.0
    static let edgeWidth = 1.0, sideInset = 5.0
    // The colour of the edge, and of a strong action's edge.
    static let edge = TokenColour.rgb(255, 255, 255, alpha: 0.18)
    static let strongEdge = TokenColour.rgb(255, 255, 255, alpha: 0.35)

    // The key of the action the button runs.
    private(set) var key = ""
    private(set) var text = ""
    private(set) var strong = false
    private(set) var textFont = Fonts.ui(10, weight: .regular)
    private var metrics = CanvasMetrics(interfaceScale: 100)
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        wantsLayer = true
        // The button shows a press with its own drawing, not with the look of the cell.
        (cell as? NSButtonCell)?.highlightsBy = []
        setAccessibilityRole(.button)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        addHoverArea(.activeInKeyWindow)
        apply(metrics: metrics)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(_ label: ActionLabel) {
        key = label.key
        guard label.text != text || label.strong != strong else { return }
        text = label.text
        strong = label.strong
        setAccessibilityLabel(text)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func apply(metrics: CanvasMetrics) {
        self.metrics = metrics
        textFont = Fonts.ui(metrics.points(Self.textSize), weight: .regular)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    var textColour: TokenColour { strong ? ThemeTokens.textStrong : ThemeTokens.text }
    var edgeColour: TokenColour { strong ? Self.strongEdge : Self.edge }
    var radius: CGFloat { metrics.points(Self.cornerRadius) }

    private var attributes: [NSAttributedString.Key: Any] {
        [.font: textFont, .foregroundColor: textColour.nsColor]
    }

    // The space from the outside of the edge to the text, at each side.
    private var inset: CGFloat { metrics.points(Self.edgeWidth + Self.sideInset) }

    // The width of the text and the height of a line, with the insets and the edge around them.
    override var intrinsicContentSize: NSSize {
        let width = (text as NSString).size(withAttributes: attributes).width
        return NSSize(
            width: width.rounded(.up) + inset * 2,
            height: metrics.points(Self.lineHeight + Self.edgeWidth * 2))
    }

    // Where the text starts: inside the edge and the side inset, with the capitals in the middle
    // of the height.
    var textOrigin: CGPoint {
        CGPoint(x: inset, y: TitleBadgeView.textTop(in: self, font: textFont))
    }

    // The button draws itself, so the cell draws nothing.
    override var wantsUpdateLayer: Bool { false }

    // The fill of the state, the edge inside the bounds, then the text.
    override func draw(_ dirtyRect: NSRect) {
        let edge = metrics.points(Self.edgeWidth)
        let shape = NSBezierPath(
            roundedRect: bounds.insetBy(dx: edge / 2, dy: edge / 2),
            xRadius: max(0, radius - edge / 2), yRadius: max(0, radius - edge / 2))
        if isHighlighted {
            NSColor(cgColor: TitleButton.pressColour)?.setFill()
            shape.fill()
        } else if hovered {
            ThemeTokens.hover.nsColor.setFill()
            shape.fill()
        }
        edgeColour.nsColor.setStroke()
        shape.lineWidth = edge
        shape.stroke()
        (text as NSString).draw(at: textOrigin, withAttributes: attributes)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
    }
}
