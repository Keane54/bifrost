import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostLook

// What somebody wrote, in blocks (docs/behaviour/review-window.md, "What's been written").
@Suite("Markdown", .testTimeLimit)
struct ProseMarkdownTests {
    // A made-up description, with what a real one has in it.
    static let description = """
        ## Why

        An attempt could stay **pending for good**, so every retry got a `409`.
        This settles it from [what the provider knows](https://example.com/refunds).

        ## What changed

        - The service asks first
          - only _once_ for each key
        - ~~Retries~~ are gone

        1. First
        2. Second

        ### Checked

        - [x] Unit tests
        - [ ] A refund on the test account

        > The provider keeps a refund for 90 days.

        | File | What it does |
        |---|:-:|
        | `refund-service.ts` | Looks up the attempt<br>first |
        | `types.ts` | |

        ```ts
        const found = await find(id);

        return found;
        ```

        ---

        <details>
        <summary>Pictures</summary>

        ![The list](https://example.com/a.png)

        </details>
        """

    // "<kind> <depth> <marker>: <text>"
    private func shown(_ text: String) -> [String] {
        ProseMarkdown.unfolded(ProseMarkdown.blocks(text)).map { block in
            let kind =
                switch block.kind {
                case .text: "text"
                case .heading(let level): "heading\(level)"
                case .code(let language): "code \(language ?? "-")"
                case .table: "table"
                case .rule: "rule"
                case .fold: "fold"
                case .raw: "raw"
                }
            let marker = block.marker.map { " \(block.depth)\($0)" } ?? ""
            return "\(kind)\(block.quotes.isEmpty ? "" : " quoted")\(marker): \(block.text)"
        }
    }

    @Test func aDescriptionInItsBlocks() {
        expectEqual(
            shown(Self.description),
            [
                "heading2: Why",
                "text: An attempt could stay pending for good, so every retry got a 409.\n"
                    + "This settles it from what the provider knows.",
                "heading2: What changed", "text 1\u{2022}: The service asks first",
                "text 2\u{2022}: only once for each key", "text 1\u{2022}: Retries are gone",
                "text 11.: First", "text 12.: Second", "heading3: Checked",
                "text 1\u{2611}: Unit tests", "text 1\u{2610}: A refund on the test account",
                "text quoted: The provider keeps a refund for 90 days.",
                "table: File\nWhat it does\nrefund-service.ts\nLooks up the attempt\nfirst\n"
                    + "types.ts\n",
                "code ts: const found = await find(id);\n\nreturn found;\n", "rule: ",
                "fold: Pictures", "text: The list",
            ])
        let styles = ProseMarkdown.blocks(Self.description).flatMap(\.pieces)
        expectEqual(styles.first { $0.text == "pending for good" }?.styles, [.bold])
        expectEqual(styles.first { $0.text == "once" }?.styles, [.italic])
        expectEqual(styles.first { $0.text == "Retries" }?.styles, [.struck])
        expectEqual(styles.first { $0.text == "409" }?.styles, [.code])
    }

