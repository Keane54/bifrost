// From what Apple's parser found to the blocks that are drawn (docs/behaviour/review-window.md,
// "What's been written"). The parser hands over HTML as it was typed, so this also reads that: a
// short list of tags does something, and the others only go. A tag that isn't closed, or not in
// order, does nothing at all, so its words are always there. What goes stays in the blocks as a
// piece that's gone, and ProseMarkdown compares all of it with what was typed.
import Foundation

struct ProseReader {
    private typealias Intent = PresentationIntent.IntentType

    // What comes one after the other: words of the Markdown, or a piece of the HTML in it.
    private enum Item {
        case words(String, Styling)
        case html(HTMLToken)
    }

    // What the parser says about some words, or about the place some HTML is in.
    private struct Styling {
        var parts: [Intent] = []
        var inline: InlinePresentationIntent = []
        var link: URL?
        var picture: URL?
        // Lines of HTML with no tag in them, so they stay as they are.
        var isAsTyped = false
    }

    // Where words are put.
    private enum Place: Equatable {
        case block(Int)
        case cell(Int, row: Int, column: Int)
    }

    // The words from one of these to the next are in one block: the block of the Markdown they're
    // in, and how many tags have begun a new one.
    private struct Spot: Equatable {
        var parser: Int
        var breaks: Int
    }

    private struct HTMLList {
        var id: Int
        var next: Int?
    }

    private var items: [(item: Item, styling: Styling)] = []
    // The tag that closes one, by their numbers, and the end of what goes with a script.
    private var ends: [Int: Int] = [:]
    private var closes: Set<Int> = []
    private var skips: [Int: Int] = [:]
    private let hidesHints: Bool
    private let isStart: Bool

    private var made: [ProseBlock] = []
    // The folds each block is in, by their number in made.
    private var foldsOf: [[Int]] = []
    private var place: Place?
    private var spot: Spot?
    // The last letter that shows in the place. nil: there's none yet.
    private var last: Character?
    private var wasBreak = false
    private var breaks = 0
    // The items of the Markdown whose mark has been drawn.
    private var begun: Set<Int> = []

    // What's open in the HTML.
    private var styles: [String: Int] = [:]
    private var links: [(id: Int, address: String?)] = []
    private var lists: [HTMLList] = []
    private var marks: [(list: Int, text: String)] = []
    private var quotes: [Int] = []
    private var headings: [(id: Int, level: Int)] = []
    private var folds: [(id: Int, block: Int)] = []
    private var foldCount = 0
    private var summary: (id: Int, block: Int)?
    private var tables: [Int] = []
    // The block of the table that's open, and what the next words begin in it.
    private var table: Int?
    private var cell: (row: Int, column: Int)?
    private var isNewRow = true

    init(_ read: AttributedString, hidesHints: Bool, isStart: Bool) {
        self.hidesHints = hidesHints
        self.isStart = isStart
        var before: Character?
        for run in read.runs {
            let text = String(read[run.range].characters)
            let inline = run.inlinePresentationIntent ?? []
            var styling = Styling(
                parts: run.presentationIntent?.components ?? [], inline: inline, link: run.link,
                picture: run.imageURL)
            if inline.contains(.inlineHTML) || inline.contains(.blockHTML)
                || styling.parts.isEmpty
            {
                let tokens = HTMLToken.read(
                    text, before: inline.contains(.inlineHTML) ? before : nil)
                styling.isAsTyped = !tokens.contains { $0.kind != .words && $0.isKnown }
                items += tokens.map { (.html($0), styling) }
            } else {
                items.append((.words(text, styling), styling))
            }
            before = text.last
        }
        pair()
    }

    // MARK: - Which tags belong together

    private mutating func pair() {
        let gone = matches { _, token in token.isDropped }
        // Only the outer ones. A tag in one of them closes nothing that's outside.
        var isInside = Array(repeating: false, count: items.count)
        var end = -1
        for at in items.indices {
            if at > end, let last = gone[at] {
                end = last
                skips[at] = last
            }
            isInside[at] = at <= end
        }
        var open: [Int] = []
        ends = matches({ at, token in !isInside[at] && token.isKnown && !token.isDropped }) {
            open += $0
        }
        closes = Set(ends.values)
        // The rest of the text has the other half of these.
        if isStart { for at in open { ends[at] = items.count } }
    }

