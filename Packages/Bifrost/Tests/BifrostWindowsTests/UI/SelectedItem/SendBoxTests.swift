// The send box of Selected Item (docs/behaviour/actions.md, "The send box"): the drafts and the
// sends of SendBoxModel, and the AppKit box: the keys, the focus and the session that it shows. The
// box is in a window that is never ordered front. The sends type into the fake attach of the
// harness.
import AppKit
import BifrostChatTestSupport
import BifrostKeyboard
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// The box on the harness, in a window. The runner focuses this box.
@MainActor
private final class BoxParts {
    let h: ActionsHarness
    let model: SendBoxModel
    let box: SendBoxView
    let window: BifrostWindow

    init(active: [AgentEntry] = [Entry.running(s1), Entry.running(s2)], all: [AgentEntry] = [])
        async throws
    {
        h = try await ActionsHarness(active: active, all: all)
        model = SendBoxModel(runner: h.runner)
        let selection = h.selection
        box = SendBoxView(model: model) { selection.selectedRow?.sessionId }
        window = BifrostWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 120), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let box = box
        h.runner.focusSendBox = { box.takeFocus(for: $0, slash: $1) }
        box.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
        window.contentView?.addSubview(box)
    }

    var field: SendTextView { box.field }

    // What was typed into the chat that opened first, second and so on.
    func typed(_ chat: Int) -> String {
        h.spawner.fakes[chat].written.map { String(decoding: $0, as: UTF8.self) }.joined()
    }

    func failure(_ id: String) -> String? { h.runner.messages.sendFailure(id) }

    // Select the session, and wait until the box shows it.
    func select(_ id: String?) async {
        h.selection.selectedId = id
        await waitUntil { box.sessionId == id }
    }

    func focus() {
        _ = window.makeFirstResponder(field)
    }

    func key(_ id: String, _ mods: Set<USKeyboard.Mod> = []) {
        guard
            let event = USKeyboard.keyEvent(
                down: true, id: id, mods: mods, isRepeat: false, window: window)
        else { return }
        field.keyDown(with: event)
    }

    // Type the text as the input method of a key gives it.
    func type(_ text: String) {
        field.insertText(text, replacementRange: field.selectedRange())
    }

    func close() {
        box.removeFromSuperview()
        window.close()
    }
}

