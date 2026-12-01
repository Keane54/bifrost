// AI credit in what Bifrost commits and posts (docs/behaviour/reviews.md, "AI credit"): the lines
// that go, the lines that stay, the trailer Bifrost adds with the setting on, and the results that
// take the credit out as they're read.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the AI credit", .testTimeLimit)
struct AttributionTests {
    static let ours = "Co-Authored-By: Claude Opus <noreply@anthropic.com>"
    static let human = "Co-authored-by: Ann Lee <ann@example.com>"

    // A co-author trailer of the model goes in any spelling and case: one at an anthropic.com
    // address whatever its name, one named as a model or as Claude Code whatever its address, and
    // a bare Claude with a noreply address or none.
    @Test(arguments: [
        "Co-Authored-By: Claude <noreply@anthropic.com>",
        "Co-authored-by: Claude Opus 4.5 <noreply@anthropic.com>",
        "co-authored-by: claude",
        "CO-AUTHORED-BY:Claude Code",
        "  Co-Authored-By : Claude Sonnet <noreply@anthropic.com>  ",
        "Co-authored-by: Assistant <noreply@anthropic.com>",
        "Co-authored-by: Bot <bot@mail.Anthropic.com>",
        "Co-authored-by: Claude Fable 5.2 <bot@example.com>",
        "Co-authored-by: Claude 3.5 Sonnet",
        "Co-authored-by: claude-opus-4-5",
        "Co-authored-by: Claude Code <code@example.com>",
        "Co-authored-by: Claude <noreply@example.com>",
        "Co-authored-by: Claude <>",
    ])
    func aTrailerOfTheModelGoes(_ line: String) {
        #expect(Attribution.strip("fix: the limit\n\n\(line)") == "fix: the limit")
        #expect(Attribution.isCredit(line))
    }

    // A person called Claude keeps their co-author line, with their own address or GitHub's
    // private one for them, and so does a name that only starts like a model's.
    @Test(arguments: [
        "Co-authored-by: Claude <claude.martin@example.com>",
        "Co-authored-by: Claude <12345+claude@users.noreply.github.com>",
        "Co-authored-by: Claude Dupont <claude@dupont.example>",
        "Co-authored-by: Jean-Claude Van <jc@example.com>",
        "Co-authored-by: Claude Opusman <c@example.com>",
        "Co-authored-by: Claude Opus Sonnet <c@example.com>",
    ])
    func aPersonCalledClaudeStays(_ line: String) {
        let text = "fix: the limit\n\n\(line)"
        #expect(Attribution.strip(text) == text)
        #expect(!Attribution.isCredit(line))
    }

    // A line that says the text was generated with Claude Code goes, with or without the emoji
    // and the link.
    @Test(arguments: [
        "\u{1F916} Generated with [Claude Code](https://claude.com/claude-code)",
        "Generated with [Claude Code](https://claude.ai/code)",
        "\u{1F916} Generated with Claude Code",
        "Generated with Claude Code",
        "_Generated with Claude Code._",
    ])
    func aGeneratedLineGoes(_ line: String) {
        #expect(Attribution.strip("We keep it.\n\n\(line)") == "We keep it.")
    }

    // A text with CRLF line ends loses its credit lines too, and the lines that stay keep their
    // "\r", so nothing else in the text changes.
    @Test func aCRLFTextLosesItsCreditToo() {
        let text = "We keep it.\r\n\r\nGenerated with Claude Code\r\nCo-authored-by: Claude\r\n"
        #expect(Attribution.strip(text) == "We keep it.\r\n")
        let body = "One.\r\nTwo.\r\n\r\n\u{1F916} Generated with Claude Code\r\n\r\nThree.\r\n"
        #expect(Attribution.strip(body) == "One.\r\nTwo.\r\n\r\nThree.\r\n")
    }

