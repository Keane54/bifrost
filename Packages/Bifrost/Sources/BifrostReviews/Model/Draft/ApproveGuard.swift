// The Approve button (docs/behaviour/reviews.md, "Approve"): the fresh read of the PR before a
// write of the Approve button or of the Review panel (FreshPR), the checks of an approval and the
// guard that makes its one write. Only a click of the user starts an approval, and Bifrost reads
// the PR again just before the write: the write goes only to the PR that GitHub gives for the
// row, only on the commit that Claude reviewed, only when that read says CI passed on that commit,
// and only with no text or with the post of the Review panel (the findings of the mark that the
// user ticked). Approve never submits a draft review: Claude's old Approve draft opens in the
// Review panel, so the user sees it first.
import BifrostFoundation
import Foundation

// The PR as GitHub gives it just before a write of the Approve button or of the Review panel
// (DraftQueries.fresh).
package struct FreshPR: Sendable, Equatable {
    // The login that gh is signed in with now. The user can have switched accounts since the poll.
    package var account: String
    // The node ID of the PR, for an approval with no draft.
    package var id: NodeID
    // The address of the PR that GitHub gives. The guard takes the PR key from it.
    package var url: String
    package var state: PRLifecycle
    package var author: String
    package var headSHA: CommitID
    // The checks of the newest commit. Only their verdict says whether CI passed.
    package var checks: HeadChecks
    // What may still be to come on that commit after a pass.
    package var toCome: PendingChecks
    // The branch the PR is for. A value made without one matches no review.
    package var target: String
    // The newest commit of that branch. Only an approval's read asks for it, and nil is not known.
    package var tip: CommitID?
    // The pending review of the viewer, or nil.
    package var pending: PendingDraft?
    // The newest opinions of the viewer (approvals, change requests and dismissals).
    package var opinions: [ViewerOpinion]
    // The IDs of the viewer's newest reviews, so a later read can tell a new one from these.
    package var ownReviews: [String]

    package init(
        account: String, id: NodeID, url: String, state: PRLifecycle = .open, author: String,
        headSHA: CommitID, target: String = "", tip: CommitID? = nil,
        checks: HeadChecks = HeadChecks(), toCome: PendingChecks = .unread,
        pending: PendingDraft? = nil, opinions: [ViewerOpinion] = [], ownReviews: [String] = []
    ) {
        self.account = account
        self.id = id
        self.url = url
        self.state = state
        self.author = author
        self.headSHA = headSHA
        self.checks = checks
        self.toCome = toCome
        self.target = target
        self.tip = tip
        self.pending = pending
        self.opinions = opinions
        self.ownReviews = ownReviews
    }

    // The PR key of the address that GitHub gave, or nil.
    package var key: PRKey? { PRKey(url: url) }

    // The answer of the read. An answer with errors fails, also next to data, so a part of the
    // data never looks whole, and checks that an error left out never look like a commit with no
    // checks. A PR with no ID, no known state or no head commit is a bad answer, and so is an
    // answer that doesn't say which account it's for.
    package static func decode(_ data: Data) -> Result<FreshPR, GitHubError> {
        ReviewAnswer.pullRequest(data).flatMap { node in
            guard let id = node["id"]?.string.flatMap(NodeID.init),
                let state = node["state"]?.string.flatMap(PRLifecycle.init(rawValue:)),
                let head = node["headRefOid"]?.string.flatMap(CommitID.init),
                let wire = try? JSONDecoder().decode(FreshWire.self, from: data)
            else { return .failure(.badAnswer) }
            var faults = WireFaults()
            let pending = node["pending"].nodes.lazy.compactMap { item -> PendingDraft? in
                guard item["viewerDidAuthor"] == .bool(true),
                    let review = item["id"]?.string.flatMap(NodeID.init)
                else { return nil }
                return PendingDraft(
                    id: review, body: item["body"]?.string ?? "",
                    commit: item["commit"]?.object?["oid"]?.string.flatMap(CommitID.init))
            }.first
            let opinions = ViewerOpinion.list(node["opinions"].nodes)
            guard node["own"]?.object != nil, let target = node["baseRefName"]?.string else {
                return .failure(.badAnswer)
            }
            let own = node["own"].nodes.compactMap { $0["id"]?.string }
            let checks = wire.data.repository.pullRequest.headChecks(&faults)
            return .success(
                FreshPR(
                    account: wire.data.viewer.login, id: id, url: node["url"]?.string ?? "",
                    state: state,
                    author: node["author"]?.object?["login"]?.string ?? "", headSHA: head,
                    target: target,
                    tip: node["baseRef"]?.object?["target"]?.object?["oid"]?.string
                        .flatMap(CommitID.init),
                    checks: checks,
                    toCome: PendingChecks(node, head: head, checks: checks),
                    pending: pending, opinions: opinions, ownReviews: own))
        }
    }

    // The account of the answer and the checks, read with the poll's own reader
    // (PullRequestWire.headChecks).
    private struct FreshWire: Decodable {
        struct Body: Decodable {
            struct Viewer: Decodable { var login: String }
            struct Repository: Decodable { var pullRequest: PullRequestWire }
            var viewer: Viewer
            var repository: Repository
        }
        var data: Body
    }
}

