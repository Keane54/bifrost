// The texts of the error line and the info icon of the Selected Item panel
// (docs/behaviour/actions.md, "The Selected Item panel"): the error of the actions, the notice of
// the actions and why the last message didn't go. An error shows them in words under the header,
// and a notice is in the tooltip of the info icon.
package struct StatusTexts: Sendable, Equatable {
    package enum Kind: Sendable {
        case error, info
    }

    // The texts in order: the error, the notice, then the failed send. An empty text is not a
    // line.
    package var lines: [String]
    // The error kind shows for an error of the actions and for a failed send. nil: no text.
    package var kind: Kind?

    package init(lines: [String], kind: Kind?) {
        self.lines = lines
        self.kind = kind
    }

    // sendFailure is why the last send of the session failed.
    package static func of(
        error: String?, notice: String?, sendFailure: String?
    ) -> StatusTexts {
        func isText(_ text: String?) -> Bool { text?.isEmpty == false }
        let lines = [error, notice, sendFailure].filter(isText).compactMap(\.self)
        let hasError = isText(error) || isText(sendFailure)
        return StatusTexts(lines: lines, kind: lines.isEmpty ? nil : hasError ? .error : .info)
    }

    // The tooltip of the icon: each line on its own line.
    package var text: String { lines.joined(separator: "\n") }
}