@Suite("the send box", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct SendBoxTests {
    // Each session has its own draft. The draft stays when the selection changes, and the box
    // shows the draft of the selected session.
    @Test func theDraftOfEachSessionStays() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        p.focus()
        p.type("one")
        expectEqual(p.model.draft(s1), "one")
        await p.select(s2)
        expectEqual(p.field.string, "")
        p.focus()
        p.type("two")
        await p.select(s1)
        expectEqual(p.field.string, "one")
        expectEqual(p.model.draft(s2), "two")
        // An empty draft is no draft.
        p.model.setDraft(s2, "")
        expectEqual(p.model.draft(s2), "")
    }

    // A failed send keeps the draft, and its text is the failure of that session until the next
    // change of the draft.
    @Test func aFailedSendKeepsTheDraft() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        p.model.setDraft(s1, "/a\nb")
        await p.model.submit(s1)
        expectEqual(p.model.draft(s1), "/a\nb")
        expectEqual(p.failure(s1), "A slash command has one line.")
        // Only that session has the failure.
        #expect(p.failure(s2) == nil)
        p.model.setDraft(s1, "/a")
        #expect(p.failure(s1) == nil)
        p.model.setDraft(s1, "/a\nb")
        await p.model.submit(s1)
        #expect(p.failure(s1) != nil)
        p.h.runner.messages.closeError()
        #expect(p.failure(s1) == nil)
    }

    // A good send clears the draft. While it runs, the field is read-only. A draft of only white
    // space sends nothing.
    @Test func aGoodSendClearsTheDraft() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        try await p.h.quietChat(s1, shortId: short1)
        p.model.setDraft(s1, "  \n ")
        await p.model.submit(s1)
        #expect(p.h.typed.isEmpty)
        p.model.setDraft(s1, "hello")
        p.model.startSubmit(s1)
        let task = try #require(p.model.lastSubmit)
        await waitUntil { p.model.isSending(s1) }
        await waitUntil { !p.field.isEditable }
        #expect(p.field.isSelectable)
        await p.h.drive(task)
        #expect(p.h.typed.contains("hello"))
        expectEqual(p.model.draft(s1), "")
        #expect(p.failure(s1) == nil)
        await waitUntil { p.field.isEditable && p.field.string == "" }
    }

    // The connection stays open for a second after the text is written. A crash in that time gave
    // the message back, and Enter then sent it again.
    @Test func theDraftGoesOnceTheTextIsWritten() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        p.model.setDraft(s1, "hello")
        p.model.startSubmit(s1)
        let task = try #require(p.model.lastSubmit)
        await waitUntil { p.h.spawner.fakes.count == 1 }
        p.h.spawner.fakes[0].emitData("x")
        // The output has to be quiet, and the Return comes a moment after the text.
        await waitUntil {
            if p.h.typed.hasSuffix("\r") { return true }
            if p.h.inputClock.sleeperCount > 0 {
                p.h.inputClock.advance(by: .milliseconds(100))
            }
            return false
        }
        await waitUntil { p.model.draft(s1) == "" }
        #expect(p.model.isSending(s1))
        await p.h.drive(task)
        #expect(p.failure(s1) == nil)
    }

    // The drafts of two sessions are there after a restart, and a send takes only its own.
    @Test func theDraftsAreThereAfterARestart() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        p.model.setDraft(s1, "hello")
        p.model.setDraft(s2, "later")
        await p.h.unsent.saveNow()
        let file = p.h.folder.url.appending(path: "unsent-text.json")
        let active = [Entry.running(s1), Entry.running(s2)]
        let second = try await ActionsHarness(active: active, unsentFile: file)
        let box = SendBoxModel(runner: second.runner)
        expectEqual(box.draft(s1), "hello")
        expectEqual(box.draft(s2), "later")
        try await second.quietChat(s1, shortId: short1)
        box.startSubmit(s1)
        await second.drive(try #require(box.lastSubmit))
        #expect(second.typed.contains("hello"))
        await second.unsent.saveNow()
        let third = try await ActionsHarness(active: active, unsentFile: file)
        expectEqual(third.unsent.message(s1), "")
        expectEqual(third.unsent.message(s2), "later")
    }

    // Enter sends the draft, Shift+Enter adds a line, and Enter during a composition does not
    // send.
    @Test func enterSendsAndShiftEnterAddsALine() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        try await p.h.quietChat(s1, shortId: short1)
        p.focus()
        p.type("hi")
        p.key("Enter", [.shift])
        p.type("there")
        expectEqual(p.model.draft(s1), "hi\nthere")
        #expect(p.model.lastSubmit == nil)
        p.field.setMarkedText(
            "k", selectedRange: NSRange(location: 1, length: 0),
            replacementRange: p.field.selectedRange())
        #expect(p.field.hasMarkedText())
        p.key("Enter")
        #expect(p.model.lastSubmit == nil)
        p.field.unmarkText()
        p.model.setDraft(s1, "hi\nthere")
        p.field.show("hi\nthere")
        p.key("Enter")
        let task = try #require(p.model.lastSubmit)
        await p.h.drive(task)
        #expect(p.h.typed.contains("hi"))
        #expect(p.h.typed.contains("there"))
        expectEqual(p.model.draft(s1), "")
    }

    // The rule of the field sends Enter with Cmd, Option or Ctrl too.
    // In the window, the key filter takes Cmd+Enter first with the default keys (Open), so only
    // Option+Enter and Ctrl+Enter reach the box there. The test gives the keys to the field. A
    // second Enter in the same turn starts no second send.
    @Test func cmdOptionAndCtrlEnterSendToo() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        try await p.h.quietChat(s1, shortId: short1)
        p.focus()
        for (text, mods) in [("one", USKeyboard.Mod.alt), ("two", .meta), ("three", .ctrl)] {
            p.type(text)
            p.key("Enter", [mods])
            let task = try #require(p.model.lastSubmit)
            p.key("Enter", [mods])
            expectEqual(p.model.lastSubmit, task)
            await p.h.drive(task)
            expectEqual(p.model.draft(s1), "")
            #expect(p.h.typed.contains(text))
        }
    }

    // An Enter in the same turn as a change of the selection sends nothing: the box shows the new
    // session first, and the key goes nowhere.
    @Test func enterInTheTurnOfASelectionChangeSendsNothing() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        p.focus()
        p.type("one")
        p.model.setDraft(s2, "two")
        p.h.selection.selectedId = s2
        p.key("Enter")
        #expect(p.model.lastSubmit == nil)
        #expect(!p.box.hasFocus)
        expectEqual(p.box.sessionId, s2)
        expectEqual(p.field.string, "two")
        expectEqual(p.model.draft(s1), "one")
        expectEqual(p.model.draft(s2), "two")
    }

    // A send runs on: the box can show and edit another session meanwhile. The send counts as
    // running from the key, so the text of its session cannot change in that turn. Its end
    // clears only its own draft.
    @Test func aSelectionChangeWhileASendRuns() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        try await p.h.quietChat(s1, shortId: short1)
        p.focus()
        p.type("hello")
        p.key("Enter")
        let task = try #require(p.model.lastSubmit)
        #expect(p.model.isSending(s1))
        p.type("x")
        expectEqual(p.model.draft(s1), "hello")
        await p.select(s2)
        await waitUntil { p.field.isEditable }
        expectEqual(p.field.string, "")
        p.focus()
        p.type("two")
        await p.h.drive(task)
        expectEqual(p.model.draft(s1), "")
        expectEqual(p.model.draft(s2), "two")
        expectEqual(p.field.string, "two")
        #expect(p.h.typed.contains("hello"))
        #expect(!p.h.typed.contains("two"))
    }

    // The undo of the field forgets the typing of the old session at a change of the session,
    // so an undo never brings back the text of another session. The typing of the new session
    // gets its own undo: an undo removes only that typing.
    @Test func anUndoAfterASessionChangeBringsBackNothing() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        p.focus()
        p.type("abc")
        expectEqual(p.field.undoManager?.canUndo, true)
        await p.select(s2)
        expectEqual(p.field.undoManager?.canUndo, false)
        p.focus()
        p.type("de")
        expectEqual(p.model.draft(s2), "de")
        p.field.undoManager?.undo()
        expectEqual(p.field.string, "")
        expectEqual(p.model.draft(s2), "")
        expectEqual(p.model.draft(s1), "abc")
    }

    // A change of the session gives up the focus at once. A key that comes before the box saw
    // the change does not type into the draft of either session.
    @Test func aSessionChangeTakesTheFocusFromTheSendBox() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        p.focus()
        #expect(p.box.hasFocus)
        // Take control (or a focus in a chat window) selects another session. The key comes in
        // the same turn.
        p.h.selection.selectedId = s2
        p.type("x")
        #expect(!p.box.hasFocus)
        expectEqual(p.model.draft(s1), "")
        expectEqual(p.model.draft(s2), "")
        expectEqual(p.box.sessionId, s2)
        // The follow of the selection also gives up the focus.
        await p.select(s1)
        p.focus()
        await p.select(s2)
        #expect(!p.box.hasFocus)
    }

    // Somebody types on after a permission prompt turned the box off, or after the selection moved.
    // None of their keys is a command, and Esc gives them the plain keys as before.
    @Test(arguments: [false, true])
    func theKeysAfterALostFocusAreNoCommands(selectionMoves: Bool) async throws {
        let p = try await BoxParts()
        defer { p.close() }
        let commands = Recorder<String>()
        let escapes = Recorder<EscapeIntent>()
        let filter = WindowKeyFilter(
            window: p.window, selection: p.h.selection, keys: .defaults,
            sinks: KeySinks(
                run: { commands.record("\($0)") }, hold: { slot, _ in commands.record("\(slot)") },
                escape: { escapes.record($0) }, settingsOnTop: { false }))
        await p.select(s1)
        p.focus()
        p.type("one")
        if selectionMoves {
            await p.select(s2)
        } else {
            await p.h.deps.show([
                Entry.running(s1, status: .waiting, waitingFor: "permission prompt"),
                Entry.running(s2),
            ]) { rows in
                rows.contains { $0.sessionId == s1 && $0.alert.blocksPrompt }
            }
        }
        await waitUntil { !p.box.hasFocus }
        func press(_ id: String) {
            for down in [true, false] {
                guard
                    let event = USKeyboard.keyEvent(
                        down: down, id: id, mods: [], isRepeat: false, window: p.window)
                else { continue }
                p.window.sendEvent(event)
            }
        }
        for id in ["Backspace", "x", "3", "Enter"] { press(id) }
        expectEqual(commands.values, [])
        expectEqual(p.model.draft(s1), "one")
        expectEqual(p.model.draft(s2), "")
        press("Escape")
        expectEqual(escapes.values, [.leaveSendBox])
        withExtendedLifetime(filter) {}
    }

    // A focus is only for the session that the box shows. Run slash command puts "/" in an empty
    // draft, and a draft stays. A box that is off takes no focus and no text.
    @Test func aFocusPreparesTheDraftOfItsSession() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        #expect(p.model.prepareFocus(for: s1, slash: false))
        expectEqual(p.model.draft(s1), "")
        #expect(p.model.prepareFocus(for: s1, slash: true))
        expectEqual(p.model.draft(s1), "/")
        p.model.setDraft(s1, "/re")
        #expect(p.model.prepareFocus(for: s1, slash: true))
        expectEqual(p.model.draft(s1), "/re")
        #expect(!p.model.prepareFocus(for: "gone", slash: true))
        expectEqual(p.model.draft("gone"), "")
    }

    // Run slash command focuses the box at once, with the "/" and the caret at the end of the
    // draft. The box shows the selection of now first, so a focus for a session that the box
    // does not show any more does nothing.
    @Test func runSlashFocusesTheBoxAtOnce() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        p.h.runner.run(.runSlash, s1)
        expectEqual(p.box.sessionId, s1)
        expectEqual(p.field.string, "/")
        #expect(p.box.hasFocus)
        expectEqual(p.field.selectedRange(), NSRange(location: 1, length: 0))
        _ = p.window.makeFirstResponder(nil)
        p.box.takeFocus(for: s2, slash: false)
        #expect(!p.box.hasFocus)
    }

    // The button sends what the key would, and both of them at once are one send.
    @Test func theButtonAndTheKeyAreOneSend() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        try await p.h.quietChat(s1, shortId: short1)
        p.focus()
        p.type("hello")
        p.box.send(for: s1)
        let task = try #require(p.model.lastSubmit)
        p.box.send(for: s1)
        p.key("Enter")
        expectEqual(p.model.lastSubmit, task)
        await p.h.drive(task)
        // The draft went with it, so another press has nothing to send.
        p.box.send(for: s1)
        expectEqual(p.model.lastSubmit, task)
        expectEqual(p.h.typed.components(separatedBy: "hello").count, 2)
        expectEqual(p.model.draft(s1), "")
    }

    // The button was drawn for a session that isn't the selected one any more, before or after the
    // box saw that. Neither of the two gets a message.
    @Test(arguments: [false, true])
    func theButtonOfTheSessionBeforeSendsNothing(boxSawIt: Bool) async throws {
        let p = try await BoxParts()
        defer { p.close() }
        p.model.setDraft(s1, "one")
        p.model.setDraft(s2, "two")
        await p.select(s1)
        if boxSawIt { await p.select(s2) } else { p.h.selection.selectedId = s2 }
        p.box.send(for: s1)
        #expect(p.model.lastSubmit == nil)
        #expect(!p.model.isSending(s1) && !p.model.isSending(s2))
        expectEqual(p.model.draft(s1), "one")
        expectEqual(p.model.draft(s2), "two")
        // The next press is on what shows now.
        p.box.send(for: s2)
        #expect(p.model.isSending(s2) && !p.model.isSending(s1))
    }

    // A question in ordinary words is answered from here. The answer goes to the session that
    // asked, once, although another one gets selected while it's on its way and asks as well.
    @Test func anAnswerGoesToTheSessionThatAsked() async throws {
        let entries = [s1, s2].map { id in
            var entry = Entry.running(id)
            entry.jobState = .blocked
            return entry
        }
        let p = try await BoxParts(active: entries)
        defer { p.close() }
        try await p.h.quietChat(s1, shortId: short1)
        try await p.h.quietChat(s2, shortId: short2)
        expectEqual(p.h.row(s1)?.activity.state, .question)
        await p.select(s1)
        expectEqual(p.model.placeholder(s1), "Answer")
        p.focus()
        p.type("Yes, open it")
        p.key("Enter")
        let task = try #require(p.model.lastSubmit)
        await p.select(s2)
        p.focus()
        p.key("Enter")
        p.box.send(for: s1)
        expectEqual(p.model.lastSubmit, task)
        await p.h.drive(task)
        expectEqual(p.typed(0).components(separatedBy: "Yes, open it").count, 2)
        #expect(!p.typed(1).contains("Yes"))
    }

    // One line at first, then as high as the text up to seven lines, and then it scrolls.
    @Test func theBoxGrowsWithTheText() async throws {
        let p = try await BoxParts()
        defer { p.close() }
        await p.select(s1)
        expectEqual(p.box.look.height, 32)
        p.focus()
        p.type("one")
        expectEqual(p.box.look.height, 32)
        p.key("Enter", [.shift])
        expectEqual(p.box.look.height, 50)
        p.type(String(repeating: "word ", count: 40))
        #expect(p.box.look.height > 50)
        for _ in 0..<20 { p.key("Enter", [.shift]) }
        expectEqual(p.box.look.height, 128)
        await p.select(s2)
        expectEqual(p.box.look.height, 32)
    }

    // The box is off while Send message is off: no focus and no edit, and it says what to do first.
    @Test func theBoxIsOffWhileSendMessageIsOff() async throws {
        let p = try await BoxParts(active: [Entry.running(s1)], all: [Entry.stopped(s2)])
        defer { p.close() }
        await p.select(s1)
        #expect(p.field.isEditable)
        expectEqual(p.field.placeholder, "Send message")
        p.focus()
        await p.select(s2)
        #expect(!p.box.hasFocus)
        await waitUntil { !p.field.isEditable }
        #expect(!p.field.isSelectable)
        _ = p.window.makeFirstResponder(p.field)
        #expect(p.window.firstResponder !== p.field)
        expectEqual(p.field.placeholder, "Resume the session to respond")
        // A submit while the box is off sends nothing and keeps the draft.
        p.model.setDraft(s2, "hello")
        await p.model.submit(s2)
        expectEqual(p.model.draft(s2), "hello")
        #expect(!p.model.isSending(s2))
    }

    // A prompt with choices takes no text, so a message must not go into it.
    @Test func theBoxIsOffWhileAPromptIsOpen() async throws {
        let p = try await BoxParts(active: [
            Entry.running(s1, status: .waiting, waitingFor: "permission prompt")
        ])
        defer { p.close() }
        await p.select(s1)
        #expect(p.model.state(s1).enabled == false)
        expectEqual(p.model.placeholder(s1), "Open the session to respond")
        p.model.setDraft(s1, "hello")
        p.box.send(for: s1)
        #expect(p.model.lastSubmit == nil)
        expectEqual(p.model.draft(s1), "hello")
    }
}
