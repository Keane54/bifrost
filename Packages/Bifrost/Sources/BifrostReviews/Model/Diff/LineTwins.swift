// Whether a line that git kept is that line for sure. When a block is in a file twice and one of
// the two goes, git shows one of them as deleted, and it can't know which it was. A comment would
// then land on the copy. So git's match only counts when every best match of the two texts, which
// is one that keeps as many lines as it can, pairs these two lines.
import Foundation

struct LineTwins {
    // The lines of each side, with the same number for the same text.
    private let old: [Int]
    private let new: [Int]
    private let deleted: Int
    private let added: Int

    // More steps than this take too long, and then it isn't known.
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

    // True when the old lines are the new ones and no copy of them. Both count from 1. One line
    // that's sure is enough, as the others are right beside it.
    func rulesOut(_ lines: ClosedRange<Int>, _ now: ClosedRange<Int>) -> Bool {
        let pairs = Array(zip(lines, now))
        // The usual case: a line that's there once has no copy.
        if pairs.contains(where: { line, _ in
            let number = old[line - 1]
            return old.count { $0 == number } == 1 && new.count { $0 == number } == 1
        }) {
            return true
        }
        // A best match never drops or adds more lines than git's, so only that far from the
        // diagonal has to be looked at.
        guard (old.count + 1) * (deleted + added + 1) <= Self.most else { return false }
        let before = Self.kept(
            old, new, deleted, added, rows: (lines.lowerBound - 1)...(lines.upperBound - 1))
        let after = Self.kept(
            old.reversed(), new.reversed(), deleted, added,
            rows: (old.count - lines.upperBound)...(old.count - lines.lowerBound))
        func kept(before line: Int, _ other: Int) -> Int32 { before(line - 1, other - 1) }
        func kept(after line: Int, _ other: Int) -> Int32 {
            after(old.count - line, new.count - other)
        }
        return pairs.contains { line, now in
            let own = kept(before: line, now) + 1 + kept(after: line, now)
            let near = max(line - 1 - deleted, 0)...min(line + added, new.count)
            return near.allSatisfy { other in
                // This line dropped after that many new ones, or paired with another of them.
                if kept(before: line, other + 1) + kept(after: line, other) >= own { return false }
                guard other > 0, other != now, old[line - 1] == new[other - 1] else { return true }
                return kept(before: line, other) + 1 + kept(after: line, other) < own
            }
        }
    }

    // The most lines that can stay between the first so many of each side, for a few counts of the
    // old side.
    private static func kept(
        _ old: [Int], _ new: [Int], _ deleted: Int, _ added: Int, rows: ClosedRange<Int>
    ) -> (Int, Int) -> Int32 {
        let width = deleted + added + 1
        var saved: [[Int32]] = []
        var row = [Int32](repeating: never, count: width)
        // Column c of row i stands for the first i - deleted + c new lines.
        for i in 0...rows.upperBound {
            let first = max(deleted - i, 0)
            for c in first..<max(min(width, new.count - i + deleted + 1), first) {
                let j = i - deleted + c
                var most: Int32 = i == 0 ? 0 : never
                if i > 0, j > 0, old[i - 1] == new[j - 1] { most = row[c] + 1 }
                if i > 0, c + 1 < width { most = max(most, row[c + 1]) }
                if c > 0 { most = max(most, row[c - 1]) }
                row[c] = most
            }
            if i >= rows.lowerBound { saved.append(row) }
        }
        return { i, j in
            let c = j - i + deleted
            guard rows.contains(i), (0...new.count).contains(j), (0..<width).contains(c) else {
                return never
            }
            return saved[i - rows.lowerBound][c]
        }
    }
}
