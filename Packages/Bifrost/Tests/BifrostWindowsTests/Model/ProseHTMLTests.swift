import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// HTML in what somebody wrote (docs/behaviour/review-window.md, "What's been written"). A stranger
// can have written it, so most of this is about what must never come of it.
@Suite("HTML in Markdown", .testTimeLimit)
struct ProseHTMLTests {
    // "text", "code", "bullet" and so on, with what's in a fold under it, moved in.
    private func shown(
        _ text: String, hides: Bool = true, isStart: Bool = false
    ) -> [String] {
        lines(ProseMarkdown.blocks(text, hidesHints: hides, isStart: isStart), in: "")
    }

    private func lines(_ blocks: [ProseBlock], in space: String) -> [String] {
        blocks.flatMap { block -> [String] in
            let kind =
                switch block.kind {
                case .text: ""
                case .heading(let level): "h\(level) "
                case .code: "code "
                case .table: "table "
                case .rule: "rule "
                case .fold: "fold "
                case .raw: "raw "
                }
            let words =
                block.rows.isEmpty
                ? block.text
                : block.rows.map { $0.map { $0.map(\.text).joined() }.joined(separator: "|") }
                    .joined(separator: "/")
            let marker = block.marker.map { "\(block.depth)\($0) " } ?? ""
            let quote = String(repeating: ">", count: block.quotes.count)
            return ["\(space)\(quote)\(kind)\(marker)\(words)"]
                + lines(block.inside, in: space + "  ")
        }
    }

    private func pieces(_ text: String) -> [ProseBlock.Piece] {
        ProseMarkdown.unfolded(ProseMarkdown.blocks(text, hidesHints: true))
            .flatMap { $0.pieces + $0.rows.flatMap { $0.flatMap { $0 } } }
    }

    private func style(_ words: String, in text: String) -> Set<ProseBlock.Style>? {
        pieces(text).first { $0.text.contains(words) }?.styles
    }

    // MARK: - What's drawn

    // What a review bot writes.
    @Test func aBotsCommentIsDrawn() {
        let text = """
            **No open issues** \u{1F389}

            <strong>1 file not reviewed</strong>
            <ul>
            <li><strong><code>pnpm-lock.yaml</code></strong>: Generated file</li>
            </ul>

            <details>
            <summary><strong>What changed in this PR</strong></summary>

            Updates *packages* to patched versions.

            - One
              - Two

            </details>

            The end.
            """
        expectEqual(
            shown(text),
            [
                "No open issues \u{1F389}", "1 file not reviewed",
                "1\u{2022} pnpm-lock.yaml: Generated file", "fold What changed in this PR",
                "  Updates packages to patched versions.", "  1\u{2022} One", "  2\u{2022} Two",
                "The end.",
            ])
        expectEqual(style("1 file", in: text), [.bold])
        expectEqual(style("pnpm-lock", in: text), [.bold, .code])
        expectEqual(style("packages", in: text), [.italic])
    }

    // What a bot that raises versions writes: HTML from the first to the last letter.
    @Test func aPageOfHTMLIsDrawn() {
        let text = """
            <details>
            <summary>Release notes</summary>
            <p><em>Sourced from <a href="https://github.com/a/b/releases">b's releases</a>.</em></p>
            <blockquote>
            <h2>v26.0.3</h2>
            <h3>Bug Fixes</h3>
            <ul>
            <li>Needs Node &gt;= 26 (<a href="https://github.com/a/b/issues/1">#1</a>)</li>
            <li>Two
            lines</li>
            </ul>
            </blockquote>
            </details>
            <br />
            """
        expectEqual(
            shown(text),
            [
                "fold Release notes", "  Sourced from b's releases.", "  >h2 v26.0.3",
                "  >h3 Bug Fixes", "  >1\u{2022} Needs Node >= 26 (#1)", "  >1\u{2022} Two lines",
            ])
        expectEqual(pieces(text).first { $0.text == "#1" }?.link?.path(), "/a/b/issues/1")
        expectEqual(style("Sourced", in: text), [.italic])
    }

