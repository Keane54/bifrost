// The rows of the code, with their heights and places, all worked out by arithmetic before any view
// is made (docs/behaviour/review-code.md). That's what lets the view go anywhere in a
// million lines at once, and put a row back exactly where it was after anything has changed.
import BifrostReviews
import Foundation

struct CodeRow: Equatable {
    enum Kind: UInt8 {
        case header, card, gap, line
        // A file that isn't there yet, and one with nothing to draw.
        case loading, message
    }

    let kind: Kind
    var isChanged = false
    // The line on each side, or the first one of a gap. 0: none on that side.
    var old: Int32 = 0
    var new: Int32 = 0
    // A line: which piece of it (CodeText.piece). A gap: how many lines.
    // A card: which of the file's.
    var number: Int32 = 0

    func line(_ side: DiffSide) -> Int? {
        let line = side == .left ? old : new
        return kind == .line && line > 0 ? Int(line) : nil
    }

    // The new lines a gap stands for.
    var hidden: Range<Int> { Int(new)..<Int(new + number) }

    // A line goes by its new side when it has one.
    func place(in path: String) -> LinePlace? {
        line(.right).map { LinePlace(path: path, side: .right, line: $0) }
            ?? line(.left).map { LinePlace(path: path, side: .left, line: $0) }
    }
}

// The colours of the lines of a diff. Finding them reads a whole side at once, so that's done when
// the first line of it is drawn, and they stay for as long as the lines do.
@MainActor
final class LineColours {
    private var found: [DiffSide: CodeColours] = [:]
    private var asked: Set<DiffSide> = []

    // None while they aren't there yet. then: called once they are, and only when there are any.
    func line(
        _ line: Int, _ side: DiffSide, of diff: FileDiff, path: String,
        then: @escaping @MainActor () -> Void
    ) -> [CodeColour] {
        if let found = found[side] { return found.line(line) }
        guard asked.insert(side).inserted else { return [] }
        Task {
            let colours = await diff.colours(side, path: path)
            found[side] = colours
            if colours != .plain { then() }
        }
        return []
    }
}

// How wide the lines of a diff are. It's worked out once for each diff and font size, as a row's
// height depends on it whenever the window changes.
@MainActor
final class LineWidths {
    let diff: FileDiff
    let text: CodeText
    let colours: LineColours
    // In characters. A line that has to be measured is below 0 until it is.
    private var widths: [DiffSide: [Float]] = [:]
    private static let unknown: Float = -1
    private var notPlain: [DiffSide: Set<Int>] = [:]

    init(_ diff: FileDiff, text: CodeText, colours: LineColours) {
        self.diff = diff
        self.text = text
        self.colours = colours
    }

    func isPlain(_ line: Int, _ side: DiffSide) -> Bool {
        load(side)
        return notPlain[side]?.contains(line) != true
    }

    private func load(_ side: DiffSide) {
        guard widths[side] == nil else { return }
        let columns = diff.columns(side, tab: text.look.tab)
        widths[side] = columns.map { $0.map(Float.init) ?? Self.unknown }
        notPlain[side] = Set(columns.indices.lazy.filter { columns[$0] == nil }.map { $0 + 1 })
    }

    // In points, with what stands behind it.
    func width(_ line: Int, _ side: DiffSide) -> Double {
        load(side)
        guard let known = widths[side]?[line - 1] else { return 0 }
        let note = Double(note(line, side).utf8.count) * text.look.character
        if known >= 0 { return Double(known) * text.look.character + note }
        let string = CodeText.visible(diff.line(line, side))
        // One that goes on in pieces is wider than any window.
        let width =
            string.utf16.count > CodeText.piece
            ? Double(string.utf16.count) * text.look.character : text.natural(string)
        widths[side]?[line - 1] = Float(width / text.look.character)
        return width + note
    }

    func note(_ line: Int, _ side: DiffSide) -> String {
        diff.lineEnd(line, side).map(CodeText.note) ?? ""
    }

    // How many rows of the code the line gets.
    func pieces(_ line: Int?, _ side: DiffSide) -> Int {
        guard let line, width(line, side) > Double(CodeText.piece) * text.look.character else {
            return 1
        }
        return CodeText.pieces(CodeText.visible(diff.line(line, side))).count
    }
}

