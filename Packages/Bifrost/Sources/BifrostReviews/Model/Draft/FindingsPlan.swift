// The findings form of the Review panel (docs/behaviour/reviews.md, "The Review panel"): what a
// review of an agent's result sends, its checks, the fresh check of the PR and the guard of its one
// write. The review holds only the summary and the findings you ticked, as they are in the form.
// It's always made from the run on this Mac, so nothing else can get into it, and the private note
// is never a part of it.
import BifrostFoundation
import Foundation

// What the Review panel posts with a review of Claude's findings: the review text and the line
// comments. The private note of the mark is never a part of it.
package struct ReviewPost: Sendable, Equatable {
    package var body: String
    package var threads: [DraftComment]

    package init(body: String, threads: [DraftComment]) {
        self.body = body
        self.threads = threads
    }

    // True when the post has no review text and no line comment: an approval with no text.
    package var isEmpty: Bool { body.trimmed().isEmpty && threads.isEmpty }
}

// An approval from the Review panel: the mark that the panel showed, and its run as the form has
// it.
package struct PanelApproval: Sendable, Equatable {
    package var mark: RecommendationMark
    package var run: ReviewRun

    package init(mark: RecommendationMark, run: ReviewRun) {
        self.mark = mark
        self.run = run
    }
}

// Why the findings form sent no review, or why Bifrost does not know whether GitHub saved it.
// Each text is friendly and plain, for the error line of the form.
package enum FindingsRefusal: Error, Sendable, Equatable {
    // The row does not offer the findings now (a round runs, the mark changed, Reviews is off),
    // or the form did not open this mark.
    case notOffered
    // Another action of the form, or another write of the PR, runs now. This one sent nothing.
    case busy
    // gh is signed in to another account than the one the last poll was for.
    case otherAccount
    case closed
    case ownPR
    // The head of the PR is not the commit that Claude reviewed.
    case headMoved
    // The user has a pending review of their own: a review can't go next to it.
    case pendingReview
    case needsSummary
    case empty
    // A ticked finding has no text any more.
    case blankFinding
    case tooLong
    // The guard refused the write: it didn't match Claude's findings. Nothing was sent.
    case guardRefused
    // The fresh read failed. Nothing was sent.
    case readFailed(GitHubError)
    // The record of the review isn't on disk, so a crash would forget that it went. Nothing was
    // sent.
    case notSaved
    // The review was changed between the click and the write, as when you added one of its findings
    // to your draft in the review window. Nothing was sent.
    case changed
    // Bifrost leaves the saved file of the PR alone, and it may hold a review that's on its way.
    // Nothing was sent.
    case shut(SavedReview.Shut)
    // That file has a result Bifrost can't read, which may be the one of the row (SavedReview.run).
    // The rest of the file still works, so a new review can go. Nothing was sent.
    case resultUnread
    // GitHub refused the write; the Event log has its line.
    case refusedByGitHub
    // GitHub can have saved the review. Bifrost never sends it again by itself.
    case unknown
    // No answer came for a review, and GitHub has a new one of the user's that isn't what was sent.
    // It can be the same one, changed since, so only the user can end the wait. Nothing was sent.
    case unclear
    // GitHub saved the review, but a read after it found something else than what was sent.
    case differs
    // The write didn't go, for a reason of gh (not installed, not logged in, ...).
    case notSent(GitHubError)
    // The approval of Approve didn't go through, for this reason.
    case approveRefused(ApproveRefusal)

    // True when GitHub can have saved the review, so a poll shows the true state.
    package var mayHaveChanged: Bool {
        switch self {
        case .unknown, .differs: true
        case .approveRefused(let refusal): refusal.mayHaveApproved
        default: false
        }
    }

    // True when the answer is on GitHub, so the error line links to the PR there.
    package var linksToGitHub: Bool {
        switch self {
        case .pendingReview, .unclear, .differs, .shut, .resultUnread: true
        case .approveRefused(let refusal): refusal.linksToGitHub
        default: false
        }
    }

    package var message: String {
        switch self {
        case .notOffered:
            "You can't send this review right now, its row in the Reviews panel shows why."
        case .busy: "A review of this pull request is still sending, so try again once it's done."
        case .otherAccount: ApproveRefusal.otherAccount.message
        case .closed: "This pull request has been closed or merged, so the review wasn't sent."
        case .ownPR: "You can't review your own pull request, so the review wasn't sent."
        case .headMoved:
            "This pull request has changed since this review, so you'll need a new review before "
                + "sending."
        case .pendingReview: ApproveRefusal.pendingReview.message
        case .needsSummary: "Add a summary to request changes."
        case .empty: "Add a summary or tick a finding before you comment."
        case .blankFinding: "A finding you ticked has no text. Add some, or untick it."
        case .tooLong:
            "This review is too long for GitHub, so untick some findings or shorten the summary."
        case .guardRefused:
            "This review didn't match the findings, so Bifrost stopped it and nothing was posted."
        case .readFailed(let error):
            "Bifrost couldn't load this pull request from GitHub, so the review wasn't sent. "
                + error.message
        case .notSaved:
            "Bifrost couldn't save a record of this review, so it wasn't sent. Check that your "
                + "Mac has free space, then try again."
        case .changed:
            "This review changed while Bifrost was getting ready to send it, so nothing was sent. "
                + "Check it, then send it again."
        case .shut(let shut): shut.message
        case .resultUnread:
            "Bifrost can't read this review, so it can't show or send it. Nothing you typed on it "
                + "is deleted. Start a new review, or review on GitHub."
        case .refusedByGitHub: "GitHub rejected the review, check the Event log for details."
        case .unknown:
            "Bifrost can't tell whether GitHub saved your review, so click Refresh to check."
        case .unclear:
            "GitHub has a new review of yours that isn't the same as the one you sent, so Bifrost "
                + "can't tell whether yours went. Look on GitHub, then say whether it's there."
        case .differs:
            "Your review was submitted, but it differs from your draft. Check it on GitHub."
        case .notSent(let error): "Bifrost couldn't send this review. \(error.message)"
        case .approveRefused(let refusal): refusal.message
        }
    }
}

