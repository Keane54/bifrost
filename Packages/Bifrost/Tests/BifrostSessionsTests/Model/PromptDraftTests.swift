// The text in the prompt that nobody sent, from the bytes of the chat (docs/behaviour/input.md,
// "Unsent text").
import BifrostTestSupport
import Testing

@testable import BifrostSessions

@Suite("unsent text in the prompt")
struct PromptDraftTests {
    private func isUnsent(_ writes: [String]) -> Bool {
        var draft = PromptDraft()
        for write in writes { draft.type(Array(write.utf8)) }
        return draft.isUnsent
    }

    @Test(arguments: [
        ["f", "i", "x"], ["\u{1b}[200~", "one\rtwo", "\u{1b}[201~"], ["\u{1b}[200~one\u{1b}[201~"],
        // New lines: Shift+Return, and a backslash before Return.
        ["fix", "\u{1b}\r"], ["fix\\", "\r"],
        // The arrows, the focus, a mouse report and one Esc leave the text.
        ["fix", "\u{1b}[D", "\u{1b}OC", "\u{1b}[I", "\u{1b}[<0;3;4M"], ["fix", "\u{1b}"],
        ["fix it", "\u{17}"], ["fix", "\u{7f}"], ["\r", "fix"],
    ])
    func staysInThePrompt(writes: [String]) {
        #expect(isUnsent(writes))
    }

    @Test(arguments: [
        [], ["fix", "\r"], ["fix", "\u{3}"], ["fix", "\u{15}"], ["fix", "\u{1b}[99;5u"],
        ["fix", "\u{1b}", "\u{1b}"], ["fix", "\u{1b}[27u", "\u{1b}[27u"],
        ["fix", "\u{7f}", "\u{7f}", "\u{7f}"], ["fix it", "\u{17}", "\u{1b}\u{7f}"], ["  "],
        // One key can answer a menu.
        ["1"],
        // The replies of the terminal and the keys that type nothing.
        ["\u{1b}]11;rgb:1e1e/1e1e/1e1e\u{1b}\\", "\u{1b}[?62;4c", "\u{1b}[12;40R"],
        ["\u{1b}[A", "\t"],
        ["\u{1b}P1+r5463=52\u{1b}\\"], ["\u{1b}[M !!"],
    ] as [[String]])
    func leavesThePromptEmpty(writes: [String]) {
        #expect(!isUnsent(writes))
    }
}
