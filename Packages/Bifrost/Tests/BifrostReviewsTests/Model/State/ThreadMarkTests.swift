// What a good poll leaves on a question about its conversation (docs/behaviour/reviews.md,
// "Finished on GitHub"): only GitHub's own word changes it, and it lasts over a restart.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the mark of a finished conversation", .testTimeLimit)
struct ThreadMarkTests {
    private static let pr = "owner-a/repo-a#1"

    private static func question(_ ask: Ask = .reply("It's needed."), mark: ThreadMark? = nil)
        -> Question
    {
        Question(
            text: "Fix it.", ask: ask, place: "src/a.swift line 4", at: Rows.at(-30),
            seenUntil: Rows.at(-120), thread: mark)
    }

    private static func state(_ questions: [String: Question]) throws -> ReviewsState {
        var state = Rows.turnedOn()
        state.account = Rows.viewer
        var prState = PRState()
        for (id, question) in questions { prState.questions[try Rows.node(id)] = question }
        state.prs[try Rows.key(pr)] = prState
        return state
    }

    private static func threads(_ said: [String: Bool?]) throws -> [PRThread] {
        try said.map { try Rows.thread($0.key, by: Rows.person("user-b"), resolved: $0.value) }
    }

    private static func poll(
        _ state: inout ReviewsState, _ said: [String: Bool?], cut: Bool = false
    ) throws {
        let mine = try Rows.pull(pr, threads: try threads(said), cutThreads: cut)
        state.recordPoll(Rows.answer(mine: [mine]), now: Rows.now)
    }

    private static func mark(_ state: ReviewsState, _ id: String) throws -> ThreadMark? {
        state.prs[try Rows.key(pr)]?.questions[try Rows.node(id)]?.thread
    }

    // Nothing of the proposal changes but the mark, also when the list around it is cut.
    @Test(arguments: [false, true]) func aResolvedThreadMakesItsProposalQuiet(_ cut: Bool) throws {
        var state = try Self.state(["PRRT_1": Self.question()])
        try Self.poll(&state, ["PRRT_1": true], cut: cut)
        expectEqual(
            state.prs[try Rows.key(Self.pr)]?.questions,
            [try Rows.node("PRRT_1"): Self.question(mark: .resolved)])
    }

    // Only a conversation can be resolved, so GitHub isn't asked about a PR comment.
    @Test func aPRCommentWaitsForNoConversation() throws {
        var state = PRState()
        state.questions[try Rows.node("PRRT_1")] = Self.question()
        var comment = Self.question()
        comment.kind = .comment
        state.questions[try Rows.node("IC_1")] = comment
        expectEqual(state.unresolvedItems, [try Rows.node("PRRT_1")])
    }

    // An answer that doesn't list a conversation, or doesn't say whether it's resolved, changes
    // nothing: a pending one stays pending and a quiet one quiet.
    @Test func anAnswerThatDoesntSayChangesNothing() throws {
        let before = try Self.state([
            "PRRT_1": Self.question(), "PRRT_2": Self.question(mark: .resolved),
            "PRRT_3": Self.question(mark: .reopened), "PRRT_4": Self.question(mark: .broughtBack),
        ])
        var state = before
        try Self.poll(&state, [:], cut: true)
        expectEqual(state, before)
        try Self.poll(&state, [:])
        expectEqual(state, before)
        try Self.poll(
            &state, ["PRRT_1": Bool?.none, "PRRT_2": nil, "PRRT_3": nil, "PRRT_4": nil])
        expectEqual(state, before)
    }

    // Each mark with what GitHub says next. A brought back proposal stays the user's choice while
    // the conversation is resolved, and is an ordinary one once it's open.
    @Test(arguments: [
        (ThreadMark?.none, true, ThreadMark?.some(.resolved)), (nil, false, nil),
        (.resolved, true, .resolved), (.resolved, false, .reopened),
        (.reopened, true, .resolved), (.reopened, false, .reopened),
        (.broughtBack, true, .broughtBack), (.broughtBack, false, nil),
    ])
    func gitHubsNextWordMovesTheMark(_ from: ThreadMark?, _ said: Bool, _ to: ThreadMark?) throws {
        var state = try Self.state(["PRRT_1": Self.question(mark: from)])
        try Self.poll(&state, ["PRRT_1": said])
        try expectEqual(Self.mark(state, "PRRT_1"), to)
    }

    // A new head, a rewritten branch or a reply of the user says nothing about the conversation.
    @Test func aPushOrAReplyIsNotProof() throws {
        var state = try Self.state(["PRRT_1": Self.question()])
        let reply = try Rows.comment("PRRC_1", by: Rows.person(Rows.viewer), at: Rows.at(-1))
        var mine = try Rows.pull(
            Self.pr,
            threads: [try Rows.thread("PRRT_1", by: Rows.person("user-b"), replies: [reply])])
        mine.headSHA = String(repeating: "c", count: 40)
        state.recordPoll(Rows.answer(mine: [mine]), now: Rows.now)
        #expect(try Self.mark(state, "PRRT_1") == nil)
    }

    // The mark is in the file, so a start before any poll knows it. A form Bifrost can't read is
    // no mark, and the question stays.
    @Test func theMarkLastsOverARestart() throws {
        for mark in [ThreadMark?.none, .resolved, .reopened, .broughtBack] {
            var dropped = DroppedFields()
            let question = Self.question(mark: mark)
            expectEqual(Question(stored: question.stored, dropped: &dropped), question)
            #expect(dropped.names.isEmpty)
        }
        guard case .object(var fields) = Self.question(mark: .resolved).stored else {
            Issue.record("A question is stored as an object.")
            return
        }
        fields["thread"] = "finished"
        var dropped = DroppedFields()
        expectEqual(Question(stored: .object(fields), dropped: &dropped), Self.question())
        #expect(!dropped.names.isEmpty)
    }
}
