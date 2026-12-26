import AppKit
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostKeyboard
@testable import BifrostSessions
@testable import BifrostSettings
import BifrostWindows

// The keys in Settings (docs/behaviour/keys.md, "Changing a key"): the key recorder on a line, the
// refusals of a recorded key, Clear, Reset and Reset all keys, and the error of a failed save. The
// tests that show views use a window that is never ordered front, with no window key filter, so the
// recorder takes the keys that it has the focus for.
@MainActor
@Suite("Settings > Keyboard", .serialized, .testTimeLimit, .tags(.window))
struct KeysSectionTests {
    // A key shows with the modifier symbols in the order of the macOS menus (Chord.shown), or
    // "No key" for Off.
    @Test func aKeyShowsAsTheMenusWriteIt() async throws {
        let keys = KeyMap(stored: nil)
        expectEqual(KeysSection.keyText(keys[keySlot("new-session:mod")]), "⌘ N")
        expectEqual(KeysSection.keyText(keys[.dictation]), "␣")
        expectEqual(KeysSection.keyText(.off), "No key")
        expectEqual(KeysSection.prompt, "Press the new shortcut. Esc or Backspace cancels.")
    }

    // Change starts the recorder on the row, and the recorder takes the focus. A refused key
    // shows its reason and the recording goes on. A good key of Close Panel saves only that slot,
    // the recording ends. The key of a menu slot changed, so the shell
    // builds the menu again, and the menu shows the new key.
    @Test func aRecordedKeySavesAndTheMenuShowsIt() async throws {
        let s = try await ShownSettings(.keyboard)
        defer { s.close() }
        let before = s.store.settings
        let section = KeysSection(model: s.model)
        section.startRecording(.closePanel)
        #expect(await render(s.host) { s.window.firstResponder is KeyRecorderView })
        let recorder = try #require(s.recorder)
        #expect(recorder.isRecording)
        // Cmd+L is the key of Event log.
        #expect(s.window.performKeyEquivalent(with: try #require(s.key("l", [.meta]))))
        expectEqual(s.model.recording?.refusal, "Event log already uses this key.")
        #expect(recorder.isRecording)
        expectEqual(s.store.settings, before)
        #expect(s.window.performKeyEquivalent(with: try #require(s.key("k", [.meta, .shift]))))
        #expect(await waitUntil { s.store.settings.keys == ["close-panel:mod": "Mod+Shift+K"] })
        #expect(!recorder.isRecording)
        #expect(s.model.recording == nil)
        #expect(await render(s.host) { s.recorder == nil })
        expectEqual(Self.keyText(of: .closePanel, s.model), "⇧ ⌘ K")
        expectEqual(Self.changed(s.model), [.closePanel])
        let after = s.store.settings
        expectEqual(SettingsEffects.effects(before, after), [.menu])
        let menu = MenuModel.make(appName: "Bifrost", keys: KeyMap(stored: after.keys))
        let items = menu.menus.flatMap(\.entries).compactMap { entry -> MenuItemModel? in
            guard case .item(let item) = entry else { return nil }
            return item
        }
        expectEqual(items.first { $0.action == .closePanel }?.key, chord("Mod+Shift+K"))
        #expect(s.model.error(of: KeysSection.row) == nil)
    }

    // A conflict names the action of the other slot. Nothing saves.
    @Test func aConflictShowsTheNameOfTheOtherAction() async throws {
        let p = try await SettingsParts()
        let section = KeysSection(model: p.model)
        let open = keySlot("open:mod")
        section.startRecording(open)
        #expect(section.record(commandKey("N"), for: open) == nil)
        expectEqual(
            p.model.recording,
            SettingsModel.Recording(
                slot: open, refusal: "New session already uses this key.",
                conflict: keySlot("new-session:mod")))
        #expect(p.store.settings.keys == nil)
        // A new recording starts with no reason.
        section.startRecording(keySlot("copy-id:mod"))
        expectEqual(p.model.recording, SettingsModel.Recording(slot: keySlot("copy-id:mod")))
    }

