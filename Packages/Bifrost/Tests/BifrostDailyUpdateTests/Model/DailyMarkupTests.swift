import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

@Suite("the Daily update markup", .testTimeLimit)
struct DailyMarkupTests {
    private func boldText(_ text: AttributedString) -> [String] {
        text.runs.compactMap { run in
            run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
                ? String(text[run.range].characters) : nil
        }
    }

    @Test func boldShowsBoldAndCopiesAsTwoStars() {
        let markdown = "**Daily update**\nDone **one** and *two*\n\n**Next**"
        let text = DailyMarkup.attributed(markdown)
        expectEqual(String(text.characters), "Daily update\nDone one and *two*\n\nNext")
        expectEqual(boldText(text), ["Daily update", "one", "Next"])
        expectEqual(DailyMarkup.markdown(text), markdown)
    }

    @Test func aPairWithNothingBetweenIsPlainText() {
        let text = DailyMarkup.attributed("a **** b")
        #expect(boldText(text).isEmpty)
        expectEqual(String(text.characters), "a **** b")
    }

    @Test func aBoldPartDoesNotSpanALine() {
        let text = DailyMarkup.attributed("**one\ntwo**")
        #expect(boldText(text).isEmpty)
    }

    @Test func copyKeepsWhiteSpaceOutsideTheStars() {
        var text = AttributedString(" word ")
        text.inlinePresentationIntent = .stronglyEmphasized
        expectEqual(DailyMarkup.markdown(text), " **word** ")
    }

    // Every word of a text, with the marks of Markdown or the tags gone.
    private func words(_ markdown: String) -> [String] {
        markdown.replacing("**", with: "").replacing(/(?m)^-\s/, with: "")
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private func words(html: String) -> [String] {
        html.replacing(/<\/?(?:b|a)\b[^>]*>/, with: "").replacing(/<[^>]*>/, with: " ")
            .replacing("&lt;", with: "<").replacing("&gt;", with: ">")
            .replacing("&quot;", with: "\"").replacing("&amp;", with: "&")
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }

    // Copy gives both, and an app such as Slack takes its bold and its lists from the HTML.
    @Test func theHTMLSaysTheSameAsTheMarkdown() {
        let format = DraftTemplate(DailySettings.defaultTemplate)
        func item(_ text: String, _ heading: Int) -> DraftSentence {
            DraftSentence(id: text, heading: heading, isItem: true, text: text, work: ["w"])
        }
        let quiet = format.draft(DraftBuilder.quiet(format.headings))
        let busy = format.draft([
            item("Refunds are out.", 0), item("Fines are in review.", 0),
            item("Saved cards wait for a test account.", 1), item("Texts wait for a number.", 1),
            DraftSentence(id: "y", heading: 2, text: "Yes", work: ["w"]),
        ])
        let odd =
            "**Now**\n5 < 6 & \"7\" > 2 * 3, a **bo**ld &lt; <b>\n\n"
            + "- See https://example.com/a?b=1&c=2."
        let last = "<b>Does what I'm working on move us closer to the outcome?</b>"
        let cases = [
            (
                quiet,
                "<p><b>Daily update</b><br><b>What's moved</b><br>Nothing new since my last update"
                    + "<br><b>What's blocked or at risk?</b><br>Nothing<br>\(last)"
                    + "<br>Not much today</p>"
            ),
            (
                busy,
                "<p><b>Daily update</b><br><b>What's moved</b></p>"
                    + "<ul><li>Refunds are out.</li><li>Fines are in review.</li></ul>"
                    + "<p><b>What's blocked or at risk?</b></p>"
                    + "<ul><li>Saved cards wait for a test account.</li>"
                    + "<li>Texts wait for a number.</li></ul><p>\(last)<br>Yes</p>"
            ),
            (
                odd,
                "<p><b>Now</b><br>5 &lt; 6 &amp; &quot;7&quot; &gt; 2 * 3, a <b>bo</b>ld &amp;lt; "
                    + "&lt;b&gt;</p><ul><li>See <a href=\"https://example.com/a?b=1&amp;c=2\">"
                    + "https://example.com/a?b=1&amp;c=2</a>.</li></ul>"
            ),
        ]
        for (markdown, html) in cases {
            let made = DailyMarkup.html(markdown)
            expectEqual(made, "<meta charset=\"utf-8\">" + html)
            expectEqual(words(html: made), words(markdown))
        }
    }

    // The address as it's typed, and what comes after it in the text.
    @Test(arguments: [
        ("https://example.com/a_(b)", ""), ("https://example.com/a_(b)", "."),
        ("https://example.com/a_(b)", ")."), ("https://example.com/a", ","),
        ("https://example.com/a", ")"), ("https://example.com/a", "]"),
        ("https://example.com/a?b=[1]", "!"), ("https://example.com/a_(b)/c", ";"),
        ("https://example.com", "\u{201D}"),
    ])
    func anAddressEndsWhereItShould(address: String, after: String) {
        let line = "See (\(address)\(after) Then more"
        let html = DailyMarkup.html(line)
        #expect(html.contains("(<a href=\"\(address)\">\(address)</a>\(after) Then more"))
        expectEqual(DailyMarkup.markdown(DailyMarkup.attributed(line)), line)
        expectEqual(words(html: html), words(line))
    }

    @Test func aWindowsLineEndGivesNoExtraEmptyLine() {
        let text = DailyMarkup.attributed("**One**\r\ntwo\r\n")
        expectEqual(String(text.characters), "One\ntwo\n")
    }
}
