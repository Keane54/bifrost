// Which file is being read, and what a key acts on (docs/behaviour/review-diff.md).
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("where you are in a review", .testTimeLimit)
struct ReadingStateTests {
    // A page of files under each other in a window of 800 points, with a state that hears about
    // each scroll.
    private struct Page {
        var heights: [(path: String, height: Double)]
        var top = 0.0
        var state: ReadingState

        init(_ heights: [Double]) {
            self.heights = heights.enumerated().map { ("\($0)", $1) }
            state = ReadingState(order: self.heights.map(\.path))
            look()
        }

        private var inSight: [String: Double] {
            var from = 0.0
            var shown: [String: Double] = [:]
            for (path, height) in heights {
                shown[path] = max(0, min(from + height, top + 800) - max(from, top))
                from += height
            }
            return shown
        }

        mutating func look(byHand: Double = 0, caret: Bool = false) {
            state.scrolled(
                InSight(heights: inSight, byHand: byHand, caret: caret, selection: false))
        }

        mutating func scroll(_ points: Double) {
            top += points
            look(byHand: points)
        }

        mutating func go(_ path: String) {
            state.went(to: path)
            top = heights.prefix { $0.path != path }.reduce(0) { $0 + $1.height }
            look()
        }
    }

    private func place(_ path: String, _ line: Int) -> LinePlace {
        LinePlace(path: path, side: .right, line: line)
    }

    @Test func theFileWithTheMostToSeeIsMarked() {
        var page = Page([900, 1200, 96, 640, 2000])
        expectEqual(page.state.fileInView, "0")
        // Down and up again, each long file is marked once and in order.
        var down = ["0"]
        while page.top < 3800 {
            page.scroll(3)
            if let now = page.state.fileInView, now != down.last { down.append(now) }
        }
        expectEqual(down, ["0", "1", "3", "4"])
        var up: [String] = ["4"]
        while page.top > 0 {
            page.scroll(-3)
            if let now = page.state.fileInView, now != up.last { up.append(now) }
        }
        expectEqual(up, down.reversed())
    }

    // A finger that trembles near the middle changes the mark once at most.
    @Test func theMarkDoesntFlicker() {
        for top in stride(from: 0.0, through: 1000, by: 4) {
            var page = Page([900, 1200])
            page.scroll(top)
            var changes = 0
            for step in [6.0, -12, 16, -20, 24, -24, 16, -6] {
                let before = page.state.fileInView
                page.scroll(step)
                if page.state.fileInView != before { changes += 1 }
            }
            #expect(changes <= 1, "from \(top)")
        }
    }

    // A short file you went to can't fill the window. It stays marked until you've scrolled on, and
    // never when it's nearly gone.
    @Test func aFileYouWentToKeepsTheMark() {
        var page = Page([900, 96, 1200])
        page.go("1")
        expectEqual(page.state.fileInView, "1")
        page.scroll(-60)
        page.scroll(-50)
        expectEqual(page.state.fileInView, "1")
        page.scroll(-20)
        expectEqual(page.state.fileInView, "2")
        page.go("1")
        page.scroll(50)
        expectEqual(page.state.fileInView, "2")
    }

    // The next file's diff arrives and pushes everything about. Nobody scrolled, so V still acts on
    // the file you went to.
    @Test func aDiffThatArrivesDoesntMoveTheMark() {
        var page = Page([900, 96, 30, 30, 30])
        page.go("1")
        for (index, height) in [(2, 700.0), (3, 900), (0, 90)] {
            page.heights[index].height = height
            page.top = page.heights[0].height
            page.look()
            expectEqual(page.state.fileInView, "1")
        }
        // Folding it doesn't either.
        page.go("2")
        page.heights[2].height = 30
        page.look()
        page.scroll(4)
        expectEqual(page.state.fileInView, "2")
    }

    // Of a row of folded files the next one is marked, and not one further on.
    @Test func shortFilesAreTakenInTurn() {
        var page = Page([30] + Array(repeating: 30, count: 60))
        var marked: [Int] = []
        while page.top < 600 {
            page.scroll(5)
            marked.append(page.state.fileInView.flatMap { Int($0) } ?? -1)
        }
        #expect(zip(marked, marked.dropFirst()).allSatisfy { $1 - $0 == 0 || $1 - $0 == 1 })
        #expect((marked.last ?? 0) >= 19)
    }

    // The jump hasn't happened yet when the first news comes.
    @Test func aJumpThatsStillOnItsWay() {
        var page = Page([900, 96, 1200])
        page.state.went(to: "2")
        page.look()
        expectEqual(page.state.fileInView, "2")
        page.scroll(4)
        expectEqual(page.state.fileInView, "0")
    }

    // Nothing out of sight is ever the current line, in any order of these.
    @Test func onlyWhatsInSightIsTheCurrentLine() {
        let line = FindingPlace(path: "a", line: 4, side: .right)
        let range = FindingPlace(path: "a", line: 9, side: .right, startLine: 4)
        let other = FindingPlace(path: "b", line: 2, side: .right)
        func sight(_ caret: Bool, _ selection: Bool) -> InSight {
            InSight(heights: ["a": 500], byHand: 9, caret: caret, selection: selection)
        }
        var state = ReadingState()
        #expect(state.currentLine == nil && state.caret == nil)
        state.moved(caret: place("a", 4), selection: [])
        #expect(state.currentLine == line && state.fileInView == "a")
        state.scrolled(sight(false, false))
        #expect(state.currentLine == nil)
        expectEqual(state.caret, place("a", 4))
        state.scrolled(sight(true, false))
        expectEqual(state.currentLine, line)
        // A selection counts in the place of the caret, while some of it is in sight.
        state.moved(caret: place("a", 9), selection: [range])
        expectEqual(state.currentLine, range)
        state.scrolled(sight(true, false))
        #expect(state.currentLine == nil)
        state.scrolled(sight(false, true))
        expectEqual(state.currentLine, range)
        // Over two files it isn't one place.
        state.moved(caret: place("b", 2), selection: [range, other])
        #expect(state.currentLine == nil && state.fileInView == "b")
        // Going to another file leaves the caret where it is, and a key at once can't reach it.
        state.moved(caret: place("a", 4), selection: [])
        state.went(to: "b")
        #expect(state.currentLine == nil && state.caret == place("a", 4))
        expectEqual(state.fileInView, "b")
    }

    // After scrolling away the file in view is the marked one, and the next arrow goes back to the
    // caret with the mark.
    @Test func theCaretAndTheFileInViewAreApart() {
        var page = Page([900, 1200])
        page.state.moved(caret: place("0", 3), selection: [])
        page.scroll(850)
        expectEqual(page.state.fileInView, "1")
        #expect(page.state.caret == place("0", 3) && page.state.currentLine == nil)
        page.state.moved(caret: place("0", 4), selection: [])
        page.top = 0
        page.look(caret: true)
        expectEqual(page.state.fileInView, "0")
        expectEqual(page.state.currentLine?.line, 4)
    }
}