    // Each name by itself, so two that cross each other still both work.
    private func matches(
        _ isMine: (Int, HTMLToken) -> Bool, rest: ([Int]) -> Void = { _ in }
    ) -> [Int: Int] {
        var (open, found) = ([String: [Int]](), [Int: Int]())
        for (at, one) in items.enumerated() {
            guard case .html(let token) = one.item, isMine(at, token) else { continue }
            if token.kind == .open {
                open[token.name, default: []].append(at)
            } else if token.kind == .close, let start = open[token.name]?.popLast() {
                found[start] = at
            }
        }
        for starts in open.values { rest(starts) }
        return found
    }

    // MARK: - The blocks

    mutating func blocks() -> [ProseBlock] {
        var skipped = -1
        for (at, one) in items.enumerated() {
            if let end = skips[at] { skipped = end }
            let isSkipped = at <= skipped
            switch one.item {
            case .words(let text, let styling):
                if isSkipped, hidesHints { gone(text) } else { words(text, styling) }
            case .html(let token):
                if isSkipped {
                    if hidesHints {
                        gone(token.source)
                    } else {
                        put(ProseBlock.Piece(text: token.source), one.styling)
                    }
                } else {
                    html(token, at, one.styling)
                }
            }
        }
        finish()
        return tree()
    }

    private mutating func html(_ token: HTMLToken, _ at: Int, _ styling: Styling) {
        switch token.kind {
        case .words:
            text(HTMLToken.plain(token.source[...]), styling)
        case .comment:
            guard !hidesHints else { return gone(token.source) }
            put(ProseBlock.Piece(text: token.source), styling)
        case .open:
            guard token.isTag(isPaired: ends[at] != nil) else {
                return put(ProseBlock.Piece(text: token.source, styles: open()), styling)
            }
            // In front of what it begins.
            gone(token.source)
            begin(token, at, styling)
        case .close:
            guard token.isTag(isPaired: closes.contains(at)) else {
                return put(ProseBlock.Piece(text: token.source, styles: open()), styling)
            }
            gone(token.source)
            end(token, at)
        }
    }

    // MARK: - Tags

    private mutating func begin(_ token: HTMLToken, _ at: Int, _ styling: Styling) {
        let end = ends[at]
        switch token.name {
        case "br": return put(ProseBlock.Piece(text: "\n"), styling, isBreak: true)
        case "img": return picture(token, styling)
        case "td", "th": return beginCell(token, styling)
        case "a": if let end { links.append((end, token.values["href"])) }
        case let name where HTMLToken.styles.contains(name):
            if end != nil { styles[name, default: 0] += 1 }
        default: break
        }
        guard HTMLToken.breaks.contains(token.name) else { return }
        breaks += 1
        switch token.name {
        case "hr" where cell == nil && summary == nil && !isInCell(styling):
            _ = make(.rule, styling)
            (place, spot) = (nil, nil)
        case "li":
            guard let list = lists.indices.last else { break }
            marks.removeAll { $0.list == lists[list].id }
            marks.append((lists[list].id, lists[list].next.map { "\($0)." } ?? "\u{2022}"))
            lists[list].next? += 1
        case "tr": isNewRow = true
        default: break
        }
        guard let end else { return }
        switch token.name {
        case "ul": lists.append(HTMLList(id: end))
        case "ol":
            let start = token.values["start"].flatMap { Int($0) } ?? 1
            lists.append(HTMLList(id: end, next: (0...999_999_999).contains(start) ? start : 1))
        case "blockquote": quotes.append(end)
        case "h1", "h2", "h3", "h4", "h5", "h6":
            headings.append((end, Int(token.name.dropFirst()) ?? 6))
        case "pre": styles["pre", default: 0] += 1
        case "table":
            tables.append(end)
            if tables.count == 1 { (table, cell, isNewRow) = (nil, nil, true) }
        case "details":
            guard cell == nil, summary == nil, !isInCell(styling),
                foldCount < ProseMarkdown.maxFolds,
                folds.count < ProseMarkdown.maxFoldDepth
            else { break }
            foldCount += 1
            folds.append((end, make(.fold, styling)))
        case "summary":
            // The first thing in its fold, or it's only words.
            guard let fold = folds.last, fold.block == made.count - 1, summary == nil,
                made[fold.block].pieces.allSatisfy(\.isGone)
            else { break }
            summary = (end, fold.block)
            begin(.block(fold.block), styling)
        default: break
        }
    }

