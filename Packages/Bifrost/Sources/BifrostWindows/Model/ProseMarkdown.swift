// What somebody wrote, read as Markdown (docs/behaviour/review-window.md, "What's been written").
// Apple's parser does the reading. This puts what it finds in blocks, in the order they're drawn,
// and makes what it leaves out: check boxes, pictures and what HTML there may be. The text can
// come from anybody, so every word of it shows, and nothing in it is loaded or run.
import Foundation

package struct ProseBlock: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case text
        case heading(Int)
        // What stands behind the backticks, such as "swift" or "suggestion".
        case code(String?)
        case table([Side])
        case rule
        // It couldn't be read, or a word would have gone missing. It shows as it was typed.
        case raw
    }

    package enum Side: Sendable { case left, centre, right }

    // A hint is a comment in HTML, which the reader of a template isn't meant to see.
    package enum Style: Sendable { case bold, italic, struck, code, hint }

    package struct Piece: Sendable, Equatable {
        package var text: String
        package var styles: Set<Style> = []
        // Only ever http or https.
        package var link: URL?
    }

    package var kind: Kind
    package var pieces: [Piece] = []
    // The rows of a table with their cells, the heading first.
    package var rows: [[[Piece]]] = []
    // The quotes it's in, by what tells one from the next, from the outside in.
    package var quotes: [Int] = []
    // How many lists it's in, and what stands before the first block of an item.
    package var depth = 0
    package var marker: String?

    package var text: String {
        (rows.isEmpty ? [pieces] : rows.flatMap { $0 }).map { $0.map(\.text).joined() }
            .joined(separator: "\n")
    }

    // About how many lines it takes, for a fold that's the same at every width.
    var lines: Int {
        if !rows.isEmpty { return rows.count }
        return text.split(whereSeparator: \.isNewline).reduce(0) { $0 + 1 + $1.count / 100 }
    }
}

