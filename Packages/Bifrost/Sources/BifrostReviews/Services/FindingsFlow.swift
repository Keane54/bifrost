// The findings form of the Review panel (docs/behaviour/reviews.md, "The Review panel"): the user
// reads the result of a review round, edits, dismisses and ticks its findings, edits its summary,
// and then approves, comments or requests changes. Only a click of the user sends anything: each
// button makes the UserClick in its action. Until then all of it is on this Mac (ReviewFiles).
// - The form offers a result that Bifrost keeps itself, not one whose draft is on GitHub or was
//   deleted, while no round runs or waits (offeredMark).
// - The open reads only the saved run (ReviewRun). For a mark from before the runs, it makes one
//   from the mark, but never while the file has a run this Bifrost can't read (SavedReview.run).
//   The bug and minor findings start ticked, the nits do not.
// - Each change saves at once, so a close, a quit or a crash doesn't lose it. A new round saves its
//   run beside this one.
// - Each action sends only the summary and the ticked findings, as one write made from the run
//   (FindingsPlan.review). The private note never goes into a write.
// - Approve goes through the Approve button flow (ApproveFlow): nothing ticked and no summary is a
//   plain approval with no text. Only Approve needs a pass of CI.
// - Comment and Request changes read the PR again just before the write and refuse when the PR or
//   the mark changed, or when the user has a pending review on GitHub, whoever made it
//   (FindingsPlan.refusal). The guard checks the same again (FindingsPlan.write).
// - Request changes needs a summary (FindingsPlan.problem).
// - The record of a review is on disk before it goes, and the review is read back after it went
//   (ReviewWrites). What went doesn't go again. One that differs on GitHub, or that Bifrost
//   couldn't compare, keeps the form of that result shut, with the text still in it.
// - A write that GitHub can have made is never sent again by itself: nothing goes for the PR until
//   a read settles it (ReviewWrites.waitsForPoll), also after a new open or a restart. When GitHub
//   has a new review that may be it, the user settles it (checked).
// - The row shows the progress of a send (ReviewWrites.send). After a good action the mark stays,
//   and the row shows You approved or You commented until a poll shows the review
//   (ReviewWrites.reviewedHere).
import BifrostFoundation
import Foundation
import Observation