// The rows of one file, and where each is below the top of the file.
@MainActor
struct FileRows {
    let shown: FileShown
    let cards: [CardPlace]
    let rows: [CodeRow]
    let widths: LineWidths?
    // One more than there are rows, so the last is the height of it all.
    private(set) var tops: [Double] = []

    var path: String { shown.path }
    var height: Double { tops.last ?? 0 }

    init(_ shown: FileShown, cards: [CardPlace], layout: DiffLayout, widths: LineWidths?) {
        self.shown = shown
        self.cards = cards
        self.widths = widths
        rows = Self.rows(shown, cards, layout, widths)
    }

    private static func rows(
        _ shown: FileShown, _ cards: [CardPlace], _ layout: DiffLayout, _ widths: LineWidths?
    ) -> [CodeRow] {
        var rows = [CodeRow(kind: .header)]
        guard !shown.folded else { return rows }
        func add(_ cards: [Int]?) {
            rows += (cards ?? []).map { CodeRow(kind: .card, number: Int32($0)) }
        }
        var waiting: [LinePlace: [Int]] = [:]
        for (index, card) in cards.enumerated() {
            if let under = card.under { waiting[under, default: []].append(index) }
        }
        add(cards.indices.filter { cards[$0].under == nil })
        guard let diff = shown.diff else {
            // The others wait here for their lines, as a box without a row would lose the keyboard.
            add(waiting.values.flatMap { $0 }.sorted())
            return rows + [CodeRow(kind: .loading)]
        }
        let lines = diff.rows(layout, opened: shown.opened)
        rows.reserveCapacity(rows.count + lines.count + 1)
        if diff.kind == .text, diff.changes.isEmpty { rows.append(CodeRow(kind: .message)) }
        for line in lines {
            switch line {
            case .message: rows.append(CodeRow(kind: .message))
            case .line(let old, let new, let isChanged):
                let pieces = max(
                    widths?.pieces(old, .left) ?? 1, widths?.pieces(new, .right) ?? 1)
                for piece in 0..<pieces {
                    rows.append(
                        CodeRow(
                            kind: .line, isChanged: isChanged, old: Int32(old ?? 0),
                            new: Int32(new ?? 0), number: Int32(piece)))
                }
                guard !waiting.isEmpty else { continue }
                for (side, number) in [(DiffSide.left, old), (.right, new)] {
                    guard let number else { continue }
                    let place = LinePlace(path: shown.path, side: side, line: number)
                    add(waiting.removeValue(forKey: place))
                }
            case .gap(let old, let new):
                rows.append(
                    CodeRow(
                        kind: .gap, old: Int32(old.lowerBound), new: Int32(new.lowerBound),
                        number: Int32(new.count)))
                // A comment on a line that's left out shows under the gap.
                let hidden = waiting.keys.filter {
                    ($0.side == .left ? old : new).contains($0.line)
                }
                for place in hidden.sorted(by: { $0.line < $1.line }) {
                    add(waiting.removeValue(forKey: place))
                }
            }
        }
        // One whose line isn't in the file any more is never dropped, as somebody wrote it.
        add(waiting.values.flatMap { $0 }.sorted())
        return rows
    }

    // MARK: - Heights

    mutating func measure(in geometry: CodeGeometry, cards heights: [String: Double]) {
        let look = geometry.look
        let text = geometry.text
        var (tops, top) = ([Double](), 0.0)
        tops.reserveCapacity(rows.count + 1)
        for row in rows {
            tops.append(top)
            switch row.kind {
            case .header: top += look.header
            case .gap: top += look.gap
            case .loading, .message: top += look.message
            case .card: top += heights[cards[Int(row.number)].id] ?? look.card
            case .line:
                top += look.row * Double(max(taken(row, .left, text), taken(row, .right, text)))
            }
        }
        tops.append(top)
        self.tops = tops
    }

    // How many rows of text a side of the row takes.
    private func taken(_ row: CodeRow, _ side: DiffSide, _ text: CodeText) -> Int {
        guard let line = row.line(side), let widths else { return 1 }
        // An unchanged line is the same on both sides.
        if side == .left, !row.isChanged, row.new > 0 { return 1 }
        guard widths.width(line, side) > text.width + 0.01 else { return 1 }
        let piece = self.text(row, side)
        return piece.map { text.cut($0.text + $0.note, isPlain: $0.isPlain).count } ?? 1
    }