package enum ProseMarkdown {
    // More than this takes longer than a frame to read and lay out, so the start shows first.
    package static let maxStart = 8_000
    // A quote or a list further in than this isn't moved in any more.
    static let maxDepth = 6
    // The cells of all tables together, the empty ones too. A few letters can ask for a million of
    // them, and each is laid out on its own. A cell also takes longer the more columns there are,
    // so a table can't be wider than this either. At both limits it's about a tenth of a second.
    static let maxCells = 3_000
    static let maxColumns = 30
    // Quotes and lists in each other. The parser gives every word all of them again.
    static let maxNesting = 50

    // hidesHints: leave out the comments of HTML, as GitHub does. Only where it is HTML, so one in
    // a block of code is there.
    package static func blocks(_ text: String, hidesHints: Bool = false) -> [ProseBlock] {
        guard !isNested(text) else { return raw(text) }
        var all: [ProseBlock] = []
        for (index, part) in parts(text).enumerated() {
            var blocks = part.isTable ? raw(part.text) : read(part.text)
            if hidesHints { hide(&blocks) }
            // Each part counts its quotes from the start again.
            if index > 0 {
                for at in blocks.indices {
                    blocks[at].quotes = blocks[at].quotes.map { $0 + index << 32 }
                }
            }
            all += blocks
        }
        return all
    }

    private static func raw(_ text: String) -> [ProseBlock] {
        [ProseBlock(kind: .raw, pieces: [ProseBlock.Piece(text: text)])]
    }

    private static func read(_ text: String) -> [ProseBlock] {
        let raw = raw(text)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let read = try? AttributedString(markdown: text, options: options) else { return raw }
        var reader = Reader()
        for run in read.runs { reader.add(String(read[run.range].characters), run) }
        reader.end()
        let hasAll = !reader.blocks.isEmpty && isWhole(text, reader.blocks)
        return hasAll || text.allSatisfy(\.isWhitespace) ? reader.blocks : raw
    }

    private static func hide(_ blocks: inout [ProseBlock]) {
        for at in blocks.indices { blocks[at].pieces.removeAll { $0.styles.contains(.hint) } }
        blocks.removeAll {
            $0.kind == .text && $0.marker == nil && $0.text.allSatisfy(\.isWhitespace)
        }
    }

    // MARK: - What would take too long

    // The text cut round the tables that have too many cells, before the parser makes them. A cut
    // can only be in the wrong place in a block of code that looks like such a table.
    private static func parts(_ text: String) -> [(text: String, isTable: Bool)] {
        guard text.utf8.contains(UInt8(ascii: "|")) || text.contains(":-") || text.contains("-:")
        else { return [(text, false)] }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var parts: [(text: String, isTable: Bool)] = []
        var (cells, done, at) = (0, 0, 1)
        func add(_ end: Int, isTable: Bool) {
            guard done < end else { return }
            parts.append((lines[done..<end].joined(separator: "\n"), isTable))
            done = end
        }
        while at < lines.count {
            guard columns(lines[at]) != nil else {
                at += 1
                continue
            }
            // Up to the next empty line there can be another one, after a heading for example. So
            // the widest counts for all of these lines. One with only a no-break space is a row.
            let end =
                lines[(at + 1)...].firstIndex { $0.allSatisfy { " \t>".contains($0) } }
                ?? lines.count
            let columns = lines[at..<end].lazy.compactMap(columns).max() ?? 1
            let own = columns * (end - at)
            if columns > maxColumns || cells + own > maxCells {
                add(at - 1, isTable: false)
                add(end, isTable: true)
            } else {
                cells += own
            }
            at = end + 1
        }
        add(lines.count, isTable: false)
        return parts
    }

    // How many columns a line such as "|---|:-:|" makes, or nil when it isn't one.
    private static func columns(_ line: Substring) -> Int? {
        let own = line.drop { $0.isWhitespace || $0 == ">" }
        let sides = (own.first == "|" ? 1 : 0) + (own.last == "|" ? 1 : 0)
        var (bars, hasLine, hasSide) = (0, false, false)
        for letter in own {
            switch letter {
            case "|": bars += 1
            case "-": hasLine = true
            case ":": hasSide = true
            case " ", "\t": break
            default: return nil
            }
        }
        return hasLine && (bars > 0 || hasSide) ? max(1, bars + 1 - sides) : nil
    }

    private static func isNested(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { line in
            // The mark of a list has a space after it, and a line of dashes hasn't. The one of a
            // numbered list is what stands behind the number.
            var (depth, isMark) = (0, false)
            for letter in line {
                switch letter {
                case ">": (depth, isMark) = (depth + 1, false)
                case "0"..."9": continue
                case "-", "*", "+", ".", ")": isMark = true
                case " ", "\t": (depth, isMark) = (depth + (isMark ? 1 : 0), false)
                default: return depth > maxNesting
                }
            }
            return depth > maxNesting
        }
    }

    // The start of a very long text, up to the end of a line, or nil when it's all short enough.
    package static func start(_ text: String) -> String? {
        guard text.utf16.count > maxStart else { return nil }
        let start = text.prefix(maxStart)
        let end =
            start.range(of: "\n\n", options: .backwards)
            ?? start.range(of: "\n", options: .backwards)
        return String(end.map { start[..<$0.lowerBound] } ?? start)
    }

    // The first blocks of a longer text, or nil when it's no longer than that. A table or a block
    // of code is in it whole or not at all, and a heading isn't the last of them.
    package static func short(_ blocks: [ProseBlock], lines: Int) -> [ProseBlock]? {
        var (shown, used) = ([ProseBlock](), 0)
        for block in blocks {
            guard shown.isEmpty || used + block.lines <= lines else { break }
            used += block.lines
            shown.append(block)
        }
        while shown.count > 1, shown.count < blocks.count, case .heading = shown.last?.kind {
            shown.removeLast()
        }
        guard let first = shown.first else { return nil }
        // One long paragraph is all there is to see, so that one's cut between two words.
        if shown.count == 1, first.lines > lines, first.kind == .text || first.kind == .raw {
            shown[0].pieces = cut(first.pieces, lines: lines)
            return shown
        }
        return shown.count < blocks.count ? shown : nil
    }

    private static func cut(_ pieces: [ProseBlock.Piece], lines: Int) -> [ProseBlock.Piece] {
        var (left, breaks) = (lines * 100, lines)
        var result: [ProseBlock.Piece] = []
        for piece in pieces {
            var end = piece.text.startIndex
            while end < piece.text.endIndex, left > 0, breaks > 0 {
                left -= 1
                if piece.text[end].isNewline { breaks -= 1 }
                end = piece.text.index(after: end)
            }
            var one = piece
            guard end < piece.text.endIndex else {
                result.append(one)
                continue
            }
            let shown = piece.text[..<end]
            one.text =
                String(shown[..<(shown.lastIndex(where: \.isWhitespace) ?? end)]) + "\u{2026}"
            result.append(one)
            break
        }
        return result
    }

    // MARK: - Nothing goes missing

    // True when every letter that was typed is drawn, in the same order. The parser leaves out a
    // cell that a table has no column for, for example. It goes over both once, however the text
    // was made up.
    private static func isWhole(_ text: String, _ blocks: [ProseBlock]) -> Bool {
        let shown = blocks.lazy.flatMap { block -> String in
            let language = if case .code(let name) = block.kind { name ?? "" } else { "" }
            return "\(block.marker ?? "")\(language)\(block.text)"
        }
        var drawn = shown.makeIterator()
        for letter in typed(text) {
            while true {
                guard let next = drawn.next() else { return false }
                if next == letter { break }
            }
        }
        return true
    }

    // The letters and digits of a text without the ones nobody sees: where a link goes, the name
    // of a character such as "&amp;", and a mark that's drawn as something else.
    private static func typed(_ text: String) -> [Character] {
        var letters: [Character] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let line = Array(line)
            // "[name]: address", which a link elsewhere uses. A footnote looks the same.
            let start = line.firstIndex { !$0.isWhitespace && $0 != ">" } ?? 0
            if line[start] == "[", start + 1 < line.count, line[start + 1] != "^",
                let end = line[start...].firstIndex(of: "]"), end + 1 < line.count,
                line[end + 1] == ":"
            {
                continue
            }
            // A list counts for itself, so "1." again and again is drawn as 1, 2 and 3.
            let number = line[start...].prefix { $0.isASCII && $0.isNumber }
            let isItem =
                !number.isEmpty
                && ".)".contains(number.endIndex < line.count ? line[number.endIndex] : "-")
            var at = isItem ? number.endIndex : 0
            // What has no end on this line isn't looked for again.
            var none: Set<Character> = []
            func skips(to end: Character, within most: Int = .max) -> Bool {
                guard !none.contains(end) else { return false }
                let last = most == .max ? line.count : min(line.count, at + most)
                guard let found = line[at..<last].firstIndex(of: end) else {
                    if most == .max { none.insert(end) }
                    return false
                }
                at = found + 1
                return true
            }
            func has(_ text: String) -> Bool {
                line[at...].prefix(text.count).elementsEqual(text) { $0.lowercased() == String($1) }
            }
            while at < line.count {
                switch line[at] {
                case "]" where has("]("): if skips(to: ")") { continue }
                case "]" where has("]["):
                    at += 1
                    if skips(to: "]") { continue }
                case "[" where has("[x]"): at += 2
                case "&": if skips(to: ";", within: 34) { continue }
                case "<" where hiddenTags.contains(where: has):
                    if skips(to: ">", within: maxTag) { continue }
                case let one where one.isLetter || one.isNumber: letters.append(one)
                default: break
                }
                at += 1
            }
        }
        return letters
    }

    fileprivate static let maxTag = 200
    private static let hiddenTags = [
        "<br", "<details", "</details", "<summary", "</summary",
    ]
}

