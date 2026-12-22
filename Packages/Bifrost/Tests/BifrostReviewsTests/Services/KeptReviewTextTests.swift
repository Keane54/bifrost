// What you type in the Review panel over a close, a quit, a crash and a push, and an unsure Comment
// over a restart (docs/behaviour/reviews.md, "What's saved of your review"). The restart closes the
// store and opens the same folder with new services. No test reaches GitHub.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the text you typed in the Review panel", .testTimeLimit)
struct KeptReviewTextTests {
    private let comments = [
        DraftRead.Comment(
            id: NodeID("PRRC_a")!, path: "src/a.swift", line: 11, hunk: "+ a", body: "Use <."),
        DraftRead.Comment(id: NodeID("PRRC_b")!, path: "src/b.swift", line: 3, body: "Mine."),
    ]

    private func refusal(_ work: () async throws(DraftRefusal) -> Void) async -> DraftRefusal? {
        do throws(DraftRefusal) {
            try await work()
            return nil
        } catch {
            return error
        }
    }

    private func refusal(_ work: () async throws(FindingsRefusal) -> Void) async
        -> FindingsRefusal?
    {
        do throws(FindingsRefusal) {
            try await work()
            return nil
        } catch {
            return error
        }
    }

    // Edits of the summary and a comment, and a removed comment, are there after a close and after
    // a quit, and nothing goes to GitHub until the click that sends them.
    @Test func editsOfADraftSurviveACloseAndAQuit() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.comment))
        f.answerFresh()
        f.answerDraft(body: "Claude's.", comments: comments)
        let flow = f.draftFlow()
        try await flow.open(f.pr)
        flow.summary = "My summary."
        flow.comments[0].text = "Use <= here."
        flow.comments[1].removed = true
        func check(_ flow: DraftFlow) {
            #expect(flow.summary == "My summary.")
            #expect(flow.comments.map(\.text) == ["Use <= here.", "Mine."])
            #expect(flow.comments.map(\.removed) == [false, true])
            #expect(flow.comments.first?.hunk == ["+ a"])
        }
        let again = f.draftFlow()
        try await again.open(f.pr)
        check(again)
        let next = try await f.restart()
        next.answerFresh()
        next.answerDraft(body: "Claude's.", comments: comments)
        await next.pollAnswered()
        let restored = next.draftFlow()
        try await restored.open(next.pr)
        check(restored)
        #expect(f.written.isEmpty && next.written.isEmpty)
        await next.end()
    }

    // The draft changed on GitHub while the panel was closed. A send compares it with the draft you
    // typed on, so it's refused, also after a restart, and your text is still there. Loading the
    // new draft sets your text aside, where it can be read.
    @Test func aDraftThatChangedWhileClosedIsNeverWrittenOver() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.comment))
        f.answerFresh()
        f.answerDraft(body: "Claude's.", comments: comments)
        let flow = f.draftFlow()
        try await flow.open(f.pr)
        flow.comments[0].text = "Use <= here."
        let next = try await f.restart()
        next.answerFresh()
        for (body, changed) in [
            ("Changed on GitHub.", comments),
            ("Claude's.", [comments[0]]),
            ("Claude's.", [comments[1]]),
        ] {
            next.answerDraft(body: body, comments: changed)
            let restored = next.draftFlow()
            try await restored.open(next.pr)
            #expect(restored.comments.contains { $0.text == "Use <= here." })
            #expect(
                await refusal { () async throws(DraftRefusal) in
                    try await restored.send(.comment, click: UserClick())
                } == .edited)
            #expect(restored.comments.contains { $0.text == "Use <= here." })
        }
        #expect(next.written.isEmpty)
        let restored = next.draftFlow()
        try await restored.open(next.pr)
        try await restored.startAgain()
        #expect(restored.comments.map(\.text) == ["Mine."] && restored.summary == "Claude's.")
        #expect(next.store.files[next.pr].earlier == ["src/a.swift line 11\nUse <= here."])
        #expect(next.store.files[next.pr].typed == nil)
        await next.end()
    }

    // A later draft isn't the one you typed on, so your text is set aside and never goes into it.
    // Discard draft drops your edits with the draft, and Approve instead keeps them to read.
    @Test func textOfADraftThatWentIsSetAside() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.comment))
        f.answerFresh()
        f.answerDraft(body: "Claude's.", comments: comments)
        var flow = f.draftFlow()
        try await flow.open(f.pr)
        flow.summary = "My summary."
        await f.setMark(f.findingsMark())
        let findings = f.findingsFlow()
        try findings.open(f.pr)
        #expect(findings.summary.isEmpty)
        #expect(f.store.files[f.pr].earlier == ["My summary."] && f.store.files[f.pr].typed == nil)
        let discard = GitHubWrite.discardDraft(
            review: try ReviewData.node(FlowFixture.claudeReview), click: UserClick())
        f.answerWrite(discard)
        for approve in [false, true] {
            await f.setMark(try f.mark(.comment))
            f.answerFresh()
            flow = f.draftFlow()
            try await flow.open(f.pr)
            flow.summary = "Second."
            if approve {
                // The approval after the delete is refused, as the fresh read still has the draft.
                #expect(await refusal { () async throws(DraftRefusal) in
                    try await flow.approveInstead(click: UserClick())
                } == .insteadFailed(.pendingReview))
            } else {
                try await flow.discard(click: UserClick())
            }
            #expect(f.store.files[f.pr].typed == nil)
            #expect(
                f.store.files[f.pr].earlier == ["My summary."] + (approve ? ["Second."] : []))
        }
        await f.end()
    }

    // The summary and the ticks of the findings form are there after a close and a quit, and a poll
    // sends none of it.
    @Test func theSummaryAndTheTicksSurviveACloseAndAQuit() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Two points."
        flow.ticked = [1, 3]
        let again = f.findingsFlow()
        try again.open(f.pr)
        #expect(again.summary == "Two points." && again.ticked == [1, 3])
        let next = try await f.restart()
        await next.pollAnswered()
        let restored = next.findingsFlow()
        try restored.open(next.pr)
        #expect(restored.summary == "Two points." && restored.ticked == [1, 3])
        #expect(f.written.isEmpty && next.written.isEmpty)
        await next.end()
    }

    // A push brings a new review with a suggestion of its own. Its findings aren't the ones you
    // ticked, so the ticks start again, and only your summary comes back.
    @Test func theTicksOnlyComeBackForTheSameSuggestion() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Two points."
        flow.ticked = [3]
        await f.setMark(f.findingsMark(at: Rows.at(-1)))
        let again = f.findingsFlow()
        try again.open(f.pr)
        #expect(again.summary == "Two points." && again.ticked == [0, 1, 2])
        #expect(again.summaryIsOlder)
        await f.end()
    }

    // A Comment GitHub never answered for stays locked over a restart, and it isn't sent again.
    @Test func anUnsureCommentStaysLockedOverARestart() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        let comment = GitHubWrite.reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, event: .comment,
            body: flow.post.body, threads: flow.post.threads, click: UserClick())
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await refusal { () async throws(FindingsRefusal) in
            try await flow.send(.comment, click: UserClick())
        } == .unknown)
        let next = try await f.restart()
        next.answerFresh(pending: .some(nil))
        next.answerWrite(comment, state: "COMMENTED")
        let again = next.findingsFlow()
        try again.open(next.pr)
        #expect(again.waitsForPoll)
        #expect(await refusal { () async throws(FindingsRefusal) in
            try await again.send(.comment, click: UserClick())
        } == .unknown)
        // One read that doesn't find it proves nothing, as GitHub can be slow to list a review.
        await next.pollAnswered()
        #expect(again.waitsForPoll && next.written.isEmpty)
        // A second one, later on, does.
        await next.pollAnswered(after: ReviewWrites.settleTime)
        await next.pollAnswered(after: ReviewWrites.settleTime)
        #expect(!again.waitsForPoll && !again.commentFound && next.written.isEmpty)
        await next.end()
    }

    // The check finds the Comment after the restart: nothing more goes for that head, also after
    // another restart. The read asks for the account it went out as.
    @Test func anUnsureCommentFoundAfterARestartIsNeverSentAgain() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        #expect(await f.writes.willSend(f.pr, account: "viewer-b", commit: f.head))
        // Bifrost stops here, so nobody heard whether it went.
        var next = try await f.restart()
        #expect(next.writes.waitsForPoll(next.pr))
        next.github.answers[DraftQueries.ownReviewsName] = .success(
            DraftAnswers.ownReviews([
                DraftAnswers.Opinion(state: "COMMENTED", commit: next.head, at: Rows.now)
            ]))
        await next.pollAnswered()
        #expect(next.store.files[next.pr].submission?.account == "viewer-b")
        next = try await next.restart()
        next.answerFresh(pending: .some(nil))
        let flow = next.findingsFlow()
        try flow.open(next.pr)
        #expect(!flow.waitsForPoll && flow.commentFound)
        #expect(await refusal { () async throws(FindingsRefusal) in
            try await flow.send(.comment, click: UserClick())
        } == .notOffered)
        #expect(next.written.isEmpty)
        // A new review round starts the PR again.
        next.writes.forget(next.pr)
        #expect(!flow.commentFound)
        await next.end()
    }

    // A Comment that did arrive isn't unsent text: once the check finds it, the next review starts
    // with an empty summary, also after a restart. The text can still be read.
    @Test(arguments: [false, true])
    func aCommentThatArrivedNeverFillsAFormAgain(_ restarts: Bool) async throws {
        var f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Two points."
        let comment = GitHubWrite.reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, event: .comment,
            body: flow.post.body, threads: flow.post.threads, click: UserClick())
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await refusal { () async throws(FindingsRefusal) in
            try await flow.send(.comment, click: UserClick())
        } == .unknown)
        // Until then it may not have gone, so the text is still yours to send.
        #expect(f.store.files[f.pr].typed?.summary == "Two points.")
        if restarts { f = try await f.restart() }
        f.github.answers[DraftQueries.ownReviewsName] = .success(
            DraftAnswers.ownReviews([
                DraftAnswers.Opinion(state: "COMMENTED", commit: f.head, at: Rows.now)
            ]))
        await f.pollAnswered()
        f.writes.forget(f.pr)
        await f.setMark(f.findingsMark(at: Rows.at(-1)))
        let next = f.findingsFlow()
        try next.open(f.pr)
        #expect(next.summary.isEmpty && !next.summaryIsOlder)
        #expect(f.store.files[f.pr].typed == nil)
        #expect(f.store.files[f.pr].earlier == ["Two points."])
        await f.end()
    }

    // A file Bifrost has to leave alone may hold a review that's on its way, so nothing goes for
    // its PR from any button, with a reason that's true: neither from the findings form nor from
    // the row, nor by an edit of a draft. GitHub isn't even asked.
    @Test(arguments: [false, true])
    func aFileBifrostLeavesAloneStopsEverySend(_ later: Bool) async throws {
        let shut: SavedReview.Shut = later ? .later : .unreadable
        var f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        let file = f.layout.reviewFile(f.pr)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if later {
            try Data("{\"version\": 2, \"submission\": 3}".utf8).write(to: file)
        } else {
            // A folder in its place can't be read as a file.
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        }
        f = try await f.restart()
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Two points."
        func review(_ event: ReviewEvent) throws -> GitHubWrite {
            .reviewCommit(
                pr: try ReviewData.node("PR_node7"), commit: f.head, event: event,
                body: flow.post.body, threads: flow.post.threads, click: UserClick())
        }
        f.answerWrite(try review(.comment), state: "COMMENTED")
        f.answerWrite(try review(.requestChanges), state: "CHANGES_REQUESTED")
        f.answerWrite(try review(.approve), state: "APPROVED")
        for event in [DraftEvent.comment, .requestChanges] {
            #expect(await refusal { () async throws(FindingsRefusal) in
                try await flow.send(event, click: UserClick())
            } == .shut(shut))
        }
        #expect(await refusal { () async throws(FindingsRefusal) in
            try await flow.approve(click: UserClick())
        } == .shut(shut))
        await #expect(throws: ApproveRefusal.shut(shut)) {
            try await f.approver.approve(f.pr, click: UserClick())
        }
        #expect(f.github.calls.isEmpty)
        await f.setMark(try f.mark(.comment))
        f.answerFresh()
        f.answerDraft(body: "Claude's.", comments: comments)
        let draft = f.draftFlow()
        try await draft.open(f.pr)
        draft.summary = "My summary."
        #expect(await refusal { () async throws(DraftRefusal) in
            try await draft.send(.comment, click: UserClick())
        } == .shut(shut))
        #expect(f.written.isEmpty)
        await f.end()
    }

    // The record of a Comment is on disk before it goes, so a crash in the middle can't forget it.
    // When it can't be saved, nothing goes.
    @Test func aCommentGoesOnlyOnceItsRecordIsSaved() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        let comment = GitHubWrite.reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, event: .comment,
            body: flow.post.body, threads: flow.post.threads, click: UserClick())
        f.answerWrite(comment, state: "COMMENTED")
        let file = f.layout.reviewFile(f.pr)
        // A folder in the place of the file: the save fails.
        try FileManager.default.createDirectory(
            at: file.appending(path: "x"), withIntermediateDirectories: true)
        #expect(await refusal { () async throws(FindingsRefusal) in
            try await flow.send(.comment, click: UserClick())
        } == .notSaved)
        #expect(f.written.isEmpty && !flow.waitsForPoll)
        try FileManager.default.removeItem(at: file)
        let saved = Recorder<String>()
        f.github.onWrite = { _ in
            saved.record((try? String(contentsOf: file, encoding: .utf8)) ?? "")
        }
        try await flow.send(.comment, click: UserClick())
        #expect(f.written == [comment])
        #expect(saved.values.count == 1 && saved.values[0].contains("\"state\" : \"sent\""))
        #expect(f.store.files[f.pr].submission == nil)
        await f.end()
    }
}
