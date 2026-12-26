// The Approve button of the For review tab (docs/behaviour/reviews.md, "Approve"). Only a click of
// the user starts an approval: the button makes the UserClick in its action.
// - The flow approves while the PR has a mark with no draft that lets the user approve (Claude
//   suggests Approve, or the user deleted Claude's draft with Approve instead) and no round runs
//   or waits. Approve never submits a draft review: on Claude's old Approve draft, and on a
//   finding above a nit, the row opens the Review panel first (ReviewsPanelModel.approve).
// - Just before the write, Bifrost reads the PR again (DraftQueries.fresh) and refuses when the PR
//   changed or that read has no pass of CI on the reviewed commit (ApproveGuard.refusal). The
//   mark must still be the mark of the click. A refused approval is never kept for later: once CI
//   passes, it takes another click.
// - Nothing goes either unless the review was one of every change: its saved result has exactly one
//   merge base, for the branch the PR is for now (ApproveGuard.isWhole). A new review is the way
//   on, never a question, as saying yes to one isn't looking at the changes.
// - The one write approves the reviewed commit with no text (ApproveGuard.write).
// - While a submission of the PR may have something on GitHub that no read has settled, nothing
//   goes (ReviewWrites.waitsForPoll). The click asks for a poll, which checks it (Submitter).
// - Nothing goes either for a PR whose saved file Bifrost has to leave alone (ReviewFiles.shut), or
//   whose result there it can't read, as that may hold a review that's on its way.
// - Nor does anything go while the user has ticked a nit, typed something on the result or has
//   something in the draft, which a plain approval leaves out. What already went leaves nothing
//   out.
// - A write that GitHub can have made is never sent again by itself. A poll follows an approval
//   and an unknown result, so the row shows the true state on GitHub.
// - A call while an approval of the PR runs sends nothing: it waits for that approval and gives its
//   result.
// - ReviewWrites runs each approval in its own task and keeps the progress that the row shows,
//   the hold after GitHub confirmed it, and You approved until a poll shows the approval.
// - The reason of GitHub goes to the Event log; the refusal gives the friendly text. One of
//   Bifrost's own is in the log as well, as you may not be there any more to read it.
import BifrostFoundation
import Foundation

