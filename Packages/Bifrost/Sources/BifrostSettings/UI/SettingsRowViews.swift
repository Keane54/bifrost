// The rows that the sections of Settings share (docs/behaviour/settings.md): a row with its label,
// its control, its hint, what it needs, its default and its error, and the switch, number, select,
// text and Introduction rows. Each row reads store.settings and saves itself through the model. How
// they look is in SettingsLook.
import AppKit
import BifrostFoundation
import BifrostLook
import Observation
import SwiftUI

// The sizes, the font and the colours of Settings at the Interface scale and the Panel
// transparency of the settings.
extension PanelStyle {
    init(_ model: SettingsModel) {
        let settings = model.store.settings
        self.init(
            metrics: CanvasMetrics(interfaceScale: settings.interfaceScale),
            transparency: settings.panelTransparency)
    }
}

// MARK: - The row

// The labels of the rows that show, in the order of the rows. Each row that shows gives its
// label, so a view above the rows, or a test, can read which rows show and in which order.
package struct SettingRowLabels: PreferenceKey {
    package static let defaultValue: [String] = []

    package static func reduce(value: inout [String], nextValue: () -> [String]) {
        value += nextValue()
    }
}

// One row: the label with its hint at the left, the control at the right, an optional detail under
// them, and the error of the row under the detail.
package struct SettingRow<Control: View, Detail: View>: View {
    let model: SettingsModel
    let row: SettingsRowID
    let label: String
    let hint: String?
    let control: Control
    let detail: Detail
    @Environment(\.settingsPage) private var page
    @State private var hovered = false

    package init(
        model: SettingsModel, row: SettingsRowID, label: String, hint: String? = nil,
        @ViewBuilder control: () -> Control, @ViewBuilder detail: () -> Detail
    ) {
        self.model = model
        self.row = row
        self.label = label
        self.hint = hint
        self.control = control()
        self.detail = detail()
    }

    package var body: some View {
        if page?.shows(row) ?? true {
            let style = PanelStyle(model)
            let known = SettingsRow(row)
            let need = known.flatMap(model.unmet)
            // What can't work yet is dimmed, but not the line that says what it needs.
            let strength = need == nil ? 1 : SettingsLook.off
            VStack(alignment: .leading, spacing: 0) {
                RowLine(style: style) {
                    VStack(alignment: .leading, spacing: 0) {
                        RowName(
                            model: model, label: label, row: known,
                            showsReset: hovered || page?.isResult == true
                                || page?.navigator.marked == known.map { SettingsTarget($0) }
                        )
                        .opacity(strength)
                        if let hint = hint ?? known?.addedHint {
                            Text(hint).noteText(style).opacity(strength)
                        }
                        if let known, let need {
                            NeedLine(model: model, row: known, need: need)
                        }
                    }
                } control: {
                    control.opacity(strength)
                }
                detail.opacity(strength).disabled(need != nil)
                ErrorLine(model: model, row: row)
            }
            .overlay(alignment: .topLeading) {
                if known.map(model.isChanged) == true { RowMark(style: style) }
            }
            .rowShape(style)
            .onHover { hovered = $0 }
            .arrival(known)
            .accessibilityElement(children: .contain)
            .preference(key: SettingRowLabels.self, value: [label])
        }
    }
}

extension SettingRow where Detail == EmptyView {
    package init(
        model: SettingsModel, row: SettingsRowID, label: String, hint: String? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.init(
            model: model, row: row, label: label, hint: hint, control: control,
            detail: { EmptyView() })
    }
}

// The error of a row, with its close button. Only its sign is red. The error of a row stays until
// the user closes it or a later save of the row works. The sections of Live details and Skills give
// their own error and close.
package struct ErrorLine: View {
    let model: SettingsModel
    let message: String?
    private var folders: [URL] = []
    let close: @MainActor () -> Void

    package init(model: SettingsModel, row: SettingsRowID) {
        self.init(model: model, message: model.errorText(of: row)) { model.closeError(row) }
        folders = model.errorFolders(of: row)
    }

    package init(
        model: SettingsModel, message: String?, close: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.message = message
        self.close = close
    }

    package var body: some View {
        if let message {
            RowErrorLine(
                style: PanelStyle(model), text: message, show: folders.isEmpty ? nil : showFolders,
                close: close)
        }
    }

    private func showFolders() {
        for folder in folders { model.links.reviews.copies.show(folder) }
    }
}

