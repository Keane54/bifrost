// The small key rules: the labels of the keys, the parse of a raw chord, the focus zone, the plan
// of Esc and the send key of the send box (docs/behaviour/keys.md).
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard

private func label(_ id: String) -> String {
    keySlot(id).label
}

@Suite("key labels")
struct KeyLabelsTests {
    @Test
    func actionAndArg() {
        expectEqual(label("set-priority.3:mod"), "Set priority 3")
        expectEqual(label("set-priority.0:key"), "Clear the priority")
        expectEqual(label("open-project:mod"), "Open project in the default app")
        expectEqual(label("select-row.4:mod"), "Select row 4")
        expectEqual(label("load-layout.2:mod"), "Load layout 2")
        expectEqual(label("escape:key"), "Open or close Settings, or leave the send box")
        expectEqual(label("dictation:hold"), "Dictation key")
    }

    @Test("a slot label has no trailing dots")
    func noDots() {
        expectEqual(label("send-message:mod"), "Send message")
        expectEqual(label("stop:key"), "Stop session")
    }

    @Test("every slot has a label")
    func eachSlot() {
        for slot in KeySlot.all {
            #expect(!slot.label.isEmpty, "\(slot)")
            #expect(!slot.label.hasSuffix("..."), "\(slot)")
        }
    }
}

// The release of a hold key and the changes of the gate are in the release table
// (KeyRuleTableTests), and the key override is in the override table.
@Suite("raw chord")
struct RawChordTests {
    // A binding text gives a chord: its modifiers and its key.
    @Test
    func rawChordModifiers() {
        expectEqual(Chord("Mod+Shift+M"), Chord([.command, .shift], key: .character("M")))
        expectEqual(Chord("Escape"), Chord(key: .named(.escape)))
        expectEqual(Chord("Mod+Control+1"), Chord([.command, .control], key: .character("1")))
        expectEqual(Chord("Mod+Alt+S"), Chord([.command, .option], key: .character("S")))
        #expect(Chord("bad") == nil)
    }

    @Test
    func rawChordStandard() {
        expectEqual(Chord("shift+tab"), Chord(.shift, key: .named(.tab)))
        expectEqual(Chord("Cmd+/"), Chord(.command, key: .character("/")))
        #expect(Chord("") == nil)
    }
}

@Suite("focus zone")
struct FocusZoneTests {
    @Test("a modal wins over a chat in the focus zone")
    func modalFirst() {
        expectEqual(FocusZone(FocusTarget(kind: .text, inModal: true, chatSession: "S1")), .modal)
        expectEqual(FocusZone(FocusTarget(kind: .other, inModal: true)), .modal)
    }

    @Test("the terminal text area is the chat zone")
    func chat() {
        expectEqual(FocusZone(FocusTarget(kind: .text, chatSession: "S1")), .chat)
    }

    @Test("the key recorder is the modal zone")
    func recorder() {
        expectEqual(FocusZone(FocusTarget(kind: .control, inKeyRecorder: true)), .modal)
    }

    // The app classifies the AppKit view (text view, control, other view) before it makes the
    // FocusTarget. So the test checks the kinds.
    @Test("the focus zone can be send box, text, control or other")
    func zones() {
        expectEqual(FocusZone(FocusTarget(kind: .text, inSendBox: true)), .sendBox)
        expectEqual(FocusZone(FocusTarget(kind: .text)), .text)
        expectEqual(FocusZone(FocusTarget(kind: .control)), .control)
        expectEqual(FocusZone(FocusTarget(kind: .other)), .other)
        expectEqual(FocusZone(nil), .other)
    }

    private let rows = ["S1", "S2"]

    @Test("focus in a chat window selects its session")
    func selects() {
        expectEqual(
            FocusChange(FocusTarget(kind: .text, chatSession: "S1"), selectedId: "S2", rows: rows),
            FocusChange(select: "S1", clearGate: false))
        expectEqual(
            FocusChange(FocusTarget(kind: .text, chatSession: "S1"), selectedId: nil, rows: rows),
            FocusChange(select: "S1", clearGate: false))
    }

