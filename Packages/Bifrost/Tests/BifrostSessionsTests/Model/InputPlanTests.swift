// The text that Bifrost types into a session and the
// checks on it (docs/behaviour/input.md).
import BifrostTestSupport
import Testing

@testable import BifrostSessions

// The paste body of a plan, or nil for a plan that is not a paste.
private func pasteBody(_ text: String) -> String? {
    guard case .ready(_, let steps) = InputPlan.plan(text), let first = steps.first?.data,
        first.hasPrefix(InputPlan.pasteStart), first.hasSuffix(InputPlan.pasteEnd)
    else { return nil }
    let scalars = Array(first.unicodeScalars)
    let start = InputPlan.pasteStart.unicodeScalars.count
    let end = scalars.count - InputPlan.pasteEnd.unicodeScalars.count
    var body = String.UnicodeScalarView()
    body.append(contentsOf: scalars[start..<end])
    return String(body)
}

private func step(_ data: String, _ milliseconds: Int) -> InputStep {
    InputStep(delay: .milliseconds(milliseconds), data: data)
}

@Suite("the input values")
struct InputValuesTests {
    @Test("the markers, keys and texts have the designed values")
    func values() {
        expectEqual(InputPlan.pasteStart, "\u{1b}[200~")
        expectEqual(InputPlan.pasteEnd, "\u{1b}[201~")
        expectEqual(InputPlan.cr, "\r")
        expectEqual(InputPlan.esc, "\u{1b}")
        expectEqual(InputPlan.maxText, 20_000)
        expectEqual(InputPlan.maxRename, 64)
        expectEqual(InputRefusal.prompt.message, "Answer the prompt in the chat window first.")
        expectEqual(InputPlan.interruptSteps, [step("\u{1b}", 0)])
    }

    @Test("the slash form is the paste form")
    func slashForm() {
        expectEqual(InputPlan.slashForm, .paste)
    }
}

@Suite("text plan")
struct PlanTextTests {
    @Test("text goes in as a bracketed paste, then CR after 300 ms")
    func paste() {
        expectEqual(
            InputPlan.plan("Reply with OK"),
            .ready(
                slash: false,
                steps: [step("\u{1b}[200~Reply with OK\u{1b}[201~", 0), step("\r", 300)]))
    }

    @Test("each line break in a paste becomes CR")
    func lineBreaks() {
        expectEqual(pasteBody("a\nb\r\nc\rd"), "a\rb\rc\rd")
    }

    @Test("escape and control characters are removed")
    func controls() {
        expectEqual(pasteBody("a\u{1b}[201~b\u{03}c\u{7f}d\u{9b}e\tf"), "a[201~bcde\tf")
    }

    @Test("empty text is refused and CR never goes alone")
    func empty() {
        for text in ["", " \n\t ", "\u{1b}\u{03}"] {
            expectEqual(InputPlan.plan(text), .refused(.empty))
        }
        expectEqual(InputRefusal.empty.message, "Type a message first.")
    }

    @Test("the text is trimmed")
    func trims() {
        expectEqual(pasteBody("  hi  \n"), "hi")
    }

    @Test("text over 20,000 characters is refused")
    func tooLong() {
        let refused = InputPlan.refused(.tooLong)
        #expect(InputPlan.plan(String(repeating: "a", count: 20_000)) != refused)
        expectEqual(InputPlan.plan(String(repeating: "a", count: 20_001)), refused)
        // The limit applies to the text as the user typed it, before the clean-up and the trim.
        expectEqual(InputPlan.plan(String(repeating: "a", count: 20_000) + " "), refused)
        expectEqual(InputPlan.plan(String(repeating: " ", count: 20_001)), refused)
        expectEqual(
            InputRefusal.tooLong.message,
            "The text is too long. The maximum is 20,000 characters.")
    }

    @Test("a slash command goes in the typed form")
    func typedForm() {
        expectEqual(
            InputPlan.plan("/compact", form: .typed),
            .ready(slash: true, steps: [step("/compact", 0), step("\r", 500)]))
        expectEqual(
            InputPlan.plan("/compact", form: .paste),
            .ready(
                slash: true,
                steps: [step("\u{1b}[200~/compact\u{1b}[201~", 0), step("\r", 300)]))
    }

    @Test("a slash command with a line break is refused")
    func slashLines() {
        for form in [SlashForm.paste, .typed] {
            expectEqual(
                InputPlan.plan("/compact\nnow", form: form),
                .refused(.slashLines))
        }
        expectEqual(InputRefusal.slashLines.message, "A slash command has one line.")
    }

    @Test
    func crAfterText() {
        for text in ["x", "/x", " y\n", "a\u{1b}b"] {
            for form in [SlashForm.paste, .typed] {
                guard case .ready(_, let steps) = InputPlan.plan(text, form: form) else {
                    Issue.record("no plan for \(text.debugDescription)")
                    continue
                }
                expectEqual(steps.count, 2)
                #expect(steps.first?.data != InputPlan.cr)
                expectEqual(steps.first?.data.isEmpty, false)
                expectEqual(steps.last?.data, InputPlan.cr)
            }
        }
    }
}

@Suite("rename text")
struct RenameTextTests {
    @Test("rename text is /rename and the name")
    func gives() {
        expectEqual(InputPlan.rename(" new\n name "), .success("/rename new name"))
        expectEqual(InputPlan.rename("a\u{1b}[201~b"), .success("/rename a[201~b"))
        let x64 = String(repeating: "x", count: 64)
        expectEqual(InputPlan.rename(x64), .success("/rename \(x64)"))
    }

    @Test("rename refuses an empty name and a name over 64 characters")
    func refuses() {
        let noName = Result<String, InputRefusal>.failure(.noName)
        let long = Result<String, InputRefusal>.failure(.nameTooLong)
        expectEqual(InputPlan.rename(" \n\t\u{1b} "), noName)
        expectEqual(InputPlan.rename(String(repeating: "x", count: 65)), long)
        // The 64 character limit applies after the clean-up, so runs of spaces count as one.
        expectEqual(
            InputPlan.rename("a" + String(repeating: " ", count: 100) + "b"),
            .success(
                "/rename a b"))
        expectEqual(InputPlan.rename(String(repeating: " ", count: 20_001)), long)
        expectEqual(InputRefusal.noName.message, "Type a name first.")
        expectEqual(
            InputRefusal.nameTooLong.message,
            "The name is too long. The maximum is 64 characters.")
    }
}

@Suite("prompt blocks")
struct PromptBlocksTests {
    @Test("only a red box of a prompt blocks")
    func blocks() {
        #expect(SessionAlert.red(.prompt, since: 1).blocksPrompt)
        #expect(!SessionAlert.red(.escalated, since: 1).blocksPrompt)
        #expect(!SessionAlert.red(.error, since: 1).blocksPrompt)
        #expect(!SessionAlert.yellow(since: 1).blocksPrompt)
        #expect(!SessionAlert.none.blocksPrompt)
    }
}

// InputTextRuleTests checks the length limits with emoji and combined letters.
@Suite("input: the slash rule")
struct InputSlashTests {
    // A slash with a combining mark is one Character, but the text starts with the scalar "/",
    // as Claude reads it. A line break is found on the Unicode scalars.
    @Test func theSlashRuleReadsUnicodeScalars() {
        guard case .ready(let slash, _) = InputPlan.plan("/\u{301}x") else {
            Issue.record("no plan")
            return
        }
        #expect(slash)
        expectEqual(InputPlan.plan("/a\n\u{301}"), .refused(.slashLines))
    }
}