// How an error looks under its row. With no close it stays until its cause has gone. show: opens
// the folder it's about in Finder.
struct RowErrorLine: View {
    let style: PanelStyle
    let text: String
    var show: (@MainActor () -> Void)?
    let close: (@MainActor () -> Void)?

    var body: some View {
        SignedNote(style: style, text: text, colour: Look.failed) {
            if let show {
                Button("Show in Finder", action: show).buttonStyle(SettingsLook.button(style))
            }
            if let close {
                SettingsIconButton(style: style, icon: .x, label: "Close", action: close)
                    .frame(height: style.points(Look.Role.note.line))
            }
        }
        .pageSides(style)
        .padding(.bottom, style.points(10))
    }
}

// MARK: - The rows with a control

// A row with a switch, whose change saves at once. An optional detail shows under the hint.
package struct CheckRow<Detail: View>: View {
    let model: SettingsModel
    let row: SettingsRowID
    let label: String
    let hint: String?
    let isOn: Bool
    let disabled: Bool
    let set: (inout Settings, Bool) -> Void
    let detail: Detail

    package init(
        model: SettingsModel, row: SettingsRowID, label: String, hint: String? = nil,
        isOn: Bool, disabled: Bool = false, set: @escaping (inout Settings, Bool) -> Void,
        @ViewBuilder detail: () -> Detail
    ) {
        self.model = model
        self.row = row
        self.label = label
        self.hint = hint
        self.isOn = isOn
        self.disabled = disabled
        self.set = set
        self.detail = detail()
    }

    // A row of Settings > General for a setting of the settings file.
    package init(
        model: SettingsModel, _ general: GeneralRow, hint: String? = nil, disabled: Bool = false,
        _ setting: WritableKeyPath<Settings, Bool>, @ViewBuilder detail: () -> Detail
    ) {
        self.init(
            model: model, row: .general(general), label: general.rawValue, hint: hint,
            isOn: model.store.settings[keyPath: setting], disabled: disabled,
            set: { $0[keyPath: setting] = $1 }, detail: detail)
    }

    package var body: some View {
        SettingRow(model: model, row: row, label: label, hint: hint) {
            SettingsSwitch(label: label, isOn: isOn, set: save).disabled(disabled)
        } detail: {
            detail
        }
    }

    private func save(_ value: Bool) {
        model.save(row) { set(&$0, value) }
    }
}

extension CheckRow where Detail == EmptyView {
    package init(
        model: SettingsModel, row: SettingsRowID, label: String, hint: String? = nil,
        isOn: Bool, disabled: Bool = false, set: @escaping (inout Settings, Bool) -> Void
    ) {
        self.init(
            model: model, row: row, label: label, hint: hint, isOn: isOn, disabled: disabled,
            set: set, detail: { EmptyView() })
    }

    package init(
        model: SettingsModel, _ general: GeneralRow, hint: String? = nil, disabled: Bool = false,
        _ setting: WritableKeyPath<Settings, Bool>
    ) {
        self.init(
            model: model, general, hint: hint, disabled: disabled, setting,
            detail: { EmptyView() })
    }
}

