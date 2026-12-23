// The words that differ between a line and the one it became (docs/behaviour/review-diff.md,
// "Lines and rows"). Two lines that have little in common get none, as nearly all of both would be
// marked, and that says less than the colour of the line.
import Foundation

package enum ChangedWords {
    // A longer line is hardly ever written by hand, and comparing it word by word takes too long.
    static let longest = 400
    // How much of the longer line has to be the same at both ends.
    static let least = 0.4

    // The parts of each line, as UTF-16 offsets in it.
    package static func between(
        _ old: String, _ new: String
    ) -> (old: [Range<Int>], new: [Range<Int>]) {
        let (a, b) = (Array(old.utf16), Array(new.utf16))
        guard a != b, a.count <= longest, b.count <= longest else { return ([], []) }
        let short = min(a.count, b.count)
        var start = 0
        while start < short, a[start] == b[start] { start += 1 }
        var end = 0
        while end < short - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        guard Double(start + end) > least * Double(max(a.count, b.count)) else { return ([], []) }
        let (before, after) = (words(old), words(new))
        var (gone, came) = ([Range<Int>](), [Range<Int>]())
        for change in after.map(\.text).difference(from: before.map(\.text)) {
            switch change {
            case .remove(let at, _, _): gone.append(before[at].range)
            case .insert(let at, _, _): came.append(after[at].range)
            }
        }
        return (joined(gone, a), joined(came, b))
    }

    // A word or a number at a time, and every other character by itself.
    private static func words(_ line: String) -> [(text: Substring, range: Range<Int>)] {
        var words: [(text: Substring, range: Range<Int>)] = []
        var (at, offset) = (line.startIndex, 0)
        while at < line.endIndex {
            var end = line.index(after: at)
            if isWord(line[at]) {
                while end < line.endIndex, isWord(line[end]) { end = line.index(after: end) }
            }
            let text = line[at..<end]
            words.append((text, offset..<(offset + text.utf16.count)))
            (at, offset) = (end, offset + text.utf16.count)
        }
        return words
    }

    private static func isWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    // Neighbours with nothing or only spaces between them are one part.
    private static func joined(_ parts: [Range<Int>], _ line: [UInt16]) -> [Range<Int>] {
        var joined: [Range<Int>] = []
        for part in parts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = joined.last,
                line[last.upperBound..<part.lowerBound].allSatisfy({ $0 == 0x20 })
            {
                joined[joined.count - 1] = last.lowerBound..<part.upperBound
            } else {
                joined.append(part)
            }
        }
        return joined
    }
}
