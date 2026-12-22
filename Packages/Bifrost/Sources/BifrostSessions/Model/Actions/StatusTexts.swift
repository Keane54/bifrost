// The texts of the error line and the info icon of the Selected Item panel
// (docs/behaviour/actions.md, "The Selected Item panel"): the error of the actions, the notice of
// the actions and the line of the send box. An error shows them in words under the name line, and
// with no error they're in the tooltip of the info icon.
package struct StatusTexts: Sendable, Equatable {
    package enum Kind: Sendable {
        case error, info
    }

    // The texts in order: the error, the notice, then the line of the send box. An empty text is
    // not a line.
    package var lines: [String]
    // The error kind shows for an error of the actions and for a failed send. nil: no text, so no
    // icon.
    package var kind: Kind?

    package init(lines: [String], kind: Kind?) {
        self.lines = lines
        self.kind = kind
    }

    // The texts of the icon. sendFailed is true when the line of the send box is a failed send.
    package static func of(
        error: String?, notice: String?, sendLine: String?, sendFailed: Bool
    ) -> StatusTexts {
        let lines = [error, notice, sendLine].compactMap { $0 }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return StatusTexts(lines: [], kind: nil) }
        let failed = sendFailed && !(sendLine ?? "").isEmpty
        let hasError = !(error ?? "").isEmpty || failed
        return StatusTexts(lines: lines, kind: hasError ? .error : .info)
    }

    // The tooltip of the icon: each line on its own line.
    package var text: String { lines.joined(separator: "\n") }
}
