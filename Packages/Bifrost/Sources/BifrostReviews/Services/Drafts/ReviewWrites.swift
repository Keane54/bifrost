// The progress and the result of the review writes of the For review rows
// (docs/behaviour/reviews.md, "Approve"): an approval (ApproveFlow), and a review that a submission
// sent (Submitter). One object serves the open store, so they and the rows read one model of a
// write on a row.
// - A PR has at most one write that runs. A second Approve waits for the result of the approval
//   that runs. Another write of the PR while one runs sends nothing.
// - The progress of each write shows on its row (ReviewWriteProgress): running while the reads
//   and the writes run, then confirmed for the time of hold on the injected clock after GitHub
//   confirmed it. A refusal ends the progress at once. While a PR has a progress, its row stays
//   when a poll drops the PR (held, ReviewRows.holding). At the end of a progress, progressEnded
//   builds the rows again, so such a row goes.
// - After GitHub confirmed a write, the For review row says You approved, You requested changes or
//   You commented until a poll shows that review on the head (reviewedHere). GitHub can take a
//   moment to list a new review, and the row must not offer the same write again in that time.
//   A new review round of the PR also ends it (forget): the user acts on the request again.
//   Each review that GitHub confirmed also goes to confirmedReview with the For review PR from the
//   start of its write and GitHub's time for it, so the PR gets its Reviewed mark at once
//   (ReviewsWatcher.noteReview), even when a poll has dropped the request by then.
// - While a submission of the PR may have something on GitHub that no read has settled (Submitter),
//   no approval goes (waitsForPoll).
import BifrostFoundation
import Foundation
import Observation

// What a review write gives back once GitHub confirmed it: the head commit the review is on, and
// GitHub's time for it (submittedAt), which is nil when the answer didn't have one.
package struct SubmittedReview: Sendable, Equatable {
    package var head: String
    package var at: Date?

    package init(head: String, at: Date? = nil) {
        self.head = head
        self.at = at
    }
}

