import BifrostTestSupport
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The way M takes (docs/behaviour/review-window.md, "Files").
@Suite("the next conversation or finding")
struct ReviewWalkTests {
    private static let files = ["Sources/B.swift", "Sources/A.swift", "docs/a.md"]

    private func line(_ path: String, _ line: Int, _ side: DiffSide = .right) -> LinePlace {
        LinePlace(path: path, side: side, line: line)
    }

    private func finding(_ id: String, _ line: LinePlace? = nil) -> ReviewWalk.Stop {
        ReviewWalk.Stop(card: .finding(id), line: line)
    }

    private func walk(_ stops: [ReviewWalk.Stop]) -> ReviewWalk {
        ReviewWalk(stops, files: Self.files)
    }

    private var all: [ReviewWalk.Stop] {
        [
            finding("lost"), finding("a9", line("Sources/A.swift", 9)),
            finding("a4", line("Sources/A.swift", 4)), finding("whole"),
            finding("b7", line("Sources/B.swift", 7, .left)),
        ]
    }

    // Presses the key a few times. The caret comes along, as it does in the window.
    private func press(
        _ step: Int, _ times: Int, in walk: ReviewWalk, from last: ReviewWalk.Last? = nil,
        caret: LinePlace? = nil
    ) -> [String] {
        var (last, caret, went) = (last, caret, [String]())
        for _ in 0..<times {
            guard let next = walk.stop(step, from: last, caret: caret) else { break }
            last = ReviewWalk.Last(stop: next, stops: walk.stops, caret: caret)
            caret = next.line ?? caret
            if case .finding(let id) = next.card { went.append(id) }
        }
        return went
    }

    // The order is the one of the list, with the ones that have no line at the end.
    @Test func eachComesOnceAndThenTheFirstAgain() {
        let walk = walk(all)
        expectEqual(press(1, 6, in: walk), ["b7", "a4", "a9", "lost", "whole", "b7"])
        expectEqual(press(-1, 6, in: walk), ["whole", "lost", "a9", "a4", "b7", "whole"])
    }

    @Test func severalOnALineStayInTheirOrder() throws {
        let place = line("Sources/A.swift", 4)
        let conversation = ReviewWalk.Stop(
            card: .conversation(try #require(NodeID("T1"))), line: place)
        let walk = walk([conversation, finding("one", place), finding("two", place)])
        expectEqual(
            walk.stops.map(\.card), [conversation.card, .finding("one"), .finding("two")])
        expectEqual(press(1, 4, in: walk), ["one", "two"])
    }

    @Test func theFirstOneIsWhereYouAre() {
        let walk = walk(all)
        // One on the line itself counts, as you haven't been there with the key.
        expectEqual(press(1, 2, in: walk, caret: line("Sources/A.swift", 4)), ["a4", "a9"])
        expectEqual(press(1, 1, in: walk, caret: line("Sources/A.swift", 5)), ["a9"])
        expectEqual(press(-1, 1, in: walk, caret: line("Sources/A.swift", 5)), ["a4"])
        expectEqual(press(1, 1, in: walk, caret: line("docs/a.md", 1)), ["lost"])
        // A filter hides the file you're in.
        expectEqual(press(1, 1, in: walk, caret: line("gone.md", 1)), ["b7"])
    }

    @Test func aCaretYouMovedIsWhereItGoesOn() {
        let walk = walk(all)
        let last = ReviewWalk.Last(
            stop: finding("b7", line("Sources/B.swift", 7, .left)), stops: walk.stops, caret: nil)
        let caret = line("Sources/A.swift", 4)
        expectEqual(press(1, 1, in: walk, from: last, caret: caret), ["a9"])
        expectEqual(press(-1, 1, in: walk, from: last, caret: caret), ["b7"])
        let first = line("Sources/B.swift", 1)
        expectEqual(press(-1, 1, in: walk, from: last, caret: first), ["whole"])
    }

    // Its file is still loading, or Overview shows it.
    @Test func aCaretThatHasNotComeAlongDoesNotCount() {
        let walk = walk(all)
        let caret = line("Sources/B.swift", 1)
        for (stop, next) in [(all[2], "a9"), (all[0], "whole"), (all[3], "b7")] {
            let last = ReviewWalk.Last(stop: stop, stops: walk.stops, caret: caret)
            expectEqual(press(1, 1, in: walk, from: last, caret: caret), [next])
        }
    }

    @Test func oneYouHaveDealtWithLeavesItsPlace() {
        let place = line("Sources/A.swift", 4)
        let stops = all + [finding("beside", place)]
        let before = walk(stops)
        func next(_ step: Int, after id: String, without gone: Set<String>) -> [String] {
            let stop = stops.first { $0.card == .finding(id) }
            let last = stop.map {
                ReviewWalk.Last(stop: $0, stops: before.stops, caret: line("Sources/B.swift", 1))
            }
            let left = stops.filter { stop in !gone.contains { stop.card == .finding($0) } }
            return press(step, 1, in: walk(left), from: last, caret: stop?.line)
        }
        expectEqual(next(1, after: "a4", without: ["a4"]), ["beside"])
        expectEqual(next(1, after: "beside", without: ["beside"]), ["a9"])
        expectEqual(next(-1, after: "beside", without: ["beside"]), ["a4"])
        expectEqual(next(1, after: "a4", without: ["a4", "beside", "a9"]), ["lost"])
        expectEqual(next(1, after: "lost", without: ["lost"]), ["whole"])
        expectEqual(next(1, after: "whole", without: ["whole"]), ["b7"])
        expectEqual(next(-1, after: "b7", without: ["b7"]), ["whole"])
    }

    @Test func oneIsAlwaysNextAndNoneIsNowhere() {
        let place = line("Sources/A.swift", 4)
        expectEqual(press(1, 3, in: walk([finding("one", place)])), ["one", "one", "one"])
        expectEqual(press(-1, 2, in: walk([finding("one")])), ["one", "one"])
        #expect(walk([]).stop(1, from: nil, caret: place) == nil)
        let last = ReviewWalk.Last(stop: finding("one", place), stops: [], caret: nil)
        #expect(walk([]).stop(1, from: last, caret: place) == nil)
    }
}
