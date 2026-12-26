// A text field of many lines (DraftArea), for the format, the examples and the description of a
// work area of the Daily update. It works as DraftField does: the text saves when its edit ends,
// the saved text is the trimmed text (DraftRule), a refused text stays in the field until a good
// save or Esc, and Esc puts the saved value back. Return makes a new line.
//
// The field is an AppKit text view in a scroll view (SettingsTextArea), with plain text only. It
// has its own undo manager. A new saved value clears it, so an undo never acts on an earlier text.
// The revert of Esc is a change like any other, as it can take thousands of characters away: Undo
// in the field brings them back.
import AppKit
import BifrostLook
import SwiftUI

package struct DraftArea: View {
    let model: SettingsModel
    let row: SettingsRowID
    let saved: String
    // The height of the field in lines.
    let lines: Int
    // What somebody writes to be read is in the system font, and markup is in Geist Mono.
    let role: Look.Role
    // Tells the areas of one row apart, as with the examples.
    let key: String
    let enabled: Bool
    let save: (String) -> TextSave
    // The text of the user that a save refused, or that saves now. nil: the field shows the saved
    // value. The model keeps it, as it does for a DraftField.
    private var kept: DraftText { model.typed(row, key) }
    @State private var hasKeyboard = false

    // What the end of an edit does.
    package enum End {
        // The trimmed text is the saved value.
        case nothing
        // The text is refused for this reason. It stays in the field.
        case refused(String)
        // The edit saves the text.
        case save((inout Settings) -> Void)
    }

    // What the end of an edit with the text does, for the saved value and the save of the row.
    package static func end(
        _ text: String, saved: String, save: (String) -> TextSave
    ) -> End {
        guard let toSave = DraftRule.toSave(text, saved: saved) else { return .nothing }
        switch save(toSave) {
        case .refused(let reason): return .refused(reason)
        case .edit(let change): return .save(change)
        }
    }

    package init(
        model: SettingsModel, row: SettingsRowID, saved: String, lines: Int,
        role: Look.Role = .prose, key: String = "", enabled: Bool = true,
        save: @escaping (String) -> TextSave
    ) {
        self.model = model
        self.row = row
        self.saved = saved
        self.lines = lines
        self.role = role
        self.key = key
        self.enabled = enabled
        self.save = save
    }

    package var body: some View {
        let style = PanelStyle(model)
        let kept = kept
        let enabled = enabled && !model.isSaving
        SettingsTextArea(
            shown: kept.text ?? saved, saved: saved, enabled: enabled,
            font: Fonts.look(role, metrics: style.metrics), onEnd: commit,
            onRevert: { model.giveUp(row, key) }, onFocus: { hasKeyboard = $0 }
        )
        .padding(.horizontal, style.points(4))
        .padding(.vertical, style.points(5))
        .frame(height: style.points(Double(lines) * SettingsLook.areaLine + 14))
        .frame(maxWidth: .infinity)
        .fieldShape(style, hasKeyboard: hasKeyboard, isWrong: kept.isRefused)
        .opacity(enabled ? 1 : SettingsLook.off)
        .onChange(of: model.resets[row]) { kept.clear() }
    }

    // The edit ended with the text of the field. A refused text stays in the field, so the user
    // can correct it. A text that saves stays until its save works.
    private func commit(_ text: String) {
        switch Self.end(text, saved: saved, save: save) {
        case .nothing:
            model.giveUp(row, key)
        case .refused(let reason):
            kept.text = text
            model.refuse(row, key, reason: reason)
        case .save(let change):
            kept.text = text
            kept.refusal = nil
            let saving = model.save(row, change)
            let kept = kept
            Task {
                let saved = await saving.value
                guard kept.text == text else { return }
                if saved { kept.clear() } else { model.saveFailed(row, key) }
            }
        }
    }
}

// The text view of DraftArea. It shows the text of shown while it does not edit, and it gives the
// text to onEnd when its edit ends. Esc shows saved and calls onRevert.
struct SettingsTextArea: NSViewRepresentable {
    // The text to show: a kept text of the user, else the saved value.
    var shown: String
    var saved: String
    var enabled: Bool
    var font: NSFont
    var onEnd: (String) -> Void
    var onRevert: () -> Void = {}
    var onFocus: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = Self.makeTextView()
        view.delegate = context.coordinator
        view.onFocus = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onFocus(true)
        }
        view.show(shown)
        scroll.documentView = view
        apply(to: view)
        return scroll
    }

    // A text view with the setup of the field.
    static func makeTextView() -> AreaTextView {
        let view = AreaTextView(frame: .zero)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 2, height: 2)
        let most = CGFloat.greatestFiniteMagnitude
        view.maxSize = NSSize(width: most, height: most)
        view.textColor = Look.text.nsColor
        view.insertionPointColor = Look.strong.nsColor
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        return view
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? AreaTextView else { return }
        apply(to: view)
        // While the view edits, its text is the text of the user.
        if view.window?.firstResponder !== view, view.string != shown { view.show(shown) }
    }

    private func apply(to view: NSTextView) {
        view.font = font
        view.isEditable = enabled
        view.isSelectable = enabled
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SettingsTextArea
        // True while Esc ends the edit: that end saves nothing.
        private var reverting = false

        init(_ parent: SettingsTextArea) {
            self.parent = parent
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.onFocus(false)
            if !reverting { parent.onEnd(view.string) }
        }

        // Esc puts the saved text back and ends the edit, so nothing saves. With nothing typed
        // it's the window's.
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)), !view.hasMarkedText(),
                view.string != parent.saved
            else { return false }
            view.breakUndoCoalescing()
            let all = NSRange(location: 0, length: view.string.utf16.count)
            view.insertText(parent.saved, replacementRange: all)
            parent.onRevert()
            reverting = true
            view.window?.makeFirstResponder(nil)
            reverting = false
            return true
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            (view as? AreaTextView)?.undo
        }
    }
}

// The text view of the area. It reads only plain text from a paste, and it has its own undo
// manager.
final class AreaTextView: NSTextView {
    let undo = UndoManager()
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        // Not during an update of SwiftUI, which can be what moved the focus here.
        if took {
            Task { [weak self] in
                if let self, window?.firstResponder === self { onFocus() }
            }
        }
        return took
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    // Show a text that the user didn't ask for. It gives no undo, and the undo of the earlier
    // text goes.
    func show(_ text: String) {
        breakUndoCoalescing()
        string = text
        undo.removeAllActions()
    }
}
