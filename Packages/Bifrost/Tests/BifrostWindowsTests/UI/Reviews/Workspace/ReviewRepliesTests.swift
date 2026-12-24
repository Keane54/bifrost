import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostWindows

// What the agent has ready to be posted, dealt with in the review window
// (docs/behaviour/review-window.md, "A reply that's ready"). That a reply is only ever posted once
// is in ProposalApplyTests, with the real rounds.
@Suite("a reply of the agent's in a review", .testTimeLimit)
@MainActor
final class ReviewRepliesTests: AgentCardsFixture {
    private static let reply = Ask.reply("It's on purpose, @user-b.")

    // Your own pull request, where the agent's work goes to GitHub.
    private func start(_ ids: [String]) async throws {
        workspace.links.sendsFixes = true
        workspace.source.list.account = "user-a"
        try talk(ids)
    }

    private func press(_ id: String) async throws {
        questions.apply(try card(id), click: UserClick())
        await questions.sending?.value
    }

    // MARK: - Each click

    @Test func aReplyIsPostedOnYourClick() async throws {
        try await start(["T1", "T2"])
        try await ask("T1", Self.reply)
        await load()
        let shown = try card("T1")
        #expect(HeldText.title(shown) == "Reply to user-b ready" && questions.open.isEmpty)
        #expect(questions.posted("It's on purpose, @user-b.", shown).contains("@\u{200B}user-b"))
        expectEqual(
            HeldText.goes(shown, asked: questions.asksAgain(shown)),
            "Posts this reply on GitHub and resolves the conversation.")
        #expect(HeldText.apply(shown) == "Reply and resolve" && applied.isEmpty)
        ends = [try node("T1"): .done(pushed: nil)]
        try talk(["T1", "T2"], resolved: true)
        try await press("T1")
        #expect(applied == [[try node("T1")]] && asked == [[]])
        expectEqual(HeldText.says(try card("T1")), "Replied and resolved the thread.")
        // The page is read again, and what's done doesn't keep its conversation open.
        await page.facts.talkRead?.value
        #expect(try !page.staysOpen(node("T1")) && questions.held.isEmpty)
        // It isn't said again when you come back.
        page.open(try Workspace.key(2))
        await load()
        #expect(questions.about(try node("T1")) == nil)
        await end()
    }

    // It names who gets asked again, and only they are.
    @Test func itSaysWhoIsAskedAgain() async throws {
        try await start(["T1"])
        try await ask("T1", Self.reply)
        workspace.talk.decisions = [
            .init(login: "user-b", userID: try node("U1"), isBot: false, state: .changesRequested)
        ]
        await load()
        let shown = try card("T1")
        expectEqual(
            HeldText.goes(shown, asked: questions.asksAgain(shown)),
            "Posts this reply on GitHub, resolves the conversation and asks user-b for "
                + "another review.")
        try await press("T1")
        expectEqual(asked, [["user-b"]])
        await end()
    }

    // A comment outside a conversation is answered with a quote, and there's nothing to resolve.
    @Test func aReplyToACommentQuotesIt() async throws {
        try await start([])
        workspace.talk.comments = [
            PRComment(
                id: try node("C1"), databaseID: 1,
                author: Author(login: "user-b", isBot: false, association: .member),
                body: "Why two?\nI'd use one.", createdAt: Workspace.now)
        ]
        try await ask("C1", .reply("Both are used."), kind: .comment)
        await load()
        let shown = try card("C1")
        #expect(page.strays.isEmpty)
        expectEqual(
            questions.posted("Both are used.", shown),
            "> Why two?\n> I'd use one.\n\nBoth are used.")
        expectEqual(HeldText.goes(shown, asked: []), "Posts this reply on GitHub.")
        expectEqual(HeldText.apply(shown), "Post reply")
        ends = [try node("C1"): .done(pushed: nil)]
        try await press("C1")
        expectEqual(HeldText.says(try card("C1")), "Replied.")
        await end()
    }

    @Test func aRevisionGoesBackToTheAgent() async throws {
        try await start(["T1"])
        try await ask("T1", Self.reply)
        await load()
        #expect(!questions.hasBox(try card("T1")))
        questions.revise(try card("T1"))
        #expect(try questions.hasBox(card("T1")) && questions.focus == .item(node("T1")))
        questions.type(try card("T1"), "Shorter.")
        refuses = true
        questions.send(try card("T1"))
        await questions.sending?.value
        expectEqual(HeldText.says(try card("T1")), "Couldn't send this. Try again.")
        #expect(try questions.text(card("T1")) == "Shorter." && questions.canSend(card("T1")))
        refuses = false
        questions.send(try card("T1"))
        await questions.sending?.value
        try expectEqual(reworked, [node("T1"): "Shorter."])
        #expect(try card("T1").phase == .reworking && questions.held.isEmpty)
        #expect(applied.isEmpty)
        await end()
    }

    @Test func aFailedPostKeepsEverything() async throws {
        try await start(["T1"])
        try await ask("T1", Self.reply)
        await load()
        questions.revise(try card("T1"))
        questions.type(try card("T1"), "Shorter.")
        ends = [try node("T1"): .failed("GitHub couldn't be reached.")]
        try await press("T1")
        expectEqual(HeldText.says(try card("T1")), "GitHub couldn't be reached.")
        #expect(try questions.text(card("T1")) == "Shorter." && questions.canApply(card("T1")))
        ends = [try node("T1"): .done(pushed: nil)]
        try await press("T1")
        #expect(applied.count == 2 && questions.held.isEmpty)
        await end()
    }

