import BifrostLook
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// An edit of the ticket the agent has ready, dealt with in the review window
// (docs/behaviour/review-window.md, "A ticket edit"). What an Apply writes to the ticket is in
// ProposalJourneyTests, ProposalStopTests and ProposalCutTests.
@Suite("a ticket edit of the agent's in a review", .testTimeLimit)
@MainActor
final class ReviewTicketEditsTests: AgentCardsFixture {
    private nonisolated static let texts = TicketTexts(current: "It has one.", new: "It has two.")

    private nonisolated static func edit(
        _ change: (inout TicketEdit) -> Void = { _ in }
    ) -> Ask {
        var edit = TicketEdit(
            key: "A-1", field: .criteria, change: "say two", reply: "Done.", texts: texts)
        change(&edit)
        return .ticket(edit)
    }

    private func start(_ ask: Ask = ReviewTicketEditsTests.edit()) async throws {
        workspace.links.sendsFixes = true
        workspace.source.list.account = "user-a"
        board = BoardFacts(name: "Board-A") { _ in true }
        try talk(["T1"])
        try await self.ask("T1", ask)
        await load()
    }

    private func press(_ id: String) async throws {
        questions.apply(try card(id), click: UserClick())
        await questions.sending?.value
    }

    @Test func anEditGoesOnYourClick() async throws {
        try await start()
        let shown = try card("T1")
        expectEqual(HeldText.title(shown), "Ticket edit ready")
        expectEqual(
            questions.pieces(Self.texts)?.filter { $0.mark != .kept }.map(\.text), ["one", "two"])
        expectEqual(
            HeldText.goes(shown, asked: []),
            "Updates A-1, posts the reply on GitHub and resolves the conversation.")
        #expect(HeldText.apply(shown) == "Apply and resolve" && applied.isEmpty)
        // Nothing happened, and what you'd typed is still there.
        questions.revise(shown)
        questions.type(shown, "Say three.")
        ends = [try node("T1"): .ticketFailed]
        try await press("T1")
        expectEqual(HeldText.says(try card("T1")), ProposalTexts.couldntUpdate("A-1"))
        #expect(try questions.text(card("T1")) == "Say three." && questions.canApply(card("T1")))
        ends = [try node("T1"): .done(pushed: nil)]
        try await press("T1")
        expectEqual(HeldText.says(try card("T1")), "Updated A-1, replied and resolved.")
        #expect(applied.count == 2 && questions.held.isEmpty)
        await end()
    }

    // What went reads with a space on each side, struck through, and without a comparison the new
    // text is all there is.
    @Test func theNewTextShowsWithItsChanges() throws {
        let (long, short) = ("Given a PR from this repository, when", "Given a PR, when")
        let added = TicketMarks.text(TextDiff.pieces(short, long), new: long)
        expectEqual(String(added.characters), long)
        #expect(added.runs.contains { $0.backgroundColor == ThemeTokens.textInsertTint.color })
        let removed = TicketMarks.text(TextDiff.pieces(long, short), new: short)
        expectEqual(String(removed.characters), long)
        #expect(removed.runs.contains { $0.strikethroughStyle != nil })
        expectEqual(String(TicketMarks.text(nil, new: "plain").characters), "plain")
    }

    // The board can take minutes to give the texts, and it can fail.
    @Test func itSaysHowReadingTheTicketGoes() async throws {
        try await start(Self.edit { $0.texts = nil })
        expectEqual(HeldText.title(try card("T1")), "Ticket edit")
        try expectEqual(
            card("T1").reading, ProposalTexts.readingTicket(key: "A-1", board: "Board-A"))
        try await press("T1")
        #expect(applied.isEmpty)
        try await change("T1") { $0.ask = Self.edit { ($0.texts, $0.prepareFailed) = (nil, true) } }
        let unread = ProposalTexts.couldntRead(key: "A-1", board: "Board-A")
        expectEqual(HeldText.says(try card("T1")), unread)
        expectEqual(HeldText.redo(try card("T1")), "Try again")
        questions.redo(try card("T1"))
        await questions.sending?.value
        expectEqual(redone, [try node("T1")])
        // The texts are there, so it's ready.
        try await change("T1") { $0.ask = Self.edit() }
        #expect(try questions.canApply(card("T1")))
        await end()
    }