// MARK: - From runs to blocks

private struct Reader {
    private typealias Intent = PresentationIntent.Kind
    typealias Run = AttributedString.Runs.Run

    private(set) var blocks: [ProseBlock] = []
    private var open: Int?
    // The items whose mark has been drawn.
    private var begun: Set<Int> = []
    // The addresses that stand in the text already.
    private var told: Set<String> = []

    mutating func add(_ text: String, _ run: Run) {
        guard let parts = run.presentationIntent?.components, let inner = parts.first else {
            return html(text)
        }
        let table = parts.first { if case .table = $0.kind { true } else { false } }
        let id = table?.identity ?? inner.identity
        if open != id {
            begin(parts, table ?? inner)
            open = id
        }
        let at = blocks.count - 1
        guard at >= 0 else { return }
        let pieces = pieces(text, run)
        guard table != nil else {
            if case .rule = blocks[at].kind { return }
            blocks[at].pieces += pieces
            return
        }
        // The heading is row 0, and the parser leaves out the cells with nothing in them.
        var (row, column) = (0, 0)
        for part in parts {
            switch part.kind {
            case .tableCell(let index): column = index
            case .tableRow(let index): row = index
            default: break
            }
        }
        while blocks[at].rows.count <= row {
            blocks[at].rows.append(Array(repeating: [], count: columns(blocks[at])))
        }
        guard column < blocks[at].rows[row].count else { return }
        blocks[at].rows[row][column] += pieces
    }

