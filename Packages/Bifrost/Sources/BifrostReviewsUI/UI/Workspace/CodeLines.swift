// Where the text is on the screen and the other way round: the row and the point of a place in it,
// the place under a point, and the next line up or down. Side by side each side is a text of its
// own, and unified has one text with the old and the new lines in it.
import AppKit
import BifrostReviews

// A place in the text, between two characters.
struct CodePlace: Hashable {
    var path: String
    // Side by side it's the side it's on. Unified it's the line's own, and an unchanged line goes
    // by its new one.
    var side: DiffSide
    var line: Int
    // In UTF-16 units from the start of the line.
    var at = 0

    var linePlace: LinePlace { LinePlace(path: path, side: side, line: line) }
}

@MainActor
struct CodeLines {
    typealias Spot = CodeRows.Spot

    let rows: CodeRows
    let drawn: (Spot, DiffSide) -> DrawnText?

    var isSideBySide: Bool { rows.geometry.isSideBySide }
    private var look: CodeLook { rows.geometry.look }

    // MARK: - Lines

    // Whose line it is that a row shows on a side. nil when there's none.
    func owner(_ row: CodeRow, on side: DiffSide) -> DiffSide? {
        if isSideBySide { return row.line(side) == nil ? nil : side }
        guard row.kind == .line else { return nil }
        return row.new > 0 ? .right : .left
    }

    func place(_ spot: Spot, on side: DiffSide, at: Int = 0) -> CodePlace? {
        let row = rows[spot]
        guard let own = owner(row, on: side), let line = row.line(own) else { return nil }
        return CodePlace(path: rows.files[spot.file].path, side: own, line: line, at: at)
    }

    func text(_ place: CodePlace) -> String {
        guard let file = rows.file(place.path) else { return "" }
        return rows.files[file].shown.diff?.line(place.line, place.side) ?? ""
    }

    func length(_ place: CodePlace) -> Int { text(place).utf16.count }

    // The row that shows a place, or nil when its line isn't there or is left out.
    func spot(of place: CodePlace) -> Spot? {
        guard var spot = rows.spot(of: place.linePlace), rows[spot].line(place.side) == place.line
        else { return nil }
        spot.row += rows.files[spot.file].piece(of: place.at, place.line, place.side)
        return spot
    }

    func isBefore(_ one: CodePlace, _ other: CodePlace) -> Bool {
        guard let a = spot(of: one), let b = spot(of: other) else { return false }
        return (a, one.at) < (b, other.at)
    }

    // The "Loading" that comes before any other line in a direction.
    func loading(from place: CodePlace, _ way: Int) -> Spot? {
        var here = spot(of: place) ?? rows.file(place.path).map { Spot(file: $0, row: 0) }
        while let spot = here {
            guard let next = way > 0 ? rows.after(spot) : rows.before(spot) else { return nil }
            switch rows[next].kind {
            case .loading: return next
            case .line: if self.spot(of: place).map({ isSameLine($0, next) }) != true { return nil }
            default: break
            }
            here = next
        }
        return nil
    }

    // A long line has more than one row.
    func isSameLine(_ one: Spot, _ other: Spot) -> Bool {
        let (a, b) = (rows[one], rows[other])
        return one.file == other.file && a.kind == .line && b.kind == .line && a.old == b.old
            && a.new == b.new
    }

    // An unchanged line goes by its new side outside of the viewer.
    func linePlace(_ place: CodePlace) -> LinePlace {
        guard let spot = spot(of: place), !rows[spot].isChanged, let line = rows[spot].line(.right)
        else { return place.linePlace }
        return LinePlace(path: place.path, side: .right, line: line)
    }

    // The row of the next line in a direction, over comments, gaps and folded files. only: just the
    // lines of that version. A file that's still loading stops it, as its lines would be skipped.
    func next(_ spot: Spot, _ way: Int, on side: DiffSide, only: DiffSide? = nil) -> Spot? {
        var here = spot
        while let next = way > 0 ? rows.after(here) : rows.before(here) {
            if rows[next].kind == .loading { return nil }
            if !isSameLine(next, spot), has(rows[next], on: side, only: only) { return next }
            here = next
        }
        return nil
    }

    func has(_ row: CodeRow, on side: DiffSide, only: DiffSide?) -> Bool {
        if let only { return row.line(only) != nil }
        return owner(row, on: side) != nil
    }

    // Side by side one line can go on for longer than the other.
    func hasText(_ spot: Spot, on side: DiffSide) -> Bool {
        owner(rows[spot], on: side).flatMap { drawn(spot, $0) } != nil
    }

    // The first or the last line there is, in one file or in all of them.
    func end(_ way: Int, on side: DiffSide, only: DiffSide? = nil, in file: Int? = nil) -> Spot? {
        let files = file.map { $0..<($0 + 1) } ?? rows.files.indices
        func look(_ files: some Sequence<Int>) -> Spot? {
            for file in files {
                let own = rows.files[file].rows
                let isIt = { (row: CodeRow) in has(row, on: side, only: only) }
                if let row = way < 0 ? own.firstIndex(where: isIt) : own.lastIndex(where: isIt) {
                    return Spot(file: file, row: row)
                }
            }
            return nil
        }
        return way < 0 ? look(files) : look(files.reversed())
    }

    // MARK: - Points

    // Where a place is drawn: the row of the code, and the row of text in it.
    func drawing(_ place: CodePlace, isLate: Bool = false) -> (
        spot: Spot, text: DrawnText, row: Int
    )? {
        guard let spot = spot(of: place), let text = drawn(spot, place.side) else { return nil }
        return (spot, text, min(text.row(of: place.at, isLate: isLate), text.lastRow))
    }

    // The caret at a place, without a width.
    func rect(_ place: CodePlace, isLate: Bool = false) -> NSRect? {
        guard let (spot, text, row) = drawing(place, isLate: isLate) else { return nil }
        let left = rows.geometry.side(place.side).lowerBound + look.gutter
        // Spaces can hang over the edge, and the caret can't go with them.
        let x = min(text.x(of: place.at, row: row), rows.geometry.text.width + look.margin / 2)
        return NSRect(
            x: left + x, y: rows.top(spot) + Double(row) * look.row, width: 0, height: look.row)
    }

    // The side under a point.
    func side(at x: Double) -> DiffSide {
        isSideBySide && x < rows.geometry.side(.right).lowerBound ? .left : .right
    }

    // The nearest place in the text of a side.
    func place(near point: NSPoint, on side: DiffSide) -> CodePlace? {
        guard let under = rows.spot(at: max(0, Double(point.y))) else { return nil }
        guard owner(rows[under], on: side) != nil else {
            // Between two lines it's the end of the one before.
            if let spot = next(under, -1, on: side), let place = place(spot, on: side) {
                return end(of: place)
            }
            return next(under, 1, on: side).flatMap { self.place($0, on: side) }
        }
        let row = (Double(point.y) - rows.top(under)) / look.row
        return place(under, on: side, row: Int(max(0, row)), x: textX(Double(point.x), side))
    }

    // From the left edge of the text.
    func textX(_ x: Double, _ side: DiffSide) -> Double {
        x - rows.geometry.side(side).lowerBound - look.gutter
    }

    func place(_ spot: Spot, on side: DiffSide, row: Int, x: Double) -> CodePlace? {
        guard var place = place(spot, on: side) else { return nil }
        guard let text = drawn(spot, place.side) else { return end(of: place) }
        place.at = text.place(at: x, row: row)
        return place
    }

    func end(of place: CodePlace) -> CodePlace {
        var place = place
        place.at = length(place)
        return place
    }
}