    @Test(arguments: HTMLCases.drawn)
    func aTagDoesWhatItSays(_ text: String, _ blocks: [String]) {
        expectEqual(shown(text), blocks)
    }

    @Test func aTableIsATable() {
        let text = """
            <table>
            <thead><tr><th>Name</th><th>Is</th></tr></thead>
            <tbody>
            <tr><td><code>a</code></td><td>one<br>two</td></tr>
            <tr><td>b</td></tr>
            <tr><td><ul><li>c</li><li>d</li></ul></td><td>

            ```js
            x < y
            ```

            </td></tr>
            </tbody>
            </table>
            """
        expectEqual(
            shown(text),
            [
                "table Name|Is/a|one\ntwo/b|/\u{2022} c\n\u{2022} d|x < y"
            ])
        expectEqual(style("x < y", in: text), [.code])
        expectEqual(ProseMarkdown.blocks(text).first?.hasHeading, true)
        expectEqual(ProseMarkdown.blocks("<table><tr><td>a</td></tr></table>")[0].hasHeading, false)
        // In a table of Markdown there's no room for a block.
        expectEqual(
            shown("|a|b|\n|-|-|\n|<ul><li>1</li><li>2</li></ul>|<b>x</b><br>y|"),
            [
                "table a|b/\u{2022} 1\n\u{2022} 2|x\ny"
            ])
        // A fold in a cell, a table in a table, and words that aren't in any cell.
        expectEqual(
            shown("<table><tr><td><details><summary>a</summary>b</details></td></tr></table>"),
            ["table a\nb"])
        expectEqual(
            shown(
                "<table><tr><td>a<table><tr><td>b</td><td>c</td></tr></table>d</td></tr></table>"),
            ["table a\nb\nc\nd"])
        expectEqual(
            shown("<table><caption>t</caption><tr><td>a</td></tr>b<tr><td>c</td></tr></table>"),
            ["t", "table a", "b", "table c"])
    }

    // MARK: - What isn't a tag

    // The words somebody typed show in full, also when a browser would take them for a tag.
    @Test(arguments: [
        "a < b and b > c", "List<String> and Map<String, Int>", "Vec<T>", "Promise<void>",
        "Array<object>", "List<a> or Set<b>", "List<A>", "add an <input> and a <script> to it",
        "<your-name>", "the <Button> and <Object> components", "1<2", "a <- b", "<3", "<>", "</>",
        "<b", "<details", "</", "x <img> y", "<Button>Save</Button>", "<script/x>alert(1)",
        "<b/x>a",
        "<a \"b\">c", "<p =a>b",
    ])
    func wordsThatLookLikeATagStay(_ text: String) {
        expectEqual(shown(text), [text])
        // The same in the middle of real HTML.
        let inside = shown("<div>\(text)\n</div>").joined()
        #expect(inside.hasPrefix(text.trimmingCharacters(in: .whitespaces)), "\(inside)")
    }

    // HTML in code is code.
    @Test func codeStaysAsItWasTyped() {
        let all = "<script>a</script> <b>b</b> <details><!-- c --> &amp;"
        expectEqual(shown("`\(all)`"), [all])
        expectEqual(shown("```html\n\(all)\n```"), ["code \(all)\n"])
        expectEqual(shown("    \(all)"), ["code \(all)\n"])
        expectEqual(shown("~~~\n</pre></details>\n~~~"), ["code </pre></details>\n"])
        // GitHub reads no backticks in a line of HTML, but whoever typed them meant code.
        expectEqual(shown("<p>Use `<script>` and ``</p>``.</p>"), ["Use `<script>` and ``</p>``."])
        expectEqual(
            shown("<details>\n\n```\n</details>\n```\n\n</details>\nx"),
            [
                "fold Details", "  code </details>\n", "x",
            ])
    }

