// The rows of a file and the joining of git's list with its patch (docs/behaviour/review-diff.md).
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the rows of a diff", .testTimeLimit)
struct FileDiffTests {
    // Twenty lines, with line 10 changed into two and line 12 gone.
    private func sample() throws -> FileDiff {
        var new = (1...20).map { "\($0)" }
        new.replaceSubrange(9...11, with: ["ten", "ten and a half", "11"])
        return try #require(
            FileDiff(
                old: (1...20).map { "\($0)" }, new: new,
                changes: [
                    LineChange(old: 10..<11, new: 10..<12), LineChange(old: 12..<13, new: 13..<13),
                ]))
    }

    @Test func theRowsOfBothLayouts() throws {
        let diff = try sample()
        // The gaps and the unchanged lines round the changes are the same in both.
        func whole(_ middle: [DiffRow]) -> [DiffRow] {
            func same(_ lines: ClosedRange<Int>) -> [DiffRow] {
                lines.map { .line(old: $0, new: $0, changed: false) }
            }
            var rows: [DiffRow] = [.gap(old: 1..<7, new: 1..<7)]
            rows += same(7...9)
            rows += middle
            rows += same(13...15)
            rows.append(.gap(old: 16..<21, new: 16..<21))
            return rows
        }
        let unified: [DiffRow] = [
            .line(old: 10, new: nil, changed: true), .line(old: nil, new: 10, changed: true),
            .line(old: nil, new: 11, changed: true), .line(old: 11, new: 12, changed: false),
            .line(old: 12, new: nil, changed: true),
        ]
        expectEqual(diff.rows(.unified), whole(unified))
        let sideBySide: [DiffRow] = [
            .line(old: 10, new: 10, changed: true), .line(old: nil, new: 11, changed: true),
            .line(old: 11, new: 12, changed: false), .line(old: 12, new: nil, changed: true),
        ]
        expectEqual(diff.rows(.sideBySide), whole(sideBySide))
    }

    // What a row's height comes from. A tab goes to the next stop, and an ending takes no room.
    @Test func howManyColumnsALineTakes() throws {
        let text = "ab\tc\n\t\n\r\nd\u{e9}\nlast\rone\nend"
        let diff = try #require(
            FileDiff(
                old: FileText(), new: FileText(Data(text.utf8)),
                changes: [
                    LineChange(old: 1..<1, new: 1..<7)
                ]))
        expectEqual(diff.columns(.right, tab: 4), [5, 4, 0, nil, nil, 3])
        #expect(diff.columns(.left, tab: 4).isEmpty)
    }

    @Test func theLineAChangedOneStandsNextTo() throws {
        let diff = try sample()
        #expect(diff.partner(10, .left) == 10 && diff.partner(10, .right) == 10)
        // The second new line has no old one, and neither has an unchanged line.
        #expect(diff.partner(11, .right) == nil && diff.partner(11, .left) == nil)
        #expect(diff.partner(12, .left) == nil && diff.partner(20, .left) == nil)
    }

    // An opened part of a gap leaves a gap on each side of it, and opening twice, over an edge or
    // where nothing's hidden shows no line twice.
    @Test func openingAGap() throws {
        let diff = try sample()
        let rows = diff.rows(.unified, opened: [3..<5, 4..<5, 18..<99, 8..<11])
        expectEqual(
            rows.prefix(5),
            [
                .gap(old: 1..<3, new: 1..<3), .line(old: 3, new: 3, changed: false),
                .line(old: 4, new: 4, changed: false), .gap(old: 5..<7, new: 5..<7),
                .line(old: 7, new: 7, changed: false),
            ])
        expectEqual(
            rows.suffix(5),
            [
                .line(old: 15, new: 15, changed: false), .gap(old: 16..<18, new: 16..<18),
                .line(old: 18, new: 18, changed: false), .line(old: 19, new: 19, changed: false),
                .line(old: 20, new: 20, changed: false),
            ])
        let all = diff.rows(.unified, opened: [1..<21])
        expectEqual(all.count, 22)
    }

    // Git's heading of a hunk is for the gap right above it. Opening a part of the gap leaves it
    // with the part that's next to the hunk.
    @Test func aGapSaysWhereItsHunkIs() throws {
        let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
        let same = (1...3).map { _ in " x\n" }.joined()
        let patch = """
            diff --git a/x b/x
            index \(a)..\(b) 100644
            --- a/x
            +++ b/x
            @@ -7,9 +7,9 @@ class A {
            \(same)-1
            +1
             x
            -2
            +2
            \(same)@@ -27,7 +27,7 @@
            \(same)-3
            +3
            \(same)
            """
        let changes = try #require(HeldPatch.sections(patch)?.first?.changes)
        expectEqual(changes.map(\.heading), ["class A {", nil, nil])
        let lines = (1...40).map { "\($0)" }
        let diff = try #require(FileDiff(old: lines, new: lines, changes: changes))
        expectEqual(diff.heading(under: 7), "class A {")
        #expect(diff.heading(under: 3) == nil)
        #expect(diff.heading(under: 27) == nil && diff.heading(under: 41) == nil)
    }

    // Changes that don't fit the text would make every number after them wrong.
    @Test func changesThatDontFitAreRefused() {
        let lines = ["a", "b"]
        #expect(FileDiff(old: lines, new: lines, changes: []) != nil)
        for change in [
            LineChange(old: 1..<2, new: 1..<3), LineChange(old: 2..<3, new: 1..<2),
            LineChange(old: 3..<4, new: 3..<4),
        ] {
            #expect(FileDiff(old: lines, new: lines, changes: [change]) == nil)
        }
    }

    // A line keeps the bytes of its ending apart, and only a newline ends one.
    @Test func theTextOfALine() {
        let text = FileText(Data("a\r\nb\u{2028}c\rd\n\n\u{FEFF}é".utf8) + Data([0xFF]))
        expectEqual(text.count, 4)
        expectEqual((1...5).map(text.text), ["a", "b\u{2028}c\rd", "", "\u{FEFF}é\u{FFFD}", ""])
        expectEqual((1...5).map(text.ending), ["\r\n", "\n", "\n", "", ""])
        expectEqual(FileText().count, 0)
        expectEqual(FileText(Data("a\n".utf8)).count, 1)
    }

    // The list and the patch go together by their blobs. Anything else is no answer at all, as the
    // lines of one file would show under the name of another.
    @Test func aPatchOfOtherFilesIsRefused() throws {
        let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
        let entries = try #require(RawEntry.parse(":100644 100644 \(a) \(b) M\0x b/y.txt\0"))
        expectEqual(entries.map(\.path), ["x b/y.txt"])
        func patch(_ old: String, _ new: String) -> String {
            """
            diff --git a/x b/y.txt b/x b/y.txt
            index \(old)..\(new) 100644
            --- a/x b/y.txt
            +++ b/x b/y.txt
            @@ -1 +1 @@
            -a
            +b

            """
        }
        expectEqual(ComparedFile.join(entries, patch(a, b))?.count, 1)
        #expect(ComparedFile.join(entries, patch(b, a)) == nil)
        #expect(ComparedFile.join(entries, "") == nil)
        #expect(ComparedFile.join(entries, patch(a, b) + patch(a, b)) == nil)
        expectEqual(ComparedFile.join([], ""), [])
        #expect(RawEntry.parse(":100644 100644 \(a) \(b) R100\0only one\0") == nil)
        #expect(RawEntry.parse("fatal: no\0") == nil)
    }

    @Test func whyAFileIsGenerated() {
        let named: [(String, String?)] = [
            ("Package.resolved", "Lockfile"), ("web/pnpm-lock.yaml", "Lockfile"),
            ("dist/app.min.js", "Minified"), ("app.js.map", "Source map"),
            ("a/node_modules/b/index.js", "Installed package"),
            ("api/user.pb.go", "Protocol Buffers"),
            ("src/lock.swift", nil), ("node_modules", nil), ("package.json", nil), ("", nil),
        ]
        for (path, reason) in named {
            expectEqual(GeneratedFile.reason(path, marked: nil), reason, "\(path)")
            #expect(GeneratedFile.reason(path, marked: false) == nil, "\(path)")
            expectEqual(
                GeneratedFile.reason(path, marked: true), reason ?? "Set in .gitattributes",
                "\(path)")
        }
    }
}
