// The conflict markers of git in the bytes of a file (docs/behaviour/reviews.md, "Merging the base
// branch"). git puts a line of 7 "<" before the text of one side and a line of 7 ">" after the text
// of the other side. The diff3 style also puts a line of 7 "|" before the text of the merge base.
// An attribute can make the markers longer. A line of exactly 7 "=" goes between the two sides.
// git writes a "<" line for each conflict, so the "<", ">" and "|" lines show a text conflict. A
// line of 7 "=" can also be the line under a heading, or a line that the file had before, so a
// marker line of the merge counts as left only when the merge has more of them than its sides can
// have given it. Both sides can add a heading of their own, so for a "=" line that's what they have
// together, less what the merge base had already.
import Foundation

package enum ConflictMarkers {
    // The least count of the marker character at the start of a line.
    package static let size = 7

    private static let markers: Set<UInt8> = [
        UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "|"),
    ]
    private static let newline = UInt8(ascii: "\n"), space = UInt8(ascii: " ")
    private static let carriageReturn = UInt8(ascii: "\r"), equals = UInt8(ascii: "=")

    // True when a line of the bytes starts with size or more of one of "<", ">" and "|", and the
    // character after them is a space, a carriage return or the end of the line.
    package static func found(in data: Data) -> Bool {
        data.split(separator: newline).contains(where: isMarker)
    }

    // The count of the marker lines of the bytes: the lines that found counts, and each line of
    // exactly size "=" (with a carriage return or not).
    package static func lines(in data: Data) -> Int {
        let counts = counts(in: data)
        return counts.markers + counts.separators
    }

    private static func counts(in data: Data?) -> (markers: Int, separators: Int) {
        let lines = data?.split(separator: newline) ?? []
        return (lines.count(where: isMarker), lines.count(where: isSeparator))
    }

    // True when the merged file has a marker line that the merge added. nil is a file that the
    // head, the base or their merge base does not have.
    package static func added(merged: Data, head: Data?, base: Data?, mergeBase: Data?) -> Bool {
        let (merged, head, base) = (counts(in: merged), counts(in: head), counts(in: base))
        let together = head.separators + base.separators - counts(in: mergeBase).separators
        return merged.markers > max(head.markers, base.markers)
            || merged.separators > max(head.separators, base.separators, together)
    }

    private static func isMarker(_ line: Data) -> Bool {
        guard let first = line.first, markers.contains(first) else { return false }
        let run = line.prefix { $0 == first }.count
        guard run >= size else { return false }
        guard let next = line.dropFirst(run).first else { return true }
        return next == space || next == carriageReturn
    }

    private static func isSeparator(_ line: Data) -> Bool {
        let run = line.prefix { $0 == equals }.count
        guard run == size else { return false }
        let rest = line.dropFirst(run)
        return rest.isEmpty || (rest.count == 1 && rest.first == carriageReturn)
    }
}