    // MARK: - What never shows, and never does anything

    @Test(arguments: [
        "<script>alert(1)</script>", "<script src=\"https://a.example/x.js\"></script>",
        "<SCRIPT>alert(1)</SCRIPT>", "<ScRiPt>alert(1)</sCrIpT>", "<Script>alert(1)</Script>",
        "<script>\nalert(1)\n\n**b**\n\n</script>", "<script\n>alert(1)</script\n>",
        "<script>document.write(\"<b>x</b>\")</script>",
        "<style>body{display:none}</style>", "<iframe src=\"javascript:alert(1)\">a</iframe>",
        "<object data=\"x\"><embed src=\"y\">a</object>",
        "<svg onload=\"alert(1)\"><script>alert(1)</script><text>a</text></svg>",
        "<svg><svg>a</svg>b</svg>", "<math><mi>x</mi></math>", "<template><b>a</b></template>",
        "<form action=\"https://a.example\"><input name=\"p\"><button>Sign in</button></form>",
        "<textarea><b>a</b></textarea>", "<select><option>a</option></select>",
        "<script>a</script><style>b</style>",
    ])
    func whatIsInAScriptGoesWithIt(_ text: String) {
        #expect(shown(text).isEmpty, "\(shown(text))")
        // In Markdown a line that begins with ">" is a quote.
        guard !text.contains("\n>") else { return }
        let around = shown("Before \(text) after").joined(separator: " ")
        #expect(around.hasPrefix("Before") && around.hasSuffix("after"))
        #expect(!around.contains("alert") && !around.contains("Sign in"), "\(around)")
        // In your own words it shows, as you'd send it without knowing.
        if text.contains("alert(1)<") {
            #expect(shown(text, hides: false).joined().contains("alert(1)"))
        }
    }

    // There's nothing to open but http and https, whatever the link is typed as.
    @Test(arguments: [
        "javascript:alert(1)", "JaVaScRiPt:alert(1)", " javascript:alert(1)",
        "java\nscript:alert(1)",
        "java&#10;script:alert(1)", "&#106;avascript:alert(1)", "&#x6A;avascript&colon;alert(1)",
        "javascript&#58;alert(1)", "data:text/html,<script>alert(1)</script>", "vbscript:x",
        "file:///etc/hosts", "bifrost://open", "//a.example", "https:", "https://",
        "https://github.com@a.example/", "https://u:p@a.example/", "\u{1}javascript:alert(1)", "#a",
        "a.md",
    ])
    func onlyWebLinksOpen(_ address: String) {
        let quoted = address.replacing("\"", with: "&quot;")
        for text in [
            "<a href=\"\(quoted)\">words</a>", "<p><a href='\(quoted)'>words</a></p>",
            "<img src=\"\(quoted)\" alt=\"words\">",
            "<a href=\"\(quoted)\" href=\"https://b.example\">words</a>",
            "<a href=\"\(quoted)\"><img alt=\"words\" src=\"\(quoted)\"></a>",
        ] {
            #expect(pieces(text).allSatisfy { $0.link == nil }, "\(text)")
            expectEqual(shown(text).first?.hasPrefix("words"), true, "\(text)")
        }
    }

    @Test func aLinkOfHTMLIsLikeOneOfMarkdown() {
        let good = pieces(
            "<a class=x HREF = \"https://a.example/b?c=1&amp;d=2\" onclick=\"x()\">w</a>")
        expectEqual(good.map(\.text), ["w"])
        expectEqual(good.first?.link?.absoluteString, "https://a.example/b?c=1&d=2")
        // Words that are another address say where it goes, also when they're in pieces.
        let other = "https://a.example/x"
        for words in [
            "github.com", "<b>github</b>.com", "github<!-- a -->.com", "git<b></b>hub.com",
            "https&#58;//github.com",
        ] {
            expectEqual(
                shown("<a href=\"\(other)\">\(words)</a>").first?.hasSuffix(" (\(other))"), true)
        }
        expectEqual(shown("[git**hub**.com](\(other))"), ["github.com (\(other))"])
        // Without an end it's no link, or all that comes after it would be.
        #expect(pieces("<a href=\"\(other)\">a b c").allSatisfy { $0.link == nil })
        // Nor are the words after it.
        expectEqual(pieces("<a href=\"\(other)\">a</a> b").filter { $0.link != nil }.count, 1)
    }

