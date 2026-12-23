// Where GitHub takes a comment (docs/behaviour/review-window.md, "Writing"): on the lines of one
// hunk of the pull request's own diff, whatever's on the screen.
import Foundation

extension Comparison {
    // diff: the file's whole diff, once it's here. Only a file Git was too slow for needs it, as
    // the list has no hunks of that one.
    package func takes(_ place: FindingPlace, diff: FileDiff? = nil) -> Bool {
        guard let file = files.first(where: { $0.path == place.path }) else { return false }
        let hunks = unread.contains(file.path) ? diff.map(Self.hunks) ?? [] : file.hunks
        return DiffLines.shows(
            [DiffFile(path: file.path, hunks: hunks)], place.comment(""))
    }

    // The changes with the three lines around each, as Git groups them.
    static func hunks(_ diff: FileDiff) -> [Hunk] {
        let around = 3
        var groups: [LineChange] = []
        for change in diff.changes {
            if let last = groups.last, change.new.lowerBound - last.new.upperBound <= 2 * around {
                groups[groups.count - 1] = LineChange(
                    old: last.old.lowerBound..<change.old.upperBound,
                    new: last.new.lowerBound..<change.new.upperBound)
            } else {
                groups.append(change)
            }
        }
        func lines(_ range: Range<Int>, _ side: DiffSide) -> ClosedRange<Int>? {
            let first = max(1, range.lowerBound - around)
            let last = min(diff.lineCount(side), range.upperBound - 1 + around)
            return first <= last ? first...last : nil
        }
        return groups.map { Hunk(left: lines($0.old, .left), right: lines($0.new, .right)) }
    }
}
