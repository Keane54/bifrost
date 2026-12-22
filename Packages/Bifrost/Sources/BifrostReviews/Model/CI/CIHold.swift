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