    @Test func aPictureIsALink() {
        let picture = pieces(
            "<img src=\"https://a.example/a.png\" alt=\"The list\" onerror=\"x()\">")
        expectEqual(picture.map(\.text), ["The list"])
        expectEqual(picture.first?.link?.absoluteString, "https://a.example/a.png")
        expectEqual(shown("<img src=\"https://a.example/a.png\">"), ["Picture"])
        // The link it's in goes first, as in Markdown.
        let badge =
            "<a href=\"https://a.example/ci\"><img src=\"https://b.example/b\" alt=\"CI\"></a>"
        expectEqual(pieces(badge).first?.link?.host(), "a.example")
    }

    // Nothing else in a tag does anything.
    @Test func noOtherAttributeCounts() {
        for text in [
            "<b onclick=\"alert(1)\" style=\"display:none\" hidden>a</b>",
            "<p onmouseover='alert(1)' title=\"&lt;b&gt;\">a</p>",
            "<div style=\"color:red\"\n>a</div>",
            "<span title=\"a > b\">a</span>", "<p a=\"</p>\">a</p>",
        ] {
            expectEqual(shown(text), ["a"], "\(text)")
        }
        expectEqual(shown("<details open><summary>a</summary>b</details>"), ["fold a", "  b"])
        for start in ["-3", "99999999999999999999", "x", ""] {
            expectEqual(shown("<ol start=\"\(start)\"><li>a</li></ol>"), ["11. a"])
        }
    }

    // MARK: - Tags that aren't closed, or not in order

    // Every word shows, and nothing that isn't there is made up.
    @Test(arguments: HTMLCases.unclosed)
    func anUnclosedTagHidesNothing(_ text: String, _ blocks: [String]) {
        expectEqual(shown(text), blocks)
    }

    // The start of a long text ends where it was cut, so what's open there isn't a mistake.
    @Test func aFoldThatWasCutIsStillAFold() {
        let text = "<details><summary>a</summary>\n\nb"
        expectEqual(shown(text, isStart: true), ["fold a", "  b"])
        // But a script that's only talked about takes nothing with it.
        expectEqual(shown("a <script> b\n\nc", isStart: true), ["a <script> b", "c"])
    }

    @Test func commentsAreHiddenInAnyHTML() {
        expectEqual(shown("<div>a<!-- b --></div>"), ["a"])
        expectEqual(shown("<div>a<!-- b --></div>", hides: false), ["a<!-- b -->"])
        expectEqual(shown("<!--><b>a</b>-->").joined().contains("a"), false)
    }

    // MARK: - The line about a comment

    @Test(arguments: HTMLCases.lines)
    func aLineHasNoTags(_ text: String, _ line: String) {
        expectEqual(OverviewPoints.line(text), line)
    }

    // MARK: - What could take too long

    @Test(arguments: HTMLCases.hostile(8).indices)
    func hostileHTMLIsReadInTime(_ number: Int) {
        let text = HTMLCases.hostile(60_000)[number]
        #expect(threadTime { _ = ProseMarkdown.blocks(text) } < .seconds(5))
        #expect(threadTime { _ = OverviewPoints.line(text) } < .seconds(1))
    }

