// A search field in the look of the review window: dark and square, with the accent round it while
// you type. AppKit's own is always round, so this is a text field with a line round it.
import AppKit
import BifrostLook
import SwiftUI

@MainActor
final class SearchBox: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    // Every change of the text.
    var onType: (String) -> Void = { _ in }
    // Return or the down arrow.
    var onGo: () -> Void = {}
    // Esc in an empty field.
    var onLeave: () -> Void = {}
    private let icon = NSImageView()
    private let clear = NSButton()
    private var isEditing = false {
        didSet { needsDisplay = true }
    }

    init(
        _ label: String, placeholder: String = "Search", symbol: String = "magnifyingglass"
    ) {
        super.init(frame: .zero)
        wantsLayer = true
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = Look.second.nsColor
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Fonts.look(.name)
        field.textColor = Look.text.nsColor
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Look.faint.nsColor, .font: Fonts.look(.name)])
        field.setAccessibilityLabel(label)
        field.delegate = self
        clear.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Clear")
        clear.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        clear.isBordered = false
        clear.contentTintColor = Look.second.nsColor
        clear.target = self
        clear.action = #selector(emptied)
        clear.isHidden = true
        for part in [icon, field, clear] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
            part.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.widthAnchor.constraint(equalToConstant: 14),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            field.trailingAnchor.constraint(equalTo: clear.leadingAnchor, constant: -4),
            clear.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            clear.widthAnchor.constraint(equalToConstant: 16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Look.field.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = (isEditing ? Look.accent : Look.controlEdge).cgColor
    }

    override func mouseDown(with event: NSEvent) { focus() }

    func focus() { window?.makeFirstResponder(field) }

    // The text as the page has it, which can change without anybody typing here.
    func show(_ text: String) {
        if field.stringValue != text { field.stringValue = text }
        clear.isHidden = text.isEmpty
    }

    @objc private func emptied() {
        show("")
        onType("")
    }

    func controlTextDidBeginEditing(_ note: Notification) { isEditing = true }
    func controlTextDidEndEditing(_ note: Notification) { isEditing = false }

    func controlTextDidChange(_ note: Notification) {
        clear.isHidden = field.stringValue.isEmpty
        onType(field.stringValue)
    }

    func control(
        _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
    ) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            if field.stringValue.isEmpty { onLeave() } else { emptied() }
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            onGo()
        default: return false
        }
        return true
    }
}

// The same field in a SwiftUI view.
struct SearchBoxView: NSViewRepresentable {
    let box: SearchBox
    let text: String

    func makeNSView(context: Context) -> SearchBox { box }
    func updateNSView(_ box: SearchBox, context: Context) { box.show(text) }
}