    private mutating func end(_ token: HTMLToken, _ at: Int) {
        if closes.contains(at) {
            switch token.name {
            case "a": links.removeAll { $0.id == at }
            case "pre": styles["pre", default: 1] -= 1
            case let name where HTMLToken.styles.contains(name): styles[name, default: 1] -= 1
            case "ul", "ol":
                lists.removeAll { $0.id == at }
                marks.removeAll { $0.list == at }
            case "blockquote": quotes.removeAll { $0 == at }
            case "table":
                tables.removeAll { $0 == at }
                if tables.isEmpty { (table, cell) = (nil, nil) }
            case "details": folds.removeAll { $0.id == at }
            case "summary":
                if summary?.id == at { summary = nil }
            case let name where name.first == "h": headings.removeAll { $0.id == at }
            default: break
            }
        }
        if token.name == "td" || token.name == "th", tables.count == 1 { cell = nil }
        if token.name == "li", let list = lists.last { marks.removeAll { $0.list == list.id } }
        if HTMLToken.breaks.contains(token.name) { breaks += 1 }
    }

    // It isn't loaded, so it's what it shows in words, with a link to it.
    private mutating func picture(_ token: HTMLToken, _ styling: Styling) {
        let text = token.values["alt"].flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        var piece = ProseBlock.Piece(text: text ?? "Picture", styles: open())
        piece.address = links.last?.address ?? token.values["src"]
        put(piece, styling)
    }

    private mutating func beginCell(_ token: HTMLToken, _ styling: Styling) {
        breaks += 1
        // One without a table, or in a table in a table, is only apart from the one before it.
        guard tables.count == 1, !isInCell(styling), summary == nil else { return }
        let at: Int
        if let table {
            at = table
        } else {
            at = make(.table([]), styling)
            made[at].hasHeading = token.name == "th"
            (table, isNewRow) = (at, true)
        }
        if isNewRow { made[at].rows.append([]) }
        isNewRow = false
        let row = made[at].rows.count - 1
        made[at].rows[row].append([])
        cell = (row, made[at].rows[row].count - 1)
        (place, last) = (.cell(at, row: row, column: made[at].rows[row].count - 1), nil)
        spot = nil
    }

    // MARK: - Words

    private func open() -> Set<ProseBlock.Style> {
        var all: Set<ProseBlock.Style> = []
        func has(_ names: String...) -> Bool { names.contains { styles[$0, default: 0] > 0 } }
        if has("strong", "b") { all.insert(.bold) }
        if has("em", "i") { all.insert(.italic) }
        if has("s", "del") { all.insert(.struck) }
        if has("code", "kbd") { all.insert(.code) }
        return all
    }

    private mutating func words(_ text: String, _ styling: Styling) {
        let inline = styling.inline
        if inline.contains(.softBreak) || inline.contains(.lineBreak) {
            // GitHub begins a new line in a comment where the text does. A tag may have done so.
            if wasBreak { return gone(text) }
            return put(ProseBlock.Piece(text: "\n"), styling)
        }
        // The parser draws a line of its own.
        if case .thematicBreak? = styling.parts.first?.kind, cell == nil, summary == nil {
            begin(.block(make(.rule, styling)), styling)
            return
        }
        var piece = ProseBlock.Piece(text: text, styles: open())
        if inline.contains(.stronglyEmphasized) { piece.styles.insert(.bold) }
        if inline.contains(.emphasized) { piece.styles.insert(.italic) }
        if inline.contains(.strikethrough) { piece.styles.insert(.struck) }
        if inline.contains(.code) { piece.styles.insert(.code) }
        if styling.picture != nil, text.allSatisfy({ $0 == "\u{FFFC}" }) { piece.text = "Picture" }
        piece.address =
            (styling.link ?? styling.picture)?.absoluteString ?? links.last?.address
        put(piece, styling)
    }

    // The words between two tags. Lines and spaces are only there to be read in the source, except
    // where they're code.
    private mutating func text(_ text: String, _ styling: Styling) {
        var piece = ProseBlock.Piece(text: text, styles: open())
        piece.address = links.last?.address
        guard styles["pre", default: 0] == 0, !styling.isAsTyped else {
            // The end of the line that the block begins on isn't a line of it.
            if spot != here(styling), text.first == "\n" { piece.text.removeFirst() }
            return piece.text.isEmpty ? () : put(piece, styling)
        }
        var (own, isSpace) = ("", false)
        for letter in text {
            // A no-break space is a letter here, as somebody put it there.
            let isOne = letter.isWhitespace && letter != "\u{a0}"
            if !isOne { own.append(letter) } else if !isSpace { own.append(" ") }
            isSpace = isOne
        }
        if own.first == " ", last.map(\.isWhitespace) ?? true { own.removeFirst() }
        guard !own.isEmpty, own != " " || spot == here(styling) else { return }
        piece.text = own
        put(piece, styling)
    }

