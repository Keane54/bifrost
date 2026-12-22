// The Approve button of the To review tab and of the Review panel (docs/behaviour/reviews.md,
// "Approve"). Only a click of the user starts an approval: the button makes the UserClick in its
// action.
// - The flow approves while the PR has a mark with no draft that lets the user approve (Claude
//   suggests Approve, or the user deleted Claude's draft with Approve instead) and no round runs
//   or waits. Approve never submits a draft review: on Claude's old Approve draft, and on a
//   finding above a nit, the row opens the Review panel first (ReviewsPanelModel.approve).
// - Just before the write, Bifrost reads the PR again (DraftQueries.fresh) and refuses when the PR
//   changed or that read has no pass of CI on the reviewed commit (ApproveGuard.refusal). The
//   mark must still be the mark of the click. A refused approval is never kept for later: once CI
//   passes, it takes another click.
// - When the PR is for another branch than at the review, or the review is from an older Bifrost
//   that didn't save it, nothing goes either. target is the branch the user then confirmed, and the
//   approval goes only while the PR is still for that one (ApproveGuard.targetRefusal).
// - The one write approves the reviewed commit with no text, or with the summary and the findings
//   that the user ticked in the Review panel (ApproveGuard.write).
// - An approval of the Review panel has its record on disk before it goes, and while it's unsettled
//   nothing more goes for the PR (ReviewWrites). The click asks for a poll, which checks it.
// - Nothing goes either for a PR whose saved file Bifrost has to leave alone (ReviewFiles.shut), or
//   whose result there it can't read, as that may hold a review that's on its way.
// - Nor does anything go for a review with more than one merge base, or from the row while the
//   user has ticked a nit or typed something in the panel, which a plain approval leaves out.
// - An approval of the Review panel (PanelApproval) goes only for the mark that the panel showed.
//   It never waits for an approval of the PR that runs, because that approval does not post what
//   the panel showed.
// - A write that GitHub can have made is never sent again by itself. A poll follows an approval
//   and an unknown result, so the row shows the true state on GitHub.
// - A call with no panel while an approval of the PR runs sends nothing: it waits for that
//   approval and gives its result.
// - ReviewWrites runs each approval in its own task and keeps the progress that the row shows,
//   the hold after GitHub confirmed it, and You approved until a poll shows the approval.
// - The reason of GitHub goes to the Event log; the refusal gives the friendly text.
import BifrostFoundation
import Foundation

