// What's round the pages of the Settings window: the strip with the title across its top, the line
// that says where the keyboard is, Back, the search field, and the rows of the sidebar.
import AppKit
import BifrostLook

// A plain surface with a line at one of its edges.
class SettingsSurface: NSView {
    private let colour: TokenColour
    private let line: TokenColour?

    // line: the colour of a line at the bottom.
    init(_ colour: TokenColour, line: TokenColour? = nil) {
        self.colour = colour
        self.line = line
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        colour.nsColor.setFill()
        bounds.fill()
        guard let line else { return }
        line.nsColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

// The strip across the top, which moves the window. macOS takes the drags in its upper part, and
// the lower few points are ours.
final class SettingsTitleStrip: SettingsSurface {
    let title = NSTextField(labelWithString: "")

    init() {
        super.init(Look.raised, line: Look.hairline)
        title.font = Fonts.look(.heading)
        title.textColor = Look.strong.nsColor
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsLook.inset),
            title.trailingAnchor.constraint(
                lessThanOrEqualTo: trailingAnchor, constant: -SettingsLook.inset),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

// The accent on top of the window: at full strength while the window has the keyboard.
final class SettingsAccentLine: NSView {
    var isStrong = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        (isStrong ? Look.accent : Look.accentQuiet).nsColor.setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// The divider is the line between two surfaces.
final class SettingsSplitView: NSSplitView {
    override var dividerColor: NSColor { Look.hairline.nsColor }
}

// MARK: - The two buttons that go from side to side

// Back under the title, and what's changed at the foot of the sidebar: a sign and a text on a row
// of its own, all of it to press.
final class SettingsRowButton: NSButton {
    enum Kind { case back, changed }

    private let kind: Kind
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(kind == .changed ? .pushOnPushOff : .momentaryChange)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addHoverArea(.activeInKeyWindow)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let isOn = kind == .back || state == .on
        if isOn || hovered {
            (kind == .back ? Look.selected : isOn ? Look.selectedQuiet : Look.hover)
                .nsColor.setFill()
            bounds.fill()
        }
        let isListed = kind == .changed && isOn
        if isListed {
            Look.accentQuiet.nsColor.setFill()
            NSRect(x: 0, y: 0, width: Look.stripe, height: bounds.height).fill()
        }
        (kind == .back ? Look.hairline : Look.rowLine).nsColor.setFill()
        NSRect(
            x: 0, y: kind == .back ? bounds.maxY - 1 : 0, width: bounds.width, height: 1
        ).fill()

        let colour: TokenColour =
            hovered || isListed ? Look.strong : kind == .back ? Look.accent : Look.second
        let start = drawSign(colour)
        let text = NSAttributedString(
            string: title,
            attributes: [
                .font: font ?? Fonts.look(.name), .foregroundColor: colour.nsColor,
                .paragraphStyle: Self.oneLine,
            ])
        let height = text.size().height
        text.draw(
            with: NSRect(
                x: start, y: (bounds.height - height) / 2, width: bounds.width - start - 12,
                height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // Gives where the text starts.
    private func drawSign(_ colour: TokenColour) -> CGFloat {
        guard kind == .back else {
            let size = Look.newSize
            Look.new.nsColor.setFill()
            NSRect(x: 20, y: ((bounds.height - size) / 2).rounded(), width: size, height: size)
                .fill()
            return 42
        }
        let look = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(.init(hierarchicalColor: colour.nsColor))
        let sign = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(look)
        if let sign {
            sign.draw(
                in: NSRect(
                    x: 16, y: (bounds.height - sign.size.height) / 2, width: sign.size.width,
                    height: sign.size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        return 30
    }

    private static let oneLine: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }
    override func drawFocusRingMask() { focusRingMaskBounds.fill() }
}

// MARK: - The search field

// The field with its glass and, once there's something in it, a button that clears it. It's a text
// field with our own edge, as the system's search field only comes with a round one.
final class SettingsSearchBox: NSView {
    let field = FocusTellingField(string: "")
    let clear = NSButton()
    private var hasKeyboard = false {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.textColor = Look.text.nsColor
        field.setAccessibilitySubrole(.searchField)
        field.setAccessibilityLabel("Search settings")
        field.onFocus = { [weak self] in self?.hasKeyboard = true }
        let glass = NSImageView()
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        glass.contentTintColor = Look.second.nsColor
        glass.setAccessibilityElement(false)
        clear.isBordered = false
        clear.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        clear.imagePosition = .imageOnly
        clear.contentTintColor = Look.second.nsColor
        clear.setAccessibilityLabel("Clear the search")
        clear.isHidden = true
        for part in [glass, field, clear] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            glass.centerYAnchor.constraint(equalTo: centerYAnchor),
            glass.widthAnchor.constraint(equalToConstant: 14),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 4),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.trailingAnchor.constraint(equalTo: clear.leadingAnchor, constant: -2),
            clear.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            clear.centerYAnchor.constraint(equalTo: centerYAnchor),
            clear.widthAnchor.constraint(equalToConstant: 18),
            clear.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func set(font: NSFont) {
        field.font = font
        field.placeholderAttributedString = NSAttributedString(
            string: "Search", attributes: [.foregroundColor: Look.faint.nsColor, .font: font])
    }

    func editEnded() { hasKeyboard = false }

    override func draw(_ dirtyRect: NSRect) {
        Look.field.nsColor.setFill()
        bounds.fill()
        (hasKeyboard ? Look.accent : Look.controlEdge).nsColor.setFill()
        bounds.frame(withWidth: 1, using: .sourceOver)
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
}

// MARK: - The rows of the sidebar

// One row: its stripe and tint while it's the page you're on, which are stronger while the list has
// the keyboard. A gap between two groups is only a line.
final class SettingsSidebarRow: NSTableRowView {
    private let isGap: Bool
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    init(isGap: Bool) {
        self.isGap = isGap
        super.init(frame: .zero)
        if !isGap { addHoverArea(.activeInKeyWindow) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isSelected: Bool {
        didSet { colourCell() }
    }

    override var isEmphasized: Bool {
        didSet { colourCell() }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        colourCell()
    }

    // The colours are ours and not the ones of a system selection.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    private func colourCell() {
        needsDisplay = true
        for case let cell as NSTableCellView in subviews {
            cell.textField?.textColor = (isSelected ? Look.strong : Look.text).nsColor
            cell.imageView?.contentTintColor =
                (!isSelected ? Look.second : isEmphasized ? Look.accent : Look.strong).nsColor
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isGap {
            Look.rowLine.nsColor.setFill()
            NSRect(x: 0, y: (bounds.height / 2).rounded(.down), width: bounds.width, height: 1)
                .fill()
        } else if isSelected {
            (isEmphasized ? Look.selected : Look.selectedQuiet).nsColor.setFill()
            bounds.fill()
            (isEmphasized ? Look.accent : Look.accentQuiet).nsColor.setFill()
            NSRect(x: 0, y: 0, width: Look.stripe, height: bounds.height).fill()
        } else if hovered {
            Look.hover.nsColor.setFill()
            bounds.fill()
        }
    }

    // drawBackground has it all.
    override func drawSelection(in dirtyRect: NSRect) {}

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
}
