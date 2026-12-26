// The focus of the dialogs over a canvas (docs/behaviour/actions.md, "The dialogs"): while a
// dialog shows, the focus stays in its layer, also when a save or the checks of a start turn the
// fields off, and each key is in the dialog zone. After a failed save of Rename the name field
// has the focus again, and after a failed start of New session the folder field has it again. At
// the close, the old first responder gets the focus back. A dialog that opens closes a Bifrost
// menu of the window first.
import AppKit
import BifrostChatTestSupport
import BifrostKeyboard
import BifrostSessions
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostLayout
@testable import BifrostWindows

// The harness of the actions, with its dialog layer over the canvas of a window that is never
// ordered front, and the body of a Settings frame as the first responder before a dialog.
@MainActor
private final class Parts {
    let h: ActionsHarness
    let fixture = CanvasFixture.inBifrostWindow()
    let body: NSView

    init(active: [AgentEntry]) async throws {
        h = try await ActionsHarness(active: active)
        let window = try #require(fixture.window as? BifrostWindow)
        window.actsAsKey = true
        fixture.canvas.dialogLayer = h.dialogs.view
        _ = fixture.open("settings", at: rect(100, 100, 400, 300))
        body = try #require(fixture.bodies.views[panel("settings")])
        #expect(window.makeFirstResponder(body))
    }

    var window: BifrostWindow { fixture.window as! BifrostWindow }

    // True when the first responder of the window is in the dialog layer.
    var focusInDialog: Bool { h.dialogs.view.holdsFocus(of: window) }

    // True when a field of the dialog has the focus: its field editor is the first responder.
    // With a text, only the field that shows this text counts.
    func fieldHasFocus(text: String? = nil) -> Bool {
        guard let editor = window.firstResponder as? NSText, focusInDialog else { return false }
        return text.map { editor.string == $0 } ?? true
    }

    // True when the layer holds the focus and no field has it.
    var layerHasFocus: Bool { focusInDialog && !(window.firstResponder is NSText) }

    var zone: FocusZone { KeyFocus(window.firstResponder, in: window).zone }

    func close() { fixture.close() }
}

// The dialogs that open with the focus in a text field.
enum FieldDialog: CaseIterable {
    case rename, newSession, installModule
}

// The fields of the dialogs are SwiftUI text fields, so the suite takes its turn with the other
// tests of SwiftUI text fields (SharedFieldEditor).
@Suite(
    "the focus of the dialogs", .serialized, .sharedFieldEditor, .testTimeLimit,
    .tags(.window))
@MainActor
struct DialogFocusTests {
    // The checks of a start (here a slow git run of the folder check) keep the dialog open with
    // its fields off. When the checks pass, the dialog closes.
    @Test func theFocusStaysInADialogWhileTheChecksOfItsStartRun() async throws {
        let p = try await Parts(active: [])
        defer { p.close() }
        let gate = TestGate()
        defer { gate.openAll() }
        p.h.calls.holdGit(gate)
        p.h.runner.runGlobal(.newSession)
        let model = try p.h.newSessionDialog()
        #expect(p.window.dialogIsOpen)
        #expect(p.focusInDialog)
        model.apply(.cwd("/p"))
        let start = Task { await model.submit() }
        await gate.waitUntilHolding()
        #expect(model.busy)
        #expect(p.focusInDialog)
        expectEqual(p.zone, .modal)
        // A field that the start turns off gives the focus to the window: the layer keeps it.
        _ = p.window.makeFirstResponder(p.window)
        #expect(p.focusInDialog)
        _ = p.window.makeFirstResponder(p.body)
        #expect(p.focusInDialog)
        expectEqual(p.zone, .modal)
        gate.openAll()
        await p.h.finish(start)
        #expect(!p.window.dialogIsOpen)
        // The old first responder has the focus again.
        #expect(p.window.firstResponder === p.body)
        #expect(p.zone != .modal)
        await p.h.settle()
    }

