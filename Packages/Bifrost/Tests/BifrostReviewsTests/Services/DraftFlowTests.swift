// The draft form of the Review panel (docs/behaviour/reviews.md, "The Review panel") on FakeGitHub:
// a pending review that an older Bifrost left on GitHub is shown, and only a click deletes it, and
// only as it was shown. No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the draft form flow", .testTimeLimit)
struct DraftFlowTests {
    // A Comment draft (or a draft of the value) on the head with a summary, the comment Bifrost has
    // a record of on src/a.swift line 11, one that the user added on src/b.swift line 3, and the
    // private note of the mark. The panel opened it.
    private func opened(_ value: Recommendation = .comment, note: String = "") async throws
        -> (FlowFixture, DraftFlow)
    {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(value, note: note))
        let pr = f.pr
        let review = try ReviewData.node(FlowFixture.claudeReview)
        await f.store.update { state in
            state.drafts = [
                DraftRecord(
                    reviewID: review, pr: pr, path: "src/a.swift", line: 11, body: "Use <.",
                    at: Rows.at(-30)),
                DraftRecord(
                    reviewID: review, pr: pr, path: "", line: 0, body: "Summary.",
                    at: Rows.at(-30)),
            ]
        }
        f.answerFresh()
        f.answerDraft(body: "Summary.", comments: try comments())
        let flow = f.draftFlow()
        try await flow.open(f.pr)
        return (f, flow)
    }

    private func comments(_ userText: String = "Mine.") throws -> [DraftRead.Comment] {
        [
            DraftRead.Comment(
                id: try ReviewData.node("PRRC_a"), path: "src/a.swift", line: 11,
                hunk: "@@ -1,2 +1,2 @@\n a\n-b\n+c", body: "Use <."),
            DraftRead.Comment(
                id: try ReviewData.node("PRRC_b"), path: "src/b.swift", line: 3, startLine: 1,
                body: userText),
        ]
    }

    private func refusal(_ work: () async throws(DraftRefusal) -> Void) async -> DraftRefusal? {
        do throws(DraftRefusal) {
            try await work()
            return nil
        } catch {
            return error
        }
    }

    private func discard(_ flow: DraftFlow) async -> DraftRefusal? {
        await refusal { () async throws(DraftRefusal) in
            try await flow.discard(click: UserClick())
        }
    }

    // The open shows the suggestion, the note and the draft as it is on GitHub: each comment with
    // its place and the end of its hunk, and "yours" for one that Bifrost has no record of. It
    // writes nothing. The draft is current until the mark changes.
    @Test(arguments: [Recommendation.comment, .requestChanges, .approve])
    func theOpenShowsTheDraft(_ value: Recommendation) async throws {
        let (f, flow) = try await opened(value, note: FlowFixture.note)
        let shown = try #require(flow.shown)
        #expect(shown.recommendation == value && shown.why == "The reason.")
        #expect(shown.note == FlowFixture.note && shown.draft.body == "Summary.")
        #expect(shown.comments.map(\.place) == ["src/a.swift line 11", "src/b.swift lines 1-3"])
        #expect(shown.comments.map(\.yours) == [false, true])
        #expect(shown.comments.map(\.text) == ["Use <.", "Mine."])
        #expect(shown.comments.first?.hunk == ["@@ -1,2 +1,2 @@", " a", "-b", "+c"])
        #expect(flow.isCurrent && !f.draftFlow().isCurrent && f.written.isEmpty)
        await f.setMark(f.findingsMark())
        #expect(!flow.isCurrent)
        await f.end()
    }

    // The delete goes only to the review the form shows, as it shows it. One that changed since,
    // another pending review, a PR that closed or gh in another account deletes nothing.
    @Test func theDeleteTakesOnlyWhatTheFormShows() async throws {
        let (f, flow) = try await opened()
        f.answerFresh(pending: DraftAnswers.Pending(id: "PRR_mine", commit: f.head))
        #expect(await discard(flow) == .gone)
        f.answerFresh(state: "MERGED")
        #expect(await discard(flow) == .closed)
        f.answerFresh(viewer: "user-b")
        #expect(await discard(flow) == .otherAccount)
        f.answerFresh()
        let more = try DraftRead.Comment(
            id: ReviewData.node("PRRC_new"), path: "c", line: 1, body: "+")
        for (body, comments) in [
            ("Changed.", try comments()), ("Summary.", try comments("Changed there.")),
            ("Summary.", try comments() + [more]),
        ] {
            f.answerDraft(body: body, comments: comments)
            #expect(await discard(flow) == .edited)
        }
        #expect(f.written.isEmpty && f.savedMark != nil && f.polls.values.isEmpty)
        #expect(flow.shown != nil)
        // The new draft shows once it's loaded, and only then can it go.
        try await flow.open(f.pr)
        #expect(flow.shown?.comments.count == 3)
        let write = GitHubWrite.discardDraft(
            review: try ReviewData.node(FlowFixture.claudeReview), click: UserClick())
        f.answerWrite(write)
        #expect(await discard(flow) == nil)
        #expect(f.written == [write] && f.savedMark == nil && f.polls.values.count == 1)
        #expect(flow.shown == nil)
        await f.end()
    }

    // New commits don't matter for a delete: the draft stays on the commit it was made on.
    @Test func aDraftOnAnOlderCommitCanBeDeleted() async throws {
        let (f, flow) = try await opened()
        f.answerFresh(head: try ReviewData.commit(ReviewData.oldHex))
        f.answerWrite(
            .discardDraft(
                review: try ReviewData.node(FlowFixture.claudeReview), click: UserClick()))
        #expect(await discard(flow) == nil)
        #expect(f.written.count == 1)
        await f.end()
    }

    // A delete that GitHub may have made asks for a poll and isn't sent again by itself. A refusal
    // of GitHub has its line in the Event log.
    @Test func aDeleteThatFailedSaysWhetherItMayHaveGone() async throws {
        let (f, flow) = try await opened()
        let key = FakeGitHub.key(
            .discardDraft(
                review: try ReviewData.node(FlowFixture.claudeReview), click: UserClick()))
        f.github.answers[key] = .failure(.refused("No."))
        #expect(await discard(flow) == .discardFailed)
        #expect(f.polls.values.isEmpty)
        f.github.answers[key] = .failure(.timedOut)
        #expect(await discard(flow) == .discardUnknown)
        f.github.answers[key] = .success(Data("{}".utf8))
        #expect(await discard(flow) == .discardUnknown)
        #expect(f.polls.values.count == 2 && f.written.count == 3)
        #expect(f.lines.values.count == 2 && f.savedMark != nil)
        f.github.answers[DraftQueries.draftName] = .failure(.refused("Not Found"))
        #expect(await discard(flow) == .readFailed(.refused("Not Found")))
        #expect(f.written.count == 3)
        await f.end()
    }

    // A second delete while one runs sends nothing and says so.
    @Test func aSecondDeleteWhileOneRunsSendsNothing() async throws {
        let (f, flow) = try await opened()
        f.answerWrite(
            .discardDraft(
                review: try ReviewData.node(FlowFixture.claudeReview), click: UserClick()))
        let second = Recorder<DraftRefusal?>()
        f.github.onWrite = { _ in second.record(await self.discard(flow)) }
        #expect(await discard(flow) == nil)
        #expect(second.values == [.busy] && f.written.count == 1)
        await f.end()
    }

    // A mark with no draft on GitHub, a draft that went, or a round that waits opens nothing.
    @Test func onlyAMarkWithADraftOpens() async throws {
        let (f, flow) = try await opened()
        let pr = f.pr
        func open() async -> DraftRefusal? {
            await refusal { () async throws(DraftRefusal) in try await flow.open(pr) }
        }
        f.answerFresh(pending: .some(nil))
        #expect(await open() == .gone)
        await f.setMark(f.findingsMark(.comment))
        #expect(await open() == .notOffered)
        await f.setMark(try f.mark(.comment))
        await f.store.update {
            $0.queue.append(QueueEntry(pr: pr, kind: .review, at: Rows.at(-1)))
        }
        #expect(await open() == .notOffered)
        #expect(await discard(flow) == .notOffered)
        #expect(flow.shown == nil && f.written.isEmpty)
        await f.end()
    }
}