@MainActor
@Observable
package final class FindingsFlow {
    // What the form shows of the mark: the suggestion with its reason, the private note and each
    // finding as the agent wrote it.
    package struct Shown: Sendable, Equatable {
        package var verdict: Recommendation
        package var why: String
        package var note: String
        package var findings: [Finding]
    }

    // The PR of the last open.
    package private(set) var pr: PRKey?
    // The mark that the open showed, or nil before a good open.
    package private(set) var shown: Shown?
    // True while an action runs.
    package private(set) var busy = false

    @ObservationIgnored private var mark: RecommendationMark?
    @ObservationIgnored private let store: ReviewsStore
    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let approver: ApproveFlow
    @ObservationIgnored private let writes: ReviewWrites
    @ObservationIgnored private let viewer: @MainActor () -> String?
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let eventLine: @MainActor (String) -> Void

    // approver approves with the post. writes keeps the progress of a send on its row. viewer
    // gives the login of the last good poll. ended asks for a poll. eventLine adds a line to the
    // Event log.
    package init(
        store: ReviewsStore, github: GitHubClient, approver: ApproveFlow, writes: ReviewWrites,
        viewer: @escaping @MainActor () -> String?, ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.store = store
        self.github = github
        self.approver = approver
        self.writes = writes
        self.viewer = viewer
        self.ended = ended
        self.eventLine = eventLine
    }

    // True while the row still offers the mark that the open showed. False before a good open,
    // and after the mark changed (a new round, a newer mark of Claude).
    package var isCurrent: Bool {
        guard let pr, let mark else { return false }
        return offeredMark(pr) == mark
    }

    // The run that the form shows, with what the user did to it, or nil before a good open.
    package var run: ReviewRun? {
        guard let pr, let mark else { return nil }
        return store.files[pr].run(of: mark)
    }

    // What a review with the verdict sends now.
    package func review(_ verdict: ReviewEvent) -> SentReview? {
        run.map { FindingsPlan.review($0, verdict) }
    }

    // MARK: - What the user changes

    // The indexes in shown.findings of the findings that go with the review.
    package var ticked: Set<Int> {
        get {
            guard let findings = run?.findings else { return [] }
            return Set(findings.indices.filter { findings[$0].state == .included })
        }
        set {
            change { run in
                for index in run.findings.indices {
                    let on = newValue.contains(index)
                    switch run.findings[index].state {
                    case .open where on: run.findings[index].state = .included
                    case .included where !on: run.findings[index].state = .open
                    case .open, .included, .dismissed, .submitted, .other: break
                    }
                }
            }
        }
    }

    // The summary as the review sends it.
    package var summary: String {
        get { run?.currentSummary ?? "" }
        set { change { $0.editedSummary = newValue == $0.summary ? nil : newValue } }
    }

    // Change the text of a finding. The agent's own text is no edit.
    package func edit(_ index: Int, _ text: String) {
        change { run in
            guard run.findings.indices.contains(index) else { return }
            switch run.findings[index].state {
            case .open, .included, .dismissed:
                let original = run.findings[index].finding.body
                run.findings[index].edited = text == original ? nil : text
            case .submitted, .other: break
            }
        }
    }

    // Take a finding off the list, or bring it back with no tick. Its text stays.
    package func dismiss(_ index: Int, _ dismissed: Bool) {
        change { run in
            guard run.findings.indices.contains(index) else { return }
            switch run.findings[index].state {
            case .open, .included, .dismissed:
                run.findings[index].state = dismissed ? .dismissed : .open
            case .submitted, .other: break
            }
        }
    }

    // True while the user can change the form: no action runs, and no review of it is at GitHub or
    // may be. What went must stay as it went, or Bifrost couldn't tell it apart.
    package var canEdit: Bool { shown != nil && !busy && !waitsForPoll && submitted == nil }

    private func change(_ change: (inout ReviewRun) -> Void) {
        guard canEdit, let pr, let old = run else { return }
        var run = old
        change(&run)
        if run != old { store.files.type(pr) { $0.keep(run) } }
    }

    // True while a review write of the PR may have gone and no poll after it has shown the true
    // state on GitHub. Each action then sends nothing.
    package var waitsForPoll: Bool {
        guard let pr else { return false }
        return writes.waitsForPoll(pr)
    }

    // The user looked at the review on GitHub that may be the one of the form (ReviewWrites).
    package func checked(click: UserClick) {
        if let pr { writes.checkedByUser(pr, click: click) }
    }

    // The review of this form that GitHub has, but that differs from what was sent or couldn't be
    // compared yet, so nothing more goes from it.
    package var submitted: Submission? {
        guard let pr, let run else { return nil }
        return writes.submitted(pr, of: run)
    }

    // Show the result of the round of the PR, as the user left it. It's all on this Mac, so the
    // open reads nothing from GitHub.
    package func open(_ pr: PRKey) throws(FindingsRefusal) {
        self.pr = pr
        shown = nil
        mark = nil
        guard store.isOpen, let mark = offeredMark(pr) else { throw .notOffered }
        guard store.files[pr].run(of: mark) != nil else { throw .resultUnread }
        self.mark = mark
        shown = Shown(
            verdict: mark.value, why: mark.why, note: mark.note, findings: mark.findings)
    }

    // Approve with the ticked findings and the summary. With neither it is a plain approval with no
    // text (ApproveFlow). target is the branch the user confirmed after a refusal about it.
    package func approve(target: String? = nil, click: UserClick) async throws(FindingsRefusal) {
        try await act { () async throws(FindingsRefusal) in
            let (pr, mark, run, _) = try startWrite(.approve)
            // An approval from the row gets its own text; any other write is still sending.
            if writes.approval(pr) != nil { throw .approveRefused(.busy) }
            if writes.running.contains(pr) { throw .busy }
            do throws(ApproveRefusal) {
                try await approver.approve(
                    pr, panel: PanelApproval(mark: mark, run: run), target: target,
                    click: click)
            } catch {
                throw .approveRefused(error)
            }
            if await writes.readBack(pr) { throw .differs }
        }
    }

    // Comment or Request changes: one review write with the event. The row and the form show the
    // progress from the click on (ReviewWrites.send). A write of the PR that runs refuses this one,
    // and nothing is sent.
    package func send(_ event: DraftEvent, click: UserClick) async throws(FindingsRefusal) {
        try await act { () async throws(FindingsRefusal) in
            let (pr, mark, run, viewer) = try startWrite(ReviewEvent(event))
            try await sendReview(pr, event, mark: mark, run: run, viewer: viewer, click: click)
            if await writes.readBack(pr) { throw .differs }
        }
    }

    // MARK: - The steps

    // The one review write of Comment or Request changes, with the progress on the row
    // (ReviewWrites.send): the fresh read, the checks, the guard, the record and the write. The
    // record stays when the write may have gone, and takes the To review PR of the send along for
    // its mark.
    private func sendReview(
        _ pr: PRKey, _ event: DraftEvent, mark: RecommendationMark, run: ReviewRun,
        viewer: String, click: UserClick
    ) async throws(FindingsRefusal) {
        var recorded = false
        let failed = { (error: FindingsRefusal) in
            guard recorded else { return }
            if error == .unknown {
                self.writes.mayHaveGone(pr)
            } else {
                self.writes.neverWent(pr)
            }
        }
        try await writes.send(pr, event, busy: .busy, failed: failed) {
            () async throws(FindingsRefusal) -> SubmittedReview in
            let event = ReviewEvent(event)
            let fresh = try await readFresh(pr, viewer: viewer)
            if let refusal = FindingsPlan.refusal(fresh, viewer: viewer, mark: mark) {
                throw refusal
            }
            // A round can start or end during the read and change the mark.
            guard offeredMark(pr) == mark else { throw .notOffered }
            guard
                let write = FindingsPlan.write(
                    fresh, pr: pr, mark: mark, run: run, event: event, click: click)
            else { throw .guardRefused }
            let review = FindingsPlan.review(run, event)
            guard await writes.willSend(review, of: run, pr, fresh, on: run.commit) else {
                throw .notSaved
            }
            recorded = true
            // A round can change the mark during the save too.
            guard offeredMark(pr) == mark, store.isOpen else { throw .notOffered }
            let answer: Data
            do throws(GitHubError) {
                answer = try await github.write(write)
            } catch {
                throw failure(error, pr: pr)
            }
            // An answer with no review asks for the poll in act.
            guard let id = FindingsPlan.reviewID(answer, of: write) else { throw .unknown }
            writes.answered(pr, id: id)
            ended()
            // The review is on the reviewed commit, which is the head of the PR
            // (FindingsPlan.refusal).
            return SubmittedReview(head: run.commit.hex, at: write.submittedAt(answer))
        }
    }

    // Run an action: the form waits while it runs, and a result that GitHub can have saved asks
    // for a poll. A second action while one runs sends nothing.
    private func act(_ work: () async throws(FindingsRefusal) -> Void)
        async throws(FindingsRefusal)
    {
        guard !busy else { throw .busy }
        busy = true
        defer { busy = false }
        do throws(FindingsRefusal) {
            try await work()
        } catch {
            // ApproveFlow asks for the poll of an approval itself.
            let approval = if case .approveRefused = error { true } else { false }
            if error.mayHaveChanged, !approval { ended() }
            throw error
        }
    }

    // The start of a write with the verdict: Reviews runs, a poll gave the viewer, the row still
    // offers the mark that the form opened, and GitHub has no review of the form.
    // While an earlier write of the PR may have gone, nothing goes.
    private func startWrite(_ verdict: ReviewEvent) throws(FindingsRefusal)
        -> (PRKey, RecommendationMark, ReviewRun, String)
    {
        guard store.isOpen, let pr, let viewer = viewer(), let mark, offeredMark(pr) == mark,
            let run, submitted == nil
        else { throw .notOffered }
        if let shut = store.files.shut(pr) { throw .shut(shut) }
        if writes.isUnclear(pr) { throw .unclear }
        if writes.waitsForPoll(pr) { throw .unknown }
        if let problem = FindingsPlan.problem(run, verdict) { throw problem }
        return (pr, mark, run, viewer)
    }

    // The mark of the PR while the form offers its findings (FindingsPlan.offers), and no round of
    // the PR runs or waits. Else nil.
    private func offeredMark(_ pr: PRKey) -> RecommendationMark? {
        let state = store.state
        guard let prState = state.prs[pr], let mark = prState.recommendation,
            FindingsPlan.offers(mark), prState.round == nil,
            !state.queue.contains(where: { $0.pr == pr })
        else { return nil }
        return mark
    }

    // The PR as GitHub gives it now.
    private func readFresh(_ pr: PRKey, viewer: String) async throws(FindingsRefusal) -> FreshPR {
        do throws(GitHubError) {
            return try await DraftQueries.fresh(pr, viewer: viewer, on: github)
        } catch {
            event("Reviews: GitHub couldn't load \(pr.text). It said: \(error.message)")
            throw .readFailed(error)
        }
    }

    // The refusal of a write that failed, with its line for the Event log. A write that GitHub
    // can have made asks for a poll in act.
    private func failure(_ error: GitHubError, pr: PRKey) -> FindingsRefusal {
        let refusal = FindingsPlan.failure(error)
        switch (refusal, error) {
        case (.unknown, _):
            event(
                "Reviews: Bifrost can't tell whether GitHub saved the review of \(pr.text): "
                    + error.message)
        case (.refusedByGitHub, .refused(let line)):
            event("Reviews: GitHub rejected the review of \(pr.text): \(line)")
        default:
            break
        }
        return refusal
    }

    // A line for the Event log, with each secret hidden.
    private func event(_ text: String) {
        eventLine(TokenMask.mask(text, token: nil))
    }
}
