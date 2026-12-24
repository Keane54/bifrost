// The CI fix that Bifrost holds for the user rather than pushing it (docs/behaviour/reviews.md,
// "CI"). It's one more question of the PR, under its own item, with the held change as its ask,
// so the Proposals panel shows it as a held-change card and Apply pushes it the way it pushes a
// comment's change. A PR has one at most, and a newer held fix takes its place.
import Foundation

package enum CIHold {
    // The item of the held CI fix in the questions of a PR.
    package static let item = NodeID.heldCIFix

    // The held fix of the PR, with its question, while it waits for the user.
    package static func waiting(in prState: PRState?) -> (question: Question, change: HeldChange)? {
        guard let question = prState?.questions[item], question.answer == nil,
            case .change(let change) = question.ask
        else { return nil }
        return (question, change)
    }

    // The question of a fix held on the round's head: the session's reason as the summary, why
    // Bifrost held it as the card's line (and, with ci, what the checks do now), and the failed
    // checks of the head as its place. Each text is cut to its limit, so the question always reads
    // back.
    package static func question(
        _ change: HeldChange, why: CIHoldReason, and ci: CIHoldReason? = nil, summary: String,
        at time: Date
    ) -> Question {
        question(change, line: ProposalTexts.ciHeld(why, and: ci), summary: summary, at: time)
    }

    // The question of a fix whose failure was over before it could go (CIUnused): it's out of date
    // from the start, so nothing pushes it, and the card can still show it.
    package static func unused(_ change: HeldChange, summary: String, at time: Date) -> Question {
        var question = question(change, line: nil, summary: summary, at: time)
        question.outOfDate = true
        return question
    }

    // The card of a finished fix that a round kept, with what the session and the outgoing check
    // said of it.
    static func card(
        _ held: HeldChange, _ fix: CIRoundRule.MadeFix, as kept: CIRoundRule.Kept, at time: Date
    ) -> Question {
        var card =
            switch kept {
            case .waiting(let why, let ci):
                question(held, why: why, and: ci, summary: fix.summary, at: time)
            case .unused: unused(held, summary: fix.summary, at: time)
            case .maybePushed: question(held, why: .maybePushed, summary: fix.summary, at: time)
            }
        card.checks = fix.checks
        card.mayHold = fix.mayHold
        return card
    }

    private static func question(
        _ change: HeldChange, line: String?, summary: String, at time: Date
    ) -> Question {
        Question(
            text: summary.cut(utf16: Question.maxText), ask: .change(change),
            line: line?.cut(utf16: Question.maxLine), place: ProposalTexts.ciPlace(change.base),
            at: time, seenUntil: time)
    }

    // True for the kept outbox of an Apply of the held fix.
    package static func isApply(_ outbox: Outbox) -> Bool {
        outbox.applying && outbox.seen[item] != nil
    }

    // A kept Apply of the held fix ends and the fix goes back to its card, with why it didn't go on
    // in the line. why: what CI does now, when that's a reason. looked: the fix isn't on the
    // branch, and false when Bifrost couldn't look. Once the push had begun, the line says what's
    // known of it, and the fix joins its chain. A push that's saved as done is on GitHub, so that
    // Apply is settled as if it had ended itself. The result is what the card says from now on, or
    // empty when there's nothing to say.
    package static func takeBack(
        _ prState: inout PRState, why: CIHoldReason?, looked: Bool = false
    ) -> [CIHoldReason] {
        guard let outbox = prState.outbox, isApply(outbox) else { return [] }
        prState.outbox = nil
        if outbox.stopped { prState.lastError = nil }
        if isPushed(outbox) {
            prState.dropApplied(outbox)
            return []
        }
        var said: [CIHoldReason] = []
        if pushBegan(outbox) { said.append(looked ? .notOnBranch : .maybePushed) }
        if let why { said.append(why) }
        if said.isEmpty { said = [.cantTell] }
        guard let held = waiting(in: prState) else { return said }
        prState.questions[item]?.line = said.reduce(held.question.line) {
            ProposalTexts.ciHeld($0, now: $1)
        }
        if pushBegan(outbox) { join(held.change.commit, held.change, &prState) }
        return said
    }

    // True once the push of the Apply is saved as done.
    package static func isPushed(_ outbox: Outbox) -> Bool {
        isApply(outbox) && OutboxRules.applied(outbox).contains(item)
    }

    // True when the push of the Apply had started and nothing says how it ended, so GitHub may
    // have the fix.
    package static func pushBegan(_ outbox: Outbox) -> Bool {
        outbox.posts.contains { post in
            if case .push = post.write { post.state == .sending } else { false }
        }
    }

    // The held fix is on GitHub as the commit, which joins its chain, and its card goes. So does a
    // question about the commit it was made for (CIMark.dropAsked).
    package static func land(_ commit: CommitID, in prState: inout PRState) {
        guard let held = waiting(in: prState) else { return }
        join(commit, held.change, &prState)
        prState.ci?.dropAsked(about: held.change.base)
        prState.questions[item] = nil
        prState.dropStaleScopeReason()
    }

    // A commit joins the chain the fix was made in, so a failure on it keeps that budget.
    private static func join(_ commit: CommitID, _ change: HeldChange, _ prState: inout PRState) {
        guard var ci = prState.ci, ci.chain.contains(change.base), !ci.chain.contains(commit)
        else { return }
        ci.chain.append(commit)
        prState.ci = ci
    }

    // The commit of the held fix is gone from the clone, so nothing can push it. Its card goes, and
    // the Apply that was kept for it, also one whose card is missing. The fix still counts in the
    // budget. The failure it was for is free again, so the next poll starts a round if CI still
    // fails. But when its push may have begun, somebody may have taken it off the branch on
    // purpose, so only the user starts another one (leave). headMoved: the PR has another head by
    // now. Nil when the PR holds no such fix, or it's out of date already.
    package static func lose(
        _ commit: CommitID, from prState: inout PRState, headMoved: Bool = false
    ) -> LostFix? {
        let held = waiting(in: prState)
        if let held, held.change.commit != commit || held.question.outOfDate { return nil }
        let kept = prState.outbox.flatMap { isApply($0) ? $0 : nil }
        guard let base = held?.change.base ?? kept?.headSHA else { return nil }
        let mayHaveGone =
            kept.map(pushBegan) == true || prState.ci?.chain.contains(commit) == true
        _ = takeBack(&prState, why: nil)
        prState.questions[item] = nil
        prState.dropStaleScopeReason()
        let answered = prState.ci?.question?.head == base && prState.ci?.question?.answer != nil
        if mayHaveGone && !answered {
            let time = held?.question.at ?? kept?.startedAt ?? .distantPast
            leave(base, at: time, asks: !headMoved, in: &prState)
            return .leftToUser
        }
        prState.ci?.clearKey(of: base)
        return .madeAgain
    }

    // No round starts by itself on the head any more, as after I'll handle it. The job IDs of the
    // failure alone wouldn't do, since a re-run changes them. With asks, the CI question of the PR
    // says why, so the row counts it, and an answer starts a round (CIRounds.answerCI). It takes
    // the place of an open question, but not of one that keeps a finished fix.
    private static func leave(
        _ head: CommitID, at time: Date, asks: Bool, in prState: inout PRState
    ) {
        var ci = prState.ci ?? CIMark(chain: [head])
        ci.userHandles = head
        if asks, ci.question?.fix == nil {
            ci.question = CIQuestion(
                text: ProposalTexts.ciFixMayHaveGone, head: head, jobs: [], at: time,
                byClaude: false)
        }
        prState.ci = ci
    }

    // True while the PR has a held fix that nobody needs any more: its head passed or moved. It
    // waits for nothing, so the row says it's there and doesn't count it.
    package static func hasUnused(in prState: PRState) -> Bool {
        waiting(in: prState)?.question.outOfDate == true
    }

    // True while a held fix that's still current waits on this head: no CI round starts on it
    // until the user applies it, sends it back or takes it over. One that's gone out of date
    // blocks nothing, so a new failure gets a round, and a fix that round holds takes its place.
    package static func blocks(_ prState: PRState, head: CommitID) -> Bool {
        guard let held = waiting(in: prState) else { return false }
        return !held.question.outOfDate && held.change.base == head
    }

    // True when a poll sends the held fix out of date: the PR's head has moved off the commit it
    // was made for, or that commit passed.
    package static func isStale(_ pr: PullRequest, _ change: HeldChange) -> Bool {
        pr.headSHA != change.base.hex || pr.checks.verdict == .passed
    }

    // What a poll means for the held fix of the PR.
    enum Polled: Sendable, Equatable {
        case nothing
        // The head it moved to is the fix, so it got there after all.
        case landed(CommitID)
        // The head moved off it, and it may be on GitHub: look for it on the branch first.
        case look
        case outOfDate
    }

    // applying: the cards that an Apply or a submission covers now, which stay as they are.
    static func polled(
        _ pr: PullRequest, _ prState: PRState, applying: Set<NodeID>
    ) -> Polled {
        guard let held = waiting(in: prState),
            ProposalRules.takesAnswer(item, in: prState, applying: applying)
        else { return .nothing }
        let change = held.change
        if pr.headSHA == change.commit.hex { return .landed(change.commit) }
        if held.question.outOfDate || !isStale(pr, change) { return .nothing }
        let mayBeThere = prState.ci?.chain.contains(change.commit) == true
        return pr.headSHA != change.base.hex && mayBeThere ? .look : .outOfDate
    }

    // What Ask for changes does by a fresh read of the head, or by nil when the read failed.
    enum SendBack: Sendable, Equatable {
        // A round makes the fix again with the notes.
        case redo
        // The head passed or moved, so there's nothing to redo.
        case outOfDate
        // A round only starts on a head that failed. The fix stays, and its card says why.
        case say(CIHoldReason)
    }

    static func sendBack(_ read: HeadRead?, base: CommitID) -> SendBack {
        guard let read else { return .say(.cantTell) }
        if read.head != base || read.checks.verdict == .passed { return .outOfDate }
        return switch read.checks.verdict {
        case .failing(let failed) where !failed.isEmpty: .redo
        case .running: .say(.running)
        default: .say(.cantTell)
        }
    }

    // The CI question that Ask for changes turns the held fix into, answered with the user's
    // notes, so the CI round that takes it gets them and one more fix. Only the session reads its
    // text, which says the fix never reached the branch.
    package static func sentBack(
        _ question: Question, change: HeldChange, answer: String, at time: Date
    ) -> CIQuestion {
        CIQuestion(
            text: "Bifrost held your last fix for the user to review instead of pushing it, so "
                + "it isn't in the commits of the PR. Your reason for it: " + question.text,
            head: change.base, jobs: [], at: time, byClaude: false, answer: answer)
    }
}

// What happens to the failure of a held CI fix whose commit is gone from the clone.
package enum LostFix: Sendable, Equatable {
    // The next poll starts another round for it.
    case madeAgain
    // The fix may have been on the branch, so a round only starts on that head when the user asks.
    case leftToUser
}
