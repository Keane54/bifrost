// The columns of the Fixed layout, the boxes of its right column and the fold of that column. The
// rects are in layout units, written (x, y, w, h).
import BifrostLayout
import BifrostTestSupport
import BifrostWindows
import Testing

@Suite("the Fixed layout's columns")
struct FixedLayoutRulesTests {
    @Test func threeColumnsAtFullWidth() {
        let frames = FixedLayoutRules.frames(in: size(h: 900, w: 1440), rightShows: true)
        expectEqual(frames.sessions, rect(8, 8, 240, 884))
        expectEqual(frames.middle, rect(256, 8, 868, 884))
        expectEqual(frames.right, rect(1132, 8, 300, 884))
    }

    @Test func aFoldedRightColumnGivesTheChatItsRoom() {
        let frames = FixedLayoutRules.frames(in: size(h: 900, w: 1440), rightShows: false)
        expectEqual(frames.sessions, rect(8, 8, 240, 884))
        expectEqual(frames.middle, rect(256, 8, 1176, 884))
        #expect(frames.right == nil)
    }

    // 1052 is exactly the three columns with the chat at its narrowest.
    @Test func theRightColumnFoldsBelowTheFoldWidth() {
        let fold = RightColumnFold(folded: false)
        #expect(!fold.shows(width: 1051))
        #expect(fold.shows(width: 1052))
        #expect(fold.shows(width: 2000))
        let frames = FixedLayoutRules.frames(in: size(h: 900, w: 1052), rightShows: true)
        expectEqual(frames.middle.w, FixedLayoutRules.chatMin)
    }

    // At exactly the fold width the window isn't narrow, so a toggle that shows the column
    // doesn't mark it as shown while narrow, and it still folds by itself one unit narrower.
    @Test func aToggleAtTheFoldWidthIsNotNarrow() {
        var fold = RightColumnFold(folded: true)
        fold.toggle(width: 1052)
        #expect(!fold.folded)
        #expect(!fold.shownWhileNarrow)
        #expect(fold.shows(width: 1052))
        #expect(!fold.shows(width: 1051))
    }

    @Test func aToggleWhileNarrowShowsItUntilTheNextToggle() {
        var fold = RightColumnFold(folded: false)
        fold.toggle(width: 900)
        #expect(fold.shows(width: 900))
        #expect(fold.shows(width: 800))
        #expect(!fold.folded)
        let narrowed = FixedLayoutRules.frames(in: size(h: 600, w: 900), rightShows: true)
        expectEqual(narrowed.middle.w, 900 - 8 * 4 - 240 - 300)
        fold.toggle(width: 900)
        #expect(!fold.shows(width: 900))
        #expect(!fold.shows(width: 1440))
    }

    // The user's fold holds when the window grows, and only a toggle or an open of a box in the
    // column brings it back.
    @Test func theUsersFoldHoldsAtAnyWidth() {
        var fold = RightColumnFold(folded: false)
        fold.toggle(width: 1440)
        #expect(fold.folded)
        for width in [800.0, 1051, 1052, 1440, 3000] { #expect(!fold.shows(width: width)) }
        fold.toggle(width: 1440)
        #expect(!fold.folded)
        #expect(fold.shows(width: 1440))
        #expect(!fold.shows(width: 900))

        // An open of a box in the column unfolds it. On a narrow window it shows there until the
        // next toggle, and on a wide one it still folds by itself when the window narrows.
        var narrow = RightColumnFold(folded: true)
        narrow.show(width: 900)
        #expect(!narrow.folded)
        #expect(narrow.shows(width: 900))
        #expect(narrow.shows(width: 1440))
        var wide = RightColumnFold(folded: true)
        wide.show(width: 1440)
        #expect(!wide.folded)
        #expect(wide.shows(width: 1440))
        #expect(!wide.shows(width: 900))
        // While the column already shows, an open leaves the fold as it is.
        var shown = RightColumnFold(folded: false)
        shown.toggle(width: 1440)
        shown.toggle(width: 900)
        shown.show(width: 1440)
        #expect(shown.shows(width: 900))
    }

    @Test func theBoxesStackReviewsUsageAndStatus() {
        let boxes = FixedLayoutRules.boxes(in: rect(1132, 8, 300, 884))
        expectEqual(boxes.reviews, rect(1132, 8, 300, 454))
        expectEqual(boxes.usage, rect(1132, 470, 300, 256))
        expectEqual(boxes.status, rect(1132, 734, 300, 158))
    }

    @Test func aShortColumnShrinksUsageAndStatusFirst() {
        let right = rect(1132, 8, 300, 317)
        let boxes = FixedLayoutRules.boxes(in: right)
        expectEqual(boxes.reviews, rect(1132, 8, 300, 88))
        expectEqual(boxes.usage.h, boxes.status.h)
        #expect(boxes.usage.h >= Geometry.titleHeight)
        #expect(boxes.usage.h < Geometry.titleHeight + FixedLayoutRules.usageBody)
        expectEqual(boxes.usage.y, 8 + 88 + 8)
        expectEqual(boxes.status.y, boxes.usage.y + boxes.usage.h + 8)
        #expect(boxes.status.y + boxes.status.h <= right.y + right.h)
        // In the lowest window the status box keeps its full height, and usage takes the rest.
        let low = FixedLayoutRules.boxes(in: rect(1132, 8, 300, 484))
        expectEqual(low.reviews, rect(1132, 8, 300, 88))
        expectEqual(low.usage, rect(1132, 104, 300, 222))
        expectEqual(low.status, rect(1132, 334, 300, 158))
        // Even a column with no room keeps each box's title bar.
        let tiny = FixedLayoutRules.boxes(in: rect(0, 0, 300, 50))
        expectEqual(tiny.usage.h, Geometry.titleHeight)
        expectEqual(tiny.status.h, Geometry.titleHeight)
    }

    @Test func theSmallestWindowKeepsTheChatWide() {
        let frames = FixedLayoutRules.frames(in: size(h: 500, w: 800), rightShows: false)
        expectEqual(frames.middle.w, 536)
        #expect(frames.middle.w > FixedLayoutRules.chatMin)
        expectEqual(frames.sessions, rect(8, 8, 240, 484))
    }
}
