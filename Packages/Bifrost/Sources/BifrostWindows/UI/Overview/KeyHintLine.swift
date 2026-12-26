// The line at the bottom of an Overview with the keys that do something now (KeyHints): each key
// in a small box with what it does after it, and each one a button that does the same. It keeps one
// line, so the rows above never move. When it's too narrow for all of them, those that have another
// button somewhere go first.
import AppKit
import BifrostKeyboard
import BifrostLook

@MainActor
package final class KeyHintLine: NSView {
    package static let height = 28.0

    // Runs the command of a slot, as its key does.
    package var run: (KeySlot) -> Void = { _ in }
    private var hints: [KeyHint] = []
    private var elsewhere: [KeyHint] = []
    private var notice: String?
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
        addSubview(noticeLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    package func show(
        _ hints: [KeyHint], elsewhere: [KeyHint], notice: String?, metrics: CanvasMetrics
    ) {
        guard
            hints != self.hints || elsewhere != self.elsewhere || notice != self.notice
                || metrics != self.metrics
        else { return }
        self.hints = hints
        self.elsewhere = elsewhere
        self.notice = notice
        self.metrics = metrics
        needsLayout = true
        needsDisplay = true
    }

    // The hints that fit in the width.
    package func fitting(_ width: CGFloat) -> [KeyHint] {
        var shown = hasKeyboard ? hints : elsewhere
        let gap = metrics.points(14)
        let widths = { shown.reduce(-gap) { $0 + KeyHintFace($1, self.metrics).width + gap } }
        while shown.count > 1, widths() > width - metrics.points(24) {
            // "Move" goes first, then the others from the right.
            let place =
                shown.firstIndex { $0.slot == nil } ?? shown.lastIndex { !$0.stays }
                ?? shown.count - 2
            shown.remove(at: place)
        }
        return shown
    }

    // A button stays the same one while its slot shows, so a press never loses it.
    override package func layout() {
        super.layout()
        noticeLabel.isHidden = notice == nil
        noticeLabel.stringValue = notice ?? ""
        noticeLabel.font = Fonts.look(.second, metrics: metrics)
        noticeLabel.textColor = Look.text.nsColor
        let line = metrics.points(1)
        let text = noticeLabel.intrinsicContentSize
        noticeLabel.frame = NSRect(
            x: metrics.points(12), y: ((bounds.height + line - text.height) / 2).rounded(),
            width: max(0, bounds.width - metrics.points(24)), height: text.height)

        let shown = notice == nil ? fitting(bounds.width) : []
        var old = buttons
        buttons = shown.map { hint in
            if let place = old.firstIndex(where: { $0.face.hint.slot == hint.slot }) {
                return old.remove(at: place)
            }
            let button = KeyHintButton(KeyHintFace(hint, metrics))
            button.target = self
            button.action = #selector(pressed(_:))
            addSubview(button)
            return button
        }
        for button in old { button.removeFromSuperview() }
        var x = metrics.points(12)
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
        if let slot = button.face.hint.slot { run(slot) }
    }

    override package func draw(_ dirtyRect: NSRect) {
        Look.raised.nsColor.setFill()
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

    private func text(_ text: String, _ colour: TokenColour) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [
                .font: Fonts.look(.second, metrics: metrics), .foregroundColor: colour.nsColor,
            ])
    }

    // The box of the key, and the space after it.
    private var boxWidth: CGFloat {
        guard let key = hint.key else { return 0 }
        return max(
            metrics.points(17),
            text(key, Look.text).size().width.rounded(.up) + metrics.points(8))
    }

    private var wordsAt: CGFloat { hint.key == nil ? 0 : boxWidth + metrics.points(4) }

    var width: CGFloat { wordsAt + text(hint.text, Look.second).size().width.rounded(.up) }

    func draw(in area: NSRect, isBright: Bool) {
        let x = area.minX + metrics.points(7)
        func draw(_ text: NSAttributedString, at x: CGFloat) {
            text.draw(at: NSPoint(x: x, y: (area.midY - text.size().height / 2).rounded()))
        }
        if let key = hint.key {
            let key = text(key, Look.text)
            let height = metrics.points(15)
            let box = NSRect(
                x: x, y: (area.midY - height / 2).rounded(), width: boxWidth, height: height)
            Look.field.nsColor.setFill()
            box.fill()
            Look.controlEdge.nsColor.setFill()
            box.frame(withWidth: metrics.points(1), using: .sourceOver)
            draw(key, at: x + ((box.width - key.size().width) / 2).rounded())
        }
        draw(text(hint.text, isBright ? Look.strong : Look.second), at: x + wordsAt)
    }
}

// One hint. It never takes the keyboard, so a click leaves it in the rows. "Move" is about two keys
// and does nothing by itself, so it's only text.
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
        addHoverArea(.activeInKeyWindow)
        setAccessibilityRole(face.hint.slot == nil ? .staticText : .button)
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

    private var isText: Bool { face.hint.slot == nil }

    override package var acceptsFirstResponder: Bool { false }

    // A click on text goes to the line, as on the space between the hints.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        isText ? nil : super.hitTest(point)
    }

    override package func mouseEntered(with event: NSEvent) { hovered = true }
    override package func mouseExited(with event: NSEvent) { hovered = false }

    override package func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor(cgColor: TitleButton.pressColour)?.setFill()
            bounds.fill(using: .sourceOver)
        }
        face.draw(in: bounds, isBright: hovered && !isText)
    }
}
