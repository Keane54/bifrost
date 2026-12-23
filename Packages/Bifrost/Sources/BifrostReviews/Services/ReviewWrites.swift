// The progress and the result of the review writes of the For review rows
// (docs/behaviour/reviews.md, "Approve" and "The Review panel"): an approval (ApproveFlow) and a
// send of a review from the Review panel (FindingsFlow). One object serves the open store, so the
// flows, the rows and the Review panel read one model of a write on a row.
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
// - A review of the panel has its record on disk before it goes (willSend), with all that's in it.
//   GitHub's answer has its ID, and a read of your own reviews then checks that it's there as it
//   was sent (readBack).
// - One without an answer is never sent again by itself. Its record keeps it over a quit or a
//   crash, nothing more goes for the PR (waitsForPoll), and each good poll reads your own reviews
//   (checkReviews). It's the one that wasn't there just before the send and has the same content.
//   GitHub can take a moment to list a new review, so one read without it proves nothing: the wait
//   ends after two good ones, half a minute apart. If a read fails, or doesn't get every comment,
//   the next poll tries again. A new review that isn't what was sent may still be the one, changed
//   on GitHub since, and then only a click ends the wait (isUnclear).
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

    // Called with each review that GitHub confirmed, beside reviewedHeads, and the For review PR
    // it went on, so the PR gets its Reviewed mark at once (ReviewsWatcher.noteReview). A review
    // of a PR that the last answer didn't list when its write started doesn't come here. The
    // default does nothing.
    @ObservationIgnored package var confirmedReview:
        @MainActor (PullRequest, ConfirmedReview) -> Void = { _, _ in }

    // The For review PR of the last good answer, or nil. The default gives nil.
    @ObservationIgnored package var requested: @MainActor (PRKey) -> PullRequest? = { _ in nil }

    // The For review PR of each write as it was when the write started. A poll can drop the
    // request before GitHub confirms the write, or before a check finds an unsure Comment, and
    // the mark still needs the PR's title and author. Only in memory, and the entry goes when the
    // write ends, however it ends, unless an unsure Comment takes it along (mayHaveGone).
    @ObservationIgnored private var requests: [PRKey: PullRequest] = [:]

    // How long GitHub gets to list a review before a read without it counts, and how far apart the
    // two reads that end the wait are.
    nonisolated package static let settleTime = Submission.settleTime

    // The record of each review that may have reached GitHub, or that differs there from what was
    // sent (SavedReview.submission).
    @ObservationIgnored package let files: ReviewFiles
    // The For review PR of each unsettled review. Only in memory: after a start, the last good
    // answer gives it.
    @ObservationIgnored private var unsureRequests: [PRKey: PullRequest] = [:]
    // When a good read first didn't find the unsettled review of the PR. Only in memory, so a
    // start counts again.
    @ObservationIgnored private var emptyReads: [PRKey: Date] = [:]
    // The check of each PR while it runs. A test waits for it.
    @ObservationIgnored private var checks: [PRKey: Task<Void, Never>] = [:]

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let progressEnded: @MainActor () -> Void
    @ObservationIgnored private let ownReviews:
        @MainActor (PRKey, String) async -> [OwnReview]?
    @ObservationIgnored private let now: () -> Date
    // The refs of the commits of your reviews, or nil without clones.
    @ObservationIgnored package let seen: SeenCommits?

    // files keeps the record of each review. The clock runs the time of hold. progressEnded builds
    // the rows again, with no poll. ownReviews reads the reviews of a login on a PR, and gives nil
    // when the read fails; with the default every read fails, so an unsettled review stays so. seen
    // keeps the commit of each review that goes. now gives the wall time.
    package init(
        files: ReviewFiles, clock: any Clock<Duration>,
        progressEnded: @escaping @MainActor () -> Void = {},
        ownReviews: @escaping @MainActor (PRKey, String) async -> [OwnReview]? = { _, _ in nil },
        seen: SeenCommits? = nil, now: @escaping () -> Date = Date.init
    ) {
        self.files = files
        self.clock = clock
        self.progressEnded = progressEnded
        self.ownReviews = ownReviews
        self.seen = seen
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
    // the head moves. The record of a review that went stays, as the round can fail, and the old
    // result would then offer it again.
    package func forget(_ pr: PRKey) { reviewedHeads[pr] = nil }

    // True while a review of the PR may have gone and no read has settled it, also after a restart.
    // The write that runs now has its record too, and its own progress says so.
    package func waitsForPoll(_ pr: PRKey) -> Bool {
        files[pr].submission?.isOpen == true && !isRunning(pr)
    }

    // True while only you can end that wait: GitHub has a new review of yours that isn't what was
    // sent, but may be it, or so many new ones that it can be behind them.
    package func isUnclear(_ pr: PRKey) -> Bool {
        waitsForPoll(pr) && files[pr].submission?.isUnclear == true
    }

    // The user looked on GitHub, so the wait ends. When the review is there, what went counts as
    // submitted, but what the user typed stays as earlier text, as it can be another review they
    // saw. When it isn't, the form opens with all that's in it. Only a click does this, and it
    // sends nothing.
    package func checkedByUser(_ pr: PRKey, isThere: Bool, click: UserClick) {
        guard isUnclear(pr), let submission = files[pr].submission else { return }
        if isThere {
            files.type(pr) { $0.submittedUnseen() }
            seen?.sent(submission.commit, pr)
            // A poll shows an approval or a change request, but never a comment.
            if submission.review?.verdict == .comment {
                reviewed(pr, ConfirmedReview(.comment, head: submission.commit.hex, at: nil))
            }
        }
        // This also drops a record that submitted keeps for a result this Bifrost can't read. The
        // form with this click is of a newer result, so no Bifrost offers that one again.
        neverWent(pr)
        progressEnded()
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

    // The review is about to go to GitHub as the account of the fresh read, on the commit. False
    // when its record isn't on disk, and then nothing may go: a crash would forget it. run is the
    // result it's made of. One from before the runs isn't saved until now, and without it nothing
    // could remember which findings went.
    package func willSend(
        _ review: SentReview, of run: ReviewRun?, _ pr: PRKey, _ fresh: FreshPR,
        on commit: CommitID
    ) async -> Bool {
        emptyReads[pr] = nil
        let submission = Submission(
            review, account: fresh.account, commit: commit, before: fresh.ownReviews, at: now())
        let saved = await files.save(pr) {
            if let run { $0.add(run) }
            $0.send(submission)
        }
        if saved { return true }
        neverWent(pr)
        return false
    }

    // The review that willSend recorded never reached GitHub, so its record goes.
    package func neverWent(_ pr: PRKey) {
        emptyReads[pr] = nil
        unsureRequests[pr] = nil
        files.type(pr) { $0.submission = nil }
    }

    // GitHub answered with the ID of the review.
    package func answered(_ pr: PRKey, id: String) {
        files.type(pr) { $0.submission?.answered(id) }
    }

    // The review that willSend recorded may have reached GitHub, so the PR waits until a read of
    // your own reviews settles it (checkReviews). It keeps the For review PR from the start of the
    // send, or from the last good answer when no send of the PR started here.
    package func mayHaveGone(_ pr: PRKey) {
        unsureRequests[pr] = requests.removeValue(forKey: pr) ?? requested(pr)
        files.type(pr) { $0.submission?.unanswered() }
    }

    // Read the review that just went back from GitHub. True when it's there but differs from what
    // was sent. One that the read doesn't list yet is checked again after the next poll.
    package func readBack(_ pr: PRKey) async -> Bool {
        guard let submission = files[pr].submission else { return false }
        checked(pr, submission, await ownReviews(pr, submission.account))
        return files[pr].submission?.differs == true
    }

    // Check each unsettled review against your own reviews on GitHub. The shell calls this after
    // each good poll, so the poll that a send asks for and a click on Refresh both check. A check
    // that still runs isn't started twice.
    package func checkReviews() {
        for pr in files.prs where checks[pr] == nil && !isRunning(pr) {
            guard let submission = files[pr].submission, submission.isUnsettled else { continue }
            checks[pr] = Task { [weak self, ownReviews] in
                let reviews = await ownReviews(pr, submission.account)
                guard let self else { return }
                checks[pr] = nil
                checked(pr, submission, reviews)
            }
        }
    }

    // The check of the PR while it runs, or nil. A test waits for it.
    package func checkTask(_ pr: PRKey) -> Task<Void, Never>? { checks[pr] }

    // What your own reviews say of the submission. With GitHub's ID, only the review with that ID
    // counts. Without it, the row shows the review that's new since the send with the same content.
    // A failed read, or one that didn't get all the comments, leaves it for the next poll, and a
    // new review that may be it with something changed leaves it for the user.
    private func checked(_ pr: PRKey, _ submission: Submission, _ reviews: [OwnReview]?) {
        guard files[pr].submission == submission, let reviews, let sent = submission.review else {
            return
        }
        if let id = submission.githubID {
            guard let review = reviews.first(where: { $0.id == id }) else { return }
            // Bifrost can have quit before it made the ref. One of a later review stays.
            if reviewedHeads[pr] == nil, reviews.last(where: { !$0.isReply })?.id == id {
                seen?.sent(submission.commit, pr)
            }
            guard let same = review.matches(sent, on: submission.commit) else { return }
            files.type(pr) {
                if same {
                    $0.submitted(at: review.submittedAt)
                } else {
                    $0.submission?.differs(id)
                }
            }
            return
        }
        let new = reviews.filter { !submission.before.contains($0.id) }
        let matches = new.map { $0.matches(sent, on: submission.commit) }
        guard let found = matches.firstIndex(of: true) else {
            // One whose comments didn't all come says nothing yet, so only a real difference
            // counts.
            let changed = zip(new, matches).contains { review, same in
                same == false && review.mayBeSent(on: submission.commit)
            }
            // The read gives only the latest ones, so when all of them are new, the one that was
            // sent can be behind them.
            let reaches =
                reviews.count < DraftQueries.ownReviewsLimit || new.count < reviews.count
            let unclear = submission.isUnclear || changed || !reaches
            if matches.contains(nil) || unclear {
                emptyReads[pr] = nil
                if unclear { files.type(pr) { $0.submission?.differs(nil) } }
            } else {
                notFound(pr, submission)
            }
            return
        }
        emptyReads[pr] = nil
        let review = new[found]
        files.type(pr) {
            $0.submission?.answered(review.id)
            $0.submitted(at: review.submittedAt)
        }
        seen?.sent(submission.commit, pr)
        if let verdict = review.verdict {
            reviewed(
                pr,
                ConfirmedReview(verdict, head: submission.commit.hex, at: review.submittedAt))
        }
        unsureRequests[pr] = nil
        progressEnded()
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

    // A good read didn't find the review. GitHub may only not list it yet.
    private func notFound(_ pr: PRKey, _ submission: Submission) {
        let now = now()
        guard let sent = submission.sentAt, now.timeIntervalSince(sent) >= Self.settleTime else {
            return
        }
        guard let first = emptyReads[pr] else {
            emptyReads[pr] = now
            return
        }
        if now.timeIntervalSince(first) >= Self.settleTime { neverWent(pr) }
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
    // the progress has ended, while the write's For review PR is still kept, so an unsure Comment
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
