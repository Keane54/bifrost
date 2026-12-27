// The lines that something in the code is about: what Huginn found, a conversation, or a comment in
// your draft. They have a line beside them that goes down to its card, and a tint behind their
// numbers (docs/behaviour/review-window.md, "Files").
//
// They're found once for all the rows, so a row that's drawn only looks itself up, however many
// comments there are.
import BifrostReviews

enum LineMark {
    case comment, agent
}

@MainActor
struct LineMarks {
    typealias Spot = CodeRows.Spot

    // From top to bottom, on each side. They never overlap, as those that did are one.
    private var runs: [LineMark: [DiffSide: [ClosedRange<Spot>]]] = [:]

    init() {}

    init(comments: [FindingPlace], agents: [FindingPlace], in lines: CodeLines) {
        for (mark, places) in [(LineMark.comment, comments), (.agent, agents)] {
            for (side, places) in Dictionary(grouping: places, by: \.side) {
                runs[mark, default: [:]][side] = Self.joined(
                    places.compactMap { Self.rows(of: $0, in: lines) })
            }
        }
    }

    // From its first line to the last row of its last one. nil when that one isn't among the rows.
    private static func rows(of place: FindingPlace, in lines: CodeLines) -> ClosedRange<Spot>? {
        let end = LinePlace(path: place.path, side: place.side, line: place.line)
        var start = end
        start.line = place.startLine ?? place.line
        let rows = lines.rows
        guard let first = rows.spot(of: start), var last = rows.spot(of: end),
            rows[last].line(place.side) == place.line, first <= last
        else { return nil }
        // A long line has more than one row.
        while let next = rows.after(last), lines.isSameLine(last, next) { last = next }
        return first...last
    }

    private static func joined(_ runs: [ClosedRange<Spot>]) -> [ClosedRange<Spot>] {
        runs.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { all, run in
            guard let before = all.last, run.lowerBound <= before.upperBound else {
                return all.append(run)
            }
            all[all.count - 1] =
                before.lowerBound...max(before.upperBound, run.upperBound)
        }
    }

    private func has(_ mark: LineMark, _ spot: Spot, on side: DiffSide) -> Bool {
        guard let runs = runs[mark]?[side] else { return false }
        // The last one that starts at the row or above it.
        var (low, high) = (0, runs.count)
        while low < high {
            let middle = (low + high) / 2
            if runs[middle].lowerBound <= spot { low = middle + 1 } else { high = middle }
        }
        return low > 0 && runs[low - 1].contains(spot)
    }

    // What the line in the row is about, and whose line goes past it. Unified has old lines between
    // the new ones, and those are beside the line without being what it's about. What Huginn found
    // goes before a comment.
    func at(_ spot: Spot, _ row: CodeRow, on sides: [DiffSide]) -> (
        marked: LineMark?, stripe: LineMark?
    ) {
        var (marked, stripe) = (LineMark?.none, LineMark?.none)
        for mark in [LineMark.agent, .comment] {
            for side in sides where has(mark, spot, on: side) {
                stripe = stripe ?? mark
                if marked == nil, row.line(side) != nil { marked = mark }
            }
        }
        return (marked, stripe)
    }
}