    // The text of a side of the row as it's drawn, where that starts in its line, and what stands
    // behind it.
    struct Text {
        var text: String
        var note = ""
        var start = 0
        var isPlain: Bool
    }

    func text(_ row: CodeRow, _ side: DiffSide) -> Text? {
        guard let line = row.line(side), let widths else { return nil }
        let isPlain = widths.isPlain(line, side)
        let raw = widths.diff.line(line, side)
        let text = isPlain ? raw : CodeText.visible(raw)
        let pieces = text.utf8.count > CodeText.piece ? CodeText.pieces(text) : []
        let number = Int(row.number)
        // The other side of the row goes on for longer.
        guard number < max(1, pieces.count) else { return nil }
        let note = number + 1 >= pieces.count ? widths.note(line, side) : ""
        guard pieces.count > 1 else { return Text(text: text, note: note, isPlain: isPlain) }
        return Text(
            text: (text as NSString).substring(with: pieces[number]), note: note,
            start: pieces[number].location, isPlain: isPlain)
    }

    // MARK: - Finding a row

    // The row at a height below the top of the file.
    func row(at y: Double) -> Int {
        max(0, min(rows.count - 1, tops.firstIndex(after: y) - 1))
    }

    // The row of a line, or the gap it's in, or else the nearest one. nil when no line shows.
    func row(of line: Int, _ side: DiffSide, piece: Int = 0) -> Int? {
        // The last line of that side a row stands for, or nil for a row without any.
        func end(_ row: CodeRow) -> Int? {
            guard row.kind == .gap else { return row.line(side) }
            return Int((side == .left ? row.old : row.new) + row.number) - 1
        }
        // The first row that gets as far as the line. The numbers only ever go up, and a row
        // without one counts as the next that has one.
        var (low, high) = (0, rows.count)
        while low < high {
            let middle = (low + high) / 2
            let next = (middle..<high).first { end(rows[$0]) != nil }
            if let next, let own = end(rows[next]), own < line {
                low = next + 1
            } else {
                high = middle
            }
        }
        guard let index = rows[low...].firstIndex(where: { end($0) != nil }) else {
            return rows.lastIndex { $0.kind == .gap || $0.kind == .line }
        }
        return rows[index].line(side) == line ? min(index + piece, rows.count - 1) : index
    }

    // Which piece of its line has a place in it.
    func piece(of at: Int, _ line: Int, _ side: DiffSide) -> Int {
        guard at > 0, let widths, widths.pieces(line, side) > 1 else { return 0 }
        return CodeText.pieces(widths.diff.line(line, side)).lastIndex { $0.location <= at } ?? 0
    }
}

