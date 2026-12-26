// The one clean of each text of the Event log, before it's shown or goes to disk
// (docs/behaviour/panels.md, The Event log).
package enum SafeLogText {
    // The most Characters of one text of the log. A longer text ends with an ellipsis.
    package static let max = 500

    // The text with no hidden or default-ignorable character, with each secret hidden, and cut
    // to max Characters. A line break or a tab becomes a space, so the words stay apart. A
    // default-ignorable character (for example a soft hyphen, a word joiner or a variation
    // selector) shows nothing, so it could split a token and stop the mask. A visible mark (a
    // combining accent or a no-break space) stays. The Event log panel gives the names of the
    // session rows the same rule (LogView.names).
    package static func of(_ text: String) -> String {
        var spaced = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !scalar.properties.isDefaultIgnorableCodePoint {
            spaced.append(isBreak(scalar) ? " " : scalar)
        }
        let masked = TokenMask.mask(withoutHiddenCharacters(String(spaced)), token: nil)
        guard masked.count > max else { return masked }
        return String(masked.prefix(max - 1)) + "…"
    }

    // A tab, a line break, or the line and paragraph separators.
    private static func isBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }
}
