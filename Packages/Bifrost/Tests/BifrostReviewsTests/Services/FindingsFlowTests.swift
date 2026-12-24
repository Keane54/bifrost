// The findings form of the Review panel (docs/behaviour/reviews.md, "The Review panel") on
// FakeGitHub: what it opens, what the user can change, the one write of each verdict with its
// checks and its read back, and what's left when no answer comes. No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the findings form flow", .testTimeLimit)
struct FindingsFlowTests {
    nonisolated static let verdicts: [ReviewEvent] = [.approve, .comment, .requestChanges]
    nonisolated static let suggestions: [Recommendation] = [.approve, .comment, .requestChanges]

    // The mark of a result on the head with the note and the findings, the fresh read of an open
    // PR with no pending review, and a flow that opened the mark.
    private func opened(_ value: Recommendation = .approve) async throws -> (
        FlowFixture, FindingsFlow
    ) {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark(value))
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        return (f, flow)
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

    // The click on the button of the verdict, with its refusal.
    private func click(_ flow: FindingsFlow, _ verdict: ReviewEvent) async -> FindingsRefusal? {
        await refusal { () async throws(FindingsRefusal) in
            switch verdict {
            case .approve: try await flow.approve(click: UserClick())
            case .comment: try await flow.send(.comment, click: UserClick())
            case .requestChanges: try await flow.send(.requestChanges, click: UserClick())
            }
        }
    }

    private func openRefusal(_ flow: FindingsFlow, _ pr: PRKey) -> FindingsRefusal? {
        do throws(FindingsRefusal) {
            try flow.open(pr)
            return nil
        } catch {
            return error
        }
    }

