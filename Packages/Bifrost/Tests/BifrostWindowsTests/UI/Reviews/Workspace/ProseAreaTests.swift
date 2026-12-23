import AppKit
import BifrostTestSupport
import Testing

@testable import BifrostWindows

// How it's drawn (docs/behaviour/review-window.md, "What's been written").
@Suite("the text of Markdown", .testTimeLimit)
@MainActor
struct ProseAreaTests {
    private static let wide =
        "Some words before it.\n\n|a|b|c|d|e|f|g|h|\n|-|-|-|-|-|-|-|-|\n"
        + "|a_long_name_here|b|c|d|e|f|g|another_long_name|"

    private func area(_ text: String, width: Double, most: Double? = nil) -> ProseArea {
        let area = ProseArea(label: nil, most: most)
        area.show(ProseMarkdown.blocks(text))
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
            #expect(Double(layout.usedRect(for: container).height.rounded(.up)) == height)
            #expect(area.height(at: width) == height)
            #expect(Double(area.text.frame.height) == height)
            #expect(Double(area.contentView.bounds.width) == width)
        }
    }

    // It's one text, with every cell of a table in it.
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
        #expect(area.text.frame.width == 560)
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
            #expect(page.count == 2)
            area.scrollWheel(with: try wheel(down: -1, across: -20))
            #expect(page.count == (own ? 2 : 3))
        }
    }

    // A link says where it goes, and nothing else can be clicked.
    @Test func aLinkOpensWhereItSays() throws {
        let area = area("[bank](https://example.com/x) and [other](file:///x)", width: 400)
        var opened: [URL] = []
        area.open = { opened.append($0) }
        let storage = try #require(area.text.textStorage)
        let link = try #require(storage.attribute(.link, at: 0, effectiveRange: nil) as? URL)
        #expect(
            storage.attribute(.toolTip, at: 0, effectiveRange: nil) as? String
                == "https://example.com/x")
        #expect(area.textView(area.text, clickedOnLink: link, at: 0) && opened == [link])
        var links = 0
        storage.enumerateAttribute(
            .link, in: NSRange(location: 0, length: storage.length)
        ) { value, _, _ in links += value == nil ? 0 : 1 }
        #expect(links == 1)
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
        #expect(area.text.string == words)
        #expect(area.height(at: 300) < 100)
        area.show(exactly: String(repeating: "a\n", count: 100), font: WritingLook.codeFont)
        #expect(area.height(at: 300) == 100)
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
        #expect(short.subviews.first { $0 is MoreBelow }?.isHidden == true)
    }

    // The name of a language isn't a line of the code, but a suggestion says that it's one.
    @Test func aBlockOfCodeHasOnlyItsCode() {
        #expect(area("```ts\nlet a\n```", width: 300).text.string == "let a")
        let suggestion = area("```suggestion\nlet a\n```", width: 300).text.string
        #expect(suggestion == "suggestion\nlet a")
    }

    // What shows without a click. The slowest is a table at both limits, at about 0.17 seconds on
    // the Mac it was made on. Without the limits it took minutes.
    @Test(arguments: ProseMarkdownTests.hostile(8).indices)
    func aHostileTextIsLaidOutInTime(_ number: Int) {
        let text = ProseMarkdownTests.hostile(ProseMarkdown.maxStart)[number]
        #expect(ContinuousClock().measure { _ = area(text, width: 560) } < .seconds(3))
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
        let time = ContinuousClock().measure { _ = area(start, width: 560) }
        // About 45 ms on the Mac it was made on. The limit is wide, as a test Mac can be busy.
        #expect(time < .seconds(1))
    }
}
