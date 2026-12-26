// The word diff of a ticket edit's card (docs/behaviour/reviews.md, "The agent's proposals"): what
// came in, what went, and the plain text a long field falls back to.
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("the word diff of a ticket edit", .testTimeLimit)
struct TextDiffTests {
    // The new text, from the kept and inserted pieces.
    private static func new(_ pieces: [TextPiece]) -> String {
        pieces.filter { $0.mark != .removed }.map(\.text).joined()
    }

    // The mockup's criterion: the words that came in are one inserted piece, the space before
    // them stays kept, and the pieces give the new text back.
    @Test func anInsertionIsMarked() throws {
        let old = "Given a PR from this repository"
        let new = "Given a PR from this repository (except Dependabot PRs)"
        let pieces = try #require(TextDiff.pieces(old, new))
        expectEqual(
            pieces,
            [
                TextPiece("Given a PR from this repository ", .kept),
                TextPiece("(except Dependabot PRs)", .inserted),
            ])
        expectEqual(Self.new(pieces), new)
        // A mark that sticks to a word doesn't hide the word it sticks to.
        let longer = try #require(
            TextDiff.pieces(
                "Given a PR from this repository, when a commit is pushed to it",
                "Given a PR from this repository (except Dependabot PRs), when a commit is "
                    + "pushed to it"))
        expectEqual(longer.filter { $0.mark != .kept }.map(\.text), ["(except Dependabot PRs)"])
        expectEqual(TextDiff.pieces(old, old), [TextPiece(old, .kept)])
        expectEqual(TextDiff.pieces("", ""), [])
    }

    // The words that went are one removed piece, with the old spacing between them, before what
    // replaced them. White space is kept as the new text has it, line breaks included.
    @Test func aRemovalIsMarked() throws {
        let pieces = try #require(
            TextDiff.pieces(
                "Given a PR from this repository, when a commit is pushed",
                "Given a PR, when a commit is pushed"))
        expectEqual(
            pieces,
            [
                TextPiece("Given a PR", .kept), TextPiece("from this repository", .removed),
                TextPiece(", when a commit is pushed", .kept),
            ])
        let swapped = try #require(TextDiff.pieces("Keep the old\nname here", "Keep the new\nname"))
        expectEqual(
            swapped,
            [
                TextPiece("Keep the ", .kept), TextPiece("old", .removed),
                TextPiece("new", .inserted), TextPiece("\nname", .kept),
                TextPiece("here", .removed),
            ])
        expectEqual(Self.new(swapped), "Keep the new\nname")
        expectEqual(TextDiff.pieces("Old words", ""), [TextPiece("Old words", .removed)])
    }

    // Over 2,000 words a side the diff gives nil, and the card shows the new text plain. Only
    // runs of letters and digits count as words, so marks don't bring the limit nearer.
    @Test func aLongTextGivesNil() {
        let most = Array(repeating: "word", count: TextDiff.maxWords).joined(separator: " ")
        expectEqual(TextDiff.maxWords, 2_000)
        let changed = String(most.dropLast(4)) + "more"
        expectEqual(TextDiff.pieces(most, changed)?.last, TextPiece("more", .inserted))
        let marked = Array(repeating: "word,", count: TextDiff.maxWords).joined(separator: " ")
        #expect(TextDiff.pieces(marked, marked + " (-)") != nil)
        #expect(TextDiff.pieces(most + " word", "short") == nil)
        #expect(TextDiff.pieces("short", most + " word") == nil)
    }

    // Marks don't count as words, so a text that's mostly marks, such as a markdown table changed
    // at its first and last line, stays under maxWords yet would need a huge table: that gives
    // nil too, and a smaller one still gets its diff.
    @Test func aTextFullOfMarksGivesNil() {
        func table(_ rows: Int, _ first: String, _ last: String) -> String {
            first + "\n" + String(repeating: "|-|-|\n", count: rows) + last
        }
        expectEqual(TextDiff.maxCells, 4_000_000)
        #expect(TextDiff.pieces(table(500, "| a |", "| b |"), table(500, "| c |", "| d |")) == nil)
        #expect(TextDiff.pieces(table(100, "| a |", "| b |"), table(100, "| c |", "| d |")) != nil)
    }
}
