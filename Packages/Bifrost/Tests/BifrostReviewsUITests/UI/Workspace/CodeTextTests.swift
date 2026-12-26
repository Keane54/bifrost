import AppKit
import BifrostReviews
import BifrostTestSupport
import Testing

@testable import BifrostReviewsUI

// Where a line is cut, and that what's drawn is what was counted.
@Suite("the text of the code", .testTimeLimit)
@MainActor
struct CodeTextTests {
    // Room for ten characters.
    private let code: CodeText

    init() {
        UITestApp.prepare()
        let look = CodeLook(size: 12, layout: .unified)
        code = CodeText(look: look, width: look.character * 10)
    }

    private func rows(_ text: String, isPlain: Bool = true) -> [String] {
        DrawnText(text, start: 0, isPlain: isPlain, in: code).rows.map(\.text)
    }

    @Test func aRowEndsAfterASpace() {
        // The rows after the first one start further in, so they have less room.
        expectEqual(rows("one two three four"), ["one two ", "three ", "four"])
        expectEqual(rows("0123456789"), ["0123456789"])
        // A space more hangs over the edge and doesn't make a row.
        expectEqual(rows("0123456789  "), ["0123456789  "])
        expectEqual(rows(""), [""])
    }

    @Test func aLongWordIsCutAnywhere() {
        expectEqual(rows("aaaaaaaaaabbbbb c"), ["aaaaaaaaaa", "bbbbb c"])
        // A cut in the indentation would leave a row with nothing in it.
        expectEqual(rows("    abcdefgh"), ["    abcdef", "gh"])
    }

    // A tab takes what's left to the next stop, on each row anew.
    @Test func tabsCount() {
        expectEqual(rows("\tabcdef"), ["\tabcdef"])
        expectEqual(rows("\tabcdefg"), ["\tabcdef", "g"])
        expectEqual(rows("a\tb\tcd e"), ["a\tb\tcd ", "e"])
    }

    // The rows are counted for plain text and measured for the rest. Drawn, none may be wider than
    // the room there is, spaces at its end aside, and nothing of the line may be missing.
    @Test(arguments: [
        "func value(for key: String, in store: Store) -> Value? { store[key] }",
        "\t\tif  (a == b)\t{ return names.first(where: { $0.isEmpty }) ?? \"none\" }",
        "// d\u{e9}j\u{e0} vu, \u{65E5}\u{672C}\u{8A9E} and \u{1F44D}\u{1F3FD} in a comment",
        "https://example.com/a/very/long/path/without/a/single/space/in/it.html",
    ]) func whatIsDrawnFits(_ text: String) {
        let isPlain = text.utf8.allSatisfy { $0 < 0x7F }
        let drawn = DrawnText(text, start: 0, isPlain: isPlain, in: code)
        expectEqual(drawn.rows.map(\.text).joined(), text)
        expectEqual(drawn.rows.count, code.cut(text, isPlain: isPlain).count)
        for row in drawn.rows {
            let wide = CTLineGetTypographicBounds(row.line, nil, nil, nil)
            let spaces = CTLineGetTrailingWhitespaceWidth(row.line)
            #expect(row.inset + wide - spaces <= code.width + 0.1, "\(row.text)")
        }
    }

    // Four more than the line itself, but never so many that a narrow side has no room for text.
    @Test func whereTheNextRowsStart() {
        let wide = CodeText(look: code.look, width: code.look.character * 80)
        expectEqual(wide.hang("let a = 1"), 4)
        expectEqual(wide.hang("        let a = 1"), 12)
        expectEqual(wide.hang("\tlet a = 1"), code.look.tab + 4)
        expectEqual(wide.hang(String(repeating: " ", count: 60) + "a"), code.look.mostHang)
        expectEqual(code.hang("        a"), 3)
        let drawn = DrawnText("one two three four", start: 0, isPlain: true, in: code)
        expectEqual(drawn.rows.map(\.inset), [0, 3, 3].map { $0 * code.look.character })
        // A click before the text of such a row is at its beginning.
        #expect(drawn.place(at: 0, row: 1) == 8 && drawn.x(of: 8, row: 1) == drawn.rows[1].inset)
    }

    @Test func aVeryLongLineGoesOnInPieces() {
        let long = String(repeating: "ab\u{1F44D}\u{1F3FD}", count: 3000)
        let pieces = CodeText.pieces(long)
        #expect(pieces.count == 5 && pieces.allSatisfy { $0.length <= CodeText.piece })
        // No piece starts in the middle of a character.
        let text = long as NSString
        expectEqual(pieces.map { text.substring(with: $0) }.joined(), long)
        #expect(
            pieces.allSatisfy {
                text.rangeOfComposedCharacterSequence(at: $0.location).location == $0.location
            })
        expectEqual(CodeText.pieces(""), [NSRange(location: 0, length: 0)])
    }

    // What shows as nothing has a sign that's as long, so every place in the line stays the same.
    @Test(arguments: [
        ("let a\u{200B}b", "let a\u{FFFD}b"), ("\u{FEFF}let a", "\u{FFFD}let a"),
        ("a\u{AD}b\u{2060}c\u{9B}", "a\u{FFFD}b\u{FFFD}c\u{FFFD}"),
        ("a\u{200D}b \"\u{200C}\"", "a\u{FFFD}b \"\u{FFFD}\""),
        ("a\u{E0061}\u{E007F}b", "a\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}b"),
        ("a\rb\u{202E}", "a\u{240D}b\u{21C4}"),
    ]) func whatShowsAsNothingHasASign(_ text: String, _ shown: String) {
        // Compared by scalar, as two texts can be equal by character and not look the same.
        #expect(CodeText.visible(text).unicodeScalars.elementsEqual(shown.unicodeScalars))
        expectEqual(CodeText.visible(text).utf16.count, text.utf16.count)
    }

    // The joiners of an emoji and of a script that needs them, and an emoji's own colour.
    @Test(arguments: [
        "\u{1F469}\u{200D}\u{1F4BB}", "\u{0645}\u{06CC}\u{200C}\u{062E}", "\u{2764}\u{FE0F}", "\ta",
    ]) func whatATextNeedsStays(_ text: String) {
        #expect(CodeText.visible(text).unicodeScalars.elementsEqual(text.unicodeScalars))
    }

    @Test func whereAPartOfALineIs() {
        let drawn = DrawnText("one two three four", start: 0, isPlain: true, in: code)
        let wide = code.look.character
        // "two three" is on both rows, and the second starts three further in.
        let first = drawn.stretches(4..<13, row: 0)
        let second = drawn.stretches(4..<13, row: 1)
        #expect(first.count == 1 && second.count == 1)
        #expect(abs((first.first?.lowerBound ?? 0) - 4 * wide) < 0.1)
        #expect(abs((second.first?.upperBound ?? 0) - 8 * wide) < 0.1)
        #expect(drawn.stretches(0..<3, row: 1).isEmpty)
    }
}
