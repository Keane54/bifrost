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
        await expectEqual(p.model.save(escalation) { $0.escalationMinutes = 500 }.value, false)
        #expect(await p.model.save(flash) { $0.rowFlash = false }.value)
        let reason = SettingsError.refused(.field(.escalationMinutes)).message
        expectEqual(p.model.error(of: escalation), reason)
        #expect(p.model.error(of: flash) == nil)
        expectEqual(p.store.settings.escalationMinutes, 10)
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
        expectEqual(s.store.settings.snapDistance, 12)
        #expect(!s.parts.isOpen)
    }

    // Esc went on to the window, whose close then added what you were giving up.
    @Test(arguments: [
        (SettingsPage.pullRequests, ReviewsSection.folderFieldLabel, "~/.foo"),
        (.pullRequests, ReviewsSection.ignoreFieldLabel, "example/pay"),
        (.sessions, SlashSection.fieldLabel, "/review"),
    ])
    func escGivesUpWhatWouldBeAdded(page: SettingsPage, label: String, text: String) async throws {
        let s = try await ShownSettings(page)
        defer { s.close() }
        let before = s.store.settings
        let field = try #require(await s.field(label))
        let editor = try #require(s.type(text, into: field))
        let escape = #selector(NSResponder.cancelOperation(_:))
        func takesEscape() -> Bool? {
            field.delegate?.control?(field, textView: editor, doCommandBy: escape)
        }
        expectEqual(takesEscape(), true)
        #expect(await waitUntil { editor.string.isEmpty })
        // With nothing typed it's the window's.
        expectEqual(takesEscape(), false)
        #expect(await s.model.saveAndClose())
        expectEqual(s.store.settings, before)
    }

    // Esc puts the saved value back, and with nothing typed it's the window's, which closes.
    @Test func escInAnUnchangedFieldIsTheWindows() async throws {
        let s = try await ShownSettings(.appearance)
        defer { s.close() }
        let field = try #require(await s.field("Terminal font family"))
        let escape = #selector(NSResponder.cancelOperation(_:))
        #expect(s.window.makeFirstResponder(field))
        let editor = try #require(s.window.firstResponder as? NSTextView)
        func takesEscape() -> Bool? {
            field.delegate?.control?(field, textView: editor, doCommandBy: escape)
        }
        expectEqual(takesEscape(), false)
        s.type("Menlo", into: field)
        expectEqual(takesEscape(), true)
        #expect(await waitUntil { editor.string == "SF Mono" })
        expectEqual(takesEscape(), false)
    }

    // A text whose write failed is still in its field, so the field shows that it isn't saved, as
    // one with a refused text does. In a row with two fields that says which one it is.
    @Test func aTextWhoseWriteFailedIsMarked() async throws {
        let s = try await ShownSettings(.appearance)
        defer { s.close() }
        // Nothing can be written over a folder.
        let file = s.parts.folder.url.appending(path: "settings.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let row = SettingsRowID.general(.font)
        let field = try #require(await s.field("Terminal font family"))
        s.type("Menlo", into: field)
        #expect(s.window.makeFirstResponder(s.other))
        #expect(await waitUntil { s.model.refusedField(in: row) == "Terminal font family" })
        let reason = try #require(s.model.error(of: row))
        expectEqual(s.model.errorText(of: row), SettingsModel.notSaved(reason))
        expectEqual(field.stringValue, "Menlo")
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
