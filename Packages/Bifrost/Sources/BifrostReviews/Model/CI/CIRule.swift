// The rules of the CI rounds on a PR of the user (docs/behaviour/reviews.md, "My PRs"): when a
// poll starts a CI round, what a round may do, and what the row of the PR shows of the CI work.
// The budget belongs to a chain: the head that the user pushed, then each commit that Bifrost
// pushed on top of it (a CI fix or a conflict merge). The commits of Bifrost never reset the
// counts, and a new push of the user starts a new chain. A failure of another CI service is
// status only.
import BifrostFoundation
import Foundation

// What a CI round can do with the failed jobs. A question to the user (needs-you) is always
// allowed, so it is not an action here.
package enum CIAction: String, Sendable, CaseIterable {
    // Claude fixes a fault in the code, and Bifrost commits and pushes the fix.
    case fix
    // Bifrost re-runs the failed jobs: a flaky or infrastructure failure.
    case retry
}

// The next step of the CI work on a head whose failure a round can act on.
package enum CIStep: Sendable, Equatable {
    // A round runs, and its result may give only these actions.
    case round(allowed: Set<CIAction>)
    // The chain has no fix and no re-run left: Bifrost asks its question with no session.
    case limits
}

// Whether the failure that a round took still stands (CIRule.need).
package enum CINeed: Sendable, Equatable {
    // One of these jobs still failed.
    case needed
    // The commit passed.
    case over
    // Everything's done and it failed, but not in these jobs.
    case otherFailure
    // Something's still running.
    case unsettled
    // No checks, or Bifrost can't read all of them. It's never a pass.
    case unknown
}

// The CI question that the row of a PR counts (ReviewRounds.ciQuestion): the question, and the
// names of the failed Actions jobs of the poll (the names of the question when the poll has none).
package struct OpenCIQuestion: Sendable, Equatable {
    package var question: CIQuestion
    package var failedJobs: [String]

    package init(question: CIQuestion, failedJobs: [String]) {
        self.question = question
        self.failedJobs = failedJobs
    }
}

// The job key that a CI round saved (on its head), and the key that it replaced.
struct CISavedKey: Sendable {
    let head: CommitID
    let key: [JobID]
    let before: (CommitID?, [JobID])
}

