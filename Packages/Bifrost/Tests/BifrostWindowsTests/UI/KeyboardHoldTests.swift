// The one rule for the keyboard (docs/behaviour/keys.md, "Who may move the keyboard"): what ends
// late never takes it from somebody who's typing, unless they asked and pressed nothing since.
// TrustPanelsTests has the trust panel, and SendBoxTests the send box.
import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostWindows

// Somebody who types: a text view in a window that is never ordered front.
@MainActor
final class Typist {
    let window: BifrostWindow
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))

    init() {
        UITestApp.prepare()
        window = BifrostWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(text)
    }

    var hasKeyboard: Bool { window.firstResponder === text }

    // Go to the text and press a key there.
    func type() {
        _ = window.makeFirstResponder(text)
        press()
    }

    func press() {
        guard
            let event = USKeyboard.keyEvent(
                down: true, id: "a", mods: [], isRepeat: false, window: window)
        else {
            Issue.record("There's no key event.")
            return
        }
        window.sendEvent(event)
    }
}

@Suite("who may move the keyboard", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct KeyboardHoldTests {
    @Test func theKeyboardStaysOnlyWithSomebodyWhoTypedSinceTheyAsked() {
        let typist = Typist()
        let keyboard = KeyboardHold()
        // With no window, nobody types.
        #expect(!keyboard.stays(since: nil))
        keyboard.window = typist.window
        // The keyboard is in no text.
        #expect(!keyboard.stays(since: nil))
        typist.type()
        #expect(keyboard.stays(since: nil))
        // They asked from the text they typed in, and wait.
        let asked = keyboard.ask()
        #expect(!keyboard.stays(since: asked))
        typist.press()
        #expect(keyboard.stays(since: asked))
        // They typed, and then left the text.
        _ = typist.window.makeFirstResponder(nil)
        #expect(!keyboard.stays(since: asked))
    }

    // A start of a New session with a chat of s1 in front. With typing, the end leaves the frame,
    // the selection and the keyboard alone, and the chat is there behind.
    @Test(arguments: [false, true])
    func theEndOfAStartLeavesSomebodyWhoTypes(typing: Bool) async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let typist = Typist()
        h.runner.keyboard.window = typist.window
        h.calls.answerClaude { _ in startedOutput }
        h.layout.openChat(s1)
        h.selection.selectedId = s1
        let first = try #require(h.layout.layout.focusedFrame?.id)
        _ = typist.window.makeFirstResponder(typist.text)
        try await h.runner.starter.beginSession(newSpec())
        if typing { typist.type() }
        h.deps.lists.active = [Entry.running(s1), Entry.running(newId, pid: 5151)]
        await h.deps.poll()
        await h.settle()
        #expect(h.chatOpen(newId))
        #expect(typist.hasKeyboard)
        expectEqual(h.selection.selectedId, typing ? s1 : newId)
        expectEqual(h.layout.layout.focusedFrame?.id == first, typing)
    }

    // Nobody asked for the start of a module, so typing alone is enough.
    @Test func aStartOfAModuleLeavesSomebodyWhoTypes() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let typist = Typist()
        h.runner.keyboard.window = typist.window
        h.calls.answerClaude { _ in startedOutput }
        h.layout.openChat(s1)
        h.selection.selectedId = s1
        typist.type()
        h.deps.lists.active = [Entry.running(s1), Entry.running(newId, pid: 5151)]
        try await expectEqual(h.runner.starter.startAndOpen(newSpec()), newId)
        #expect(h.chatOpen(newId))
        expectEqual(h.selection.selectedId, s1)
        expectEqual(h.layout.layout.focusedFrame?.active.text, "chat:\(s1)")
    }

    // The Selected Item panel shows why a start failed, on top of the chat but without its focus.
    @Test func aFailedStartShowsItsReasonWithoutTheKeyboard() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let typist = Typist()
        h.runner.keyboard.window = typist.window
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "boom") }
        h.calls.hold(gate)
        h.layout.openChat(s1)
        try await h.runner.starter.beginSession(newSpec())
        typist.type()
        gate.openAll()
        await h.settle()
        expectEqual(h.layout.layout.frames.last?.active, .selectedItem)
        expectEqual(h.layout.layout.focusedFrame?.active.text, "chat:\(s1)")
    }

    // A Resume opens its chat behind the one somebody went on typing in.
    @Test func theEndOfAResumeLeavesSomebodyWhoTypes() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s2)], all: [Entry.stopped(s1)])
        let typist = Typist()
        h.runner.keyboard.window = typist.window
        h.layout.openChat(s2)
        h.runner.run(.resume, s1)
        await waitUntil { h.calls.claudeRuns.count == 1 }
        typist.type()
        await h.deps.show([Entry.running(s2), Entry.running(s1, pid: 6161)]) { rows in
            rows.contains { $0.sessionId == s1 && $0.kind == .owned && $0.pid == 6161 }
        }
        await h.settle()
        #expect(h.chatOpen(s1))
        expectEqual(h.layout.layout.focusedFrame?.active.text, "chat:\(s2)")
    }

    // Delete's question comes after its check for unmerged work. It leaves the keyboard with
    // somebody who went on typing, takes it at a click, and gives it back at its close.
    @Test(arguments: [false, true])
    func theQuestionOfADeleteLeavesSomebodyWhoTypes(typing: Bool) async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, cwd: wt)])
        let typist = Typist()
        h.runner.keyboard.window = typist.window
        typist.window.contentView?.addSubview(h.dialogs.view)
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.answerGit(worktreeGit)
        h.calls.holdGit(gate)
        typist.type()
        h.runner.run(.delete, s1)
        await gate.waitUntilHolding()
        if typing { typist.press() }
        gate.openAll()
        let model = try await h.confirmation()
        expectEqual(typist.hasKeyboard, typing)
        expectEqual(typist.window.dialogIsOpen, !typing)
        if typing {
            typist.press()
            #expect(typist.hasKeyboard)
            // As a click on the dialog does.
            #expect(typist.window.makeFirstResponder(h.dialogs.view))
            #expect(typist.window.dialogIsOpen)
            #expect(typist.window.makeFirstResponder(typist.text))
            #expect(!typist.hasKeyboard)
        }
        model.cancel()
        await h.settle()
        #expect(typist.hasKeyboard)
        #expect(!typist.window.dialogIsOpen)
    }

    // Somebody who never clicked the question keeps the keyboard, and the window is as before.
    @Test func aQuestionThatGoesWithoutAClickLeavesTheKeyboard() async throws {
        let h = try await ActionsHarness()
        let typist = Typist()
        typist.window.contentView?.addSubview(h.dialogs.view)
        typist.type()
        let text = ConfirmText(title: "Delete session", body: "b", confirm: "Delete")
        let ask = Task {
            await h.dialogs.confirm(text, takesKeyboard: false, openFolder: nil, onBusy: {})
        }
        try await h.confirmation().cancel()
        await expectEqual(ask.value, false)
        #expect(typist.hasKeyboard)
        #expect(typist.window.makeFirstResponder(nil))
        #expect(typist.window.makeFirstResponder(typist.text))
        #expect(!typist.window.dialogIsOpen)
    }

    private func newSpec() throws -> NewSessionSpec {
        try NewSessionSpec.check(
            cwd: "/p", name: "bifrost-test-n", model: .standard, permissionMode: nil,
            prompt: "Look into it", worktree: false
        ).get()
    }
}
