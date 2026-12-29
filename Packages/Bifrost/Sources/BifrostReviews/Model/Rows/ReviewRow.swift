// The rows of the Reviews panel (docs/behaviour/reviews.md, "The rows"). A pure function of the
// last poll answer, the Reviews state, the settings and the time makes the rows of each tab:
// ToReviewRules, MyPRRules and ReviewedRules hold the rules, and RowText holds the texts.
import BifrostFoundation
import Foundation

// Reviewed holds the open PRs you've reviewed and Closed the ones that merged or closed since,
// both kept until you clear them.
package enum ReviewsTab: Sendable {
    case toReview, mine, reviewed, closed
}

// The state of a For review row. ToReviewRules.order gives the order of the groups of the tab.
package enum ToReviewState: Sendable, Equatable {
    // A direct request that came after the first turn-on, with no session, no pause and no act of
    // the user. Only this state flashes, and only while the CI of the PR does not fail.
    case newRequest
    // A Comment or Request changes result waits on this Mac for the user, or the user has a pending
    // review on GitHub (ReviewRow.pendingOnGitHub).
    case draftReady
    // Claude suggests Approve: its mark has no draft and is for the head commit. A mark whose draft
    // the user deleted has this state too.
    case reviewed
    // Claude reviewed an older commit than the head: the author pushed new commits after the
    // review. The row shows no verdict and no Approve button, and offers Review.
    case newCommits
    // The last review round failed, with its reason.
    case failed(String)
    // A direct request that was open at the first turn-on, or that the user acted on.
    case waitingForYou
    // A review waits in the queue for the trust of the clone of its repository.
    case trustNeeded
    case reviewing
    case queued
    // The flash waits until the end of the pause.
    case paused(until: Date)
    // The latest opinion of the user approves the head commit.
    case youApproved
    // The latest opinion of the user requests changes on the head commit.
    case youRequestedChanges
    // The user commented on the head commit, with no approval or change request on it.
    case youCommented
    // GitHub's review decision is APPROVED, so the approval of the user changes nothing.
    case approvedByOthers
    // A request for a team of the user only.
    case teamRequest
}

// The review status of a My PRs row. Drafted is a draft PR that has no review status of its own
// yet, so it would otherwise show as pending.
package enum ReviewStatus: Sendable {
    case changesRequested, comments, approved, pending, drafted
}

// What Claude does on a PR of the user.
package enum ClaudeState: Sendable, Equatable {
    // Proposals or questions wait for the user. proposals counts the unanswered proposals, and
    // questions the unanswered plain questions plus the CI question when the row shows it
    // (CIRule.visibleQuestion), so the row can say "2 proposals and 1 question pending". reason
    // is the PR's last error, such as why an Apply stopped, which the row's tip shows.
    case proposals(proposals: Int, questions: Int, reason: String? = nil)
    // The work on the PR waits for the user, with the reason (PRState.waitsForYou): an own
    // request that Bifrost did not commit or push, or changes in the worktree that no round made.
    case waitsForYou(String)
    // Like waitsForYou, with a short text and a tip of its own (RowText): the safety net stopped
    // a conflict round for changes that are not on GitHub (Unpushed changes), or the user asked
    // for a change while Claude resolved conflicts (Change not applied).
    case unpushedChanges
    // The same for a request round: the tip names new comments, not the base branch.
    case unpushedComments
    // The same for a CI round: the tip names the failing CI.
    case unpushedCI
    case askAgain
    // A request round works on the count of items.
    case fixing(Int)
    // A conflict round works on the merge conflicts.
    case resolvingConflicts
    // A CI round works on the failed checks.
    case fixingCI
    // A round waits in the queue for a free session slot.
    case queued
    // A round waits in the queue for the trust of the clone of its repository.
    case trustNeeded
    // A round waits in the queue for the clone of its repository.
    case cloning
    case waiting
    // The last round failed, with its reason.
    case error(String)
    // Bifrost re-ran the failed jobs of the head and waits for their result
    // (CIRule.isRetrying).
    case retryingCI
    // The PR comes from a fork: Bifrost starts no round for it.
    case fork
    // GitHub says that the PR has conflicts with its base branch. The reason of the failed
    // conflict attempt on this head and base, or nil when no attempt on this pair failed.
    case conflicts(String?)
    // The conflicts are resolved, and the merge waits on this Mac for Push merge or Discard. The
    // reason is why it didn't go by itself or what stopped its push, if anything did.
    case mergeReady(String?)
    // GitHub says that the PR can merge now and nothing else holds: the row shows the Merge
    // button in place of its text (MergeRule.offer).
    case readyToMerge(MergeOffer)

    // True when the work waits for the user with a reason (PRState.waitsForYou).
    package var waitsForUser: Bool {
        switch self {
        case .waitsForYou, .unpushedChanges, .unpushedComments, .unpushedCI, .askAgain: true
        default: false
        }
    }

    // True when the row needs the user: proposals or questions that wait, work that waits for the
    // user, or a merge to push. The row then comes first, shows the red box, and makes the tab
    // count red.
    package var needsTheUser: Bool {
        switch self {
        case .proposals, .waitsForYou, .unpushedChanges, .unpushedComments, .unpushedCI, .askAgain,
            .mergeReady:
            true
        case .fixing, .resolvingConflicts, .fixingCI, .queued, .trustNeeded, .cloning, .waiting,
            .error, .retryingCI, .fork, .conflicts, .readyToMerge:
            false
        }
    }
}

