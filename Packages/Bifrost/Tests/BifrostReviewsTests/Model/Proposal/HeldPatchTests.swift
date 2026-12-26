// Held patches (docs/behaviour/reviews.md, "The state"): the files of a git diff, its stat, and
// whether a rebuilt patch is the one the user saw, where only the line numbers in the hunk headers
// may move and every other byte has to match.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A patch from groups of lines, each line ending in a newline as git writes it.
private func patch(_ groups: [String]...) -> String {
    groups.joined().map { $0 + "\n" }.joined()
}

private let workflow = ".github/workflows/_production.yml"

// The header of a changed text file.
private func header(_ path: String = workflow, index: String = "index 3f1c2aa..8b0d9e4 100644")
    -> [String]
{
    ["diff --git a/\(path) b/\(path)", index, "--- a/\(path)", "+++ b/\(path)"]
}

// A hunk at these line numbers, with its counts worked out from its lines.
private func hunk(_ old: Int, _ new: Int, _ lines: [String], heading: String = "") -> [String] {
    let counted = lines.filter { !$0.hasPrefix("\\") }
    let oldCount = counted.filter { !$0.hasPrefix("+") }.count
    let newCount = counted.filter { !$0.hasPrefix("-") }.count
    return ["@@ -\(old),\(oldCount) +\(new),\(newCount) @@\(heading)"] + lines
}

// The mockup's change to the production workflow: 5 lines of context, 2 removed and 5 added.
private let productionLines = [
    "  name: Production",
    "- permissions:",
    "-   contents: write",
    "+ permissions:",
    "+   contents: read",
    " ",
    "  jobs:",
    "    release:",
    "+     permissions:",
    "+       contents: write",
    "+       id-token: write",
    "      runs-on: ubuntu-latest",
]

// The production lines with one of them swapped for another.
private func swapping(_ line: String, for other: String) -> [String] {
    productionLines.map { $0 == line ? other : $0 }
}

private func binary(_ index: String) -> String {
    patch([
        "diff --git a/logo.png b/logo.png", index, "Binary files a/logo.png and b/logo.png differ",
    ])
}

private let marker = "\\ No newline at end of file"

// Both patches parse and each is the same as itself, but neither is the same as the other.
private func expectDifferent(
    _ seen: String, _ rebuilt: String, sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(HeldPatch.files(seen) != nil, "the seen patch parses", sourceLocation: sourceLocation)
    #expect(HeldPatch.files(rebuilt) != nil, "the rebuild parses", sourceLocation: sourceLocation)
    #expect(HeldPatch.same(seen, seen), sourceLocation: sourceLocation)
    #expect(HeldPatch.same(rebuilt, rebuilt), sourceLocation: sourceLocation)
    #expect(!HeldPatch.same(seen, rebuilt), sourceLocation: sourceLocation)
    #expect(!HeldPatch.same(rebuilt, seen), sourceLocation: sourceLocation)
}

