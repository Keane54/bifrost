import BifrostTestSupport
import CoreText
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Which rows there are, how high they are and where, without any view.
@Suite("the rows of the code", .testTimeLimit)
@MainActor
struct CodeRowsTests {
    private let look = CodeLook(size: 12, layout: .unified)

    // Forty lines with line 20 changed into two.
    private func diff(_ second: String = "twenty and a half") throws -> FileDiff {
        var new = (1...40).map { "\($0)" }
        new.replaceSubrange(19...19, with: ["twenty", second])
        return try #require(
            FileDiff(
                old: (1...40).map { "\($0)" }, new: new,
                changes: [LineChange(old: 20..<21, new: 20..<22)]))
    }

    private func rows(
        _ files: [FileShown], _ cards: [CardPlace] = [], _ layout: DiffLayout = .unified,
        width: Double = 900
    ) -> CodeRows {
        let geometry = CodeGeometry(size: 12, layout: layout, width: width)
        var rows = CodeRows(geometry: geometry)
        _ = rows.show(files, cards: cards, geometry: geometry)
        return rows
    }

    private func right(_ line: Int, _ path: String = "a") -> LinePlace {
        LinePlace(path: path, side: .right, line: line)
    }

    private func kinds(_ rows: CodeRows, _ file: Int = 0) -> [CodeRow.Kind] {
        rows.files[file].rows.map(\.kind)
    }

    @Test func aFileIsItsHeaderAndItsLines() throws {
        let file = FileShown(path: "a", diff: try diff())
        let unified = rows([file, FileShown(path: "b"), FileShown(path: "c", folded: true)])
        expectEqual(kinds(unified), [.header, .gap] + Array(repeating: .line, count: 9) + [.gap])
        #expect(kinds(unified, 1) == [.header, .loading] && kinds(unified, 2) == [.header])
        let height = look.header + 2 * look.gap + 9 * look.row
        expectEqual(
            unified.tops,
            [
                0, height, height + look.header + look.message,
                height + 2 * look.header + look.message,
            ])
        // Side by side the old line is next to the first new one.
        expectEqual(kinds(rows([file], [], .sideBySide)).count { $0 == .line }, 8)
    }

    // Every height leads to the row that's there, from the first point to the last.
    @Test func everyPointHasItsRow() throws {
        let files = [
            FileShown(path: "a", diff: try diff()), FileShown(path: "b", diff: try diff()),
        ]
        let all = rows(files)
        var spot = try #require(all.spot(at: 0))
        var count = 1
        while let next = all.after(spot) {
            expectEqual(all.bottom(spot), all.top(next))
            #expect(
                all.spot(at: all.top(next)) == next && all.spot(at: all.top(next) - 0.5) == spot)
            spot = next
            count += 1
        }
        #expect(count == 24 && all.spots(0..<all.height).count == 24)
        #expect(
            all.spot(at: 1_000_000) == spot && all.spot(at: -50) == CodeRows.Spot(file: 0, row: 0))
    }

    // Both sides are as high as the longer one, and the height is that of what's drawn.
    @Test func aLongLineTakesMoreRows() throws {
        let long = String(repeating: "word ", count: 60)
        for layout in [DiffLayout.unified, .sideBySide] {
            let all = rows([FileShown(path: "a", diff: try diff(long))], [], layout, width: 700)
            let spot = try #require(all.spot(of: right(21)))
            let file = all.files[0]
            let text = try #require(file.text(all[spot], .right))
            let drawn = DrawnText(
                text.text, start: text.start, isPlain: text.isPlain, in: all.geometry.text)
            #expect(drawn.rows.count > 2)
            expectEqual(all.bottom(spot) - all.top(spot), Double(drawn.rows.count) * look.row)
        }
    }

    @Test func aVeryLongLineIsSeveralRows() throws {
        let all = rows([FileShown(path: "a", diff: try diff(String(repeating: "x", count: 9000)))])
        let first = try #require(all.spot(of: right(21)))
        let last = try #require(all.spot(of: right(21), piece: 2))
        expectEqual(last.row, first.row + 2)
        expectEqual(all.files[0].text(all[last], .right)?.start, 8000)
        expectEqual(all[try #require(all.after(last))].line(.right), 22)
    }

    // Beside a very long line a short one is there once, and not once for each piece.
    @Test func aShortLineBesideAVeryLongOneIsThereOnce() throws {
        let diff = try #require(
            FileDiff(
                old: ["short"], new: [String(repeating: "x", count: 9000)],
                changes: [LineChange(old: 1..<2, new: 1..<2)]))
        let file = rows([FileShown(path: "a", diff: diff)], [], .sideBySide).files[0]
        let texts = file.rows.filter { $0.kind == .line }.map { file.text($0, .left)?.text }
        expectEqual(texts, ["short", nil, nil])
    }

    // A character that would start a new line inside of one has a sign in its place, or the rest
    // would be cut off and somebody would approve what they never saw. One that turns the reading
    // direction round has one too.
    @Test(arguments: [
        "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}", "\u{200F}", "\u{202E}",
        "\u{2067}",
    ])
    func nothingBreaksALine(_ character: String) throws {
        let all = rows([FileShown(path: "a", diff: try diff("a\(character)b"))])
        let spot = try #require(all.spot(of: right(21)))
        let text = try #require(all.files[0].text(all[spot], .right))
        let drawn = DrawnText(text.text, isPlain: text.isPlain, in: all.geometry.text)
        #expect(drawn.rows.count == 1 && all.bottom(spot) - all.top(spot) == look.row)
        #expect(text.text.count == 3 && text.text != "a\(character)b")
        let line = try #require(drawn.rows.first?.line)
        expectEqual(CTLineGetGlyphCount(line), 3)
    }

    // Two lines that read the same say how they differ, and that's no part of the text.
    @Test func aLineSaysHowItEnds() throws {
        let texts = CodeLines(
            rows: rows([FileShown(path: "a", diff: try Self.endings("a\r\nb\n", "a\nb"))])
        ) { _, _ in nil }
        let file = texts.rows.files[0]
        let notes = file.rows.filter { $0.kind == .line }.map { row in
            file.text(row, row.new > 0 ? .right : .left)?.note
        }
        expectEqual(notes, ["  CRLF", "  LF", "  LF", "  No newline at end of file"])
        // It takes its room, so a line that just fits gets another row for it.
        let fits = CodeGeometry(size: 12, layout: .unified, width: 900).text.fits
        let long = String(repeating: "x", count: fits)
        let two = rows([FileShown(path: "a", diff: try Self.endings(long + "\n", long))])
        let (old, new) = (two.files[0].tops[2] - two.files[0].tops[1], two.files[0].height)
        #expect(old == 2 * look.row && new == look.header + 4 * look.row)
    }

    private static func endings(_ old: String, _ new: String) throws -> FileDiff {
        func text(_ text: String) -> FileText { FileText(Data(text.utf8)) }
        let (was, now) = (text(old), text(new))
        return try #require(
            FileDiff(
                old: was, new: now,
                changes: [LineChange(old: 1..<(was.count + 1), new: 1..<(now.count + 1))]))
    }

    // An empty file, and one that was only moved or got another mode.
    @Test func aFileWithoutChangesSaysSo() throws {
        let empty = try #require(FileDiff(old: [], new: [], changes: []))
        let same = try #require(FileDiff(old: ["a"], new: ["a"], changes: []))
        let all = rows([FileShown(path: "a", diff: empty), FileShown(path: "b", diff: same)])
        #expect(kinds(all) == [.header, .message] && kinds(all, 1) == [.header, .message, .gap])
        expectEqual(DiffNote.text(empty), "This file is empty.")
        expectEqual(DiffNote.text(same), "No lines changed.")
    }

    @Test func aCommentStandsUnderItsLine() throws {
        let cards = [
            CardPlace(id: "file", path: "a", under: nil),
            CardPlace(id: "new", path: "a", under: right(21)),
            CardPlace(id: "old", path: "a", under: LinePlace(path: "a", side: .left, line: 20)),
            // On a line that's left out, and on one that's gone.
            CardPlace(id: "hidden", path: "a", under: right(5)),
            CardPlace(id: "gone", path: "a", under: right(900)),
        ]
        let file = FileShown(path: "a", diff: try diff())
        for layout in [DiffLayout.unified, .sideBySide] {
            let all = rows([file], cards, layout)
            func above(_ id: String) throws -> CodeRow {
                let row = try #require(
                    all.files[0].rows.firstIndex {
                        $0.kind == .card && all.files[0].cards[Int($0.number)].id == id
                    })
                return all.files[0].rows[row - 1]
            }
            try expectEqual(above("file").kind, .header)
            try expectEqual(above("new").line(.right), 21)
            try expectEqual(above("old").line(.left), 20)
            #expect(try above("hidden").hidden.contains(5))
            expectEqual(all.files[0].rows.last?.kind, .card)
            expectEqual(kinds(all).count { $0 == .card }, cards.count)
        }
    }

    @Test func aHiddenLineIsInItsGapAndALostOneIsTheNearest() throws {
        let all = rows([FileShown(path: "a", diff: try diff())])
        let gap = try #require(all.spot(of: right(5)))
        expectEqual(all[gap].kind, .gap)
        // The old numbers after the change are one less than the new ones.
        let old = try #require(all.spot(of: LinePlace(path: "a", side: .left, line: 21)))
        expectEqual(all[old].line(.right), 22)
        expectEqual(all.spot(of: right(500))?.row, all.files[0].rows.count - 1)
        #expect(all.spot(of: right(1, "z")) == nil)
    }

    // A poll brings the same again, and then nothing's worked out.
    @Test func theSameAgainChangesNothing() throws {
        let geometry = CodeGeometry(size: 12, layout: .unified, width: 900)
        var all = CodeRows(geometry: geometry)
        let files = [FileShown(path: "a", diff: try diff()), FileShown(path: "b")]
        let first = all.show(files, cards: [], geometry: geometry)
        let again = all.show(files, cards: [], geometry: geometry)
        let turned = all.show(files.reversed(), cards: [], geometry: geometry)
        #expect(first && !again && turned)
        expectEqual(all.file("b"), 0)
    }

    // Only what has a new height moves.
    @Test func aMeasuredCommentPushesWhatsUnderIt() throws {
        var all = rows(
            [FileShown(path: "a", diff: try diff()), FileShown(path: "b")],
            [CardPlace(id: "new", path: "a", under: right(21))])
        let (above, second) = (try #require(all.spot(of: right(21))), all.tops[1])
        let was = all.top(above)
        all.set(cards: ["new": look.card + 50])
        #expect(all.top(above) == was && all.tops[1] == second + 50)
    }
}