package enum FindingsPlan {
    // The post of the ticks and the summary. The review text is the summary as the user typed it
    // (when it is not blank), then the paragraph of each ticked finding that has no line comment,
    // with a blank line between them. Each ticked finding on the diff gives its line comment.
    // The ticks go in the order of the list, and a tick that is not a finding is ignored. Each
    // finding loses any AI credit first (Attribution), also one a mark stored before the read
    // took it out, and a finding that was nothing but credit gives nothing.
    package static func post(_ findings: [Finding], ticked: Set<Int>, summary: String)
        -> ReviewPost
    {
        let chosen = ticked.sorted().filter { findings.indices.contains($0) }
            .map { withoutCredit(findings[$0]) }.filter { !$0.body.trimmed().isEmpty }
        let summaryPart = summary.trimmed().isEmpty ? [] : [summary]
        let paragraphs = chosen.filter { $0.comment == nil }.map(\.paragraph)
        return ReviewPost(
            body: (summaryPart + paragraphs).joined(separator: "\n\n"),
            threads: chosen.compactMap(\.comment))
    }

    // What a review of the run sends with the verdict: the summary and the ticked findings, with
    // your edits.
    package static func review(_ run: ReviewRun, _ verdict: ReviewEvent) -> SentReview {
        let findings = run.included
        let post = post(
            findings.map(\.current), ticked: Set(findings.indices), summary: run.currentSummary)
        return SentReview(
            verdict, run: run.id, findings: findings.map(\.id), body: post.body,
            comments: post.threads)
    }

    // The reason not to send the run with the verdict, before the fresh read, or nil.
    package static func problem(_ run: ReviewRun, _ verdict: ReviewEvent) -> FindingsRefusal? {
        if run.included.contains(where: { $0.current.body.trimmed().isEmpty }) {
            return .blankFinding
        }
        let review = review(run, verdict)
        return problem(
            ReviewPost(body: review.body, threads: review.comments), summary: run.currentSummary,
            event: verdict)
    }

    // The checks of a post and of the summary that the user typed before the fresh read: the
    // reason not to send it with the event, or nil. GitHub refuses a text over its limit. Request
    // changes needs a summary that the user typed: the paragraphs of the findings do not count. A
    // Comment needs a review text or a line comment. An empty Approve is a plain approval.
    package static func problem(_ post: ReviewPost, summary: String, event: ReviewEvent)
        -> FindingsRefusal?
    {
        func over(_ text: String) -> Bool { text.utf16.count > ReviewResult.maxReviewBody }
        if over(post.body) || post.threads.contains(where: { over($0.body) }) { return .tooLong }
        switch event {
        case .requestChanges where summary.trimmed().isEmpty: return .needsSummary
        case .comment where post.isEmpty: return .empty
        case .approve, .comment, .requestChanges: return nil
        }
    }

    // The fresh check of a review of the findings: the reason not to write, or nil. The first rule
    // that holds wins. The head must still be the commit the agent reviewed, for each verdict: a
    // finding's lines are lines of that commit, and on another one they can hold another text.
    // GitHub keeps one pending review for each user, so a review can't go next to one, whoever
    // made it.
    package static func refusal(
        _ fresh: FreshPR, viewer: String, mark: RecommendationMark
    ) -> FindingsRefusal? {
        if fresh.account.lowercased() != viewer.lowercased() { return .otherAccount }
        if fresh.state != .open { return .closed }
        if fresh.author.lowercased() == viewer.lowercased() { return .ownPR }
        guard offers(mark) else { return .notOffered }
        if fresh.headSHA != mark.headSHA { return .headMoved }
        return fresh.pending == nil ? nil : .pendingReview
    }

    // The finding with its body's AI credit taken out.
    private static func withoutCredit(_ finding: Finding) -> Finding {
        var finding = finding
        finding.body = Attribution.strip(finding.body)
        return finding
    }

    // True when the mark offers its findings in the form: any result Bifrost keeps on this Mac.
    // Not one with a draft on GitHub, which only an older Bifrost left, nor one whose draft the
    // user deleted.
    package static func offers(_ mark: RecommendationMark) -> Bool {
        mark.reviewID == nil && !mark.deleted
    }

    // The one review write of the run with the verdict, or nil when the guard refuses it. The write
    // goes only to the PR of the row (the key of the address that GitHub gave), only for a mark
    // that offers its findings and the run that left it, only while the head is the commit of the
    // run, pinned to that commit, and only with no pending review of the user. ApproveGuard uses
    // it for an approval with a text or a finding.
    package static func write(
        _ fresh: FreshPR, pr: PRKey, mark: RecommendationMark, run: ReviewRun,
        event: ReviewEvent, click: UserClick
    ) -> GitHubWrite? {
        guard fresh.key == pr, offers(mark), run.matches(mark), fresh.headSHA == run.commit,
            fresh.pending == nil
        else { return nil }
        let review = review(run, event)
        return .reviewCommit(
            pr: fresh.id, commit: run.commit, event: event, body: review.body,
            threads: review.comments, click: click)
    }

    // The ID that GitHub gave the review of the write, or nil: without one, Bifrost can't tell
    // whether it's there. The read that follows tells whether it's the review that was sent.
    package static func reviewID(_ answer: Data, of write: GitHubWrite) -> String? {
        write.answerNode(answer)?["id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    // The answer of the read of your own reviews on a PR (DraftQueries.ownReviews). An answer
    // with errors fails, so a part of it never looks like the whole list.
    package static func ownReviews(_ data: Data) -> Result<[OwnReview], GitHubError> {
        ReviewAnswer.pullRequest(data).flatMap { node in
            let nodes = node["reviews"].nodes
            let reviews = nodes.compactMap(OwnReview.init)
            return reviews.count == nodes.count ? .success(reviews) : .failure(.badAnswer)
        }
    }

    // The refusal of a write that failed. A write that GitHub can have made is unknown, and
    // Bifrost never sends it again by itself.
    package static func failure(_ error: GitHubError) -> FindingsRefusal {
        if error.writeMayHaveHappened { return .unknown }
        if case .refused(let line) = error, !line.isEmpty { return .refusedByGitHub }
        return .notSent(error)
    }
}
