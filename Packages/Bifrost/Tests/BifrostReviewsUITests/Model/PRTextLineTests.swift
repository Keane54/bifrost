import BifrostTestSupport
import Foundation
import Testing

// A comment as one line of plain words, for a row or a list.
@testable import BifrostReviews
@testable import BifrostReviewsUI

struct PRTextLineTests {
    @Test func aCommentIsOneLineOfItsOwnWords() {
        let text = """
            > Can we drop this?

            No, **it's used** by [the export](https://example.com/a).
            ```suggestion
            let a = 1
            ```
            - `retry` too
            """
        expectEqual(PRText.line(text), "No, it's used by the export. retry too")
        expectEqual(PRText.line("```\nlet a = 1\n```"), "let a = 1")
        // An answer by mail has all of what it answers over it.
        let quote = String(repeating: "> a long quote\n", count: 200)
        expectEqual(PRText.line("\(quote)\nMy *own* words"), "My *own* words")
        #expect(PRText.line(quote).hasPrefix("> a long quote"))
    }

    // It's made for every comment, each time the list is drawn.
    @Test(arguments: ["[", "[](", "![a](", "[a]", "```", "> a\n", "\n", "- ", "**", "`"])
    func aHostileCommentIsOneLineInTime(_ part: String) {
        let text = String(repeating: part, count: 60_000 / part.count)
        #expect(threadTime { _ = PRText.line(text) } < .seconds(1))
    }

    private static let lines: [(String, String)] = [
        ("<strong>1 open issue</strong><br>in <code>a.ts</code>", "1 open issue in a.ts"),
        ("<p>a</p><p>b &amp; c</p>", "a b & c"), ("<script>alert(1)</script>Hi", "Hi"),
        ("List<String> x < y", "List<String> x < y"), ("`<b>` is bold", "<b> is bold"),
        ("a <script> b", "a <script> b"), ("<!-- a -->b", "b"),
    ]

    @Test(arguments: Self.lines)
    func aLineHasNoTags(_ text: String, _ line: String) {
        expectEqual(PRText.line(text), line)
    }

    @Test(.testTimeLimit, arguments: HostileHTML.texts(8).indices)
    func theLineOfHostileHTMLIsReadInTime(_ number: Int) {
        let text = HostileHTML.texts(60_000)[number]
        #expect(threadTime { _ = PRText.line(text) } < .seconds(1))
    }
}
