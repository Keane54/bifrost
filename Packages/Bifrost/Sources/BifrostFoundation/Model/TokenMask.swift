// The token mask (docs/behaviour/panels.md, The token mask): it hides each secret in a text
// before the text goes to a log, to the screen or to a module. Each secret becomes ***.
//
// - The mask hides the caller's known token, or each of its literal secrets of 8 units or more,
//   every time it occurs, as plain text.
// - It hides each token of a known form (TokenMask.forms), private key blocks included.
// - It hides the value of a Bearer header. The word "Bearer" and the space after it stay, so the
//   text keeps its sense.
//
// Matching reads a view of the text with the hidden scalars left out (isHidden), and each match
// takes its whole span of the real text, hidden scalars and all, so a zero-width character
// inside a token can't split it into two harmless halves. When the text has hidden scalars the
// forms read the real text as well, as dropping a separator can join two tokens into one run
// that a pattern stops partway through, which would leave the rest of the second one showing.
// The patterns read code units rather than Characters too, as a combining mark after a token
// makes one Character with its last letter, and then a pattern of Characters wouldn't find it.
import Foundation

package enum TokenMask {
    // The text that takes the place of a secret.
    package static let replacement = "***"

    // A literal secret shorter than this is too likely to be an ordinary word, so it's skipped.
    // The caller's own token keeps any length, as the caller knows it's a secret.
    private static let shortestSecret = 8

    // The known forms of a token: a GitHub token (classic and fine-grained), an Anthropic key or
    // token, an AWS access key ID, a Slack token (bot, user, app, refresh, workflow and the older
    // forms), a JSON web token and a private key block.
    //
    // - A GitHub token's body never holds the start of another one, so two tokens that touch
    //   are two matches rather than one that swallows the second token's prefix.
    // - A web token only starts where a run of its characters does, or a long run of "eyJ"
    //   would make the pattern rescan the rest of the run from each one.
    // - A key block ends at its END line. With none, it runs to the end of the text, but only
    //   when key data follows the header, so a sentence that mentions a header keeps the rest of
    //   its text. Escaped line breaks such as \n or \\r\\n count as space there, as a key in a
    //   JSON or .env value is written that way. The search for END stops at the next BEGIN, so a
    //   text full of bare headers doesn't make each one scan to the end.
    private static let forms = [
        "gh[oprsu]_(?:(?!gh[oprsu]_)[A-Za-z0-9]){20,}", "github_pat_[A-Za-z0-9_]{20,}",
        "sk-ant-[A-Za-z0-9_-]{20,}", "AKIA[0-9A-Z]{16}",
        "(?:xoxe\\.)?xox[abeprs]-[A-Za-z0-9-]{10,}", "x(?:app|wfp)-[A-Za-z0-9-]{10,}",
        "(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]+\\.eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]*",
        "(?s)-----BEGIN[A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"
            + "(?:(?:(?!-----BEGIN).)*?-----END[A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"
            + "|(?:\\s|\\\\+[rn])*[A-Za-z0-9+/=]{16}.*)",
    ].map(pattern)

    // The value of a Bearer header: 16 or more token characters, then the padding. Group 1 is
    // the word and the space after it.
    private static let bearer = pattern("(?i)(bearer\\s+)[A-Za-z0-9._~+/-]{16,}=*")

    // Each form and the Bearer value need a run of at least this many token characters.
    private static let shortestRun = 10

    // The text with each secret replaced by ***. An empty token is no token.
    package static func mask(_ text: String, token: String?) -> String {
        mask(text, literals: token.map { [$0] } ?? [], shortest: 1)
    }

    // The text with each token of a known form, and each secret of 8 units or more, replaced by
    // ***. Shorter secrets are ignored.
    package static func mask(_ text: String, secrets: [String]) -> String {
        mask(text, literals: secrets, shortest: shortestSecret)
    }

    // True when the text has a token of a known form in it.
    package static func holdsToken(_ text: String) -> Bool {
        mask(text, secrets: []) != text
    }

    // True when the text has one of the literal secrets in it, or a token of a known form.
    package static func holds(_ text: String, secrets: [String]) -> Bool {
        mask(text, secrets: secrets) != text
    }

    // True for a scalar that shows nothing, so it could sit inside a token unseen: every
    // character isUnsafeInText refuses (BifrostSessions/Model/Rules.swift) except the tab and LF,
    // plus the joiners and variation selectors that text keeps for emoji, plus anything else
    // that's default-ignorable. Foundation can't import Sessions, so this is its own list, and
    // SecretFilterTests checks it still covers that one.
    package static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x08, 0x0B...0x1F, 0x7F...0x9F, 0x00AD, 0x034F, 0x061C, 0x115F, 0x1160,
            0x17B4...0x17B5, 0x180E, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0x3164,
            0xFE00...0xFE0F, 0xFEFF, 0xFFA0, 0xFFF9...0xFFFB, 0x1BCA0...0x1BCA3,
            0x1D173...0x1D17A, 0xE0000...0xE007F:
            true
        default:
            scalar.properties.isDefaultIgnorableCodePoint
        }
    }

    // Each literal of at least shortest units (counted without its hidden scalars) and each
    // known form, found in the view and replaced in the text. The forms read the real text too
    // when it differs from the view, and those spans need no mapping back.
    private static func mask(_ text: String, literals: [String], shortest: Int) -> String {
        let needles = literals.map(visibleUnits).filter { $0.count >= shortest }
        let view = View(text)
        let long = hasLongRun(view.text)
        guard long || !needles.isEmpty else { return text }
        var inView: [Range<Int>] = []
        if !needles.isEmpty {
            let units = Array(view.text.utf16)
            for needle in needles { inView += occurrences(of: needle, in: units) }
        }
        if long { inView += formSpans(in: view.text) }
        var spans = inView.filter { !$0.isEmpty }.map(view.span)
        if long, view.source != nil { spans += formSpans(in: text) }
        guard !spans.isEmpty else { return text }
        return replacing(spans, in: text)
    }

    // The non-empty spans, in the text's code units, of every known form and Bearer value.
    private static func formSpans(in text: String) -> [Range<Int>] {
        let whole = NSRange(location: 0, length: text.utf16.count)
        var spans: [Range<Int>] = []
        for form in forms {
            for match in form.matches(in: text, range: whole) {
                spans.append(match.range.location..<NSMaxRange(match.range))
            }
        }
        for match in bearer.matches(in: text, range: whole) {
            spans.append(NSMaxRange(match.range(at: 1))..<NSMaxRange(match.range))
        }
        return spans.filter { !$0.isEmpty }
    }

    // The text with each span replaced by ***. Spans that overlap or touch become one, so no
    // part of a secret is left between them and two secrets side by side read as one ***.
    private static func replacing(_ spans: [Range<Int>], in text: String) -> String {
        let units = Array(text.utf16)
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var at = 0
        var first = true
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if first || span.lowerBound > at {
                out += units[at..<span.lowerBound]
                out += replacement.utf16
                first = false
            }
            at = max(at, span.upperBound)
        }
        out += units[at...]
        return String(decoding: out, as: UTF16.self)
    }

    // Every place the needle starts in the units, overlapping ones too, so a secret that repeats
    // part of itself is masked to the end of its last copy.
    private static func occurrences(of needle: [UInt16], in units: [UInt16]) -> [Range<Int>] {
        guard let first = needle.first, needle.count <= units.count else { return [] }
        var found: [Range<Int>] = []
        for start in 0...(units.count - needle.count) where units[start] == first {
            let end = start + needle.count
            if units[start..<end].elementsEqual(needle) { found.append(start..<end) }
        }
        return found
    }

    // A literal's code units with its hidden scalars left out, as the view has none.
    private static func visibleUnits(_ literal: String) -> [UInt16] {
        var units: [UInt16] = []
        for scalar in literal.unicodeScalars where !isHidden(scalar) {
            UTF16.encode(scalar) { units.append($0) }
        }
        return units
    }

    // A pattern of the list above. Each one is fixed and the tests use each one, so a pattern
    // that does not compile is a defect of the code.
    private static func pattern(_ text: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: text)
        } catch {
            preconditionFailure("A pattern of the token mask does not compile: \(text)")
        }
    }

    // True when the text has a run of token characters that a form or a Bearer value needs. A
    // text with no such run has no secret of a known form, so the mask skips the patterns. Most
    // texts of the Event log are short, and the check reads each byte one time.
    private static func hasLongRun(_ text: String) -> Bool {
        var run = 0
        for byte in text.utf8 {
            run = isTokenByte(byte) ? run + 1 : 0
            if run >= shortestRun { return true }
        }
        return false
    }

    // A letter or a digit of ASCII, or one of . _ ~ + / -
    private static func isTokenByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"):
            true
        case UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: "+"),
            UInt8(ascii: "/"), UInt8(ascii: "-"):
            true
        default:
            false
        }
    }
}

// The text as the mask reads it, with every hidden scalar left out. source holds each view
// unit's offset in the real text, so a match maps back to its whole span there. It's nil when
// nothing was hidden, as the view is then the text itself.
private struct View {
    let text: String
    let source: [Int]?

    init(_ original: String) {
        guard original.unicodeScalars.contains(where: TokenMask.isHidden) else {
            text = original
            source = nil
            return
        }
        var kept = String.UnicodeScalarView()
        var source: [Int] = []
        var at = 0
        for scalar in original.unicodeScalars {
            let width = UTF16.width(scalar)
            if !TokenMask.isHidden(scalar) {
                kept.append(scalar)
                source.append(contentsOf: at..<(at + width))
            }
            at += width
        }
        text = String(kept)
        self.source = source
    }

    // The span of the real text that a non-empty range of the view covers, from the first unit
    // to the last, with any hidden scalars between them.
    func span(_ range: Range<Int>) -> Range<Int> {
        guard let source else { return range }
        return source[range.lowerBound]..<(source[range.upperBound - 1] + 1)
    }
}
