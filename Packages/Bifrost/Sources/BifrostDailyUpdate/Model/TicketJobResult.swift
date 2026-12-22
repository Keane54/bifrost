import BifrostFoundation
import BifrostSessions
import Foundation

// The results of the two ticket jobs (docs/behaviour/reviews.md, "Ticket edits"). Like the daily
// update's run, claude -p prints one JSON object whose "result" is the final reply, and the reply
// holds the answer between two fixed marker lines. The board's text is text Bifrost doesn't
// trust, so the check is strict and one broken rule fails the job.

// The whole text of a field now, and the whole text after the change the session described.
package struct BoardTexts: Sendable, Equatable {
    package var current: String
    package var new: String

    package init(current: String, new: String) {
        self.current = current
        self.new = new
    }
}

// What the apply job did: it wrote the new text, or it found the field changed since the
// prepare job read it and wrote nothing.
package enum BoardWrite: Sendable, Equatable {
    case written, changed
}

// Why a ticket job gave no result. message is the reason for the Event log, after the line that
// names the ticket.
package enum TicketJobFailure: Error, Sendable, Equatable {
    // The daily update has no ticket source.
    case noBoard
    // The board's MCP server isn't connected. The value is its status, for example "not found".
    case sourceUnavailable(String)
    // The board has no read tool, or the field has no write tool that the board still has.
    case noTool
    // This Claude Code is older than ClaudeVersionCheck.mentionsMinimum, or its version couldn't
    // be read (nil), so it might read a file that the job's text names.
    case claudeTooOld(ClaudeCodeVersion?)
    case timeout
    case badResult
    // claude didn't run to its end. The value is the short reason, or nil.
    case claudeFailed(String?)
    // The caller stopped the job.
    case stopped

    package var message: String {
        switch self {
        case .noBoard: "There's no ticket source in Settings > Daily update."
        case .sourceUnavailable(let status):
            "Bifrost couldn't reach the board (\(status)), check its connection."
        case .noTool:
            "The board has no tool to read or update that field, check its tools in Settings > "
                + "Reviews > Ticket edits."
        case .claudeTooOld(let found?):
            "Ticket edits need Claude Code \(ClaudeVersionCheck.mentionsMinimum) or later, and "
                + "this Mac has \(found). Please update Claude Code."
        case .claudeTooOld(nil):
            "Bifrost couldn't check the Claude Code version, and ticket edits need "
                + "\(ClaudeVersionCheck.mentionsMinimum) or later."
        case .timeout:
            "Bifrost stopped the ticket job because it exceeded the time limit (3 minutes)."
        case .badResult:
            "The ticket job's response didn't match the expected shape, so Bifrost ignored it."
        case .claudeFailed(let reason): reason ?? "The ticket job stopped before it finished."
        case .stopped: "Bifrost stopped the ticket job."
        }
    }
}

package enum TicketJobResult {
    package static let begin = "BIFROST-TICKET-RESULT-BEGIN"
    package static let end = "BIFROST-TICKET-RESULT-END"
    // The longest text of a field, in UTF-16 units: the limit of a stored ticket edit in Reviews,
    // so a text that passes here can always be saved there.
    package static let maxText = 10_000

    // The texts of a prepare job: {"current", "new"} and nothing else. The current text can be
    // empty, the new one can't, and the two must differ. Neither may hold a control character
    // other than a line break or a tab, or a bidi override or isolate, so what the card shows is
    // what gets written.
    package static func prepared(_ output: Data) -> Result<BoardTexts, TicketJobFailure> {
        guard let fields = answer(output), Set(fields.keys) == ["current", "new"],
            let current = fields["current"]?.string, let new = fields["new"]?.string,
            isText(current, from: 0), isText(new, from: 1), current != new
        else { return .failure(.badResult) }
        return .success(BoardTexts(current: current, new: new))
    }

    // The outcome of an apply job: {"outcome": "written" | "changed"} and nothing else.
    package static func applied(_ output: Data) -> Result<BoardWrite, TicketJobFailure> {
        guard let fields = answer(output), fields.count == 1 else { return .failure(.badResult) }
        switch fields["outcome"]?.string {
        case "written": return .success(.written)
        case "changed": return .success(.changed)
        default: return .failure(.badResult)
        }
    }

    // The JSON object between the ticket markers of a reply that isn't an error, or nil.
    private static func answer(_ output: Data) -> [String: JSONValue]? {
        guard let text = RunResult.extract(output, between: begin, and: end) else { return nil }
        return (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.object
    }

    private static func isText(_ text: String, from least: Int) -> Bool {
        (least...maxText).contains(text.utf16.count)
            && text.unicodeScalars.allSatisfy { scalar in
                scalar == "\n" || scalar == "\t"
                    || (scalar.properties.generalCategory != .control
                        && !bidiControls.contains { $0.contains(scalar) })
            }
    }

    // The bidi overrides and isolates, which can make a text read in another order than it's
    // written. The zero width joiner (U+200D) stays allowed, since emoji sequences need it.
    private static let bidiControls: [ClosedRange<Unicode.Scalar>] = [
        "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}",
    ]
}
