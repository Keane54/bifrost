// Which characters a text can hold: what a name refuses, what goes from the text of another
// program, and what goes from a text before it's typed into a session.

// The characters that a name cannot hold: C0 with tab and LF, DEL and C1, zero-width
// characters, and the bidi controls (with the Arabic letter mark, U+061C). A bidi control could
// reverse the text after the name. The local name and the name of a new session use this rule.
package func isHiddenInAName(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069,
        0xFEFF:
        true
    default:
        false
    }
}

// The characters that a text from another program cannot hold: C0 (also the tab and the line
// breaks), DEL and C1, the line and paragraph separators (U+2028, U+2029), the bidi controls with
// the marks U+200E, U+200F and U+061C, and the default-ignorable characters that show nothing:
// the soft hyphen U+00AD, the combining grapheme joiner U+034F, the Khmer vowels U+17B4 and
// U+17B5, U+180E, U+200B, U+2060 to U+206F, U+FEFF, U+FFF9 to U+FFFB, the shorthand format
// controls U+1BCA0 to U+1BCA3, the musical format controls U+1D173 to U+1D17A, the tags (U+E0000
// to U+E007F) and the Hangul fillers (U+115F, U+1160, U+3164, U+FFA0). Such a character can make
// a text or a path look like another one. The joiners U+200C and U+200D and the variation
// selectors U+FE00 to U+FE0F stay, because emoji and some scripts need them.
package func isUnsafeInText(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x00...0x1F, 0x7F...0x9F, 0x00AD, 0x034F, 0x061C, 0x115F, 0x1160, 0x17B4...0x17B5,
        0x180E, 0x200B, 0x200E...0x200F, 0x2028...0x2029, 0x202A...0x202E, 0x2060...0x206F,
        0x3164, 0xFEFF, 0xFFA0, 0xFFF9...0xFFFB, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A,
        0xE0000...0xE007F:
        true
    default:
        false
    }
}

// The one clean of each text from the Live details mod (the tool, the reason, the answer, the
// model, the version, the effort and the permission mode) and from the session list (the name and
// waitingFor): the text with no unsafe character (isUnsafeInText). With lines, the tab and the LF
// stay, for the lines of an answer. A path is never cleaned, because a changed path names another
// file: a path with an unsafe character is no path (hasUnsafeCharacter).
package func cleanText(_ text: String, lines: Bool = false) -> String {
    guard hasUnsafeCharacter(text) else { return text }
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars
    where !isUnsafeInText(scalar) || (lines && (scalar == "\t" || scalar == "\n")) {
        scalars.append(scalar)
    }
    return String(scalars)
}

// True when the text holds an unsafe character (isUnsafeInText).
package func hasUnsafeCharacter(_ text: String) -> Bool {
    text.unicodeScalars.contains(where: isUnsafeInText)
}

// The text with no character that a name cannot hold (isHiddenInAName). A refusal text uses it
// for a path, so a path cannot change how the rest of the text reads.
package func withoutHiddenCharacters(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars where !isHiddenInAName(scalar) { scalars.append(scalar) }
    return String(scalars)
}

// Change CRLF and a lone CR to LF. Then remove the control characters: C0 without tab and
// LF, DEL and C1. Keep tab and LF. The text cannot hold ESC, so it cannot end the paste early
// or press a key.
package func withoutControlCharacters(_ text: String) -> String {
    var result = String.UnicodeScalarView()
    var afterCR = false
    for scalar in text.unicodeScalars {
        defer { afterCR = scalar == "\r" }
        if scalar == "\n" && afterCR { continue }
        if scalar == "\r" {
            result.append("\n")
        } else if !isControl(scalar) {
            result.append(scalar)
        }
    }
    return String(result)
}

// The control characters that the text cannot hold: U+0000 to U+0008, U+000B to U+001F and
// U+007F to U+009F.
private func isControl(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x00...0x08, 0x0B...0x1F, 0x7F...0x9F: true
    default: false
    }
}
