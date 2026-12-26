// The conflict markers of git in a file (docs/behaviour/reviews.md, "Merging the base branch").
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private func data(_ text: String?) -> Data? { text.map { Data($0.utf8) } }

@Suite("the conflict markers", .testTimeLimit)
struct ConflictMarkersTests {
    // A text conflict has a line of 7 or more "<", ">" or "|". A lone "=======" is not one.
    @Test(arguments: [
        ("<<<<<<< ours", true),
        (String(repeating: "<", count: 10), true),
        ("=======", false),
        ("a <<<<<<< b", false),
        (">>>>>>> theirs\r\n", true),
        ("let a = 1\n<<<<<<<", true),
        ("<<<<<< six", false),
        ("||||||| base\n", true),
        ("<<<<<<<< eight\n", true),
        ("<<<<<<<x", false),
        ("<<<>>>>> mixed", false),
        ("one\n=======\ntwo\n", false),
        ("", false),
    ])
    func aLineThatStartsWithSevenMarkersCounts(text: String, found: Bool) {
        expectEqual(ConflictMarkers.found(in: Data(text.utf8)), found)
    }

    // The marker lines of a merge are the "<", ">" and "|" lines and each line of exactly 7 "=".
    @Test(arguments: [
        ("=======", 1),
        ("let a = 1\n=======\r\nlet a = 2\n", 1),
        ("<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n", 3),
        ("========", 0),
        ("======", 0),
        ("======= x", 0),
        (" =======", 0),
        ("", 0),
    ])
    func aLineOfSevenEqualsIsAMarkerLine(text: String, lines: Int) {
        expectEqual(ConflictMarkers.lines(in: Data(text.utf8)), lines)
    }

    // A marker line counts as left only when the merge has more marker lines than the head and
    // the base each have: a heading underline or a line that the file had before stays.
    @Test(arguments: [
        ("Title\n=======\nboth\n", "Title\n=======\nfeat\n", "Title\n=======\nmain\n", false),
        ("Title\n=======\nfeat\n=======\nmain\n", "Title\n=======\nfeat\n", "Title\n", true),
        ("x\n>>>>>>> b\n", "x\n", "y\n", true),
        ("x\n>>>>>>> b\n", "x\n>>>>>>> b\n", "y\n", false),
        ("=======\n", nil, nil, true),
        ("=======\n", nil, "=======\n", false),
        ("x\n", nil, nil, false),
    ] as [(String, String?, String?, Bool)])
    func aMarkerLineCountsOnlyWhenTheMergeAddedIt(
        merged: String, head: String?, base: String?, added: Bool
    ) throws {
        let bytes = try #require(data(merged))
        expectEqual(
            ConflictMarkers.added(
                merged: bytes, head: data(head), base: data(base), mergeBase: nil), added)
    }

    // Two sides that each add a heading give a merge with both, and not one line more. A heading
    // that both had before counts once.
    @Test func bothSidesCanAddAHeading() {
        func file(_ headings: String...) -> Data {
            Data(headings.map { "\($0)\n=======\n" }.joined().utf8)
        }
        let (old, head, base) = (file("1.0"), file("1.1", "1.0"), file("1.2", "1.0"))
        #expect(
            !ConflictMarkers.added(
                merged: file("1.2", "1.1", "1.0"), head: head, base: base, mergeBase: old))
        #expect(
            ConflictMarkers.added(
                merged: file("1.2", "1.1", "", "1.0"), head: head, base: base, mergeBase: old))
    }
}
