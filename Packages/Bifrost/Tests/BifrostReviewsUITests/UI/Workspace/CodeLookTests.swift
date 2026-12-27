import AppKit
import BifrostReviews
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostReviewsUI

// The colours of the code: whether they can be read, and that they change nothing but the colour
// when they come (docs/behaviour/review-code.md, "Colours").
@Suite("the colours of the code", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct CodeLookTests {
    private let view = CodeView()
    private let window: NSWindow
    private let id = UUID()

    init() {
        UITestApp.prepare()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.code.pasteboard = NSPasteboard(name: .init("bifrost-look-\(UUID().uuidString)"))
    }

    // MARK: - Contrast

    private struct Colour {
        var red, green, blue: Double

        // Over what's behind it.
        func under(_ colour: NSColor) -> Colour {
            guard let top = colour.usingColorSpace(.sRGB) else { return self }
            let alpha = Double(top.alphaComponent)
            func mix(_ below: Double, _ above: CGFloat) -> Double {
                below * (1 - alpha) + Double(above) * alpha
            }
            return Colour(
                red: mix(red, top.redComponent), green: mix(green, top.greenComponent),
                blue: mix(blue, top.blueComponent))
        }

        // WCAG's own arithmetic.
        private var luminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func contrast(_ other: Colour) -> Double {
            let (one, two) = (luminance + 0.05, other.luminance + 0.05)
            return max(one, two) / min(one, two)
        }
    }

    // On the plain background, the red and the green lines, the caret's line and the words that
    // differ, and over find's marks and a selection.
    @Test(arguments: [NSAppearance.Name.darkAqua, .aqua])
    func everythingCanBeRead(_ name: NSAppearance.Name) throws {
        try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            let plain = Colour(red: 0, green: 0, blue: 0).under(CodeLook.background)
            var behind = ["nothing": plain]
            // Where the comments are lighter.
            var strong: [String: Colour] = [:]
            for (what, tint, word) in [
                ("added", CodeLook.added, CodeLook.addedWord),
                ("removed", CodeLook.removed, CodeLook.removedWord),
            ] {
                behind[what] = plain.under(tint)
                behind["\(what) caret"] = plain.under(tint).under(CodeLook.current)
                strong["\(what) word"] = plain.under(tint).under(word)
                strong["\(what) caret word"] =
                    plain.under(tint).under(CodeLook.current).under(word)
                strong["\(what) picked"] = plain.under(tint).under(CodeLook.picked)
                strong["\(what) picked word"] =
                    plain.under(tint).under(CodeLook.picked).under(word)
                for own in [plain.under(tint), plain.under(tint).under(CodeLook.current)] {
                    let below = own.under(
                        what == "added" ? CodeLook.addedNumber : CodeLook.removedNumber)
                    #expect(below.under(CodeLook.changedNumber).contrast(below) >= 4.5)
                }
            }
            behind["caret"] = plain.under(CodeLook.current)
            strong["picked"] = plain.under(CodeLook.picked)
            let code: [CodeKind] = [.string, .number, .keyword, .type, .function]
            let all =
                behind.map { ($0, $1, CodeLook.comment) }
                + strong.map { ($0, $1, CodeLook.lightComment) }
            for (what, below, comment) in all {
                // The words that differ in a line you're writing about are in the one colour that
                // can be read on every mark.
                let colours =
                    what.hasSuffix("picked word")
                    ? [CodeLook.marked] : code.map(CodeLook.colour) + [CodeLook.text, comment]
                for colour in colours {
                    let contrast = below.under(colour).contrast(below)
                    #expect(contrast >= 4.5, "\(colour) on \(what)")
                }
                for mark in [
                    CodeLook.found, CodeLook.foundNow, CodeLook.selected, CodeLook.selectedAside,
                ] {
                    let below = below.under(mark)
                    let contrast = below.under(CodeLook.marked).contrast(below)
                    #expect(contrast >= 4.5, "\(mark) on \(what)")
                }
            }
            for own in [plain, plain.under(CodeLook.current)] {
                for mark in [LineMark.comment, .agent] {
                    let below = own.under(CodeLook.behindNumber(mark))
                    #expect(below.under(CodeLook.number(mark)).contrast(below) >= 4.5)
                }
            }
            for below in [plain, plain.under(CodeLook.current)] {
                #expect(below.under(CodeLook.number).contrast(below) >= 4.5)
            }
        }
    }

    // MARK: - When they come

    private func show(_ file: FileShown, size: Double = 12, layout: DiffLayout = .unified) {
        view.show(
            DiffShown(
                layout: layout, comparison: id, files: [file], header: { AnyView(Text($0)) },
                card: { AnyView(Text($0)) }),
            jump: nil, size: size, tell: { _ in })
        window.layoutIfNeeded()
    }

    // The colours of a line that aren't the text's own, by what they're on.
    private func colours(_ line: Int, _ side: DiffSide = .right) -> [String: NSColor] {
        let place = CodePlace(path: "a.swift", side: side, line: line)
        guard let text = view.codeLines.drawing(place)?.text else { return [:] }
        var colours: [String: NSColor] = [:]
        for row in text.rows {
            for run in CTLineGetGlyphRuns(row.line) as? [CTRun] ?? [] {
                let range = CTRunGetStringRange(run)
                let all = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any]
                guard let colour = all?[.foregroundColor] as? NSColor, colour != CodeLook.text
                else { continue }
                let own = NSRange(location: range.location, length: range.length)
                colours[(row.text as NSString).substring(with: own)] = colour
            }
        }
        return colours
    }

    // Two changed lines at the top and a gap under them.
    private func file(_ old: String, _ new: String) throws -> FileShown {
        let same = (3...60).map { "let line\($0) = \($0)" }
        let diff = try #require(
            FileDiff(
                old: [old, "}"] + same, new: [new, "}"] + same,
                changes: [LineChange(old: 1..<2, new: 1..<2)]))
        return FileShown(path: "a.swift", oldPath: "a.py", diff: diff)
    }

    // The text is there first. Then only its colour is another one: the caret, what's selected and
    // every row are where they were, and what's copied is the file's own text.
    @Test func theyComeLaterAndMoveNothing() async throws {
        let line = "\tlet é = \"a\u{202E}b\" // why"
        show(try file("x = 1 # why", line))
        #expect(colours(1).isEmpty)
        view.selection.put(
            .init(
                CodePlace(path: "a.swift", side: .right, line: 1, at: 2),
                CodePlace(path: "a.swift", side: .right, line: 1, at: 20)))
        view.refresh()
        let (selection, tops) = (view.selection.mark, view.rows.files[0].tops)
        func places() -> [NSRect?] {
            (0...line.utf16.count).map {
                view.codeLines.rect(CodePlace(path: "a.swift", side: .right, line: 1, at: $0))
            }
        }
        let before = places()
        await waitUntil { !colours(1).isEmpty && !colours(1, .left).isEmpty }
        expectEqual(colours(1)["let"], CodeLook.keyword)
        expectEqual(colours(1)["// why"], CodeLook.comment)
        #expect(colours(1).keys.contains { $0.contains("\u{21C4}") })
        #expect(places() == before && view.rows.files[0].tops == tops)
        expectEqual(view.selection.mark, selection)
        view.code.copy(nil)
        let copied = view.code.pasteboard.string(forType: .string)
        expectEqual(copied, (line as NSString).substring(with: NSRange(location: 2, length: 18)))
        // The old side goes by the name it had, and there that's a comment.
        expectEqual(colours(1, .left)["# why"], CodeLook.comment)
    }

    // They're found once, so lines that are opened later and another size have them at once.
    @Test func theyStayWithTheLines() async throws {
        var shown = try file("let a = 1", "let a = 2")
        show(shown)
        await waitUntil { !colours(1).isEmpty }
        shown.opened = [1..<61]
        show(shown)
        #expect(colours(40)["let"] == CodeLook.keyword && colours(40)["40"] == CodeLook.digits)
        show(shown, size: 14)
        expectEqual(colours(40)["let"], CodeLook.keyword)
        // Another text has none of the old ones.
        show(try file("let a = 1", "import a"))
        #expect(colours(1).isEmpty)
        await waitUntil { colours(1)["import"] == CodeLook.keyword }
    }

    // A piece of a long line has the colours of its own part of it.
    @Test func aPieceHasItsPart() throws {
        let code = CodeText(look: CodeLook(size: 12, layout: .unified), width: 700)
        let line = String(repeating: " ", count: 96) + "\"abcd\" 12 x"
        let colours = CodeColours(Data(line.utf8), path: "a.swift").line(1)
        let drawn = DrawnText(
            String(line.dropFirst(98)), start: 98, isPlain: true, colours: colours, in: code)
        let runs = try #require(
            drawn.rows.first.flatMap { CTLineGetGlyphRuns($0.line) as? [CTRun] })
        // bcd", the space, 12, and what's after it.
        expectEqual(runs.map { CTRunGetStringRange($0).length }, [4, 1, 2, 2])
    }
}
