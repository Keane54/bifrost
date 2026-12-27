import AppKit
import BifrostFoundation
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostReviewsUI

// Answering the agent in the review window (docs/behaviour/review-window.md, "Answering the
// agent"). What the rounds do with an answer is in RequestJourneyTests.
@Suite("answering the agent in a review", .testTimeLimit)
@MainActor
final class ReviewQuestionsTests: AgentCardsFixture {
    private static let choices = [
        Choice(label: "The first two names and a count", suggested: true),
        Choice(label: "Every name, over several lines", suggested: false),
        Choice(label: "Only how many failed", suggested: false),
    ]

    // MARK: - Each way to answer

    // A click sends it, and another flow of the pull request shows the same.
    @Test func aPickIsAnsweredInBothPlaces() async throws {
        try talk(["T1"])
        try await ask("T1", .choices(Self.choices))
        await load()
        let other = flow(pr)
        #expect(other.cards.map(\.phase) == [.ready] && questions.open.count == 1)
        questions.pick(1, try card("T1"))
        await questions.sending?.value
        expectEqual(answers, [[try node("T1"): .text("Every name, over several lines")]])
        #expect(try card("T1").phase == .working && questions.open.isEmpty)
        expectEqual(other.cards.map(\.phase), [.working])
        // A second click has nothing to send.
        questions.pick(0, try card("T1"))
        await questions.sending?.value
        expectEqual(answers.count, 1)
        await end()
    }

    @Test func aPickElsewhereIsAnsweredHereToo() async throws {
        try talk(["T1", "T2"])
        try await ask("T1", .choices(Self.choices))
        try await ask("T2")
        await load()
        let other = flow(pr)
        await other.pick(.item(try node("T1")), index: 0)
        #expect(try card("T1").phase == .working && card("T2").phase == .ready)
        await other.handleMyself(.item(try node("T2")))
        #expect(page.agentCards.about[try node("T2")] == nil)
        await end()
    }

    @Test func youCanSaySomethingElse() async throws {
        try talk(["T1"])
        try await ask("T1", .choices(Self.choices))
        await load()
        #expect(!questions.hasBox(try card("T1")))
        questions.somethingElse(try card("T1"))
        let id = CardID.item(try node("T1"))
        #expect(try questions.hasBox(card("T1")) && questions.focus == id)
        questions.type(try card("T1"), "Three names.")
        questions.cancel(try card("T1"))
        #expect(try !questions.hasBox(card("T1")) && questions.text(card("T1")).isEmpty)
        questions.somethingElse(try card("T1"))
        #expect(!questions.canSend(try card("T1")))
        questions.type(try card("T1"), "Three names.")
        questions.send(try card("T1"))
        await questions.sending?.value
        expectEqual(answers, [[try node("T1"): .text("Three names.")]])
        try expectEqual(card("T1").phase, .working)
        await end()
    }

    @Test func aPlainQuestionHasABox() async throws {
        try talk(["T1", "T2"])
        try await ask("T1")
        try await ask("T2")
        await load()
        questions.type(try card("T1"), "  ")
        #expect(try questions.hasBox(card("T1")) && !questions.canSend(card("T1")))
        questions.type(try card("T1"), "Yes.")
        questions.send(try card("T1"))
        await questions.sending?.value
        questions.handleMyself(try card("T2"))
        await questions.sending?.value
        expectEqual(answers, [[try node("T1"): .text("Yes.")], [try node("T2"): .handleMyself]])
        #expect(page.agentCards.about[try node("T2")] == nil)
        await end()
    }

    @Test func oneThatCouldNotBeSentKeepsItsText() async throws {
        try talk(["T1"])
        try await ask("T1")
        await load()
        refuses = true
        questions.type(try card("T1"), "Yes.")
        questions.send(try card("T1"))
        await questions.sending?.value
        try expectEqual(card("T1").phase.text, "Couldn't send this. Try again.")
        #expect(try questions.text(card("T1")) == "Yes." && questions.canSend(card("T1")))
        refuses = false
        questions.send(try card("T1"))
        await questions.sending?.value
        expectEqual(answers, [[try node("T1"): .text("Yes.")]])
        await end()
    }

    // A build that starts no agent has the question, and nothing in it can be pressed.
    @Test func aBuildWithoutAnAgentTakesNoAnswer() async throws {
        workspace.links.readsOnly = true
        try talk(["T1"])
        try await ask("T1", .choices(Self.choices))
        await load()
        questions.pick(0, try card("T1"))
        questions.handleMyself(try card("T1"))
        await questions.sending?.value
        #expect(answers.isEmpty && questions.open.count == 1)
        await end()
    }

    // MARK: - Where it is

