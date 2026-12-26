// The result of a round, what you type and pick of it, and the record of a review that goes, over a
// close, a quit, a crash and a new round (docs/behaviour/reviews.md, "What's saved of your
// review"). The restart closes the store and opens the same folder with new services. No test
// reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("what's kept of a review", .testTimeLimit)
struct KeptReviewTextTests {
    // What you typed and ticked of a result is there after a quit.
    @Test func theSummaryAndTheTicksSurviveAQuit() async throws {
        let f = try await FlowFixture()
        let mark = f.findingsMark()
        await f.setMark(mark)
        let run = FlowFixture.run(mark, ticked: [1, 3], summary: "Two points.")
        f.store.files.type(f.pr) { $0.keep(run) }
        let next = try await f.restart()
        expectEqual(next.store.files[next.pr].run(of: mark), run)
        await next.end()
    }

    // A new round has findings of its own, so its ticks and its summary start fresh. What you typed
    // on the earlier one shows as earlier text with its place, until you delete it, and what you
    // typed on the new one stays.
    @Test func aNewRoundSetsYourTextAside() async throws {
        let f = try await FlowFixture()
        let mark = f.findingsMark()
        await f.setMark(mark)
        var old = FlowFixture.run(mark, ticked: [3], summary: "Two points.")
        old.findings[0].edited = "This loop needs a guard."
        f.store.files.type(f.pr) { $0.keep(old) }
        let newer = f.findingsMark(.comment, at: Rows.at(-1))
        await f.setMark(newer)
        let next = try await f.restart()
        var run = try #require(next.store.files[next.pr].run(of: newer))
        #expect(run.currentSummary.isEmpty)
        expectEqual(run.findings.map(\.state), [.included, .included, .included, .open])
        run.editedSummary = "New."
        let typed = run
        next.store.files.type(next.pr) { $0.keep(typed) }
        expectEqual(
            next.store.files[next.pr].earlierTexts(besides: typed),
            ["Two points.", "src/a.swift lines 10-12\nThis loop needs a guard."])
        next.store.files.type(next.pr) { $0.deleteEarlier(besides: typed) }
        #expect(next.store.files[next.pr].earlierTexts(besides: typed).isEmpty)
        #expect(next.store.files[next.pr].run(of: newer) == typed && next.github.calls.isEmpty)
        await next.end()
    }

    // The result of a round is saved with its commit, its summary and the text of the lines of each
    // finding, and it's all there after a restart.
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
        let mark = RecommendationMark(
            value: .requestChanges, why: "why", headSHA: f.head, reviewID: nil, at: Rows.now,
            note: "Note.", findings: outcome.findings)
        await f.setMark(mark, run: false)
        let next = try await f.restart()
        expectEqual(next.store.files[next.pr].runs, [run])
        #expect(next.store.files[next.pr].run(of: mark) == run && run.currentSummary == "Fix it.")
        expectEqual(run.findings.map(\.state), [.included, .open])
        expectEqual(run.findings.map(\.lines), ["one\ntwo", nil])
        expectEqual(run.findings.map(\.id), ["round-1-0", "round-1-1"])
        await next.end()
    }

    // A file Bifrost has to leave alone may hold a review that's on its way, so nothing goes for
    // its PR from the row, with a reason that's true. GitHub isn't even asked.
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
        await #expect(throws: ApproveRefusal.shut(shut)) {
            try await f.approver.approve(f.pr, click: UserClick())
        }
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // Bifrost stops right after a submission is saved as sent, so nobody heard whether it went. The
    // PR is locked at the next start, with all that the check needs.
    @Test func aCrashAfterTheRecordStaysLocked() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        let sent = await f.leaveInDoubt()
        let next = try await f.restart()
        #expect(next.writes.waitsForPoll(next.pr))
        expectEqual(next.store.files[next.pr].submission, sent)
        #expect(next.github.calls.isEmpty)
        await next.end()
    }
    // A result Bifrost can't read may hold something you typed, so nothing goes for it, and it
    // stays in the file as it is.
    @Test func nothingGoesForAResultThatDoesNotRead() async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        let (next, run) = try await f.restartWithAnUnreadRun()
        await #expect(throws: ApproveRefusal.resultUnread) {
            try await next.approver.approve(next.pr, click: UserClick())
        }
        #expect(next.github.calls.isEmpty)
        #expect(await next.store.files.save(next.pr) { $0.earlier = ["Mine."] })
        expectEqual(try next.savedFields()["runs"], [run])
        await next.end()
    }

    // GitHub has the review an older build sent, but with other words. The next submission takes
    // the place of its record, so what you typed there stays as earlier text.
    @Test func whatWentWithOtherWordsStaysAsEarlierText() throws {
        let commit = try ReviewData.commit()
        let mark = RecommendationMark(
            value: .comment, why: "Why.", headSHA: commit, reviewID: nil, at: Rows.now, note: "",
            findings: FlowFixture.findings)
        var run = FlowFixture.run(mark, ticked: [0], summary: "Mine.")
        run.findings[0].edited = "My words."
        func submission(_ run: String?, _ findings: [String]) -> Submission {
            Submission(
                SentReview(.comment, run: run, findings: findings, body: "S", comments: []),
                account: Rows.viewer, commit: commit, before: [], at: Rows.now)
        }
        var left = submission(run.id, [run.findings[0].id])
        left.operations[0].state = .differs
        left.operations[0].githubID = "PRR_1"
        var saved = SavedReview()
        saved.keep(run)
        saved.submission = left
        let next = submission(nil, [])
        saved.send(next)
        #expect(run.typedTexts.count == 2 && saved.earlier == run.typedTexts)
        #expect(saved.runs[0].typedTexts.isEmpty && saved.runs[0].findings[0].state == .submitted)
        expectEqual(saved.submission, next)
    }
}
