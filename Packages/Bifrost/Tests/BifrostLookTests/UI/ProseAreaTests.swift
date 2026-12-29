import AppKit
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostLook

// How it's drawn (docs/behaviour/review-window.md, "What's been written").
@Suite("the text of Markdown", .testTimeLimit)
@MainActor
struct ProseAreaTests {
    private static let wide =
        "Some words before it.\n\n|a|b|c|d|e|f|g|h|\n|-|-|-|-|-|-|-|-|\n"
        + "|a_long_name_here|b|c|d|e|f|g|another_long_name|"

    private func area(_ text: String, width: Double, most: Double? = nil) -> ProseArea {
        let area = ProseArea(label: nil, most: most)
        area.show(ProseMarkdown.unfolded(ProseMarkdown.blocks(text)))
        area.frame = NSRect(x: 0, y: 0, width: width, height: area.height(at: width))
        area.layoutSubtreeIfNeeded()
        return area
    }

    // The row gets the height it has once it's drawn, so nothing under it moves.
    @Test(arguments: [300.0, 560, 900])
    func theFirstHeightIsTheRightOne(_ width: Double) throws {
        for text in [ProseMarkdownTests.description, Self.wide, "One line.", ""] {
            let area = area(text, width: width)
            // Doubles, as #expect says that a CGFloat isn't the same.
            let height = Double(area.frame.height)
            let (layout, container) = (
                try #require(area.text.layoutManager), try #require(area.text.textContainer)
            )
            layout.ensureLayout(for: container)
            expectEqual(Double(layout.usedRect(for: container).height.rounded(.up)), height)
            expectEqual(area.height(at: width), height)
            expectEqual(Double(area.text.frame.height), height)
            expectEqual(Double(area.contentView.bounds.width), width)
        }
    }

    // It's one text, with every cell of a table in it.
    private final class Layouts: NSObject, NSLayoutManagerDelegate {
        var count = 0

        func layoutManager(
            _ manager: NSLayoutManager, didCompleteLayoutFor container: NSTextContainer?,
            atEnd isAtEnd: Bool
        ) {
            if isAtEnd { count += 1 }
        }
    }

    // A stack asks for the height in several widths, again and again while the page grows.
    @Test func eachWidthIsLaidOutOnce() throws {
        let area = area(
            String(repeating: "Some words that go on. ", count: 20), width: 560)
        let (own, narrow) = (area.height(at: 560), area.height(at: 200))
        #expect(narrow > own)
        area.layoutSubtreeIfNeeded()
        // It's in its own width again, whatever was asked last.
        expectEqual(area.text.frame.size, NSSize(width: 560, height: own))
        let layouts = Layouts()
        try #require(area.text.layoutManager).delegate = layouts
        for _ in 0..<5 {
            #expect(area.height(at: 200) == narrow && area.height(at: 560) == own)
            area.layoutSubtreeIfNeeded()
        }
        expectEqual(layouts.count, 0)
        // Other words have a height of their own.
        area.show(ProseMarkdown.blocks("Short."))
        #expect(area.height(at: 200) < narrow && layouts.count > 0)
    }

    @Test func allOfItCanBeSelected() {
        let text = area(ProseMarkdownTests.description, width: 560).text
        #expect(text.isSelectable && !text.isEditable)
        for words in ["Why\n", "pending for good", "\u{2611}\tUnit tests", "first\n", "The list"] {
            #expect(text.string.contains(words), "\(words)")
        }
        #expect(!text.string.contains("|") && !text.string.contains("**"))
    }

    @Test func aTableThatFitsDoesNotScroll() {
        let area = area(ProseMarkdownTests.description, width: 560)
        expectEqual(area.text.frame.width, 560)
    }

    // The table is as wide as it needs, and the words over it stay where you can see them.
    @Test func aWideTableScrollsSideways() throws {
        let area = area("\(String(repeating: "word ", count: 80))\n\n\(Self.wide)", width: 300)
        #expect(area.text.frame.width > 400)
        let layout = try #require(area.text.layoutManager)
        let glyphs = layout.glyphRange(
            forCharacterRange: NSRange(location: 0, length: 300), actualCharacterRange: nil)
        let container = try #require(area.text.textContainer)
        #expect(layout.boundingRect(forGlyphRange: glyphs, in: container).maxX <= 301)
    }

