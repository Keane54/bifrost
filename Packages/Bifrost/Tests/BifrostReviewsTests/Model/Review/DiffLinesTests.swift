// The lines that a diff shows (docs/behaviour/reviews.md, "Review rounds").
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the lines of a diff", .testTimeLimit)
struct DiffLinesTests {
    // The files keep their order, a binary file is marked, and each hunk gives the lines of
    // each side.
    @Test func theFilesAndTheirHunks() {
        let files = ReviewData.diff
        #expect(files.map(\.path) == ["src/a.swift", "img/logo.png"])
        #expect(files.map(\.binary) == [false, true])
        #expect(files[0].hunks == [Hunk(left: 10...13, right: 10...14)])
    }

    // A deleted file keeps its old path, a quoted name of git is read back to UTF-8, also when only
    // the new name of a rename needs quotes, and a hunk with no lines on one side has no range
    // there.
    @Test func quotedAndDeletedPaths() {
        let text = """
            diff --git "a/caf\\303\\251.txt" "b/caf\\303\\251.txt"
            --- "a/caf\\303\\251.txt"
            +++ "b/caf\\303\\251.txt"
            @@ -1 +1,2 @@
            -x
            +y
            +z
            diff --git a/gone.txt b/gone.txt
            deleted file mode 100644
            --- a/gone.txt
            +++ /dev/null
            @@ -1,2 +0,0 @@
            -a
            -b
            diff --git "a/sp ace.png" "b/sp ace.png"
            Binary files "a/sp ace.png" and "b/sp ace.png" differ
            diff --git a/old.ts "b/a\\tb.ts"
            similarity index 100%
            rename from old.ts
            rename to "a\\tb.ts"
            """
        let files = DiffLines.parse(text)
        #expect(files.map(\.path) == ["caf\u{e9}.txt", "gone.txt", "sp ace.png", "a\tb.ts"])
        #expect(files[0].hunks == [Hunk(left: 1...1, right: 1...2)])
        #expect(files[1].hunks == [Hunk(left: 1...2, right: nil)])
        #expect(files[2].binary)
    }

    // A file with "\r\n" endings keeps its later hunks, and so does the file after it. Swift takes
    // "\r\n" for one character, so a split on "\n" alone would pass over all of those lines.
    @Test func windowsLineEndings() {
        let text = [
            "diff --git a/a.txt b/a.txt", "--- a/a.txt", "+++ b/a.txt", "@@ -1,2 +1,2 @@",
            "-one\r", "+1\r", " two\r", "@@ -20 +20 @@", "-x\r", "+\u{301}y\r",
            "diff --git a/b.txt b/b.txt", "--- a/b.txt", "+++ b/b.txt", "@@ -3 +3 @@", "-c\r",
            "+d\r", "",
        ].joined(separator: "\n")
        let files = DiffLines.parse(text)
        #expect(files.map(\.path) == ["a.txt", "b.txt"])
        #expect(
            files.map(\.hunks) == [
                [Hunk(left: 1...2, right: 1...2), Hunk(left: 20...20, right: 20...20)],
                [Hunk(left: 3...3, right: 3...3)],
            ])
        func line(_ path: String, _ line: Int, _ side: DiffSide, start: Int? = nil) -> String? {
            DiffLines.text(
                text, at: FindingPlace(path: path, line: line, side: side, startLine: start))
        }
        #expect(line("a.txt", 2, .right, start: 1) == "1\ntwo")
        #expect(line("a.txt", 20, .right) == "\u{301}y")
        #expect(line("a.txt", 20, .left) == "x")
        #expect(line("b.txt", 3, .left) == "c")
    }

    // A comment counts only on lines of one hunk of its side; a range needs its first line in
    // the same hunk, below its line.
    @Test func aCommentMustBeOnTheLinesOfAHunk() {
        let files = ReviewData.diff
        func shows(_ line: Int, _ side: DiffSide, start: Int? = nil, path: String = "src/a.swift")
            -> Bool
        {
            DiffLines.shows(
                files,
                DraftComment(path: path, line: line, side: side, startLine: start, body: "x"))
        }
        #expect(shows(14, .right))
        #expect(!shows(14, .left))
        #expect(shows(13, .left))
        #expect(!shows(9, .right))
        #expect(shows(12, .right, start: 10))
        #expect(!shows(12, .right, start: 12))
        #expect(!shows(12, .right, start: 9))
        #expect(!shows(11, .right, path: "other.swift"))
    }
}