extension ViewerOpinion {
    // The reviews of the viewer in a list of the answer, leaving out any whose state we don't
    // know.
    static func list(_ nodes: [[String: JSONValue]]) -> [ViewerOpinion] {
        nodes.compactMap { item in
            guard let state = item["state"]?.string.flatMap(ReviewState.init(rawValue:)) else {
                return nil
            }
            return ViewerOpinion(
                state: state, commit: item["commit"]?.object?["oid"]?.string,
                submittedAt: item["submittedAt"]?.string.flatMap {
                    try? Date($0, strategy: .iso8601)
                })
        }
    }
}

// Why Bifrost did not approve, or does not know whether GitHub saved the approval. Each text is
// friendly and plain, for the error line of the panel.
package enum ApproveRefusal: Error, Sendable, Equatable {
    // Reviews does not run, or has no good poll yet.
    case notReady
    // gh is signed in to another account than the one the last poll was for.
    case otherAccount
    case closed
    case ownPR
    // The mark of the PR does not let the user approve (any more), or a round runs or waits.
    case notSuggested
    // The head of the PR is not the commit that Claude reviewed.
    case headMoved
    case alreadyApproved
    case ciFailing
    case ciRunning
    // GitHub says the commit has no checks: they haven't started, or the repository has no CI. For
    // now a repository with no CI can't be approved from Bifrost (user decision, 2026-12-22).
    case noChecks
    // The newest result GitHub has is of another commit.
    case checksBehind
    // CI passed on the head, and GitHub hasn't finished its test merge, which can have checks too.
    case mergeUnsettled
    // Bifrost can't read the result, or GitHub gave a word it doesn't know.
    case checksUnread
    // CI passed so far, but nobody has reported these checks, and the base branch asks for them.
    case checksMissing([String])
    // The user has a pending review of their own: an approval can't go next to it.
    case pendingReview
    // The review isn't surely one of every change (ApproveGuard.isWhole, user decision,
    // 2026-12-22). Nothing was sent.
    case notWhole
    // Approve on the row sends no text, and the user ticked a nit or typed something in the Review
    // panel, so the panel opens instead. Nothing was sent.
    case hasMoreToSend
    // Your draft has something you haven't submitted, and a plain approval would leave it out.
    case draftWaits
    // The guard refused the write: it didn't match Claude's review. Nothing was sent.
    case guardRefused
    // The record of the review isn't on disk, so a crash would forget that it went. Nothing was
    // sent.
    case notSaved
    // The review of the panel was changed since the click (FindingsRefusal.changed). Nothing was
    // sent.
    case changed
    // The fresh read failed. Nothing was sent.
    case readFailed(GitHubError)
    // An approval of the PR runs now, and an approval of the Review panel never waits for it.
    // Nothing was sent.
    case busy
    // A review write of the findings form of the PR may have gone, and no poll after it has
    // shown the true state on GitHub (ReviewWrites.waitsForPoll). Nothing was sent.
    case waitsForPoll
    // The same, but only the user can end the wait (FindingsRefusal.unclear). Nothing was sent.
    case unclear
    // Bifrost leaves the saved file of the PR alone, and it may hold a review that's on its way.
    // Nothing was sent.
    case shut(SavedReview.Shut)
    // The same for the one result of the row (FindingsRefusal.resultUnread). Nothing was sent.
    case resultUnread
    // GitHub refused the write; the Event log has its line.
    case refusedByGitHub
    // The write didn't go, for a reason of gh (not installed, not logged in, ...).
    case notSent(GitHubError)
    // GitHub can have saved the approval. Bifrost never sends it again by itself.
    case unknown
    // GitHub saved a review, but not as an approval.
    case notApproved

    // True when GitHub can have saved the approval, so a poll shows the true state.
    package var mayHaveApproved: Bool {
        switch self {
        case .unknown, .notApproved: true
        default: false
        }
    }

    // True when GitHub shows more, or the next step is there: the error line then links to the PR.
    package var linksToGitHub: Bool {
        switch self {
        case .ciFailing, .ciRunning, .noChecks, .checksBehind, .mergeUnsettled, .checksUnread,
            .checksMissing, .pendingReview, .unclear, .shut, .resultUnread, .notWhole:
            true
        default: false
        }
    }

    package var message: String {
        switch self {
        case .notReady:
            "Reviews isn't running right now, so Bifrost didn't approve this pull request."
        case .otherAccount:
            "The GitHub CLI is signed in to another account now, so Bifrost sent nothing. Click "
                + "Refresh, then try again."
        case .closed: "This pull request is closed or merged, so Bifrost didn't approve it."
        case .ownPR: "You can't approve your own pull request."
        case .notSuggested:
            "The agent doesn't suggest Approve for this pull request any more, so Bifrost didn't "
                + "approve it."
        case .headMoved:
            "This pull request changed after the agent's review, so Bifrost didn't approve it. It "
                + "needs a new review."
        case .alreadyApproved: "You already approved this commit on GitHub."
        case .ciFailing: "Checks failed on this pull request, so Bifrost didn't approve it."
        case .ciRunning: "The checks are still running. Approve when they've passed."
        case .noChecks:
            "This commit has no check results, and Bifrost only approves when the checks have "
                + "passed. If the repository has no checks, approve on GitHub."
        case .checksBehind:
            "The checks haven't reported on the latest commit yet. Approve when they've passed."
        case .mergeUnsettled:
            "GitHub is still working out whether this pull request can be merged, and there may be "
                + "checks on the result. Try again in a moment."
        case .checksUnread:
            "Bifrost can't read the checks of this commit, so it can't approve it. Try again, "
                + "or approve on GitHub."
        case .checksMissing(let names):
            names.count == 1
                ? "The checks have passed so far, but the required check \(names[0]) hasn't "
                    + "reported yet. Approve when it has passed."
                : "The checks have passed so far, but \(names.count) required checks haven't "
                    + "reported yet. Approve when they have passed."
        case .pendingReview:
            "You have a pending review on GitHub. Submit or delete it before submitting this one."
        case .notSaved: FindingsRefusal.notSaved.message
        case .changed: FindingsRefusal.changed.message
        case .notWhole:
            "This review may not cover every change for the pull request's current target branch, "
                + "so Bifrost can't approve it. Start a new review, or approve on GitHub."
        case .draftWaits:
            "Your draft has something you haven't submitted yet, so approve from the "
                + "\(ReviewWindowText.name)."
        case .hasMoreToSend:
            "You've changed this review, so open it and approve it from there."
        case .guardRefused:
            "Bifrost stopped this approval because it didn't match the agent's review. Nothing was "
                + "posted."
        case .readFailed(let error):
            "Bifrost couldn't load this pull request from GitHub, so it didn't approve it. "
                + error.message
        case .busy: "This pull request is still being approved, so try again once it's done."
        case .waitsForPoll: FindingsRefusal.unknown.message
        case .unclear: FindingsRefusal.unclear.message
        case .shut(let shut): shut.message
        case .resultUnread: FindingsRefusal.resultUnread.message
        case .refusedByGitHub:
            "GitHub didn't accept the approval. The Event log has the details."
        case .notSent(let error): "Bifrost couldn't approve this pull request. \(error.message)"
        case .unknown:
            "Bifrost couldn't tell if GitHub saved your approval. Click Refresh to check."
        case .notApproved:
            "GitHub saved the review, but not as an approval. Check the pull request on GitHub."
        }
    }
}