    // A dead key such as Option+E types a character, and the space bar is only for the
    // dictation key: the recorder refuses both with their reasons, and the recording goes on.
    // Esc then ends the recording with no change.
    @Test func aKeyThatTypesACharacterIsRefused() async throws {
        let s = try await ShownSettings(.keyboard)
        defer { s.close() }
        let open = keySlot("open:key")
        KeysSection(model: s.model).startRecording(open)
        #expect(await render(s.host) { s.window.firstResponder is KeyRecorderView })
        s.window.sendEvent(try #require(s.key("e", [.alt])))
        expectEqual(s.model.recording?.refusal, "That key types a character. Try another one.")
        s.window.sendEvent(try #require(s.key("Space")))
        expectEqual(
            s.model.recording?.refusal, "The space bar can't be a shortcut. Try another one.")
        expectEqual(s.model.recording?.slot, open)
        s.window.sendEvent(try #require(s.key("Escape")))
        #expect(s.model.recording == nil)
        #expect(await render(s.host) { s.recorder == nil })
        #expect(s.store.settings.keys == nil)
    }

    // Change on another row moves the recorder to that row: the first recording ends, and the
    // new recorder has the focus.
    @Test func changeOnAnotherRowMovesTheRecorder() async throws {
        let s = try await ShownSettings(.keyboard)
        defer { s.close() }
        let section = KeysSection(model: s.model)
        section.startRecording(keySlot("open:key"))
        #expect(await render(s.host) { s.window.firstResponder is KeyRecorderView })
        let first = try #require(s.recorder)
        section.startRecording(keySlot("rename:key"))
        #expect(await render(s.host) { s.recorder !== first && s.recorder?.isRecording == true })
        #expect(!first.isRecording)
        expectEqual(s.model.recording?.slot, keySlot("rename:key"))
        #expect(s.window.firstResponder === s.recorder)
        s.window.sendEvent(try #require(s.key("y")))
        #expect(await waitUntil { s.store.settings.keys == ["rename:key": "Y"] })
    }

    // A click on the prompt while the recorder records goes to a view of SwiftUI that does not
    // take the focus. So the recorder keeps the focus, and the recording goes on.
    @Test func aClickOnThePromptKeepsTheRecording() async throws {
        let s = try await ShownSettings(.keyboard)
        defer { s.close() }
        // The first row, so the prompt shows in the scroll area of the page.
        let first = try #require(KeySlot.all.first)
        KeysSection(model: s.model).startRecording(first)
        #expect(await render(s.host) { s.window.firstResponder is KeyRecorderView })
        let recorder = try #require(s.recorder)
        let middle = NSPoint(x: recorder.bounds.midX, y: recorder.bounds.midY)
        let point = recorder.convert(middle, to: nil)
        let hit = try #require(s.window.contentView?.hitTest(point))
        #expect(hit.isDescendant(of: s.host))
        #expect(!hit.acceptsFirstResponder)
        try click(s.window, at: point)
        #expect(recorder.isRecording)
        #expect(s.window.firstResponder === recorder)
        expectEqual(s.model.recording?.slot, first)
    }

    // While the close waits, recording and Reset all keys are off: a key or an answer could save
    // after Settings closed.
    @Test func recordingAndResetAllKeysAreOffWhileTheCloseWaits() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let p = try await SettingsParts(steps: gate.steps)
        let section = KeysSection(model: p.model)
        p.model.links.confirm = { _ in true }
        #expect(section.canChange && section.canResetAll)
        let held = p.model.save(.general(.rowFlash)) { $0.rowFlash = false }
        try #require(await gate.waitUntilWriting())
        let save = Task.immediate { await p.model.saveAndClose() }
        #expect(p.model.isSaving)
        #expect(!section.canChange && !section.canResetAll)
        gate.open()
        #expect(await held.value)
        #expect(await save.value)
        #expect(section.canChange && section.canResetAll)
        #expect(!p.isOpen)
    }

    // With no confirm dialog, Reset all keys is off, and a reset changes nothing: the build has
    // no button that does nothing. The dialog turns it on.
    @Test func resetAllKeysIsOffWithNoConfirmDialog() async throws {
        let p = try await SettingsParts()
        let section = KeysSection(model: p.model)
        #expect(await section.clear(keySlot("open:key")).value)
        let changed = p.store.settings.keys
        #expect(p.model.links.confirm == nil)
        #expect(section.canChange)
        #expect(!section.canResetAll)
        await expectEqual(section.resetAll(), false)
        expectEqual(p.store.settings.keys, changed)
        p.model.links.confirm = { _ in false }
        #expect(section.canResetAll)
    }

    // Reset all keys asks first. With no confirm nothing changes. After the confirm each key is
    // its default, and the keys are an empty map.
    @Test func resetAllKeysAsksFirstAndSavesAnEmptyMap() async throws {
        let p = try await SettingsParts()
        let section = KeysSection(model: p.model)
        let open = keySlot("open:key")
        #expect(await section.clear(open).value)
        await expectEqual(section.record(commandKey("K"), for: keySlot("copy-id:mod"))?.value, true)
        let changed: JSONValue = ["open:key": .null, "copy-id:mod": "Mod+K"]
        expectEqual(p.store.settings.keys, changed)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return false }
        await expectEqual(section.resetAll(), false)
        expectEqual(asked.texts, [KeysSection.resetAllConfirm])
        expectEqual(KeysSection.resetAllConfirm.title, "Reset all keys")
        let body = "This puts every key back to its Bifrost default."
        expectEqual(KeysSection.resetAllConfirm.body, body)
        expectEqual(KeysSection.resetAllConfirm.confirm, "Reset all keys")
        expectEqual(p.store.settings.keys, changed)
        p.model.links.confirm = { asked.texts.append($0); return true }
        #expect(await section.resetAll())
        expectEqual(asked.texts.count, 2)
        expectEqual(p.store.settings.keys, [:])
        expectEqual(KeyMap(stored: p.store.settings.keys), .defaults)
        #expect(Self.changed(p.model).isEmpty)
    }

    // Reset all keys and the Reset of a row keep the entries that this version cannot read: a
    // slot of a later version and a key that a later version wrote. The row of such a key shows
    // the default key, so its Reset changes nothing. Clear and Reset change only their slot.
    @Test func theKeysOfALaterVersionStay() async throws {
        let p = try await SettingsParts()
        let later: JSONValue = ["future:mod": "Mod+J", "open:mod": "Hyper+K"]
        #expect(await p.model.save(KeysSection.row) { $0.keys = later }.value)
        let section = KeysSection(model: p.model)
        let open = keySlot("open:mod")
        #expect(Self.changed(p.model).isEmpty)
        #expect(await section.reset(open).value)
        expectEqual(p.store.settings.keys, later)
        let rename = keySlot("rename:key")
        #expect(await section.clear(rename).value)
        let cleared: JSONValue = ["future:mod": "Mod+J", "open:mod": "Hyper+K", "rename:key": .null]
        expectEqual(p.store.settings.keys, cleared)
        #expect(await section.reset(rename).value)
        expectEqual(p.store.settings.keys, later)
        p.model.links.confirm = { _ in true }
        #expect(await section.resetAll())
        expectEqual(p.store.settings.keys, later)
    }

    // The error of a failed key save shows on the line of its slot, and the error of Reset all keys
    // at the top. Settings stays open with either.
    @Test func aFailedKeySaveKeepsSettingsOpen() async throws {
        let writes = FailingWrites()
        let p = try await SettingsParts(steps: writes.steps)
        let open = keySlot("open:key")
        #expect(await KeysSection(model: p.model).clear(open).value)
        writes.fail()
        await expectEqual(KeysSection(model: p.model).reset(open).value, false)
        #expect(p.model.error(of: KeysSection.row) != nil)
        expectEqual(p.model.keyErrorSlot, open)
        await expectEqual(p.model.saveAndClose(), false)
        #expect(p.isOpen)
        p.model.links.confirm = { _ in true }
        await expectEqual(KeysSection(model: p.model).resetAll(), false)
        #expect(p.model.error(of: KeysSection.row) != nil)
        #expect(p.model.keyErrorSlot == nil)
    }

    // MARK: - Helpers

    // The texts that the confirm closure of a test got.
    @MainActor
    private final class Asked {
        var texts: [ConfirmText] = []
    }

    private static func keyText(of slot: KeySlot, _ model: SettingsModel) -> String {
        KeysSection.keyText(KeyMap(stored: model.store.settings.keys)[slot])
    }

    // The slots whose key isn't the default.
    private static func changed(_ model: SettingsModel) -> [KeySlot] {
        let changes = KeyChanges(stored: model.store.settings.keys)
        return KeySlot.all.filter { changes[$0] != nil }
    }

    // The steps of a safe write whose sync fails with an I/O error after fail().
    private final class FailingWrites: Sendable {
        private let failing = Mutex(false)

        func fail() { failing.withLock { $0 = true } }

        var steps: WriteSteps {
            WriteSteps(
                sync: { [self] handle in
                    if failing.withLock({ $0 }) { throw POSIXError(.EIO) }
                    try WriteSteps.system.sync(handle)
                }, rename: WriteSteps.system.rename)
        }
    }

    // A click of the left button at the point of the window: the down, then the up.
    private func click(_ window: NSWindow, at point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    // The key down of a letter of a US keyboard with Cmd.
    private func commandKey(_ letter: Character) -> KeyEvent {
        KeyEvent(
            keyCode: KeyCode(us: letter) ?? KeyCode(.space),
            characters: String(letter).lowercased(), modifiers: .command)
    }
}
