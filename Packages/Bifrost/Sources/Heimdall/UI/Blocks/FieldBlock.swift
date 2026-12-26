import AppKit
import BifrostLook
import BifrostModuleHostCore
import SwiftUI

// A value the module sent for a field, with the valueSeq that came with it. Either can be
// missing: no value leaves the field to the person, and no valueSeq counts as 0.
struct ModuleValue: Equatable {
    var text: String?
    var seq: Int?
}

// A TextField block in the look of Bifrost's panel fields: a box of the background colour with
// an edge that lightens while the field has the focus.
@MainActor
struct TextFieldBlock: View {
    let node: MirrorNode
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look
    @Environment(\.moduleEvents) private var events
    // Off under a module panel's notice, as well as when the module says so.
    @Environment(\.isEnabled) private var allowed
    @State private var focused = false

    var body: some View {
        let style = look.style
        let disabled = node.bool("disabled") == true
        let enabled = !disabled && allowed
        FieldBlock(
            node: node, value: node.string("value"), valueSeq: node.int("valueSeq"),
            placeholder: node.string("placeholder") ?? "", label: node.string("label"),
            enabled: enabled,
            maxLength: min(node.int("maxLength") ?? limits.fieldDefaultMax, limits.fieldMax),
            font: style.nsFont, events: events, focusChanged: { focused = $0 }
        )
        .padding(.horizontal, style.points(6))
        .frame(height: style.points(BlockSize.control))
        .frame(maxWidth: .infinity)
        .background(ThemeTokens.bg.color)
        .overlay {
            Rectangle()
                .strokeBorder(
                    focused ? style.focusEdge : style.edge,
                    lineWidth: style.points(BlockSize.border)
                )
                .accessibilityHidden(true)
        }
        // A notice already dims the whole panel, so only the module's own disabled dims here.
        .opacity(disabled ? 0.4 : 1)
    }
}

// The field itself is an AppKit text field, which brings the input methods and the field editor
// with it, and puts the focus in Bifrost's text zone like any other field.
@MainActor
struct FieldBlock: NSViewRepresentable {
    let node: MirrorNode
    let value: String?
    let valueSeq: Int?
    let placeholder: String
    let label: String?
    let enabled: Bool
    let maxLength: Int
    let font: NSFont
    let events: ModuleEventSink
    let focusChanged: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ModuleTextField {
        let field = ModuleTextField(node: node)
        configure(field)
        field.start(node: node, value: value, valueSeq: valueSeq)
        return field
    }

    func updateNSView(_ field: ModuleTextField, context: Context) {
        configure(field)
        if field.node !== node {
            // The module made a new node with the same ID, so the field starts again from it.
            field.start(node: node, value: value, valueSeq: valueSeq)
        } else {
            field.take(value: value, seq: valueSeq)
        }
    }

    private func configure(_ field: ModuleTextField) {
        field.events = events
        field.focusChanged = focusChanged
        field.maxLength = maxLength
        // The font and placeholder only change when they differ, so an update in the middle of a
        // composition leaves the field alone.
        let newFont = field.font != font
        if newFont { field.font = font }
        if field.isEnabled != enabled {
            field.isEnabled = enabled
            // A field that goes off while it has the focus gives the focus up, as its editor
            // would still take typing. The focus moves once SwiftUI's update is done.
            if !enabled { Task { @MainActor [weak field] in field?.giveUpFocus() } }
        }
        field.setAccessibilityLabel(label)
        if newFont || field.placeholderAttributedString?.string != placeholder {
            field.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [.foregroundColor: ThemeTokens.textDim.nsColor, .font: font])
        }
    }
}

// The text field of a TextField block. It owns its text while it has the focus: each edit goes
// to the module as onChange with the next seq, cut to maxLength first, and a value from the
// module goes through FieldValueRule, so a slow round trip can't lose or reorder key presses.
// While an input method is composing nothing goes either way. The edit waits for the composition
// to end, and so does a value from the module, which then gets its check again.
@MainActor
final class ModuleTextField: NSTextField, NSTextFieldDelegate {
    private(set) var node: MirrorNode
    var events = ModuleEventSink(send: { _ in })
    var focusChanged: @MainActor (Bool) -> Void = { _ in }
    var maxLength = ModuleLimits.standard.fieldDefaultMax
    // The module's value and valueSeq as the field last saw them, so only a new pair counts as a
    // new value.
    private(set) var seen = ModuleValue()
    // A module value that came while an input method was composing.
    private(set) var held: ModuleValue?
    // The text as the field last knew it, from an edit it sent or a value it showed, which tells
    // an edit from a change that isn't one.
    private var known = ""
    // True while the field puts text into its own editor, so that change isn't taken as an edit.
    private var replacing = false
    // The field's own field editor, which its cell hands to AppKit.
    let ownEditor = ModuleFieldEditor()
    // The field's own undo history, in place of the window's. It keeps a limited number of
    // steps, as every value the module writes into the field while it has the focus is a step
    // too.
    let edits = UndoManager()

    override class var cellClass: AnyClass? {
        get { ModuleFieldCell.self }
        set {}
    }

