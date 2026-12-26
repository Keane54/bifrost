// The texts, the tips and the colours of the rows (docs/behaviour/reviews.md, "The rows"). The
// texts are in-app texts: friendly, plain English.
import BifrostFoundation
import Foundation

package enum RowText {
    // MARK: - Shared with the PR Workspace and the notifications

    package static let requiresAttention = "Requires attention"
    package static let requiresTrust = "Requires trust"
    package static let agentError = "Huginn error"
    package static let reviewReady = "Review ready"
    package static let reviewFailed = "Review failed"
    package static let awaitingReview = "Awaiting review"
    package static let conflictsResolved = "Conflicts resolved"
    package static let notApplied = "Change not applied"
    package static let unpushed = "Unpushed changes"
    package static let question = "Question"

    package static func suggests(_ value: Recommendation) -> String {
        "Suggests: \(recommendation(value))"
    }

    // MARK: - Line 2

    // How long ago a time was: under one minute is "just now", then "5m ago", "3h ago", "2d ago".
    package static func age(_ span: Duration) -> String {
        let seconds = span.components.seconds
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86_400)d ago"
    }

    // A note that ends with an age, with the longest one, "just now", in its place, so a row can
    // keep room for it. Any other note stays as it is.
    package static func longestAge(in note: String) -> String {
        guard note.hasSuffix(" ago") else { return note }
        return (note.split(separator: " ").dropLast(2) + ["just now"]).joined(separator: " ")
    }

    // The PR number as "#2027". Plain string interpolation, so it never picks up the thousands
    // separator that a localized SwiftUI Text would add ("#2,027").
    package static func number(_ number: Int) -> String {
        "#\(number)"
    }

    // The size of a PR: "+12 −3", with the minus sign U+2212 and without the one that's nothing.
    package static func size(additions: Int, deletions: Int) -> String {
        [additions > 0 ? "+\(additions)" : nil, deletions > 0 ? "\u{2212}\(deletions)" : nil]
            .compactMap(\.self).joined(separator: " ")
    }

    // The two parts of a note that is a size, or nil for any other note.
    package static func sizeParts(_ note: String) -> (added: Substring?, removed: Substring?)? {
        guard !note.isEmpty,
            let match = note.wholeMatch(of: /(\+[0-9]+)? ?(\x{2212}[0-9]+)?/)
        else { return nil }
        return (match.output.1, match.output.2)
    }

    // The span from the time to now.
    static func span(since time: Date, now: Date) -> Duration {
        .seconds(now.timeIntervalSince(time))
    }

    // MARK: - For review

    static let team = RowLabel(text: "team", tone: .dim, tip: nil)

    // The text on the right of a For review row in its state. A new request shows its buttons
    // instead, so it has no text. A pause shows the minutes left, at least 1.
    package static func toReview(_ state: ToReviewState, now: Date) -> String {
        switch state {
        case .newRequest: ""
        case .draftReady: reviewReady
        case .reviewed: suggests(.approve)
        case .newCommits: "New commits"
        case .failed: reviewFailed
        case .waitingForYou: "Waiting for you"
        case .trustNeeded: requiresTrust
        case .reviewing: "Reviewing"
        case .queued: "Queued"
        case .paused(let until):
            "Snoozed \(max(1, Int((until.timeIntervalSince(now) / 60).rounded(.up))))m"
        case .youApproved: "You approved"
        case .youRequestedChanges: "You requested changes"
        case .youCommented: "You commented"
        case .approvedByOthers: "Approved by others"
        case .teamRequest: "Team request"
        }
    }

    // The agent of a review waits for your answer.
    static let asks = RowLabel(text: question, tone: .red, tip: "Answer in the session.")

    // Why a queued round waits: for something else on its PR (heldUp), or for a slot.
    private static func queued(_ heldUp: Bool, slot: String) -> String {
        heldUp
            ? "Waiting for other work on this pull request"
            : "Waiting for a \(slot) slot"
    }

    // The tip of the text of a state, or nil. heldUp: why a queued round waits (queued).
    static func tip(_ state: ToReviewState, heldUp: Bool = false) -> String? {
        switch state {
        case .failed(let reason): reason
        case .queued: queued(heldUp, slot: "review")
        case .trustNeeded: trustTip
        case .newCommits: newCommitsTip
        case .newRequest, .draftReady, .reviewed, .waitingForYou, .reviewing, .paused,
            .youApproved, .youRequestedChanges, .youCommented, .approvedByOthers, .teamRequest:
            nil
        }
    }

    // The tip of a row whose Claude review is on an older commit than the head.
    static let newCommitsTip =
        "Huginn reviewed an older commit. Review again to check the new changes."

    // The tip of a row whose work waits for the trust of its repository.
    static let trustTip = "Click Trust at the top of the panel to start."

    static let ciFailing = "Checks failed"
    static let ciRunning = "Checks running"
    static let ciFailingTip = "Review and approval are off until the checks pass."
    static let optionalFailingTip =
        "Only optional checks failed. Huginn can review now, approval needs them to pass."
    static let ciRunningTip = "Huginn can review now, approval needs the checks to pass."

    // The text of Claude's result on the right of a row, and the colour of the text and of the
    // dot.
    static func text(_ result: ClaudeResult) -> RowLabel {
        switch result {
        case .approve: RowLabel(text: suggests(.approve), tone: .green, tip: nil)
        case .comment: RowLabel(text: reviewReady, tone: .amber, tip: nil)
        case .changes: RowLabel(text: suggests(.requestChanges), tone: .red, tip: nil)
        case .deleted: RowLabel(text: "Draft deleted", tone: .dim, tip: nil)
        case .others: RowLabel(text: "Approved by others", tone: .dim, tip: nil)
        }
    }

    // The tip of a mark of Claude: what Claude suggests and why, and what to do next, in one flow
    // of text. On a row that suggests Approve, the next step follows the findings: nothing, only
    // nits (which Approve does not post), or a finding above a nit (Approve opens the Review
    // panel).
    static func suggestion(_ mark: RecommendationMark, _ state: ToReviewState) -> String? {
        let name = recommendation(mark.value)
        switch state {
        case .reviewed:
            if mark.findings.isEmpty { return sentence(name, mark.why) }
            guard mark.findings.aboveNits else {
                return "\(sentence(name, mark.why)) Nits aren't posted."
            }
            return "\(sentence(name, mark.why)) Click Approve to check Huginn's findings."
        case .draftReady:
            let next =
                mark.value == .approve
                ? "Click Approve to check Huginn's draft."
                : "Click \(name) to check the draft and send it."
            return "\(sentence(name, mark.why)) \(next)"
        case .newRequest, .newCommits, .failed, .waitingForYou, .trustNeeded, .reviewing, .queued,
            .paused, .youApproved, .youRequestedChanges, .youCommented, .approvedByOthers,
            .teamRequest:
            return nil
        }
    }

    // The recommendation as a sentence, "Huginn suggests: <name> - <why>.". The review skill
    // asks for a why in lower case with no full stop at the end (bifrost-mode.md).
    private static func sentence(_ name: String, _ why: String) -> String {
        "Huginn suggests: \(name)\(sentenceEnd(why))"
    }

    // The end of the recommendation line after the name: " - <why>." or "." with no why. A why
    // that ends a sentence gets no second full stop. The Review panel shows the line with the
    // name in its colour.
    package static func sentenceEnd(_ why: String) -> String {
        guard !why.isEmpty else { return "." }
        let ends = why.hasSuffix(".") || why.hasSuffix("!") || why.hasSuffix("?")
        return " - \(why)\(ends ? "" : ".")"
    }

    package static func recommendation(_ value: Recommendation) -> String {
        switch value {
        case .approve: "Approve"
        case .comment: "Comment"
        case .requestChanges: "Request changes"
        }
    }

    // The progress of a review write on its row, in the place of the state text and the buttons:
    // "Approving…", "Commenting…" or "Requesting changes…" in the text colour while the write
    // runs, then "Approved", "Commented" or "Changes requested" in the colour of the review.
    package static func progress(_ progress: ReviewWriteProgress) -> RowLabel {
        switch progress {
        case .running(let review):
            let text =
                switch review {
                case .approve: "Approving"
                case .comment: "Commenting"
                case .requestChanges: "Requesting changes"
                }
            return RowLabel(text: text + "\u{2026}", tone: .plain, tip: nil)
        case .confirmed(let review):
            let text =
                switch review {
                case .approve: "Approved"
                case .comment: "Commented"
                case .requestChanges: "Changes requested"
                }
            return RowLabel(text: text, tone: review.tone, tip: nil)
        }
    }

    // The line of an Approve of Claude with no draft: the count of the findings of each kind
    // that is not 0, in the order bugs, minor points, nits, or that there are none.
    package static func found(_ findings: [Finding]) -> String {
        findings.isEmpty ? noFindings : findingsList(findings)
    }

    package static let noFindings = "No findings"

    // The count of the findings of each kind that is not 0, in the order bugs, minor points,
    // nits, joined "a and b" or "a, b and c": "2 minor points and 1 nit". The line of a row and
    // the notification of a round that suggests Approve use it.
    package static func findingsList(_ findings: [Finding]) -> String {
        let kinds: [(FindingKind, String, String)] = [
            (.bug, "bug", "bugs"), (.minor, "minor point", "minor points"), (.nit, "nit", "nits"),
        ]
        let parts = kinds.compactMap { kind, one, many -> String? in
            let found = findings.count(kind)
            return found == 0 ? nil : count(found, one, many)
        }
        return parts.count < 2
            ? parts.joined()
            : parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "")
    }

    // The line of Claude's result in place of the author, the size and the age.
    static func line(_ result: ClaudeResult, drafted: Drafted?, approvals: Int) -> String {
        switch result {
        case .deleted:
            return "Huginn review deleted"
        case .others:
            let who = approvals == 0 ? "Others" : count(approvals, "person", "people")
            return "\(who) approved"
        case .approve, .comment, .changes:
            guard let drafted else { return "Huginn drafted a review." }
            let comments = count(drafted.comments, "comment", "comments")
            if drafted.summary && drafted.comments > 0 {
                return "Huginn drafted a summary and \(comments)."
            }
            if drafted.summary { return "Huginn drafted a summary." }
            return drafted.comments > 0
                ? "Huginn drafted \(comments)." : noFindings
        }
    }

    // MARK: - Reviewed and Closed

    // When you reviewed a kept PR, such as "reviewed 2d ago".
    static func reviewedAge(_ reviewedAt: Date, now: Date) -> String {
        "reviewed \(age(span(since: reviewedAt, now: now)))"
    }

    // The amber note of the commits that landed after your review, with its tip, or nil when
    // there are none. An unknown count, after a rewrite or a long run of commits, just says there
    // are new ones.
    static func since(_ since: CommitsSince) -> RowLabel? {
        switch since {
        case .count(let commits) where commits > 0:
            let text = count(commits, "new commit", "new commits")
            return RowLabel(text: text, tone: .amber, tip: "\(text) since your review.")
        case .unknown:
            return RowLabel(
                text: "New commits", tone: .amber, tip: "New commits since your review.")
        case .none, .count:
            return nil
        }
    }

    // Your verdict on the right of a Reviewed or Closed row, in the words, colour and tip that a
    // For review row gives it, or that it was dismissed.
    static func verdict(
        _ verdict: ReviewVerdict, isDismissed: Bool = false, now: Date
    ) -> RowLabel {
        if isDismissed {
            return RowLabel(
                text: "Review dismissed", tone: verdict.tone,
                tip: "Your review of this pull request was dismissed on GitHub.")
        }
        let state = ToReviewRules.you(verdict)
        return RowLabel(text: toReview(state, now: now), tone: verdict.tone, tip: tip(state))
    }

    // The label of a Closed row, which shows with its square as a My PRs review status does.
    static func closure(_ closure: PRClosure) -> RowLabel {
        switch closure {
        case .merged: RowLabel(text: "Merged", tone: .accent, tip: nil)
        case .closed: RowLabel(text: "Closed", tone: .dim, tip: nil)
        }
    }

    // MARK: - My PRs

    // The review status, with the tip of a PR whose lists GitHub cut.
    package static func status(_ status: ReviewStatus, cut: Bool) -> RowLabel {
        let tip = cut ? "Bifrost read only the newest items of this PR." : nil
        return switch status {
        case .changesRequested: RowLabel(text: "Changes requested", tone: .red, tip: tip)
        case .comments: RowLabel(text: "Comments", tone: .blue, tip: tip)
        case .approved: RowLabel(text: "Approved", tone: .green, tip: tip)
        case .pending: RowLabel(text: awaitingReview, tone: .dim, tip: tip)
        case .drafted: RowLabel(text: "In draft", tone: .dim, tip: tip)
        }
    }

    static let forkReason =
        "This pull request comes from a fork. Bifrost can't push there, so Huginn leaves its "
        + "comments to you."

    static let unpushedTip =
        "Blocks the merge. Ask Huginn to commit the changes, or discard them."
    static let unpushedCommentsTip =
        "Blocks new comments. Ask Huginn to commit the changes, or discard them."
    static let unpushedCITip =
        "Blocks the fix for failed checks. Ask Huginn to commit the changes, or discard them."
    static let askAgainTip =
        "Not applied, conflicts come first. Discard the changes, then ask again once the merge is "
        + "done."

    static let mergeReadyTip =
        "The merge is ready on this Mac and hasn't been pushed. Choose Push merge or Discard merge."

    // The Claude state on the right of a My PRs row.
    package static func claude(_ state: ClaudeState, heldUp: Bool = false) -> RowLabel {
        switch state {
        case .proposals(let proposals, let questions, let reason):
            RowLabel(
                text: pending(proposals: proposals, questions: questions), tone: .amber,
                tip: reason)
        case .waitsForYou(let reason):
            RowLabel(text: requiresAttention, tone: .red, tip: reason)
        case .unpushedChanges:
            RowLabel(text: unpushed, tone: .amber, tip: unpushedTip)
        case .unpushedComments:
            RowLabel(text: unpushed, tone: .amber, tip: unpushedCommentsTip)
        case .askAgain:
            RowLabel(text: notApplied, tone: .amber, tip: askAgainTip)
        case .unpushedCI:
            RowLabel(text: unpushed, tone: .amber, tip: unpushedCITip)
        case .fixing(let items):
            RowLabel(
                text: "Addressing \(items)", tone: .plain,
                tip: "Huginn is working on \(count(items, "comment", "comments")).")
        case .resolvingConflicts:
            RowLabel(
                text: "Resolving conflicts", tone: .plain,
                tip: "Huginn is resolving the merge conflicts with the base branch.")
        case .fixingCI:
            RowLabel(text: "Fixing checks", tone: .plain, tip: nil)
        case .retryingCI:
            RowLabel(
                text: "Re-running checks", tone: .dim,
                tip: "Bifrost re-ran the failed jobs and is waiting for the result.")
        case .mergeReady(let reason):
            RowLabel(text: conflictsResolved, tone: .amber, tip: reason ?? mergeReadyTip)
        case .conflicts(let reason?):
            RowLabel(text: "Conflicts", tone: .red, tip: reason)
        case .conflicts(nil):
            RowLabel(
                text: "Conflicts", tone: .amber,
                tip: "This branch has conflicts with its base branch. Choose Resolve conflicts to "
                    + "let Huginn resolve them.")
        case .queued:
            RowLabel(text: "Queued", tone: .dim, tip: queued(heldUp, slot: "session"))
        case .trustNeeded:
            RowLabel(text: requiresTrust, tone: .dim, tip: trustTip)
        case .cloning:
            RowLabel(text: "Copying", tone: .dim, tip: nil)
        case .waiting:
            RowLabel(text: "Waiting", tone: .dim, tip: nil)
        // The Merge button shows in place of the text.
        case .readyToMerge:
            RowLabel(text: "", tone: .plain, tip: nil)
        case .error(let reason):
            RowLabel(text: agentError, tone: .red, tip: reason)
        case .fork:
            RowLabel(text: "Fork", tone: .dim, tip: forkReason)
        }
    }

    // What waits on the row, such as "3 proposals pending", "2 proposals and 1 question pending"
    // or "1 question pending". A kind with none left is dropped, so a row only names what's there.
    private static func pending(proposals: Int, questions: Int) -> String {
        let parts = [
            proposals > 0 ? count(proposals, "proposal", "proposals") : nil,
            questions > 0 ? count(questions, "question", "questions") : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: " and ") + " pending"
    }

    // The cross after the title of a PR with failed checks.
    static func failedChecks(_ count: Int) -> RowLabel {
        RowLabel(
            text: "\u{2715}", tone: .red, tip: "\(Self.count(count, "check", "checks")) failed")
    }

    // The turning loader after the title of a PR whose CI is running, in the place of the cross.
    // The row draws the loader, so the text is empty.
    package static let ciRunningMark = RowLabel(
        text: "", tone: .amber, tip: "The checks are running.", loader: true)

    // The tick after the title of a PR whose CI passed, in the place of the cross.
    package static let passedMark = RowLabel(
        text: "\u{2713}", tone: .green, tip: "The checks passed.")

    // The mark after the title of a My PRs row: the loader while CI runs, then the tick when it
    // passed, then the cross for failed checks, or nothing.
    static func checksMark(failed: Int, ci: CIState?) -> RowLabel? {
        // GitHub's rollup is current for the head, and it only says running or passed while no
        // current check has failed. A count next to either comes from an older run that a re-run
        // has replaced, or a cancelled one, so the loader or the tick wins.
        if ci == .running { return ciRunningMark }
        if ci == .passed { return passedMark }
        return failed > 0 ? failedChecks(failed) : nil
    }

    // The note about checks that began before the PR got the target it has now, or nil when there
    // are none. It says what's known: when they began, not what they tested. A re-run of a workflow
    // keeps the merge it first tested.
    static func oldTarget(_ checks: HeadChecks, base: String) -> String? {
        let old = checks.beforeTarget
        guard !old.isEmpty else { return nil }
        let (one, all) = (old.count == 1, checks.checks.count)
        let counted =
            if checks.cut {
                "At least \(count(old.count, "check", "checks"))"
            } else if old.count < all {
                "\(old.count) of \(all) checks"
            } else {
                one ? "The only check" : "All \(all) checks"
            }
        let they = one ? "It" : "They"
        let again = one ? "Re-running it" : "Re-running them"
        return "\(counted) started before the target changed to \(withoutHiddenCharacters(base)). "
            + "\(they) may not have tested these changes against it."
            + (old.contains { $0.job != nil } ? " \(again) tests the old target again." : "")
    }

    // A tip with a note after it, or the one that's there.
    package static func joined(_ tip: String?, _ note: String?) -> String? {
        let parts = [tip, note].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func laterCopilot(_ count: Int) -> String {
        "Copilot: \(count) more"
    }

    static func older(_ count: Int) -> String {
        "\(Self.count(count, "older comment", "older comments"))"
    }

    static func unusedFixes(_ count: Int) -> String {
        "\(Self.count(count, "unused fix", "unused fixes"))"
    }

    static func checksNote(_ note: ChecksNote) -> RowLabel? {
        note.tip.map { RowLabel(text: ChecksTexts.label, tone: .amber, tip: $0) }
    }

    // The proposals and questions whose conversations were resolved on GitHub.
    package static func unusedProposals(_ count: Int) -> String {
        "\(Self.count(count, "unused proposal", "unused proposals"))"
    }

    package static let unusedProposalsTip = "Their conversations were resolved on GitHub."

    // "1 comment", "2 comments".
    private static func count(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }
}

// The kind of a result of Claude on a For review row: Claude suggests Approve, Claude drafted a
// comment or a request for changes, the user deleted Claude's draft, or others approved the PR.
enum ClaudeResult: Sendable, Equatable {
    case approve, comment, changes, deleted, others

    // The colour of the dot before the repository.
    var dot: RowTone { RowText.text(self).tone }
}

extension ReviewVerdict {
    // The colour of a review of the user: the soft green of an approval, the amber of a comment
    // and the red of a change request.
    package var tone: RowTone {
        switch self {
        case .approve: .green
        case .comment: .amber
        case .requestChanges: .red
        }
    }
}

// What Claude drafted for a mark: a summary or not, and the count of comments on lines.
struct Drafted: Sendable, Equatable {
    var summary: Bool
    var comments: Int
}