@Suite("held patches", .testTimeLimit)
struct HeldPatchTests {
    // The head moved and the held change now sits lower in the file, so only the line numbers in
    // its hunk header differ, and that's still the patch the user saw.
    @Test func theSamePatchAtOtherLineNumbersIsTheSame() {
        let seen = patch(header(), ["@@ -12,7 +12,10 @@"], productionLines)
        let rebuilt = patch(header(), ["@@ -40,7 +40,10 @@"], productionLines)
        #expect(HeldPatch.files(seen) != nil)
        #expect(HeldPatch.same(seen, rebuilt))
        #expect(HeldPatch.same(rebuilt, seen))
        // Each hunk can move by its own amount, and each side by its own.
        let steps = ["   steps:", "-    - run: plan", "+    - run: plan --read-only"]
        #expect(
            HeldPatch.same(
                patch(header(), hunk(12, 12, productionLines), hunk(30, 33, steps)),
                patch(header(), hunk(15, 20, productionLines), hunk(90, 101, steps))))
    }

    // The user saw the context too, so its white space has to match: a trailing space, or a tab
    // where there were two spaces.
    @Test func aContextLineThatDiffersOnlyInWhiteSpaceIsNotTheSame() {
        let seen = patch(header(), hunk(12, 12, productionLines))
        expectDifferent(seen, patch(header(), hunk(12, 12, swapping("  jobs:", for: "  jobs: "))))
        expectDifferent(
            seen, patch(header(), hunk(12, 12, swapping("    release:", for: " \t release:"))))
    }

    @Test func anAddedOrRemovedLineThatDiffersIsNotTheSame() {
        let seen = patch(header(), hunk(12, 12, productionLines))
        let added = swapping("+   contents: read", for: "+   contents: none")
        expectDifferent(seen, patch(header(), hunk(12, 12, added)))
        let removed = swapping("-   contents: write", for: "-   contents: all")
        expectDifferent(seen, patch(header(), hunk(12, 12, removed)))
        // The same lines in another order are another change.
        var swapped = productionLines
        swapped.swapAt(9, 10)
        expectDifferent(seen, patch(header(), hunk(12, 12, swapped)))
    }

    // Only another copy of the lines a hunk goes on counts. Copies that were there already don't,
    // and neither does a file where one of them has gone.
    @Test func aNewCopyOfTheLinesIsFound() {
        let seen = patch(header(), hunk(1, 1, [" a", "-b", "+B", "", " c"]))
        func isCopied(_ before: String, _ after: String) -> Bool {
            HeldPatch.isCopied(seen, before: Data(before.utf8), after: Data(after.utf8))
        }
        let lines = "a\nb\n\nc\n"
        #expect(isCopied(lines, lines + lines) && isCopied(lines + lines, lines + lines + lines))
        #expect(!isCopied(lines, "x\n" + lines + "a\nb\nc\n"))
        #expect(!isCopied(lines + lines, "x\n" + lines + lines) && !isCopied(lines + lines, lines))
        // Next to the lines a copy changes what's under them, or above them.
        let under = patch(header(), hunk(1, 1, [" a", " b", " c", "-d", "+D", " }"]))
        let above = patch(header(), hunk(1, 1, [" {", "-d", "+D", " a", " b", " c"]))
        for (seen, before, after) in [
            (under, "a\nb\nc\nd\n}\n", "a\nb\nc\nd\n\na\nb\nc\nd\n}\n"),
            (above, "{\nd\na\nb\nc\n", "{\nd\na\nb\nc\n\nd\na\nb\nc\n"),
        ] {
            let (before, after) = (Data(before.utf8), Data(after.utf8))
            #expect(HeldPatch.isCopied(seen, before: before, after: after))
            #expect(!HeldPatch.isCopied(seen, before: before, after: before + Data("}\n".utf8)))
        }
        let new = patch(header(), hunk(0, 1, ["+a"]))
        #expect(!HeldPatch.isCopied(new, before: Data(), after: Data("x\n".utf8)))
    }

    // The heading is the function line git shows after the second @@, and the counts say how many
    // lines the hunk covers, so a change to either is a change to what the user saw.
    @Test func anotherHeadingOrCountIsNotTheSame() {
        let seen = patch(header(), hunk(12, 12, productionLines, heading: " on:"))
        expectDifferent(seen, patch(header(), hunk(12, 12, productionLines)))
        let other = patch(header(), hunk(12, 12, productionLines, heading: " env:"))
        expectDifferent(seen, other)
        // One more line of context changes both counts, one more added line only the new one.
        expectDifferent(
            seen, patch(header(), hunk(12, 12, productionLines + ["  deploy:"], heading: " on:")))
        expectDifferent(
            seen, patch(header(), hunk(12, 12, productionLines + ["+  deploy:"], heading: " on:")))
        // Counts that don't fit the lines don't parse, so they're never the same.
        let miscounted = patch(header(), ["@@ -12,8 +12,11 @@ on:"], productionLines)
        #expect(HeldPatch.files(miscounted) == nil)
        #expect(!HeldPatch.same(seen, miscounted))
        #expect(!HeldPatch.same(miscounted, seen))
    }

    @Test func anExtraFileOrHunkIsNotTheSame() {
        let first = hunk(12, 12, productionLines)
        let second = hunk(40, 43, ["   steps:", "-    - run: plan", "+    - run: plan --read-only"])
        let readme = header("README.md", index: "index 1111111..2222222 100644")
        let other = patch(readme, hunk(1, 1, ["-Old", "+New"]))
        let seen = patch(header(), first, second)
        expectDifferent(seen, patch(header(), first))
        expectDifferent(seen, patch(header(), first, second, hunk(60, 63, ["-a", "+b"])))
        expectDifferent(seen, seen + other)
        // A hunk that moved: the same hunks in another order, or a hunk in another file.
        expectDifferent(seen, patch(header(), second, first))
        expectDifferent(
            patch(header(), first) + patch(readme, second),
            patch(header(), second) + patch(readme, first))
        // The same files in another order.
        expectDifferent(seen + other, other + seen)
    }

    // A mode change and a rename are in the file's header, so they have to match as well.
    @Test func aModeChangeMustMatch() {
        func modeChange(_ mode: String) -> String {
            patch(["diff --git a/deploy.sh b/deploy.sh", "old mode 100644", "new mode \(mode)"])
        }
        expectDifferent(modeChange("100755"), modeChange("100644"))
        let withHunk = patch(
            [
                "diff --git a/\(workflow) b/\(workflow)", "old mode 100644", "new mode 100755",
                "index 3f1c2aa..8b0d9e4", "--- a/\(workflow)", "+++ b/\(workflow)",
            ], hunk(12, 12, productionLines))
        expectDifferent(withHunk, patch(header(), hunk(12, 12, productionLines)))
        func rename(_ name: String) -> String {
            patch([
                "diff --git a/deploy.yml b/\(name)", "similarity index 100%",
                "rename from deploy.yml", "rename to \(name)",
            ])
        }
        expectDifferent(rename("release.yml"), rename("publish.yml"))
    }

    // Lines split on the newline byte alone, so a "\r" stays in its line and a CRLF line isn't
    // the same as an LF one. The no-newline marker belongs to its hunk, so it has to match too.
    @Test func aCarriageReturnOrANewlineMarkerMustMatch() {
        expectDifferent(
            patch(header(), hunk(3, 3, ["-b", "+a\r"])), patch(header(), hunk(3, 3, ["-b", "+a"])))
        expectDifferent(
            patch(header(), hunk(3, 3, [" x\r", "-b", "+a"])),
            patch(header(), hunk(3, 3, [" x", "-b", "+a"])))
        expectDifferent(
            patch(header(), hunk(3, 3, ["-b", "+a", marker])),
            patch(header(), hunk(3, 3, ["-b", "+a"])))
        expectDifferent(
            patch(header(), hunk(3, 3, ["-b", marker, "+a", marker])),
            patch(header(), hunk(3, 3, ["-b", "+a", marker])))
        // A CRLF line still ends at its "\n", with its "\r" kept.
        let crlf = HeldPatch.files(patch(header(), hunk(3, 3, ["-b\r", "+a\r", "+c\r"])))
        expectEqual(
            crlf?.first?.hunks.first?.lines.map { Array($0.utf8) },
            ["-b\r", "+a\r", "+c\r"].map { Array($0.utf8) })
    }

    // Swift's == treats an "e" with a combining accent as the same text as "é", but they're other
    // bytes, so the patch isn't the one the user saw.
    @Test func canonicallyEqualTextIsNotTheSameBytes() {
        expectEqual("+e\u{301}", "+\u{e9}")
        expectDifferent(
            patch(header(), hunk(3, 3, ["-a", "+e\u{301}"])),
            patch(header(), hunk(3, 3, ["-a", "+\u{e9}"])))
        expectDifferent(
            patch(header(), hunk(3, 3, [" caf\u{e9}", "-a", "+b"])),
            patch(header(), hunk(3, 3, [" cafe\u{301}", "-a", "+b"])))
        expectDifferent(
            patch(header(), hunk(3, 3, ["-a", "+b"], heading: " caf\u{e9}")),
            patch(header(), hunk(3, 3, ["-a", "+b"], heading: " cafe\u{301}")))
        expectDifferent(
            patch(header("caf\u{e9}.txt"), hunk(3, 3, ["-a", "+b"])),
            patch(header("cafe\u{301}.txt"), hunk(3, 3, ["-a", "+b"])))
    }

    // A text file's index line names its old blob, which moves when the head changed the file
    // outside the hunks, so it doesn't count. A binary file shows no lines, so its blobs are all
    // there is to compare.
    @Test func anIndexLineOnlyMattersForABinaryFile() {
        #expect(
            HeldPatch.same(
                patch(header(), hunk(12, 12, productionLines)),
                patch(header(index: "index 9e0d4c1..5a7b2f3 100644"), hunk(40, 40, productionLines))
            ))
        let held = binary("index 1111111..2222222 100644")
        #expect(HeldPatch.same(held, binary("index 1111111..2222222 100644")))
        expectDifferent(held, binary("index 3333333..2222222 100644"))
        expectDifferent(held, binary("index 1111111..4444444 100644"))
        // A file that turned binary isn't the text change the user saw.
        expectDifferent(
            patch(
                header("logo.png", index: "index 1111111..2222222 100644"),
                hunk(1, 1, ["-a", "+b"])), held)
    }

    // The stat counts the files and the added and removed lines of the hunks, never the "---" and
    // "+++" lines of a header, even where an added or removed line looks like one.
    @Test func theStatCountsFilesAndLines() {
        expectEqual(
            HeldPatch.stat(patch(header(), ["@@ -12,7 +12,10 @@"], productionLines)),
            DiffStat(files: 1, added: 5, removed: 2))
        let three =
            patch(header(), hunk(12, 12, productionLines))
            + binary("index 1111111..2222222 100644")
            + patch(header("notes.md"), hunk(1, 1, ["--- a", "+++ b"]))
        expectEqual(HeldPatch.stat(three), DiffStat(files: 3, added: 6, removed: 3))
    }

    // Size never stops a patch from showing: one over the 200,000 bytes the card used to cap it
    // at still has its files and its stat. The identity rule has no size limit either, so a large
    // patch whose line numbers grow a digit isn't sent out of date.
    @Test func aLargePatchStillHasItsFilesAndStat() throws {
        let added = (0..<2_500).map { "+" + String(repeating: "x", count: 99) + "\($0)" }
        let large = patch(header(), hunk(0, 1, added))
        #expect(large.utf8.count > 200_000)
        let files = try #require(HeldPatch.files(large))
        expectEqual(files.first?.hunks.first?.lines, added)
        expectEqual(HeldPatch.stat(large), DiffStat(files: 1, added: 2_500, removed: 0))
        #expect(HeldPatch.same(large, patch(header(), hunk(0, 1_000, added))))
    }

    // The files keep every line as git wrote it, and each has the path the card names it by: the
    // new path of a rename and the old path of a deleted file. A missing count is 1.
    @Test func theFilesKeepTheirLinesAndPaths() throws {
        let text =
            patch(header(), hunk(12, 12, productionLines, heading: " on:"))
            + patch([
                "diff --git a/old.sh b/new.sh", "similarity index 100%", "rename from old.sh",
                "rename to new.sh",
            ])
            + patch([
                "diff --git a/gone.txt b/gone.txt", "deleted file mode 100644",
                "index 1111111..0000000", "--- a/gone.txt", "+++ /dev/null", "@@ -1 +0,0 @@",
                "-bye",
            ])
            + binary("index 1111111..2222222 100644")
        let files = try #require(HeldPatch.files(text))
        expectEqual(files.map(\.path), [workflow, "new.sh", "gone.txt", "logo.png"])
        expectEqual(files.map(\.binary), [false, false, false, true])
        expectEqual(files[0].header, header())
        expectEqual(
            files[0].hunks,
            [
                PatchHunk(
                    oldStart: 12, oldCount: 7, newStart: 12, newCount: 10, heading: "on:",
                    lines: productionLines)
            ])
        #expect(files[1].hunks.isEmpty)
        expectEqual(
            files[2].hunks,
            [
                PatchHunk(
                    oldStart: 1, oldCount: 1, newStart: 0, newCount: 0, heading: "",
                    lines: ["-bye"])
            ])
    }

    // With diff.suppressBlankEmpty in the user's git config, a blank context line has no space,
    // and git apply takes it that way too. It's still a different line from one with the space.
    @Test func aBlankContextLineMayHaveNoSpace() {
        let bare = patch(header(), ["@@ -3,3 +3,3 @@", " a", "", "-b", "+c"])
        expectEqual(HeldPatch.files(bare)?.first?.hunks.first?.lines, [" a", "", "-b", "+c"])
        expectDifferent(bare, patch(header(), ["@@ -3,3 +3,3 @@", " a", " ", "-b", "+c"]))
    }

    @Test func aTextThatIsNotADiffGivesNil() {
        let good = patch(header(), hunk(3, 3, ["-a", "+b"]))
        let lines = ["-a", "+b"]
        let texts = [
            "", "\n", "hello\n", patch(hunk(3, 3, lines)), "hello\n" + good,
            String(good.dropLast()),
            // A bad @@ line.
            patch(header(), ["@@ -3,1 +3,1"], lines),
            patch(header(), ["@@ -x,1 +3,1 @@"], lines),
            patch(header(), ["@@ -3, +3,1 @@"], lines),
            patch(header(), ["@@ -3,1 +3,1 @@on:"], lines),
            patch(header(), ["@@ -3,1 +3,1 @@ "], lines),
            patch(header(), ["@@@ -3,1 -3,1 +3,1 @@@"], lines),
            patch(header(), ["@@ -3,0 +3,0 @@"]),
            // Lines that don't add up to the counts, or aren't lines of a hunk.
            patch(header(), ["@@ -3,2 +3,1 @@"], lines),
            patch(header(), ["@@ -3,1 +3,1 @@"], lines + ["+c"]),
            patch(header(), ["@@ -3,1 +3,1 @@"], ["-a", "*b"]),
            patch(header(), ["@@ -3,1 +3,1 @@"], [marker] + lines),
            patch(header(), hunk(3, 3, ["-a", marker, marker, "+b"])),
            // A header git doesn't write.
            patch(["diff --git a/x b/x", "something else"]),
            patch(["diff --git a/x b/x", "index 1111111..2222222"], hunk(3, 3, lines)),
            patch(["diff --git a/x b/x", "--- a/x", "+++ b/x"]),
            patch(["diff --git a/x b/x", "+++ b/x", "--- a/x"], hunk(3, 3, lines)),
            patch(
                ["diff --git a/x b/x", "Binary files a/x and b/x differ", "--- a/x", "+++ b/x"],
                hunk(3, 3, lines)),
        ]
        for text in texts {
            #expect(!HeldPatch.canShow(text), "\(text.debugDescription)")
            #expect(HeldPatch.files(text) == nil, "\(text.debugDescription)")
            #expect(HeldPatch.stat(text) == nil, "\(text.debugDescription)")
            #expect(!HeldPatch.same(text, text), "\(text.debugDescription)")
        }
        #expect(HeldPatch.canShow(good) && HeldPatch.files(good) != nil)
    }

    // Nothing hostile makes the parse crash or hang: a huge line, absurd numbers in an @@ line or
    // counts far past the lines there are.
    @Test func hostileTextIsRefused() {
        let huge = String(repeating: "x", count: 1_000_000)
        let texts = [
            huge, huge + "\n",
            patch(header(), ["@@ -99999999999999999999999,1 +1,1 @@"], ["-a", "+b"]),
            patch(header(), ["@@ -1,1 +1,99999999999999999999999 @@"], ["-a", "+b"]),
            patch(header(), ["@@ -1,999999999 +1,999999999 @@"], [" a"]),
        ]
        for text in texts {
            #expect(HeldPatch.files(text) == nil)
            #expect(HeldPatch.stat(text) == nil)
            #expect(!HeldPatch.same(text, text))
        }
        // A huge line in a real diff reads whole.
        let long = patch(header(), hunk(1, 1, ["-a", "+" + huge]))
        expectEqual(HeldPatch.files(long)?.first?.hunks.first?.lines, ["-a", "+" + huge])
        expectEqual(HeldPatch.stat(long), DiffStat(files: 1, added: 1, removed: 1))
    }

    // A byte that isn't UTF-8 reaches Bifrost as U+FFFD, so the card couldn't show the real byte
    // and two different bytes would read the same: such a patch can't be shown or match anything,
    // but its stat still counts.
    @Test func aByteThatIsNotUTF8IsRefused() {
        let bytes = Array(patch(header(), hunk(1, 1, ["-a", "+b?"])).utf8).map {
            $0 == UInt8(ascii: "?") ? 0xFF : $0
        }
        let lossy = String(decoding: bytes, as: UTF8.self)
        #expect(lossy.unicodeScalars.contains("\u{FFFD}"))
        #expect(!HeldPatch.canShow(lossy) && HeldPatch.files(lossy) == nil)
        #expect(!HeldPatch.same(lossy, lossy))
        expectEqual(HeldPatch.stat(lossy), DiffStat(files: 1, added: 1, removed: 1))
    }
}