extension [Double] {
    // The first one that's more than the value. They have to be in order.
    fileprivate func firstIndex(after value: Double) -> Int {
        var (low, high) = (0, count)
        while low < high {
            let middle = (low + high) / 2
            if self[middle] <= value { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

// Where the sides are in the width there is.
@MainActor
struct CodeGeometry {
    let look: CodeLook
    let layout: DiffLayout
    let width: Double
    let text: CodeText

    init(size: Double, layout: DiffLayout, width: Double) {
        look = CodeLook(size: size, layout: layout)
        self.layout = layout
        self.width = width
        let side = layout == .sideBySide ? (width / 2).rounded(.down) : width
        text = CodeText(
            look: look,
            width: max(
                Double(look.fewest) * look.character, side - look.gutter - look.margin))
    }

    var isSideBySide: Bool { layout == .sideBySide }

    // Unified has one side for both.
    var sides: [DiffSide] { isSideBySide ? [.left, .right] : [.right] }

    func side(_ side: DiffSide) -> Range<Double> {
        guard isSideBySide else { return 0..<max(1, width) }
        let middle = (width / 2).rounded(.down)
        return side == .left ? 0..<max(1, middle) : middle..<max(middle + 1, width)
    }

}

// MARK: - All of the files

@MainActor
struct CodeRows {
    struct Spot: Hashable, Comparable {
        var file: Int
        var row: Int

        static func < (left: Spot, right: Spot) -> Bool {
            (left.file, left.row) < (right.file, right.row)
        }
    }

    private(set) var geometry: CodeGeometry
    private(set) var files: [FileRows] = []
    // Where each file starts, and then where the last one ends.
    private(set) var tops: [Double] = [0]
    // How high the comments are that have been measured, by ID.
    private(set) var cardHeights: [String: Double] = [:]
    private var index: [String: Int] = [:]

    init(geometry: CodeGeometry) { self.geometry = geometry }

    var height: Double { (tops.last ?? 0) + (files.isEmpty ? 0 : geometry.look.end) }

    // MARK: - Changing them

    // Only the files that differ are worked out again. true when anything did.
    mutating func show(
        _ shown: [FileShown], cards: [CardPlace], geometry new: CodeGeometry
    ) -> Bool {
        let old = geometry
        let isSameText = old.look.size == new.look.size
        let isSame = isSameText && old.layout == new.layout && old.width == new.width
        let byFile = Dictionary(grouping: cards, by: \.path)
        let ids = Set(cards.map(\.id))
        cardHeights = cardHeights.filter { ids.contains($0.key) }
        geometry = new
        var hasChanged = !isSame || shown.count != files.count
        let was = files
        files = shown.enumerated().map { at, file in
            let own = byFile[file.path] ?? []
            let before = index[file.path].map { was[$0] }
            if let before, isSame, before.shown == file, before.cards == own {
                if index[file.path] != at { hasChanged = true }
                return before
            }
            hasChanged = true
            var widths = before?.widths
            let isSameDiff = widths?.diff == file.diff
            if !isSameText || !isSameDiff {
                // Another size leaves the colours as they are.
                let colours = isSameDiff ? widths?.colours : nil
                widths = file.diff.map {
                    LineWidths($0, text: new.text, colours: colours ?? LineColours())
                }
            }
            var rows =
                before.flatMap { before in
                    old.layout == new.layout && isSameText && before.shown == file
                        && before.cards == own ? before : nil
                } ?? FileRows(file, cards: own, layout: new.layout, widths: widths)
            rows.measure(in: new, cards: cardHeights)
            return rows
        }
        guard hasChanged else { return false }
        index = Dictionary(
            files.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
        addUp()
        return true
    }

    mutating func set(cards heights: [String: Double]) {
        cardHeights.merge(heights) { $1 }
        for at in files.indices where files[at].cards.contains(where: { heights[$0.id] != nil }) {
            files[at].measure(in: geometry, cards: cardHeights)
        }
        addUp()
    }

    private mutating func addUp() {
        tops = [0]
        tops.reserveCapacity(files.count + 1)
        var top = 0.0
        for file in files {
            top += file.height
            tops.append(top)
        }
    }

    // MARK: - Asking them

    subscript(spot: Spot) -> CodeRow { files[spot.file].rows[spot.row] }

    func file(_ path: String) -> Int? { index[path] }

    func top(_ spot: Spot) -> Double { tops[spot.file] + files[spot.file].tops[spot.row] }

    func bottom(_ spot: Spot) -> Double { tops[spot.file] + files[spot.file].tops[spot.row + 1] }

    // The file at a height, which is the first or the last one beyond the ends.
    func file(at y: Double) -> Int? {
        files.isEmpty ? nil : max(0, min(files.count - 1, tops.firstIndex(after: y) - 1))
    }

    func spot(at y: Double) -> Spot? {
        file(at: y).map { Spot(file: $0, row: files[$0].row(at: y - tops[$0])) }
    }

    func after(_ spot: Spot) -> Spot? {
        if spot.row + 1 < files[spot.file].rows.count {
            return Spot(file: spot.file, row: spot.row + 1)
        }
        return spot.file + 1 < files.count ? Spot(file: spot.file + 1, row: 0) : nil
    }

    func before(_ spot: Spot) -> Spot? {
        if spot.row > 0 { return Spot(file: spot.file, row: spot.row - 1) }
        guard spot.file > 0 else { return nil }
        return Spot(file: spot.file - 1, row: files[spot.file - 1].rows.count - 1)
    }

    // Every row that has something between the two heights.
    func spots(_ range: Range<Double>) -> [Spot] {
        guard var spot = spot(at: range.lowerBound), top(spot) < range.upperBound else { return [] }
        var spots = bottom(spot) > range.lowerBound ? [spot] : []
        while let next = after(spot), top(next) < range.upperBound {
            spots.append(next)
            spot = next
        }
        return spots
    }

    func spot(of place: LinePlace, piece: Int = 0) -> Spot? {
        guard let file = index[place.path] else { return nil }
        let rows = files[file]
        guard let row = rows.row(of: place.line, place.side, piece: piece) else { return nil }
        return Spot(file: file, row: row)
    }
}