// A resolved merge that waits for a click, as the row and its page show it.
package struct WaitingMerge: Sendable, Equatable {
    package var commit: CommitID
    // The commit it goes on, and the one of the target that it merges.
    package var head: CommitID
    package var base: CommitID
    package var branch: String
    package var target: String
    // The files that had conflicts, or none for one from before 2.0.
    package var files: [String]
    // Why it didn't go by itself, or what stopped its push.
    package var reason: String?

    package init(
        commit: CommitID, head: CommitID, base: CommitID, branch: String, target: String,
        files: [String], reason: String? = nil
    ) {
        self.commit = commit
        self.head = head
        self.base = base
        self.branch = branch
        self.target = target
        self.files = files
        self.reason = reason
    }
}

// What a waiting merge looks like against your branch (OpenPRReader.merge).
package struct MergeShown: Sendable, Equatable {
    // Only the files that had conflicts. Of a merge from before 2.0 nobody knows which those were,
    // so it has them all.
    package var comparison: Comparison
    // The files that came in from the other branch with no conflict.
    package var others: Int
    // The files that are exactly as one side had them.
    package var oneSided: [OneSided]

    package init(comparison: Comparison, others: Int = 0, oneSided: [OneSided] = []) {
        self.comparison = comparison
        self.others = others
        self.oneSided = oneSided
    }
}

// The colour of a text, a dot or a name of a row. The panel gives each one a colour of the look.
package enum RowTone: Sendable, Equatable {
    // The soft green of an approval.
    case green
    // The amber of a comment.
    case amber
    // The red of a change request, a failure, failing CI or Requires attention.
    case red
    // The blue of the Comments status.
    case blue
    // The light cyan accent of a team request.
    case accent
    case plain
    case dim
}

// A text of a row with its colour and its tip.
package struct RowLabel: Sendable, Equatable {
    package var text: String
    package var tone: RowTone
    package var tip: String?
    // True for a mark that the row draws as the turning loader instead of its text, such as CI
    // running on a My PRs row.
    package var loader: Bool

    package init(text: String, tone: RowTone, tip: String?, loader: Bool = false) {
        self.text = text
        self.tone = tone
        self.tip = tip
        self.loader = loader
    }
}

// A reviewer of a My PRs row, with the colour of the latest opinion.
package struct Reviewer: Sendable, Equatable {
    package var name: String
    package var tone: RowTone

    package init(name: String, tone: RowTone) {
        self.name = name
        self.tone = tone
    }
}

