// The text of a failed claude command (docs/behaviour/actions.md, "The output of claude").
import BifrostFoundation
import BifrostTestSupport
import Testing

private let banner = "Starting background service\u{2026}"

// The failure of a run with this end and output.
private func claudeFailure(
    _ end: ExecEnd, stdout: String = "", stderr: String = ""
) -> ClaudeFailure {
    ClaudeFailure(ExecResult(end, stdout: stdout, stderr: stderr))
}

@Suite("a failed command")
struct ClaudeFailureTests {
    // The limit counts Characters, so the cut never splits an emoji.
    @Test(arguments: ["e", "😀"])
    func theRawTextHasAtMost300Characters(unit: String) {
        let long = String(repeating: unit, count: 400)
        let cut = String(repeating: unit, count: 300)
        expectEqual(claudeFailure(.exited(1), stderr: long), .reported(cut))
        expectEqual(ClaudeFailure.maxText, 300)
    }

    // The first start of the background service writes the banner to stderr. It is no error.
    @Test func theBannerOfTheBackgroundServiceIsNoText() {
        let realError = claudeFailure(.exited(1), stdout: "real error", stderr: "\(banner)\n")
        expectEqual(realError, .reported("real error"))
        let boom = ClaudeFailure.reported("boom")
        expectEqual(claudeFailure(.exited(1), stdout: "x", stderr: "\(banner)\nboom\n"), boom)
        expectEqual(claudeFailure(.exited(1), stdout: "x", stderr: "  \(banner)\nboom"), boom)
    }

    @Test func aRawTextOfClaudeGetsTheLeadSentence() {
        let lead = "Claude Code reported a problem:"
        let bad = claudeFailure(.exited(1), stdout: "out", stderr: " bad \n")
        expectEqual(bad, .reported("bad"))
        expectEqual(bad.message, "\(lead) bad")
        let out = claudeFailure(.exited(1), stdout: " out ", stderr: " \n")
        expectEqual(out.message, "\(lead) out")
        // The raw text keeps its limit. The lead sentence comes in addition.
        let long = claudeFailure(.exited(1), stderr: String(repeating: "e", count: 400))
        expectEqual(long.message, "\(lead) \(String(repeating: "e", count: 300))")
    }

    // The text names no command line.
    @Test func anExitCodeWithNoTextGetsThePlainText() {
        let none = claudeFailure(.exited(2))
        expectEqual(none, .exited(code: 2))
        let text = "Claude Code stopped before it finished (code 2). Try again in a moment."
        expectEqual(none.message, text)
        expectEqual(claudeFailure(.exited(4), stderr: banner), .exited(code: 4))
    }

    // An escape sequence or a bell of claude cannot reach the text of a notice.
    @Test func theControlCharactersOfTheTextGo() {
        let stderr = "\u{1B}[31mbad\u{1B}[0m\u{7} \u{9B}x\r\nnext"
        expectEqual(
            claudeFailure(.exited(1), stderr: stderr), .reported("[31mbad[0m x\nnext"))
        expectEqual(claudeFailure(.exited(1), stdout: "\u{1B}out"), .reported("out"))
        expectEqual(claudeFailure(.exited(3), stderr: "\u{1B}\u{7}"), .exited(code: 3))
    }

    // A bidi control could reverse the text of the notice after it, and a zero-width character
    // hides in it. Both go, as in a name. A tab and the line breaks stay.
    @Test func theHiddenCharactersOfTheTextGo() {
        let hidden = "\u{202E}b\u{200B}a\u{2066}d\u{FEFF}\u{200F}\tx\nnext\u{2069}"
        expectEqual(claudeFailure(.exited(1), stderr: hidden), .reported("bad\tx\nnext"))
        expectEqual(claudeFailure(.exited(1), stdout: "\u{202E}out"), .reported("out"))
        let onlyHidden = claudeFailure(.exited(3), stderr: "\u{200B}\u{2067}")
        expectEqual(onlyHidden, .exited(code: 3))
    }

    // The text of such a run comes from Bifrost and can hold the raw arguments, so the user reads
    // a plain text.
    @Test(arguments: [ExecEnd.timedOut, .signal(9), .overflow, .cancelled, .notStarted])
    func aRunThatDidNotEndByItselfGivesThePlainText(end: ExecEnd) {
        let failure = claudeFailure(end, stdout: "out", stderr: "/x/claude stop abcd1234 stopped.")
        expectEqual(failure, .ended)
        expectEqual(failure.message, "A Claude Code command failed. Try again in a moment.")
    }
}
