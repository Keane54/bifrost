// Why a claude command failed, in words for the user (docs/behaviour/actions.md, "The output of
// claude"). A raw text of claude gets a lead sentence, so the user knows that it comes from Claude
// Code.
import Foundation

package enum ClaudeFailure: Sendable, Equatable {
    // claude ended with an exit code and wrote this text, with no control characters and no
    // hidden characters.
    case reported(String)
    // claude ended with an exit code and wrote no text. The message has no command line.
    case exited(code: Int32)
    // The runner ended the command (the time limit, a signal, the output limit or a cancel), or it
    // did not start. That text can hold the raw arguments, so the user gets a plain text.
    case ended

    // The longest raw text of a failed command, in Characters.
    package static let maxText = 300

    // The first start of the background service writes this line to stderr. It is not an error.
    private static let serviceBanner = "Starting background service"

    package init(_ result: ExecResult) {
        guard case .exited(let code) = result.end else {
            self = .ended
            return
        }
        let raw = Self.rawText(result)
        self = raw.isEmpty ? .exited(code: code) : .reported(raw)
    }

    package var message: String {
        switch self {
        case .reported(let text): "Claude Code reported a problem: \(text)"
        case .exited(let code):
            "Claude Code stopped before it finished (code \(code)). Try again in a moment."
        case .ended: "A Claude Code command failed. Try again in a moment."
        }
    }

    // The raw text of a failed command: the stderr, else the stdout, cut to maxText, or "" when
    // both are empty. The visible text comes first, so an escape sequence or a bidi control
    // cannot reach the text of a notice. A stderr line that is only the start line of the
    // background service does not count.
    private static func rawText(_ result: ExecResult) -> String {
        let stderr = visible(result.stderr).unicodeScalars
            .split(separator: "\n", omittingEmptySubsequences: false).map { Substring($0) }
            .filter { !$0.trimmed().unicodeScalars.starts(with: serviceBanner.unicodeScalars) }
            .joined(separator: "\n")
            .trimmed()
        let text = stderr.isEmpty ? visible(result.stdout).trimmed() : stderr
        return String(text.prefix(maxText))
    }

    // The text with no control characters (withoutControlCharacters) and no hidden characters of a
    // name (isHiddenInAName). A bidi control could reverse the text of the notice after it. The
    // tab and the LF stay.
    private static func visible(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in withoutControlCharacters(text).unicodeScalars
        where scalar == "\t" || scalar == "\n" || !isHiddenInAName(scalar) {
            scalars.append(scalar)
        }
        return String(scalars)
    }
}