    @Test func whatYouHaveTypedIsThereWhenYouComeBack() async throws {
        try talk(["T1", "T2"])
        try await ask("T1", .choices(Self.choices))
        try await ask("T2")
        await load()
        questions.somethingElse(try card("T1"))
        questions.type(try card("T1"), "Three na")
        questions.type(try card("T2"), "Ye")
        await workspace.poll()
        page.open(try Workspace.key(2))
        #expect(questions.all.isEmpty && questions.focus == nil)
        await load()
        #expect(questions.hasBox(try card("T1")))
        expectEqual(questions.text(try card("T1")), "Three na")
        expectEqual(questions.text(try card("T2")), "Ye")
        await end()
    }

    // The window closes and opens again, which is a page of its own. The question about the checks
    // has it too.
    @Test func whatYouHaveTypedIsThereInTheNextWindow() async throws {
        try talk(["T1", "T2", "T3"])
        try await ask("T1", .choices(Self.choices))
        try await ask("T2")
        try await ask("T3", .reply("It's on purpose."))
        checks = OpenCIQuestion(
            question: CIQuestion(
                text: "Which job?", head: workspace.head.read.head, jobs: ["test"],
                at: Workspace.now, byClaude: true), failedJobs: ["test"])
        await load()
        questions.revise(try card("T3"))
        questions.type(try card("T3"), "Short")
        questions.type(try #require(page.strayQuestions.first), "The fi")
        questions.somethingElse(try card("T1"))
        questions.type(try card("T1"), "Three na")
        questions.type(try card("T2"), "Ye")
        page.stop()
        let next = ReviewPage(
            links: workspace.links, clock: workspace.clock, now: { Workspace.now }, zone: .gmt)
        next.open(pr)
        _ = try? await next.facts.headRead?.value
        await next.facts.talkRead?.value
        let first = try #require(next.agentCards.about[try node("T1")])
        let second = try #require(next.agentCards.about[try node("T2")])
        #expect(next.questions.hasBox(first) && next.questions.text(first) == "Three na")
        expectEqual(next.questions.text(second), "Ye")
        let reply = try #require(next.agentCards.about[try node("T3")])
        #expect(next.questions.hasBox(reply) && next.questions.text(reply) == "Short")
        expectEqual(next.strayQuestions.map(next.questions.text), ["The fi"])
        next.stop()
        await end()
    }

    // Until the conversations are there nobody knows which card it belongs in.
    @Test func oneWithoutACardIsUnderHuginns() async throws {
        try talk(["T1", "T2"])
        for id in ["T9", "T2", "T1"] { try await ask(id) }
        checks = OpenCIQuestion(
            question: CIQuestion(
                text: "Which job?", head: workspace.head.read.head, jobs: ["test"],
                at: Workspace.now, byClaude: true), failedJobs: ["test"])
        page.open(pr)
        expectEqual(page.strayQuestions.map(\.id), [.ci])
        await page.facts.talkRead?.value
        let gone = CardID.item(try node("T9"))
        expectEqual(page.strayQuestions.map(\.id), [.ci, gone])

        // The strays come first, and then it's the order of the page.
        expectEqual(page.nextQuestion, .ci)
        questions.type(try #require(questions.all.first), "The first.")
        questions.send(try #require(questions.all.first))
        await questions.sending?.value
        expectEqual(checksAnswers, [.text("The first.")])
        expectEqual(page.nextQuestion, gone)
        questions.handleMyself(try card("T9"))
        await questions.sending?.value
        #expect(try page.nextQuestion == .item(node("T1")) && page.strayQuestions.isEmpty)
        await end()
    }

    private func folded(_ card: TalkCard) -> [Bool] {
        let agents = page.agentCards
        return card.talks.map { page.isFolded(TalkItem($0), agents) }
    }
    private func shown(_ card: TalkCard) -> [Bool] {
        let agents = page.agentCards
        return card.talks.map { page.shows($0, agents) }
    }

    // Its card stays open for it. One you've answered goes back to how you had left it.
    @Test func aQuestionKeepsItsConversationOpen() async throws {
        try talk(["T1", "T2"], resolved: true)
        await load()
        let ids = try [node("T1"), node("T2")]
        page.talkFolds.fold(.talk(ids[1]), true)
        let card = try #require(page.talkCards.first)
        #expect(folded(card) == [true, true] && shown(card) == [false, false])
        try await ask("T2")
        #expect(folded(card) == [true, false] && shown(card) == [false, true])
        expectEqual(page.talkOrder, [ids[1]])
        questions.handleMyself(try self.card("T2"))
        await questions.sending?.value
        #expect(folded(card) == [true, true] && shown(card) == [false, false])
        await end()
    }

    // What a row or an alert opens: the first question or reply, once the page knows which one that
    // is, and after those what's unused. Moving on drops it.
    @Test func theRowLeadsToTheFirstOfThem() async throws {
        let reply = Ask.reply("Done.")
        try talk(["T1", "T2", "T3"])
        try await ask("T1", reply)
        try await ask("T3")
        try await ask("T2")
        page.open(pr)
        page.showProposals()
        #expect(page.section == .feedback && page.goal == nil)
        await page.facts.talkRead?.value
        try expectEqual(page.goal, .held(.item(node("T2"))))
        page.section = .files
        #expect(page.goal == nil)
        for id in ["T2", "T3"] {
            questions.handleMyself(try card(id))
            await questions.sending?.value
        }
        page.showProposals()
        try expectEqual(page.goal, .held(.item(node("T1"))))
        #expect(questions.focus == nil)
        try await change("T1") { $0.thread = .resolved }
        page.showProposals()
        expectEqual(page.goal, .unused)
        questions.clear(try #require(questions.unused.first))
        await questions.sending?.value
        page.section = .overview
        page.showProposals()
        #expect(page.goal == nil)
        await end()
    }

    // MARK: - In the window

    // Answer goes to the question, wherever you are, and from there it's all by keyboard.
    @Test func answerGivesTheFirstChoiceTheKeyboard() async throws {
        try talk(["T1"])
        try await ask("T1", .choices(Self.choices))
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(
                .mine(.comments, .proposals(proposals: 1, questions: 0))
            ) { $0.choices = 1 })
        let review = workspace.window()
        defer { review.window.close() }
        await load()
        page.section = .files
        let target = { review.window.firstResponder as? KeyTargetView }
        page.run(.item(.answerClaude))
        await review.settle { target() != nil && self.questions.focus == nil }
        expectEqual(page.section, .feedback)
        let first = try #require(target())
        try review.press("Tab")
        let second = try #require(target())
        #expect(second !== first)
        try review.press("Tab", [.shift])
        #expect(target() === first)
        // It goes round, over Something else and Dismiss. Huginn's card has none of them here.
        let all = try #require(review.window.contentView.map(KeyTargetView.all))
        expectEqual(all.count, 5)
        for _ in all { try review.press("Tab") }
        #expect(target() === first)
        try review.press("Escape")
        #expect(target() == nil)
        for _ in 0..<2 { try review.press("Tab") }
        #expect(target() === all[1])
        try review.press("Enter", isRepeat: true)
        #expect(questions.sending == nil)
        try review.press("Enter")
        await questions.sending?.value
        expectEqual(answers, [[try node("T1"): .text("Every name, over several lines")]])
        await end()
    }

    // The one question there is, and nothing in the conversations is about it, so Answer goes to
    // the card. Its box stays while you type, whatever comes in.
    @Test func theOnlyQuestionIsAnsweredInTheCard() async throws {
        try talk(["T1"])
        try await ask("T9", .choices(Self.choices))
        let agent = AgentFacts(
            row: try AgentWorkTests.row(
                .mine(.comments, .proposals(proposals: 1, questions: 0))
            ) { $0.choices = 1 })
        workspace.source.agent = agent
        let review = workspace.window()
        defer { review.window.close() }
        await load()
        let id = CardID.item(try node("T9"))
        #expect(page.cardQuestion == id && page.place(of: id) == HuginnCard.place)
        page.run(.item(.answerClaude))
        await review.settle {
            review.window.firstResponder is KeyTargetView && self.questions.focus == nil
        }
        // Three choices and Something else, and only there.
        let targets = { review.window.contentView.map(KeyTargetView.all) ?? [] }
        #expect(page.section == .feedback && targets().count == 4)
        try review.press("Tab", [.shift])
        try review.press("Enter")
        let box = { review.window.firstResponder as? WritingTextView }
        await review.settle { box() != nil && self.questions.focus == nil }
        let text = try #require(box())
        text.insertText("Three", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await ask("T1")
        workspace.source.agent?.row?.choices = 2
        try await Task.sleep(for: .milliseconds(20))
        await review.settle { self.page.strayQuestions.count == 1 }
        #expect(box() === text && text.string == "Three" && page.cardQuestion == id)
        questions.cancel(try card("T9"))
        #expect(page.cardQuestion == nil)
        await end()
    }

    // With a box open that's where you go on, and Cmd+Return sends it.
    @Test func answerGivesTheBoxTheKeyboard() async throws {
        try talk(["T1"])
        try await ask("T1", .choices(Self.choices))
        let review = workspace.window()
        defer { review.window.close() }
        await load()
        questions.somethingElse(try card("T1"))
        questions.type(try card("T1"), "Three")
        page.section = .files
        page.answer()
        let box = { review.window.firstResponder as? WritingTextView }
        await review.settle { box()?.string == "Three" && self.questions.focus == nil }
        let text = try #require(box())
        text.insertText(" names.", replacementRange: NSRange(location: NSNotFound, length: 0))
        let send = try #require(
            USKeyboard.keyEvent(
                down: true, id: "Enter", mods: [.meta], isRepeat: false, window: review.window))
        #expect(text.performKeyEquivalent(with: send))
        await questions.sending?.value
        expectEqual(answers, [[try node("T1"): .text("Three names.")]])
        await end()
    }
}