@MainActor
package final class ApproveFlow {
    private let store: ReviewsStore
    private let github: GitHubClient
    private let writes: ReviewWrites
    private let viewer: @MainActor () -> String?
    private let ended: @MainActor () -> Void
    private let eventLine: @MainActor (String) -> Void

    // writes keeps the progress of each approval on its row. viewer gives the login of the last
    // good poll. ended asks for a poll. eventLine adds a line to the Event log.
    package init(
        store: ReviewsStore, github: GitHubClient, writes: ReviewWrites,
        viewer: @escaping @MainActor () -> String?,
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.store = store
        self.github = github
        self.writes = writes
        self.viewer = viewer
        self.ended = ended
        self.eventLine = eventLine
    }

    // Approve the PR. With no panel, a call while an approval of the PR runs sends nothing, and
    // gives the result of that approval when it ends. An approval of the Review panel sends its
    // post with the approval, and refuses while a write of the PR runs.
    package func approve(
        _ pr: PRKey, panel: PanelApproval? = nil, target: String? = nil, click: UserClick
    ) async throws(ApproveRefusal) {
        if let approval = writes.approval(pr) {
            guard panel == nil else { throw .busy }
            try await approval.value.get()
            return
        }
        guard store.isOpen, let viewer = viewer() else { throw .notReady }
        if let shut = store.files.shut(pr) { throw .shut(shut) }
        if writes.isUnclear(pr) { throw .unclear }
        if writes.waitsForPoll(pr) {
            ended()
            throw .waitsForPoll
        }
        guard let mark = offeredMark(pr, panel: panel != nil) else { throw .notSuggested }
        if let panel, panel.mark != mark { throw .notSuggested }
        guard let run = store.files[pr].run(of: mark) else { throw .resultUnread }
        if let base = run.base, base.mergeBases.count > 1 { throw .severalMergeBases }
        if panel == nil, FindingsPlan.offers(mark), run.hasMoreToSend { throw .hasMoreToSend }
        // The result is nil while a send of a review of the PR runs. The mark of Claude's draft
        // does not let the user approve, and the Review panel sends one write at a time.
        let approval = writes.approve(pr) { () async throws(ApproveRefusal) -> SubmittedReview in
            try await self.send(
                pr, viewer: viewer, mark: mark, panel: panel, target: target, click: click)
        }
        guard let approval else { throw panel == nil ? .notSuggested : .busy }
        try await approval.value.get()
    }

    // The approval itself: the fresh read, the checks and the one write. The result is the head
    // commit that the write approved, as the guard refuses a head that is not the reviewed one,
    // with GitHub's time for the approval.
    private func send(
        _ pr: PRKey, viewer: String, mark: RecommendationMark, panel: PanelApproval?,
        target: String?, click: UserClick
    ) async throws(ApproveRefusal) -> SubmittedReview {
        let fresh: FreshPR
        do throws(GitHubError) {
            fresh = try await DraftQueries.fresh(pr, viewer: viewer, approval: true, on: github)
        } catch {
            event("Reviews: GitHub couldn't load \(pr.text). It said: \(error.message)")
            throw .readFailed(error)
        }
        // A round can start or end during the read and change the mark.
        guard offeredMark(pr, panel: panel != nil) == mark else { throw .notSuggested }
        let refusal = ApproveGuard.refusal(
            fresh, viewer: viewer, mark: mark, panel: panel != nil, confirmed: target)
        if let refusal { throw refusal }
        guard
            let write = ApproveGuard.write(
                fresh, pr: pr, mark: mark, panel: panel, confirmed: target, click: click)
        else { throw .guardRefused }
        if let panel {
            let review = FindingsPlan.review(panel.run, .approve)
            guard await writes.willSend(review, of: panel.run, pr, fresh, on: mark.headSHA)
            else { throw .notSaved }
            // A round can change the mark during the save too.
            guard offeredMark(pr, panel: true) == mark else {
                writes.neverWent(pr)
                throw .notSuggested
            }
        }
        guard store.isOpen else { throw .notReady }
        let answer: Data
        do throws(GitHubError) {
            answer = try await github.write(write)
        } catch {
            throw failure(error, pr: pr, panel: panel != nil)
        }
        let answered = ApproveGuard.outcome(answer, of: write)
        if panel != nil {
            if let id = FindingsPlan.reviewID(answer, of: write) {
                writes.answered(pr, id: id)
            } else {
                writes.mayHaveGone(pr)
            }
        }
        // The ref of the reviewed commit goes with what's saved of the PR (SeenCommits.tidy), so a
        // result from before the runs gets its run now.
        if let run = store.files[pr].run(of: mark) { store.files.type(pr) { $0.add(run) } }
        // The next poll shows the true state on GitHub.
        ended()
        if let answered { throw answered }
        return SubmittedReview(head: fresh.headSHA.hex, at: write.submittedAt(answer))
    }

    // The mark of the PR while Approve approves: a mark with no draft, and no round of the PR that
    // runs or waits. The row only approves what the mark suggests. In the panel the user sees the
    // findings and can approve against the suggestion. Else nil.
    private func offeredMark(_ pr: PRKey, panel: Bool) -> RecommendationMark? {
        let state = store.state
        guard let prState = state.prs[pr], let mark = prState.recommendation,
            panel ? FindingsPlan.offers(mark) : ApproveGuard.isApprovable(mark),
            mark.reviewID == nil, prState.round == nil,
            !state.queue.contains(where: { $0.pr == pr })
        else { return nil }
        return mark
    }

    // The refusal of a write that failed. A write that GitHub can have made asks for a poll. The
    // record of an approval of the Review panel then stays until a read settles it.
    private func failure(_ error: GitHubError, pr: PRKey, panel: Bool) -> ApproveRefusal {
        if error.writeMayHaveHappened {
            event(
                "Reviews: Bifrost couldn't tell if GitHub saved the approval of \(pr.text). It "
                    + "said: \(error.message)")
            if panel { writes.mayHaveGone(pr) }
            ended()
            return .unknown
        }
        if panel { writes.neverWent(pr) }
        if case .refused(let line) = error, !line.isEmpty {
            event("Reviews: GitHub didn't take the approval of \(pr.text). It said: \(line)")
            return .refusedByGitHub
        }
        return .notSent(error)
    }

    // A line for the Event log, with each secret hidden.
    private func event(_ text: String) {
        eventLine(TokenMask.mask(text, token: nil))
    }
}
