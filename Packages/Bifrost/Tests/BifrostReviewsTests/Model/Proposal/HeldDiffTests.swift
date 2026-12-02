// A held change's diff as the card shows it (docs/behaviour/reviews.md, "The Proposals panel"): a
// large change starts collapsed, files fold so a shown change never opens too much at once, a very
// long line shows clipped with the full line kept in pieces, and what the user turns stays with
// that card's held commit.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A patch from groups of lines, each line ending in a newline as git writes it.
private func patch(_ groups: [String]...) -> String {
    groups.joined().map { $0 + "\n" }.joined()
}

// A changed text file with one hunk of added lines.
private func added(_ path: String, _ lines: [String]) -> [String] {
    [
        "diff --git a/\(path) b/\(path)", "index 1111111..2222222 100644", "--- a/\(path)",
        "+++ b/\(path)", "@@ -0,0 +1,\(lines.count) @@",
    ] + lines.map { "+" + $0 }
}

private func place(_ card: String = "PRRT_1", _ hex: String = ReviewData.headHex) throws
    -> DiffFolds.Place
{
    DiffFolds.Place(card: .item(try ReviewData.node(card)), commit: try ReviewData.commit(hex))
}

@Suite("the diff of a held change", .testTimeLimit)
struct HeldDiffTests {
    // A small change shows as it did: every file open with its hunk headers and lines, and
    // nothing to show first.
    @Test func aSmallChangeShowsAsItIs() throws {
        let text = patch(added("a.swift", ["let a = 1", "let b = 2"]))
        let diff = try #require(HeldDiff(text))
        #expect(!diff.startsCollapsed && diff.bytes == text.utf8.count)
        #expect(diff.files.map(\.path) == ["a.swift"])
        #expect(
            diff.files[0].lines.map(\.text) == ["@@ -0,0 +1,2 @@", "+let a = 1", "+let b = 2"])
        #expect(diff.files[0].lines.map(\.kind) == [.context, .add, .add])
        #expect(!diff.startsFolded(0))
        let folds = DiffFolds()
        let here = try place()
        #expect(folds.showsFiles(diff, at: here) && folds.isOpen(0, of: diff, at: here))
        #expect(HeldDiff("not a diff\n") == nil)
    }

    // A change over the size the card lays out comfortably starts collapsed until the user shows
    // it. Then a file that's large on its own starts folded while the others are open, and a
    // click turns each one. Another card, or a new commit on the same card, starts afresh.
    @Test func aLargeChangeStartsCollapsedAndALargeFileFolded() throws {
        let long = (0..<2_500).map { String(repeating: "x", count: 99) + "\($0)" }
        let text = patch(added("small.swift", ["let a = 1"]), added("big.min.js", long))
        #expect(text.utf8.count > 200_000)
        let diff = try #require(HeldDiff(text))
        #expect(diff.startsCollapsed)
        #expect([diff.startsFolded(0), diff.startsFolded(1)] == [false, true])
        let here = try place()
        var folds = DiffFolds()
        #expect(!folds.showsFiles(diff, at: here))
        folds.showFiles(at: here)
        #expect(folds.showsFiles(diff, at: here))
        #expect(folds.isOpen(0, of: diff, at: here) && !folds.isOpen(1, of: diff, at: here))
        folds.toggle(1, at: here)
        folds.toggle(0, at: here)
        #expect(!folds.isOpen(0, of: diff, at: here) && folds.isOpen(1, of: diff, at: here))
        folds.toggle(1, at: here)
        #expect(!folds.isOpen(1, of: diff, at: here))
        #expect(!folds.isOpen(2, of: diff, at: here))
        let others = [try place("PRRT_2"), try place("PRRT_1", ReviewData.baseHex)]
        for other in others {
            #expect(folds.turns(at: other) == DiffFolds.Turns())
            #expect(!folds.showsFiles(diff, at: other))
            #expect(folds.isOpen(0, of: diff, at: other) && !folds.isOpen(1, of: diff, at: other))
        }
        // Just at the limit it still shows whole.
        var edge = diff
        edge.bytes = 200_000
        #expect(!edge.startsCollapsed)
    }

    // Files fold by what they show, clipped: a change's only file never folds, however large,
    // since showing the change asks for it. A file of a few huge minified lines shows little, so
    // it stays open. Once the open files would show more than 200,000 bytes, the next file folds,
    // while a small one after it still fits.
    @Test func filesFoldByWhatTheyShow() throws {
        let long = (0..<2_500).map { String(repeating: "x", count: 99) + "\($0)" }
        let alone = try #require(HeldDiff(patch(added("big.min.js", long))))
        #expect(alone.startsCollapsed && !alone.startsFolded(0))
        let minified = Array(repeating: String(repeating: "a;", count: 50_000), count: 3)
        let few = try #require(
            HeldDiff(patch(added("app.min.js", minified), added("a.swift", ["let a = 1"]))))
        #expect(few.startsCollapsed && few.files[0].shownBytes < 2_000)
        #expect(!few.startsFolded(0) && !few.startsFolded(1))
        let medium = (0..<900).map { String(repeating: "y", count: 99) + "\($0)" }
        let many = try #require(
            HeldDiff(
                patch(
                    added("one.json", medium), added("two.json", medium),
                    added("three.json", medium), added("a.swift", ["let a = 1"]))))
        #expect((0..<4).map(many.startsFolded) == [false, false, true, false])
        #expect(!many.startsFolded(4))
    }

    // A line over 400 characters shows its first 400 until the user shows the full line, which
    // then shows as rows of 400, so even a megabyte line lays out a row at a time. The pieces
    // count characters, so they never split one, and they give the line back as git wrote it.
    @Test func aLongLineShowsClippedWithTheFullLineInPieces() throws {
        let minified = String(repeating: "a;", count: 600)
        let accented = String(repeating: "e\u{301}", count: 401)
        let fits = String(repeating: "\u{E9}", count: 399)
        let text = patch(added("app.min.js", [minified, accented, fits]))
        let diff = try #require(HeldDiff(text))
        let lines = diff.files[0].lines
        #expect(lines[1].text == "+" + minified)
        #expect(lines[1].clipped == "+" + String(minified.prefix(399)))
        #expect(lines[1].pieces == 4 && lines[1].piece(0) == lines[1].clipped)
        #expect(lines[1].piece(3) == ";")
        #expect((0..<4).map(lines[1].piece).joined() == lines[1].text)
        #expect(lines[2].clipped?.count == 400 && lines[2].clipped?.last == "e\u{301}")
        #expect(lines[2].piece(1) == "e\u{301}e\u{301}")
        #expect(lines[3].clipped == nil && lines[3].pieces == 1 && lines[3].piece(0) == "+" + fits)
        #expect(lines[0].clipped == nil)
        #expect(diff.files[0].shownBytes == lines.map(\.shownBytes).reduce(0, +))
        let files = try #require(HeldPatch.files(text))
        #expect(files[0].hunks[0].lines == lines.dropFirst().map(\.text))
        #expect(
            diff.files[0].rows(full: [1])
                == [(0, 0), (1, 0), (1, 1), (1, 2), (1, 3), (2, 0), (3, 0)].map {
                    HeldDiffRow(line: $0.0, piece: $0.1)
                })
        #expect(diff.files[0].rows(full: []).map(\.piece) == [0, 0, 0, 0])
        let here = try place()
        var folds = DiffFolds()
        #expect(!folds.showsFull(1, of: 0, at: here))
        folds.showFull(1, of: 0, at: here)
        #expect(folds.showsFull(1, of: 0, at: here) && folds.turns(at: here).fullLines(0) == [1])
        let other = try place("PRRT_2")
        #expect(!folds.showsFull(2, of: 0, at: here) && !folds.showsFull(1, of: 0, at: other))
    }

    // One huge character, such as a letter with thousands of combining marks, can't be clipped by
    // characters, so a piece over 6,400 bytes is cut on unicode scalars instead, and the pieces
    // still give the line back.
    @Test func aHugeCharacterIsCutOnScalars() throws {
        let huge = "a" + String(repeating: "\u{301}", count: 10_000)
        let diff = try #require(HeldDiff(patch(added("marks.txt", [huge]))))
        let line = diff.files[0].lines[1]
        let clipped = try #require(line.clipped)
        #expect(clipped.unicodeScalars.count == 400 && clipped.utf8.count <= 6_400)
        #expect(line.pieces == 26 && line.shownBytes == clipped.utf8.count)
        let joined = (0..<line.pieces).map(line.piece).joined()
        #expect(joined.unicodeScalars.elementsEqual(line.text.unicodeScalars))
    }

    // A file with CRLF line ends keeps a \r on each line of the patch, which would show as a line
    // break, so the diff drops one trailing \r for display. A binary file shows git's lines after
    // "diff --git", and a hunk's heading follows its @@ line.
    @Test func theLinesDropATrailingCarriageReturnAndShowABinaryFile() {
        let hunk = PatchHunk(
            oldStart: 1, oldCount: 2, newStart: 1, newCount: 2, heading: "func a()",
            lines: ["-a = 1\r", "+a = 2\r", " b\r\r"])
        let text = HeldDiffFile(
            PatchFile(header: ["diff --git a/x b/x"], path: "x", binary: false, hunks: [hunk]))
        #expect(
            text.lines.map(\.text) == ["@@ -1,2 +1,2 @@ func a()", "-a = 1", "+a = 2", " b\r"])
        #expect(text.lines.map(\.kind) == [.context, .remove, .add, .context])
        #expect(text.lines.map(\.id) == [0, 1, 2, 3])
        let binary = HeldDiffFile(
            PatchFile(
                header: [
                    "diff --git a/logo.png b/logo.png", "index 1111111..2222222 100644",
                    "Binary files a/logo.png and b/logo.png differ",
                ], path: "logo.png", binary: true, hunks: []))
        #expect(
            binary.lines.map(\.text) == [
                "index 1111111..2222222 100644", "Binary files a/logo.png and b/logo.png differ",
            ])
    }
}