package enum CIRule {
    // The most commits of a chain (CIMark.chain). The newest stay.
    package static let maxChain = 8
    // The most fix rounds and re-runs of one chain.
    package static let maxFixes = 2
    package static let maxRetries = 1

    // True while a re-run of the failed jobs of the head waits for its result: Bifrost re-ran the
    // failed jobs of this head, and CI runs, or the poll still shows the same failed jobs as the
    // failure that the round took. A new result of the jobs ends it, and so does a pass, even while
    // GitHub still lists the old failure.
    package static func isRetrying(_ pr: PullRequest, _ mark: CIMark?) -> Bool {
        guard let mark, mark.retrying?.hex == pr.headSHA, pr.checks.verdict != .passed
        else { return false }
        return pr.ci == .running || (!mark.handled.isEmpty && pr.checks.jobKey == mark.handled)
    }

    // The CI question that the row counts and the PR Workspace shows: a question with no answer
    // on the head of the PR, until that head passes. allowed is false while the CI work is off or
    // has no consent (ReviewsState.allowsCIFix), and then the question is hidden, unless it came
    // from Fix with Huginn on that head.
    package static func visibleQuestion(
        _ pr: PullRequest, _ mark: CIMark?, allowed: Bool
    ) -> CIQuestion? {
        guard let question = mark?.question, question.answer == nil,
            question.head.hex == pr.headSHA, pr.checks.verdict != .passed,
            allowed || mark?.asked == question.head
        else { return nil }
        return question
    }

    // The mark of the chain of the head:
    // - No mark: a fresh mark of the head.
    // - A mark whose chain holds the head: the mark as it is. A failure on a commit that Bifrost
    //   pushed keeps the budget of the chain.
    // - A mark with no chain: a damaged mark (CIMark reads the counts of a damaged mark as spent).
    //   It adopts the head and keeps each other field, so the damage never gives a fresh budget.
    // - Else a new push of the user: a fresh mark of the head.
    // Each result has a chain: a good save never writes a mark with no chain and other fields.
    package static func chainMark(_ mark: CIMark?, head: CommitID) -> CIMark {
        guard let mark else { return CIMark(chain: [head]) }
        if mark.chain.contains(head) { return mark }
        guard mark.chain.isEmpty else { return CIMark(chain: [head]) }
        var adopted = mark
        adopted.chain = [head]
        return adopted
    }

    // True when Bifrost made a commit to go on top of this head, and the PR is back on the head.
    // Somebody may have taken that commit off on purpose, so no round starts here by itself again,
    // whatever fails and however often it's run. The user can start one with an answer.
    package static func takenOff(_ mark: CIMark, head: CommitID) -> Bool {
        mark.chain.contains(head) && mark.chain.last != head
    }

    // The actions that a round of the chain may give: a fix while the chain has fixes left, or
    // when the round answers a CI question of the user (one more fix), and a re-run while the
    // chain has re-runs left. A round that goes on after a restart checks its result against
    // this set with no fresh read. asked: the round is one of Fix with Huginn, which never re-runs
    // anything by itself, as Re-run failed is right beside it.
    package static func allowed(
        _ mark: CIMark, answered: Bool, asked: Bool = false
    ) -> Set<CIAction> {
        var actions: Set<CIAction> = []
        if mark.fixes < maxFixes || answered { actions.insert(.fix) }
        if mark.retries < maxRetries, !asked { actions.insert(.retry) }
        return actions
    }

    // Whether the failure of these jobs still stands on the head of the read. It goes by the job
    // IDs and not the names, so a new attempt is never quietly taken for the old failure. One of
    // the jobs still failed is enough, even while others run or part of the list is missing.
    package static func need(_ checks: HeadChecks, for failure: [JobID]) -> CINeed {
        if checks.onHead, checks.rollup == .failing, checks.jobKey.contains(where: failure.contains)
        {
            return .needed
        }
        return switch checks.verdict {
        case .passed: .over
        case .failing: .otherFailure
        case .running: .unsettled
        case .noChecks, .unread: .unknown
        }
    }

    // The step for the mark of the head's chain (chainMark). With no allowed action, the round
    // asks its question with no session.
    package static func step(
        _ mark: CIMark, answered: Bool, asked: Bool = false
    ) -> CIStep {
        let actions = allowed(mark, answered: answered, asked: asked)
        return actions.isEmpty ? .limits : .round(allowed: actions)
    }

    // True when a poll queues an automatic CI round for the PR:
    // - The setting "Fix failed checks automatically" is on, and the user confirmed it in this app
    //   (ReviewsState.allowsCIFix). The repository is not in the ignore list, and the PR does
    //   not come from a fork.
    // - GitHub does not say that the PR has conflicts: the conflict round goes first.
    // - The head failed (HeadChecks.verdict), and an Actions job on it failed in a way that a
    //   round can act on. The poll gives the full head commit.
    // - The user does not fix the CI of this head (CIMark.userHandles).
    // - The failure is not the one that the last round took: the same head and the same failed
    //   job IDs never start a second round.
    // - No CI question waits for an answer on this head, and no CI fix that Bifrost held for the
    //   user waits on it, unless that fix has gone out of date (CIHold.blocks).
    // - No round runs, no writes wait (an outbox, also an own outbox), and the work of the user
    //   does not wait (PRState.waiting). A CI round moves the worktree, so it must not start over
    //   that work.
    // - No entry of the PR, of any kind, waits in the queue of the state.
    // - busy is false. The caller (ReviewRounds) gives busy: true while a job, an own request, a
    //   drop or a discard of the PR runs, or while a person uses its request session.
    // The rule does not check the limits: a round at its limits asks its question with no
    // session (step).
    package static func startsRound(
        _ pr: PullRequest, _ prState: PRState, state: ReviewsState, config: ReviewsConfig,
        busy: Bool
    ) -> Bool {
        guard state.allowsCIFix(config.fixCI), !IgnoreRule.matches(config.ignore, pr.key.repo),
            !pr.isCrossRepository, pr.mergeable != .conflicting,
            case .failing(let failed) = pr.checks.verdict, !failed.isEmpty,
            let head = CommitID(pr.headSHA),
            prState.round == nil, prState.outbox == nil, prState.waiting == nil,
            !state.queue.contains(where: { $0.pr == pr.key }), !busy
        else { return false }
        let mark = prState.ci
        if mark?.userHandles == head { return false }
        if let mark, mark.handledHead == head, mark.handled == pr.checks.jobKey { return false }
        if CIHold.blocks(prState, head: head) { return false }
        return visibleQuestion(pr, mark, allowed: true) == nil
    }

    // MARK: - The mark of a round

    // The mark with the key that the round replaced, when its key is still the one that the
    // round saved. Else the mark as it is.
    static func keyBack(_ mark: CIMark?, _ saved: CISavedKey?) -> CIMark? {
        guard var mark, let saved, mark.handledHead == saved.head, mark.handled == saved.key
        else { return mark }
        (mark.handledHead, mark.handled) = saved.before
        return mark
    }

    // The mark of a round that never got its turn: the job key of its head clears, so the round
    // of the queue saves it again.
    static func untriedKey(_ mark: CIMark?, head: CommitID?) -> CIMark? {
        guard var mark, let head else { return mark }
        mark.clearKey(of: head)
        return mark
    }

    // The mark of a CI round that was posting its re-run when Bifrost quit: GitHub can have the
    // re-run, so it never goes again. The question of its head sends the user to GitHub, and the
    // row does not show Re-running checks for it. With no head, the mark stays as it is.
    static func postingRerun(_ mark: CIMark?, head: CommitID?, at time: Date) -> CIMark? {
        guard let head else { return mark }
        var ci = chainMark(mark, head: head)
        if ci.retrying == head { ci.retrying = nil }
        ci.question = CIQuestion(
            text: CIStop.unknownRerun.question, head: head, jobs: [], at: time, byClaude: false)
        return ci
    }

    // The mark of a CI round that the user stopped: the question of its head gets the text of the
    // stop. With no head, the mark stays as it is.
    static func stopped(_ mark: CIMark?, head: CommitID?, at time: Date) -> CIMark? {
        guard let head else { return mark }
        var ci = chainMark(mark, head: head)
        ci.question = CIQuestion(
            text: CIStop.session(.stopped).question, head: head, jobs: [], at: time,
            byClaude: false, answered: ci.question?.taken(on: head))
        return ci
    }
}