// A row with a number field and its unit. The field saves a whole number in the range of the row
// when its edit ends. A text that is not a whole number, or a number outside the range, gives
// the reason with the range before a save starts.
package struct NumberRow: View {
    let model: SettingsModel
    let row: SettingsRowID
    let label: String
    let hint: String?
    let value: Int
    let range: ClosedRange<Int>
    let unit: String
    let set: (inout Settings, Int) -> Void

    package init(
        model: SettingsModel, row: SettingsRowID, label: String, hint: String? = nil, value: Int,
        range: ClosedRange<Int>, unit: String, set: @escaping (inout Settings, Int) -> Void
    ) {
        self.model = model
        self.row = row
        self.label = label
        self.hint = hint
        self.value = value
        self.range = range
        self.unit = unit
        self.set = set
    }

    // The reason for a text that is not a whole number.
    package static func notANumber(_ range: ClosedRange<Int>) -> String {
        "Enter a whole number from \(range.lowerBound) to \(range.upperBound)."
    }

    // The whole number of a text, or nil. A text such as "5.0" or "1e3" is a whole number too.
    package static func wholeNumber(_ text: String) -> Int? {
        if let number = Int(text) { return number }
        guard let value = Double(text), value.isFinite, value.rounded() == value else { return nil }
        return Int(exactly: value)
    }

    // What the text of a number field saves: the edit with the number, or the reason when the
    // text is not a whole number in the range.
    package static func save(
        _ text: String, range: ClosedRange<Int>, _ set: @escaping (inout Settings, Int) -> Void
    ) -> TextSave {
        guard let number = wholeNumber(text), range.contains(number) else {
            return .refused(notANumber(range))
        }
        return .edit { set(&$0, number) }
    }

    package var body: some View {
        SettingRow(model: model, row: row, label: label, hint: hint) {
            DraftField(model: model, row: row, label: label, saved: String(value), width: 64) {
                [range, set] text in Self.save(text, range: range, set)
            }
            Text(unit).foregroundStyle(SettingsLook.second)
        }
    }
}

// A choice of a menu or of a row of choice buttons: the value and the text that shows.
package struct RowChoice<Value: Hashable>: Hashable {
    package var value: Value
    package var text: String

    package init(_ value: Value, _ text: String) {
        self.value = value
        self.text = text
    }
}

// A row with a menu of choices. choose runs at once with the value of a new choice, for
// example a save of the row.
package struct SelectRow<Value: Hashable>: View {
    let model: SettingsModel
    let row: SettingsRowID
    let label: String
    let hint: String?
    let value: Value
    let choices: [RowChoice<Value>]
    let choose: (Value) -> Void

    package init(
        model: SettingsModel, row: SettingsRowID, label: String, hint: String? = nil,
        value: Value, choices: [RowChoice<Value>], choose: @escaping (Value) -> Void
    ) {
        self.model = model
        self.row = row
        self.label = label
        self.hint = hint
        self.value = value
        self.choices = choices
        self.choose = choose
    }

    package var body: some View {
        SettingRow(model: model, row: row, label: label, hint: hint) {
            SettingsMenu(
                style: PanelStyle(model), label: label, value: value, choices: choices,
                choose: choose)
        }
    }
}

// A few choices side by side, for a setting where you see them all. choose runs with the value of a
// new choice. A choice that is already chosen does nothing. For accessibility they're a radio
// group.
package struct ChoiceButtons<Value: Hashable>: View {
    let model: SettingsModel
    let label: String
    let value: Value
    let choices: [RowChoice<Value>]
    let choose: (Value) -> Void

    package init(
        model: SettingsModel, label: String, value: Value, choices: [RowChoice<Value>],
        choose: @escaping (Value) -> Void
    ) {
        self.model = model
        self.label = label
        self.value = value
        self.choices = choices
        self.choose = choose
    }

    package var body: some View {
        SettingsSegments(
            style: PanelStyle(model), choices: choices, isOn: { $0 == value },
            press: { if $0 != value { choose($0) } }
        )
        .accessibilityRepresentation {
            Picker(label, selection: Binding(get: { value }, set: { choice in choose(choice) })) {
                ForEach(choices, id: \.self) { choice in
                    Text(choice.text).tag(choice.value)
                }
            }
            .pickerStyle(.radioGroup)
        }
    }
}