    @Test("focus in the chat of the selected or an unknown session selects nothing")
    func selectsNothing() {
        #expect(
            FocusChange(FocusTarget(kind: .text, chatSession: "S1"), selectedId: "S1", rows: rows)
                .select == nil)
        #expect(
            FocusChange(FocusTarget(kind: .text, chatSession: "S9"), selectedId: "S2", rows: rows)
                .select == nil)
        #expect(
            FocusChange(FocusTarget(kind: .text, chatSession: ""), selectedId: "S2", rows: rows)
                .select == nil)
    }

    @Test("focus outside a chat window selects nothing")
    func outside() {
        expectEqual(
            FocusChange(FocusTarget(kind: .text, inSendBox: true), selectedId: "S2", rows: rows),
            FocusChange(select: nil, clearGate: false))
        expectEqual(
            FocusChange(nil, selectedId: "S2", rows: rows),
            FocusChange(select: nil, clearGate: false))
    }

    @Test("focus on the key recorder clears the hold gate")
    func recorderClears() {
        expectEqual(
            FocusChange(
                FocusTarget(kind: .control, inKeyRecorder: true), selectedId: "S2", rows: rows),
            FocusChange(select: nil, clearGate: true))
    }
}

// The plan of Esc (docs/behaviour/keys.md, "Escape"). settingsOnTop is true when Settings is the
// active panel of the top frame that is not minimised.
@Suite("key plan for Escape")
struct EscapeTests {
    @Test("the send box keeps its own Esc")
    func leaves() {
        expectEqual(EscapeIntent(zone: .sendBox, settingsOnTop: false), .leaveSendBox)
        expectEqual(EscapeIntent(zone: .sendBox, settingsOnTop: true), .leaveSendBox)
    }

    // The selection is app state. EscapeIntent does not read it, so the intent is the same for
    // each selection.
    @Test("Esc opens Settings and keeps the selection")
    func opens() {
        expectEqual(EscapeIntent(zone: .other, settingsOnTop: false), .openSettings)
        expectEqual(EscapeIntent(zone: .control, settingsOnTop: false), .openSettings)
    }

    @Test("Esc closes Settings when it is the active panel of the top frame")
    func closes() {
        expectEqual(EscapeIntent(zone: .other, settingsOnTop: true), .closeSettings)
        expectEqual(EscapeIntent(zone: .control, settingsOnTop: true), .closeSettings)
    }

    // Settings under another frame, Settings as a back tab and a minimised Settings frame all
    // give settingsOnTop false. The app computes it.
    @Test
    func bringsToFront() {
        expectEqual(EscapeIntent(zone: .other, settingsOnTop: false), .openSettings)
    }

    @Test("Esc does nothing when another handler took the key")
    func handled() {
        #expect(EscapeIntent(zone: .other, escapeHandled: true, settingsOnTop: false) == .none)
        #expect(EscapeIntent(zone: .other, escapeHandled: true, settingsOnTop: true) == .none)
        // The send box still loses the focus.
        expectEqual(
            EscapeIntent(zone: .sendBox, escapeHandled: true, settingsOnTop: false), .leaveSendBox
        )
    }

    @Test("a held Esc does not toggle Settings again")
    func repeats() {
        #expect(EscapeIntent(zone: .other, isRepeat: true, settingsOnTop: false) == .none)
        #expect(EscapeIntent(zone: .other, isRepeat: true, settingsOnTop: true) == .none)
        expectEqual(
            EscapeIntent(zone: .other, isRepeat: false, settingsOnTop: false), .openSettings)
        // A repeat in the send box still leaves it. That has no effect after the first key down.
        expectEqual(
            EscapeIntent(zone: .sendBox, isRepeat: true, settingsOnTop: false), .leaveSendBox)
    }

    @Test("Esc does nothing in a chat window, text field, dialog, menu or the key recorder")
    func otherZones() {
        for zone in [FocusZone.chat, .text, .modal] {
            #expect(EscapeIntent(zone: zone, settingsOnTop: false) == .none, "\(zone)")
            #expect(EscapeIntent(zone: zone, settingsOnTop: true) == .none, "\(zone)")
        }
    }
}

@Suite("send key")
struct IsSendKeyTests {
    @Test("Enter sends, Shift+Enter and composition do not")
    func sendKey() {
        let enter = KeyCode(.enter)
        #expect(KeyEvent(keyCode: enter, characters: "\r").isSendKey)
        #expect(KeyEvent(keyCode: KeyCode(rawValue: 76), characters: "\u{3}").isSendKey)
        #expect(!KeyEvent(keyCode: enter, modifiers: .shift).isSendKey)
        #expect(!KeyEvent(keyCode: enter, isComposing: true).isSendKey)
        #expect(!KeyEvent(keyCode: KeyCode(rawValue: 0), characters: "a").isSendKey)
    }
}
