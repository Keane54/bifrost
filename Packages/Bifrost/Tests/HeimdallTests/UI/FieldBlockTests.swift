import AppKit
import BifrostModuleHostCore
import BifrostTestSupport
import Observation
import SwiftUI
import Testing

@testable import Heimdall

// A TextField block owns its text while it has the focus. Each edit goes to the module with the
// next seq, the module echoes the last seq it saw as valueSeq with any value it sends, and the
// field only takes a value that has caught up with the typing. The tests type through the field's
// editor, as an input method would.

// A Panel holding one TextField (2) that listens for onChange (handler 1) and onSubmit (2).
private func fieldOps(_ props: [String: WireValue]) -> [ScreenOp] {
    var all: [String: WireValue] = ["onChange": handlerProp(1), "onSubmit": handlerProp(2)]
    all.merge(props) { _, new in new }
    return panelHolding([.create(2, .textField, all)], top: [2])
}

// The field in its window, once SwiftUI has made it.
@MainActor
private func showField(_ props: [String: WireValue] = [:]) async throws
    -> (ShownBlocks, ModuleTextField)
{
    let shown = ShownBlocks(fieldOps(props))
    try shown.showPanel()
    await shown.render { shown.view(ModuleTextField.self) != nil }
    guard let field = shown.view(ModuleTextField.self) else {
        shown.close()
        throw FieldMissing()
    }
    return (shown, field)
}

private struct FieldMissing: Error {}

extension ShownBlocks {
    // Puts the focus in the field and gives its editor.
    func focus(_ field: NSTextField) throws -> NSTextView {
        #expect(window.makeFirstResponder(field))
        return try #require(window.firstResponder as? NSTextView)
    }

    // The module sends a value for the field with the valueSeq it has seen.
    func moduleSends(_ value: String, valueSeq: Int) {
        mirror.apply(
            CheckedBatch(ops: [
                .update(2, ["value": .string(value), "valueSeq": .number(Double(valueSeq))])
            ]))
    }
}

@MainActor
private func typeText(_ text: String, into editor: NSTextView) {
    editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
}

