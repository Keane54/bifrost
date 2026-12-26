// The HTML in a comment, cut into its tags and its words (docs/behaviour/review-window.md, "What's
// been written"). It only says what's there: ProseMarkdown draws the few tags it knows, and nothing
// here is ever run or loaded. A stranger can have written it, so each piece is as it was typed.
import Foundation

package struct HTMLToken: Sendable, Equatable {
    enum Kind: Sendable { case words, comment, open, close }

    var kind: Kind
    // The letters as they were typed.
    var source: String
    // In small letters. Only a tag has one.
    var name = ""
    // It has a capital and small letters, as in List<String>, so it's a type more often than a tag.
    var isTypeName = false
    // It's right behind a letter, as in List<a>.
    var isGlued = false
    var hasAttributes = false
    // The only attributes anything goes by, without what "&amp;" and the like stand for.
    var values: [String: String] = [:]

    static let kept: Set = ["href", "src", "alt", "start"]
    // A tag longer than this is words. It keeps a text with a thousand half tags quick.
    static let longest = 2_000

    // before: the letter in front of it.
    static func read(_ html: String, before: Character? = nil) -> [HTMLToken] {
        var scanner = Scanner(html, before: before)
        return scanner.tokens()
    }

    // MARK: - The names

    // What's in these goes with them.
    static let dropped: Set = [
        "script", "style", "iframe", "object", "embed", "svg", "math", "template", "form", "input",
        "button", "select", "textarea", "option", "optgroup", "datalist", "fieldset", "legend",
        "output", "meter", "progress",
    ]
    static let drawn: Set = [
        "strong", "b", "em", "i", "del", "s", "code", "pre", "kbd", "br", "p", "div", "span", "h1",
        "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "blockquote", "hr", "table", "thead",
        "tbody", "tfoot", "tr", "td", "th", "caption", "colgroup", "col", "a", "sub", "sup",
        "details", "summary", "img", "wbr",
    ]
    // The ones that style a few words.
    static let styles: Set = ["strong", "b", "em", "i", "del", "s", "code", "kbd", "a"]
    // The words after one of these begin on a line of their own.
    static let breaks: Set = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "blockquote", "pre",
        "details", "summary", "table", "caption", "tr", "hr", "address", "article", "aside",
        "body", "center", "dd", "dialog", "dir", "dl", "dt", "figcaption", "figure", "footer",
        "header", "hgroup", "main", "menu", "nav", "section", "title",
    ]
    // The rest of HTML, old and new. Any other name, as in <your-name>, isn't a tag but words.
    static let others: Set = [
        "abbr", "acronym", "address", "applet", "area", "article", "aside", "audio", "base",
        "basefont", "bdi", "bdo", "bgsound", "big", "blink", "body", "canvas", "center", "cite",
        "data", "dd", "dfn", "dialog", "dir", "dl", "dt", "figcaption", "figure", "font", "footer",
        "frame", "frameset", "head", "header", "hgroup", "html", "ins", "label", "link", "main",
        "map", "mark", "marquee", "menu", "meta", "nav", "nobr", "noembed", "noframes", "noscript",
        "param", "picture", "plaintext", "q", "rp", "rt", "ruby", "samp", "section", "small",
        "source", "strike", "time", "title", "track", "tt", "u", "var", "video", "xmp",
    ]

    var isKnown: Bool {
        Self.drawn.contains(name) || Self.dropped.contains(name) || Self.others.contains(name)
    }
    // A script is one in any letters. <Button> is a component somebody is talking about.
    var isDropped: Bool {
        Self.dropped.contains(name) && (!isTypeName || name == "script" || name == "style")
    }

    // Whether it's a tag, and not words that look like one. A tag that isn't drawn, with only its
    // name in it and nothing that closes it, is somebody saying "add an <input> to it".
    func isTag(isPaired: Bool) -> Bool {
        guard kind == .open || kind == .close, isKnown else { return false }
        if isPaired { return !isTypeName || Self.drawn.contains(name) || isDropped }
        if isTypeName { return false }
        if hasAttributes { return true }
        guard Self.drawn.contains(name), name != "img" else { return false }
        return kind == .close || !isGlued || !Self.styles.contains(name)
    }

    // MARK: - The letters behind a name

    // "&eacute;" as the letter it is. The parser of Markdown knows all of them, and one it doesn't
    // know stays as it was typed. What comes out is only ever words, also when it's "<script>".
    static func plain(_ html: Substring) -> String {
        guard html.contains("&") else { return String(html) }
        var known: [Substring: String] = [:]
        return String(html).replacing(
            /&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,31});/
        ) {
            match in
            if let letter = known[match.output] { return letter }
            let options = AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)
            let read = try? AttributedString(markdown: String(match.output), options: options)
            let letter = read.map { String($0.characters) } ?? String(match.output)
            known[match.output] = letter
            return letter
        }
    }

    // Only the words of a text with HTML in it, for a line about it.
    package static func words(_ text: String) -> String {
        guard text.contains("<") || text.contains("&") else { return text }
        let tokens = read(text)
        let closed = Set(tokens.lazy.filter { $0.kind == .close }.map(\.name))
        var (words, dropped) = ("", "")
        for token in tokens {
            if !dropped.isEmpty {
                if token.kind == .close, token.name == dropped { dropped = "" }
                continue
            }
            switch token.kind {
            case .comment: continue
            case .words: words += plain(token.source[...])
            case .open, .close:
                let isPaired = closed.contains(token.name)
                guard token.isTag(isPaired: isPaired) else {
                    words += token.source
                    continue
                }
                if token.kind == .open, token.isDropped, isPaired { dropped = token.name }
                if breaks.contains(token.name) || token.name == "br" { words += " " }
            }
        }
        return words
    }

    // MARK: - Reading it

    // Over the bytes, as each of the signs it looks for is one byte and never a part of a letter.
    private struct Scanner {
        private let bytes: [UInt8]
        private let before: Character?
        private var at = 0
        private var from = 0
        private var found: [HTMLToken] = []
        // Once there's none of it ahead, nobody looks for it again.
        private var hasNoComment = false

        init(_ html: String, before: Character?) {
            bytes = Array(html.utf8)
            self.before = before
        }

        mutating func tokens() -> [HTMLToken] {
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "`"): at = endOfCode()
                case UInt8(ascii: "<"):
                    guard let (token, end) = comment() ?? tag() else {
                        at += 1
                        continue
                    }
                    words(to: at)
                    found.append(token)
                    (at, from) = (end, end)
                default: at += 1
                }
            }
            words(to: at)
            return found
        }

        private mutating func words(to end: Int) {
            guard from < end else { return }
            found.append(HTMLToken(kind: .words, source: text(from, end)))
        }

        private func text(_ start: Int, _ end: Int) -> String {
            String(decoding: bytes[start..<end], as: UTF8.self)
        }

        // Between backticks on one line it's code, so a tag in there is what somebody wrote about.
        private func endOfCode() -> Int {
            let mark = bytes[at...].prefix { $0 == UInt8(ascii: "`") }.count
            var next = at + mark
            while next < bytes.count, bytes[next] != UInt8(ascii: "\n") {
                guard bytes[next] == UInt8(ascii: "`") else {
                    next += 1
                    continue
                }
                let own = bytes[next...].prefix { $0 == UInt8(ascii: "`") }.count
                next += own
                if own == mark { return next }
            }
            return at + mark
        }

        private mutating func comment() -> (HTMLToken, Int)? {
            guard !hasNoComment, bytes[at...].starts(with: "<!--".utf8) else { return nil }
            var next = at + 4
            while next + 2 < bytes.count {
                if bytes[next...].starts(with: "-->".utf8) {
                    return (HTMLToken(kind: .comment, source: text(at, next + 3)), next + 3)
                }
                next += 1
            }
            hasNoComment = true
            return nil
        }

        private func isLetter(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20)
        }

        private func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0d).contains(byte) }

        // nil: there's no whole tag here, so it's words.
        private func tag() -> (HTMLToken, Int)? {
            var next = at + 1
            let last = min(bytes.count, at + HTMLToken.longest)
            let isClose = next < last && bytes[next] == UInt8(ascii: "/")
            if isClose { next += 1 }
            let start = next
            guard next < last, isLetter(bytes[next]) else { return nil }
            while next < last,
                isLetter(bytes[next]) || bytes[next] == UInt8(ascii: "-")
                    || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[next])
            {
                next += 1
            }
            guard next < last,
                isSpace(bytes[next]) || bytes[next] == UInt8(ascii: ">")
                    || bytes[next] == UInt8(ascii: "/")
            else { return nil }
            let typed = text(start, next)
            var token = HTMLToken(kind: isClose ? .close : .open, source: "")
            token.name = typed.lowercased()
            token.isTypeName =
                typed.first?.isUppercase == true && typed.contains(where: \.isLowercase)
            token.isGlued = isGlued
            // As Markdown reads one, so half a tag never takes the next one with it: a space, then
            // a name, and a value that's quoted or has none of the signs of a tag.
            while next < last {
                let start = next
                while next < last, isSpace(bytes[next]) { next += 1 }
                guard next < last else { return nil }
                if bytes[next] == UInt8(ascii: "/") { next += 1 }
                guard next < last else { return nil }
                if bytes[next] == UInt8(ascii: ">") {
                    token.source = text(at, next + 1)
                    return (token, next + 1)
                }
                guard next > start, isSpace(bytes[next - 1]),
                    let end = attribute(next, last, &token)
                else { return nil }
                next = end
            }
            return nil
        }

        private var isGlued: Bool {
            // Only the end of a letter matters, and every byte of one that isn't ASCII is over 127.
            guard at > 0 else { return before.map { $0.isLetter || $0.isNumber } ?? false }
            let byte = bytes[at - 1]
            return isLetter(byte) || byte > 127
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        }

        // Reads one from where it starts, and gives where it ends.
        private func attribute(_ start: Int, _ last: Int, _ token: inout HTMLToken) -> Int? {
            func skipsSpace(_ next: inout Int) {
                while next < last, isSpace(bytes[next]) { next += 1 }
            }
            token.hasAttributes = true
            var next = start
            while next < last, bytes[next] > 0x20, !"\"'<>/=`".utf8.contains(bytes[next]) {
                next += 1
            }
            guard next > start else { return nil }
            let name = text(start, next).lowercased()
            var after = next
            skipsSpace(&after)
            guard after < last, bytes[after] == UInt8(ascii: "=") else { return next }
            next = after + 1
            skipsSpace(&next)
            guard next < last else { return nil }
            let quote = bytes[next]
            let value: String
            if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                guard let end = bytes[(next + 1)..<last].firstIndex(of: quote) else { return nil }
                value = text(next + 1, end)
                next = end + 1
            } else {
                let from = next
                while next < last, bytes[next] > 0x20, !"\"'<>=`".utf8.contains(bytes[next]) {
                    next += 1
                }
                guard next > from else { return nil }
                value = text(from, next)
            }
            // The first one counts, as in a browser.
            if HTMLToken.kept.contains(name), token.values[name] == nil {
                token.values[name] = HTMLToken.plain(value[...])
            }
            return next
        }
    }
}
