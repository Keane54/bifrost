import Foundation
import Testing

@testable import BifrostReviews

// Where GitHub takes a comment (docs/behaviour/review-window.md, "Writing").
@Suite("lines that take a comment")
struct CommentLinesTests {
    private func comparison(_ hunks: [Hunk], unread: Set<String> = []) throws -> Comparison {
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let tip = try #require(CommitID(String(repeating: "b", count: 40)))
        return Comparison(
            scope: .all,
            bases: FullBases(
                head: head, tip: tip, base: ReviewedBase(branch: "main", mergeBases: [tip])),
            files: [ChangedFile(path: "a", old: "1", new: "2", hunks: hunks)], says: .all,
            target: .same, unread: unread)
    }

    private func right(_ line: Int, from start: Int? = nil) -> FindingPlace {
        FindingPlace(path: "a", line: line, side: .right, startLine: start)
    }

    @Test func aRangeStaysInOneHunk() throws {
        let hunks = [Hunk(left: 1...6, right: 1...8), Hunk(left: 20...26, right: 22...30)]
        let shown = try comparison(hunks)
        #expect(shown.takes(right(8)) && !shown.takes(right(9)))
        #expect(shown.takes(right(8, from: 2)) && !shown.takes(right(23, from: 7)))
        #expect(shown.takes(FindingPlace(path: "a", line: 20, side: .left)))
        #expect(!shown.takes(FindingPlace(path: "a", line: 10, side: .left)))
        #expect(!shown.takes(FindingPlace(path: "b", line: 1, side: .right)))
    }

    // Git was too slow for this one, so its hunks come from its lines.
    @Test func aFileWithoutHunksGoesByItsDiff() throws {
        let old = (1...40).map { "line \($0)" }
        var new = old
        new[9] = "new"
        new[16] = "new"
        new[30] = "new"
        let diff = try #require(
            FileDiff(
                old: old, new: new,
                changes: [
                    LineChange(old: 10..<11, new: 10..<11), LineChange(old: 17..<18, new: 17..<18),
                    LineChange(old: 31..<32, new: 31..<32),
                ]))
        let shown = try comparison([], unread: ["a"])
        #expect(!shown.takes(right(10)))
        // Six lines between two changes are still one hunk.
        #expect(shown.takes(right(20, from: 7), diff: diff))
        #expect(!shown.takes(right(6), diff: diff) && !shown.takes(right(21), diff: diff))
        #expect(shown.takes(right(34), diff: diff) && !shown.takes(right(35), diff: diff))
    }
}