// An input method's marked text, which replaces any marked text there is now.
@MainActor
private func mark(_ text: String, in editor: NSTextView) {
    editor.setMarkedText(
        text, selectedRange: NSRange(location: text.utf16.count, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
}

// Turns the panel's blocks off from outside, as a module panel does under a notice.
@MainActor
@Observable
private final class PanelSwitch {
    var off = false
}

@MainActor
private struct SwitchedPanel: View {
    let panel: MirrorNode
    let switched: PanelSwitch

    var body: some View {
        BlockView(node: panel, depth: 1, limits: .standard).disabled(switched.off)
    }
}

@MainActor
@Suite("Text field block", .tags(.window))
struct FieldBlockTests {
    // A field that goes off while it has the focus gives it up, so typing doesn't go into a
    // field whose events go nowhere.
    @Test func aFieldTurnedOffGivesUpTheFocus() async throws {
        let shown = ShownBlocks(fieldOps([:]))
        defer { shown.close() }
        let switched = PanelSwitch()
        let panel = try #require(shown.mirror.panel("main"))
        shown.show(SwitchedPanel(panel: panel, switched: switched))
        await shown.render { shown.view(ModuleTextField.self) != nil }
        let field = try #require(shown.view(ModuleTextField.self))
        let editor = try shown.focus(field)
        typeText("a", into: editor)
        switched.off = true
        await shown.render { !field.isEnabled && shown.window.firstResponder === shown.window }
        expectEqual(shown.events, [ModuleEvent(handler: 1, value: .string("a"), seq: 1)])
        switched.off = false
        await shown.render { field.isEnabled }
        #expect(shown.window.makeFirstResponder(field))
    }

    @Test func eachEditSendsTheNextSeq() async throws {
        let (shown, field) = try await showField()
        defer { shown.close() }
        let editor = try shown.focus(field)
        for letter in ["a", "b", "c"] { typeText(letter, into: editor) }
        expectEqual(
            shown.events,
            [
                ModuleEvent(handler: 1, value: .string("a"), seq: 1),
                ModuleEvent(handler: 1, value: .string("ab"), seq: 2),
                ModuleEvent(handler: 1, value: .string("abc"), seq: 3),
            ])
        expectEqual(field.node.typedSeq, 3)
        // Return sends onSubmit with the text, and it isn't an edit, so it has no seq.
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expectEqual(shown.events.last, ModuleEvent(handler: 2, value: .string("abc")))
        expectEqual(field.node.typedSeq, 3)
    }

    @Test func anOlderModuleValueIsDroppedWhileFocused() async throws {
        let (shown, field) = try await showField()
        defer { shown.close() }
        let editor = try shown.focus(field)
        for letter in ["a", "b", "c"] { typeText(letter, into: editor) }
        // The module's answer to the first edit lands after the third was typed.
        shown.moduleSends("a", valueSeq: 1)
        await shown.render { field.seen == ModuleValue(text: "a", seq: 1) }
        expectEqual(editor.string, "abc")
        #expect(field.held == nil)
        // Its answer to the last edit goes in, and showing it isn't an edit.
        shown.moduleSends("ABC", valueSeq: 3)
        await shown.render { editor.string == "ABC" }
        expectEqual(shown.events.count, 3)
        // The typing and the module's value are steps in the field's own undo history, which
        // keeps a limited number of them, not in the window's.
        #expect(editor.undoManager === field.edits)
        expectEqual(field.edits.levelsOfUndo, 100)
        await shown.render { field.edits.canUndo }
    }

    @Test func aModuleValueWaitsWhileComposing() async throws {
        let (shown, field) = try await showField()
        defer { shown.close() }
        let editor = try shown.focus(field)
        for letter in ["a", "b", "c"] { typeText(letter, into: editor) }
        mark("k", in: editor)
        #expect(editor.hasMarkedText())
        // A value that has caught up with the typing still waits while the input method
        // composes, and the marked text stays as it is.
        shown.moduleSends("xyz", valueSeq: 3)
        await shown.render { field.seen == ModuleValue(text: "xyz", seq: 3) }
        expectEqual(field.held, ModuleValue(text: "xyz", seq: 3))
        expectEqual(editor.string, "abck")
        // The composition is given up, so the text is what the module saw, and the held value
        // goes in once the marked text ends.
        mark("", in: editor)
        editor.unmarkText()
        expectEqual(editor.string, "xyz")
        #expect(field.held == nil)
        expectEqual(shown.events.count, 3)
        // A composition that ends with new text is an edit, so a value held from before it is
        // older than the text and is dropped, and the module's answer to the edit goes in.
        mark("k", in: editor)
        shown.moduleSends("late", valueSeq: 3)
        await shown.render { field.seen == ModuleValue(text: "late", seq: 3) }
        expectEqual(field.held, ModuleValue(text: "late", seq: 3))
        editor.unmarkText()
        expectEqual(shown.events.last, ModuleEvent(handler: 1, value: .string("xyzk"), seq: 4))
        #expect(field.held == nil)
        expectEqual(editor.string, "xyzk")
        shown.moduleSends("XYZK", valueSeq: 4)
        await shown.render { editor.string == "XYZK" }
    }

    // An input method can also commit by inserting its text over the marked text, which AppKit
    // reports as an ordinary change. That's an edit too, and a value held from before it is
    // dropped.
    @Test func aCommitThroughInsertTextIsAnEdit() async throws {
        let (shown, field) = try await showField()
        defer { shown.close() }
        let editor = try shown.focus(field)
        for letter in ["a", "b", "c"] { typeText(letter, into: editor) }
        mark("k", in: editor)
        shown.moduleSends("late", valueSeq: 3)
        await shown.render { field.seen == ModuleValue(text: "late", seq: 3) }
        expectEqual(field.held, ModuleValue(text: "late", seq: 3))
        typeText("K", into: editor)
        #expect(!editor.hasMarkedText())
        expectEqual(editor.string, "abcK")
        expectEqual(shown.events.count, 4)
        expectEqual(shown.events.last, ModuleEvent(handler: 1, value: .string("abcK"), seq: 4))
        #expect(field.held == nil)
    }

    // Cmd-Z goes to the window, which asks the field editor's delegate for its undo history, so
    // the field's own history has to come by that route for Undo to be on and to work.
    @Test func theWindowsUndoTakesBackTyping() async throws {
        let (shown, field) = try await showField(["value": .string("start")])
        defer { shown.close() }
        let editor = try shown.focus(field)
        typeText("abc", into: editor)
        #expect(editor.string != "start")
        #expect(editor.undoManager === field.edits)
        let undo = Selector(("undo:"))
        let item = NSMenuItem(title: "Undo", action: undo, keyEquivalent: "")
        await shown.render { shown.window.validateMenuItem(item) }
        #expect(shown.window.tryToPerform(undo, with: nil))
        expectEqual(editor.string, "start")
        expectEqual(shown.events.last, ModuleEvent(handler: 1, value: .string("start"), seq: 2))
    }

    @Test func anUnfocusedFieldTakesTheModuleValue() async throws {
        let (shown, field) = try await showField()
        defer { shown.close() }
        let editor = try shown.focus(field)
        for letter in ["a", "b", "c"] { typeText(letter, into: editor) }
        #expect(shown.window.makeFirstResponder(nil))
        // With no focus there's no typing to lose, so even a value older than the last edit goes
        // in.
        shown.moduleSends("hello", valueSeq: 1)
        await shown.render { field.stringValue == "hello" }
        #expect(field.held == nil)
    }

    // Hiding the panel takes its views down, and showing it draws a new snapshot in new ones. The
    // typed text comes back unless the module's value has caught up with it.
    @Test(arguments: [
        ([:], "abc"),
        (["value": .string("a"), "valueSeq": .number(1)], "abc"),
        (["value": .string("ABC"), "valueSeq": .number(3)], "ABC"),
        (["value": .string("")], ""),
    ] as [([String: WireValue], String)])
    func aPanelThatComesBackHasTheTypedText(_ props: [String: WireValue], text: String)
        async throws
    {
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.mirror.reset(
            ScreenAttach(generation: 1, snapshot: CheckedBatch(ops: fieldOps([:]))))
        try shown.showPanel()
        await shown.render { shown.view(ModuleTextField.self) != nil }
        let field = try #require(shown.view(ModuleTextField.self))
        let editor = try shown.focus(field)
        for letter in ["a", "b", "c"] { typeText(letter, into: editor) }
        shown.host.removeFromSuperview()
        shown.mirror.reset(
            ScreenAttach(generation: 2, snapshot: CheckedBatch(ops: fieldOps(props))))
        try shown.showPanel()
        await shown.render { shown.view(ModuleTextField.self) != nil }
        let back = try #require(shown.view(ModuleTextField.self))
        #expect(back !== field)
        expectEqual(back.stringValue, text)
        // The seq goes on from where it was, so the module can't take the next edit for an old one.
        typeText("d", into: try shown.focus(back))
        expectEqual(shown.events.last?.seq, 4)
    }

    // A panel that shows all the while is drawn from a snapshot too, when it couldn't keep up. The
    // field it draws stays, with its focus and what's typed since the module's last answer.
    @Test func aResetUnderTheFocusKeepsTheTyping() async throws {
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.mirror.reset(
            ScreenAttach(generation: 1, snapshot: CheckedBatch(ops: fieldOps([:]))))
        try shown.showPanel()
        await shown.render { shown.view(ModuleTextField.self) != nil }
        let field = try #require(shown.view(ModuleTextField.self))
        let editor = try shown.focus(field)
        for letter in ["a", "b", "c"] { typeText(letter, into: editor) }
        let late: [String: WireValue] = ["value": .string("a"), "valueSeq": .number(1)]
        shown.mirror.reset(
            ScreenAttach(generation: 2, snapshot: CheckedBatch(ops: fieldOps(late))))
        await shown.render { field.seen == ModuleValue(text: "a", seq: 1) }
        #expect(shown.window.firstResponder === editor)
        expectEqual(editor.string, "abc")
    }

    // A module that tidies the text leaves the caret between the same letters.
    @Test func aModuleValueLeavesTheCaretWhereItWas() async throws {
        let (shown, field) = try await showField()
        defer { shown.close() }
        let editor = try shown.focus(field)
        typeText("ad", into: editor)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        typeText("b", into: editor)
        shown.moduleSends("ABD", valueSeq: 2)
        await shown.render { editor.string == "ABD" }
        expectEqual(editor.selectedRange(), NSRange(location: 2, length: 0))
        // An emoji is two units, and the caret goes before it rather than into it.
        expectEqual(FieldText.caret(in: "a\u{1F600}", fromEnd: 1), 1)
        expectEqual(FieldText.caret(in: "abc", fromEnd: 0), 3)
        expectEqual(FieldText.caret(in: "ab", fromEnd: 5), 0)
    }

    // Review Focus 2: a huge paste never leaves the field holding more than its maxLength in
    // UTF-16 units, and the event carries the cut text.
    @Test func aPasteNeverPassesMaxLength() async throws {
        let (shown, field) = try await showField(["maxLength": .number(2_000)])
        defer { shown.close() }
        let editor = try shown.focus(field)
        typeText(String(repeating: "x", count: 20_000), into: editor)
        let cut = String(repeating: "x", count: 2_000)
        expectEqual(editor.string, cut)
        expectEqual(shown.events, [ModuleEvent(handler: 1, value: .string(cut), seq: 1)])
        // An emoji is two UTF-16 units, so one that would end at 2,001 is left out whole rather
        // than split into half a surrogate pair.
        editor.selectAll(nil)
        let letters = String(repeating: "a", count: 1_999)
        typeText(letters + "\u{1F600}" + String(repeating: "b", count: 50), into: editor)
        expectEqual(editor.string, letters)
        expectEqual(editor.string.utf16.count, 1_999)
        expectEqual(shown.events.last, ModuleEvent(handler: 1, value: .string(letters), seq: 2))
    }

    // The cut comes out of what a paste put in, so the text after the caret stays.
    @Test func aPasteInTheMiddleKeepsTheTextAfterIt() {
        // "ab|cd" with six x pasted at the caret and room for six: two x fit.
        expectEqual(
            FieldText.fit("abxxxxxxcd", replacing: "abcd", max: 6),
            FieldText.Fit(text: "abxxcd", caret: 4))
        #expect(FieldText.fit("abcd", replacing: "ab", max: 6) == nil)
        let emoji = "a\u{1F600}"
        expectEqual(FieldText.cut(emoji[...], to: 2), "a")
        expectEqual(FieldText.cut(emoji[...], to: 3), emoji)
        // A keystroke that joins the character before the caret (a combining accent, a second
        // flag letter, a skin tone) and doesn't fit is refused, and the character it would have
        // joined stays.
        expectEqual(
            FieldText.fit("abc\u{301}", replacing: "abc", max: 3),
            FieldText.Fit(text: "abc", caret: 3))
        expectEqual(
            FieldText.fit("a\u{1F1EC}\u{1F1E7}", replacing: "a\u{1F1EC}", max: 4),
            FieldText.Fit(text: "a\u{1F1EC}", caret: 3))
        expectEqual(
            FieldText.fit("\u{1F44D}\u{1F3FD}", replacing: "\u{1F44D}", max: 2),
            FieldText.Fit(text: "\u{1F44D}", caret: 2))
    }
}