    @Test func aThousandOpenTagsAreOnlyWords() {
        expectEqual(shown(String(repeating: "<b>", count: 1000) + "a"), ["a"])
        expectEqual(shown(String(repeating: "<div>", count: 1000) + "a"), ["a"])
        let folds = String(repeating: "<details>", count: 1000)
        expectEqual(shown(folds + "a"), ["a"])
        // Closed ones are folds up to a limit, and what's further in shows.
        let closed = shown(folds + "a" + String(repeating: "</details>", count: 1000))
        expectEqual(closed.count, ProseMarkdown.maxFoldDepth + 1)
        expectEqual(closed.last?.hasSuffix(" a"), true)
        let many = ProseMarkdown.blocks(
            String(repeating: "<details><summary>a</summary>b</details>", count: 300))
        expectEqual(many.count { $0.kind == .fold }, ProseMarkdown.maxFolds)
    }

    // One with too many cells is a line for each row.
    @Test func aTableOverTheLimitIsLines() {
        let row =
            "<tr>" + String(repeating: "<td>a</td>", count: ProseMarkdown.maxColumns + 1) + "</tr>"
        let wide = ProseMarkdown.blocks("<table>\(row)\(row)</table>b")
        expectEqual(wide.map(\.kind), [.text, .text])
        #expect(
            wide[0].text.hasPrefix("a | a | ") && wide[0].text.split(separator: "\n").count == 2)
        // They count together with those of Markdown.
        let rows = ProseMarkdown.maxCells - 2
        let long = "<table>" + String(repeating: "<tr><td>a", count: rows) + "</table>"
        expectEqual(ProseMarkdown.blocks(long)[0].rows.count, rows)
        #expect(ProseMarkdown.blocks("|a|\n|-|\n|b|\n|c|\n\n" + long)[1].rows.isEmpty)
    }
}

// Tables of their own, as the compiler takes too long over them inside a macro.
enum HTMLCases {
    typealias Case = (text: String, blocks: [String])

    static let drawn: [Case] = [
        ("<b>a</b> <em>b</em> <del>c</del> <kbd>d</kbd>", ["a b c d"]),
        ("H<sub>2</sub>O and x<sup>2</sup>, <span class=\"x\">y</span>", ["H2O and x2, y"]),
        ("one<br>\ntwo<br/>three", ["one\ntwo\nthree"]),
        ("<p>one</p><p>two</p><div>three</div>", ["one", "two", "three"]),
        ("<h1>a</h1><hr><h6>b</h6>", ["h1 a", "rule ", "h6 b"]),
        ("<ol start=\"5\"><li>a</li><li>b</li></ol>", ["15. a", "16. b"]),
        (
            "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>",
            ["1\u{2022} a", "2\u{2022} b", "1\u{2022} c"]
        ),
        ("<blockquote>a<blockquote>b</blockquote></blockquote>", [">a", ">>b"]),
        ("<pre>\na  b\n  c</pre>", ["code a  b\n  c"]),
        ("<center>a</center><font color=red>b</font>", ["a", "b"]),
        (
            "- <b>a</b>\n- <details><summary>s</summary>\n\n  in\n\n  </details>\n- c",
            ["1\u{2022} a", "fold 1\u{2022} s", "  in", "1\u{2022} c"]
        ),
        ("- [ ] <b>a</b>", ["1\u{2610} a"]),
        ("<details>\n\nwords\n\n</details>", ["fold Details", "  words"]),
        ("<details><summary>a</summary></details>", ["a"]),
        ("<STRONG>a</STRONG>", ["a"]),
        // Only words there are only words.
        ("&lt;b&gt; &amp;lt; &eacute; &nope;", ["<b> &lt; \u{e9} &nope;"]),
        (
            "<p>&lt;b&gt;x&lt;/b&gt; &amp;lt; &eacute; &#x41; &nope;</p>",
            ["<b>x</b> &lt; \u{e9} A &nope;"]
        ),
    ]