    @Test func oneOutOfDateIsReadAgain() async throws {
        try await start()
        try await change("T1") { $0.outOfDate = true }
        let shown = try card("T1")
        #expect(HeldText.title(shown) == "Ticket edit out of date" && !questions.canApply(shown))
        expectEqual(HeldText.redo(shown), "Redo")
        questions.redo(shown)
        await questions.sending?.value
        #expect(redone == [try node("T1")] && reworked.isEmpty)
        await end()
    }

    // Only the reply is left to send, and it's posted from here too.
    @Test func oneThatMayBeWrittenOnlyReplies() async throws {
        try await start(Self.edit { $0.doubtful = true })
        let shown = try card("T1")
        expectEqual(HeldText.title(shown), "Ticket edit")
        expectEqual(HeldText.says(shown), ProposalTexts.doubtful("A-1"))
        expectEqual(HeldText.apply(shown), "Reply and resolve")
        expectEqual(
            HeldText.goes(shown, asked: []),
            "Posts this reply on GitHub and resolves the conversation.")
        ends = [try node("T1"): .done(pushed: nil)]
        try await press("T1")
        expectEqual(applied.count, 1)
        expectEqual(HeldText.says(try card("T1")), "Replied and resolved.")
        await end()
    }

    @Test func withoutTheBoardYouCanOnlyDiscardIt() async throws {
        try await start()
        board = .none
        expectEqual(HeldText.says(try card("T1")), ProposalTexts.turnOnTicketEdits)
        try expectEqual(card("T1").actions, [.handleMyself])
        questions.handleMyself(try card("T1"))
        await questions.sending?.value
        #expect(try page.agentCards.about[node("T1")] == nil && applied.isEmpty)
        await end()
    }

    // Another flow of the pull request has the same one, and only one click of the two goes.
    @Test func oneAppliedElsewhereIsNotAppliedHere() async throws {
        try await start()
        let (other, before) = (flow(pr), try card("T1"))
        ends = [try node("T1"): .done(pushed: nil)]
        holdsApply = true
        let applying = Task { await other.apply(before.id) }
        try #require(await gate.waitUntilHolding(1))
        expectEqual(HeldText.says(try card("T1")), "Updating A-1\u{2026}")
        questions.apply(before, click: UserClick())
        await questions.sending?.value
        gate.open()
        await applying.value
        #expect(applied.count == 1 && questions.held.isEmpty)
        await end()
    }

    // Beside a reply each leads to its own, and one whose comment is gone is under the strip.
    @Test func eachHasItsOwnPlace() async throws {
        try await start()
        try await ask("T9", Self.edit())
        try await ask("T8", .reply("No."))
        let (one, gone) = (CardID.item(try node("T1")), CardID.item(try node("T9")))
        expectEqual(page.nextHeld(.ticket), gone)
        #expect(try page.nextHeld(.reply) == .item(node("T8")) && page.strays.count == 2)
        questions.handleMyself(try card("T9"))
        await questions.sending?.value
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(
                .mine(.comments, .proposals(proposals: 2, questions: 0))
            ) { ($0.replies, $0.ticketEdits) = (1, 1) })
        page.run(.ticketEdits)
        #expect(page.section == .overview && page.wanted == .held(one))
        await end()
    }

    // A change at the end of a long text still shows while that's folded.
    @Test func aFoldedTextShowsTheChanges() {
        let long = String(repeating: "word ", count: 200)
        let pieces = [
            TextPiece(long, .kept), TextPiece("one", .removed), TextPiece("two", .inserted),
            TextPiece(long, .kept), TextPiece("three", .inserted), TextPiece(" end", .kept),
        ]
        let short = HeldText.changes(in: pieces)
        expectEqual(short.map(\.mark), pieces.map(\.mark))
        #expect(short[0].text.count < 130 && short[0].text.hasPrefix("\u{2026}"))
        #expect(short[3].text.count < 250 && short[5] == pieces[5])
        expectEqual(HeldText.changes(in: [pieces[0]]), [pieces[0]])
        // It's cut between two lines.
        let lines = String(repeating: "- a line of the ticket\n", count: 40)
        let cut = HeldText.changes(in: [pieces[1], TextPiece("\n" + lines, .kept), pieces[2]])
        let whole = String(repeating: "- a line of the ticket\n", count: 5)
        expectEqual(cut[1].text, "\n" + whole + "\u{2026}\n" + whole)
    }
}
