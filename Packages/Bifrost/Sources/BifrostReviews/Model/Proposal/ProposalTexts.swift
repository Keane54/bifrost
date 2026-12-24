// Every text of the Proposals panel (docs/behaviour/reviews.md, "The Proposals panel"), each as
// one constant or function so a reword is one line. None of them names the provider, since other
// providers may come, apart from waiting(_:key:), which says what to update. The row's texts live
// in RowText.
import BifrostFoundation
import BifrostSessions
import Foundation

package enum ProposalTexts {
    // MARK: - The panel

    package static let title = "Proposals"
    package static let footer = "Nothing is pushed or posted until you apply it."
    package static let close = "Close"

    // "<n> comments need you, and there's a proposal for each." when every comment has a proposal
    // that's ready to apply, else "<n> comments need you.", with the singular for one comment.
    package static func intro(comments: Int, allProposals: Bool) -> String {
        if comments == 1 {
            return allProposals
                ? "1 comment needs you, and there's a proposal for it." : "1 comment needs you."
        }
        return allProposals
            ? "\(comments) comments need you, and there's a proposal for each."
            : "\(comments) comments need you."
    }

    // "<n> comments and <m> CI fixes need you." when both kinds wait, each with its singular for
    // one, such as "1 comment and 1 CI fix need you."
    package static func intro(comments: Int, ciFixes: Int) -> String {
        let commentCount = comments == 1 ? "1 comment" : "\(comments) comments"
        let fixCount = ciFixes == 1 ? "1 CI fix" : "\(ciFixes) CI fixes"
        return "\(commentCount) and \(fixCount) need you."
    }

    // The intro of a panel with only a CI fix that nobody needs any more.
    package static let unusedFixIntro =
        "This CI fix wasn't used, so there's nothing you need to do."

    package static func applyAll(_ count: Int) -> String { "Apply all \(count)" }

    // MARK: - Tags

    package static let workflowTag = "Workflow change"
    package static let codeTag = "Code change"
    package static let ticketTag = "Ticket"
    package static let choiceTag = "Your call"
    package static let replyTag = "Reply"
    package static let questionTag = "Question"
    package static let ciTag = "CI"

    // MARK: - The place

    // The place of a comment, then its author: "src/a.swift line 12 · Copilot".
    package static func place(_ place: String, author: String) -> String {
        "\(place) · \(author)"
    }

    // The place of a ticket edit: "PTF-0808, acceptance criteria".
    package static func ticketPlace(key: String, field: TicketField) -> String {
        "\(key), \(fieldName(field))"
    }

    package static func fieldName(_ field: TicketField) -> String {
        switch field {
        case .criteria: "acceptance criteria"
        case .description: "description"
        case .title: "title"
        }
    }

    package static let viewOnGitHub = "View on GitHub"

    // MARK: - The proposal line

    // "Changes ready - 1 file, +5 −2." then a space and the session's line, when there is one.
    // The sign before the removed count is U+2212, as the mockup has it.
    package static func changesReady(_ stat: DiffStat, _ line: String?) -> String {
        let files = stat.files == 1 ? "1 file" : "\(stat.files) files"
        let ready = "Changes ready - \(files), +\(stat.added) \u{2212}\(stat.removed)."
        guard let line else { return ready }
        return ready + " " + line
    }

    // "The suggestion is to <what>.", where <what> is the session's line with one trailing full
    // stop dropped, since the mode file asks for a lower-case verb phrase with its reason.
    package static func suggestion(_ proposal: String) -> String {
        let what = proposal.hasSuffix(".") ? String(proposal.dropLast()) : proposal
        return "The suggestion is to \(what)."
    }

    package static let suggested = "Suggested"

    // MARK: - The after line

    package static let afterChange = "Apply pushes this change and resolves the thread."
    package static let afterReply = "Apply posts this reply and resolves the thread."
    package static let afterChoice =
        "Picking one gets the change made or the reply written, ready for you to check."

    package static func afterTicket(key: String, board: String) -> String {
        "Apply updates \(key) in \(board), then replies and resolves the thread."
    }

    // A ticket card's line while the board's prepare job reads the field's texts.
    package static func readingTicket(key: String, board: String) -> String {
        "Reading \(key) from \(board), this can take a few minutes..."
    }

    // MARK: - Folds

    package static let changeFold = "The change"
    package static let replyFold = "The reply"

    package static func ticketFold(_ field: TicketField) -> String {
        switch field {
        case .criteria: "The new acceptance criteria"
        case .description: "The new description"
        case .title: "The new title"
        }
    }

    package static func commentFold(_ author: String) -> String { "\(author)'s comment" }

    // MARK: - A large diff

    // In place of a large change's diff: "Show the change (7 files, +56 −56)", with the minus
    // sign of changesReady.
    package static func showChange(_ stat: DiffStat) -> String {
        let files = stat.files == 1 ? "1 file" : "\(stat.files) files"
        return "Show the change (\(files), +\(stat.added) \u{2212}\(stat.removed))"
    }

    // On the line of a file that's folded in a shown change.
    package static let showFile = "Show"

    package static let showFullLine = "Show the full line"

    // MARK: - Buttons and boxes

    package static let applyAndResolve = "Apply and resolve"
    // Apply on a held CI fix, which has no thread to resolve.
    package static let applyAndPush = "Apply and push"
    // Apply on a ticket edit that may have been written already.
    package static let replyAndResolve = "Reply and resolve"
    package static let askForChanges = "Revise\u{2026}"
    package static let discard = "Discard"
    // On a question, which leaves nothing to discard.
    package static let handleIt = "I'll handle it"
    package static let somethingElse = "Something else"
    package static let send = "Send"
    package static let cancel = "Cancel"
    package static let redoIt = "Redo"
    // On a CI card whose failure takes no answer, and on a ticket that couldn't be read.
    package static let tryAgain = "Try again"

    package static let askPlaceholder = "What should change?"
    package static let choicePlaceholder = "What would you like instead?"
    package static let answerPlaceholder = "Your answer"

    // MARK: - What a card is doing

    package static let applying = "Applying - pushing changes and resolving..."
    package static let reworking = "Reworking this one with your notes, it shouldn't take long."
    package static let working = "Working on it, shouldn't take long..."
    // An answer to a question that couldn't go. What was typed is still there.
    package static let notSent = "Couldn't send this. Try again."

    package static func pushed(_ commit: CommitID) -> String {
        "Pushed \(commit.short), replied and resolved the thread."
    }

    package static func updated(_ key: String) -> String {
        "Updated \(key), replied and resolved the thread."
    }

    package static let replied = "Replied and resolved the thread."

    // An Apply whose conversation was resolved on GitHub once its change or ticket edit was there,
    // so it needed no reply.
    package static func pushedUnanswered(_ commit: CommitID) -> String {
        "Pushed \(commit.short). " + alreadyResolved
    }

    package static func updatedUnanswered(_ key: String) -> String {
        "Updated \(key). " + alreadyResolved
    }

    // A held reply that didn't go has only this.
    package static let alreadyResolved =
        "The conversation was already resolved or deleted, so there's no reply."

    // An Apply whose reply went and whose conversation stays open, since somebody wrote there too
    // or opened it again.
    package static func pushedOpen(_ commit: CommitID) -> String {
        "Pushed \(commit.short) and replied. " + stillOpen
    }
    package static func updatedOpen(_ key: String) -> String {
        "Updated \(key) and replied. " + stillOpen
    }
    package static let repliedOpen = "Replied. " + stillOpen

    private static let stillOpen =
        "The conversation is still open, as someone commented or opened it again."

    // Somebody wrote in the conversation after the card was, and the start of what they said.
    package static func newComment(_ comment: PRComment, isEdit: Bool) -> String {
        let text = comment.body.split(separator: "\n").first { !$0.allSatisfy(\.isWhitespace) }
        let said = (text.map(String.init) ?? "").trimmed().cut(utf16: 160)
        let did = isEdit ? "changed their comment" : "commented"
        return "\(comment.author.login) has \(did) here since this was written: “\(said)” "
            + "Check it still fits, then try again."
    }

    // MARK: - A fix that didn't go by itself

    // The lines of a round's fix that waits on a card: somebody pushed to one of its files, or
    // finished its conversations, before it went, or it changes a workflow.
    package static let pushedMeanwhile =
        "Someone pushed to this branch while the agent worked, so check this before it goes."
    package static let finishedMeanwhile =
        "This conversation was finished before the fix was pushed, so Bifrost kept the fix here."
    package static let uncheckedMeanwhile =
        "Bifrost couldn't check whether this conversation is still open, so the fix wasn't pushed."

    package static let workflowFix =
        "This changes a GitHub workflow or action, so it only goes when you apply it."

    // The same for a fix whose push didn't go, with what to do first when something has to change.
    package static func notPushed(_ why: PushRefusal) -> String {
        switch why {
        case .target, .fork: "Bifrost won't push to this branch, so the fix is waiting here."
        case .rewritten:
            "Someone rewrote this branch while the agent worked, so the fix wasn't pushed."
        // Pusher gives this without a merge too, when somebody changed one of the fix's files.
        case .conflict: pushedMeanwhile
        case .moved: "The branch changed before Bifrost could push, so the fix is waiting here."
        case .deleted(madeAgain: false):
            "The branch isn't on GitHub any more, so the fix wasn't pushed."
        case .deleted(madeAgain: true):
            "The branch was deleted on GitHub while Bifrost pushed, so the push made it again. "
                + "Delete it on GitHub if you don't need it."
        case .tooLarge:
            "This is over 4 MB, which is too large for a commit that GitHub signs. Turn off Sign "
                + "commits through GitHub, then apply it."
        case .fileMode:
            "This changes a link or an executable file, which GitHub can't keep in a commit it "
                + "signs. Turn off Sign commits through GitHub, then apply it."
        case .refused:
            "GitHub refused this fix, for example because the branch is protected. The Event log "
                + "has its reason."
        case .workflowScope: noWorkflowScope
        case .git, .unknown: notOnBranch
        }
    }

    // The line of a change whose Apply a quit cut off in its push, once it isn't on the branch. It
    // comes before the session's line, so a long one never hides it.
    package static func notOnBranch(_ line: String?) -> String {
        guard let line, !line.isEmpty else { return notOnBranch }
        return line.hasPrefix(notOnBranch)
            ? line : (notOnBranch + " " + line).cut(utf16: Question.maxLine)
    }

    package static let notOnBranch = sentence(.notOnBranch) + "."

    // MARK: - A conversation finished on GitHub

    // The section of the quiet cards, and its buttons.
    package static func resolvedSection(_ count: Int) -> String { "Resolved on GitHub (\(count))" }
    package static let bringBack = "Bring back"
    package static let clear = "Clear"

    package static func askedBefore(_ answer: String) -> String {
        "You asked for a change before this was resolved. You said: \(answer)"
    }

    package static let ticketNotEdited = "This ticket edit hasn't been made."
    package static let broughtBack = "This conversation is resolved. Apply still sends this."
    package static let reopened =
        "This conversation was resolved, then reopened. Check this still fits."

    // The card of a conversation the user has answered on GitHub since the round, and the first
    // Apply on it, which sends nothing. The next one goes.
    package static let youReplied =
        "You've replied here since this was written. Check it's still needed."
    package static let youEdited =
        "You've changed your comment here since this was written. Check it's still needed."

    // MARK: - Why a card can't apply

    package static let outOfDate =
        "Someone pushed to the PR and this change doesn't apply cleanly any more."

    package static func ticketOutOfDate(_ key: String) -> String {
        "Someone changed \(key) since this was written."
    }

    package static let noWorkflowScope =
        "Bifrost can't push workflow files without the workflow scope on your GitHub login - run "
        + "gh auth refresh -h github.com -s workflow, then apply it."

    // For a patch past git's output limit, which has no text to show.
    package static let tooLargeToRead =
        "This change is too large for Bifrost to read, so it can't be applied from here."

    // For a patch git couldn't hand over just now, which the panel reads again.
    package static let couldntReadPatch =
        "Bifrost couldn't read this change just now, so it's trying again."

    // An Apply that git couldn't get at the held change for. The card stays as it is.
    package static let couldntReadChange =
        "Bifrost couldn't read this change from its copy of the repository just now, so nothing "
        + "was pushed. Try again in a moment."

    // Another message for a fix's commit that git couldn't make or Bifrost couldn't save.
    package static let couldntSaveMessage =
        "Bifrost couldn't save this message. Try again in a moment."
    package static let messageTooLong =
        "This message is too long. Keep it under 4,000 characters."

    // For a patch with a byte that isn't UTF-8, or a real U+FFFD, which HeldPatch.files refuses.
    package static let cantDisplay =
        "Bifrost can't show you one of the files in this fix, so 'Apply' is disabled. Revise "
        + "it, or handle the comment yourself."

    package static let turnOnTicketEdits =
        "Turn on ticket edits in Settings to apply this from here."

    package static func couldntRead(key: String, board: String) -> String {
        "Bifrost couldn't read \(key) from \(board), check the Event log for details."
    }

    package static func tooLong(_ key: String) -> String {
        "That text in \(key) is too long for Bifrost to edit, so you'll need to handle this one "
            + "yourself."
    }

    // A ticket card's line while the board can't read any ticket. Each poll tries again.
    package static func waiting(_ wait: TicketWait, key: String) -> String {
        switch wait {
        case .oldVersion:
            "Update Claude Code to \(ClaudeVersionCheck.mentionsMinimum) or later. Bifrost then "
                + "reads \(key) by itself."
        case .unknownVersion:
            "Bifrost couldn't check your Claude Code version. It'll try again by itself."
        }
    }

    package static func couldntUpdate(_ key: String) -> String {
        "Bifrost couldn't update \(key), check the Event log for details."
    }

    // After a write that Bifrost couldn't confirm. It stays on the card until the user sends the
    // reply or handles it.
    package static func doubtful(_ key: String) -> String {
        "\(key) may have been edited, but Bifrost couldn't confirm the text. Check the ticket, "
            + "correct it if you need to, then choose \(replyAndResolve)."
    }

    // MARK: - Why an Apply didn't go

    // The card's line when an Apply didn't go, so the click never ends with nothing to show.
    package static func notNow(_ reason: NotNowReason) -> String {
        switch reason {
        case .roundRuns: "Bifrost is working on this PR, try again when it's done."
        case .otherRuns: "Something else is running on this PR, try again when it's finished."
        case .unsentWrites:
            "This PR has earlier changes that weren't sent, use Try again or Don't send the "
                + "rest first."
        case .notReady: "Reviews hasn't checked GitHub yet, try again in a moment."
        case .changed: "This proposal has changed, so it can't be applied."
        case .inSubmission:
            "This fix is in a submission that isn't finished. Open the pull request in Bifrost to "
                + "finish it."
        }
    }

    // The Event log line when an Apply didn't go, such as "Reviews: couldn't apply a proposal on
    // Owner/Repo#7: a round is running."
    package static func notNowEvent(_ pr: PRKey, _ reason: NotNowReason) -> String {
        let why =
            switch reason {
            case .roundRuns: "Bifrost is working on it"
            case .otherRuns: "something else is running"
            case .unsentWrites: "it has earlier changes that weren't sent"
            case .notReady: "Reviews hasn't checked GitHub yet"
            case .changed: "the proposal is gone"
            case .inSubmission: "it's in a submission that isn't finished"
            }
        return "Reviews: couldn't apply a proposal on \(pr.text): \(why)."
    }

    // A fix of a submission isn't the one its sheet showed any more.
    package static let fixesChanged =
        "A fix has changed since you opened this. Review it before you submit."

    // MARK: - Asks with no proposal

    package static let offLimits =
        "This comment is off-limits for an auto-fix, you'll need to take over."
    package static let unrelatedTicket =
        "This would change a ticket unrelated to this PR, you'll need to handle this."

    // MARK: - The CI card

    // The place of the question about failed CI: the first 7 characters of the head.
    package static func ciPlace(_ head: CommitID) -> String {
        "Failed checks on \(head.short)"
    }

    // The failed jobs, at most five, then the count of the rest. nil with no names.
    package static func ciFailed(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(5).joined(separator: ", ")
        let more = names.count - 5
        return "Failed: " + shown + (more > 0 ? " and \(more) more" : "")
    }

    // MARK: - A held CI fix

    // The line of a CI fix that waits for the user rather than going out at once, after
    // "Changes ready - ...": why Bifrost held it (CIFixRule), and what CI does now when that's a
    // reason too. A path shows as ciPath does.
    package static func ciHeld(_ why: CIHoldReason, and ci: CIHoldReason? = nil) -> String {
        "Pending review - " + ciWhy(why) + (ci.map { ", and " + ciWhy($0) } ?? "")
    }

    // The line of a held fix with the reason at its end, in place of what it said of the same thing
    // before (what CI does, or the push). The rest is cut first when it's too long, so the reason
    // always shows.
    package static func ciHeld(_ line: String?, now why: CIHoldReason) -> String {
        let start = "Pending review - "
        let replacing = replacingUnused(nil)
        var line = line ?? ""
        let replaces = line.hasSuffix(replacing)
        if replaces {
            line = String(line.dropLast(replacing.count))
            if line.hasSuffix(". ") { line.removeLast(2) }
        }
        for old in CIHoldReason.push.contains(why) ? CIHoldReason.push : CIHoldReason.unclear {
            if line == start + ciWhy(old) { line = "" }
            line = line.replacing(start + ciWhy(old) + ", and ", with: start)
            line = line.replacing(", and " + ciWhy(old), with: "")
        }
        let end =
            (line.isEmpty ? start : ", and ") + ciWhy(why) + (replaces ? ". " + replacing : "")
        return line.cut(utf16: Question.maxLine - end.utf16.count) + end
    }

    // True when the line says that already. An Apply only has the IDs of the failed jobs, so each
    // way of not knowing what CI does counts for the others. Not knowing whether the fix reached
    // GitHub is about the push, so it never does.
    package static func ciSays(_ line: String?, _ why: CIHoldReason) -> Bool {
        guard let line else { return false }
        let same = why == .running ? [why] : CIHoldReason.unclear.filter { $0 != .running }
        return same.contains { line.contains(ciWhy($0)) }
    }

    // Why the first Apply on CI that Bifrost can't go by sent nothing, on the card or the row. The
    // next one goes.
    package static func ciUnclear(_ why: CIHoldReason) -> String {
        sentence(why) + ". Apply again to push it anyway."
    }

    // Why the notes of Ask for changes didn't go, on the card. They stay in its box.
    package static func ciNotesWait(_ why: CIHoldReason) -> String {
        sentence(why) + ", so your notes weren't sent. Send them again "
            + (why == .running ? "when it's finished." : "in a moment.")
    }

    private static func sentence(_ why: CIHoldReason) -> String {
        let text = ciWhy(why)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    // The Event log line of an Apply that a quit or Watch GitHub off cut off and that didn't go on
    // by itself.
    package static func ciApplyHeld(_ pr: PRKey, _ whys: [CIHoldReason]) -> String {
        "Reviews: Bifrost didn't go on with the CI fix you applied on \(pr.text) because "
            + whys.map(ciWhy).joined(separator: ", and ") + ". The fix is pending your review."
    }

    // The card of a reply or a fix that the outgoing check held.
    static let checkedReply = "A reply to this comment is ready."
    static let checkedFix = "A fix for this comment is ready."
    static func checkFirst(_ hit: OutgoingCheck.Hit) -> String {
        "Check this before it's posted, as it may contain \(hit.words)."
    }

    // Why Apply all leaves a card out. The card's line says already what it may hold when that's
    // the reason it waits.
    static func leftOut(_ hit: OutgoingCheck.Hit, line: String?) -> String {
        let said = line?.contains("may contain \(hit.words)") == true
        return (said ? "" : checkFirst(hit) + " ") + "Apply all leaves it out."
    }

    // What the agent reported of the checks it ran on a change. It's the agent's own
    // word and not CI's, and nothing decides by it. nil when there's no report.
    package static let agentChecks = "Agent checks"
    static func agentChecks(_ checks: ChecksState?) -> RowLabel {
        guard let checks else {
            return RowLabel(
                text: "Unknown", tone: .dim, tip: "Bifrost has no report of these checks.")
        }
        let (text, tone): (String, RowTone) =
            switch checks {
            case .passed: ("Passed", .green)
            case .failed: ("Failed", .red)
            case .blocked: ("Incomplete", .amber)
            case .none: ("Not run", .amber)
            }
        return RowLabel(text: text, tone: tone, tip: "Reported by the agent.")
    }

    private static func ciWhy(_ why: CIHoldReason) -> String {
        switch why {
        case .notTestsOnly(let first, let others):
            let more =
                switch others {
                case 0: ""
                case 1: " and 1 more file"
                default: " and \(others) more files"
                }
            return "changes \(ciPath(first))\(more)"
        case .mayHold(let hit): return "may contain \(hit.words)"
        case .changesBehaviour: return "marked as a behaviour change"
        case .unchecked: return "Bifrost couldn't read the whole change"
        case .weakensTests(let path): return "removes or skips tests in \(ciPath(path))"
        case .ranAgain: return "the checks ran again while this was being made"
        case .otherFailure: return "a different check is failing now"
        // ciSays looks for these words in lines that are already saved, so they stay as they are.
        case .running: return "CI is running again"
        case .cantTell: return "Bifrost couldn't tell whether this is still needed"
        case .maybePushed: return "Bifrost couldn't tell whether this reached GitHub"
        case .notOnBranch:
            return "this isn't on the branch now, and Bifrost can't tell whether it was removed or "
                + "never got there"
        }
    }

    // What the line of a CI fix says when it took the place of one that nobody needed, as a PR
    // holds one CI fix at most.
    package static func replacingUnused(_ line: String?) -> String {
        (line.map { $0 + ". " } ?? "") + "It replaces an earlier fix that wasn't used."
    }

    // What Apply does on a held CI fix, which has no thread to reply to or resolve.
    package static let afterCIFix = "Apply pushes this fix."

    // A held CI fix once a poll shows the head moved or its checks all passed. It only offers
    // I'll handle it then.
    package static let ciOutOfDate =
        "The checks have changed since this fix was made, so it might be outdated."

    // A held CI fix whose commit is gone from the clone, on its card and in the Event log.
    package static func ciFixLost(_ lost: LostFix) -> String { "This fix " + why(lost) }

    package static func ciFixLostEvent(_ pr: PRKey, _ lost: LostFix) -> String {
        "Reviews: the CI fix for \(pr.text) " + why(lost)
    }

    // The people the user confirmed for another review, when none of them can be asked by then.
    package static func nobodyToAskEvent(_ pr: PRKey) -> String {
        "Reviews: Nobody you confirmed for another review of \(pr.text) can be asked any more, so "
            + "no request was sent."
    }

    private static func why(_ lost: LostFix) -> String {
        switch lost {
        case .madeAgain:
            "isn't in Bifrost's copy of the repository any more, so it'll make another one if the "
                + "checks still fail."
        case .leftToUser:
            "isn't in Bifrost's copy of the repository any more. It may have been taken off the "
                + "branch on purpose, so Bifrost won't make another one by itself."
        }
    }

    // The CI question about that failure.
    package static let ciFixMayHaveGone =
        "Bifrost made a fix for this, but it isn't in its copy of the repository any more. It may "
        + "have been taken off the branch on purpose, so Bifrost won't make another one by itself. "
        + "Say what to try next to start one, or fix it yourself."

    // The CI question when the PR is back on a commit that Bifrost made another one for.
    package static let ciFixTakenOff =
        "Bifrost already made a commit to go on top of this one, but it isn't on the branch now. "
        + "It may have been taken off on purpose, so Bifrost won't make another one by itself. Say "
        + "what to try next to start one, or fix it yourself."

    // The CI question about a finished fix, once Bifrost has stopped trying to read it.
    package static let ciFixUnreadable =
        "There's a finished fix for this, but git can't read it, so Bifrost has stopped trying. "
        + "Say what to try next to start another one, or fix it yourself."

    // A held CI fix whose Apply went.
    package static func pushedFix(_ commit: CommitID) -> String {
        "Pushed \(commit.short)."
    }

    // A path on one line of a card: with no control or text-direction character, and with only
    // its last ciPathLength characters after an ellipsis when it's longer.
    package static let ciPathLength = 100

    package static func ciPath(_ path: String) -> String {
        let clean = String(
            String.UnicodeScalarView(path.unicodeScalars.filter { !$0.isControlOrDirection }))
        guard clean.count > ciPathLength else { return clean }
        return "\u{2026}" + clean.suffix(ciPathLength)
    }

    // MARK: - A held change Bifrost couldn't keep

    // The row's reason when a round couldn't hold one of its changes, then why (the rule a path
    // broke, or eventLogDetails for a git failure), which brings its own full stop.
    package static func heldNotKept(_ reason: String) -> String {
        "Bifrost was unable to save a fix for one of the comments, so you'll need to handle that "
            + "comment yourself or try again: \(reason)"
    }

    package static let eventLogDetails = "The Event log has the details."

    // The Event log line when Bifrost couldn't put the files of a round's changes back after it
    // held them, with the first few paths.
    package static func putBackFailedEvent(_ pr: PRKey, _ paths: [String]) -> String {
        "Reviews: Bifrost couldn't undo a proposed fix in its copy of \(pr.text), so these files "
            + "are still changed there: \(paths.prefix(3).joined(separator: ", "))."
    }
}