// The Approve button of a For review row: it approves now, or it's off until CI has passed on the
// head, for the reason.
package enum ApproveOffer: Sendable, Equatable {
    case ready, waitsForCI, waitsForMerge, noChecks, checksUnread

    // Why the button is off, or nil when it acts.
    package var refusal: ApproveRefusal? {
        switch self {
        case .ready: nil
        case .waitsForCI: .ciRunning
        case .waitsForMerge: .mergeUnsettled
        case .noChecks: .noChecks
        case .checksUnread: .checksUnread
        }
    }
}

// What the Approve button of a For review row opens first (ToReviewRules.approveCheck). nil on
// the row: Approve approves at once, with no text.
package enum ApproveCheck: Sendable, Equatable {
    // Claude found something above a nit: the Review panel on Claude's findings.
    case findings
    // Claude wrote something for the author, which you see before it goes.
    case summary
    // Claude's Approve draft from before the findings: the Review panel on that draft.
    case draft
}

// The kind of a review that the user gives on GitHub: an approval, a comment or a request for
// changes. The progress of a write (ReviewWriteProgress), a review that GitHub confirmed
// (ConfirmedReview) and the review of the user on the head in a poll answer
// (ToReviewRules.reviewOnHead) each have one.
package enum ReviewVerdict: Sendable, Equatable {
    case approve, comment, requestChanges

    // The kind of a send of Claude's draft review with the event.
    package init(_ event: DraftEvent) {
        self = event == .comment ? .comment : .requestChanges
    }
}

// The progress of a review write on its For review row (ReviewWrites.progress): an approval of the
// Approve button, or a send of Claude's draft review in the Review panel. The row shows it in the
// place of its state text and its buttons, and a poll does not remove the row while it has a
// progress.
package enum ReviewWriteProgress: Sendable, Equatable {
    // The fresh reads and the writes run.
    case running(ReviewVerdict)
    // GitHub confirmed the write. The row shows this for ReviewWrites.hold.
    case confirmed(ReviewVerdict)
}

// A review of the user that Bifrost wrote and GitHub confirmed, with the head commit that it is
// on (ReviewWrites.reviewedHere) and GitHub's time for it, which is nil when GitHub's answer
// didn't give one.
package struct ConfirmedReview: Sendable, Equatable {
    package var verdict: ReviewVerdict
    package var head: String
    package var at: Date?

    package init(_ verdict: ReviewVerdict, head: String, at: Date? = nil) {
        self.verdict = verdict
        self.head = head
        self.at = at
    }
}

// The state of a row in its tab. A Reviewed row carries your verdict, which picks its group, and a
// Closed row whether it merged or closed as well.
package enum RowState: Sendable, Equatable {
    case toReview(ToReviewState)
    case mine(ReviewStatus, ClaudeState)
    case reviewed(ReviewVerdict)
    case closed(PRClosure, ReviewVerdict)
}