    init(node: MirrorNode) {
        self.node = node
        super.init(frame: .zero)
        delegate = self
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        lineBreakMode = .byTruncatingTail
        cell?.isScrollable = true
        cell?.wraps = false
        textColor = ThemeTokens.text.nsColor
        ownEditor.isFieldEditor = true
        ownEditor.isRichText = false
        ownEditor.importsGraphics = false
        ownEditor.allowsUndo = true
        ownEditor.field = self
        edits.levelsOfUndo = 100
        let center = NotificationCenter.default
        for name: NSNotification.Name in [
            .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
        ] {
            center.addObserver(self, selector: #selector(undid(_:)), name: name, object: edits)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // Starts the field on a node, with what the person had typed when the module has no value or
    // only one from before it, and otherwise with the module's value or its defaultValue. The
    // value and valueSeq count as seen either way.
    func start(node: MirrorNode, value: String?, valueSeq: Int?) {
        self.node = node
        seen = ModuleValue(text: value, seq: valueSeq)
        held = nil
        let isOlder = value == nil || valueSeq.map { $0 < node.typedSeq } == true
        if let typed = node.typed, isOlder {
            show(typed)
        } else {
            node.typed = nil
            show(value ?? node.string("defaultValue") ?? "")
        }
    }

    // A value and valueSeq from the module. Only a pair the field hasn't seen is a new value, and
    // with no value there's nothing to show.
    func take(value: String?, seq: Int?) {
        let incoming = ModuleValue(text: value, seq: seq)
        guard incoming != seen else { return }
        seen = incoming
        if value != nil { decide(incoming) }
    }

    // Hands the focus back to the window while the field is off, so nothing typed goes into it.
    func giveUpFocus() {
        guard !isEnabled, focusedEditor != nil, let window else { return }
        window.makeFirstResponder(nil)
    }

    // The editor while the field has the focus, which is while its editor is the first responder.
    private var focusedEditor: NSTextView? {
        guard let editor = currentEditor() as? NSTextView, window?.firstResponder === editor
        else { return nil }
        return editor
    }

    private func decide(_ value: ModuleValue) {
        guard let text = value.text else { return }
        let editor = focusedEditor
        let decision = FieldValueRule.decide(
            focused: editor != nil, composing: editor?.hasMarkedText() ?? false,
            typedSeq: node.typedSeq, valueSeq: value.seq)
        switch decision {
        case .apply:
            held = nil
            node.typed = nil
            show(text)
        case .hold:
            held = value
        case .drop:
            held = nil
        }
    }

    // Puts a value in the field, cut to maxLength. While the field is editing it goes in through
    // the editor, as a change the editor can undo, with the caret as far from the end as it was.
    private func show(_ text: String) {
        let fitted = FieldText.cut(text[...], to: maxLength)
        known = fitted
        if let editor = currentEditor() as? NSTextView {
            guard editor.string != fitted else { return }
            let fromEnd = editor.string.utf16.count - NSMaxRange(editor.selectedRange())
            replace(fitted, caret: FieldText.caret(in: fitted, fromEnd: fromEnd), in: editor)
        } else if stringValue != fitted {
            stringValue = fitted
        }
    }

    private func replace(_ text: String, caret: Int, in editor: NSTextView) {
        replacing = true
        defer { replacing = false }
        let whole = NSRange(location: 0, length: editor.string.utf16.count)
        if editor.shouldChangeText(in: whole, replacementString: text) {
            editor.replaceCharacters(in: whole, with: text)
            editor.didChangeText()
        } else {
            editor.string = text
        }
        editor.setSelectedRange(NSRange(location: caret, length: 0))
    }

    // The field editor asks its delegate, which is this field, for the undo history to use, and
    // so do the window's Undo and its menu check, so this is the one route that reaches Cmd-Z.
    @objc(undoManagerForTextView:)
    func undoManager(for view: NSTextView) -> UndoManager? { edits }

    // AppKit doesn't tell the field about the text an undo or a redo puts back, so the field reads
    // its text again whenever its history says one happened, and the module hears about it like
    // any other edit.
    @objc private func undid(_ notification: Notification) {
        edited()
    }

    func controlTextDidChange(_ notification: Notification) {
        if !replacing { edited() }
    }

    // Runs after each change to the text and when a composition ends. An edit goes to the module,
    // cut first if it took the text past maxLength, and once nothing is composing a held value
    // gets its check again. The marked text of a composition isn't the person's text yet, so it
    // never goes out.
    func edited() {
        guard let editor = currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
        let before = known
        let text = editor.string
        if text != before {
            if let fit = FieldText.fit(text, replacing: before, max: maxLength) {
                known = fit.text
                replace(fit.text, caret: fit.caret, in: editor)
            } else {
                known = text
            }
            if known != before { sendChange(known) }
        }
        if let held {
            self.held = nil
            decide(held)
        }
    }

    // The text and the next seq go on the node, so they outlive this view when the panel hides or
    // the list drops the row.
    private func sendChange(_ text: String) {
        node.typed = text
        guard let handler = node.handler("onChange") else { return }
        node.typedSeq += 1
        events.send(ModuleEvent(handler: handler, value: .string(text), seq: node.typedSeq))
    }

    // Return sends onSubmit when the module listens for it, and otherwise does what it always
    // does in a field.
    func control(
        _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
    ) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)),
            let handler = node.handler("onSubmit")
        else { return false }
        events.send(ModuleEvent(handler: handler, value: .string(known)))
        return true
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { focusChanged(true) }
        return became
    }

    // Once the edit ends the field has no focus, so a value it held goes in.
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        focusChanged(false)
        if let held {
            self.held = nil
            decide(held)
        }
    }
}

// Gives the field its own field editor rather than the window's shared one, so the field hears
// when an input method's marked text ends, which nothing else tells it. The editor lives on the
// field, as AppKit can copy a cell and a copy doesn't keep a Swift subclass's stored properties
// safely.
@MainActor
final class ModuleFieldCell: NSTextFieldCell {
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        (controlView as? ModuleTextField)?.ownEditor
    }
}

@MainActor
final class ModuleFieldEditor: NSTextView {
    weak var field: ModuleTextField?

    // AppKit only reports the change a composition made once its marked text ends, and it says
    // nothing when the text stays the same, so the field checks for itself here.
    override func unmarkText() {
        super.unmarkText()
        field?.edited()
    }
}
