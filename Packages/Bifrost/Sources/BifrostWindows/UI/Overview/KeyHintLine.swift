// The line at the bottom of an Overview with the keys that do something now (KeyHints): each key
// with what it does after it, and each one a button that does the same. It keeps one line, so the
// rows above never move. When it's too narrow for all of them, those that have another button
// somewhere go first.
import AppKit
import BifrostKeyboard
import BifrostLook

@MainActor
package final class KeyHintLine: NSView {
    package static let height = 28.0

    // Does what the key of a hint does.
    package var run: (KeyHint.Does) -> Void = { _ in }
    // What the Details button takes at the right.
    var room: CGFloat = 0 {
        didSet { if room != oldValue { needsLayout = true } }
    }
    private var hints: [KeyHint] = []
    private var elsewhere: [KeyHint] = []
    private var notice: String?
    private var canUndo = false
    private var metrics = CanvasMetrics(interfaceScale: 100)
    // The hints that show, from left to right.
    package private(set) var buttons: [KeyHintButton] = []
    private let noticeLabel = NSTextField(labelWithString: "")

    // True while the keys act on the rows of this Overview.
    package var hasKeyboard = false {
        didSet { if hasKeyboard != oldValue { needsLayout = true } }
    }

    package init() {
        super.init(frame: .zero)
        noticeLabel.isHidden = true
        noticeLabel.lineBreakMode = .byTruncatingTail
        addSubview(noticeLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    package func show(
        _ hints: [KeyHint], elsewhere: [KeyHint], notice: String?, canUndo: Bool = false,
        metrics: CanvasMetrics
    ) {
        guard
            hints != self.hints || elsewhere != self.elsewhere || notice != self.notice
                || canUndo != self.canUndo || metrics != self.metrics
        else { return }
        self.hints = hints
        self.elsewhere = elsewhere
        self.notice = notice
        self.canUndo = canUndo
        self.metrics = metrics
        needsLayout = true
        needsDisplay = true
    }

    // The hints that fit in the width.
    package func fitting(_ width: CGFloat) -> [KeyHint] {
        var shown = hasKeyboard ? hints : elsewhere
        let gap = metrics.points(14)
        let widths = { shown.reduce(-gap) { $0 + KeyHintFace($1, self.metrics).width + gap } }
        while shown.count > 1, widths() > width - metrics.points(28) {
            // From the right.
            shown.remove(at: shown.lastIndex { !$0.stays } ?? shown.count - 2)
        }
        return shown
    }

    // A button stays the same one while its hint shows, so a press never loses it.
    override package func layout() {
        super.layout()
        noticeLabel.isHidden = notice == nil
        noticeLabel.stringValue = notice ?? ""
        noticeLabel.font = Fonts.look(.name, metrics: metrics)
        noticeLabel.textColor = SoftLook.text.nsColor
        let line = metrics.points(1)
        let text = noticeLabel.sizeThatFits(
            NSSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
        let shown = notice == nil ? fitting(bounds.width - room) : canUndo ? [.undo] : []
        var x = metrics.points(14)
        if notice != nil {
            // A long name gives way, and Undo always shows.
            let undo = canUndo ? KeyHintFace(.undo, metrics).width + metrics.points(14) : 0
            let width = min(
                text.width, max(0, bounds.width - room - metrics.points(28) - undo))
            noticeLabel.frame = NSRect(
                x: x, y: ((bounds.height + line - text.height) / 2).rounded(), width: width,
                height: text.height)
            x += width + metrics.points(14)
        }
        var old = buttons
        buttons = shown.map { hint in
            if let place = old.firstIndex(where: { $0.face.hint.does == hint.does }) {
                return old.remove(at: place)
            }
            let button = KeyHintButton(KeyHintFace(hint, metrics))
            button.target = self
            button.action = #selector(pressed(_:))
            addSubview(button)
            return button
        }
        for button in old { button.removeFromSuperview() }
        for (button, hint) in zip(buttons, shown) {
            let face = KeyHintFace(hint, metrics)
            button.show(face)
            // The whole height of the line takes the click, with half of the gap on each side.
            let side = metrics.points(7)
            button.frame = NSRect(
                x: x - side, y: line, width: face.width + 2 * side, height: bounds.height - line)
            x += face.width + metrics.points(14)
        }
    }

    @objc private func pressed(_ button: KeyHintButton) {
        run(button.face.hint.does)
    }

    override package func draw(_ dirtyRect: NSRect) {
        SoftLook.sideBar.nsColor.setFill()
        bounds.fill()
        Look.hairline.nsColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: metrics.points(1)).fill(using: .sourceOver)
    }
}

// A hint with the sizes of its parts.
@MainActor
package struct KeyHintFace {
    package let hint: KeyHint
    let metrics: CanvasMetrics

    init(_ hint: KeyHint, _ metrics: CanvasMetrics) {
        self.hint = hint
        self.metrics = metrics
    }

    private func text(_ text: String, _ role: Look.Role, _ colour: TokenColour)
        -> NSAttributedString
    {
        NSAttributedString(
            string: text,
            attributes: [
                .font: Fonts.look(role, weight: role == .second ? .medium : nil, metrics: metrics),
                .foregroundColor: colour.nsColor, .kern: metrics.points(role.tracking),
            ])
    }

    private var key: NSAttributedString? { hint.key.map { text($0, .second, SoftLook.text) } }

    private func words(isBright: Bool = false) -> NSAttributedString {
        text(hint.text, .name, isBright ? SoftLook.strong : SoftLook.second)
    }

    private var wordsAt: CGFloat {
        key.map { $0.size().width.rounded(.up) + metrics.points(6) } ?? 0
    }

    var width: CGFloat { wordsAt + words().size().width.rounded(.up) }

    func draw(in area: NSRect, isBright: Bool) {
        let x = area.minX + metrics.points(7)
        func draw(_ text: NSAttributedString, at x: CGFloat) {
            text.draw(at: NSPoint(x: x, y: (area.midY - text.size().height / 2).rounded()))
        }
        if let key { draw(key, at: x) }
        draw(words(isBright: isBright), at: x + wordsAt)
    }
}

// One hint. It never takes the keyboard, so a click leaves it in the rows.
@MainActor
package final class KeyHintButton: NSButton {
    package private(set) var face: KeyHintFace
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    init(_ face: KeyHintFace) {
        self.face = face
        super.init(frame: .zero)
        isBordered = false
        title = face.hint.text
        refusesFirstResponder = true
        focusRingType = .none
        setAccessibilityRole(.button)
        addHoverArea(.activeInKeyWindow)
        show(face)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ face: KeyHintFace) {
        self.face = face
        title = face.hint.text
        setAccessibilityLabel(face.hint.text)
        needsDisplay = true
    }

    override package var acceptsFirstResponder: Bool { false }

    override package func mouseEntered(with event: NSEvent) { hovered = true }
    override package func mouseExited(with event: NSEvent) { hovered = false }

    override package func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor(cgColor: TitleButton.pressColour)?.setFill()
            bounds.fill(using: .sourceOver)
        }
        face.draw(in: bounds, isBright: hovered)
    }
}
