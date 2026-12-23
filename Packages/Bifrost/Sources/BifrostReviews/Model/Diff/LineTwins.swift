// Whether a line that git kept is that line for sure. When a block is in a file twice and one of
// the two goes, git shows one of them as deleted, and it can't know which it was. A comment would
// then land on the copy. So git's match only counts when every best match of the two texts, which
// is one that keeps as many lines as it can, pairs these two lines.
import Foundation

struct LineTwins {
    // Old lines, and where git says they are now. Both count from 1.
    typealias Move = (lines: ClosedRange<Int>, now: ClosedRange<Int>)

    // The lines of each side, with the same number for the same text.
    private let old: [Int]
    private let new: [Int]
    private let deleted: Int
    private let added: Int

    // More steps than this take too long, about half a second, and then it isn't known.
    private static let most = 100_000_000
    private static let never = Int32.min / 4

    init(_ old: FileText, _ new: FileText, _ changes: [LineChange]) {
        var numbers: [Data: Int] = [:]
        func numbered(_ text: FileText) -> [Int] {
            (0..<text.count).map { at in
                let line = text.whole(at + 1)
                if let number = numbers[line] { return number }
                numbers[line] = numbers.count
                return numbers.count - 1
            }
        }
        self.old = numbered(old)
        self.new = numbered(new)
        deleted = changes.reduce(0) { $0 + $1.old.count }
        added = changes.reduce(0) { $0 + $1.new.count }
    }

    // For each move, true when the old lines are the new ones and no copy of them. One line that's
    // sure is enough, as the others are right beside it. All the comments on a file ask at once, as
    // the work is nearly the same for one of them as for all.
    func rulesOut(_ moves: [Move]) -> [Bool] {
        // The usual case: a line that's there once has no copy.
        let (before, after) = (Self.counts(old), Self.counts(new))
        var sure = moves.map { move in
            move.lines.contains { before[old[$0 - 1]] == 1 && after[old[$0 - 1]] == 1 }
        }
        let open = sure.indices.filter { !sure[$0] }
        let asked = Set(open.flatMap { Array(moves[$0].lines) })
        // A best match never drops or adds more lines than git's, so only that far from the
        // diagonal has to be looked at.
        let width = deleted + added + 1
        guard !asked.isEmpty, (old.count + 1) * width <= Self.most,
            asked.count * width <= Self.most / 10
        else { return sure }
        let above = Self.kept(old, new, deleted, added, rows: Set(asked.map { $0 - 1 }))
        let below = Self.kept(
            old.reversed(), new.reversed(), deleted, added,
            rows: Set(asked.map { old.count - $0 }))
        for at in open {
            sure[at] = zip(moves[at].lines, moves[at].now).contains { line, now in
                isSure(line, now, above: { above(line - 1, $0) }) {
                    below(old.count - line, new.count - $0)
                }
            }
        }
        return sure
    }

    // above and below give the most lines that can stay before the old line and after it, when the
    // first so many new lines are above it.
    private func isSure(
        _ line: Int, _ now: Int, above: (Int) -> Int32, below: (Int) -> Int32
    ) -> Bool {
        let own = above(now - 1) + 1 + below(now)
        let near = max(line - 1 - deleted, 0)...min(line + added, new.count)
        return near.allSatisfy { other in
            // This line dropped after that many new ones, or paired with another of them.
            if above(other) + below(other) >= own { return false }
            guard other > 0, other != now, old[line - 1] == new[other - 1] else { return true }
            return above(other - 1) + 1 + below(other) < own
        }
    }

    private static func counts(_ lines: [Int]) -> [Int: Int] {
        lines.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    // The most lines that can stay between the first so many of each side, for the counts of the
    // old side in rows.
    private static func kept(
        _ old: [Int], _ new: [Int], _ deleted: Int, _ added: Int, rows: Set<Int>
    ) -> (Int, Int) -> Int32 {
        let width = deleted + added + 1
        var saved: [Int: [Int32]] = [:]
        var row = [Int32](repeating: never, count: width)
        // Column c of row i stands for the first i - deleted + c new lines.
        for i in 0...(rows.max() ?? 0) {
            let first = max(deleted - i, 0)
            for c in first..<max(min(width, new.count - i + deleted + 1), first) {
                let j = i - deleted + c
                var most: Int32 = i == 0 ? 0 : never
                if i > 0, j > 0, old[i - 1] == new[j - 1] { most = row[c] + 1 }
                if i > 0, c + 1 < width { most = max(most, row[c + 1]) }
                if c > 0 { most = max(most, row[c - 1]) }
                row[c] = most
            }
            if rows.contains(i) { saved[i] = row }
        }
        return { i, j in
            let c = j - i + deleted
            guard let row = saved[i], (0...new.count).contains(j), row.indices.contains(c) else {
                return never
            }
            return row[c]
        }
    }
}
