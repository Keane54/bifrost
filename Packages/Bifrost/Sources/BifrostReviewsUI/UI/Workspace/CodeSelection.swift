// The caret and what's selected in the code (docs/behaviour/review-code.md, "The caret"). The
// caret is the moving end of what's selected. None of it depends on what can be seen, and the moves
// are the ones a text view of macOS makes for the same keys.
import AppKit
import BifrostFoundation
import BifrostReviews

@MainActor
struct CodeSelection {
    typealias Spot = CodeRows.Spot

    struct Mark: Equatable {
        // The end that stays and the one that moves. Without a selection they're the same.
        var fixed: CodePlace
        var moving: CodePlace
        // The version it's of, for one that was made side by side and is now shown unified.
        var side: DiffSide?

        init(_ fixed: CodePlace, _ moving: CodePlace? = nil, side: DiffSide? = nil) {
            self.fixed = fixed
            self.moving = moving ?? fixed
            self.side = side
        }

        var isEmpty: Bool { fixed == moving }
    }

    // A selection from top to bottom. It only ever has lines of one version, as old and new ones
    // in between each other are no text that anybody wrote.
    struct Part {
        var side: DiffSide
        var from: CodePlace
        var to: CodePlace
        var first: Spot
        var last: Spot

        var isEmpty: Bool { from == to }
    }

    enum Step { case character, word, row, rowEnd, line, page, all }

    private(set) var mark: Mark?
    // The caret is at the end of a row whose line goes on in the next one.
    private(set) var isLate = false
    // How far from the left the caret wants to be, while it goes up and down.
    private var goal: Double?

    var caret: CodePlace? { mark?.moving }
    var isEmpty: Bool { mark?.isEmpty ?? true }

    init(_ mark: Mark? = nil) { self.mark = mark }

    // MARK: - What's selected

    // nil when an end can't be found. In a folded file it can't, so nothing of it is copied or
    // commented on.
    func part(_ lines: CodeLines) -> Part? {
        guard let mark, let fixed = lines.spot(of: mark.fixed),
            let moving = lines.spot(of: mark.moving)
        else { return nil }
        let isDown = (fixed, mark.fixed.at) <= (moving, mark.moving.at)
        let side = side(mark, lines.rows[fixed], lines.rows[moving], lines)
        var part = Part(
            side: side, from: isDown ? mark.fixed : mark.moving,
            to: isDown ? mark.moving : mark.fixed, first: isDown ? fixed : moving,
            last: isDown ? moving : fixed)
        // An end on a line of the other version goes back to the nearest one that's in it.
        if lines.rows[part.last].line(side) == nil {
            guard let spot = lines.next(part.last, -1, on: side, only: side), spot >= part.first,
                let place = lines.place(spot, on: side)
            else {
                (part.to, part.last) = (part.from, part.first)
                return part
            }
            (part.to, part.last) = (lines.end(of: place), spot)
        }
        if lines.rows[part.first].line(side) == nil {
            guard let spot = lines.next(part.first, 1, on: side, only: side), spot <= part.last,
                let place = lines.place(spot, on: side)
            else {
                (part.from, part.first) = (part.to, part.last)
                return part
            }
            (part.from, part.first) = (place, spot)
        }
        return part
    }

    // Unified, it's the version of the line it starts on. An unchanged line is in both, and then
    // the line it has got to says which.
    private func side(
        _ mark: Mark, _ fixed: CodeRow, _ moving: CodeRow, _ lines: CodeLines
    ) -> DiffSide {
        if lines.isSideBySide { return mark.fixed.side }
        if let side = mark.side { return side }
        if fixed.isChanged { return mark.fixed.side }
        return moving.isChanged ? mark.moving.side : .right
    }

    // What of a row is selected, in its line, and whether that goes on into the next one.
    static func selected(
        _ spot: Spot, on side: DiffSide, _ part: Part?, _ lines: CodeLines
    ) -> (range: Range<Int>?, goesOn: Bool) {
        guard let part, !part.isEmpty, part.first <= spot, spot <= part.last,
            lines.rows[spot].line(part.side) != nil, !lines.isSideBySide || part.side == side
        else { return (nil, false) }
        let from = lines.isSameLine(spot, part.first) ? part.from.at : 0
        let isLast = lines.isSameLine(spot, part.last)
        return (from..<max(from, isLast ? part.to.at : .max), !isLast)
    }