    // The one review write of what the form holds now, with the event.
    private func review(_ f: FlowFixture, _ flow: FindingsFlow, _ event: ReviewEvent) throws
        -> GitHubWrite
    {
        let review = try #require(flow.review(event))
        return .reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, event: event, body: review.body,
            threads: review.comments, click: UserClick())
    }

    // The open shows the suggestion, the note and every finding, and reads and writes nothing. The
    // bug and the minor findings start ticked, the nit does not. A new open brings back what you
    // typed and ticked. Every suggestion opens the same form.
    @Test(arguments: suggestions)
    func openTicksTheBugAndMinorFindingsAndNoNit(_ value: Recommendation) async throws {
        let (f, flow) = try await opened(value)
        #expect(
            flow.shown
                == FindingsFlow.Shown(
                    verdict: value, why: "the retry change is correct", note: FlowFixture.note,
                    findings: FlowFixture.findings))
        #expect(flow.pr == f.pr && flow.ticked == [0, 1, 2])
        #expect(flow.summary.isEmpty && flow.isCurrent && !flow.busy && flow.canEdit)
        flow.ticked = [3]
        flow.summary = "Typed."
        try flow.open(f.pr)
        #expect(flow.ticked == [3] && flow.summary == "Typed.")
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // A mark with a draft on GitHub, a deleted draft or a round that waits: the form has nothing to
    // show.
    @Test func openRefusesAMarkWithNoResultHere() async throws {
        let (f, flow) = try await opened()
        let marks = [
            try f.mark(.approve), try f.mark(.comment),
            RecommendationMark(
                value: .comment, why: "", headSHA: f.head, reviewID: nil, at: Rows.at(-9),
                deleted: true),
        ]
        for mark in marks {
            await f.setMark(mark)
            #expect(openRefusal(flow, f.pr) == .notOffered)
            #expect(flow.shown == nil && flow.ticked.isEmpty && !flow.isCurrent && !flow.canEdit)
        }
        await f.setMark(f.findingsMark())
        let pr = f.pr
        await f.store.update {
            $0.queue.append(QueueEntry(pr: pr, kind: .review, at: Rows.at(-1)))
        }
        #expect(openRefusal(flow, f.pr) == .notOffered)
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // An edited finding goes with your text, a dismissed or an unticked one stays here, and putting
    // the agent's text back is no edit. It's all there after a restart, and a poll sends none of
    // it.
    @Test func editsDismissalsAndTicksAreKeptAndDecideWhatGoes() async throws {
        let (f, flow) = try await opened(.requestChanges)
        flow.edit(0, "This loop needs a guard.")
        flow.dismiss(1, true)
        flow.edit(2, "Typed over.")
        flow.edit(2, FlowFixture.findings[2].body)
        flow.ticked.remove(2)
        flow.edit(3, "My nit.")
        flow.summary = "Please fix the loop."
        let next = try await f.restart()
        await next.pollAnswered()
        #expect(f.github.calls.isEmpty && next.github.calls.isEmpty)
        let again = next.findingsFlow()
        try again.open(next.pr)
        let run = try #require(again.run)
        #expect(run.findings.map(\.state) == [.included, .dismissed, .open, .open])
        #expect(run.findings.map(\.edited) == ["This loop needs a guard.", nil, nil, "My nit."])
        next.answerFresh(pending: .some(nil))
        var loop = try #require(FlowFixture.findings[0].comment)
        loop.body = "This loop needs a guard."
        let write = GitHubWrite.reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: next.head, event: .requestChanges,
            body: "Please fix the loop.", threads: [loop], click: UserClick())
        try next.answerReview(write)
        #expect(await click(again, .requestChanges) == nil)
        #expect(next.written == [write])
        await next.end()
    }

    // Undo brings a dismissed finding back with no tick, so it's never in the review by accident.
    @Test func undoOfADismissalLeavesTheFindingPrivate() async throws {
        let (f, flow) = try await opened()
        flow.dismiss(0, true)
        #expect(flow.ticked == [1, 2])
        // A tick of a dismissed finding does nothing.
        flow.ticked = [0, 1]
        #expect(flow.ticked == [1])
        flow.dismiss(0, false)
        #expect(flow.ticked == [1] && flow.run?.findings[0].state == .open)
        await f.end()
    }

    // With nothing ticked and no summary, Approve approves the reviewed commit with no text. The
    // mark stays, and the row shows the approval.
    @Test func approveWithNothingTickedApprovesWithNoText() async throws {
        let (f, flow) = try await opened()
        let mark = f.savedMark
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        try f.answerReview(write)
        flow.ticked = []
        flow.summary = " \n"
        #expect(await click(flow, .approve) == nil)
        #expect(f.written == [write])
        #expect(f.reads == [DraftQueries.freshName, DraftQueries.ownReviewsName])
        #expect(f.savedMark == mark && flow.isCurrent && !flow.busy)
        #expect(f.writes.progress(f.pr) == .confirmed(.approve))
        #expect(f.polls.values.count == 1 && f.store.files[f.pr].submission == nil)
        await f.end()
    }

    // Each verdict is one review write with its event, on the reviewed commit, whatever the agent
    // suggested: the summary and each ticked finding off the diff in the review text, and each
    // ticked finding on the diff as a line comment. A read then finds it as it was sent, so the
    // findings that went don't go again.
    @Test(arguments: suggestions, verdicts)
    func eachVerdictIsOneWriteOfWhatYouPicked(_ value: Recommendation, _ verdict: ReviewEvent)
        async throws
    {
        let (f, flow) = try await opened(value)
        let request = try Rows.pull(f.pr.text)
        f.writes.requested = { _ in request }
        var confirmed: [ConfirmedReview] = []
        f.writes.confirmedReview = { _, review in confirmed.append(review) }
        flow.summary = "Two small points."
        let write = GitHubWrite.reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, event: verdict,
            body: "Two small points.\n\n"
                + "`src/b.swift` line 40: This log line names the wrong file.\n\n"
                + "No test covers the retry.",
            threads: [try #require(FlowFixture.findings[0].comment)], click: UserClick())
        try f.answerReview(write, submittedAt: "2026-12-14T10:00:05Z")
        #expect(await click(flow, verdict) == nil)
        #expect(f.written == [write])
        // GitHub's time for the review goes with it to its Reviewed mark.
        #expect(confirmed.map(\.at) == [Date(timeIntervalSince1970: 1_797_242_405)])
        #expect(f.store.files[f.pr].submission == nil && f.polls.values.count == 1)
        let run = try #require(flow.run)
        #expect(run.findings.map(\.state) == [.submitted, .submitted, .submitted, .open])
        #expect(flow.ticked.isEmpty && flow.summary.isEmpty)
        // What went can't be ticked, changed or sent again.
        flow.ticked = [0]
        flow.edit(0, "Again.")
        flow.dismiss(0, true)
        #expect(flow.run == run)
        #expect(await click(flow, .comment) == .empty)
        #expect(f.written.count == 1)
        await f.end()
    }

    // The review window can add a finding to your draft while the panel still reads the PR. Then
    // nothing goes, or it would be there twice. Without that the same click sends it all.
    @Test(arguments: verdicts, [true, false])
    func aFindingAddedMeanwhileStopsTheSend(_ verdict: ReviewEvent, _ added: Bool) async throws {
        let (f, flow) = try await opened()
        flow.summary = "Two points."
        let write = try f.write(of: flow, verdict)
        try f.answerReview(write)
        let finding = try #require(flow.run?.findings.first)
        let place = try #require(finding.finding.place)
        let base = try ReviewData.commit(ReviewData.baseHex)
        let note = DraftNote(
            anchor: Anchor(commit: f.head, base: base, place: place, text: "let a = 1"),
            text: finding.finding.body, finished: true, finding: finding.id)
        f.github.onRead = { _ in
            f.github.onRead = nil
            if added { f.store.files.type(f.pr) { $0.changeDraft { $0.comments.append(note) } } }
        }
        let refusal = await click(flow, verdict)
        guard added else {
            #expect(refusal == nil && f.written == [write])
            return await f.end()
        }
        #expect(refusal == (verdict == .approve ? .approveRefused(.changed) : .changed))
        #expect(f.written.isEmpty && f.store.files[f.pr].submission == nil && flow.canEdit)
        #expect(f.store.files[f.pr].draft.comments == [note] && !flow.ticked.contains(0))
        // The next click sends the rest of it.
        let rest = try f.write(of: flow, verdict)
        try f.answerReview(rest)
        #expect(await click(flow, verdict) == nil)
        #expect(f.written == [rest] && rest != write)
        await f.end()
    }

    // A sign-in that may not read the rules of the branch can't approve, but its Comment and its
    // Request changes go, as they don't ask for them.
    @Test(arguments: [ReviewEvent.comment, .requestChanges, .approve])
    func onlyAnApprovalNeedsTheRulesOfTheBranch(_ verdict: ReviewEvent) async throws {
        let f = try await FlowFixture()
        // They don't let anything merge either, so another target than at the review is fine.
        var mark = f.findingsMark()
        if verdict != .approve { mark.target = "basket-v2" }
        await f.setMark(mark)
        f.answerFresh(pending: .some(nil))
        let refused = GitHubError.refused("Resource not accessible.")
        f.github.onQuery = { query in
            query.text.contains("refUpdateRule") ? .failure(refused) : nil
        }
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        flow.summary = "Two points."
        let write = try f.write(of: flow, verdict)
        try f.answerReview(write)
        let refusal = await refusal { () async throws(FindingsRefusal) in
            switch verdict {
            case .approve: try await flow.approve(click: UserClick())
            case .comment: try await flow.send(.comment, click: UserClick())
            case .requestChanges: try await flow.send(.requestChanges, click: UserClick())
            }
        }
        #expect(refusal == (verdict == .approve ? .approveRefused(.readFailed(refused)) : nil))
        #expect(f.written == (verdict == .approve ? [] : [write]))
        await f.end()
    }

    // Request changes needs a summary that the user typed, also when ticked findings off the diff
    // give a review text. A Comment needs a summary or a tick, and a ticked finding needs a text.
    // Nothing is read or sent before that.
    @Test func whatIsMissingStopsBeforeTheRead() async throws {
        let (f, flow) = try await opened(.requestChanges)
        for ticked: Set<Int> in [[0, 1, 2], [0], []] {
            flow.ticked = ticked
            flow.summary = " \n"
            #expect(await click(flow, .requestChanges) == .needsSummary)
        }
        #expect(await click(flow, .comment) == .empty)
        flow.ticked = [0]
        flow.edit(0, "  ")
        flow.summary = "Summary."
        for verdict in Self.verdicts { #expect(await click(flow, verdict) == .blankFinding) }
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // With every finding ticked and a summary, no write holds the private note.
    @Test(arguments: verdicts)
    func noWriteOfThePanelHoldsTheNote(_ verdict: ReviewEvent) async throws {
        let (f, flow) = try await opened(.comment)
        flow.ticked = Set(FlowFixture.findings.indices)
        flow.summary = "Summary."
        try f.answerReview(try review(f, flow, verdict))
        #expect(await click(flow, verdict) == nil)
        guard case .reviewCommit(_, _, _, let body, let threads, _)? = f.written.first else {
            Issue.record("No review went.")
            return
        }
        #expect(body.hasPrefix("Summary.") && threads.count == 2)
        #expect(
            !String(decoding: f.written[0].input, as: UTF8.self).contains(FlowFixture.note))
        await f.end()
    }

    // A pending review of the user on GitHub, whoever made it and on whichever commit, stops every
    // verdict. Nothing touches it, and the reason links to it.
    @Test(arguments: verdicts, ["PRR_mine", FlowFixture.claudeReview])
    func aPendingReviewOnGitHubStopsEveryVerdict(_ verdict: ReviewEvent, _ id: String)
        async throws
    {
        let (f, flow) = try await opened(.requestChanges)
        flow.summary = "Summary."
        for commit in [f.head, try ReviewData.commit(ReviewData.oldHex)] {
            f.answerFresh(pending: DraftAnswers.Pending(id: id, body: "Mine.", commit: commit))
            let refusal = try #require(await click(flow, verdict))
            #expect(
                refusal == (verdict == .approve ? .approveRefused(.pendingReview) : .pendingReview))
            #expect(refusal.linksToGitHub)
        }
        #expect(f.written.isEmpty && f.store.files[f.pr].submission == nil)
        #expect(flow.canEdit && flow.summary == "Summary.")
        await f.end()
    }

    // The findings' lines are lines of the reviewed commit, so a push stops every verdict on the
    // fresh read just before the write, and the text stays. Only an approval needs a pass of CI.
    @Test(arguments: verdicts)
    func aPushStopsEveryVerdictAndCIOnlyAnApproval(_ verdict: ReviewEvent) async throws {
        let (f, flow) = try await opened(.requestChanges)
        flow.summary = "Summary."
        f.answerFresh(head: try ReviewData.commit(ReviewData.oldHex), pending: .some(nil))
        #expect(
            await click(flow, verdict)
                == (verdict == .approve ? .approveRefused(.headMoved) : .headMoved))
        #expect(f.written.isEmpty && flow.summary == "Summary.")
        f.answerFresh(ci: "FAILURE", pending: .some(nil))
        let write = try review(f, flow, verdict)
        try f.answerReview(write)
        let refusal = await click(flow, verdict)
        #expect(refusal == (verdict == .approve ? .approveRefused(.ciFailing) : nil))
        #expect(f.written == (verdict == .approve ? [] : [write]))
        await f.end()
    }

    // A new mark after the open (a new round) sends nothing, and so does a mark that changes
    // while the fresh read runs.
    @Test func aChangedMarkSendsNothing() async throws {
        let (f, flow) = try await opened()
        await f.setMark(f.findingsMark(at: Rows.at(-5)))
        #expect(!flow.isCurrent)
        #expect(await click(flow, .approve) == .notOffered)
        #expect(await click(flow, .comment) == .notOffered)
        #expect(f.github.calls.isEmpty)
        try flow.open(f.pr)
        let (store, pr) = (f.store, f.pr)
        let newer = f.findingsMark(at: Rows.at(-1))
        f.github.onRead = { _ in
            await store.update { $0.prs[pr]?.recommendation = newer }
        }
        #expect(await click(flow, .comment) == .notOffered)
        // The new round's result, for an approval to get as far as the read.
        await f.setMark(newer)
        try flow.open(f.pr)
        let newest = f.findingsMark(at: Rows.at(0))
        f.github.onRead = { _ in
            await store.update { $0.prs[pr]?.recommendation = newest }
        }
        #expect(await click(flow, .approve) == .approveRefused(.notSuggested))
        #expect(f.reads.count == 2 && f.written.isEmpty)
        await f.end()
    }

    // A second action while one runs sends nothing and says so, and the panel is busy until the
    // first one ends. An approval of the PR from the row stops the panel too, and its Approve says
    // the PR is still being approved.
    @Test func aSecondActionWhileOneRunsSendsNothing() async throws {
        let (f, flow) = try await opened()
        let comment = try review(f, flow, .comment)
        try f.answerReview(comment)
        let second = Recorder<FindingsRefusal?>()
        let busy = Recorder<Bool>()
        f.github.onWrite = { _ in
            busy.record(flow.busy && !flow.canEdit)
            second.record(await self.click(flow, .approve))
            second.record(await self.click(flow, .requestChanges))
        }
        #expect(await click(flow, .comment) == nil)
        #expect(second.values == [.busy, .busy] && busy.values == [true] && !flow.busy)
        #expect(f.written == [comment])
        let plain = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(plain, state: "APPROVED")
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        let (approver, pr) = (f.approver, f.pr)
        let row = Task { () async -> ApproveRefusal? in
            do throws(ApproveRefusal) {
                try await approver.approve(pr, click: UserClick())
                return nil
            } catch {
                return error
            }
        }
        #expect(await gate.waitUntilHolding(1))
        flow.summary = "More."
        #expect(await click(flow, .approve) == .approveRefused(.busy))
        #expect(await click(flow, .comment) == .busy)
        gate.open()
        #expect(await ended(row) == nil)
        #expect(f.written == [comment, plain])
        await f.end()
    }

    // GitHub refused the write, or the read before it failed: the Event log has the line, nothing
    // waits, and the form can send again.
    @Test(arguments: verdicts)
    func aRefusalOfGitHubLeavesTheFormReady(_ verdict: ReviewEvent) async throws {
        let (f, flow) = try await opened(.comment)
        flow.summary = "Summary."
        let write = try review(f, flow, verdict)
        f.github.answers[FakeGitHub.key(write)] = .failure(.refused("Can not review"))
        #expect(
            await click(flow, verdict)
                == (verdict == .approve ? .approveRefused(.refusedByGitHub) : .refusedByGitHub))
        #expect(f.lines.values.count == 1 && f.lines.values[0].hasSuffix("Can not review"))
        #expect(!flow.waitsForPoll && flow.canEdit && f.store.files[f.pr].submission == nil)
        f.github.answers[DraftQueries.freshName] = .failure(.refused("Not Found"))
        #expect(
            await click(flow, verdict)
                == (verdict == .approve
                    ? .approveRefused(.readFailed(.refused("Not Found")))
                    : .readFailed(.refused("Not Found"))))
        #expect(f.written.count == 1 && f.polls.values.isEmpty && !flow.waitsForPoll)
        await f.end()
    }

    // A review of any verdict that got no answer is never sent again by itself, also not after a
    // restart: every button says so. The read after a poll finds it by what it holds, so it's
    // settled as sent, and the row says what you did.
    @Test(arguments: verdicts)
    func anUnsureReviewIsSettledByReadingAfterARestart(_ verdict: ReviewEvent) async throws {
        let (f, flow) = try await opened(.requestChanges)
        flow.summary = "Summary."
        let write = try review(f, flow, verdict)
        f.answerFresh(pending: .some(nil), own: ["PRR_old"])
        f.github.answers[FakeGitHub.key(write)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(
            await click(flow, verdict)
                == (verdict == .approve ? .approveRefused(.unknown) : .unknown)
        )
        #expect(flow.waitsForPoll && !flow.canEdit && f.polls.values.count == 1)
        #expect(f.lines.values.count == 1)
        let next = try await f.restart()
        next.answerFresh(pending: .some(nil))
        let again = next.findingsFlow()
        try again.open(next.pr)
        for other in Self.verdicts { #expect(await click(again, other) == .unknown) }
        #expect(next.github.calls.isEmpty)
        // One with the same content from before the send isn't it, and nor is a new one that holds
        // something else.
        let sent = try #require(DraftAnswers.saved(write, at: Rows.now))
        var (old, other) = (sent, sent)
        old.id = "PRR_old"
        other.id = "PRR_other"
        other.body = "Typed on GitHub."
        next.answerOwn([old, other])
        await next.pollAnswered()
        #expect(again.waitsForPoll)
        next.answerOwn([old, other, sent])
        let request = try Rows.pull(next.pr.text)
        next.writes.requested = { _ in request }
        var confirmed: [ConfirmedReview] = []
        next.writes.confirmedReview = { _, review in confirmed.append(review) }
        await next.pollAnswered()
        #expect(!again.waitsForPoll && next.store.files[next.pr].submission == nil)
        #expect(
            confirmed == [
                ConfirmedReview(try #require(sent.verdict), head: next.head.hex, at: Rows.now)
            ])
        #expect(again.run?.findings.map(\.state) == [.submitted, .submitted, .submitted, .open])
        #expect(next.written.isEmpty)
        await next.end()
    }

    // An unsure review that GitHub didn't save unlocks once two good reads, half a minute apart,
    // don't have it. GitHub can be slow to list a review, so a read in the first half minute and a
    // first empty one prove nothing. A read that fails or doesn't get every comment proves nothing
    // either.
    @Test func anUnsureReviewThatDidNotGoUnlocksAfterTwoReads() async throws {
        let (f, flow) = try await opened()
        let comment = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await click(flow, .comment) == .unknown)
        for wait in [1, 29] {
            await f.pollAnswered(after: TimeInterval(wait))
            #expect(flow.waitsForPoll)
        }
        f.github.answers[DraftQueries.ownReviewsName] = .failure(.timedOut)
        await f.pollAnswered(after: 60)
        #expect(flow.waitsForPoll)
        var cut = try #require(DraftAnswers.saved(comment))
        cut.comments = nil
        f.answerOwn([cut])
        await f.pollAnswered(after: 60)
        #expect(flow.waitsForPoll)
        f.answerOwn([])
        await f.notFound()
        #expect(!flow.waitsForPoll && flow.canEdit && flow.ticked == [0, 1, 2])
        try f.answerReview(comment)
        #expect(await click(flow, .comment) == nil)
        #expect(f.written == [comment, comment])
        await f.end()
    }

    // GitHub gets half a minute to list a review before a read without it counts at all, and then
    // half a minute more before a second one ends the wait.
    @Test(arguments: [([1, 30], [29, 1]), ([30, 29], [1])] as [([Double], [Double])])
    func eachHalfMinuteCounts(_ waits: [Double], _ then: [Double]) async throws {
        let (f, flow) = try await opened()
        let comment = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await click(flow, .comment) == .unknown)
        for wait in waits {
            await f.pollAnswered(after: wait)
            #expect(flow.waitsForPoll)
        }
        for wait in then { await f.pollAnswered(after: wait) }
        #expect(!flow.waitsForPoll)
        await f.end()
    }

    // A round can change the mark while the record of a review is saved. The last look at it stops
    // the review of any verdict, and its record goes.
    @Test(arguments: verdicts)
    func aMarkThatChangesDuringTheSaveStopsTheReview(_ verdict: ReviewEvent) async throws {
        let (f, flow) = try await opened()
        flow.summary = "Summary."
        try f.answerReview(try review(f, flow, verdict))
        let newer = f.findingsMark(at: Rows.at(-1))
        let (store, pr) = (f.store, f.pr)
        let saves = Recorder<Bool>()
        f.wall.onRead = {
            saves.record(true)
            store.change { $0.prs[pr]?.recommendation = newer }
        }
        #expect(
            await click(flow, verdict)
                == (verdict == .approve ? .approveRefused(.notSuggested) : .notOffered))
        #expect(saves.values.count == 1 && f.written.isEmpty)
        #expect(f.store.files[f.pr].submission == nil)
        await f.end()
    }

    // An answer with no review in it is as good as none.
    @Test func anAnswerWithoutAReviewIsUnsure() async throws {
        let (f, flow) = try await opened()
        let comment = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(comment)] = .success(Data("{}".utf8))
        #expect(await click(flow, .comment) == .unknown)
        #expect(flow.waitsForPoll && f.polls.values.count == 1)
        await f.end()
    }

    // The review is read back, and one that isn't there as it was sent is said so and never sent
    // again: another verdict, summary, commit or comment. The form stays shut for that head, also
    // after a restart, with the text still in it.
    @Test(arguments: 0..<4)
    func aReviewThatDiffersOnGitHubIsSaidSo(_ part: Int) async throws {
        let (f, flow) = try await opened()
        flow.summary = "Summary."
        try f.answerReview(try review(f, flow, .comment)) { saved in
            switch part {
            case 0: saved.state = .changesRequested
            case 1: saved.body = "Summary."
            case 2: saved.commit = ReviewData.oldHex
            default: saved.comments = []
            }
        }
        let refusal = await click(flow, .comment)
        #expect(refusal == .differs && refusal?.linksToGitHub == true)
        #expect(flow.submitted?.differs == true && !flow.waitsForPoll && !flow.canEdit)
        let next = try await f.restart()
        next.answerFresh(pending: .some(nil))
        let again = next.findingsFlow()
        try again.open(next.pr)
        #expect(again.submitted?.differs == true && again.summary == "Summary.")
        for verdict in Self.verdicts { #expect(await click(again, verdict) == .notOffered) }
        #expect(next.github.calls.isEmpty)
        await next.end()
    }

    // GitHub ends lines its own way and drops white space at the end, which is no difference.
    @Test func anotherKindOfLineEndIsNoDifference() async throws {
        let (f, flow) = try await opened()
        flow.summary = "One.\nTwo.  \n"
        flow.ticked = [0]
        try f.answerReview(try review(f, flow, .comment)) { $0.body = "One.\r\nTwo." }
        #expect(await click(flow, .comment) == nil)
        #expect(f.store.files[f.pr].submission == nil)
        await f.end()
    }

    // GitHub gave the review an ID, but the read back doesn't list it yet: it went, so nothing goes
    // again, and the read after the next poll settles it by that ID.
    @Test func aReviewTheReadDoesNotListYetIsCheckedAgain() async throws {
        let (f, flow) = try await opened()
        let comment = try review(f, flow, .comment)
        try f.answerReview(comment)
        f.answerOwn([])
        #expect(await click(flow, .comment) == nil)
        #expect(flow.submitted != nil && flow.submitted?.differs == false && !flow.canEdit)
        #expect(await click(flow, .comment) == .notOffered)
        // However long GitHub takes, a review with an ID did go.
        await f.notFound()
        await f.notFound()
        #expect(flow.submitted != nil)
        f.answerOwn([try #require(DraftAnswers.saved(comment))])
        await f.pollAnswered()
        #expect(flow.submitted == nil && f.store.files[f.pr].submission == nil)
        #expect(f.written == [comment])
        await f.end()
    }

    // How the read back of a review that GitHub took can leave it.
    enum ReadBack: CaseIterable { case fails, notListedYet, differs }

    // A review that's on GitHub stays remembered when a new round starts, so one that fails or is
    // stopped leaves the old result shut, however the read back went. A later read still settles
    // it.
    @Test(arguments: ReadBack.allCases)
    func aFailedNewRoundNeverOffersWhatWentAgain(_ readBack: ReadBack) async throws {
        let (f, flow) = try await opened()
        flow.summary = "Summary."
        let comment = try review(f, flow, .comment)
        try f.answerReview(comment) { if readBack == .differs { $0.body = "Changed." } }
        switch readBack {
        case .fails: f.github.answers[DraftQueries.ownReviewsName] = .failure(.timedOut)
        case .notListedYet: f.answerOwn([])
        case .differs: break
        }
        #expect(await click(flow, .comment) == (readBack == .differs ? .differs : nil))
        f.writes.forget(f.pr)
        let next = try await f.restart()
        next.answerFresh(pending: .some(nil))
        let again = next.findingsFlow()
        try again.open(next.pr)
        #expect(again.submitted != nil && !again.canEdit && again.summary == "Summary.")
        for verdict in Self.verdicts { #expect(await click(again, verdict) == .notOffered) }
        #expect(next.written.isEmpty)
        if readBack != .differs {
            next.answerOwn([try #require(DraftAnswers.saved(comment))])
            await next.pollAnswered()
            #expect(next.store.files[next.pr].submission == nil)
            #expect(again.run?.findings.map(\.state) == [.submitted, .submitted, .submitted, .open])
        }
        await next.end()
    }

    // The new round gives a result, also on the same commit: that one can go, and what you typed
    // on the one before it is still there to read.
    @Test func aNewResultCanGoAfterAReviewThatDiffers() async throws {
        let (f, flow) = try await opened()
        flow.summary = "Summary."
        try f.answerReview(try review(f, flow, .comment)) { $0.body = "Changed." }
        #expect(await click(flow, .comment) == .differs)
        f.writes.forget(f.pr)
        let mark = f.findingsMark(at: Rows.at(-1))
        #expect(await f.store.files.save(f.pr) { $0.add(ReviewRun(mark)) })
        await f.setMark(mark)
        let next = f.findingsFlow()
        try next.open(f.pr)
        #expect(next.canEdit && next.ticked == [0, 1, 2] && next.summary.isEmpty)
        #expect(f.store.files[f.pr].earlierTexts(besides: next.run) == ["Summary."])
        next.summary = "The second one."
        try f.answerReview(try review(f, next, .comment)) { $0.id = "PRR_second" }
        #expect(await click(next, .comment) == nil)
        #expect(f.written.count == 2)
        // What went before counts as gone, so it can't go once more.
        #expect(
            f.store.files[f.pr].runs.first?.findings.map(\.state)
                == [.submitted, .submitted, .submitted, .open])
        #expect(f.store.files[f.pr].earlierTexts(besides: next.run) == ["Summary."])
        await f.end()
    }

    // How somebody can change a review on GitHub after it went.
    enum Change: CaseIterable { case summary, comment, verdict, commitGone }

    // A review without an answer that was changed on GitHub since doesn't look like the one that
    // was sent. It can still be that one, so no number of reads ends the wait, not even when it's
    // gone later, and nothing goes again.
    @Test(arguments: Change.allCases)
    func anUnsureReviewThatWasChangedNeverEndsTheWait(_ change: Change) async throws {
        let (f, flow) = try await opened()
        flow.summary = "Summary."
        let comment = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await click(flow, .comment) == .unknown)
        let next = try await f.restart()
        next.answerFresh(pending: .some(nil))
        var changed = try #require(DraftAnswers.saved(comment))
        switch change {
        case .summary: changed.body = changed.body.replacing("Summary", with: "Summmary")
        case .comment: changed.comments = []
        case .verdict: changed.state = .dismissed
        case .commitGone: changed.commit = nil
        }
        next.answerOwn([changed])
        await next.notFound()
        await next.notFound()
        let again = next.findingsFlow()
        try again.open(next.pr)
        #expect(again.waitsForPoll && !again.canEdit && again.summary == "Summary.")
        next.answerOwn([])
        await next.notFound()
        await next.notFound()
        #expect(again.waitsForPoll && next.store.files[next.pr].submission != nil)
        for verdict in Self.verdicts { #expect(await click(again, verdict) == .unclear) }
        await #expect(throws: ApproveRefusal.unclear) {
            try await next.approver.approve(next.pr, click: UserClick())
        }
        #expect(next.written.isEmpty)
        // Only the user's own click opens the form, with everything still in it.
        again.checked(isThere: false, click: UserClick())
        #expect(!again.waitsForPoll && again.canEdit && again.summary == "Summary.")
        #expect(again.ticked == [0, 1, 2] && next.written.isEmpty)
        await next.end()
    }

    // The user looked and the changed review is there: what went is Submitted for good, as after a
    // read that finds it, and nothing goes. Only for a comment does the row say so by itself, as a
    // poll shows the others as GitHub has them.
    @Test(arguments: verdicts)
    func aReviewTheUserFoundCountsAsSubmitted(_ verdict: ReviewEvent) async throws {
        let (f, flow) = try await opened()
        flow.summary = "Summary."
        flow.edit(3, "My nit.")
        let write = try review(f, flow, verdict)
        f.github.answers[FakeGitHub.key(write)] = .failure(.unknownOutcome("HTTP 502"))
        _ = await click(flow, verdict)
        let steps = Recorder<String>()
        let next = try await f.restart(git: AnsweringGit(steps))
        var changed = try #require(DraftAnswers.saved(write))
        changed.body = "Changed."
        next.answerOwn([changed])
        await next.pollAnswered()
        var request = try Rows.pull(next.pr.text)
        request.headSHA = next.head.hex
        let again = next.findingsFlow()
        try again.open(next.pr)
        again.checked(isThere: true, click: UserClick())
        #expect(!again.waitsForPoll && next.store.files[next.pr].submission == nil)
        let reviewed = next.writes.reviewedHere(Rows.answer(toReview: [request]))
        #expect(reviewed.mapValues(\.verdict) == (verdict == .comment ? [next.pr: .comment] : [:]))
        await next.seen?.idle()
        #expect(steps.values.first?.hasPrefix("update-ref") == true)
        let last = try await next.restart()
        await last.pollAnswered()
        let after = last.findingsFlow()
        try after.open(last.pr)
        #expect(after.run?.findings.map(\.state) == [.submitted, .submitted, .submitted, .open])
        #expect(after.summary.isEmpty && after.run?.typedTexts.count == 1)
        #expect(next.written.isEmpty && last.github.calls.isEmpty)
        await last.end()
    }

    // The review the user says yes to isn't what was sent, so GitHub may not have their words. The
    // summary and each finding they changed stay as earlier text, once each, also after a restart
    // and a new round.
    @Test func whatYouTypedStaysWhenTheUserSaysItsThere() async throws {
        let (f, flow) = try await opened()
        flow.summary = "Summary."
        flow.edit(0, "My bug.")
        flow.edit(3, "My nit.")
        let write = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(write)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await click(flow, .comment) == .unknown)
        var other = try #require(DraftAnswers.saved(write))
        other.body = "Another review of mine."
        f.answerOwn([other])
        await f.pollAnswered()
        flow.checked(isThere: true, click: UserClick())
        #expect(!flow.waitsForPoll && flow.ticked.isEmpty)
        let bug = FlowFixture.findings[0].placeText + "\nMy bug."
        let nit = FlowFixture.findings[3].placeText + "\nMy nit."
        #expect(f.store.files[f.pr].earlierTexts(besides: flow.run) == ["Summary.", bug])
        let next = try await f.restart()
        await next.setMark(next.findingsMark(at: Rows.at(-1)))
        let again = next.findingsFlow()
        try again.open(next.pr)
        #expect(
            next.store.files[next.pr].earlierTexts(besides: again.run) == ["Summary.", bug, nit])
        #expect(f.written == [write] && next.github.calls.isEmpty)
        await next.end()
    }

    // A reply in a thread is a review on GitHub too, but never one that Bifrost sent, so it doesn't
    // keep the wait. And while only a read can settle it, the click of the user does nothing.
    @Test func aReplyOfYoursDoesNotKeepTheWait() async throws {
        let (f, flow) = try await opened()
        let comment = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await click(flow, .comment) == .unknown)
        for isThere in [true, false] { flow.checked(isThere: isThere, click: UserClick()) }
        #expect(flow.waitsForPoll)
        let answer = OwnReview.Comment(path: "src/a.swift", line: 3, body: "Done.")
        f.answerOwn([
            OwnReview(
                id: "PRR_reply", state: .commented, commit: f.head.hex, body: "",
                comments: [answer], isReply: true)
        ])
        await f.notFound()
        #expect(!flow.waitsForPoll && flow.canEdit)
        await f.end()
    }

    // The read of your reviews gives the latest 20. When all of them are newer than the send, the
    // one that was sent can be behind them, so it isn't "not there", and only the user can say.
    @Test(arguments: [(19, false), (20, false), (20, true)])
    func aReadThatMayNotReachTheSendProvesNothing(_ count: Int, _ hasOlder: Bool) async throws {
        let (f, flow) = try await opened()
        f.answerFresh(pending: .some(nil), own: ["PRR_0"])
        let comment = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await click(flow, .comment) == .unknown)
        let answer = OwnReview.Comment(path: "src/a.swift", line: 3, body: "Done.")
        let replies = (0..<count).map {
            OwnReview(
                id: "PRR_\(hasOlder ? $0 : $0 + 1)", state: .commented, commit: f.head.hex,
                body: "", comments: [answer], isReply: true)
        }
        f.answerOwn(replies)
        await f.notFound()
        await f.notFound()
        let reaches = count < 20 || hasOlder
        #expect(flow.waitsForPoll == !reaches && flow.canEdit == reaches)
        #expect(f.writes.isUnclear(f.pr) == !reaches)
        if !reaches {
            #expect(await click(flow, .comment) == .unclear)
            f.answerOwn(replies.dropFirst() + [try #require(DraftAnswers.saved(comment))])
            await f.pollAnswered()
            #expect(f.store.files[f.pr].submission == nil)
        }
        #expect(f.written == [comment])
        await f.end()
    }

    // An older Bifrost can find a review that a newer one sent, but not read the result it came
    // from. It can't mark what went there, so the record stays for the newer one, which then does.
    @Test func aFoundReviewOfAnUnreadRunKeepsItsRecord() async throws {
        let (f, flow) = try await opened()
        let comment = try review(f, flow, .comment)
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        #expect(await click(flow, .comment) == .unknown)
        let (older, _) = try await f.restartWithAnUnreadRun()
        let sent = try #require(DraftAnswers.saved(comment))
        older.answerOwn([sent])
        await older.pollAnswered()
        await older.pollAnswered()
        #expect(older.store.files[older.pr].submission?.githubID == sent.id)
        // It went, so it holds nothing else back.
        #expect(!older.writes.waitsForPoll(older.pr))
        await ended(older.store.close())
        var fields = try older.savedFields()
        var run = try #require(fields["runs"]?.array?.first?.object)
        run["sent"] = nil
        fields["runs"] = [.object(run)]
        try JSONEncoder().encode(JSONValue.object(fields)).write(
            to: older.layout.reviewFile(older.pr))
        let newer = try await FlowFixture(earlier: f.folder)
        newer.answerOwn([sent])
        let again = newer.findingsFlow()
        try again.open(newer.pr)
        #expect(!again.canEdit)
        await newer.pollAnswered()
        #expect(again.run?.findings.map(\.state) == [.submitted, .submitted, .submitted, .open])
        #expect(newer.store.files[newer.pr].submission == nil)
        await newer.end()
    }

    // A saved run that this Bifrost can't read may hold what you typed and what already went, so
    // the form never opens on one made up from the row, and nothing goes. The run stays in the
    // file as it is.
    @Test func aRunBifrostCannotReadIsNeverReplaced() async throws {
        let (f, flow) = try await opened()
        try f.answerReview(try review(f, flow, .comment))
        #expect(await click(flow, .comment) == nil)
        flow.summary = "One more thing."
        let steps = Recorder<String>()
        let (next, run) = try await f.restartWithAnUnreadRun(git: AnsweringGit(steps))
        next.answerFresh(pending: .some(nil))
        let again = next.findingsFlow()
        #expect(openRefusal(again, next.pr) == .resultUnread)
        #expect(again.run == nil && !again.canEdit)
        again.summary = "Typed over."
        for verdict in Self.verdicts { #expect(await click(again, verdict) == .notOffered) }
        await #expect(throws: ApproveRefusal.resultUnread) {
            try await next.approver.approve(next.pr, click: UserClick())
        }
        #expect(next.github.calls.isEmpty)
        #expect(await next.store.files.save(next.pr) { $0.earlier = ["Kept."] })
        #expect(try next.savedFields()["runs"] == [run])
        // A new review has a result Bifrost can read, so that one can go.
        let mark = next.findingsMark(at: Rows.at(-1))
        #expect(await next.store.files.save(next.pr) { $0.add(ReviewRun(mark)) })
        await next.setMark(mark)
        #expect(openRefusal(again, next.pr) == nil && again.canEdit && again.ticked == [0, 1, 2])
        #expect(try next.savedFields()["runs"]?.array?.first == run)
        await next.end()
    }

    // The row shows the send while it runs, then the result for the time of the hold, then You
    // commented until a poll shows the comment.
    @Test func theRowShowsTheProgressOfASend() async throws {
        let (f, flow) = try await opened()
        try f.answerReview(try review(f, flow, .comment))
        var request = try Rows.pull(f.pr.text)
        request.headSHA = f.head.hex
        let answer = Rows.answer(toReview: [request])
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        let send = Task { await self.click(flow, .comment) }
        #expect(await gate.waitUntilHolding(1))
        #expect(f.writes.progress(f.pr) == .running(.comment) && flow.busy)
        gate.open()
        #expect(await ended(send) == nil)
        #expect(f.writes.progress(f.pr) == .confirmed(.comment))
        let reviewed = f.writes.reviewedHere(answer)
        #expect(reviewed.mapValues(\.verdict) == [f.pr: .comment])
        let row = ReviewRows.toReview(
            answer, f.store.state, ReviewsConfig(), reviewedHere: reviewed, now: Rows.now
        ).first
        #expect(row?.toReviewState == .youCommented)
        await f.end()
    }
}
