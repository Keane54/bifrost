// Where you are in a review (docs/behaviour/review-diff.md): the caret, the file you're reading
// and the line a key acts on. They're three things, as scrolling by hand leaves the caret where it
// was, and nothing may ever act on a line that's out of sight.
import Foundation

// What can be seen now. heights: the points each file takes up, by path. byHand: the points
// scrolled by hand since the last one, 0 for a jump or a diff that arrived. selection: true when
// some of it can be seen.
package struct InSight: Sendable, Equatable {
    package var heights: [String: Double]
    package var byHand: Double
    package var caret: Bool
    package var selection: Bool

    package init(heights: [String: Double], byHand: Double, caret: Bool, selection: Bool) {
        self.heights = heights
        self.byHand = byHand
        self.caret = caret
        self.selection = selection
    }
}

package struct ReadingState: Sendable, Equatable {
    // Another file has to show three lines more than the marked one. While scrolling, one file
    // loses what the other gains, so the mark changes a little past the middle and not twice for a
    // twitch of the finger.
    static let margin = 60.0
    // A file you went to on purpose keeps the mark for this much scrolling by hand. That's enough
    // to straighten the view, and less than a page.
    static let hold = 120.0

    package private(set) var caret: LinePlace?
    // The file that's marked in the list, and the one V acts on.
    package private(set) var fileInView: String?
    // The files in reading order. Of several short ones the nearest is next.
    package var order: [String]

    private var selection: [FindingPlace] = []
    private var caretInSight = false
    private var selectionInSight = false
    // The most of the marked file that's been in sight, so a short one isn't taken for the end of a
    // long one.
    private var most = 0.0
    // How far it's been scrolled by hand since you went to the file, or nil when you didn't.
    private var sinceGoing: Double?

    package init(order: [String] = []) { self.order = order }

    // What a key for a comment, a reply or an explanation acts on: the selection, or else the
    // caret's line. nil when that's out of sight or in several files, and then the key only
    // brings the caret back.
    package var currentLine: FindingPlace? {
        if !selection.isEmpty {
            return selection.count == 1 && selectionInSight ? selection[0] : nil
        }
        return caretInSight ? wayBack : nil
    }

    // Where such a key goes when it can't act: the selection in one file, or else the caret.
    package var wayBack: FindingPlace? {
        if selection.count == 1 { return selection[0] }
        return caret.map { FindingPlace(path: $0.path, line: $0.line, side: $0.side) }
    }

    // The list, V or find went to a file. Until the viewer says otherwise the caret isn't in sight,
    // so a key pressed at once can't reach the line you came from.
    package mutating func went(to path: String) {
        mark(path, onPurpose: true)
        caretInSight = false
        selectionInSight = false
    }

    // You moved the caret or changed the selection, and the viewer keeps the caret in sight then.
    // selection has one part for each file it touches, and none when nothing's selected.
    package mutating func moved(caret: LinePlace, selection: [FindingPlace]) {
        self.caret = caret
        self.selection = selection
        caretInSight = true
        selectionInSight = !selection.isEmpty
        mark(caret.path, onPurpose: true)
    }

    // What's in sight changed, by hand or not.
    package mutating func scrolled(_ sight: InSight) {
        caretInSight = sight.caret
        selectionInSight = sight.selection
        let heights = sight.heights.filter { $0.value > 0 }
        let byHand = abs(sight.byHand)
        let now = fileInView.flatMap { heights[$0] } ?? 0
        // A file that grew, folded or came into place has a new height without any scrolling.
        most = byHand == 0 ? now : max(most, now)
        // Nearly gone, a file never keeps the mark. V on that one is the mistake that matters.
        let there = now > 0 && now >= min(Self.margin, most / 2)
        if let since = sinceGoing {
            // With no height yet, the jump to it is still on its way.
            if byHand == 0 && now == 0 { return }
            if since + byHand < Self.hold, there {
                sinceGoing = since + byHand
                return
            }
            sinceGoing = nil
        }
        guard let highest = heights.values.max() else { return }
        let bar = there ? now + Self.margin : 0
        guard highest > bar else { return }
        let ahead = heights.filter {
            $0.key != fileInView && $0.value > bar
                && $0.value >= max(highest - Self.margin, highest * 0.8)
        }
        if let next = ahead.keys.min(by: { distance($0) < distance($1) }) {
            mark(next, onPurpose: false)
            most = heights[next] ?? 0
        }
    }

    private mutating func mark(_ path: String, onPurpose: Bool) {
        if path != fileInView { most = 0 }
        fileInView = path
        sinceGoing = onPurpose ? 0 : nil
    }

    // How far the file is from the marked one in the list, then its path, so of two it's always the
    // same one.
    private func distance(_ path: String) -> (Int, String) {
        guard let at = order.firstIndex(of: path) else { return (.max, path) }
        let from = fileInView.flatMap { order.firstIndex(of: $0) } ?? 0
        return (abs(at - from), path)
    }
}