    // The text as it is in the file, with a new line between two lines. A file that isn't loaded
    // yet is named in it, so nobody takes it for all of them. nil with nothing selected.
    func text(_ lines: CodeLines) -> String? {
        guard let part = part(lines), !part.isEmpty else { return nil }
        var text: [String] = []
        each(part, lines) { spot in
            guard let line = lines.rows[spot].line(part.side) else {
                let path = lines.rows.files[spot.file].path
                return text.append("\(withoutHiddenCharacters(path)): not loaded")
            }
            let whole = lines.text(
                CodePlace(path: lines.rows.files[spot.file].path, side: part.side, line: line))
            let from = lines.isSameLine(spot, part.first) ? part.from.at : 0
            let to = lines.isSameLine(spot, part.last) ? part.to.at : whole.utf16.count
            text.append(
                (whole as NSString).substring(
                    with: NSRange(location: from, length: max(0, to - from))))
        }
        return text.joined(separator: "\n")
    }

    // Once for each line of a part, and for each file in it that's still loading.
    private func each(_ part: Part, _ lines: CodeLines, _ body: (Spot) -> Void) {
        var spot: Spot? = part.first
        while let here = spot, here <= part.last {
            let row = lines.rows[here]
            let isStart = row.number == 0 || here == part.first
            if row.kind == .loading || row.line(part.side) != nil && isStart { body(here) }
            spot = lines.rows.after(here)
        }
    }

    // The lines of what's selected, one place for each file it touches.
    func places(_ lines: CodeLines) -> [FindingPlace] {
        part(lines).map { $0.isEmpty ? [] : places($0, lines) } ?? []
    }

    // The last of them, and the caret's line when nothing's selected.
    func lastPlace(_ lines: CodeLines) -> FindingPlace? {
        part(lines).flatMap { places($0, lines).last }
    }

    private func places(_ part: Part, _ lines: CodeLines) -> [FindingPlace] {
        var files: [Int: (old: ClosedRange<Int>?, new: ClosedRange<Int>?, isChanged: Bool)] = [:]
        // One that ends before the first letter of a line has nothing of that line.
        let endsBefore = part.to.at == 0 && !lines.isSameLine(part.first, part.last)
        each(part, lines) { spot in
            if endsBefore, spot == part.last { return }
            let row = lines.rows[spot]
            var file = files[spot.file] ?? (nil, nil, false)
            func with(_ range: ClosedRange<Int>?, _ line: Int?) -> ClosedRange<Int>? {
                guard let line else { return range }
                return min(range?.lowerBound ?? line, line)...max(range?.upperBound ?? line, line)
            }
            // Side by side a changed row can have a line of the other version in it.
            if part.side == .left || !row.isChanged { file.old = with(file.old, row.line(.left)) }
            if part.side == .right || !row.isChanged { file.new = with(file.new, row.line(.right)) }
            file.isChanged = file.isChanged || row.isChanged
            files[spot.file] = file
        }
        return files.sorted { $0.key < $1.key }.compactMap { file, has in
            // Lines that didn't change go by their new side.
            let side = part.side == .left && has.isChanged ? DiffSide.left : .right
            guard let range = side == .left ? has.old : has.new else { return nil }
            return FindingPlace(
                path: lines.rows.files[file].path, line: range.upperBound, side: side,
                startLine: range.count > 1 ? range.lowerBound : nil)
        }
    }

    // MARK: - Changing it

    mutating func put(_ mark: Mark?) {
        self.mark = mark
        (isLate, goal) = (false, nil)
    }

    // The lines have other text now, and one that got shorter has no such column any more. In a
    // file that's still loading nobody knows yet.
    mutating func fit(_ lines: CodeLines) {
        func fitted(_ place: CodePlace) -> CodePlace {
            guard let file = lines.rows.file(place.path), lines.rows.files[file].shown.diff != nil
            else { return place }
            var place = place
            place.at = min(place.at, lines.length(place))
            return place
        }
        mark = mark.map { Mark(fitted($0.fixed), fitted($0.moving), side: $0.side) }
    }

