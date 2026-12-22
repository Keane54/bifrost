// The progress and the result of the review writes of the To review rows
// (docs/behaviour/reviews.md, "Approve" and "The Review panel"): an approval of the Approve button
// (ApproveFlow), a send of Claude's draft review in the Review panel (DraftFlow) and a send of
// Claude's findings in the Review panel (FindingsFlow). One object serves the open store, so the
// flows, the rows and the Review panel read one model of a write on a row.
// - A PR has at most one write that runs. A second Approve waits for the result of the approval
//   that runs. Another write of the PR while one runs sends nothing.
// - The progress of each write shows on its row (ReviewWriteProgress): running while the reads
//   and the writes run, then confirmed for the time of hold on the injected clock after GitHub
//   confirmed it. A refusal ends the progress at once. While a PR has a progress, its row stays
//   when a poll drops the PR (held, ReviewRows.holding). At the end of a progress, progressEnded
//   builds the rows again, so such a row goes.
// - After GitHub confirmed a write, the To review row says You approved, You requested changes or
//   You commented until a poll shows that review on the head (reviewedHere). GitHub can take a
//   moment to list a new review, and the row must not offer the same write again in that time.
//   A new review round of the PR also ends it (forget): the user acts on the request again.
//   Each review that GitHub confirmed also goes to confirmedReview with the To review PR from the
//   start of its write and GitHub's time for it, so the PR gets its Reviewed mark at once
//   (ReviewsWatcher.noteReview), even when a poll has dropped the request by then.
// - A review write of the findings form that GitHub may have made is never sent again by itself.
//   The PR then waits for a good answer of a poll that started after the result (waitsForPoll),
//   and the form sends nothing for it in that time.
// - A poll can't see a plain comment, so an unsure Comment waits for a check of the user's own
//   reviews on the PR instead, which runs after each good poll. If GitHub has it, the row says
//   You commented and nothing goes again for that head. GitHub can take a moment to list a new
//   review, so one read without it proves nothing: the wait ends after two good ones, half a
//   minute apart. If a read fails, the next poll tries again.
// - The record of a Comment is on disk before it goes (willSend), so a quit or a crash in the
//   middle leaves it unsure, and the next start waits and checks as above. It never goes again by
//   itself.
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
        // A send of a review with the event runs. Its flow refuses a second action.
        case sending(DraftEvent)
        case confirmed(ReviewVerdict, TimerSlot)
    }

    // The write of each PR with a progress.
    private var writes: [PRKey: Write] = [:]

    // The review that the user gave here on each PR, after GitHub confirmed the write, until a
    // poll shows it. Only in memory: after a start, the polls decide.
    @ObservationIgnored private var reviewedHeads: [PRKey: ConfirmedReview] = [:]

    // Called with each review that GitHub confirmed, beside reviewedHeads, and the To review PR
    // it went on, so the PR gets its Reviewed mark at once (ReviewsWatcher.noteReview). A review
    // of a PR that the last answer didn't list when its write started doesn't come here. The
    // default does nothing.
    @ObservationIgnored package var confirmedReview:
        @MainActor (PullRequest, ConfirmedReview) -> Void = { _, _ in }

    // The To review PR of the last good answer, or nil. The default gives nil.
    @ObservationIgnored package var requested: @MainActor (PRKey) -> PullRequest? = { _ in nil }

    // The To review PR of each write as it was when the write started. A poll can drop the
    // request before GitHub confirms the write, or before a check finds an unsure Comment, and
    // the mark still needs the PR's title and author. Only in memory, and the entry goes when the
    // write ends, however it ends, unless an unsure Comment takes it along (commentMayHaveGone).
    @ObservationIgnored private var requests: [PRKey: PullRequest] = [:]

    // The PRs whose last review write of the findings form may have gone, each with the number of
    // the last poll that started before its result. Only in memory.
    private var unsure: [PRKey: Int] = [:]

    // How long GitHub gets to list a Comment before a read without it counts, and how far apart
    // the two reads that end the wait are.
    nonisolated package static let settleTime: TimeInterval = 30

    // The record of each Comment that may have reached GitHub, or that a check found there
    // (SavedReview.submission).
    @ObservationIgnored package let files: ReviewFiles
    // The To review PR of each unsure Comment. Only in memory: after a start, the last good answer
    // gives it.
    @ObservationIgnored private var unsureRequests: [PRKey: PullRequest] = [:]
    // When a good read first didn't find the unsure Comment of the PR. Only in memory, so a start
    // counts again.
    @ObservationIgnored private var emptyReads: [PRKey: Date] = [:]
    // The check of each PR while it runs. A test waits for it.
    @ObservationIgnored private var checks: [PRKey: Task<Void, Never>] = [:]

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let polls: @MainActor () -> PollCount
    @ObservationIgnored private let progressEnded: @MainActor () -> Void
    @ObservationIgnored private let ownReviews:
        @MainActor (PRKey, String) async -> [ViewerOpinion]?
    @ObservationIgnored private let now: () -> Date

    // files keeps the record of a Comment. The clock runs the time of hold. polls gives the polls
    // of the watcher (ReviewsWatcher.polls). With the default, no poll starts, so a wait for a poll
    // never ends. progressEnded builds the rows again, with no poll. ownReviews reads the reviews
    // of a login on a PR for the check of an unsure Comment, and gives nil when the read fails;
    // with the default every check fails, so such a wait never ends. now gives the wall time.
    package init(
        files: ReviewFiles, clock: any Clock<Duration>,
        polls: @escaping @MainActor () -> PollCount = { PollCount() },
        progressEnded: @escaping @MainActor () -> Void = {},
        ownReviews: @escaping @MainActor (PRKey, String) async -> [ViewerOpinion]? = { _, _ in
            nil
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.files = files
        self.clock = clock
        self.polls = polls
        self.progressEnded = progressEnded
        self.ownReviews = ownReviews
        self.now = now
    }

    // The progress of the write of the PR, or nil.
    package func progress(_ pr: PRKey) -> ReviewWriteProgress? {
        switch writes[pr] {
        case .approving?: .running(.approve)
        case .sending(let event)?: .running(ReviewVerdict(event))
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
    // the head moves.
    package func forget(_ pr: PRKey) {
        reviewedHeads[pr] = nil
        if files[pr].submission?.isConfirmed == true { files.type(pr) { $0.submission = nil } }
    }

    // True while a review write of the findings form of the PR may have gone and we don't know
    // yet: until a poll that started after the result gave a good answer, or for an unsure
    // Comment until a check settles it, also after a restart. The write that runs now has its
    // record too, and its own progress says so.
    package func waitsForPoll(_ pr: PRKey) -> Bool {
        if files[pr].submission?.isOpen == true, !isRunning(pr) { return true }
        guard let started = unsure[pr] else { return false }
        return polls().answered <= started
    }

    // True when a check found the unsure Comment of the findings form on this head of the PR, so
    // nothing of the form may go again for it.
    package func commented(_ pr: PRKey, on head: String) -> Bool {
        guard let submission = files[pr].submission else { return false }
        return submission.isConfirmed && submission.commit.hex == head
    }

    // A Comment of the findings form is about to go to GitHub as the account, on the commit. False
    // when its record isn't on disk, and then nothing may go: a crash would forget it.
    package func willSend(_ pr: PRKey, account: String, commit: CommitID) async -> Bool {
        emptyReads[pr] = nil
        let submission = Submission(.comment, account: account, commit: commit, at: now())
        if await files.save(pr, { $0.submission = submission }) { return true }
        settled(pr)
        return false
    }

    // GitHub answered for the Comment of the PR, or it never went, so its record goes.
    package func settled(_ pr: PRKey) {
        emptyReads[pr] = nil
        unsureRequests[pr] = nil
        files.type(pr) { $0.submission = nil }
    }

    // The Comment that willSend recorded may have reached GitHub. A poll can't show it, so the PR
    // waits until a check of your own reviews settles it (checkComments). It keeps the To review PR
    // from the start of the send, or from the last good answer when no send of the PR started here.
    package func commentMayHaveGone(_ pr: PRKey) {
        unsureRequests[pr] = requests.removeValue(forKey: pr) ?? requested(pr)
        files.type(pr) { $0.submission?.operations[0].state = .unsure }
    }

    // Check each unsure Comment against your own reviews on GitHub. The shell calls this after
    // each good poll, so the poll that a send asks for and a click on Refresh both check. A check
    // that still runs isn't started twice.
    package func checkComments() {
        for pr in files.prs where checks[pr] == nil && !isRunning(pr) {
            guard let comment = files[pr].submission, let sent = comment.unsettled?.sentAt else {
                continue
            }
            checks[pr] = Task { [weak self, ownReviews] in
                let reviews = await ownReviews(pr, comment.account)
                self?.checked(pr, comment, sent: sent, reviews)
            }
        }
    }

    // The check of the PR while it runs, or nil. A test waits for it.
    package func checkTask(_ pr: PRKey) -> Task<Void, Never>? { checks[pr] }

    // A review of yours on that head from the time of the send on is the comment (or what GitHub
    // made of it): the row shows it with the usual You commented, and nothing goes again for that
    // head. Its mark takes GitHub's time for it. What you typed was in it, so it's set aside to
    // read and never fills another form. A second good read without one, settleTime after the
    // first, means it didn't go, so the wait ends. A failed read keeps the wait for the next poll.
    private func checked(
        _ pr: PRKey, _ comment: Submission, sent: Date, _ reviews: [ViewerOpinion]?
    ) {
        checks[pr] = nil
        guard files[pr].submission == comment, let reviews else { return }
        let slack = Double(FindingsPlan.savedSlack.components.seconds)
        let since = sent.addingTimeInterval(-slack)
        guard
            let review = FindingsPlan.savedReview(reviews, head: comment.commit.hex, since: since)
        else {
            notFound(pr, sent: sent)
            return
        }
        emptyReads[pr] = nil
        reviewedHeads[pr] = review
        files.type(pr) {
            $0.submission?.operations[0].state = .confirmed
            $0.setAside()
        }
        let request = unsureRequests.removeValue(forKey: pr) ?? requested(pr)
        if let request { confirmedReview(request, review) }
        progressEnded()
    }

    // A good read didn't find the Comment. GitHub may only not list it yet.
    private func notFound(_ pr: PRKey, sent: Date) {
        let now = now()
        guard now.timeIntervalSince(sent) >= Self.settleTime else { return }
        guard let first = emptyReads[pr] else {
            emptyReads[pr] = now
            return
        }
        if now.timeIntervalSince(first) >= Self.settleTime { settled(pr) }
    }

    // A review write of the findings form of the PR may have gone: the PR waits for a good answer
    // of a poll that starts after now. A wait that a poll ended goes.
    package func mayHaveGone(_ pr: PRKey) {
        let count = polls()
        unsure = unsure.filter { count.answered <= $0.value }
        unsure[pr] = count.started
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

    // Send a review of the PR with the event: work runs the reads and the writes and gives the
    // head commit that the review is on, with GitHub's time for it. A write of the PR that runs
    // refuses the send with busy, and nothing is sent. The progress starts before the first
    // suspension, so the click that calls this shows it at once. A failure goes to failed once
    // the progress has ended, while the write's To review PR is still kept, so an unsure Comment
    // can take it along. Then the PR goes.
    func send<Failure: Error>(
        _ pr: PRKey, _ event: DraftEvent, busy: Failure,
        failed: (Failure) -> Void = { _ in },
        _ work: () async throws(Failure) -> SubmittedReview
    ) async throws(Failure) {
        guard !isRunning(pr) else { throw busy }
        stopHold(pr)
        writes[pr] = .sending(event)
        requests[pr] = requested(pr)
        let review: SubmittedReview
        do throws(Failure) {
            review = try await work()
        } catch {
            endProgress(pr)
            failed(error)
            requests[pr] = nil
            throw error
        }
        confirmed(pr, ReviewVerdict(event), review)
    }

    // MARK: - The steps

    private func isRunning(_ pr: PRKey) -> Bool {
        switch writes[pr] {
        case .approving?, .sending?: true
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