    // Out here, as the compiler warns about #require in a test that has a class of its own.
    private final class Page: NSView {
        var count = 0
        override func scrollWheel(with event: NSEvent) { count += 1 }
    }

    // The wheel goes to the page round it, unless the fingers go sideways over a wide table.
    @Test func scrollingDownIsForThePage() throws {
        func wheel(down: Int32, across: Int32) throws -> NSEvent {
            let event = try #require(
                CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
                    wheel2: across, wheel3: 0))
            return try #require(NSEvent(cgEvent: event))
        }
        for (text, own) in [(ProseMarkdownTests.description, false), (Self.wide, true)] {
            let page = Page(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
            let area = area(text, width: own ? 300 : 560)
            page.addSubview(area)
            area.scrollWheel(with: try wheel(down: -12, across: 0))
            area.scrollWheel(with: try wheel(down: -12, across: 3))
            expectEqual(page.count, 2)
            area.scrollWheel(with: try wheel(down: -1, across: -20))
            expectEqual(page.count, (own ? 2 : 3))
        }
    }

    // A link says where it goes, and nothing else can be clicked.
    @Test func aLinkOpensWhereItSays() throws {
        let area = area("[bank](https://example.com/x) and [other](file:///x)", width: 400)
        var opened: [URL] = []
        area.open = { opened.append($0) }
        let storage = try #require(area.text.textStorage)
        let link = try #require(storage.attribute(.link, at: 0, effectiveRange: nil) as? URL)
        expectEqual(
            storage.attribute(.toolTip, at: 0, effectiveRange: nil) as? String,
            "https://example.com/x")
        #expect(area.textView(area.text, clickedOnLink: link, at: 0) && opened == [link])
        var links = 0
        storage.enumerateAttribute(
            .link, in: NSRange(location: 0, length: storage.length)
        ) { value, _, _ in links += value == nil ? 0 : 1 }
        expectEqual(links, 1)
    }

    // AppKit stops the app when it draws a table inside of another block of its text.
    @Test func aTableInAQuoteOrAListIsDrawn() throws {
        for text in [
            "> |a|b|\n> |-|-|\n> |c|d|\n\nend", "> > |a|\n> > |-|\n> > |c|",
            "- a\n\n  |a|\n  |-|\n  |c|", "> ```\n> a\n> ```\n>\n> |a|\n> |-|", Self.wide,
        ] {
            let area = area(text, width: 300)
            let image = try #require(area.bitmapImageRepForCachingDisplay(in: area.bounds))
            area.cacheDisplay(in: area.bounds, to: image)
        }
    }

    @Test func aHebrewLineStartsAtTheRight() throws {
        let area = area("שלום `code` עולם\n\nabc", width: 400)
        let storage = try #require(area.text.textStorage)
        func direction(_ at: Int) -> NSWritingDirection? {
            (storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)?
                .baseWritingDirection
        }
        #expect(direction(0) == .rightToLeft && direction(storage.length - 1) == .leftToRight)
    }

    // What's sent shows letter for letter.
    @Test func anExactTextStaysAsItIs() {
        let area = ProseArea(label: "Shared", most: 100)
        let words = "**a** `b`\n| c |\n<b>"
        area.show(exactly: words, font: WritingLook.codeFont)
        expectEqual(area.text.string, words)
        #expect(area.height(at: 300) < 100)
        area.show(exactly: String(repeating: "a\n", count: 100), font: WritingLook.codeFont)
        expectEqual(area.height(at: 300), 100)
    }

    // The end of what you see fades until you're at the end of the text.
    @Test func aTextThatGoesOnFadesBelow() throws {
        let long = area(
            String(repeating: "A line.\n\n", count: 40), width: 300, most: WritingLook.mostText)
        let fade = try #require(long.subviews.first { $0 is MoreBelow })
        #expect(!fade.isHidden && fade.frame.maxY == long.contentView.frame.maxY)
        long.contentView.scroll(to: NSPoint(x: 0, y: long.text.frame.height))
        long.reflectScrolledClipView(long.contentView)
        #expect(fade.isHidden)
        let short = area("A line.", width: 300, most: WritingLook.mostText)
        expectEqual(short.subviews.first { $0 is MoreBelow }?.isHidden, true)
    }

    // The name of a language isn't a line of the code, but a suggestion says that it's one.
    @Test func aBlockOfCodeHasOnlyItsCode() {
        expectEqual(area("```ts\nlet a\n```", width: 300).text.string, "let a")
        let suggestion = area("```suggestion\nlet a\n```", width: 300).text.string
        expectEqual(suggestion, "suggestion\nlet a")
    }

    // What shows without a click. The slowest is a table at both limits, at about 0.17 seconds on
    // the Mac it was made on. Without the limits it took minutes.
    @Test(arguments: ProseMarkdownTests.hostile(8).indices)
    func aHostileTextIsLaidOutInTime(_ number: Int) {
        let text = ProseMarkdownTests.hostile(ProseMarkdown.maxStart)[number]
        #expect(threadTime { _ = area(text, width: 560) } < .seconds(3))
    }

    @Test(arguments: HostileHTML.texts(8).indices)
    func hostileHTMLIsLaidOutInTime(_ number: Int) {
        let text = HostileHTML.texts(ProseMarkdown.maxStart)[number]
        #expect(threadTime { _ = area(text, width: 560) } < .seconds(3))
    }

    // The preview of a link loads its page.
    @Test func aLinkHasNoPreview() throws {
        let words = area("[link](https://example.com) and words", width: 400).text
        #expect(words.isLink(at: NSPoint(x: 5, y: 8)))
        #expect(!words.isLink(at: NSPoint(x: 80, y: 8)))
    }

    // The longest text GitHub takes. Its start is what's drawn before somebody asks for the rest.
    @Test func theStartOfTheLongestTextIsQuick() throws {
        let row = "| one | two `x` | three |\n"
        let long = "|a|b|c|\n|-|-|-|\n" + String(repeating: row, count: 60_000 / row.count)
        let start = try #require(ProseMarkdown.start(long))
        let time = threadTime { _ = area(start, width: 560) }
        // About 45 ms on the Mac it was made on. The limit is wide, as a slow core takes longer.
        #expect(time < .seconds(1))
    }

    // MARK: - In a panel

    private func areas(_ text: String, scale: Int = 100) -> [ProseArea] {
        let view = NSHostingView(
            rootView: Prose(text, panel: CanvasMetrics(interfaceScale: scale)).frame(width: 340))
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        func all(_ view: NSView) -> [ProseArea] {
            view.subviews.flatMap { ($0 as? ProseArea).map { [$0] } ?? all($0) }
        }
        func top(_ area: ProseArea) -> Double { area.convert(area.bounds, to: view).minY }
        return all(view).sorted { top($0) < top($1) }
    }

    // Only the table and the code scroll sideways, and the words are as wide as the panel.
    @Test func whatsTooWideScrollsByItself() throws {
        let code = "let one = " + String(repeating: "word ", count: 40) + "end"
        let all = areas(
            "\(Self.wide)\n\nBetween them.\n\n```\n\(code)\n\nlast\n```\n\nAnd after.")
        expectEqual(
            all.map { $0.text.string.prefix(9) },
            ["Some word", "a\nb\nc\nd\ne", "Between t", "let one =", "And after"])
        expectEqual(all.map { $0.text.frame.width > 340 }, [false, true, false, true, false])
        #expect(all.allSatisfy { $0.frame.width == 340 })
        // Its three lines stay three, so it's no higher than they are.
        #expect(all[3].frame.height < 80)
        // There's room for the top line of the table, half of which is above it.
        expectEqual(all.map { $0.text.textContainerInset.height }, [0, 1, 0, 0, 0])
        let short = areas("```\nlet a\n```")
        expectEqual(short.map(\.text.frame.width), [340])
    }

    @Test func aPanelHasTheScaleOfTheInterface() throws {
        func size(_ scale: Int) throws -> Double {
            let text = try #require(areas("Some words.", scale: scale).first?.text.textStorage)
            return try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                .pointSize
        }
        #expect(try size(150) == size(100) * 1.5)
    }
}