package enum ApproveGuard {
    // True when the mark lets the user approve: Claude suggests Approve, or the user deleted
    // Claude's draft with Approve instead (user decision, 2026-11-13).
    package static func isApprovable(_ mark: RecommendationMark) -> Bool {
        mark.value == .approve || mark.deleted
    }

    // The fresh check of an approval: the reason not to write, or nil. The first rule that holds
    // wins. panel: the approval comes from the findings form, where the user can approve against
    // the suggestion with the findings in front of them. base: what the review was compared with.
    package static func refusal(
        _ fresh: FreshPR, viewer: String, mark: RecommendationMark, base: ReviewedBase?,
        panel: Bool = false
    ) -> ApproveRefusal? {
        if fresh.account.lowercased() != viewer.lowercased() { return .otherAccount }
        if fresh.state != .open { return .closed }
        if fresh.author.lowercased() == viewer.lowercased() { return .ownPR }
        if !isApprovable(mark) && !(panel && FindingsPlan.offers(mark)) { return .notSuggested }
        // Approve never submits a draft: Claude's old Approve draft opens in the Review panel.
        if mark.reviewID != nil { return .notSuggested }
        if fresh.headSHA != mark.headSHA { return .headMoved }
        if let refusal = checksRefusal(fresh) { return refusal }
        if ToReviewRules.approvedOnHead(fresh.opinions, head: fresh.headSHA.hex) {
            return .alreadyApproved
        }
        // GitHub keeps one pending review for each user: an approval can't go next to one.
        if fresh.pending != nil { return .pendingReview }
        return isWhole(base, for: fresh.target) ? nil : .notWhole
    }

    // True when the review surely was one of every change: it was compared from the one merge base,
    // with the branch the PR is for now. With more than one, the diff from the first can miss a
    // change, and a review from before Bifrost saved this doesn't say. Without a target, only the
    // merge base counts. Of the target only the name counts: new commits there are no change, and a
    // renamed branch looks the same as another one.
    package static func isWhole(_ base: ReviewedBase?, for target: String? = nil) -> Bool {
        guard let base, base.mergeBases.count == 1 else { return false }
        return target == nil || base.branch == target
    }

    // Why the checks don't let an approval go, or nil: refusal(of:), then what's still to come,
    // which only the read before an approval asks for.
    package static func checksRefusal(_ fresh: FreshPR) -> ApproveRefusal? {
        if let refusal = refusal(of: fresh.checks) { return refusal }
        return switch fresh.toCome {
        case .none: nil
        case .running: .ciRunning
        case .notReported(let names): .checksMissing(names)
        case .unread: .checksUnread
        }
    }

    // Why these checks don't let an approval go, or nil. The row asks this too
    // (ToReviewRules.approveOffer), so the two never disagree. Only an explicit pass of the head
    // does (user decision, 2026-12-22): no checks, a result of another commit and one Bifrost can't
    // read are never taken for one. After that pass, GitHub's test merge has to pass as well when
    // it has a result of its own.
    package static func refusal(of checks: HeadChecks) -> ApproveRefusal? {
        switch checks.verdict {
        case .passed:
            switch checks.testMerge {
            case .none, .made(.passed), .made(.absent): nil
            case .beingMade: .mergeUnsettled
            case .made(.failing): .ciFailing
            case .made(.running): .ciRunning
            case .made(.unread), .unread: .checksUnread
            }
        case .failing: .ciFailing
        case .running: .ciRunning
        case .noChecks: .noChecks
        case .unread where !checks.onHead: .checksBehind
        // It did fail, but the list of its checks is cut.
        case .unread where checks.rollup == .failing: .ciFailing
        case .unread: .checksUnread
        }
    }

    // The one write of the approval, or nil when the guard refuses it. The write goes only to the
    // PR of the row (the key of the address that GitHub gave), only on the reviewed commit, only
    // when CI passed on it, only with no pending review of the user, only for a review of every
    // change, and only for a mark with no draft: it approves the head commit with no text. An
    // approval of the Review panel with a summary or a finding goes in one review write with the
    // event Approve (FindingsPlan.write).
    package static func write(
        _ fresh: FreshPR, pr: PRKey, mark: RecommendationMark, base: ReviewedBase?,
        panel: PanelApproval? = nil, click: UserClick
    ) -> GitHubWrite? {
        guard fresh.key == pr, isApprovable(mark) || panel?.mark == mark, mark.reviewID == nil,
            fresh.headSHA == mark.headSHA, checksRefusal(fresh) == nil, fresh.pending == nil,
            isWhole(base, for: fresh.target)
        else { return nil }
        guard let run = panel?.run, !FindingsPlan.review(run, .approve).isEmpty else {
            return .approveCommit(pr: fresh.id, commit: fresh.headSHA, click: click)
        }
        return FindingsPlan.write(
            fresh, pr: pr, mark: mark, run: run, event: .approve, click: click)
    }

    // The result of the write from the answer of GitHub: nil when GitHub approved. An answer with
    // no review is unknown, and a review in another state is not an approval.
    package static func outcome(_ answer: Data, of write: GitHubWrite) -> ApproveRefusal? {
        guard let node = write.answerNode(answer), node["id"]?.string?.isEmpty == false else {
            return .unknown
        }
        return node["state"] == .string(ReviewState.approved.rawValue) ? nil : .notApproved
    }
}