    private func here(_ styling: Styling) -> Spot {
        Spot(parser: styling.parts.first?.identity ?? -1, breaks: breaks)
    }

    private func isInCell(_ styling: Styling) -> Bool { cellOfMarkdown(styling) != nil }

    private func cellOfMarkdown(_ styling: Styling) -> (id: Int, row: Int, column: Int)? {
        guard styling.parts.count > 1, case .tableCell(let column) = styling.parts[0].kind else {
            return nil
        }
        // The heading is row 0, and the parser leaves out the cells with nothing in them.
        var (id, row) = (0, 0)
        for part in styling.parts {
            switch part.kind {
            case .tableRow(let index): row = index
            case .table: id = part.identity
            default: break
            }
        }
        return (id, row, column)
    }

    // Puts it where it belongs, and begins that place when it isn't there yet.
    private mutating func put(
        _ piece: ProseBlock.Piece, _ styling: Styling, isBreak: Bool = false
    ) {
        var piece = piece
        let now = here(styling)
        let isCode = piece.styles.contains(.code)
        // The place begins with its first word.
        if spot != now || last == nil, !isCode, !isLiteral(styling) {
            let own = piece.text.drop { $0.isWhitespace && $0 != "\u{a0}" }
            if own.count < piece.text.count { piece.text = String(own) }
            guard !piece.text.isEmpty else { return }
        }
        if spot != now {
            if let summary {
                separate(" ", .block(summary.block))
                language(styling)
            } else if let cell, let table {
                let place = Place.cell(table, row: cell.row, column: cell.column)
                separate("\n", place)
                language(styling)
                mark(styling, in: place)
            } else if let own = cellOfMarkdown(styling) {
                beginCell(own, styling)
            } else {
                begin(.block(make(kind(styling), styling)), styling)
            }
            spot = now
        }
        // Code that's in a cell or a summary has no block of its own.
        if case .codeBlock? = styling.parts.first?.kind, cell != nil || summary != nil {
            piece.styles.insert(.code)
        }
        if styles["pre", default: 0] > 0, cell != nil || summary != nil {
            piece.styles.insert(.code)
        }
        if summary != nil, piece.text == "\n" { piece.text = " " }
        guard let place else { return }
        add(piece, to: place)
        if let letter = piece.text.last { last = letter }
        wasBreak = isBreak
    }

    // Its lines and spaces are its own.
    private func isLiteral(_ styling: Styling) -> Bool {
        if case .codeBlock? = styling.parts.first?.kind { return true }
        return styles["pre", default: 0] > 0
    }

    private mutating func begin(_ place: Place, _ styling: Styling) {
        (self.place, last, wasBreak) = (place, nil, false)
        spot = here(styling)
    }

    // Two paragraphs in one cell are apart.
    private mutating func separate(_ sign: Character, _ place: Place) {
        let isSame = self.place == place
        self.place = place
        wasBreak = false
        guard isSame, let last, !last.isNewline, sign == "\n" || !last.isWhitespace else { return }
        add(ProseBlock.Piece(text: String(sign)), to: place)
        self.last = sign
    }

    // Code that isn't a block of its own has no place for its language.
    private mutating func language(_ styling: Styling) {
        guard case .codeBlock(let name?)? = styling.parts.first?.kind, name != "<none>" else {
            return
        }
        gone(name)
    }

    private mutating func mark(_ styling: Styling, in place: Place) {
        let own = takeMarks() + self.marks(styling.parts)
        guard !own.isEmpty else { return }
        add(ProseBlock.Piece(text: own.joined(separator: " ") + " "), to: place)
        last = " "
    }

    private mutating func beginCell(
        _ own: (id: Int, row: Int, column: Int), _ styling: Styling
    ) {
        var at = made.count - 1
        if at < 0 || tableID != own.id {
            var sides: [ProseBlock.Side] = []
            for part in styling.parts {
                guard case .table(let columns) = part.kind else { continue }
                sides = columns.map {
                    switch $0.alignment {
                    case .center: .centre
                    case .right: .right
                    default: .left
                    }
                }
            }
            at = make(.table(sides), styling)
            tableID = own.id
        }
        let columns = if case .table(let sides) = made[at].kind { sides.count } else { 0 }
        while made[at].rows.count <= own.row {
            made[at].rows.append(Array(repeating: [], count: columns))
        }
        // A cell that no column is there for isn't put anywhere, so the text shows as it was typed.
        guard own.column < columns else {
            place = nil
            return
        }
        let cell = Place.cell(at, row: own.row, column: own.column)
        if place == cell { separate("\n", cell) } else { (place, last) = (cell, nil) }
        wasBreak = false
        mark(styling, in: cell)
    }