// One row of the panel: two lines. Line 1 has the repository, the number and the title. Line 2
// has the notes on the left and the status on the right.
package struct ReviewRow: Sendable, Equatable, Identifiable {
    package var id: PRKey
    package var state: RowState
    package enum SeenBefore: Sendable, Equatable {
        case newest, older

        // Huginn's last round and your reviews. When Huginn has never read it, yours count.
        init?(huginns: String?, yours: [String?], head: String) {
            if huginns == nil, yours.isEmpty { return nil }
            self = huginns.map { $0 == head } ?? yours.contains(head) ? .newest : .older
        }
    }
    // Line 1. repo is the name of the repository, without the owner. dot is the colour of
    // Claude's result before the repository (For review). tag follows the title: "team" for a team
    // request (For review), or the cross of failed checks (My PRs).
    package var repo: String
    package var title: String
    package var dot: RowTone?
    package var tag: RowLabel?
    // Line 2, from the left. review is the review status (My PRs), or Merged or Closed (Closed),
    // and the reviewers follow it. notes are the other texts: the author, the size and the age,
    // or the line of Claude's result (For review); the later Copilot comments and the older
    // comments (My PRs); the author and when you reviewed it (Reviewed) or when it closed
    // (Closed). since is the amber note of the commits that landed after your review, which
    // follows the notes on a Reviewed row, and nil anywhere else. status is the text on the
    // right, with its colour and its tip. A new request has no text there: the panel shows its
    // buttons.
    package var review: RowLabel?
    package var reviewers: [Reviewer]
    package var notes: [String]
    package var since: RowLabel?
    package var status: RowLabel
    // My PRs: the amber note of checks that couldn't run in the last round, with the reasons as its
    // tip, or nil. CI that passed on the head answers it, so the row drops it then.
    package var checks: RowLabel?
    // True when a review round can start on the row (For review): no round runs or waits, and CI
    // does not fail.
    package var reviewable: Bool
    // For review: the Approve button, or nil (ToReviewRules.approveOffer). draft is the event that
    // Claude suggests when the row offers the Review panel for it (Comment or Request changes), or
    // nil.
    package var approve: ApproveOffer?
    package var draft: DraftEvent?
    // For review: what Approve opens first, or nil when Approve approves at once
    // (ToReviewRules.approveCheck). Only a row with an Approve button has a check.
    package var approveCheck: ApproveCheck?
    // For review: true when the user has a pending review on GitHub, whoever made it. No review
    // goes from Bifrost while there is one.
    package var pendingOnGitHub: Bool
    // For review: true when the row offers the findings form of the Review panel
    // (ToReviewRules.findingsPanel). nits is the count of the nits in it.
    package var findingsPanel: Bool
    package var nits: Int
    // For review: the CI state of the PR, or nil when the PR has no checks. Failing CI stops the
    // flash of a new request (flash).
    package var ci: CIState?
    // For review: what a review would start from, or nil when it's the first.
    package var seenBefore: SeenBefore?
    // For review: failed checks are why no review can start (PullRequest.checksStopReview).
    package var isStoppedByChecks = false
    // For review: GitHub couldn't give the checks (Rollup.unread).
    package var hasUnreadChecks = false
    // For review: PullRequest.failsOnlyOptional.
    package var failsOnlyOptional: Bool?
    // My PRs: the start of the commit that the mark of the checks is about, for its tip once the
    // mark is old (ReviewsPanelModel.markTip).
    package var head: String?
    // For review and My PRs: how many checks began before the PR got its target branch
    // (RowText.oldTarget), or nil when none did. It shows with the checks, by Approve and in the
    // confirm of a merge, and stops nothing.
    package var checksNote: String?
    // My PRs: the items that wait for Address comments, the threads of the later Copilot reviews,
    // and the proposals and questions that wait for the user, where a CI question the row shows
    // counts as one. The row menu reads them.
    package var waiting: Int
    // Who said the ones that wait for Address comments, the newest first, and when the last of them
    // was.
    package var waitingFrom: [String] = []
    package var waitingAt: Date?
    package var laterCopilot: Int
    package var questions: Int
    // My PRs: how many of the proposals only ask the user to pick one, which the review window
    // counts as questions, and how many are a reply or a ticket edit. The rest are fixes.
    package var choices = 0
    package var replies = 0
    package var ticketEdits = 0
    // My PRs: the CI fixes that Bifrost kept and nobody needs any more (CIHold.hasUnused). They
    // don't wait for the user, so they're a quiet note and never part of questions.
    package var unusedFixes: Int
    // My PRs: the proposals and questions whose conversations were resolved on GitHub
    // (Question.isQuiet), just as quiet.
    package var unusedProposals: Int
    // My PRs: true when the writes of an earlier round that stopped wait for Try again (a kept
    // outbox) and no round runs. The row menu can drop them.
    package var unsentUpdates: Bool
    // My PRs: the count of the files that Bifrost found in the copy of the PR, not on GitHub,
    // when the work started to wait for the user (WaitsForYou.files). The row menu offers
    // Discard changes for them.
    package var unsavedFiles: Int
    // What can help after the failure that the row shows (PRState.next).
    package var next: NextStep
    // For review: the agent asked something during its review and waits for you.
    package var asks = false
    // My PRs: true when the reason of the row is the one of changes that wait in the copy, and no
    // round or Apply failed. A new round would stop at once on the same changes.
    package var copyWaits: Bool
    // My PRs: true when a click can start a conflict round (Resolve conflicts): GitHub says that
    // the PR has conflicts, the PR does not come from a fork, and no round runs or waits and no
    // writes wait for the PR. The setting of the conflict rounds does not change it.
    package var resolvable: Bool
    // My PRs: the resolved merge that waits for Push merge or Discard. It's there next to
    // proposals too, while the row's text is about those.
    package var merge: WaitingMerge?
    // For review: the author hasn't made it ready for review yet.
    package var isDraft: Bool

    package init(
        id: PRKey, state: RowState, repo: String, title: String, dot: RowTone? = nil,
        tag: RowLabel? = nil, review: RowLabel? = nil, reviewers: [Reviewer] = [],
        notes: [String] = [], since: RowLabel? = nil, checks: RowLabel? = nil, status: RowLabel,
        reviewable: Bool = false, approve: ApproveOffer? = nil, draft: DraftEvent? = nil,
        approveCheck: ApproveCheck? = nil, pendingOnGitHub: Bool = false,
        findingsPanel: Bool = false, nits: Int = 0, ci: CIState? = nil, head: String? = nil,
        checksNote: String? = nil, waiting: Int = 0, laterCopilot: Int = 0, questions: Int = 0,
        unusedFixes: Int = 0, unusedProposals: Int = 0, unsentUpdates: Bool = false,
        unsavedFiles: Int = 0, next: NextStep = .again, copyWaits: Bool = false,
        resolvable: Bool = false,
        merge: WaitingMerge? = nil, isDraft: Bool = false
    ) {
        self.id = id
        self.state = state
        self.repo = repo
        self.title = title
        self.dot = dot
        self.tag = tag
        self.review = review
        self.reviewers = reviewers
        self.notes = notes
        self.since = since
        self.checks = checks
        self.status = status
        self.reviewable = reviewable
        self.approve = approve
        self.draft = draft
        self.approveCheck = approveCheck
        self.pendingOnGitHub = pendingOnGitHub
        self.findingsPanel = findingsPanel
        self.nits = nits
        self.ci = ci
        self.head = head
        self.checksNote = checksNote
        self.waiting = waiting
        self.laterCopilot = laterCopilot
        self.questions = questions
        self.unusedFixes = unusedFixes
        self.unusedProposals = unusedProposals
        self.unsentUpdates = unsentUpdates
        self.unsavedFiles = unsavedFiles
        self.next = next
        self.copyWaits = copyWaits
        self.resolvable = resolvable
        self.merge = merge
        self.isDraft = isDraft
    }

    package var tab: ReviewsTab {
        switch state {
        case .toReview: .toReview
        case .mine: .mine
        case .reviewed: .reviewed
        case .closed: .closed
        }
    }

    // Only a new request flashes, and only while no failed check stops a review (user decisions,
    // 2026-11-19 and 2026-12-24): until then it doesn't need the user. A failed check that doesn't
    // have to pass stops nothing.
    // Nor does a draft (user decision, 2026-12-24), which is a new request once it's ready.
    // The flash also makes the For review count red and sets the attention dot, and the notice of
    // the request waits for it (ReviewsState.recordNotices). The panel stops the flash when the
    // Row flash setting is off.
    package var flash: Bool { state == .toReview(.newRequest) && !isStoppedByChecks && !isDraft }

    // For review: nobody has given a review of the head and you haven't put it off, so a draft of
    // it that's ready now is news.
    var isStillOpen: Bool {
        switch state {
        case .toReview(let state):
            switch state {
            case .newRequest, .waitingForYou, .reviewed, .newCommits, .draftReady, .failed: true
            case .trustNeeded, .reviewing, .queued, .paused, .youApproved, .youRequestedChanges,
                .youCommented, .approvedByOthers, .teamRequest:
                false
            }
        case .mine, .reviewed, .closed: false
        }
    }

    // True when the agent has a card of the PR to show, also one that needs nothing.
    package var opensProposals: Bool { questions + unusedFixes + unusedProposals > 0 }

    // The tip of a note, for the one that needs a word more.
    package func tip(ofNote note: String) -> String? {
        note == RowText.unusedProposals(unusedProposals) ? RowText.unusedProposalsTip : nil
    }

    // Remove hides only a row that others approved (ReviewsState.hide).
    package var isRemovable: Bool { state == .toReview(.approvedByOthers) }

    // True when the row offers a pending review that an older Bifrost left on GitHub to the Review
    // panel: a Comment or Request changes draft, or an Approve draft, which Approve opens there.
    package var offersDraft: Bool { draft != nil && !findingsPanel || approveCheck == .draft }
}

