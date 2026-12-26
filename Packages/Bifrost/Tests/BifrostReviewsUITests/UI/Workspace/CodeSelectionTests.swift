import AppKit
import BifrostReviews
import BifrostTestSupport
import Testing

@testable import BifrostReviewsUI

// Where the caret goes and what's selected, without a view. The keys are held against a plain text
// view of macOS with the same text, as that's what everybody's hands know.
@Suite("the caret of the code", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct CodeSelectionTests {
    init() { UITestApp.prepare() }

    private func lines(
        _ files: [FileShown], _ layout: DiffLayout = .unified, width: Double = 900
    ) -> CodeLines {
        let geometry = CodeGeometry(size: 12, layout: layout, width: width)
        var rows = CodeRows(geometry: geometry)
        _ = rows.show(files, cards: [], geometry: geometry)
        return CodeLines(rows: rows) { [rows] spot, side in
            rows.files[spot.file].text(rows[spot], side).map {
                DrawnText(
                    $0.text, note: $0.note, start: $0.start, isPlain: $0.isPlain, in: geometry.text)
            }
        }
    }

    private func added(_ texts: [String], _ path: String = "a") throws -> FileShown {
        let diff = try #require(
            FileDiff(
                old: [], new: texts,
                changes: [LineChange(old: 1..<1, new: 1..<(texts.count + 1))]))
        return FileShown(path: path, diff: diff)
    }

    // One, then two old lines that became three new ones, then four.
    private func edited(_ path: String = "a") throws -> FileShown {
        let diff = try #require(
            FileDiff(
                old: ["one", "old two", "old three", "four"],
                new: ["one", "new two", "new three", "new more", "four"],
                changes: [LineChange(old: 2..<4, new: 2..<5)]))
        return FileShown(path: path, diff: diff)
    }

    private func place(
        _ line: Int, _ at: Int = 0, _ side: DiffSide = .right, _ path: String = "a"
    ) -> CodePlace {
        CodePlace(path: path, side: side, line: line, at: at)
    }

    private func selected(_ from: CodePlace, _ to: CodePlace) -> CodeSelection {
        CodeSelection(CodeSelection.Mark(from, to))
    }

    // MARK: - Against a plain text view

    private struct Move {
        let name: String
        let key: Selector
        let step: CodeSelection.Step
        let way: Int
        var extends = false
    }

    private static let moves: [Move] = {
        typealias View = NSResponder
        return [
            Move(name: "left", key: #selector(View.moveLeft), step: .character, way: -1),
            Move(name: "right", key: #selector(View.moveRight), step: .character, way: 1),
            Move(name: "word left", key: #selector(View.moveWordLeft), step: .word, way: -1),
            Move(name: "word right", key: #selector(View.moveWordRight), step: .word, way: 1),
            Move(name: "start", key: #selector(View.moveToLeftEndOfLine), step: .rowEnd, way: -1),
            Move(name: "end", key: #selector(View.moveToRightEndOfLine), step: .rowEnd, way: 1),
            Move(name: "up", key: #selector(View.moveUp), step: .row, way: -1),
            Move(name: "down", key: #selector(View.moveDown), step: .row, way: 1),
            Move(
                name: "+left", key: #selector(View.moveLeftAndModifySelection), step: .character,
                way: -1, extends: true),
            Move(
                name: "+right", key: #selector(View.moveRightAndModifySelection), step: .character,
                way: 1, extends: true),
            Move(
                name: "+word left", key: #selector(View.moveWordLeftAndModifySelection),
                step: .word, way: -1, extends: true),
            Move(
                name: "+word right", key: #selector(View.moveWordRightAndModifySelection),
                step: .word, way: 1, extends: true),
            Move(
                name: "+start", key: #selector(View.moveToLeftEndOfLineAndModifySelection),
                step: .rowEnd, way: -1, extends: true),
            Move(
                name: "+end", key: #selector(View.moveToRightEndOfLineAndModifySelection),
                step: .rowEnd, way: 1, extends: true),
            Move(
                name: "+up", key: #selector(View.moveUpAndModifySelection), step: .row, way: -1,
                extends: true),
            Move(
                name: "+down", key: #selector(View.moveDownAndModifySelection), step: .row, way: 1,
                extends: true),
        ]
    }()

    // Thousands of keys from places all over a text, with lines that go on in a second row and
    // empty ones. Up and Down only come last in a run: a plain text view forgets the column it came
    // from in some cases, and this one mustn't (theColumnIsKept).
    @Test func theKeysDoWhatTheyDoInATextView() throws {
        var random = Seeded(state: 7)
        let words = ["let", "value", "retry", "count", "with", "a", "of", "payments", "x1", "is"]
        let texts = (0..<40).map { _ -> String in
            let count = Int.random(in: 0...30, using: &random)
            return count < 4
                ? ""
                : (0..<count).compactMap { _ in words.randomElement(using: &random) }
                    .joined(separator: " ")
        }
        let lines = lines([try added(texts)])
        let geometry = lines.rows.geometry
        let plain = NSTextView(
            frame: NSRect(x: 0, y: 0, width: geometry.text.width, height: 800))
        plain.textContainerInset = .zero
        plain.textContainer?.lineFragmentPadding = 0
        plain.textContainer?.widthTracksTextView = false
        plain.textContainer?.size = NSSize(width: geometry.text.width + 0.01, height: 1e7)
        plain.font = geometry.look.font
        plain.string = texts.joined(separator: "\n")
        // A long line goes on a bit further in, and Up and Down go by where that is.
        let further = NSMutableParagraphStyle()
        further.headIndent = Double(geometry.text.hang("")) * geometry.look.character
        plain.textStorage?.addAttribute(
            .paragraphStyle, value: further,
            range: NSRange(location: 0, length: plain.string.utf16.count))
        let starts = texts.reduce(into: [0]) { $0.append(($0.last ?? 0) + $1.utf16.count + 1) }
        // Where one row ends and the next one starts, a place has two sides that a test can't set.
        let seams = Set(
            texts.indices.flatMap { line in
                geometry.text.cut(texts[line], isPlain: true).dropFirst().map { starts[line] + $0 }
            })
        func offset(_ place: CodePlace) -> Int { starts[place.line - 1] + place.at }
        func run(_ moves: [Move], from start: Int) {
            guard !seams.contains(start), let line = starts.lastIndex(where: { $0 <= start }) else {
                return
            }
            plain.setSelectedRange(NSRange(location: start, length: 0))
            var mine = CodeSelection(.init(place(line + 1, start - starts[line])))
            for (count, move) in moves.enumerated() {
                plain.doCommand(by: move.key)
                _ = mine.move(move.step, move.way, extends: move.extends, in: lines)
                guard let mark = mine.mark else { return }
                let ends = [offset(mark.fixed), offset(mark.moving)].sorted()
                let range = NSRange(location: ends[0], length: ends[1] - ends[0])
                let names = moves[...count].map(\.name).joined(separator: ", ")
                expectEqual(range, plain.selectedRange(), "\(names) from \(start) in line \(line)")
                if range != plain.selectedRange() || seams.contains(offset(mark.moving)) { return }
            }
        }
        let (across, vertical) = (Self.moves[..<6], Self.moves[6..<8])
        let extending = Self.moves[8...]
        for _ in 0..<150 {
            let start = Int.random(in: 0..<(starts.last ?? 1), using: &random)
            let some = (0..<8).compactMap { _ in across.randomElement(using: &random) }
            run(some + [vertical.randomElement(using: &random)].compactMap { $0 }, from: start)
            for move in extending { run([move], from: start) }
            // One way and back, or further, by characters, words and ends.
            for first in extending where first.step != .row {
                for second in extending where second.step != .row && first.step != .rowEnd {
                    run([first, second], from: start)
                }
                run([first, first, first], from: start)
                for second in across.prefix(4) { run([first, second], from: start) }
            }
        }
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state &* 2_685_821_657_736_338_717
        }
    }

    // Down through a short line and on is in the same column again, with and without Shift.
    @Test(arguments: [false, true])
    func theColumnIsKept(_ extends: Bool) throws {
        let long = String(repeating: "x", count: 30)
        let lines = lines([try added([long, "ab", "", long])])
        var selection = CodeSelection(.init(place(1, 20)))
        for (line, at) in [(2, 2), (3, 0), (4, 20)] {
            let hasMoved = selection.move(.row, 1, extends: extends, in: lines)
            #expect(hasMoved)
            expectEqual(selection.caret, place(line, at))
        }
        for _ in 0..<3 { _ = selection.move(.row, -1, extends: extends, in: lines) }
        #expect(selection.caret == place(1, 20) && selection.isEmpty)
    }

    // A letter made of several characters is one step, and nothing lands in the middle of it.
    @Test func aStepIsAWholeCharacter() throws {
        let lines = lines([try added(["a👨‍👩‍👧‍👦e\u{301}b"])])
        var selection = CodeSelection(.init(place(1)))
        var places: [Int] = []
        for _ in 0..<4 {
            _ = selection.move(.character, 1, extends: false, in: lines)
            places.append(selection.caret?.at ?? -1)
        }
        expectEqual(places, [1, 12, 14, 15])
    }

    // A line of several pieces is one line, up, down and across.
    @Test func aVeryLongLineIsOneLine() throws {
        let lines = lines([try added(["short", String(repeating: "x", count: 9000), "last"])])
        var selection = CodeSelection(.init(place(2, 3999)))
        for at in [4000, 4001] {
            _ = selection.move(.character, 1, extends: false, in: lines)
            #expect(selection.caret == place(2, at) && lines.spot(of: place(2, at))?.row == 3)
        }
        _ = selection.move(.line, 1, extends: false, in: lines)
        expectEqual(selection.caret, place(2, 9000))
        _ = selection.move(.row, 1, extends: false, in: lines)
        expectEqual(selection.caret, place(3, 4))
        selection.put(.init(place(1), place(3, 4)))
        expectEqual(selection.text(lines)?.count, 9011)
    }

    // MARK: - Over what isn't text

    // Gaps, folded files and headers have no text, so the caret passes over them.
    @Test func theCaretPassesOverWhatHasNoText() throws {
        let long = try #require(
            FileDiff(
                old: (1...60).map { "\($0)" }, new: (1...60).map { $0 == 30 ? "x" : "\($0)" },
                changes: [LineChange(old: 30..<31, new: 30..<31)]))
        let folded = FileShown(path: "b", folded: true, diff: long)
        let lines = lines([
            FileShown(path: "a", opened: [1..<3], diff: long), folded, try added(["last"], "c"),
        ])
        var selection = CodeSelection(.init(place(2)))
        _ = selection.move(.row, 1, extends: false, in: lines)
        expectEqual(selection.caret, place(27))
        selection.put(.init(place(33)))
        _ = selection.move(.character, 1, extends: false, in: lines)
        _ = selection.move(.character, 1, extends: false, in: lines)
        _ = selection.move(.character, 1, extends: false, in: lines)
        expectEqual(selection.caret, place(1, 0, .right, "c"))
        _ = selection.move(.character, -1, extends: false, in: lines)
        expectEqual(selection.caret, place(33, 2))
        // From a file that was folded with the caret in it, the next key goes on from there.
        selection.put(.init(place(30, 0, .right, "b")))
        _ = selection.move(.row, 1, extends: false, in: lines)
        expectEqual(selection.caret, place(1, 0, .right, "c"))
    }

    // MARK: - What's selected

    // Old and new lines between each other were never one text, so it's one version or the other.
    @Test func aSelectionIsOfOneVersion() throws {
        let unified = lines([try edited()])
        expectEqual(
            selected(place(1), place(5, 4)).text(unified),
            "one\nnew two\nnew three\nnew more\nfour")
        expectEqual(
            selected(place(2, 0, .left), place(5, 4)).text(unified), "old two\nold three\nfour")
        // It goes back to the last line of its own version.
        expectEqual(selected(place(2, 4, .left), place(3, 2)).text(unified), "two\nold three")
        expectEqual(selected(place(3, 9), place(3, 0, .left)).text(unified), "new two\nnew three")
        let split = lines([try edited()], .sideBySide)
        expectEqual(
            selected(place(1, 1, .left), place(4, 4, .left)).text(split),
            "ne\nold two\nold three\nfour")
        expectEqual(selected(place(2), place(4, 3)).text(split), "new two\nnew three\nnew")
        #expect(selected(place(2), place(2)).text(split) == nil)
    }

    // The character that has a sign in its place is copied as it is.
    @Test func whatsCopiedIsWhatsInTheFile() throws {
        let lines = lines([try added(["a\rb\u{2028}c", "\tend"])])
        expectEqual(selected(place(1), place(2, 4)).text(lines), "a\rb\u{2028}c\n\tend")
    }

    // Copy goes over a file that isn't here yet, and says so where its lines would be.
    @Test func aFileThatStillLoadsIsNamedInTheCopy() throws {
        let lines = lines([
            try added(["one"]), FileShown(path: "b"), try added(["two"], "c"),
        ])
        let all = selected(place(1), place(1, 3, .right, "c"))
        expectEqual(all.text(lines), "one\nb: not loaded\ntwo")
        expectEqual(all.places(lines).map(\.path), ["a", "c"])
    }

    // The window makes a comment of these.
    @Test func aSelectionIsOnePlaceForEachFile() throws {
        let unified = lines([try edited(), try edited("b")])
        expectEqual(
            selected(place(3, 2), place(3, 1, .right, "b")).places(unified),
            [
                FindingPlace(path: "a", line: 5, side: .right, startLine: 3),
                FindingPlace(path: "b", line: 3, side: .right, startLine: 1),
            ])
        expectEqual(
            selected(place(2, 0, .left), place(3, 1, .left)).places(unified),
            [
                FindingPlace(path: "a", line: 3, side: .left, startLine: 2)
            ])
        // It ends before the first letter of the last line, so that one isn't in it.
        expectEqual(
            selected(place(2), place(3)).places(unified),
            [
                FindingPlace(path: "a", line: 2, side: .right)
            ])
        // Unchanged lines go by their new number, whichever side they're selected on.
        let split = lines([try edited()], .sideBySide)
        expectEqual(
            selected(place(4, 0, .left), place(4, 2, .left)).places(split),
            [
                FindingPlace(path: "a", line: 5, side: .right)
            ])
        #expect(selected(place(2), place(2)).places(split).isEmpty)
    }

    // "Changed since viewed" gives a file another old side, and its lines can be shorter. The caret
    // was further along in one of them.
    @Test func aLineThatGotShorterHasThePlaceAtItsEnd() throws {
        let (before, after) = (place(1, 9), place(1, 3))
        let lines = lines([try added(["one", "two"])])
        for (step, way, to) in [
            (CodeSelection.Step.character, -1, place(1, 2)), (.word, -1, place(1)),
            (.character, 1, place(2)), (.rowEnd, 1, after),
        ] {
            var selection = CodeSelection(.init(before))
            selection.fit(lines)
            expectEqual(selection.caret, after)
            _ = selection.move(step, way, extends: false, in: lines)
            expectEqual(selection.caret, to)
        }
        var selection = selected(before, place(2, 8))
        selection.fit(lines)
        expectEqual(selection.text(lines), "\ntwo")
        // One that's still loading may have the place yet.
        selection = selected(before, before)
        selection.fit(self.lines([FileShown(path: "a")]))
        expectEqual(selection.caret, before)
    }

    // U and back again leaves the same text selected, and the caret where it was.
    @Test func aSelectionSurvivesTheOtherLayout() throws {
        let (unified, split) = (lines([try edited()]), lines([try edited()], .sideBySide))
        for (from, to) in [
            (place(2, 4, .left), place(3, 3, .left)), (place(3, 2), place(2, 1)),
            (place(1, 1), place(4, 2)), (place(4, 1), place(4, 1)),
        ] {
            let before = selected(from, to)
            var other = before.carried(unified)
            other.settle(split)
            expectEqual(other.text(split), before.text(unified))
            var back = other.carried(split)
            back.settle(unified)
            #expect(back.text(unified) == before.text(unified) && back.caret == to)
        }
        // The old side of an unchanged line is the same line in unified.
        var caret = selected(place(4, 2, .left), place(4, 2, .left)).carried(split)
        caret.settle(unified)
        expectEqual(caret.caret, place(5, 2))
    }
}
