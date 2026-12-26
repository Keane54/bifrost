// What's typed in the prompt of a session and not sent yet, worked out from the bytes that the chat
// writes (docs/behaviour/input.md, "Unsent text"). It follows somebody who types at the end of the
// text. A key it can't follow, such as an arrow, changes nothing. It's a guess, so where it isn't
// sure it takes the prompt for empty, rather than refuse a send for no reason.
import BifrostFoundation

package struct PromptDraft: Sendable, Equatable {
    private var text = ""
    // A bracketed paste is under way, so a CR in it is text.
    private var isPasting = false
    // The last key was Esc. Two of them clear the prompt.
    private var isEscaped = false

    package init() {}

    // One character can be the answer to a menu of Claude Code, which takes it with no Return, so
    // only two or more count.
    package var isUnsent: Bool { text.trimmed().count > 1 }

    // True when nothing is in the prompt, as far as anybody can tell.
    package var isEmpty: Bool { text.isEmpty }

    // Keys, a paste or a reply of the terminal. A mouse report that isn't UTF-8 is none of them.
    package mutating func type(_ bytes: [UInt8]) {
        guard let string = String(validating: bytes, as: UTF8.self) else { return }
        var rest = Array(string.unicodeScalars)[...]
        while let scalar = rest.popFirst() {
            if isPasting {
                paste(scalar, &rest)
                continue
            }
            if scalar == "\u{1b}" {
                escape(&rest)
                continue
            }
            isEscaped = false
            switch scalar {
            // A backslash before Return makes a new line.
            case "\r" where text.last == "\\":
                text.removeLast()
                text.append("\n")
            // Return, Ctrl+C and Ctrl+U.
            case "\r", "\u{3}", "\u{15}": text = ""
            case "\u{17}": deleteWord()
            case "\u{7f}", "\u{8}": _ = text.popLast()
            case "\n": text.append("\n")
            default: if scalar.value >= 0x20 { text.unicodeScalars.append(scalar) }
            }
        }
    }

    private mutating func paste(
        _ scalar: Unicode.Scalar, _ rest: inout ArraySlice<Unicode.Scalar>
    ) {
        let end = "[201~".unicodeScalars
        if scalar == "\u{1b}", rest.starts(with: end) {
            rest = rest.dropFirst(end.count)
            isPasting = false
        } else {
            text.unicodeScalars.append(scalar)
        }
    }

    // The rest of a sequence that starts with ESC.
    private mutating func escape(_ rest: inout ArraySlice<Unicode.Scalar>) {
        guard let kind = rest.popFirst() else { return escapeKey() }
        let wasEscaped = isEscaped
        isEscaped = false
        switch kind {
        case "[":
            // A mouse report of the old form: three characters follow the M.
            if rest.first == "M" {
                rest = rest.dropFirst(4)
                return
            }
            var code = String.UnicodeScalarView()
            while let scalar = rest.popFirst() {
                code.append(scalar)
                if (0x40...0x7e).contains(scalar.value) { break }
            }
            // The keys of the kitty protocol: Esc, Ctrl+C, Ctrl+U, Ctrl+W and Option+Backspace.
            switch String(code) {
            case "200~": isPasting = true
            case "27u":
                isEscaped = wasEscaped
                escapeKey()
            case "99;5u", "117;5u": text = ""
            case "119;5u", "127;3u": deleteWord()
            default: break
            }
        // A reply with text in it, up to BEL or ESC and a backslash.
        case "]", "P", "_", "^", "X":
            while let scalar = rest.popFirst(), scalar != "\u{7}" {
                if scalar == "\u{1b}" {
                    _ = rest.popFirst()
                    return
                }
            }
        case "O": _ = rest.popFirst()
        // Shift+Return and Option+Return.
        case "\r", "\n": text.append("\n")
        case "\u{7f}": deleteWord()
        default: break
        }
    }

    private mutating func escapeKey() {
        if isEscaped { text = "" }
        isEscaped.toggle()
    }

    private mutating func deleteWord() {
        while text.last?.isWhitespace == true { text.removeLast() }
        while let last = text.last, !last.isWhitespace { text.removeLast() }
    }
}
