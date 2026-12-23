import AppKit
import BifrostFoundation
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostSettings

// The text fields of the rows (docs/behaviour/settings.md, "Saving"), and the reason of a refused
// save. The tests with a page show it in a window that is never ordered front.
@MainActor
@Suite("the fields of Settings", .serialized, .testTimeLimit, .tags(.window))
struct SettingsFieldTests {
    // A refused save shows its reason on its row, and on no other row. A good save of the row
    // clears it.
    @Test func aRefusedSaveShowsItsReasonOnItsRow() async throws {
        let p = try await SettingsParts()
        let escalation = SettingsRowID.general(.escalation)
        let flash = SettingsRowID.general(.rowFlash)
        #expect(await p.model.save(escalation) { $0.escalationMinutes = 500 }.value == false)
        #expect(await p.model.save(flash) { $0.rowFlash = false }.value)
        let reason = SettingsError.refused(.field(.escalationMinutes)).message
        #expect(p.model.error(of: escalation) == reason)
        #expect(p.model.error(of: flash) == nil)
        #expect(p.store.settings.escalationMinutes == 10)
        #expect(await p.model.save(escalation) { $0.escalationMinutes = 20 }.value)
        #expect(p.model.error(of: escalation) == nil)
    }

    // The close ends the edit of the focused field, so the typed text saves before it waits, and
    // Settings closes after the save.
    @Test func closingSavesTheTextOfTheFocusedField() async throws {
        let s = try await ShownSettings()
        defer { s.close() }
        let host = Self.snapField(s.model)
        s.host.addSubview(host)
        host.layoutSubtreeIfNeeded()
        let text = try #require(Self.textFields(in: host).first)
        #expect(s.window.makeFirstResponder(text))
        let editor = try #require(s.window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("12", replacementRange: NSRange(location: NSNotFound, length: 0))
        await s.model.saveAndClose()
        #expect(s.store.settings.snapDistance == 12)
        #expect(!s.parts.isOpen)
    }

    // While the close waits, the text fields are off. They are on again after it.
    @Test func theFieldsAreOffWhileTheCloseWaits() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let s = try await ShownSettings(steps: gate.steps)
        defer { s.close() }
        let host = Self.snapField(s.model)
        s.host.addSubview(host)
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.textFields(in: host).first)
        #expect(field.isEnabled)
        s.model.save(.general(.rowFlash)) { $0.rowFlash = false }
        try #require(await gate.waitUntilWriting())
        let save = Task.immediate { await s.model.saveAndClose() }
        #expect(await render(s.host) { !field.isEnabled })
        #expect(s.model.isSaving)
        gate.open()
        _ = await save.value
        #expect(await render(s.host) { field.isEnabled })
    }

    // MARK: - Helpers

    // The field of the snap distance: a whole number saves.
    static func snapField(_ model: SettingsModel) -> NSHostingView<DraftField> {
        let row = SettingsRowID.general(.snap)
        let field = DraftField(model: model, row: row, label: "Snap", saved: "8", width: 64) {
            text in
            guard let number = NumberRow.wholeNumber(text) else { return .refused("No.") }
            return .edit { $0.snapDistance = number }
        }
        let host = NSHostingView(rootView: field)
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 40)
        return host
    }

    static func textFields(in view: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        var next: [NSView] = [view]
        while let item = next.popLast() {
            if let field = item as? NSTextField, field.isEditable { found.append(field) }
            next += item.subviews
        }
        return found
    }
}