    // Every word that was typed is drawn, in its order, whatever the text is.
    @Test(arguments: [
        description, "a **b", "`a", "```\nno end", "| a |\n|-|\n| b | lost? |", "> ", "[a](b",
        "<b>x</b> <script>y</script>", "<div>\n*a*\n</div>", "a\\*b &amp; &copy; c_d_e",
        "5. a\n9) b",
        "[^1] a\n\n[^1]: note", "# a\r\n\r\n- b\r\n- c", "**a**b*c*", "שלום `x` abc",
        "- - a\n1. 2. b",
        "* * *", "a\n===\n\n    b", "[a]: b", "\u{202E}abc", "- [ ]", "\\", "{}", "\u{FFFC}",
        "|a|\n|-|", "<!-- a", "[a](javascript:b)", "![a][b]\n\n[b]: file:///c",
    ])
    func noWordGoesMissing(_ text: String) {
        let blocks = ProseMarkdown.unfolded(ProseMarkdown.blocks(text))
        let drawn = blocks.map { "\($0.marker ?? "") \($0.text)" }.joined(separator: "\n")
        #expect(!drawn.allSatisfy(\.isWhitespace) || blocks.contains { $0.kind == .rule })
        func words(_ text: String) -> Set<String> {
            Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        // The names of things nobody sees: tags that go, languages, addresses and "&copy;".
        let unseen: Set = [
            "br", "details", "summary", "div", "ts", "https", "example", "com", "refunds", "a",
            "png", "amp", "copy", "x", "b", "file", "c", "_",
        ]
        let joined = drawn.filter { $0.isLetter || $0.isNumber }
        for word in words(text).subtracting(unseen) {
            #expect(joined.contains(word), "\(word) of \(text)")
        }
    }

    @Test func aListCountsForItself() {
        expectEqual(shown("1. a\n1. b\n1. c"), ["text 11.: a", "text 12.: b", "text 13.: c"])
    }

    @Test func nothingToSay() {
        #expect(ProseMarkdown.blocks("").isEmpty && ProseMarkdown.blocks(" \n ").isEmpty)
        #expect(ProseMarkdown.short([], lines: 3) == nil)
    }

    // What the parser would leave out shows as it was typed.
    @Test func whatWouldBeLostStaysAsItWas() {
        let table = "| a |\n|-|\n| b | gone |"
        expectEqual(shown(table), ["raw: \(table)"])
        expectEqual(shown(">"), ["raw: >"])
    }

    // Only http and https can be opened. Every other address can be read.
    @Test func onlyWebLinksOpen() {
        func links(_ text: String) -> [URL] {
            ProseMarkdown.blocks(text).flatMap(\.pieces).compactMap(\.link)
        }
        for address in [
            "javascript:alert(1)", "file:///etc/hosts", "docs/a.md", "bifrost://open", "#part",
            "https:", "data:text/html,x",
        ] {
            #expect(links("[words](\(address))").isEmpty, "\(address)")
            expectEqual(
                ProseMarkdown.blocks("[words](\(address))").first?.text, "words (\(address))")
        }
        expectEqual(links("[a](HTTPS://example.com/b)").count, 1)
        expectEqual(links("https://example.com").first?.absoluteString, "https://example.com")
        // A picture isn't loaded, and one without a description still says that it's there.
        let picture = ProseMarkdown.blocks("![](http://example.com/a.png)").first?.pieces.first
        #expect(picture?.text == "Picture" && picture?.link?.host() == "example.com")
    }

    // MARK: - The fold

    @Test func aFoldNeverCutsATableOrABlock() throws {
        let blocks = ProseMarkdown.blocks(Self.description)
        for lines in 1...40 {
            guard let short = ProseMarkdown.short(blocks, lines: lines) else { continue }
            expectEqual(short, Array(blocks.prefix(short.count)))
            if short.count > 1, case .heading = short.last?.kind {
                Issue.record("a heading with nothing under it at \(lines)")
            }
        }
        #expect(ProseMarkdown.short(blocks, lines: 100) == nil)
        let table = ProseMarkdown.blocks("|a|\n|-|\n" + String(repeating: "|b|\n", count: 9))
        #expect(ProseMarkdown.short(table, lines: 3) == nil)
        // One long paragraph is cut between two words.
        let long = ProseMarkdown.blocks(String(repeating: "word ", count: 500))
        let cut = try #require(ProseMarkdown.short(long, lines: 3)?.first?.text)
        #expect(cut.hasSuffix("word\u{2026}") && cut.count < 310)
    }

    @Test func theStartOfAVeryLongText() throws {
        #expect(ProseMarkdown.start(Self.description) == nil)
        let long = String(repeating: "Some words.\n\n", count: 5000)
        let start = try #require(ProseMarkdown.start(long))
        #expect(start.count <= ProseMarkdown.maxStart && start.hasSuffix("Some words."))
        #expect(long.hasPrefix(start))
        #expect(ProseMarkdown.start(String(repeating: "a", count: 60_000)) != nil)
    }

    // MARK: - What could take too long

    // A few letters can ask for a million cells. Such a table shows as it was typed, and the rest
    // of the text is drawn.
    @Test func aTableWithTooManyCellsShowsAsItWasTyped() {
        func table(_ columns: Int, _ rows: Int) -> String {
            String(repeating: "|a", count: columns) + "|\n"
                + String(repeating: "|-", count: columns) + "|"
                + String(repeating: "\n|b|", count: rows - 1)
        }
        func kinds(_ text: String) -> [ProseBlock.Kind] { ProseMarkdown.blocks(text).map(\.kind) }
        let most = ProseMarkdown.maxCells
        for (columns, rows) in [(1000, 1300), (ProseMarkdown.maxColumns + 1, 2), (4, most / 4 + 1)]
        {
            let large = table(columns, rows)
            let blocks = ProseMarkdown.blocks("**Before**\n\n\(large)\n\n> after")
            expectEqual(blocks.map(\.kind), [.text, .raw, .text])
            #expect(blocks[1].text == large && blocks[2].quotes.count == 1)
            expectEqual(blocks[0].pieces.first?.styles, [.bold])
        }
        let fits = table(4, most / 4)
        expectEqual(kinds(fits), [.table(Array(repeating: .left, count: 4))])
        // They count together, so many that fit alone don't fit either.
        let many = Array(repeating: table(20, 50), count: 20).joined(separator: "\n\n")
        expectEqual(kinds(many).count { $0 != .raw }, most / 1000)
        // They count from the first one to the next empty line, whatever stands between them.
        expectEqual(kinds("|a|\n|-|\n# x\n" + table(40, 2)), [.raw])
        expectEqual(kinds(Self.withEmptyLookingRow(8000)), [.raw])
        expectEqual(kinds(table(2, 2) + "\n \t\n" + table(2, 2)).count, 2)
        // In a quote, and without the bars at the sides.
        expectEqual(kinds("> " + table(40, 3).replacing("\n", with: "\n> ")), [.raw])
        expectEqual(kinds("a|b\n-|-\nc|d"), [.table([.left, .left])])
        expectEqual(kinds("a\n---\n\n" + String(repeating: "-", count: 200) + " b").count, 2)
    }

    // MARK: - The links and hints of strangers

    @Test func aLinkThatLooksLikeAnotherSaysWhereItGoes() {
        func shown(_ text: String) -> String { ProseMarkdown.blocks(text).first?.text ?? "" }
        func hasLink(_ text: String) -> Bool {
            ProseMarkdown.blocks(text).flatMap(\.pieces).contains { $0.link != nil }
        }
        // A name in front of the host.
        for address in [
            "https://github.com@other.example/", "https://github.com:x@other.example/",
        ] {
            #expect(!hasLink(address) && !hasLink("[words](\(address))"))
            expectEqual(shown("[words](\(address))"), "words (\(address))")
        }
        let other = "https://other.example/a"
        for words in [
            "https://github.com/login", "github.com", "www.github.com", "github.com/a",
            "see https://github.com now", "HTTPS://GitHub.com", "github.com\u{200B}",
            "git\u{200D}hub.com\u{2060}", "github.com\u{2192}", "mybank.nl", "mybank.example",
            "mybank.xn--p1ai",
        ] {
            expectEqual(shown("[\(words)](\(other))"), "\(words) (\(other))")
            #expect(hasLink("[\(words)](\(other))"))
        }
        for words in [
            "here", "README.md", "types.ts", "types.ts:42", "v1.2", "other.example/b", "e.g. this",
            "a/b.c", "package.json", "OTHER.example\u{200B}",
        ] {
            expectEqual(shown("[\(words)](\(other))"), words)
        }
        expectEqual(shown("[www.other.example](\(other))"), "www.other.example")
        expectEqual(shown(other), other)
        // However long the host is, its end is there.
        let name = String(repeating: "a", count: 60)
        let host = "github.com.\(name).\(name).example"
        let long = shown("[github.com](https://\(host)/\(String(repeating: "c", count: 200)))")
        expectEqual(long, "github.com (https://\(host)\u{2026})")
        expectEqual(
            shown("[github.com](\(other)/\(String(repeating: "c", count: 200)))").count, 134)
        // The same address isn't told again and again.
        expectEqual(shown("[a][x] [b][x]\n\n[x]: x:y"), "a (x:y) b")
    }

    @Test func aHintIsHiddenAndCodeIsNot() {
        func shown(_ text: String, hides: Bool = true) -> [String] {
            ProseMarkdown.blocks(text, hidesHints: hides).map(\.text)
        }
        expectEqual(
            shown("<!-- Say\nwhy -->\nFixes it <!-- a --> now\n\n<!-- end -->"),
            [
                "Fixes it  now"
            ])
        expectEqual(
            shown("```html\n<!-- a -->\n```\nand `<!-- b -->`"),
            [
                "<!-- a -->\n", "and <!-- b -->",
            ])
        #expect(shown("<!-- a -->").isEmpty)
        expectEqual(shown("<!-- a -->", hides: false), ["<!-- a -->"])
        expectEqual(shown("<!-- a"), ["<!-- a"])
    }

    // Somebody may try to make this slow. Each is read at the length GitHub takes at most, and
    // ProseAreaTests lays out as much of it as shows without a click.
    static let hostile = [
        "](", "[a](", "[", "`a``b", "<details ", "<b>", "***a* ", "> > - a\n", "&a", "|", "a][",
        ">",
        "- a\n", "```\n", "<!--", "- ", "|-|-|\n",
    ]

    static func table(columns: Int, length: Int) -> String {
        let head =
            String(repeating: "|a", count: columns) + "|\n"
            + String(repeating: "|-", count: columns)
            + "|\n"
        return head + String(repeating: "|b\n", count: max(1, (length - head.count) / 3))
    }

    // A line with only a no-break space is a row, so this is one table.
    static func withEmptyLookingRow(_ length: Int) -> String {
        table(columns: 30, length: length)
            .replacing("\n|b", with: "\n\u{A0}\n|b", maxReplacements: 1)
    }

    static func hostile(_ length: Int) -> [String] {
        hostile.map { String(repeating: $0, count: length / $0.count) } + [
            // The two that are at the limits, and ones far over them.
            table(columns: ProseMarkdown.maxColumns, length: 400),
            table(columns: 4, length: 2250),
            table(columns: 100, length: length), table(columns: length / 8, length: length),
            Array(repeating: table(columns: 30, length: 400), count: length / 400)
                .joined(separator: "\n"),
            // Two tables without an empty line in between, one with a line that only looks empty,
            // and lists in each other that have a number.
            "|a|\n|-|\n# x\n" + table(columns: length / 8, length: length),
            withEmptyLookingRow(length),
            String(repeating: "1. ", count: length / 6) + "a\n"
                + String(repeating: "*b* c\n", count: length / 12),
            // Every word is in all of the quotes, and every link has all of the address.
            String(repeating: ">", count: length / 2) + "a\n"
                + String(repeating: "*b* c\n", count: length / 12),
            "[a]: x:" + String(repeating: "y", count: length / 2) + "\n\n"
                + String(repeating: "[a] ", count: length / 8),
            "[a]: https://b.example/" + String(repeating: "y", count: length / 2) + "\n\n"
                + String(repeating: "[c.com][a] ", count: length / 22),
        ]
    }

    // By number, as the log has the arguments in it.
    @Test(arguments: hostile(8).indices)
    func aHostileTextIsReadInTime(_ number: Int) {
        let text = Self.hostile(60_000)[number]
        #expect(threadTime { _ = ProseMarkdown.blocks(text) } < .seconds(5))
    }
}