// What Reviews knows of the clones of the repositories, for the rows (docs/behaviour/reviews.md,
// "Clones and trust"): the clones that run now, and the clones that wait for the trust of the
// user. A queued round of such a repository waits, and its row says why.
package struct CloneStates: Sendable, Equatable {
    package var cloning: Set<RepoName>
    package var needsTrust: Set<RepoName>
    // The PRs whose queued round waits for something else on the same PR (ReviewQueue.heldUp).
    package var heldUp: Set<PRKey>

    package init(
        cloning: Set<RepoName> = [], needsTrust: Set<RepoName> = [],
        heldUp: Set<PRKey> = []
    ) {
        self.cloning = cloning
        self.needsTrust = needsTrust
        self.heldUp = heldUp
    }
}

package enum ReviewRows {
    // The For review rows: the requests of the answer that are not ignored, removed or hidden by
    // the team filter, in the order of the groups, then the oldest request first. Paused rows
    // sort by the end of the pause.
    package static func toReview(
        _ answer: PollAnswer, _ state: ReviewsState, _ config: ReviewsConfig,
        clones: CloneStates = CloneStates(), reviewedHere: [PRKey: ConfirmedReview] = [:],
        now: Date
    ) -> [ReviewRow] {
        ToReviewRules.rows(
            answer, state, config, clones: clones, reviewedHere: reviewedHere, now: now)
    }

    // The My PRs rows: the PRs of the user that are not ignored. A row that needs the user comes
    // first, then the groups of the review status, then the last update first.
    package static func mine(
        _ answer: PollAnswer, _ state: ReviewsState, _ config: ReviewsConfig,
        clones: CloneStates = CloneStates(), now: Date
    ) -> [ReviewRow] {
        MyPRRules.rows(answer, state, config, clones: clones)
    }

    // The new For review rows, with each old row of a held PR that the new rows do not have, at its
    // old place or at the end. A held PR has the progress of a review write (ReviewWrites.held),
    // so a poll that drops its PR does not remove the row while the row shows the progress.
    package static func holding(
        _ held: Set<PRKey>, old: [ReviewRow], new: [ReviewRow]
    ) -> [ReviewRow] {
        guard !held.isEmpty else { return new }
        let present = Set(new.map(\.id))
        var rows = new
        for (index, row) in old.enumerated()
        where held.contains(row.id) && !present.contains(row.id) {
            rows.insert(row, at: min(index, rows.count))
        }
        return rows
    }

    // True when the poll brings the request as new, so its row flashes: a request that Bifrost
    // has not seen and that came after the first turn-on, or a direct request that came again
    // after Bifrost first saw it. Before the first turn-on, no request is new.
    package static func isNewRequest(_ pr: PullRequest, _ state: ReviewsState) -> Bool {
        guard let turnedOnAt = state.turnedOnAt else { return false }
        guard let mark = state.requests[pr.key] else { return pr.requestedAt >= turnedOnAt }
        return pr.isDirectRequest && pr.requestedAt > mark.firstSeen
    }
}