@MainActor
@Observable
package final class ReviewWrites {
    // The time that a row shows the result of a write and stays after GitHub confirmed it.
    nonisolated package static let hold = Duration.seconds(3)

    // The write of a PR: it runs, or GitHub confirmed it and the timer ends the time that its row
    // shows that.
    private enum Write {
        // An approval runs, with its result. A second Approve waits for it.
        case approving(Task<Result<Void, ApproveRefusal>, Never>)
        case confirmed(ReviewVerdict, TimerSlot)
    }

    // The write of each PR with a progress.
    private var writes: [PRKey: Write] = [:]

    // The review that the user gave here on each PR, after GitHub confirmed the write, until a
    // poll shows it. Only in memory: after a start, the polls decide.
    @ObservationIgnored private var reviewedHeads: [PRKey: ConfirmedReview] = [:]

    // Called with each review that GitHub confirmed, beside reviewedHeads, and the For review PR
    // it went on, so the PR gets its Reviewed mark at once (ReviewsWatcher.noteReview). A review
    // of a PR that the last answer didn't list when its write started doesn't come here. The
    // default does nothing.
    @ObservationIgnored package var confirmedReview:
        @MainActor (PullRequest, ConfirmedReview) -> Void = { _, _ in }

    // The For review PR of the last good answer, or nil. The default gives nil.
    @ObservationIgnored package var requested: @MainActor (PRKey) -> PullRequest? = { _ in nil }

    // The For review PR of each write as it was when the write started. A poll can drop the
    // request before GitHub confirms the write, and the mark still needs the PR's title and author.
    // Only in memory, and the entry goes when the write ends, however it ends.
    @ObservationIgnored private var requests: [PRKey: PullRequest] = [:]

    // What's saved of your review of each PR, with the submission that may have something on GitHub
    // (SavedReview.submission).
    @ObservationIgnored package let files: ReviewFiles
    // The For review PR of each review a submission sends (mayBeReviewed). Only in memory: after a
    // start, the last good answer gives it.
    @ObservationIgnored private var unsureRequests: [PRKey: PullRequest] = [:]

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let progressEnded: @MainActor () -> Void
    // The refs of the commits of your reviews, or nil without clones.
    @ObservationIgnored package let seen: SeenCommits?

    // files keeps what's saved of your review of each PR. The clock runs the time of hold.
    // progressEnded builds the rows again, with no poll. seen keeps the commit of each review that
    // goes.
    package init(
        files: ReviewFiles, clock: any Clock<Duration>,
        progressEnded: @escaping @MainActor () -> Void = {}, seen: SeenCommits? = nil
    ) {
        self.files = files
        self.clock = clock
        self.progressEnded = progressEnded
        self.seen = seen
    }

    // The progress of the write of the PR, or nil.
    package func progress(_ pr: PRKey) -> ReviewWriteProgress? {
        switch writes[pr] {
        case .approving?: .running(.approve)
        case .confirmed(let review, _)?: .confirmed(review)
        case nil: nil
        }
    }

    // The PRs whose write runs now.
    package var running: Set<PRKey> {
        Set(writes.keys.filter(isRunning))
    }

    // The PRs with a progress. Their rows stay when a poll drops them (ReviewRows.holding).
    package var held: Set<PRKey> { Set(writes.keys) }

    // The task of the timer of the confirmed write of the PR, or nil. A test waits for it.
    package func holdTask(_ pr: PRKey) -> Task<Void, Never>? {
        if case .confirmed(_, let timer)? = writes[pr] { timer.task } else { nil }
    }

    // The reviews of the user that GitHub confirmed and that the answer does not show yet, by PR,
    // each with its head commit (ToReviewRules: You approved, You requested changes and You
    // commented). A review that the answer shows on its head, a PR that is not in the answer and a
    // PR with a new head leave the list.
    package func reviewedHere(_ answer: PollAnswer) -> [PRKey: ConfirmedReview] {
        reviewedHeads = reviewedHeads.filter { pr, review in
            guard let request = answer.toReview.first(where: { $0.key == pr }),
                request.headSHA == review.head
            else { return false }
            return ToReviewRules.reviewOnHead(request.viewerReviews, head: review.head)
                != review.verdict
        }
        return reviewedHeads
    }

    // A new review round of the PR starts (ReviewRounds.reviewStarted): the user acts on the
    // request again, so the review that GitHub confirmed here no longer decides the row. The
    // round and the polls give the state again, so the draft of the new round shows at its end.
    // A poll never shows a comment, so without this a kept comment would hide that draft until
    // the head moves. The record of a review that went stays, as the round can fail, and the old
    // result would then offer it again.
    package func forget(_ pr: PRKey) { reviewedHeads[pr] = nil }

    // True while a review of the PR may have gone and no read has settled it, also after a restart.
    // While an approval runs, its own progress says so.
    package func waitsForPoll(_ pr: PRKey) -> Bool {
        files[pr].submission?.isOpen == true && !isRunning(pr)
    }

    // True while only you can end that wait: GitHub has a new review of yours that isn't what was
    // sent, but may be it, or so many new ones that it can be behind them.
    package func isUnclear(_ pr: PRKey) -> Bool {
        waitsForPoll(pr) && files[pr].submission?.isUnclear == true
    }

    // The review of this run that GitHub has, but that Bifrost couldn't compare yet or that differs
    // from what was sent. Nothing more goes from the form of that run, or the same findings could
    // go twice. The result of a new round can go.
    package func submitted(_ pr: PRKey, of run: ReviewRun) -> Submission? {
        guard let submission = files[pr].submission, !submission.isOpen,
            submission.review?.run == run.id
        else { return nil }
        return submission
    }

    // A review of your draft may go to GitHub (Submitter). Its For review PR is kept now, as a poll
    // drops the request once GitHub has the review.
    package func mayBeReviewed(_ pr: PRKey) {
        if let request = requested(pr) { unsureRequests[pr] = request }
    }

    // GitHub has a review of your draft, on the commit.
    package func reviewedFromDraft(_ pr: PRKey, _ review: ConfirmedReview, on commit: CommitID) {
        seen?.sent(commit, pr)
        reviewed(pr, review)
        progressEnded()
    }

    // An unsettled review turned out to be there: the row and the Reviewed mark show it.
    private func reviewed(_ pr: PRKey, _ confirmed: ConfirmedReview) {
        reviewedHeads[pr] = confirmed
        if let request = unsureRequests.removeValue(forKey: pr) ?? requested(pr) {
            confirmedReview(request, confirmed)
        }
    }

    // MARK: - The writes

    // The approval of the PR that runs, or nil.
    func approval(_ pr: PRKey) -> Task<Result<Void, ApproveRefusal>, Never>? {
        if case .approving(let approval)? = writes[pr] { approval } else { nil }
    }

    // Start an approval of the PR: work runs in its own task and gives the head commit that GitHub
    // confirmed the approval of, with GitHub's time for it. nil when a write of the PR runs: then
    // nothing starts. The task runs on the main actor after this call stored it, so its end
    // changes it.
    func approve(
        _ pr: PRKey,
        _ work: @escaping @MainActor () async throws(ApproveRefusal) -> SubmittedReview
    ) -> Task<Result<Void, ApproveRefusal>, Never>? {
        guard !isRunning(pr) else { return nil }
        stopHold(pr)
        requests[pr] = requested(pr)
        let approval = Task { () async -> Result<Void, ApproveRefusal> in
            do throws(ApproveRefusal) {
                let review = try await work()
                self.confirmed(pr, .approve, review)
                return .success(())
            } catch {
                self.requests[pr] = nil
                self.endProgress(pr)
                return .failure(error)
            }
        }
        writes[pr] = .approving(approval)
        return approval
    }

    // MARK: - The steps

    private func isRunning(_ pr: PRKey) -> Bool {
        switch writes[pr] {
        case .approving?: true
        case .confirmed?, nil: false
        }
    }

    // A new write ends the time that the row shows an earlier one.
    private func stopHold(_ pr: PRKey) {
        if case .confirmed(_, let timer)? = writes[pr] { timer.stop() }
    }

    // GitHub confirmed the write of the review on the head of the PR. The row shows it for the
    // time of hold, then the state of the review until a poll shows it (reviewedHere). A refusal
    // ends the progress at once (endProgress).
    private func confirmed(_ pr: PRKey, _ verdict: ReviewVerdict, _ review: SubmittedReview) {
        let confirmed = ConfirmedReview(verdict, head: review.head, at: review.at)
        reviewedHeads[pr] = confirmed
        if let commit = CommitID(review.head) { seen?.sent(commit, pr) }
        let timer = TimerSlot(clock: clock)
        writes[pr] = .confirmed(verdict, timer)
        timer.start(after: Self.hold) { [weak self] in self?.endProgress(pr) }
        if let request = requests.removeValue(forKey: pr) { confirmedReview(request, confirmed) }
    }

    // Remove the progress of the PR, and build the rows again.
    private func endProgress(_ pr: PRKey) {
        writes[pr] = nil
        progressEnded()
    }
}