    static let unclosed: [Case] = [
        ("<b>a", ["a"]), ("a</b> b", ["a b"]), ("<b><i>a</b>b</i>", ["ab"]),
        ("<details>\n\na\n\nb", ["a", "b"]), ("<details><summary>a\n\nb", ["a", "b"]),
        ("a\n\n</details>\n\nb", ["a", "b"]),
        ("<details><summary>a</details>b</summary>c", ["a b", "c"]),
        ("<ul><li>a<li>b", ["a", "b"]),
        ("<ul><li>a<li>b</ul>c", ["1\u{2022} a", "1\u{2022} b", "c"]),
        ("<li>a</li>", ["a"]), ("<td>a</td><td>b</td>", ["a", "b"]),
        ("<table><tr><td>a", ["a"]), ("<script>a", ["<script>a"]),
        ("<script x>a", ["a"]), ("a</script>", ["a</script>"]), ("<svg/>a", ["<svg/>a"]),
        ("<ul><ol><li>a</ul><li>b</ol>c", ["21. a", "12. b", "c"]),
        ("<blockquote>a<p>b</blockquote></p>c", [">a", ">b", "c"]),
        ("<details><script></details></script>a</details>b", ["fold Details", "  a", "b"]),
        ("<details>a<summary>b</summary></details>", ["fold Details", "  a", "  b"]),
        ("<div>\na\n<b", ["a <b"]), ("<div>a</div><a href=\"x", ["a", "<a href=\"x"]),
        ("<!-- a", ["<!-- a"]), ("<p>a <!-- b", ["a <!-- b"]),
    ]

    static let lines: [(String, String)] = [
        ("<strong>1 open issue</strong><br>in <code>a.ts</code>", "1 open issue in a.ts"),
        ("<p>a</p><p>b &amp; c</p>", "a b & c"), ("<script>alert(1)</script>Hi", "Hi"),
        ("List<String> x < y", "List<String> x < y"), ("`<b>` is bold", "<b> is bold"),
        ("a <script> b", "a <script> b"), ("<!-- a -->b", "b"),
    ]

    static func hostile(_ length: Int) -> [String] {
        func many(_ text: String) -> String {
            String(repeating: text, count: length / text.utf8.count)
        }
        func nested(_ open: String, _ close: String) -> String {
            let count = length / (open.utf8.count + close.utf8.count)
            return String(repeating: open, count: count) + "a"
                + String(repeating: close, count: count)
        }
        return [
            "<b>", "<div>", "<div>a", "<details>", "<details><summary>a</summary>", "<ul><li>a",
            "<blockquote>a", "<table><tr><td>a", "<td>a", "<script>", "</script>", "<script x>",
            "<svg>", "<a href=\"", "<a \"", "<a '\">", "<a b=", "<!--", "<!-- -->", "<b", "<", "&",
            "&amp;", "<hr>", "<br>", "<p>a", "<li>a", "`<b>", "<b>`", "`a``b```", "<p>`a``b```",
            "<img src=a>", "<pre>", "<a href=x>a</a>", "<b> ", "<div>\n\na\n\n",
        ].map(many) + [
            nested("<b>", "</b>"), nested("<div>", "</div>"),
            nested("<details><summary>a</summary>", "</details>"),
            nested("<ul><li>a", "</li></ul>"),
            nested("<blockquote>a", "</blockquote>"), nested("<script>", "</script>"),
            nested("<table><tr><td>", "</td></tr></table>"), nested("<a href=x>", "</a>"),
            nested("<pre>a", "</pre>"), nested("<h1>a", "</h1>"), nested("<svg>", "</svg>"),
            many("<details><summary>a</summary>b</details>"),
            "<table>" + many("<tr><td>a</td></tr>") + "</table>",
            "<table><tr>" + many("<td>a</td>") + "</tr></table>",
            "<table><tr>" + many("<td>a") + "</tr>"
                + String(repeating: "<tr><td>b", count: length / 9) + "</table>",
            "<p>" + String(repeating: "`", count: length), many("<a href=\"") + ">",
            "<div>" + many("<a '") + ">", "<blockquote>" + many("<i>a</i>") + "</blockquote>",
            nested("<blockquote>", "</blockquote>").replacing("a", with: many("<p>b")),
        ]
    }
}
