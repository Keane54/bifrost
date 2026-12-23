// Changing a key in Settings > Keyboard (docs/behaviour/keys.md, "Changing a key"). The table draws
// the lines (KeyTableView), and what a click does is here.
//
// Each save of a key goes through the model (SettingsModel.save) as one row of the save tracker
// (row), so they share one error. It shows on the line of the slot of the last save
// (SettingsModel.keyErrorSlot), and at the top of the page after Reset all keys.
//
// A save of a key edits the newest keys of the store, and only the changed slot gets a new entry
// (KeyChanges.stored(keeping:)). So each other entry stays, also an entry that this version
// cannot read. The line of a slot whose entry this version cannot read shows the default key, and
// a Reset of it changes nothing. Reset all keys keeps those entries too
// (KeyEditor.resetAll(keeping:)).
//
// The recorder (KeyRecorderView) shows only under the line that records (SettingsModel
// .recording). The state is set first, then the recorder joins the window and starts. A click on
// another key moves the state there: the old recorder leaves the window and ends, and a new one
// starts. A recorded key goes through KeyEditor.checkRecorded against the keys of store.settings. A
// refused key shows its reason under the prompt and the recording goes on. A good key saves, and
// the recorder ends.
import AppKit
import BifrostKeyboard
import BifrostLook
import BifrostSessions
import SwiftUI

@MainActor
package struct KeysSection {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    // The one row of the save tracker for the saves of the keys.
    nonisolated package static let row = SettingsRowID(.keys, "keys")

    nonisolated package static let prompt = "Press the new shortcut. Esc or Backspace cancels."
    nonisolated package static let noKey = "No key"
    nonisolated package static let resetAllConfirm = ConfirmText(
        title: "Reset all keys", body: "This puts every key back to its Bifrost default.",
        confirm: "Reset all keys")

    // The text of the key of a row: the modifier symbols in the order of the macOS menus, then
    // the key, with a space between the parts (Chord.shown), or "No key" for Off.
    package static func keyText(_ binding: KeyBinding) -> String {
        binding.chord?.shown ?? noKey
    }

    // Recording and Reset all keys are off while the close waits for the saves, as a key or an
    // answer could then save after Settings closed.
    package var canChange: Bool { !model.isSaving }

    // Reset all keys asks first, so it is off while the model has no confirm dialog
    // (SettingsLinks.confirm), and while the close waits.
    package var canResetAll: Bool { canChange && model.links.confirm != nil }

    // MARK: - The changes

    // The recorder starts on the line of the slot. The refusal of an earlier key goes.
    package func startRecording(_ slot: KeySlot) {
        model.recording = SettingsModel.Recording(slot: slot)
    }

    // A key that the recorder of the slot recorded. It is checked against the keys of
    // store.settings. A refused key gives its reason and no save. nil: the key is refused.
    @discardableResult
    package func record(_ event: KeyEvent, for slot: KeySlot) -> Task<Bool, Never>? {
        let old = KeyMap(stored: model.store.settings.keys)
        switch KeyEditor.checkRecorded(event, slot: slot, old: old) {
        case .failure(let refusal):
            setRefusal(refusal, of: slot)
            return nil
        case .success(let chord):
            setRefusal(nil, of: slot)
            return save(slot) { $0.set(.chord(chord), for: slot) }
        }
    }

    // The recording of the slot ended. A recording of another slot that started since then
    // stays.
    package func recordingEnded(_ slot: KeySlot) {
        guard model.recording?.slot == slot else { return }
        model.recording = nil
    }

    // The refusal of the last key of the recording of the slot. A recording of another slot keeps
    // its own refusal.
    private func setRefusal(_ refusal: RecordRefusal?, of slot: KeySlot) {
        guard model.recording?.slot == slot else { return }
        var conflict: KeySlot?
        if case .binding(.conflict(let other)) = refusal { conflict = other }
        model.recording = SettingsModel.Recording(
            slot: slot, refusal: refusal?.message, conflict: conflict)
    }

    // Clear: the slot has no key.
    @discardableResult
    package func clear(_ slot: KeySlot) -> Task<Bool, Never> {
        save(slot) { $0.set(.off, for: slot) }
    }

    // Reset: the slot gets its default key again.
    @discardableResult
    package func reset(_ slot: KeySlot) -> Task<Bool, Never> {
        save(slot) { $0.reset(slot) }
    }

    // Reset all keys: after the user confirms, each slot gets its default key. True when the
    // reset saved. False with no confirm dialog, when the user did not confirm, or when the save
    // failed.
    package func resetAll() async -> Bool {
        guard let confirm = model.links.confirm, await confirm(Self.resetAllConfirm) else {
            return false
        }
        model.keyErrorSlot = nil
        return await model.save(Self.row) { $0.keys = KeyEditor.resetAll(keeping: $0.keys) }.value
    }

    // Save a change of the keys of the slot. The change edits the newest keys. A change that
    // gives the keys that the settings have already changes nothing, so the store writes
    // nothing.
    private func save(
        _ slot: KeySlot, _ change: @escaping (inout KeyChanges) -> Void
    ) -> Task<Bool, Never> {
        model.keyErrorSlot = slot
        return model.save(Self.row) { settings in
            let before = KeyChanges(stored: settings.keys)
            var after = before
            change(&after)
            guard after != before else { return }
            settings.keys = after.stored(keeping: settings.keys)
        }
    }

    // MARK: - The view

    // The prompt of the row that records, with the recorder behind it, and the reason of the last
    // refused key.
    func prompt(_ slot: KeySlot, _ style: PanelStyle) -> some View {
        VStack(alignment: .leading, spacing: style.points(4)) {
            Text(Self.prompt)
                .noteText(style, Look.text)
                .padding(.horizontal, style.points(8))
                .padding(.vertical, style.points(4))
                .overlay {
                    Rectangle()
                        .strokeBorder(Look.accent.color, lineWidth: style.points(1))
                        .accessibilityHidden(true)
                }
                .background(
                    RecorderBox(
                        onKey: { event, recorder in
                            if record(event, for: slot) != nil { recorder.cancel() }
                        },
                        onEnd: { recordingEnded(slot) }))
            if let refusal = model.recording?.refusal {
                SignedNote(style: style, text: refusal)
            }
        }
        .pageSides(style)
        .padding(.bottom, style.points(6))
    }
}

// The key recorder of the row that records. It starts when it joins the window. onKey gets each
// recorded key with the recorder, so the section can end the recording after a good key.
private struct RecorderBox: NSViewRepresentable {
    let onKey: (KeyEvent, KeyRecorderView) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> KeyRecorderView {
        let recorder = KeyRecorderView(frame: .zero)
        recorder.beginsInWindow = true
        apply(to: recorder)
        return recorder
    }

    func updateNSView(_ recorder: KeyRecorderView, context: Context) {
        apply(to: recorder)
    }

    private func apply(to recorder: KeyRecorderView) {
        recorder.onKey = { [weak recorder, onKey] event in
            guard let recorder else { return }
            onKey(event, recorder)
        }
        recorder.onEnd = onEnd
    }
}
