import BifrostLayout

// The geometry of the Fixed layout (docs/specs/2026-11-20-fixed-layout.md): the sessions column,
// the picked session's chat in the middle and the right column with Reviews, usage and service
// status. Every value is in layout units, so the columns follow the Interface scale as the panels
// do. The widths, the fold width and the box heights are the plan's proposal and wait for the
// user's approval, so each is one constant.

// The rects of the three columns. right is nil while the right column is folded.
package struct FixedFrames: Sendable, Equatable {
    package var sessions, middle: LayoutRect
    package var right: LayoutRect?

    package init(sessions: LayoutRect, middle: LayoutRect, right: LayoutRect?) {
        self.sessions = sessions
        self.middle = middle
        self.right = right
    }
}

// The three boxes of the right column, top to bottom.
package struct RightBoxes: Sendable, Equatable {
    package var reviews, usage, status: LayoutRect

    package init(reviews: LayoutRect, usage: LayoutRect, status: LayoutRect) {
        self.reviews = reviews
        self.usage = usage
        self.status = status
    }
}

package enum FixedLayoutRules {
    package static let gap = 8.0, sessionsWidth = 240.0, rightWidth = 300.0, chatMin = 480.0
    // The narrowest window that holds all three columns with the chat at chatMin. Below it the
    // right column folds by itself, and the sessions column never does.
    package static let foldWidth = 1052.0, chatHeaderHeight = 44.0
    // The heights of the usage and status bodies under their title bars, and the least height
    // Reviews keeps before those two shrink. The usage body holds both limits and the lines about
    // extra usage under them, with the longest text they have without a notice.
    package static let usageBody = 200.0, statusBody = 130.0, reviewsMin = 88.0

    // The columns left to right, with a gap round them and between them. The chat takes whatever
    // the other two leave, so folding the right column gives it that room.
    package static func frames(in size: LayoutSize, rightShows: Bool) -> FixedFrames {
        let height = max(0, size.h - 2 * gap)
        let sessions = LayoutRect(x: gap, y: gap, w: sessionsWidth, h: height)
        let middleX = gap + sessionsWidth + gap
        let rightRoom = rightShows ? rightWidth + gap : 0
        let middle = LayoutRect(
            x: middleX, y: gap, w: max(0, size.w - middleX - rightRoom - gap), h: height)
        let right = rightShows
            ? LayoutRect(x: middle.x + middle.w + gap, y: gap, w: rightWidth, h: height) : nil
        return FixedFrames(sessions: sessions, middle: middle, right: right)
    }

    // Reviews on top, with usage and status at their full height under it. On a short column
    // Reviews keeps reviewsMin and the other two split what's left, but never lose their title
    // bars, and what status has no use for goes to usage. The split rounds down, so an odd unit
    // sits under the status box. Below about 160 units (reviewsMin, two gaps and two title bars)
    // the boxes would run past the column's foot, but the window's minimum height keeps the column
    // well above that even at 150 %.
    package static func boxes(in right: LayoutRect) -> RightBoxes {
        let title = Geometry.titleHeight
        var usage = title + usageBody
        var status = title + statusBody
        var reviews = right.h - usage - status - 2 * gap
        if reviews < reviewsMin {
            reviews = reviewsMin
            let each = max(title, ((right.h - reviews - 2 * gap) / 2).rounded(.down))
            usage = each + max(0, each - status)
            status = min(status, each)
        }
        func box(_ y: Double, _ h: Double) -> LayoutRect {
            LayoutRect(x: right.x, y: y, w: right.w, h: h)
        }
        let usageY = right.y + reviews + gap
        return RightBoxes(
            reviews: box(right.y, reviews), usage: box(usageY, usage),
            status: box(usageY + usage + gap, status))
    }
}

// The fold of the right column. folded is the user's own choice and the only part that's saved.
// A window narrower than foldWidth hides the column by itself, and the toggle or an open of one of
// its boxes shows it anyway until the next toggle.
package struct RightColumnFold: Sendable, Equatable {
    package var folded: Bool
    package var shownWhileNarrow = false

    package init(folded: Bool) {
        self.folded = folded
    }

    package func shows(width: Double) -> Bool {
        !folded && (width >= FixedLayoutRules.foldWidth || shownWhileNarrow)
    }

    // The toggle at the right of the chat header. Hiding is always the user's fold, at any width.
    // Showing unfolds, and on a narrow window shows the column there too, so the chat narrows.
    package mutating func toggle(width: Double) {
        if shows(width: width) {
            folded = true
            shownWhileNarrow = false
        } else {
            folded = false
            shownWhileNarrow = width < FixedLayoutRules.foldWidth
        }
    }

    // An open of Reviews, the Usage HUD or Service status, which live in this column. It shows the
    // column as the toggle would, so on a wide window it still folds by itself if the window
    // narrows later, and while the column already shows nothing changes.
    package mutating func show(width: Double) {
        guard !shows(width: width) else { return }
        folded = false
        shownWhileNarrow = width < FixedLayoutRules.foldWidth
    }
}