// A text field whose text saves when its edit ends: at the blur, at Enter, and when the window
// closes. The text to save is the trimmed text (DraftRule). A refused text stays in the field
// with its reason under the row, so nobody has to type it again to put it right. Esc puts the saved
// value back, and so does a Reset of the row.
package struct DraftField: View {
    let model: SettingsModel
    let row: SettingsRowID
    let label: String
    let saved: String
    // The width of the field in layout units.
    let width: Double
    let save: (String) -> TextSave
    // Tells the fields of one row apart that have the same label, as those of two work areas do.
    let key: String

    // The text that the user typed, or nil: the field shows the saved value. A row can be there
    // twice, on its page and as a search result, so the model keeps the text.
    private var draft: DraftText { model.typed(row, key) }

    package init(
        model: SettingsModel, row: SettingsRowID, label: String, saved: String, width: Double,
        key: String = "", save: @escaping (String) -> TextSave
    ) {
        self.model = model
        self.row = row
        self.label = label
        self.saved = saved
        self.width = width
        self.key = key + label
        self.save = save
    }

    package var body: some View {
        let style = PanelStyle(model)
        let (draft, saved) = (draft, saved)
        SettingsTextField(
            style: style, width: width, text: { draft.text ?? saved }, label: label,
            isWrong: draft.isRefused, enabled: !model.isSaving,
            onChange: { draft.text = $0 }, onEnd: commit,
            onEscape: { composing in
                // With nothing typed there's nothing to give up, so Esc closes the window.
                guard !composing, draft.isRefused || draft.text ?? saved != saved else {
                    return false
                }
                giveUp()
                return true
            }
        )
        .onChange(of: model.resets[row]) { showSaved() }
    }

    // The edit ended with the text of the field.
    private func commit(_ text: String) {
        guard let toSave = DraftRule.toSave(text, saved: saved) else {
            giveUp()
            return
        }
        switch save(toSave) {
        case .refused(let reason):
            model.refuse(row, key, reason: reason)
        case .edit(let change):
            draft.refusal = nil
            let saving = model.save(row, change)
            Task {
                let saved = await saving.value
                // A text that the user typed during the save stays.
                guard draft.text == text else { return }
                if saved { showSaved() } else { model.saveFailed(row, key) }
            }
        }
    }

    // The user went back to the saved value, so the reason of a refused text goes too. A reason
    // that another field of the row gave stays.
    private func giveUp() { model.giveUp(row, key) }

    // The field shows the saved value again.
    private func showSaved() {
        draft.clear()
    }
}

// The text that the user typed in a DraftField, or nil while the field shows the saved value. It
// is observable, so the field follows each change, also a change back to the saved value.
@MainActor
@Observable
final class DraftText {
    var text: String?
    // Why the last end of the edit refused the text, which is still in the field.
    var refusal: String?
    var isRefused: Bool { refusal != nil }

    func clear() {
        text = nil
        refusal = nil
    }
}

// The Introduction row of Settings > General: its button asks the Setup dialog to show the
// introduction again. It changes no setting.
package struct IntroRow: View {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    package var body: some View {
        let label = GeneralRow.introduction.rawValue
        SettingRow(model: model, row: .general(.introduction), label: label) {
            Button("Show introduction") { model.showIntroduction() }
                .buttonStyle(SettingsLook.button(PanelStyle(model)))
        }
    }
}

// MARK: - The text field

// A text field of a row, with its surface and its edge: the accent while it has the keyboard, and
// red while it holds a text that wasn't saved. width is in layout units, and nil takes the free
// width.
struct SettingsTextField: View {
    let style: PanelStyle
    let width: Double?
    let text: @MainActor () -> String
    let label: String
    var placeholder = ""
    var isWrong = false
    var enabled = true
    var onChange: (String) -> Void = { _ in }
    var onEnd: (String) -> Void = { _ in }
    var onEnter: (() -> Void)?
    var onEscape: (Bool) -> Bool = { _ in false }
    @State private var hasKeyboard = false

