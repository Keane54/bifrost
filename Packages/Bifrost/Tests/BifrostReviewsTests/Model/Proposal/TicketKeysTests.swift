// The ticket keys of a PR (docs/behaviour/reviews.md, "The result and the outcome"): every key of
// the usual shape in its title, its branch name and its body, matched case-sensitively on word
// edges, so a comment can only point a ticket edit at a ticket the PR itself names.
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("the ticket keys of a PR", .testTimeLimit)
struct TicketKeysTests {
    // Each of the three texts gives its keys, and a lower-case one isn't a key.
    @Test func theKeysComeFromTheTitleTheBranchAndTheBody() {
        let keys = TicketKeys.of(
            title: "PTF-0808 Preview", branch: "feature/WEB-12-x", body: "Fixes ABC-1, not ab-2")
        expectEqual(keys, ["PTF-0808", "WEB-12", "ABC-1"])
        #expect(TicketKeys.of(title: "Preview", branch: "main", body: "").isEmpty)
    }

    // A PR template's placeholder key sits in a hidden HTML comment, which GitHub doesn't show,
    // so it's never one of the PR's keys, over one line or several. A comment that never ends
    // hides the rest of the body, and the text around a comment still counts.
    @Test func aKeyInAHiddenCommentDoesntCount() {
        let body = """
            <!-- Ticket: ABC-123 -->
            Fixes OPS-7 <!-- and
            maybe WEB-9 --> today.
            """
        expectEqual(TicketKeys.of(title: "Preview", branch: "main", body: body), ["OPS-7"])
        let open = TicketKeys.of(title: "", branch: "", body: "PTF-1 <!-- PTF-2\nPTF-3")
        expectEqual(open, ["PTF-1"])
        expectEqual(TicketKeys.of(title: "", branch: "", body: "<!---->PTF-4<!-- -->"), ["PTF-4"])
        // A combining mark after the opener still opens a comment.
        let marked = TicketKeys.of(title: "", branch: "", body: "<!--\u{301} PTF-7 -->OPS-8")
        expectEqual(marked, ["OPS-8"])
        // The title and the branch name are never cut.
        let title = TicketKeys.of(title: "<!-- PTF-5 -->", branch: "<!--PTF-6", body: "")
        expectEqual(title, ["PTF-5", "PTF-6"])
    }

    // A key is a capital letter, at least one more capital or digit, a hyphen and digits, with a
    // word edge on each side. The same shape, whole, is what a ticket proposal has to name.
    @Test func aKeyNeedsTheUsualShape() {
        let none = TicketKeys.of(
            title: "A-1 ab-12 PTF0808 PTF- Ptf-1", branch: "1AB-2 xPTF-1 PTF-1x",
            body: "PTF_1 _PTF-2 PTF-3_")
        #expect(none.isEmpty)
        let some = TicketKeys.of(
            title: "(PTF-1)", branch: "fix/X1-2.3", body: "See \"OPS-77\": done\nAB2-9")
        expectEqual(some, ["PTF-1", "X1-2", "OPS-77", "AB2-9"])
        for key in ["PTF-0808", "X1-2", "AB2-9", "P" + String(repeating: "T", count: 35) + "-123"] {
            #expect(TicketKeys.isKey(key), "\(key)")
        }
        for text in [
            "A-1", "ptf-1", "PTF-", "PTF-1 ", " PTF-1", "PTF-1\n", "PTF-1a", "PTF-1-2", "",
            "P" + String(repeating: "T", count: 36) + "-123",
        ] {
            #expect(!TicketKeys.isKey(text), "\(text)")
        }
    }
}