    // A person's co-author stays, also among lines of the model, and a text with nothing to take
    // out comes back byte for byte, trailing blank lines and all.
    @Test func aPersonAndPlainTextStay() {
        let kept = [
            "fix: the limit\n\n\(Self.human)",
            "We keep it.\n\n\n",
            "Generated with care, and tested with Claude Code.",
            "We use Claude Code here.",
            "Co-authored-by: Claudia Ruiz <claudia@example.com>",
            "",
        ]
        for text in kept { #expect(Attribution.strip(text) == text) }
        let mixed = [
            "fix: the limit", "", "The body.", "",
            "\u{1F916} Generated with [Claude Code](https://claude.com/claude-code)", "",
            Self.human, "Co-Authored-By: Claude <noreply@anthropic.com>",
        ].joined(separator: "\n")
        #expect(Attribution.strip(mixed) == "fix: the limit\n\nThe body.\n\n\(Self.human)")
    }

    // The blank lines a taken line leaves at the end go, and so do the ones it leaves between
    // two paragraphs. The text's last line break stays, and a text of credit alone is empty.
    @Test func theBlankLinesItLeavesGo() {
        let trailer = "Co-Authored-By: Claude <noreply@anthropic.com>"
        #expect(Attribution.strip("fix: a\n\n\n\(trailer)\n\n\n") == "fix: a\n")
        #expect(
            Attribution.strip("We keep it.\n\nGenerated with Claude Code\n\n") == "We keep it.\n")
        #expect(
            Attribution.strip("One.\n\nGenerated with Claude Code\n\n\nTwo.") == "One.\n\nTwo.")
        #expect(Attribution.strip("Generated with Claude Code\n\nOne.") == "One.")
        #expect(Attribution.strip("Generated with Claude Code\n\(trailer)\n").isEmpty)
    }

    // A ticket field keeps a line of credit it already had, and only loses one the job added.
    @Test func aTicketFieldKeepsWhatItHad() {
        let had = "The criteria.\n\n\u{1F916} Generated with Claude Code"
        let new = "The criteria, except Dependabot PRs.\n\n\u{1F916} Generated with Claude Code"
        let texts = TicketTexts(current: had, new: new + "\nCo-authored-by: Claude")
        #expect(texts.withoutCredit == TicketTexts(current: had, new: new))
    }

    // With no co-author the message only loses the session's credit. With one, exactly one
    // trailer of Bifrost's follows a blank line, or joins the trailers the message ends with,
    // never the subject itself.
    @Test func aCommitGetsOneTrailerOfBifrost() {
        let opus = CoAuthor(.opus)
        let session = "fix: a\n\nThe body.\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n"
        #expect(Attribution.commitMessage(session, coAuthor: nil) == "fix: a\n\nThe body.\n")
        #expect(
            Attribution.commitMessage(session, coAuthor: opus)
                == "fix: a\n\nThe body.\n\n\(Self.ours)")
        #expect(Attribution.commitMessage("fix: a", coAuthor: opus) == "fix: a\n\n\(Self.ours)")
        #expect(
            Attribution.commitMessage("fix: a\n\n\(Self.human)\n", coAuthor: opus)
                == "fix: a\n\n\(Self.human)\n\(Self.ours)")
        let plain = "fix: a\n\nThe body."
        #expect(Attribution.commitMessage(plain, coAuthor: nil) == plain)
    }

    // The trailer names the family of the model, or just Claude for the standard model, with the
    // noreply address. The config gives a co-author only with the setting on, and it's off by
    // default.
    @Test func theTrailerNamesTheModel() {
        let names = ModelChoice.allCases.map { CoAuthor($0).name }
        #expect(names == ["Claude", "Claude Opus", "Claude Sonnet", "Claude Haiku"])
        #expect(CoAuthor(.standard).trailer == "Co-Authored-By: Claude <noreply@anthropic.com>")
        #expect(ReviewsConfig().coAuthor == nil && !ReviewsConfig().aiCoAuthor)
        let on = ReviewsConfig(aiCoAuthor: true, requestModel: .sonnet)
        #expect(on.coAuthor == CoAuthor(.sonnet))
    }

    // A request result loses the session's credit as it's read: the commit message, a reply and
    // a held change's message. credited then gives each commit message Bifrost's trailer.
    @Test func aRequestResultLosesTheCreditAsItsRead() throws {
        let generated = "\n\n\u{1F916} Generated with [Claude Code](https://claude.com/claude-code)"
        let data = RequestData.result { fields in
            RequestData.item(&fields, 1) { $0["reply"] = .string("We keep it." + generated) }
            RequestData.item(&fields, 3) { item in
                item["question"] = nil
                item["summary"] = "The reviewer wants the CI jobs to be read-only."
                item["proposal"] = "It's accurate, the jobs never write."
                item["change"] = [
                    "message": "ci: read-only jobs\n\nCo-authored-by: Claude", "paths": ["b.yml"],
                ]
            }
            RequestData.commit(&fields) {
                $0["message"] = .string("fix: check the upper limit" + generated)
            }
        }
        let outcome = try RequestResult.check(data, input: try RequestData.input()).get()
        #expect(outcome.items[1].outcome == .noFix(reply: "We keep it."))
        #expect(outcome.commit?.message == "fix: check the upper limit")
        #expect(outcome.heldPlans.map(\.message) == ["ci: read-only jobs"])
        let credited = outcome.credited(CoAuthor(.opus))
        #expect(credited.commit?.message == "fix: check the upper limit\n\n\(Self.ours)")
        #expect(credited.heldPlans.map(\.message) == ["ci: read-only jobs\n\n\(Self.ours)"])
        #expect(credited.items[1] == outcome.items[1])
        #expect(outcome.credited(nil) == outcome)
    }

    // A review result loses it too, from its summary and the body of each finding.
    @Test func aReviewResultLosesTheCreditAsItsRead() throws {
        let data = ReviewData.resultV2 { fields in
            fields["summary"] = "One bug blocks this.\n\nGenerated with Claude Code"
            ReviewData.finding(&fields) {
                $0["body"] = "Use `<` here.\n\nCo-Authored-By: Claude <noreply@anthropic.com>"
            }
        }
        let outcome = try ReviewResult.check(data, input: try ReviewData.input()).get()
        #expect(outcome.summary == "One bug blocks this.")
        #expect(outcome.findings.map(\.body) == ["Use `<` here."])
    }
}
