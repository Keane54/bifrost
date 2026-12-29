import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import BifrostWindows
import SwiftTerm
import Testing

@testable import BifrostChat

// A chat on its way between the Overview and a panel of its own (docs/behaviour/windows.md,
// "Sessions in the Overview"), with a real terminal on the real canvas.
@Suite("chat moves", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct ChatMoveTests {
    // It's one attach all the way, with its text, how far you scrolled back, and the keyboard.
    @Test func aChatStaysAsItWasWhereverItGoes() async throws {
        let chat = try ChatFixture(fakePTY: true)
        try chat.writeScreen((1...300).map { "line \($0)" }.joined(separator: "\r\n"))
        chat.open()
        try #require(await chat.waitForAttach())
        let terminal = try chat.terminal()
        let view = terminal.view
        await waitUntil { chat.screen().contains("line 300") }
        view.scrollUp(lines: 100)
        let line = try #require(chat.screen().split(separator: "\n").first).description
        #expect(!chat.screen().contains("line 300"))
        chat.openPanel(.overview(1), at: LayoutRect(x: 0, y: 0, w: 1100, h: 760))

        let panel = chat.panel()
        let steps: [(String, WindowAction)] = [
            ("a", .tab(panel)), ("b", .beside(panel)), ("c", .ownPanel(panel)), ("d", .tab(panel)),
        ]
        for (letter, step) in steps {
            chat.model.apply(step)
            // The size goes to the session a moment later.
            await chat.advance(by: .seconds(1))
            #expect(try chat.terminal() === terminal && terminal.view === view, "\(step)")
            #expect(terminal.state.attached && view.window === chat.window, "\(step)")
            await waitUntil { chat.window.firstResponder === view }
            #expect(chat.screen().contains(line), "\(step)")
            #expect(!chat.screen().contains("line 300"), "\(step)")
            #expect(terminal.send(letter))
        }
        let child = try #require(chat.fakeChild())
        #expect(String(decoding: child.written.joined(), as: UTF8.self).hasSuffix("abcd"))
        #expect(child.signals.isEmpty)
        expectEqual(chat.attachLines.count, 1)
        await chat.close()
    }
}