    var body: some View {
        SettingsFieldHost(
            text: text, label: label, placeholder: placeholder, enabled: enabled,
            font: Fonts.look(.name, metrics: style.metrics), onChange: onChange, onEnd: onEnd,
            onEnter: onEnter, onEscape: onEscape, onFocus: { hasKeyboard = $0 }
        )
        .padding(.horizontal, style.points(7))
        .frame(
            width: width.map { style.points($0) }, height: style.points(SettingsLook.fieldHeight)
        )
        .frame(maxWidth: width == nil ? .infinity : nil)
        .fieldShape(style, hasKeyboard: hasKeyboard, isWrong: isWrong)
        .opacity(enabled ? 1 : SettingsLook.off)
    }
}

// The field itself. It is an AppKit text field, so the window can end its edit at once
// before it closes, and can read the composition of an input method at Esc.
// - text gives the text to show. It reads observed values, and the field follows each change of
//   them with Observations, so the field shows the text of now also when SwiftUI does not
//   update the view (for example a change back to the text of its last update). The field
//   never changes the text of an edit with a composition of an input method.
// - onChange gets each change of the text, and onEnd gets the text when the edit ends.
// - Enter calls onEnter. With no onEnter, Enter ends the edit.
// - Esc calls onEscape with true during a composition. True from onEscape: Esc acted, so it goes
//   no further.
// - onFocus gets true when the field takes the keyboard, and false when its edit ends.
struct SettingsFieldHost: NSViewRepresentable {
    var text: @MainActor () -> String
    var label: String
    var placeholder = ""
    var enabled = true
    var font: NSFont
    var onChange: (String) -> Void = { _ in }
    var onEnd: (String) -> Void = { _ in }
    var onEnter: (() -> Void)?
    var onEscape: (Bool) -> Bool = { _ in false }
    var onFocus: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusTellingField(string: text())
        field.onFocus = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onFocus(true)
        }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.textColor = Look.text.nsColor
        field.delegate = context.coordinator
        apply(to: field)
        context.coordinator.follow(field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        apply(to: field)
        Coordinator.show(text(), in: field)
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        coordinator.stop()
    }

    private func apply(to field: NSTextField) {
        field.font = font
        field.isEnabled = enabled
        field.setAccessibilityLabel(label)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Look.faint.nsColor, .font: font])
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsFieldHost
        private var following: Task<Void, Never>?

        init(_ parent: SettingsFieldHost) {
            self.parent = parent
        }

        isolated deinit {
            following?.cancel()
        }

        // Follow the text of the field: each change of an observed value that the text reads
        // shows in the field.
        func follow(_ field: NSTextField) {
            guard following == nil else { return }
            let changes = Observations { [weak self] in self?.parent.text() }
            following = Task { [weak self, weak field] in
                for await text in changes {
                    guard self != nil, let field, let text else { return }
                    Self.show(text, in: field)
                }
            }
        }

        func stop() {
            following?.cancel()
            following = nil
        }

        // Show the text in the field. While the field edits, the field editor holds the text. A
        // composition keeps its text.
        static func show(_ text: String, in field: NSTextField) {
            if let editor = field.currentEditor() as? NSTextView {
                if editor.string != text && !editor.hasMarkedText() { editor.string = text }
            } else if field.stringValue != text {
                field.stringValue = text
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onChange(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onFocus(false)
            parent.onEnd(field.stringValue)
        }

        func control(
            _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
        ) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if let onEnter = parent.onEnter {
                    onEnter()
                } else {
                    control.window?.makeFirstResponder(nil)
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                return parent.onEscape(textView.hasMarkedText())
            default:
                return false
            }
        }
    }
}

// A field that says when it takes the keyboard. The end of its edit is up to its delegate.
final class FocusTellingField: NSTextField {
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        // Not during an update of SwiftUI, which can be what moved the focus here.
        if took { Task { [weak self] in if self?.currentEditor() != nil { self?.onFocus() } } }
        return took
    }
}

extension View {
    // The surface and the edge of what you type in.
    func fieldShape(_ style: PanelStyle, hasKeyboard: Bool, isWrong: Bool = false) -> some View {
        let edge = isWrong ? Look.failed : hasKeyboard ? Look.accent : Look.controlEdge
        return background(Look.field.color)
            .overlay {
                Rectangle().strokeBorder(edge.color, lineWidth: style.points(1))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}