    // The table of the Markdown that's the last block.
    private var tableID: Int?

    private mutating func add(_ piece: ProseBlock.Piece, to place: Place) {
        switch place {
        case .block(let at): made[at].pieces.append(piece)
        case .cell(let at, let row, let column): made[at].rows[row][column].append(piece)
        }
    }

    // It doesn't show, and stands where it was, so nothing's lost without a word.
    private mutating func gone(_ text: String) {
        let piece = ProseBlock.Piece(text: text, styles: [.gone])
        if let place { return add(piece, to: place) }
        if made.isEmpty {
            made.append(ProseBlock(kind: .text))
            foldsOf.append([])
        }
        let at = made.count - 1
        if let row = made[at].rows.indices.last, let column = made[at].rows[row].indices.last {
            made[at].rows[row][column].append(piece)
        } else {
            made[at].pieces.append(piece)
        }
    }

    // MARK: - A new block

    private func kind(_ styling: Styling) -> ProseBlock.Kind {
        switch styling.parts.first?.kind {
        case .header(let level)?: return .heading(level)
        case .codeBlock(let language)?: return .code(language == "<none>" ? nil : language)
        case .thematicBreak?: return .rule
        default: break
        }
        if styles["pre", default: 0] > 0 { return .code(nil) }
        return headings.last.map { .heading($0.level) } ?? .text
    }

    private mutating func takeMarks() -> [String] {
        defer { marks = [] }
        return marks.map(\.text)
    }

    // The marks of the lists of the Markdown that these words are the first of.
    private mutating func marks(_ parts: [Intent]) -> [String] {
        var (own, isOrdered) = ([String](), false)
        for part in parts.reversed() {
            switch part.kind {
            case .orderedList, .unorderedList: isOrdered = part.kind == .orderedList
            case .listItem(let number):
                guard begun.insert(part.identity).inserted else { break }
                own.append(isOrdered ? "\(number)." : "\u{2022}")
            default: break
            }
        }
        return own
    }

    private mutating func make(_ kind: ProseBlock.Kind, _ styling: Styling) -> Int {
        var block = ProseBlock(kind: kind)
        // The parser counts from 1, so these can't be one of its own.
        block.quotes = quotes.prefix(ProseMarkdown.maxNesting).map { -1 - $0 }
        block.depth = min(lists.count, ProseMarkdown.maxNesting)
        for part in styling.parts.reversed() {
            switch part.kind {
            case .blockQuote: block.quotes.append(part.identity)
            case .orderedList, .unorderedList: block.depth += 1
            default: break
            }
        }
        let own = takeMarks() + marks(styling.parts)
        if !own.isEmpty { block.marker = own.joined(separator: " ") }
        made.append(block)
        foldsOf.append(folds.map(\.block))
        // What comes after this in a table isn't in the same one any more.
        (tableID, table) = (nil, nil)
        return made.count - 1
    }

    // MARK: - At the end

    private mutating func finish() {
        var cells = made.reduce(0) { sum, block in
            sum + (block.rows.first?.count ?? 0) * (isHTML(block) ? 0 : block.rows.count)
        }
        var told: Set<String> = []
        for at in made.indices {
            if isHTML(made[at]) { Self.fill(&made[at], &cells) }
            Self.trim(&made[at].pieces, made[at].kind)
            tick(at)
            Self.tell(&made[at].pieces, &told)
            for row in made[at].rows.indices {
                for column in made[at].rows[row].indices {
                    Self.trim(&made[at].rows[row][column], .text)
                    Self.tell(&made[at].rows[row][column], &told)
                }
            }
        }
    }

    private func isHTML(_ block: ProseBlock) -> Bool { block.kind == .table([]) }