    // Only the caret stays.
    mutating func collapse() { put(caret.map { Mark($0) }) }

    // Before another layout: the same lines, each by its own version and number.
    func carried(_ lines: CodeLines) -> CodeSelection {
        guard let mark, !mark.isEmpty, let part = part(lines), !part.isEmpty,
            let first = lines.rows[part.first].line(part.side),
            let last = lines.rows[part.last].line(part.side)
        else { return CodeSelection(caret.map { Mark($0) }) }
        var (from, to) = (part.from, part.to)
        (from.side, from.line, to.side, to.line) = (part.side, first, part.side, last)
        let isDown = lines.spot(of: mark.fixed) == part.first && mark.fixed.at == part.from.at
        return CodeSelection(Mark(isDown ? from : to, isDown ? to : from, side: part.side))
    }

    // After another layout.
    mutating func settle(_ lines: CodeLines) {
        func settled(_ place: CodePlace) -> CodePlace {
            lines.spot(of: place).flatMap { lines.place($0, on: place.side, at: place.at) } ?? place
        }
        mark = mark.map {
            Mark(
                settled($0.fixed), settled($0.moving),
                side: lines.isSideBySide || $0.isEmpty ? nil : $0.side)
        }
        fit(lines)
        (isLate, goal) = (false, nil)
    }

    // MARK: - Moving

    // way: 1 is on and down, -1 is back and up. page: how far a page is, in points. It returns
    // whether there was anywhere to go.
    mutating func move(
        _ step: Step, _ way: Int, extends: Bool, in lines: CodeLines, page: Double = 0
    ) -> Bool {
        guard let mark else { return false }
        guard let spot = lines.spot(of: mark.moving),
            let (_, text, row) = lines.drawing(
                mark.moving, isLate: isLate)
        else { return comeBack(from: mark.moving, step, way, lines) }
        let side = mark.moving.side
        // While it's extended from a changed line, the lines of the other version are passed over.
        let only: DiffSide? =
            extends && !lines.isSideBySide
                && lines.spot(of: mark.fixed).map { lines.rows[$0].isChanged } == true
            ? mark.fixed.side : nil
        if !extends, !mark.isEmpty, let part = part(lines) {
            leave(part, step, way, lines)
            return step == .character || move(step, way, extends: false, in: lines, page: page)
        }
        let string = lines.text(mark.moving) as NSString
        let (was, length) = (mark.moving, string.length)
        var (to, isLate, hasRoom) = (was, false, true)
        func other(_ way: Int) -> CodePlace? {
            guard let next = lines.next(spot, way, on: side, only: only),
                let place = lines.place(next, on: side)
            else { return nil }
            return way > 0 ? place : lines.end(of: place)
        }
        let x =
            goal ?? lines.rect(was, isLate: self.isLate).map {
                lines.textX(Double($0.minX), side)
            } ?? 0
        switch step {
        case .character:
            if way > 0, was.at < length {
                to.at = NSMaxRange(string.rangeOfComposedCharacterSequence(at: was.at))
            } else if way < 0, was.at > 0 {
                to.at = string.rangeOfComposedCharacterSequence(at: was.at - 1).location
            } else {
                to = other(way) ?? was
            }
        case .word:
            // From the end of a line it's the word after that, past the empty ones.
            while to.at == (way > 0 ? lines.length(to) : 0), let spot = lines.spot(of: to),
                let next = lines.next(spot, way, on: side, only: only),
                let place = lines.place(next, on: side)
            {
                to = way > 0 ? place : lines.end(of: place)
            }
            let text = lines.text(to)
            to.at = NSAttributedString(string: text).nextWord(from: to.at, forward: way > 0)
        case .rowEnd:
            let range = text.rows[row].range
            to.at = way < 0 ? range.location : min(NSMaxRange(range), text.end)
            isLate = way > 0 && row < text.lastRow
        case .line:
            to.at = way < 0 ? 0 : length
            if extends, to == was, let next = other(way) {
                to = next
            }
        case .row:
            to = below(spot, text, row, way, x, side, only, lines) ?? was
            // As in any text, there's nothing above the first row but its beginning.
            if to == was { (to.at, hasRoom) = (way < 0 ? 0 : length, false) }
        case .page:
            guard let rect = lines.rect(was, isLate: self.isLate) else { return false }
            let y = Double(rect.midY) + Double(way) * page
            let left = lines.rows.geometry.side(side).lowerBound + lines.rows.geometry.look.gutter
            if let place = lines.place(near: NSPoint(x: left + x, y: y), on: side),
                let spot = lines.spot(of: place), lines.has(lines.rows[spot], on: side, only: only)
            {
                to = place
            }
        case .all:
            if let end = lines.end(way, on: side, only: only),
                let place = lines.place(end, on: side)
            {
                to = way < 0 ? place : lines.end(of: place)
            }
        }
        goal = step == .row || step == .page ? x : nil
        self.isLate = isLate
        // A key for a word or an end that crosses the end that stays makes what's selected longer
        // at that side, and gives nothing back at the other.
        let crosses =
            step != .character && step != .row && step != .page
            ? (lines.isBefore(was, mark.fixed) && lines.isBefore(mark.fixed, to))
                || (lines.isBefore(mark.fixed, was) && lines.isBefore(to, mark.fixed)) : false
        self.mark = extends ? Mark(crosses ? was : mark.fixed, to, side: mark.side) : Mark(to)
        return hasRoom && to != was
    }