    @Test func oneOutOfDateIsWrittenAgainWithYourNotes() async throws {
        try await start(["T1", "T2"])
        try await ask("T1", Self.reply)
        try await ask("T2", Self.reply)
        await load()
        questions.revise(try card("T1"))
        questions.type(try card("T1"), "Shorter.")
        for id in ["T1", "T2"] { try await change(id) { $0.outOfDate = true } }
        expectEqual(HeldText.title(try card("T1")), "Reply to user-b out of date")
        #expect(try !questions.canApply(card("T1")) && !questions.canSend(card("T1")))
        questions.redo(try card("T1"))
        await questions.sending?.value
        questions.redo(try card("T2"))
        await questions.sending?.value
        try expectEqual(reworked, [node("T1"): "Shorter.", node("T2"): nil])
        await end()
    }

    // MARK: - Two places

    // While it's on its way from the panel there's nothing to press here, and a click on what was
    // drawn before that posts nothing.
    @Test func onePostedInThePanelIsNotPostedHere() async throws {
        try await start(["T1"])
        try await ask("T1", Self.reply)
        await load()
        let (panel, before) = (flow(pr), try card("T1"))
        ends = [try node("T1"): .done(pushed: nil)]
        holdsApply = true
        let posting = Task { await panel.apply(before.id) }
        try #require(await gate.waitUntilHolding(1))
        expectEqual(HeldText.says(try card("T1")), "Posting the reply\u{2026}")
        #expect(!questions.canApply(try card("T1")) && questions.held.isEmpty)
        questions.apply(before, click: UserClick())
        await questions.sending?.value
        gate.open()
        await posting.value
        expectEqual(panel.card(before.id)?.phase.isOver, true)
        #expect(questions.about(try node("T1")) == nil)
        questions.apply(before, click: UserClick())
        await questions.sending?.value
        expectEqual(applied.count, 1)
        expectEqual(
            HeldText.says(try card("T1")), ProposalTexts.notNow(.changed))
        await end()
    }

    // Answered or resolved on GitHub meanwhile.
    @Test func oneThatIsDealtWithOnGitHubGoes() async throws {
        try await start(["T1"])
        try await ask("T1", Self.reply)
        await load()
        #expect(try page.staysOpen(node("T1")) && page.nextHeld(.reply) == .item(node("T1")))
        try await change("T1") { $0.thread = .resolved }
        #expect(try !page.staysOpen(node("T1")) && page.nextHeld(.reply) == nil)
        try await change("T1") { $0.thread = .reopened }
        try expectEqual(card("T1").note, ProposalTexts.reopened)
        questions.handleMyself(try card("T1"))
        await questions.sending?.value
        #expect(answers == [[try node("T1"): .handleMyself]] && applied.isEmpty)
        #expect(questions.about(try node("T1")) == nil)
        await end()
    }

    @Test func aBuildThatSendsNothingPostsNothing() async throws {
        try await start(["T1"])
        workspace.links.readsOnly = true
        workspace.links.sendsFixes = false
        try await ask("T1", Self.reply)
        await load()
        try await press("T1")
        questions.revise(try card("T1"))
        questions.handleMyself(try card("T1"))
        await questions.sending?.value
        #expect(try applied.isEmpty && answers.isEmpty && !questions.hasBox(card("T1")))
        await end()
    }

    // MARK: - Where it is

    @Test func oneWithoutACardIsUnderTheStrip() async throws {
        try await start(["T1", "T2"])
        for id in ["T9", "T2", "T1"] { try await ask(id, Self.reply) }
        try await ask("T8")
        page.open(pr)
        #expect(page.strays.isEmpty)
        await page.facts.talkRead?.value
        let gone = CardID.item(try node("T9"))
        try expectEqual(Set(page.strays.map(\.id)), [gone, .item(node("T8"))])
        // Replies and questions each have their own first one.
        #expect(try page.nextHeld(.reply) == gone && page.nextQuestion == .item(node("T8")))
        try expectEqual(page.strayQuestions.map(\.id), [.item(node("T8"))])
        questions.handleMyself(try card("T9"))
        await questions.sending?.value
        try expectEqual(page.nextHeld(.reply), .item(node("T1")))
        await end()
    }

    // The strip and the list both know it as a reply, and a press lands on its box, wherever it is
    // on the page. The Proposals panel stays closed, and the button that posts it doesn't get the
    // keyboard by itself.
    @Test func theStripLeadsToIt() async throws {
        let ids = (1...9).map { "T\($0)" }
        try await start(ids)
        try await ask("T9", Self.reply)
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(
                .mine(.comments, .proposals(proposals: 1, questions: 0))
            ) { $0.replies = 1 })
        let review = workspace.window()
        defer { review.window.close() }
        await load()
        page.section = .files
        expectEqual(page.agentWork?.title, "Reply ready")
        page.run(.replies)
        let targets = { review.window.contentView.map(KeyTargetView.all) ?? [] }
        let height = try #require(review.window.contentView).bounds.height
        await review.settle {
            let places = targets().map { $0.convert($0.bounds, to: nil).midY }
            return places.count == 3 && places.allSatisfy((0..<height).contains)
        }
        #expect(page.section == .overview && targets().count == 3)
        #expect(!(review.window.firstResponder is KeyTargetView))
        #expect(applied.isEmpty)
        await end()
    }
}