    mutating func end() {
        for at in blocks.indices { tick(at) }
        blocks.removeAll {
            $0.kind == .text && $0.marker == nil && $0.pieces.allSatisfy(\.text.isEmpty)
        }
    }

    private func columns(_ block: ProseBlock) -> Int {
        if case .table(let sides) = block.kind { sides.count } else { 0 }
    }

    private mutating func begin(
        _ parts: [PresentationIntent.IntentType], _ own: PresentationIntent.IntentType
    ) {
        var block = ProseBlock(kind: .text)
        var isOrdered = false
        var marks: [String] = []
        for part in parts.reversed() {
            switch part.kind {
            case .blockQuote: block.quotes.append(part.identity)
            case .orderedList, .unorderedList:
                block.depth += 1
                isOrdered = part.kind == .orderedList
            case .listItem(let number):
                guard begun.insert(part.identity).inserted else { break }
                marks.append(isOrdered ? "\(number)." : "\u{2022}")
            default: break
            }
        }
        if !marks.isEmpty { block.marker = marks.joined(separator: " ") }
        switch own.kind {
        case .header(let level): block.kind = .heading(level)
        case .codeBlock(let language): block.kind = .code(language == "<none>" ? nil : language)
        case .thematicBreak: block.kind = .rule
        case .table(let columns):
            block.kind = .table(
                columns.map {
                    switch $0.alignment {
                    case .center: .centre
                    case .right: .right
                    default: .left
                    }
                })
        default: break
        }
        blocks.append(block)
    }

    private mutating func pieces(_ text: String, _ run: Run) -> [ProseBlock.Piece] {
        let intent = run.inlinePresentationIntent ?? []
        if intent.contains(.softBreak) || intent.contains(.lineBreak) {
            // GitHub begins a new line in a comment where the text does.
            return [ProseBlock.Piece(text: "\n")]
        }
        if intent.contains(.inlineHTML) { return Self.written(text) }
        var styles: Set<ProseBlock.Style> = []
        if intent.contains(.stronglyEmphasized) { styles.insert(.bold) }
        if intent.contains(.emphasized) { styles.insert(.italic) }
        if intent.contains(.strikethrough) { styles.insert(.struck) }
        if intent.contains(.code) { styles.insert(.code) }
        var piece = ProseBlock.Piece(text: text, styles: styles)
        let target = run.link ?? run.imageURL
        if run.imageURL != nil, text.allSatisfy({ $0 == "\u{FFFC}" }) { piece.text = "Picture" }
        guard let target else { return [piece] }
        let scheme = target.scheme?.lowercased()
        let address = target.absoluteString
        // A name in front of the host is only there to look like one.
        if scheme == "https" || scheme == "http", let host = target.host(), target.user() == nil,
            target.password() == nil
        {
            piece.link = target
            guard Self.claims(piece.text, anotherThan: host) else { return [piece] }
            return [piece, ProseBlock.Piece(text: " (\(Self.short(address)))")]
        }
        // Where it goes can't be opened from here, so that's in the text, once for each address.
        let isSaid = address.isEmpty || address.hasSuffix(text)
        guard !isSaid, told.insert(address).inserted else { return [piece] }
        return [piece, ProseBlock.Piece(text: " (\(address))")]
    }