    // Without Shift a key starts from that end of what's selected, and Left and Right only go to
    // it.
    private mutating func leave(_ part: Part, _ step: Step, _ way: Int, _ lines: CodeLines) {
        let x = lines.rect(part.from).map { lines.textX(Double($0.minX), part.from.side) }
        var to = way < 0 ? part.from : part.to
        // What ends before the first letter of a line looks as if it ends with the line above it,
        // and that's where Down starts.
        if way > 0, part.to.at == 0, step == .row,
            let spot = lines.next(part.last, -1, on: part.side, only: part.side),
            let place = lines.place(spot, on: part.side)
        {
            to = lines.end(of: place)
        }
        put(Mark(to))
        isLate = way > 0 && step == .row
        goal = step == .row ? x : nil
    }

    // One row of text up or down, in the same line or the next.
    private func below(
        _ spot: Spot, _ text: DrawnText, _ row: Int, _ way: Int, _ x: Double, _ side: DiffSide,
        _ only: DiffSide?, _ lines: CodeLines
    ) -> CodePlace? {
        if 0...text.lastRow ~= row + way {
            return lines.place(spot, on: side, row: row + way, x: x)
        }
        // A long line has more than one row of the code.
        var next = way > 0 ? lines.rows.after(spot) : lines.rows.before(spot)
        if next.map({ !lines.isSameLine($0, spot) || !lines.hasText($0, on: side) }) ?? true {
            next = lines.next(spot, way, on: side, only: only)
        }
        // Upwards, the last row that has some of this side's text.
        while way < 0, let here = next, !lines.hasText(here, on: side),
            let before = lines.rows.before(here), lines.isSameLine(before, here)
        {
            next = before
        }
        return next.flatMap { lines.place($0, on: side, row: way > 0 ? 0 : .max, x: x) }
    }

    // The caret's line can't be seen in the code any more, as its file is folded or has other lines
    // now. The next key goes to the nearest line in its direction.
    private mutating func comeBack(
        from place: CodePlace, _ step: Step, _ way: Int, _ lines: CodeLines
    ) -> Bool {
        let near =
            lines.rows.spot(of: place.linePlace)
            ?? lines.rows.file(place.path).map { Spot(file: $0, row: 0) }
        guard let near else { return false }
        let side = lines.isSideBySide ? place.side : .right
        let spot =
            lines.owner(lines.rows[near], on: side) != nil
            ? near : lines.next(near, way, on: side) ?? lines.next(near, -way, on: side)
        guard let spot, let to = lines.place(spot, on: side) else { return false }
        put(Mark(way < 0 && step != .row ? lines.end(of: to) : to))
        return true
    }
}
