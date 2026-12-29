// What somebody wrote, read as Markdown (docs/behaviour/review-window.md, "What's been written").
// Apple's parser does the reading, and ProseReader puts what it finds in blocks. The text can come
// from anybody, so every word of it shows, and nothing in it is loaded or run.
import Foundation

package struct ProseBlock: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case text
        case heading(Int)
        // What stands behind the backticks, such as "swift" or "suggestion".
        case code(String?)
        case table([Side])
        case rule
        // A line that opens, from <details>. The pieces are that line, and inside is the rest.
        case fold
        // It couldn't be read, or a word would have gone missing. It shows as it was typed.
        case raw
    }

    package enum Side: Sendable { case left, centre, right }

    // What's gone is a tag, or something in HTML that nobody's meant to see. It's only there until
    // the blocks are compared with what was typed.
    package enum Style: Sendable { case bold, italic, struck, code, gone }

    package struct Piece: Sendable, Equatable {
        package var text: String
        package var styles: Set<Style> = []
        // Only ever http or https.
        package var link: URL?
        // Where a link goes as it was typed, until that's been looked at.
        var address: String?
        var isGone: Bool { styles.contains(.gone) }
    }

    package var kind: Kind
    package var pieces: [Piece] = []
    // The rows of a table with their cells, the heading first.
    package var rows: [[[Piece]]] = []
    // Every table of Markdown has a heading, and one in HTML may not.
    package var hasHeading = true
    // What a fold opens to.
    package var inside: [ProseBlock] = []
    // The quotes it's in, by what tells one from the next, from the outside in.
    package var quotes: [Int] = []
    // How many lists it's in, and what stands before the first block of an item.
    package var depth = 0
    package var marker: String?

    package var text: String {
        (rows.isEmpty ? [pieces] : rows.flatMap { $0 }).map { $0.map(\.text).joined() }
            .joined(separator: "\n")
    }

    // Its lines don't wrap in a panel, so it can be wider than that.
    var canBeWide: Bool {
        switch kind {
        case .code, .table: true
        case .text, .heading, .rule, .fold, .raw: false
        }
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

    // Folds in one text, and in each other. One more than that shows what's in it.
    static let maxFolds = 100
    static let maxFoldDepth = 5

    // hidesHints: leave out the comments of HTML and what's in a script, as GitHub does. In your
    // own words they show, as you'd send them without knowing.
    // isStart: there's more of the text, so what's open at the end isn't a mistake.
    package static func blocks(
        _ text: String, hidesHints: Bool = false, isStart: Bool = false
    ) -> [ProseBlock] {
        guard !isNested(text) else { return raw(text) }
        var all: [ProseBlock] = []
        for (index, part) in parts(text).enumerated() {
            var blocks =
                part.isTable
                ? raw(part.text) : read(part.text, hidesHints: hidesHints, isStart: isStart)
            // Each part counts its quotes from the start again.
            if index > 0 { move(&blocks, by: index << 32) }
            all += blocks
        }
        return all
    }

    private static func move(_ blocks: inout [ProseBlock], by step: Int) {
        for at in blocks.indices {
            blocks[at].quotes = blocks[at].quotes.map { $0 + step }
            move(&blocks[at].inside, by: step)
        }
    }

    // Every fold with what's in it right under it, for where nothing can open.
    package static func unfolded(_ blocks: [ProseBlock]) -> [ProseBlock] {
        blocks.flatMap { block -> [ProseBlock] in
            var own = block
            own.inside = []
            return [own] + unfolded(block.inside)
        }
    }

    private static func raw(_ text: String) -> [ProseBlock] {
        [ProseBlock(kind: .raw, pieces: [ProseBlock.Piece(text: text)])]
    }

    private static func read(_ text: String, hidesHints: Bool, isStart: Bool) -> [ProseBlock] {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let read = try? AttributedString(markdown: text, options: options) else {
            return raw(text)
        }
        var reader = ProseReader(read, hidesHints: hidesHints, isStart: isStart)
        let blocks = reader.blocks()
        guard isWhole(text, blocks) else { return raw(text) }
        let shown = shown(blocks)
        // One that's only hints has nothing to say, and any other text has.
        let isEmpty = shown.isEmpty && blocks.isEmpty && !text.allSatisfy(\.isWhitespace)
        return isEmpty ? raw(text) : shown
    }

    // Without what's gone, and the blocks that had nothing else.
    private static func shown(_ blocks: [ProseBlock]) -> [ProseBlock] {
        blocks.compactMap { block in
            var block = block
            block.pieces.removeAll { $0.isGone || $0.text.isEmpty }
            for row in block.rows.indices {
                for column in block.rows[row].indices {
                    block.rows[row][column].removeAll { $0.isGone || $0.text.isEmpty }
                }
            }
            block.inside = shown(block.inside)
            let isEmpty = block.pieces.allSatisfy(\.text.isEmpty)
            switch block.kind {
            case .fold where block.inside.isEmpty:
                block.kind = .text
                return isEmpty ? nil : block
            case .fold where isEmpty: block.pieces = [ProseBlock.Piece(text: "Details")]
            case .text where block.marker == nil && isEmpty: return nil
            default: break
            }
            return block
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
        let shown = unfolded(blocks).lazy.flatMap { block -> String in
            let language = if case .code(let name) = block.kind { name ?? "" } else { "" }
            // What's gone from round the rows of a table is with the table itself.
            let own = block.rows.isEmpty ? "" : block.pieces.map(\.text).joined()
            return "\(block.marker ?? "")\(language)\(own)\(block.text)"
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
    // of a character such as "&amp;", and a mark that's drawn as something else. A tag is in the
    // blocks as a piece that's gone, so only ProseReader decides what one is.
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
                case let one where one.isLetter || one.isNumber: letters.append(one)
                default: break
                }
                at += 1
            }
        }
        return letters
    }
}