    // Every row as long as the longest. One over the limits is a line for each row.
    private static func fill(_ block: inout ProseBlock, _ cells: inout Int) {
        let columns = block.rows.map(\.count).max() ?? 0
        let own = columns * block.rows.count
        guard columns <= ProseMarkdown.maxColumns, cells + own <= ProseMarkdown.maxCells else {
            for (at, row) in block.rows.enumerated() {
                if at > 0 { block.pieces.append(ProseBlock.Piece(text: "\n")) }
                for (column, cell) in row.enumerated() {
                    if column > 0 { block.pieces.append(ProseBlock.Piece(text: " | ")) }
                    block.pieces += cell
                }
            }
            block.rows = []
            block.kind = .text
            return
        }
        cells += own
        block.kind = .table(Array(repeating: .left, count: columns))
        for row in block.rows.indices {
            block.rows[row] += Array(repeating: [], count: columns - block.rows[row].count)
        }
    }

    // A tag can leave the end of a line at the end of a block.
    private static func trim(_ pieces: inout [ProseBlock.Piece], _ kind: ProseBlock.Kind) {
        if case .code = kind { return }
        for at in pieces.indices.reversed() where !pieces[at].isGone {
            while let last = pieces[at].text.last, last == "\n" || last == " " {
                pieces[at].text.removeLast()
            }
            if !pieces[at].text.isEmpty { return }
        }
    }

    // "[ ] " at the start of an item is a check box. It's a sign in the text, so it can't be
    // clicked.
    private mutating func tick(_ at: Int) {
        guard made[at].marker != nil,
            let first = made[at].pieces.firstIndex(where: { !$0.isGone }),
            made[at].pieces[first].styles.isEmpty, made[at].pieces[first].address == nil
        else { return }
        for (typed, sign) in [("[ ] ", "\u{2610}"), ("[x] ", "\u{2611}"), ("[X] ", "\u{2611}")]
        where made[at].pieces[first].text.hasPrefix(typed) {
            made[at].marker = sign
            made[at].pieces[first].text.removeFirst(typed.count)
        }
    }

    // Says where a link goes when its words don't. They can be in several pieces, as in
    // "github**.com**", so it goes by all that have the same address after each other.
    private static func tell(_ pieces: inout [ProseBlock.Piece], _ told: inout Set<String>) {
        guard pieces.contains(where: { $0.address != nil }) else { return }
        var (all, group) = ([ProseBlock.Piece](), [ProseBlock.Piece]())
        func close() {
            guard let address = group.first(where: { !$0.isGone })?.address else {
                all += group
                group = []
                return
            }
            let words = group.filter { !$0.isGone }.map(\.text).joined()
            let link = Link(address)
            all += group.map { piece in
                var piece = piece
                piece.address = nil
                if !piece.isGone { piece.link = link.url }
                return piece
            }
            if let more = link.more(for: words, &told) {
                all.append(ProseBlock.Piece(text: " (\(more))"))
            }
            group = []
        }
        for piece in pieces {
            let address = group.first { !$0.isGone }?.address
            if !piece.isGone, !group.isEmpty, piece.address != address { close() }
            if piece.isGone, group.isEmpty { all.append(piece) } else { group.append(piece) }
        }
        close()
        pieces = all
    }

    // Puts what's in a fold inside of it.
    private func tree() -> [ProseBlock] {
        func from(_ start: Int, _ end: Int, depth: Int) -> [ProseBlock] {
            var (all, at) = ([ProseBlock](), start)
            while at < end {
                var block = made[at]
                var next = at + 1
                if block.kind == .fold {
                    while next < end, foldsOf[next].count > depth, foldsOf[next][depth] == at {
                        next += 1
                    }
                    block.inside = from(at + 1, next, depth: depth + 1)
                }
                all.append(block)
                at = next
            }
            return all
        }
        return from(0, made.count, depth: 0)
    }
}

// MARK: - Where a link goes

private struct Link {
    // Only one that may be opened.
    let url: URL?
    private let address: String

    init(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = URL(string: address)
        let scheme = target?.scheme?.lowercased()
        // A name in front of the host is only there to look like one.
        let isOpen =
            (scheme == "https" || scheme == "http") && target?.host()?.isEmpty == false
            && target?.user() == nil && target?.password() == nil
        url = isOpen ? target : nil
        self.address = isOpen ? target?.absoluteString ?? address : address
    }

    // What stands behind its words, or nil when they say enough.
    func more(for words: String, _ told: inout Set<String>) -> String? {
        if let host = url?.host() {
            return Self.claims(words, anotherThan: host) ? Self.short(address) : nil
        }
        // Where it goes can't be opened from here, so that's in the text, once for each address.
        let isSaid = address.isEmpty || address.hasSuffix(words)
        return !isSaid && told.insert(address).inserted ? address : nil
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
}
