// The result of a round, what you type and pick in the Review panel, and the record of a review
// that goes, over a close, a quit, a crash and a new round (docs/behaviour/reviews.md, "What's
// saved of your review"). The restart closes the store and opens the same folder with new services.
// No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("what's kept of a review", .testTimeLimit)
struct KeptReviewTextTests {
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

    // A new round has findings of its own, so its ticks and its summary start fresh. What you typed
    // on the earlier one shows as earlier text with its place, until you delete it, and what you
    // ticked or typed on the new one stays.
    @Test func aNewRoundSetsYourTextAside() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Two points."
        flow.edit(0, "This loop needs a guard.")
        flow.ticked = [3]
        await f.setMark(f.findingsMark(.comment, at: Rows.at(-1)))
        let next = try await f.restart()
        let again = next.findingsFlow()
        try again.open(next.pr)
        #expect(again.summary.isEmpty && again.ticked == [0, 1, 2])
        again.summary = "New."
        #expect(
            next.store.files[next.pr].earlierTexts(besides: again.run)
                == ["Two points.", "src/a.swift lines 10-12\nThis loop needs a guard."])
        next.store.files.type(next.pr) { $0.deleteEarlier(besides: again.run) }
        #expect(next.store.files[next.pr].earlierTexts(besides: again.run).isEmpty)
        #expect(again.summary == "New." && next.written.isEmpty)
        await next.end()
    }

    // The result of a round is saved with its commit, its summary and the text of the lines of each
    // finding, and the form shows it after a restart.
    @Test func theResultOfARoundIsThereAfterARestart() async throws {
        let f = try await FlowFixture()
        let diff = """
            diff --git a/src/a.swift b/src/a.swift
            --- a/src/a.swift
            +++ b/src/a.swift
            @@ -1,2 +1,3 @@
             one
            +two
             three
            """
        let finding = ReviewData.finding(.bug, line: 2, startLine: 1, body: "Bug.", onDiff: true)
        let outcome = ReviewOutcome(
            recommendation: .requestChanges, reason: "why", note: "Note.", summary: "Fix it.",
            findings: [finding, ReviewData.finding(.nit, body: "Nit.")])
        let run = ReviewRun(outcome, id: "round-1", commit: f.head, at: Rows.now, diff: diff)
        #expect(await f.store.files.save(f.pr) { $0.add(run) })
        #expect(await f.store.files.save(f.pr) { $0.add(run) })
        await f.setMark(
            RecommendationMark(
                value: .requestChanges, why: "why", headSHA: f.head, reviewID: nil, at: Rows.now,
                note: "Note.", findings: outcome.findings), run: false)
        let next = try await f.restart()
        #expect(next.store.files[next.pr].runs == [run])
        let flow = next.findingsFlow()
        try flow.open(next.pr)
        #expect(flow.run == run && flow.summary == "Fix it." && flow.ticked == [0])
        #expect(flow.run?.findings.map(\.lines) == ["one\ntwo", nil])
        #expect(flow.run?.findings.map(\.id) == ["round-1-0", "round-1-1"])
        await next.end()
    }

    // A review that did arrive isn't unsent text: once the check finds it, the next review starts
    // with its own summary, also after a restart, and nothing of the old one shows as earlier text.
    @Test(arguments: [false, true])
    func aReviewThatArrivedNeverFillsAFormAgain(_ restarts: Bool) async throws {
        var f = try await FlowFixture()
        await f.setMark(f.findingsMark(.comment))
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Two points."
        let write = try f.write(of: flow, .comment)
        f.github.answers[FakeGitHub.key(write)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await refusal { () async throws(FindingsRefusal) in
            try await flow.send(.comment, click: UserClick())
        } == .unknown)
        // Until then it may not have gone, so the text is still yours to send.
        #expect(f.store.files[f.pr].earlierTexts(besides: nil) == ["Two points."])
        if restarts { f = try await f.restart() }
        f.answerOwn([try #require(DraftAnswers.saved(write, at: f.wall.now))])
        await f.pollAnswered()
        #expect(f.store.files[f.pr].submission == nil)
        await f.setMark(f.findingsMark(.comment, at: Rows.at(-1)))
        let next = f.findingsFlow()
        try next.open(f.pr)
        #expect(next.summary.isEmpty)
        #expect(f.store.files[f.pr].earlierTexts(besides: next.run).isEmpty)
        await f.end()
    }

    // A file Bifrost has to leave alone may hold a review that's on its way, so nothing goes for
    // its PR from any button, with a reason that's true: neither from the findings form nor from
    // the row. GitHub isn't even asked.
    @Test(arguments: [false, true])
    func aFileBifrostLeavesAloneStopsEverySend(_ later: Bool) async throws {
        let shut: SavedReview.Shut = later ? .later : .unreadable
        var f = try await FlowFixture()
        await f.setMark(f.findingsMark(), run: false)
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
        for verdict in [ReviewEvent.comment, .requestChanges, .approve] {
            try f.answerReview(try f.write(of: flow, verdict))
        }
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
        await f.end()
    }

    // The record of a review is on disk before it goes, with all that's in it, so a crash in the
    // middle can't forget it. When it can't be saved, nothing goes.
    @Test(arguments: [ReviewEvent.approve, .comment, .requestChanges])
    func aReviewGoesOnlyOnceItsRecordIsSaved(_ verdict: ReviewEvent) async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark(.comment))
        f.answerFresh(pending: .some(nil), own: ["PRR_old"])
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Summary."
        func send() async -> FindingsRefusal? {
            await refusal { () async throws(FindingsRefusal) in
                switch verdict {
                case .approve: try await flow.approve(click: UserClick())
                case .comment: try await flow.send(.comment, click: UserClick())
                case .requestChanges: try await flow.send(.requestChanges, click: UserClick())
                }
            }
        }
        let review = try #require(flow.review(verdict))
        let write = GitHubWrite.reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, event: verdict, body: review.body,
            threads: review.comments, click: UserClick())
        try f.answerReview(write)
        let file = f.layout.reviewFile(f.pr)
        // A folder in the place of the file: the save fails.
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(
            at: file.appending(path: "x"), withIntermediateDirectories: true)
        #expect(await send() == (verdict == .approve ? .approveRefused(.notSaved) : .notSaved))
        #expect(f.written.isEmpty && !flow.waitsForPoll && flow.summary == "Summary.")
        try FileManager.default.removeItem(at: file)
        let saved = Recorder<SavedReview.Read>()
        f.github.onWrite = { _ in
            saved.record(SavedReview.read((try? Data(contentsOf: file)) ?? Data()))
        }
        #expect(await send() == nil)
        #expect(f.written == [write])
        guard case .review(let record)? = saved.values.first else {
            Issue.record("No record was on disk.")
            return
        }
        #expect(record.submission?.review == review && record.submission?.isOpen == true)
        #expect(record.submission?.account == FlowFixture.viewer)
        #expect(record.submission?.before == ["PRR_old"] && record.submission?.commit == f.head)
        #expect(f.store.files[f.pr].submission == nil)
        await f.end()
    }

    // Bifrost stops right after the record is saved, so nobody heard whether the review went. It's
    // locked at the next start, and the check reads as the account it went out as.
    @Test func aCrashAfterTheRecordStaysLocked() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        #expect(await f.recordSend(account: "viewer-b"))
        let next = try await f.restart()
        #expect(next.writes.waitsForPoll(next.pr))
        #expect(next.store.files[next.pr].submission?.account == "viewer-b")
        await next.pollAnswered()
        #expect(next.writes.waitsForPoll(next.pr) && next.written.isEmpty)
        await next.end()
    }
}
