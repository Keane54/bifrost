import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Which conversations are open in Feedback (docs/behaviour/review-window.md, "Conversations").
@Suite("folding what's been said", .testTimeLimit)
@MainActor
struct TalkFoldsTests {
    private let workspace: Workspace
    private var page: ReviewPage { workspace.page }
    private let you = "user-a"

    init() throws {
        workspace = try Workspace()
        workspace.source.list.account = you
    }

    private func date(_ at: Double) -> Date { Workspace.now.addingTimeInterval(at) }

    private func author(_ login: String) -> Author {
        Author(login: login, isBot: login == "helper", association: .member)
    }

    // Who said something in it, one after the other.
    private func thread(_ id: String, _ said: [String], isResolved: Bool = false) throws
        -> FullThread
    {
        let comments = try said.enumerated().map { at, login in
            PRComment(
                id: try #require(NodeID("C\(at)-\(id)")), databaseID: 1, author: author(login),
                body: "Said \(at).", createdAt: date(Double(at)))
        }
        return FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: isResolved, path: "Sources/File1.swift",
                line: 3, comments: comments),
            isOutdated: false, diffHunk: "", viewerCanReply: true, side: .right)
    }

    private func review(_ id: String, _ state: ReviewState, _ text: String) throws -> PRReview {
        PRReview(
            id: try #require(NodeID(id)), databaseID: 1, author: author("user-b"), state: state,
            body: text, submittedAt: date(5), commit: nil)
    }

    private func load(isYours: Bool) async throws {
        var row = try Workspace.row(1)
        row.isYours = isYours
        workspace.source.list.queue = PRQueue([row])
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        page.talkFolds.start(page.pr)
    }

    private var open: Set<String> {
        let agents = page.agentCards
        let items = page.talkItems(page.talkCards, agents)
        return Set(items.filter { !page.isFolded($0, agents) }.map(\.id))
    }

    @Test(arguments: [true, false]) func newOnesStartOpen(_ isYours: Bool) async throws {
        workspace.talk.threads = [
            try thread("Theirs", ["user-b"]), try thread("Answered", ["user-b", you]),
            try thread("Again", [you, "user-b", "helper"]), try thread("Bot", ["helper"]),
            try thread("Done", [you, "user-b"], isResolved: true),
        ]
        workspace.talk.reviews = [
            try review("Approves", .approved, ""), try review("Likes", .approved, "Nice."),
            try review("Asks", .changesRequested, "Not yet."),
        ]
        workspace.talk.comments = [
            PRComment(
                id: try #require(NodeID("Before")), databaseID: 2, author: author("user-b"),
                body: "Why?", createdAt: date(1)),
            PRComment(
                id: try #require(NodeID("Yours")), databaseID: 3, author: author(you),
                body: "Because.", createdAt: date(2)),
        ]
        try await load(isYours: isYours)
        let items = page.talkItems(page.talkCards, page.agentCards)
        expectEqual(
            Set(items.map(\.id)),
            ["Theirs", "Answered", "Again", "Bot", "Likes", "Asks", "Before", "Yours"])
        expectEqual(open, isYours ? ["Theirs", "Again", "Asks"] : ["Again"])
    }

    // Answering one doesn't shut it, and something new in another opens that. While you're typing
    // everything stays where it is.
    @Test func oneStaysOpenAndSomethingNewOpensAnother() async throws {
        workspace.talk.threads = [
            try thread("T1", ["user-b"]), try thread("T2", ["user-b", you]),
            try thread("T3", ["user-b", you]),
        ]
        try await load(isYours: true)
        expectEqual(open, ["T1"])
        workspace.talk.threads = [
            try thread("T1", ["user-b", you]), try thread("T2", ["user-b", you, "user-b"]),
            try thread("T3", ["user-b", you]),
        ]
        await workspace.poll()
        expectEqual(open, ["T1", "T2"])
        let id = try #require(NodeID("T1"))
        page.writing.reply(to: id)
        workspace.talk.threads[2] = try thread("T3", ["user-b", you, "user-b"])
        await workspace.poll()
        expectEqual(open, ["T1", "T2"])
        let reply = try #require(page.writing.reply(in: id)?.id)
        page.writing.close(reply)
        expectEqual(open, ["T1", "T2", "T3"])
    }

    // What waits for you is at the top and what's resolved at the end, for J and K and for M as
    // well. A box you're typing in stays where it is.
    @Test func whatIsNewComesFirst() async throws {
        let (new, seen) = (["user-b"], ["user-b", you])
        workspace.talk.threads = [
            try thread("D", seen), try thread("C", seen, isResolved: true), try thread("B", new),
            try thread("A", new),
        ]
        try await load(isYours: true)
        page.talkFolds.showsAll = true
        func order() -> [String] { page.talkItems(page.talkCards, page.agentCards).map(\.id) }
        expectEqual(order(), ["B", "A", "D", "C"])
        expectEqual(page.talkOrder.map(\.text), order())
        let stops = page.walk.stops.map(\.card.text)
        expectEqual(stops, ["B", "A", "D"].map { "conversation:\($0)" })
        let id = try #require(NodeID("A"))
        page.writing.reply(to: id)
        workspace.talk.threads[0] = try thread("D", seen + new)
        workspace.talk.threads.append(try thread("E", new))
        await workspace.poll()
        expectEqual(order(), ["B", "A", "D", "C", "E"])
        page.writing.close(try #require(page.writing.reply(in: id)?.id))
        expectEqual(order(), ["E", "D", "B", "A", "C"])
    }

    private func press(_ name: String, in host: NSView) {
        _ = host.element(name)?.accessibilityPerformPress?()
    }

    // The resolved ones aren't among those, and a comment on the whole pull request is.
    @Test func theHeadingCountsTheCardsAndHasHuginn() async throws {
        workspace.talk.threads = [
            try thread("T1", ["user-b"]), try thread("T2", ["user-b", you]),
            try thread("T3", ["user-b"], isResolved: true),
        ]
        workspace.talk.comments = [
            PRComment(
                id: try #require(NodeID("Whole")), databaseID: 2, author: author("user-b"),
                body: "Why?", createdAt: date(1))
        ]
        try await load(isYours: true)
        let window = hosted(TalksView(page: page), NSSize(width: 800, height: 1600))
        defer { window.close() }
        let host = try #require(window.contentView)
        await waitUntil { host.element("3 open") != nil }
        page.talkFolds.showsAll = true
        await waitUntil { host.element("Resolved") != nil }
        #expect(host.element("3 open") != nil)
        // Only while there's something to hand over.
        let address = "Address with Huginn"
        #expect(host.element(address) == nil)
        let state = RowState.mine(.comments, .waiting)
        workspace.source.agent = AgentFacts(row: try AgentWorkTests.row(state, waiting: 2))
        await waitUntil { host.element(address) != nil }
        press(address, in: host)
        workspace.source.agent = AgentFacts(row: try AgentWorkTests.row(state, copilot: 2))
        await waitUntil { page.agentWork?.naming.hasComments == false }
        await waitUntil { host.element(address) != nil }
        press(address, in: host)
        let pr = try Workspace.key(1)
        expectEqual(workspace.commands, [.handleNow(pr), .handleCopilot(pr)])
        workspace.source.agent = AgentFacts(row: try AgentWorkTests.row(state))
        await waitUntil { host.element(address) == nil }
    }

    // Each has texts to lay out, so they don't all open in one go.
    @Test func unfoldAllGoesAFewAtATime() async throws {
        workspace.talk.threads = try (0..<15).map { try thread("T\($0)", ["user-b", you]) }
        try await load(isYours: true)
        let parts = page.talkItems(page.talkCards, page.agentCards).map(\.fold)
        page.talkFolds.foldAll(parts, false)
        expectEqual(open.count, TalkFolds.step)
        page.talkFolds.openMore()
        page.talkFolds.openMore()
        #expect(open.count == 15 && page.talkFolds.opening.isEmpty)
        page.talkFolds.foldAll(parts, true)
        #expect(open.isEmpty)
        // The ones that are drawn first are only as many as they have to be.
        let items = page.talkItems(page.talkCards, page.agentCards)
        let drawn = DrawnItems(items, most: 6) { $0.id != items[0].id }
        #expect(drawn.items.count == 5 && !drawn.isAll)
        #expect(DrawnItems(items, most: .max) { _ in false }.isAll)
    }

    @Test func withNothingAtAllItSaysSo() async throws {
        #expect(!page.hasNoFeedback)
        try await load(isYours: true)
        #expect(page.hasNoFeedback)
        workspace.talk.reviews = [try review("Approves", .approved, "")]
        await workspace.poll()
        #expect(page.hasNoFeedback)
        // What's wrong with your draft is said under the bar, and the page has nothing for it.
        workspace.source.trouble = .unsaved
        #expect(page.writing.trouble != nil && page.hasNoFeedback)
        workspace.source.trouble = nil
        workspace.review.notes = [PrivateNote(anchor: nil, text: "Ask about it.")]
        #expect(!page.hasNoFeedback && page.wholeNotes.count == 1)
        workspace.review.notes = []
        workspace.review.draft.summary = "Fine."
        #expect(!page.hasNoFeedback)
    }
}