    // A layout of AppKit can draw a dialog before the run loop does, and in a dialog SwiftUI drops
    // a request for the focus made during that layout, so a dialog now and then opened without the
    // focus in its field.
    @Test(arguments: FieldDialog.allCases)
    func aDialogThatALayoutDrawsFirstHasTheFocusInItsField(_ dialog: FieldDialog) async throws {
        let p = try await Parts(active: [Entry.running(s1)])
        defer { p.close() }
        switch dialog {
        case .rename: p.h.runner.run(.rename, s1)
        case .newSession: p.h.runner.runGlobal(.newSession)
        case .installModule: p.h.dialogs.openInstallModule(fetch: { _, _ in nil }, done: {})
        }
        #expect(p.window.dialogIsOpen)
        p.h.dialogs.view.layoutSubtreeIfNeeded()
        await waitUntil { p.fieldHasFocus() }
        p.h.dialogs.escape()
        #expect(p.window.firstResponder === p.body)
    }

    // The name field has the focus before the save, as after the open. The save turns the field
    // off, and the layer holds the focus. After the failed save the field has the focus again.
    @Test func aFailedRenameSaveGivesTheFocusToTheNameField() async throws {
        let p = try await Parts(active: [Entry.running(s1)])
        defer { p.close() }
        let gate = TestGate()
        defer { gate.openAll() }
        p.h.runner.run(.rename, s1)
        let model = try p.h.renameDialog()
        model.alsoClaude = true
        await waitUntil { p.fieldHasFocus() }
        // The send of /rename waits at its spawn, then fails.
        p.h.spawner.holdNext(gate)
        p.h.spawner.failNext(PTYError(message: "The spawn failed."))
        let save = Task { await model.submit() }
        await gate.waitUntilHolding()
        #expect(model.busy)
        // The focus is in the layer during the save, not in the field.
        await waitUntil { p.layerHasFocus }
        // A click on the box during the save gives the focus to the layer.
        #expect(p.window.makeFirstResponder(p.h.dialogs.view))
        gate.openAll()
        await p.h.finish(save)
        #expect(model.reason != nil)
        #expect(!model.busy)
        // The failure asks for the focus with a count that only rises, so SwiftUI sees it also
        // when it never saw busy as true.
        expectEqual(model.focusReturns, 1)
        await waitUntil { p.fieldHasFocus() }
        // The field writes its text again when it gets the focus. The same text keeps the reason.
        #expect(model.reason != nil)
        model.cancel()
        #expect(p.window.firstResponder === p.body)
    }

