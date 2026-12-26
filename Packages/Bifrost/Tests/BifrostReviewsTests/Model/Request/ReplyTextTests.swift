import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the fixed texts of the replies", .testTimeLimit)
struct ReplyTextTests {
    // The quote has the first three lines of the request, 300 UTF-16 units at most and never half
    // a character, each line after "> ". A blank request gives no quote.
    @Test func theQuoteHasThreeLinesAnd300AtMost() throws {
        expectEqual(ReplyText.quoted("  one\r\n\r\ntwo  \nthree\nfour"), "> one\n>\n> two")
        expectEqual(ReplyText.quoted("one\ntwo\nthree\nfour"), "> one\n> two\n> three")
        let long = String(repeating: "a", count: 400)
        expectEqual(ReplyText.quoted(long), "> " + String(repeating: "a", count: 300))
        let emoji = String(repeating: "b", count: 299) + "\u{1F600}"
        expectEqual(ReplyText.quoted(emoji), "> " + String(repeating: "b", count: 299))
        #expect(ReplyText.quoted(" \n \r\n ").isEmpty)
        expectEqual(ReplyText.comment(quote: "> one", reply: "Done."), "> one\n\nDone.")
        expectEqual(ReplyText.comment(quote: "", reply: "Done."), "Done.")
        let commit = try #require(CommitID("abcdef1234567890abcdef1234567890abcdef12"))
        expectEqual(ReplyText.fixedBy(commit), "Fixed by abcdef1")
    }

    @Test func aReplyShowsAsItIsPosted() {
        let reply = "@user-b, it stays."
        expectEqual(ReplyText.posted(reply, quoting: nil), "@\u{200B}user-b, it stays.")
        expectEqual(ReplyText.posted("No.", quoting: "one\ntwo"), "> one\n> two\n\nNo.")
    }

    // Each @ that can start a mention gets a zero-width space after it, also in the quote and
    // after an entity that makes an @. An email address, an @ in a link that GitHub makes, an @
    // before a space and an @ at the end are not mentions. A second pass changes nothing.
    @Test func eachMentionIsBroken() {
        let space = "\u{200B}"
        let cases: [(String, String)] = [
            ("@user-b please look", "@\(space)user-b please look"),
            ("(@team/core)", "(@\(space)team/core)"),
            ("Write to a.b@example.com", "Write to a.b@example.com"),
            ("&#64;user, &#x40;other", "@\(space)user, @\(space)other"),
            ("&commat;third", "@\(space)third"),
            ("an @ alone, and the end @", "an @ alone, and the end @"),
            ("see https://example.com/@user-d/x", "see https://example.com/@user-d/x"),
            ("<b>https://example.com/@user-d</b>", "<b>https://example.com/@\(space)user-d</b>"),
            ("x&#64;y", "x@\(space)y"),
        ]
        for (text, broken) in cases {
            expectEqual(ReplyText.breakMentions(text), broken, "\(text)")
            expectEqual(ReplyText.breakMentions(broken), broken, "\(text)")
        }
        expectEqual(
            ReplyText.quoted("Ping @user-c, mail c@example.com"),
            "> Ping @\(space)user-c, mail c@example.com")
        #expect(ReplyText.isSame("Thanks @\(space)user-b\r\n", as: "Thanks @user-b"))
        #expect(!ReplyText.isSame("Thanks @user-c", as: "Thanks @user-b"))
    }

    // Code that somebody copies, or takes as a suggestion, is what the agent wrote. GitHub sends no
    // mention from there.
    @Test func theCodeInAReplyStaysAsItIs() {
        let space = "\u{200B}"
        let cases = [
            ("`@State` is @user-b's, &commat;c", "`@State` is @\(space)user-b's, @\(space)c"),
            ("``a ` @State`` and `@Test`", "``a ` @State`` and `@Test`"),
            ("```swift\n@State var a: Set<Int>\n\n```\n@user-b", nil),
            ("```suggestion\r\n  @Test func a() {}\r\n```", nil),
            ("1. This:\n   ~~~\n   @State\n   ~~~", nil),
            ("`@a` https://example.com/@user-d/x", nil),
        ]
        for (text, broken) in cases {
            let sent = ReplyText.posted(text, quoting: nil)
            expectEqual(sent, broken ?? text.replacing("@user-b", with: "@\(space)user-b"))
            expectEqual(ReplyText.posted(sent, quoting: nil), sent)
        }
        expectEqual(ReplyText.posted("Ok.", quoting: "`@State`"), "> `@\(space)State`\n\nOk.")
    }

    // Each of these is only code at first sight, or can't be told from one that is, so its mention
    // gets the space.
    @Test(arguments: [
        "`@user-b", "a ` b\n`@user-b`", "\\`@user-b`", "``@user-b`", "```\n@user-b",
        "~~~\n@user-b\n```",
        "- a\n  ```\n@user-b\n  ```", "text\n    ```\n\n@user-b\n\n    ```",
        "<div>\n`@user-b`\n</div>", "| a |\n| - |\n| `a | @user-b` |", "``` a`b\n@user-b\n```",
    ])
    func whatMayNotBeCodeIsBroken(_ text: String) {
        expectEqual(
            ReplyText.posted(text, quoting: nil),
            text.replacing("@user-b", with: "@\u{200B}user-b"))
    }
}
