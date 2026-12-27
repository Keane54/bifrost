import AppKit
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Huginn's card on Overview and on Feedback (docs/behaviour/review-window.md, "Huginn's card").
// What it says when is in AgentWorkTests.
@Suite("Huginn's card", .testTimeLimit)
@MainActor
final class HuginnCardTests: AgentCardsFixture {
    private func agent(
        proposals: Int, questions: Int, _ change: (inout ReviewRow) -> Void = { _ in }
    ) throws {
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(
                .mine(.comments, .proposals(proposals: proposals, questions: questions)), change))
    }

    private func change(_ letter: String, for owner: String, _ message: String) throws -> Ask {
        .change(
            HeldChange(
                owner: try node(owner),
                commit: try #require(CommitID(String(repeating: letter, count: 40))),
                base: try #require(CommitID(String(repeating: "a", count: 40))),
                message: message, paths: ["a.txt"],
                stat: DiffStat(files: 1, added: 1, removed: 1)))
    }

    private func press(_ name: String, in window: NSWindow) {
        let button = window.contentView?.elements(name).first {
            ($0.accessibilityRole?() ?? nil) == .button
        }
        expectEqual(button?.accessibilityPerformPress?(), true)
    }

    // SwiftUI only gives a menu its name as help.
    private func menus(in window: NSWindow) -> Int? {
        window.contentView?.elements { ($0.accessibilityHelp?() ?? nil) == "More for Huginn" }
            .count
    }

    private func has(_ name: String, in window: NSWindow) -> Bool {
        window.contentView?.element(name) != nil
    }

    // Also one there's nothing to type for, or you'd never get rid of it.
    @Test func aQuestionCanAlwaysBeDismissed() async throws {
        checks = OpenCIQuestion(
            question: CIQuestion(
                text: "The round stopped.", head: workspace.head.read.head, jobs: ["test"],
                at: Workspace.now, byClaude: false, step: .again), failedJobs: ["test"])
        try agent(proposals: 0, questions: 1)
        await load()
        let size = NSSize(width: 800, height: 500)
        let (card, menu) = (
            hosted(HuginnCard(page: page), size), hosted(HuginnMenuItems(page: page), size)
        )
        defer { [card, menu].forEach { $0.close() } }
        await waitUntil { has("Try again", in: card) && has("Dismiss question", in: menu) }
        press("Dismiss question", in: menu)
        await questions.sending?.value
        expectEqual(checksAnswers, [.handleMyself])
        await end()
    }

    @Test func eachFixHasItsOwnView() async throws {
        workspace.links.sendsFixes = true
        try talk(["T1", "T2"])
        try await ask("T1", try change("1", for: "T1", "fix: one"))
        try await ask("T2", try change("2", for: "T2", "fix: two"))
        try agent(proposals: 2, questions: 0)
        await load()
        let card = hosted(HuginnCard(page: page), NSSize(width: 800, height: 700))
        defer { card.close() }
        await waitUntil { has("fix: one", in: card) && has("fix: two", in: card) }
        // One that's in your draft doesn't stand in the way of the next.
        let first = try #require(page.fixes.all.first)
        page.writing.add(
            DraftFix(id: first.change.owner, commit: first.change.commit), answering: [])
        page.run(.fixes)
        let second = CardID.item(try node("T2"))
        expectEqual(page.fixes.openID, second)
        page.closePage()
        await waitUntil { has("Fix in your draft", in: card) }
        press("View fix: two", in: card)
        await waitUntil { has("Close fix", in: card) }
        #expect(page.fixes.cardID == second && !has("fix: one", in: card))
        press("Close fix", in: card)
        await waitUntil { has("fix: one", in: card) && has("fix: two", in: card) }
        await end()
    }

    // The conversation has its box and what went wrong, so there's one of each on the page.
    @Test func onFeedbackTheConversationHasTheQuestion() async throws {
        try talk(["T1"])
        let choices = ["Two", "Three"].map { Choice(label: $0, suggested: $0 == "Two") }
        try await ask("T1", .choices(choices))
        try agent(proposals: 1, questions: 0) { $0.choices = 1 }
        let size = NSSize(width: 800, height: 500)
        page.open(pr)
        let overview = hosted(HuginnCard(page: page), size)
        let feedback = hosted(HuginnCard(page: page, section: .feedback), size)
        defer { [overview, feedback].forEach { $0.close() } }
        await waitUntil { has("Something else", in: overview) && has("Answer", in: feedback) }
        #expect(!has("Something else", in: feedback))
        // The way there waits until it's on the page.
        press("Answer", in: feedback)
        #expect(page.section == .feedback && page.goal == nil)
        await page.facts.talkRead?.value
        let id = CardID.item(try node("T1"))
        #expect(page.goal != nil && page.questions.wantsFocus(id, inCard: false))
        refuses = true
        questions.pick(1, try card("T1"))
        await questions.sending?.value
        let why = try #require(card("T1").phase.text)
        await waitUntil { has(why, in: overview) }
        #expect(!has(why, in: feedback) && !has("Something else", in: feedback))
        await end()
    }

    @Test func aPageHasOneMenu() async throws {
        checks = OpenCIQuestion(
            question: CIQuestion(
                text: "Which job?", head: workspace.head.read.head, jobs: ["test"],
                at: Workspace.now, byClaude: true), failedJobs: ["test"])
        try agent(proposals: 0, questions: 1)
        workspace.review.keep(try AgentWorkTests.run("a", findings: 1))
        await load()
        let size = NSSize(width: 800, height: 900)
        let feedback = hosted(
            VStack {
                HuginnCard(page: page, section: .feedback)
                FindingsView(page: page)
            }, size)
        let overview = hosted(HuginnCard(page: page), size)
        defer { [overview, feedback].forEach { $0.close() } }
        await waitUntil {
            has("Huginn: Request changes", in: feedback) && has("Which job?", in: feedback)
        }
        expectEqual(menus(in: feedback), 1)
        expectEqual(menus(in: overview), 1)
        await end()
    }
}

// SwiftUI only makes the items of a menu once it's open, which a test can't do, so they're here by
// themselves.
struct HuginnMenuItems: View {
    let page: ReviewPage

    var body: some View {
        VStack {
            if let work = page.agentWork {
                HuginnMenu(work: work, need: work.needsYou, page: page)
            }
        }
    }
}
