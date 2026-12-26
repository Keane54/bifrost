// The token mask (docs/behaviour/panels.md, The token mask): it hides each secret in a text
// before the text goes to a log, to the screen or to a module. Each secret becomes ***.
//
// - The mask hides the caller's known token, or each of its literal secrets of 8 units or more,
//   every time it occurs, as plain text.
// - It hides each token of a known form (TokenMask.forms), private key blocks included.
// - It hides the value of a Bearer header, of a login in npm's settings and of a password in an
//   address. What says which it is stays, so the text keeps its sense.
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
    // token, an AWS access key ID (also a temporary one), a Slack token (bot, user, app, refresh,
    // workflow and the older forms), an npm token, a Stripe key, a Google API key, a GitLab token,
    // a JSON web token and a private key block.
    //
    // - A GitHub token's body never holds the start of another one, so two tokens that touch
    //   are two matches rather than one that swallows the second token's prefix. The body of an
    //   app's token can be a web token, so it has underscores, hyphens and dots, and a dot only
    //   counts with more of the token after it.
    // - A web token only starts where a run of its characters does, or a long run of "eyJ"
    //   would make the pattern rescan the rest of the run from each one.
    // - A key block ends at its END line. With none, it runs to the end of the text, but only
    //   when key data follows the header, so a sentence that mentions a header keeps the rest of
    //   its text. Escaped line breaks such as \n or \\r\\n count as space there, as a key in a
    //   JSON or .env value is written that way, and so does the time GitHub puts before each line
    //   of a job's log. The search for END stops at the next BEGIN, so a text full of bare headers
    //   doesn't make each one scan to the end.
    private static let forms = [
        "gh[oprsu]_(?:(?!gh[oprsu]_)[A-Za-z0-9_-]){20,}"
            + "(?:\\.(?:(?!gh[oprsu]_)[A-Za-z0-9_-])+)*",
        "github_pat_[A-Za-z0-9_]{20,}", "sk-ant-[A-Za-z0-9_-]{20,}", "A[KS]IA[0-9A-Z]{16}",
        "(?:xoxe\\.)?xox[abeprs]-[A-Za-z0-9-]{10,}", "x(?:app|wfp)-[A-Za-z0-9-]{10,}",
        "npm_[A-Za-z0-9]{20,}", "[rs]k_(?:live|test)_[A-Za-z0-9]{16,}",
        "AIza[A-Za-z0-9_-]{35}", "glpat-[A-Za-z0-9_-]{20,}(?:\\.[A-Za-z0-9_-]+)*",
        "(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]+\\.eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]*",
        "(?s)-----BEGIN[A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"
            + "(?:(?:(?!-----BEGIN).)*?-----END[A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"
            + "|(?:\\s|\\\\+[rn]|\\d{4}-\\d\\d-\\d\\dT[0-9:.]+Z )*[A-Za-z0-9+/=]{16}.*)",
    ].map(pattern)

    // The forms where only a part is the secret. Group 1 is what comes before it, and stays.
    //
    // - The value of a Bearer header: 16 or more token characters, then the padding.
    // - The value of a Basic header, which only counts after the header's name, as "basic" is an
    //   ordinary word.
    // - A login in npm's settings, where the name starts the line or follows the registry, so code
    //   that has a variable of that name isn't one.
    // - The password in an address, up to the @ before the host. One that only names a variable or
    //   is hidden already isn't one, nor is a port with a path after it that has an @.
    private static let values = [
        "(?i)(bearer\\s+)[A-Za-z0-9._~+/-]{16,}=*",
        "(?i)(authorization[\"']?\\s*[:=]\\s*[\"']?basic\\s+)[A-Za-z0-9+/_-]{4,}=*",
        "(?m)((?:^|:|Z )_(?:authToken|auth|password)\\s*=\\s*[\"']?)[A-Za-z0-9._~+/-]{10,}=*",
        "(?i)(\\b[a-z][a-z0-9+.-]{0,20}://[^\\s/:@?#\"'<>]{0,200}:)(?!\\$|\\{|\\*{3}@)"
            + "[^\\s/@\"'<>]+(?=@)",
    ].map(pattern)

    // Each form but the password in an address needs a run of at least this many token characters.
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

    // The log of a CI job with each token of a known form hidden, and how many there were. A secret
    // over several lines keeps its line breaks, so every other line keeps its number.
    package static func mask(log text: String) -> (text: String, hidden: Int) {
        let spans = merged(spans(of: text, literals: [], shortest: shortestSecret))
        return (replacing(spans, in: text, keepsLines: true), spans.count)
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
    // character isUnsafeInText refuses except the tab and LF, plus the joiners and variation
    // selectors that text keeps for emoji, plus anything else that's default-ignorable.
    package static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A: false
        case 0x200C...0x200D, 0xFE00...0xFE0F: true
        default: isUnsafeInText(scalar) || scalar.properties.isDefaultIgnorableCodePoint
        }
    }

    private static func mask(_ text: String, literals: [String], shortest: Int) -> String {
        replacing(merged(spans(of: text, literals: literals, shortest: shortest)), in: text)
    }

    // Each literal of at least shortest units (counted without its hidden scalars) and each
    // known form, found in the view and placed in the text. The forms read the real text too
    // when it differs from the view, and those spans need no mapping back.
    private static func spans(
        of text: String, literals: [String], shortest: Int
    ) -> [Range<Int>] {
        let needles = literals.map(visibleUnits).filter { $0.count >= shortest }
        let view = View(text)
        let mayHold = mayHoldForm(view.text)
        guard mayHold || !needles.isEmpty else { return [] }
        var inView: [Range<Int>] = []
        if !needles.isEmpty {
            let units = Array(view.text.utf16)
            for needle in needles { inView += occurrences(of: needle, in: units) }
        }
        if mayHold { inView += formSpans(in: view.text) }
        var spans = inView.filter { !$0.isEmpty }.map(view.span)
        if mayHold, view.source != nil { spans += formSpans(in: text) }
        return spans
    }

    // The non-empty spans, in the text's code units, of every known form and value.
    private static func formSpans(in text: String) -> [Range<Int>] {
        let whole = NSRange(location: 0, length: text.utf16.count)
        var spans: [Range<Int>] = []
        for form in forms {
            for match in form.matches(in: text, range: whole) {
                spans.append(match.range.location..<NSMaxRange(match.range))
            }
        }
        for value in values {
            for match in value.matches(in: text, range: whole) {
                spans.append(NSMaxRange(match.range(at: 1))..<NSMaxRange(match.range))
            }
        }
        return spans.filter { !$0.isEmpty }
    }

    // The spans in order. Ones that overlap or touch become one, so no part of a secret is left
    // between them and two secrets side by side read as one ***.
    private static func merged(_ spans: [Range<Int>]) -> [Range<Int>] {
        var all: [Range<Int>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = all.last, span.lowerBound <= last.upperBound {
                all[all.count - 1] = last.lowerBound..<max(last.upperBound, span.upperBound)
            } else {
                all.append(span)
            }
        }
        return all
    }

    // The text with each of the merged spans replaced by ***, and by its line breaks when those
    // are kept.
    private static func replacing(
        _ spans: [Range<Int>], in text: String, keepsLines: Bool = false
    ) -> String {
        guard !spans.isEmpty else { return text }
        let units = Array(text.utf16)
        let lineBreak: UInt16 = 0x0A
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var at = 0
        for span in spans {
            out += units[at..<span.lowerBound]
            out += replacement.utf16
            if keepsLines { out += units[span].filter { $0 == lineBreak } }
            at = span.upperBound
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

    // True when the text has a run of token characters that a form needs, or an address. A text
    // with neither has no secret of a known form, so the mask skips the patterns. Most texts of the
    // Event log are short, and the check reads each byte one time.
    private static func mayHoldForm(_ text: String) -> Bool {
        var (run, address) = (0, 0)
        for byte in text.utf8 {
            run = isTokenByte(byte) ? run + 1 : 0
            address =
                switch byte {
                case UInt8(ascii: ":"): 1
                case UInt8(ascii: "/"): address == 0 ? 0 : address + 1
                default: 0
                }
            if run >= shortestRun || address == 3 { return true }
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