    // The fields of a window share one text editor, which the dialog's own field takes. The field
    // from before gets the keyboard back, with its cursor where it was.
    @Test func aFieldGetsTheKeyboardBackAfterADialogWithAField() async throws {
        let p = try await Parts(active: [Entry.running(s1)])
        defer { p.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        field.stringValue = "forge"
        p.body.addSubview(field)
        #expect(p.window.makeFirstResponder(field))
        field.currentEditor()?.selectedRange = NSRange(location: 2, length: 1)
        p.h.runner.run(.rename, s1)
        await waitUntil { p.fieldHasFocus() }
        try p.h.renameDialog().cancel()
        let editor = try #require(field.currentEditor())
        #expect(p.window.firstResponder === editor)
        expectEqual(editor.selectedRange, NSRange(location: 2, length: 1))
    }

    // The title is the name of the dialog's box. Without a box of its own it was the name of each
    // button in it.
    @Test(arguments: LabelledDialog.allCases)
    func theButtonsOfADialogHaveTheirOwnLabels(_ dialog: LabelledDialog) async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, status: .busy)])
        let (window, layer) = Self.labelledLayer(h.dialogs)
        defer { window.close() }
        switch dialog {
        case .confirm:
            h.runner.run(.stop, s1)
            _ = try await h.confirmation()
        case .rename: h.runner.run(.rename, s1)
        case .newSession: h.runner.runGlobal(.newSession)
        }
        layer.layoutSubtreeIfNeeded()
        await waitUntil { Self.buttonLabels(layer).contains("Cancel") }
        h.dialogs.escape()
        await h.settle()
    }

    enum LabelledDialog: CaseIterable {
        case confirm, rename, newSession
    }

    // The layer with SwiftUI's accessibility on, which it otherwise builds only for VoiceOver.
    private static func labelledLayer(_ host: DialogHost) -> (NSWindow, NSView) {
        let layer = NSHostingView(
            rootView: DialogLayer(ref: DialogHostRef(host))
                .environment(\.accessibilityEnabled, true))
        layer.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        let window = NSWindow(
            contentRect: layer.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(layer)
        return (window, layer)
    }

    private static func buttonLabels(_ view: NSView) -> [String] {
        var labels: [String] = []
        var next: [AnyObject] = [view]
        while let item = next.popLast() {
            if (item.accessibilityRole?() ?? nil) == .button,
                let label = item.accessibilityLabel?() ?? nil
            {
                labels.append(label)
            }
            next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
        }
        return labels
    }

    // While the layer itself has the focus, as after the open or a click on the box, a request
    // for no view, the window or a view outside the layer leaves the focus on the layer. The
    // move of the focus from the layer into a field stopped at the holder, and when SwiftUI
    // looked during that stop it dropped the field's focus state, so now and then the name field
    // above never got the focus after the open. From the holder the same requests stay there.
    @Test func aRequestWhileTheLayerHasTheFocusLeavesItOnTheLayer() async throws {
        let p = try await Parts(active: [])
        defer { p.close() }
        let layer = p.h.dialogs.view
        let ask = Task {
            await p.h.dialogs.confirm(
                ConfirmText(title: "Stop session", body: "b", confirm: "Stop"), openFolder: nil,
                onBusy: {})
        }
        await waitUntil { p.h.dialogs.isOpen }
        let requests: [NSResponder?] = [nil, p.window, p.body]
        #expect(p.window.makeFirstResponder(layer))
        for request in requests {
            #expect(p.window.makeFirstResponder(request))
            #expect(p.window.firstResponder === layer)
        }
        #expect(p.window.makeFirstResponder(layer.focusHolder))
        for request in requests {
            #expect(p.window.makeFirstResponder(request))
            #expect(p.window.firstResponder === layer.focusHolder)
        }
        p.h.dialogs.escape()
        await expectEqual(ask.value, false)
        #expect(p.window.firstResponder === p.body)
    }

    // The same for New session: the folder field has the focus before the start. After a failed
    // check of the start, the folder field has the focus again, and the reason still shows.
    @Test func aFailedStartGivesTheFocusToTheFolderField() async throws {
        let p = try await Parts(active: [])
        defer { p.close() }
        let gate = TestGate()
        defer { gate.openAll() }
        p.h.runner.runGlobal(.newSession)
        let model = try p.h.newSessionDialog()
        model.apply(.cwd("/p"))
        await waitUntil { p.fieldHasFocus(text: "/p") }
        // The folder check of the start waits at its git run. Then the check of claude fails.
        p.h.calls.holdGit(gate)
        let start = Task { await model.submit() }
        await gate.waitUntilHolding()
        #expect(model.busy)
        await waitUntil { p.layerHasFocus }
        p.h.deps.claudeFound = false
        gate.openAll()
        await p.h.finish(start)
        #expect(!model.busy)
        expectEqual(model.focusReturns, 1)
        await waitUntil { p.fieldHasFocus(text: "/p") }
        // The field writes its text again when it gets the focus. The same text keeps the reason.
        expectEqual(model.reason, ActionRefusal.claudeNotFound.message)
        model.cancel()
        #expect(p.window.firstResponder === p.body)
    }

    // A dialog that opens while a Bifrost menu shows over the window closes the menu first: the
    // menu gives the focus back to its old first responder, the dialog takes the focus, and the
    // keys go to the dialog. At the close of the dialog, that responder has the focus again.
    @Test func aDialogClosesAnOpenMenuFirst() async throws {
        let p = try await Parts(active: [Entry.running(s1)])
        defer { p.close() }
        let driver = MenuDriver()
        driver.show([.item(MenuItemSpec(id: "alpha", label: "Alpha"))], in: p.window)
        #expect(p.window.menuIsOpen)
        p.h.runner.run(.rename, s1)
        let model = try p.h.renameDialog()
        #expect(!driver.menu.isOpen)
        #expect(!p.window.menuIsOpen)
        expectEqual(driver.closes, 1)
        #expect(p.focusInDialog)
        expectEqual(p.zone, .modal)
        model.cancel()
        #expect(p.window.firstResponder === p.body)
    }

    // The close gives the focus back also when the window itself has it.
    @Test func theCloseGivesTheFocusBackFromTheWindow() async throws {
        let p = try await Parts(active: [Entry.running(s1)])
        defer { p.close() }
        p.h.runner.run(.rename, s1)
        let model = try p.h.renameDialog()
        p.window.openDialog = nil
        _ = p.window.makeFirstResponder(p.window)
        p.window.openDialog = p.h.dialogs.view
        model.cancel()
        #expect(p.window.firstResponder === p.body)
    }
}
