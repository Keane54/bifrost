// Why a review round or a request round ended with no result (docs/behaviour/reviews.md, "Review
// rounds" and "Request rounds"). The row shows the message with what to do next (next), and no
// notification goes out. A message names no path and holds no text of the result file or of git:
// the Event log keeps the details (RoundRecords.swift). A message that comes after a write that
// GitHub may have saved does not say that nothing was posted, and does not ask for Try again,
// because Bifrost never sends such a write again by itself. message is the text of a review round;
// message(for:) gives the text of each kind of round.
import BifrostFoundation

package enum RoundFailure: Error, Sendable, Equatable {
    // The full diff or the diff since the baseline is over ReviewInput.maxDiffBytes.
    case tooLarge
    // The head of the PR moved between the read of GitHub and the fetch.
    case prChanged
    case prClosed
    // The session ended with no result file.
    case noResult
    // The user stopped the session of the round.
    case stopped
    // The session of the round went before the round ended (its row is gone, not stopped).
    case sessionEnded
    // The session finished with no result, and Claude Code says that it waits for something that
    // only the user can give, such as a sign-in.
    case sessionNeedsYou
    // The session finished with no result, and Claude Code says that it ran into an error.
    case sessionFailed
    // Request rounds: the user stopped the round while it sent the rest of the writes of an
    // earlier round. Those writes went, and Claude did not start.
    case stoppedAfterEarlierWrites
    // The session worked past the time limit of the round.
    case timeout
    // A review round of an older Bifrost that was posting when it closed: GitHub may have its
    // draft. A review round of this one posts nothing.
    case closedWhilePosting
    // The session showed a prompt and its result was missing or bad.
    case blocked
    // A read of the PR on GitHub failed. Nothing was posted.
    case readFailed(GitHubError)
    // The files of the input folder could not be written.
    case inputFailed(StepReason)
    // A step of git or of the folders failed before the session.
    case prepareFailed(StepReason)
    // claude did not start the session.
    case startFailed(StepReason)
    // The path of Bifrost's copy has a pattern character, so Claude Code would leave the home
    // folder open to the commands of the round (SessionPaths.canCloseHome).
    case homeStaysOpen
    // Claude Code does not trust the clone of the repository: the round waits for the trust step.
    case notTrusted
    // Bifrost could not save the state before a write to GitHub, so it wrote nothing.
    case notSaved
    // Bifrost leaves the saved file of the PR alone, so it can't keep the result of a review.
    case shut(SavedReview.Shut)
    // CI started to fail while the review waited in the queue.
    case ciFailing
    // The result file broke a rule. The refusal names the field or the limit.
    case badResult(ResultRefusal)
    // Request rounds: GitHub has more items of the PR than Bifrost reads, so a sent reply or a
    // deleted thread can hide in the rest.
    case tooManyComments
    // Request rounds: the PR is not a PR of the user.
    case notYours
    // Request rounds: the PR comes from a fork, where Bifrost can't push.
    case fork
    // A step after the session failed (git or the files), or the round stopped in a step that
    // can follow writes. GitHub can hold a part of the writes.
    case endFailed
    // Own requests: a listed file breaks a rule of a fix commit. Nothing was posted. A round's own
    // fix has fixNotCommitted.
    case commitRefused(CommitFileRefusal)
    // Own requests, and a fix commit that git could not move back or keep. Nothing was posted.
    case commitFailed
    // Request rounds: the fix did not go to GitHub, or Bifrost can't tell.
    case pushFailed(PushRefusal)
    // Request rounds: a read or a write of GitHub stopped the writes after done of total
    // updates. The outbox keeps the rest for Try again, which first looks for a write that
    // GitHub may have made.
    case writesStopped(done: Int, total: Int, GitHubError)
    // Request rounds: GitHub refused a read or a write after done of total updates, and it would
    // refuse it again in each run (OutboxRules.lasts). The outbox went: its done items are
    // handled, and the others wait in held.
    case writesRefused(done: Int, total: Int, GitHubError)
    // Request rounds: the user has a draft review on the PR, and the replies would go into it.
    case ownPending
    // Request rounds: a reply went into a draft review of the user.
    case replyPending
    // Apply: every conversation it was for is resolved on GitHub, or every comment is gone from
    // there, so nothing was sent.
    case alreadyResolved
    case commentGone
    // GitHub doesn't say whether the conversation is resolved, or what's new in it, so the write
    // that goes into it waits.
    case notChecked
    // Apply: somebody wrote in the conversation after the answer to it was written. isYours: the
    // user did, on GitHub or in another session. isEdit: they changed a comment that was there.
    case newComment(PRComment, isYours: Bool, isEdit: Bool)
    // Rounds on a PR of the user: the session of the PR was not ready for PRSessions.busyWait.
    // It worked, it showed a box that a person can answer, or a list still showed it as active.
    // The round did not start, and Bifrost did not stop the session.
    case sessionBusy
    // Request rounds: an own request file of the user waits in the input folder of the PR. The
    // round does not start: the own request goes first, then the round starts again.
    case ownRequestWaits
    // Request rounds: the worktree has changes that no round made, for example a change that the
    // user asked for in the session with no own request file. The changes stay, and the round
    // does not start. The row shows Requires attention (waitsForYou).
    case changesNotOnGitHub
    // Request rounds: a listed file of the fix has an edit that no round made (a request that
    // the user typed in the turn, or an edit before the commit). Bifrost made no fix commit, so
    // no edit of the user goes into it. The other writes went. The row shows Requires attention.
    case fixHadEdits
    // Request rounds: Bifrost made no commit of the fix, for the rule that a file broke or for a
    // failure of git (nil). Its files stay in the worktree, and the other writes went. The row
    // shows Requires attention.
    case fixNotCommitted(CommitFileRefusal?)
    // Own requests: a listed file changed while Bifrost made the commit. The commit went back to
    // changes, and the next turn end sends it again.
    case ownFilesChanged
    // Own requests: the commit is made, and its push waits until the user has looked at it. The hit
    // is what the outgoing check found, or nil when Bifrost can't tell who asked for the change.
    case ownWaits(OutgoingCheck.Hit?)

    // A read, the clone or a fetch before the session was cut off, so the round can start again
    // later with nobody doing anything.
    var passes: Bool {
        switch self {
        case .readFailed(let error): error.passes
        case .prepareFailed(let why): why.passes
        default: false
        }
    }

    // GitHub gave a base branch that git can't use.
    static let badBase = RoundFailure.prepareFailed(
        StepReason("GitHub gave a base branch that isn't a branch name."))
    // The app has its own skills for the sessions, so this takes a damaged copy of the app.
    static let skillsMissing = RoundFailure.inputFailed(
        StepReason("Bifrost couldn't read its own instructions for the session."))

    // True when the row shows the failure as Requires attention (PRState.waitsForYou), not as an
    // error: only the user can clear it.
    package var waitsForYou: Bool {
        switch self {
        case .changesNotOnGitHub, .fixHadEdits, .fixNotCommitted: true
        default: false
        }
    }

    // The text of the failure for a round of the kind. The request rounds have their own texts
    // for the failures that both kinds share.
    // True for the ends of an Apply that sent nothing and left its proposal on the card.
    package var isBackOnCard: Bool {
        switch self {
        case .pushFailed, .alreadyResolved, .commentGone, .notChecked, .newComment: true
        default: false
        }
    }

    // What a person can do about it (docs/behaviour/reviews.md, "What to do after a failure").
    package func next(for kind: PRSessionKind) -> NextStep {
        switch self {
        case .prChanged, .noResult, .stopped, .sessionEnded, .sessionFailed,
            .stoppedAfterEarlierWrites, .timeout, .notSaved, .badResult, .endFailed, .commitFailed,
            .pushFailed(.unknown), .ownWaits:
            // After a push that Bifrost can't tell about, the next try looks on the branch first.
            .again
        case .sessionBusy, .ownRequestWaits, .ownFilesChanged, .notChecked: .later
        case .sessionNeedsYou, .notTrusted, .shut, .ciFailing, .writesRefused, .ownPending,
            .replyPending:
            .afterChange
        // The rest of a round's writes look on GitHub first, and a review would start over.
        case .closedWhilePosting: kind == .review ? .onGitHub : .again
        case .tooLarge, .prClosed, .tooManyComments, .alreadyResolved,
            .commentGone, .newComment:
            .onGitHub
        case .homeStaysOpen, .notYours, .fork, .commitRefused, .changesNotOnGitHub, .fixHadEdits,
            .fixNotCommitted:
            .byHand
        // A review only reads, so what it asked for may not come up again. A round that changes
        // files asks for the same protected file each time.
        case .blocked: kind == .review ? .again : .byHand
        case .prepareFailed(let why), .inputFailed(let why), .startFailed(let why): why.next
        case .readFailed(let error), .writesStopped(_, _, let error): error.next
        case .pushFailed(let refusal): refusal.next
        }
    }

    // Why the findings couldn't be updated, for the box that offers it, where the
    // Event log has no words for that.
    var whyNotUpdated: String? {
        switch self {
        case .noResult: "Huginn didn't write a new result."
        case .sessionNeedsYou: "The session needs something from you."
        case .sessionEnded: "The session has ended."
        case .sessionFailed: "The session ran into an error."
        case .timeout: "Huginn took more than 30 minutes."
        case .startFailed(let why): why.words ?? "The session didn't take the message."
        case .inputFailed(let why): why.words ?? "Bifrost couldn't write the input."
        default: nil
        }
    }

    package func message(for kind: PRSessionKind) -> String {
        let next = next(for: kind).ending(for: kind)
        // A conflict round keeps its failures in its mark (ConflictFailure), and a CI round in its
        // CI question (CIStop). Only the safety net gives them a reason of the row (Requires
        // attention).
        if kind == .conflict, self == .changesNotOnGitHub {
            return "Bifrost's copy of this pull request has changes that aren't on GitHub yet, so "
                + "Bifrost didn't push a merge of the base branch. Ask Huginn in its session to "
                + "commit or undo them, then choose Resolve conflicts."
        }
        if kind == .ci, self == .changesNotOnGitHub {
            return "Bifrost's copy of this pull request has changes that aren't on GitHub yet, so "
                + "Huginn didn't start on the failed checks. Ask Huginn in its session to "
                + "commit or undo them."
        }
        guard kind == .request else { return message }
        switch self {
        case .stopped:
            return "You stopped Huginn, so Bifrost posted nothing. Choose Try again to start "
                + "over."
        case .sessionEnded:
            return "Huginn's session ended before it finished, so Bifrost posted "
                + "nothing. Choose Try again to start over."
        case .timeout:
            return "Huginn took more than 30 minutes, so Bifrost stopped it and posted nothing."
                + " Choose Try again to start over."
        case .noResult:
            return "Huginn finished without a result, so Bifrost posted nothing. Its session "
                + "may say why." + next
        case .badResult(let refusal):
            return "Huginn wrote a result Bifrost couldn't use (\(refusal.message)), so Bifrost "
                + "posted nothing." + next
        case .blocked:
            return "Huginn stopped to ask for approval, for example to change a settings, git "
                + "or tool file, which it can't do here. Bifrost stopped it and posted "
                + "nothing. Make that change yourself."
        case .prepareFailed(let why), .inputFailed(let why):
            return "Bifrost couldn't get this pull request ready for Huginn, so it posted "
                + "nothing.\(Self.said(why))" + next
        case .startFailed(let why):
            return "Bifrost couldn't start Huginn's session, so it posted nothing."
                + Self.said(why) + next
        case .closedWhilePosting, .endFailed:
            return "Bifrost couldn't finish this. Check the pull request on GitHub, then "
                + "choose Try again."
        case .prClosed: return "This pull request was closed, so Bifrost stopped posting."
        default: return text(next)
        }
    }

    package var message: String { text(next(for: .review).ending(for: .review)) }

    // next: the last sentence, for the failures whose text doesn't say what to do.
    private func text(_ next: String) -> String {
        switch self {
        case .tooLarge:
            "This pull request is too big for a review session. Review it on GitHub."
        case .prChanged:
            "The pull request changed while Bifrost got it ready." + next
        case .prClosed:
            "This pull request is closed, so Bifrost didn't review it."
        case .noResult:
            "The review session ended without a result, so nothing was posted. The session may "
                + "say why." + next
        case .sessionNeedsYou:
            "The session needs something from you, such as a sign-in, so nothing was posted. Open "
                + "it to see what." + next
        case .sessionFailed:
            "The session ran into an error, so nothing was posted. Open it to see what happened."
                + next
        case .stopped:
            "You stopped the review. Nothing was posted."
        case .sessionEnded:
            "Huginn's session ended before the review finished. Nothing was posted." + next
        case .stoppedAfterEarlierWrites:
            "You stopped this after Bifrost sent the rest of the earlier updates, so Huginn "
                + "didn't start. Choose Try again to start over."
        case .timeout:
            "The review took more than 30 minutes, so Bifrost stopped it. Nothing was posted."
        case .closedWhilePosting:
            "Bifrost closed while it saved the pending review. Check the pull request on GitHub."
        case .blocked:
            "The review session stopped to ask for something, so Bifrost stopped it. Nothing "
                + "was posted."
        case .readFailed(let error):
            "Bifrost couldn't load this pull request from GitHub, so nothing was posted. "
                + Self.sentence(error.message) + next
        case .inputFailed(let why):
            "Bifrost couldn't write the files for the review session.\(Self.said(why))"
                + next
        case .prepareFailed(let why):
            "Bifrost couldn't get this pull request ready for a review.\(Self.said(why)) Nothing "
                + "was posted." + next
        case .startFailed(let why):
            "Bifrost couldn't start the review session.\(Self.said(why)) Nothing was posted."
                + next
        case .homeStaysOpen:
            "Bifrost couldn't close your home folder to Huginn, as the path of its copy has a "
                + "character such as * or [ in it. Huginn didn't start."
        case .notTrusted:
            "Claude Code doesn't trust Bifrost's copy of this repository yet. Click Trust at "
                + "the top of the panel."
        case .notSaved:
            "Bifrost couldn't save its state, so it posted nothing." + next
        case .shut(.later):
            "A newer Bifrost saved something for this pull request that this version can't read, "
                + "so it can't keep a new review. Update Bifrost, or review on GitHub."
        case .shut(.unreadable):
            "Bifrost can't read what it saved for this pull request, so it can't keep a new "
                + "review. Reopen Bifrost to try again, or review on GitHub."
        case .ciFailing:
            "The checks started failing, so Bifrost didn't review this pull request."
        case .badResult(let refusal):
            "The review session wrote a result Bifrost couldn't use (\(refusal.message)). "
                + "Nothing was posted." + next
        case .tooManyComments:
            "This pull request has too many comments for Bifrost to check, so nothing was "
                + "posted. Reply to them on GitHub."
        case .notYours: "This pull request isn't yours, so Bifrost stopped."
        case .fork: RowText.forkReason
        case .endFailed: "Bifrost couldn't finish the review. Check the pull request on GitHub."
        case .commitRefused(let refusal):
            "Bifrost didn't commit Huginn's fix. \(refusal.message) Nothing was posted."
        case .commitFailed:
            "Bifrost couldn't commit Huginn's fix, so it posted nothing. The Event log has the "
                + "details."
        case .pushFailed(let refusal): refusal.message
        case .writesStopped(let done, let total, let error):
            "GitHub stopped after \(done) of \(total) updates. \(error.message) "
                + Self.sendsRest(error.next)
        case .writesRefused(let done, let total, let error):
            "GitHub stopped after \(done) of \(total) updates. \(Self.sentence(error.message)) "
                + "Bifrost dropped the rest. Once that's sorted, choose Address comments to start "
                + "over."
        case .ownPending:
            "You have a pending review on this pull request, and Bifrost's replies would go into "
                + "it. Submit or delete it on GitHub, then choose Try again."
        case .replyPending:
            "A reply went into your pending review on GitHub. Submit or delete it, then "
                + "choose Try again."
        case .alreadyResolved:
            "This conversation is already resolved, so nothing was sent."
        case .commentGone:
            "This comment isn't on GitHub any more, so nothing was sent."
        case .notChecked:
            "Bifrost couldn't check whether this conversation is still open, so this is on hold. "
                + "Refresh, then try again."
        case .newComment(_, isYours: true, let isEdit):
            isEdit ? ProposalTexts.youEdited : ProposalTexts.youReplied
        case .newComment(let comment, _, let isEdit):
            ProposalTexts.newComment(comment, isEdit: isEdit)
        case .sessionBusy:
            "A session is still working in Bifrost's copy of this pull request, so Huginn "
                + "didn't start. Choose Try again when it's finished."
        case .ownRequestWaits:
            "Bifrost is sending the change you asked Huginn for first, then Huginn starts."
        case .changesNotOnGitHub:
            "Bifrost's copy of this pull request has changes that aren't on GitHub yet, so "
                + "Huginn didn't start on the new comments. Ask Huginn in its session to "
                + "commit or undo them, then choose Address comments."
        case .fixHadEdits:
            "A file of Huginn's fix changed in Bifrost's copy while it worked, so Bifrost "
                + "didn't commit the fix. Replies that need no fix went. Ask Huginn in its "
                + "session to commit or undo the changes, then choose Address comments."
        case .fixNotCommitted(let refusal):
            "Bifrost couldn't commit Huginn's fix, but its files are still in Bifrost's copy. "
                + "\(refusal?.message ?? ProposalTexts.eventLogDetails) Replies that need no fix "
                + "went. Ask Huginn in its session to finish it, or discard the changes."
        case .ownFilesChanged:
            "A file of your change changed while Bifrost made the commit, so Bifrost will send "
                + "it again at the end of the next turn."
        case .ownWaits(let hit): OwnRequestStop.waits(hit)
        }
    }

    // How the rest of the writes go. Try again stays with those that wait, as it looks for each
    // one on GitHub before it sends it.
    private static func sendsRest(_ next: NextStep) -> String {
        switch next {
        case .later: "Choose Try again in a while to send the rest."
        case .afterChange: "Then choose Try again to send the rest."
        case .again, .onGitHub, .byHand: "Choose Try again to send the rest."
        }
    }

    // The reason in words, as one more sentence.
    static func said(_ why: StepReason) -> String { why.words.map { " " + $0 } ?? "" }

    // The refusal of GitHub as a sentence, with a general text for an empty line.
    private static func sentence(_ line: String) -> String {
        let text = line.trimmed()
        if text.isEmpty { return "GitHub gave no reason." }
        return text.hasSuffix(".") ? text : text + "."
    }
}