@MainActor
package final class ApproveFlow {
    private let store: ReviewsStore
    private let github: GitHubClient
    private let writes: ReviewWrites
    private let viewer: @MainActor () -> String?
    private let ended: @MainActor () -> Void
    private let log: LogWriter

    // writes keeps the progress of each approval on its row. viewer gives the login of the last
    // good poll. ended asks for a poll. log is the Event log.
    package init(
        store: ReviewsStore, github: GitHubClient, writes: ReviewWrites,
        viewer: @escaping @MainActor () -> String?,
        ended: @escaping @MainActor () -> Void = {},
        log: LogWriter = .none
    ) {
        self.store = store
        self.github = github
        self.writes = writes
        self.viewer = viewer
        self.ended = ended
        self.log = log
    }

    // Approve the PR. A call while an approval of the PR runs sends nothing, and gives the result
    // of that approval when it ends.
    package func approve(_ pr: PRKey, click: UserClick) async throws(ApproveRefusal) {
        if let approval = writes.approval(pr) {
            try await approval.value.get()
            return
        }
        do throws(ApproveRefusal) {
            try await start(pr, click: click)
        } catch {
            if let record = LogRecord.refused(.on(pr, Self.approving), pr, error) {
                log.record(record)
            }
            throw error
        }
    }

    private func start(_ pr: PRKey, click: UserClick) async throws(ApproveRefusal) {
        guard store.isOpen, let viewer = viewer() else { throw .notReady }
        if let shut = store.files.shut(pr) { throw .shut(shut) }
        if writes.isUnclear(pr) { throw .unclear }
        if writes.waitsForPoll(pr) {
            ended()
            throw .waitsForPoll
        }
        guard let mark = offeredMark(pr) else { throw .notSuggested }
        let run = try run(pr, of: mark)
        let approval = writes.approve(pr) { () async throws(ApproveRefusal) -> SubmittedReview in
            try await self.send(pr, viewer: viewer, mark: mark, run: run, click: click)
        }
        guard let approval else { throw .notSuggested }
        try await approval.value.get()
    }

    // The result the approval is of. It throws while something you wrote or ticked would be left
    // out.
    private func run(
        _ pr: PRKey, of mark: RecommendationMark
    ) throws(ApproveRefusal) -> ReviewRun {
        guard let run = store.files[pr].run(of: mark) else { throw .resultUnread }
        guard ApproveGuard.isWhole(run.base) else { throw .notWhole }
        if FindingsPlan.offers(mark), run.hasMoreToSend, writes.submitted(pr, of: run) == nil {
            throw .hasMoreToSend
        }
        if !store.files[pr].draft.isSpent { throw .draftWaits }
        return run
    }

    // The approval itself: the fresh read, the checks and the one write. The result is the head
    // commit that the write approved, as the guard refuses a head that is not the reviewed one,
    // with GitHub's time for the approval.
    private func send(
        _ pr: PRKey, viewer: String, mark: RecommendationMark, run: ReviewRun, click: UserClick
    ) async throws(ApproveRefusal) -> SubmittedReview {
        let fresh: FreshPR
        do throws(GitHubError) {
            fresh = try await DraftQueries.fresh(pr, viewer: viewer, approval: true, on: github)
        } catch {
            log.record(.notRead(pr, error))
            throw .readFailed(error)
        }
        log.worked(.reading(pr))
        // A round can start or end during the read and change the mark, and you can have typed or
        // ticked something by then.
        guard offeredMark(pr) == mark else { throw .notSuggested }
        _ = try self.run(pr, of: mark)
        let refusal = ApproveGuard.refusal(
            fresh, viewer: viewer, mark: mark, base: run.base)
        if let refusal { throw refusal }
        guard
            let write = ApproveGuard.write(
                fresh, pr: pr, mark: mark, base: run.base, click: click)
        else { throw .guardRefused }
        guard store.isOpen else { throw .notReady }
        let answer: Data
        do throws(GitHubError) {
            answer = try await github.write(write)
        } catch {
            throw failure(error, pr: pr)
        }
        let answered = ApproveGuard.outcome(answer, of: write)
        if answered == nil { log.worked(.on(pr, Self.approving)) }
        // The next poll shows the true state on GitHub.
        ended()
        if let answered { throw answered }
        return SubmittedReview(head: fresh.headSHA.hex, at: write.submittedAt(answer))
    }

    // The mark of the PR while Approve approves what it suggests: a mark with no draft, and no
    // round of the PR that runs or waits. Else nil.
    private func offeredMark(_ pr: PRKey) -> RecommendationMark? {
        let state = store.state
        guard let prState = state.prs[pr], let mark = prState.recommendation,
            ApproveGuard.isApprovable(mark),
            mark.reviewID == nil, prState.round == nil,
            !state.queue.contains(where: { $0.pr == pr })
        else { return nil }
        return mark
    }

    // The refusal of a write that failed. A write that GitHub can have made asks for a poll.
    private func failure(_ error: GitHubError, pr: PRKey) -> ApproveRefusal {
        log.record(.notSent(.on(pr, Self.approving), "the approval", pr, error))
        if error.writeMayHaveHappened {
            ended()
            return .unknown
        }
        if case .refused(let line) = error, !line.isEmpty { return .refusedByGitHub }
        return .notSent(error)
    }

    private static let approving = "Approving"
}

extension LogRecord {
    // An approval that Bifrost itself stopped, which is no fault. nil for one that's in the log
    // with GitHub's reason already, and for one that only opens the review.
    fileprivate static func refused(
        _ task: LogTask, _ pr: PRKey, _ refusal: ApproveRefusal
    ) -> LogRecord? {
        switch refusal {
        case .readFailed, .notSent, .refusedByGitHub, .unknown, .hasMoreToSend, .draftWaits:
            return nil
        case .notApproved:
            return LogRecord(
                task, fault: .outside, "GitHub didn't approve \(pr.text).", why: refusal.message)
        default:
            return LogRecord(
                task, .info, fault: nil, "Bifrost didn't approve \(pr.text).",
                why: refusal.message)
        }
    }
}