    // The host is what somebody looks for here, so all of that is always there.
    private static func short(_ address: String) -> String {
        let start = address.range(of: "://")?.upperBound ?? address.startIndex
        let host = address[start...].firstIndex { "/?#".contains($0) } ?? address.endIndex
        let most = address.index(address.startIndex, offsetBy: 120, limitedBy: address.endIndex)
        let end = max(host, most ?? address.endIndex)
        return address[..<end] + (end < address.endIndex ? "\u{2026}" : "")
    }

    // True when the words of a link are an address with another host than the one it opens.
    private static func claims(_ words: String, anotherThan host: String) -> Bool {
        func bare(_ host: some StringProtocol) -> String {
            let host = host.lowercased()
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return words.split(whereSeparator: \.isWhitespace).contains { word in
            let word = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let scheme = word.range(of: "://")
            let rest = scheme.map { word[$0.upperBound...] } ?? word[...]
            let own = rest.prefix { !"/?#:\\".contains($0) }
            guard !own.isEmpty, bare(own) != bare(host) else { return false }
            if scheme != nil || own.hasPrefix("www.") { return true }
            // "README.md" is a file, and "example.com" and "example.md/login" are addresses.
            guard own.contains("."), own.first != "." else { return false }
            let ending = own.split(separator: ".").last ?? ""
            return rest[own.endIndex...].first == "/" || Self.endings.contains(String(ending))
        }
    }

    private static let endings: Set<String> = [
        "com", "org", "net", "io", "dev", "app", "gov", "edu", "co", "ai", "uk", "de", "eu",
    ]

    // HTML on lines of its own. What's in a <details> shows, and the rest is text.
    private mutating func html(_ text: String) {
        open = nil
        var pieces = Self.written(text.trimmingCharacters(in: .newlines))
        guard !pieces.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) else { return }
        // Where a tag was alone on its line.
        pieces[0].text = String(pieces[0].text.drop(while: \.isNewline))
        while pieces[pieces.count - 1].text.last?.isNewline == true {
            pieces[pieces.count - 1].text.removeLast()
        }
        blocks.append(ProseBlock(kind: .text, pieces: pieces))
    }

    // HTML as text, with its comments apart.
    private static func written(_ html: String) -> [ProseBlock.Piece] {
        var (pieces, rest) = ([ProseBlock.Piece](), html[...])
        func add(_ text: Substring, _ styles: Set<ProseBlock.Style> = []) {
            let text = styles.isEmpty ? plain(String(text)) : String(text)
            if !text.isEmpty { pieces.append(ProseBlock.Piece(text: text, styles: styles)) }
        }
        while let start = rest.range(of: "<!--"),
            let end = rest[start.upperBound...].range(of: "-->")
        {
            add(rest[..<start.lowerBound])
            add(rest[start.lowerBound..<end.upperBound], [.hint])
            rest = rest[end.upperBound...]
        }
        add(rest)
        return pieces
    }

    private static func plain(_ html: String) -> String {
        guard html.contains("<") else { return html }
        return html.replacing(/(?i)<br\s{0,9}\/?>\n?/, with: "\n")
            .replacing(/(?i)<\/?(?:details|summary)\b[^>]{0,180}>/, with: "")
    }

    // "[ ] " at the start of an item is a check box. It's a sign in the text, so it can't be
    // clicked.
    private mutating func tick(_ at: Int) {
        guard blocks[at].marker != nil, let first = blocks[at].pieces.first, first.styles.isEmpty,
            first.link == nil
        else { return }
        for (typed, sign) in [("[ ] ", "\u{2610}"), ("[x] ", "\u{2611}"), ("[X] ", "\u{2611}")]
        where first.text.hasPrefix(typed) {
            blocks[at].marker = sign
            blocks[at].pieces[0].text.removeFirst(typed.count)
        }
    }
}
