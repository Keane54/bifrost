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

    // The held fix is on GitHub as the commit, which joins its chain, and its card goes.
    package static func land(_ commit: CommitID, in prState: inout PRState) {
        guard let held = waiting(in: prState) else { return }
        join(commit, held.change, &prState)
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
    // the Apply that was kept for it, and the failure it was for is free again, so the next poll
    // starts a round if CI still fails. The fix still counts in the budget, and it joins the chain
    // when its push had begun. False when the PR holds no such fix, or it's out of date already.
    package static func lose(_ commit: CommitID, from prState: inout PRState) -> Bool {
        guard let held = waiting(in: prState), held.change.commit == commit,
            !held.question.outOfDate
        else { return false }
        _ = takeBack(&prState, why: nil)
        prState.questions[item] = nil
        if prState.ci?.handledHead == held.change.base {
            prState.ci?.handledHead = nil
            prState.ci?.handled = []
        }
        prState.dropStaleScopeReason()
        return true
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
