// What a CI round decides between its steps (CIRound), as plain functions of what it has read. The
// round does the reading and the writing, asks here what comes next, and does that, so each rule
// can be tried with no git, no GitHub and no session.
import BifrostFoundation

enum CIRoundRule {
    // The failure that a round took: its head, the job IDs that name it, and the names of the jobs,
    // which a restart forgets.
    struct Failure: Sendable, Equatable {
        var head: CommitID
        var key: [JobID]
        var names: Set<String>?
    }

    // MARK: - The start

    // What a round does once it has read the head.
    enum Opening: Sendable, Equatable {
        // There's nothing here a round can act on, so it ends with no text.
        case quiet
        // No session: the PR is back on a commit that Bifrost already made another one for.
        case takenOff(CIMark)
        // No session: the chain has no fix and no re-run left.
        case limits(CIMark)
        // The agent gets a turn, and its result may give these outcomes. answered: the user
        // answered the CI question of this head, so the turn gets the answer and one more fix.
        case turn(CIMark, allowed: Set<CIAction>, answered: Bool)
    }

    // allowed: the setting is on and the user agreed to it, or Fix with Huginn was pressed on this
    // head. A PR with conflicts waits for its conflict round.
    static func opening(
        _ read: HeadRead, mark: CIMark?, viewer: String, allowed: Bool
    ) -> Opening {
        guard read.state == .open, isYours(read, viewer), read.mergeable != .conflicting,
            case .failing(let failed) = read.checks.verdict, !failed.isEmpty,
            allowed || mark?.asked == read.head
        else { return .quiet }
        let mark = CIRule.chainMark(mark, head: read.head)
        let answered = isAnswered(mark, head: read.head)
        if !answered, CIRule.takenOff(mark, head: read.head) { return .takenOff(mark) }
        return switch CIRule.step(
            mark, answered: answered, asked: mark.asked == read.head)
        {
        case .limits: .limits(mark)
        case .round(let actions): .turn(mark, allowed: actions, answered: answered)
        }
    }

    // True when the mark has a question on the head with an answer of the user.
    static func isAnswered(_ mark: CIMark, head: CommitID) -> Bool {
        guard let question = mark.question else { return false }
        return question.head == head && question.answer != nil
    }

    private static func isYours(_ read: HeadRead, _ viewer: String) -> Bool {
        read.author.lowercased() == viewer.lowercased() && !read.isFork
    }

    // MARK: - The re-run

    // The workflow runs to run again, in the order of their IDs, or nil when nothing goes: only
    // the same failure on the same head, with everything done, so a re-run never goes over
    // somebody else's or after a pass.
    static func reruns(_ read: HeadRead, for failure: Failure, allowed: Bool) -> [RunID]? {
        guard read.state == .open, read.head == failure.head,
            case .failing(let failed) = read.checks.verdict, read.checks.jobKey == failure.key,
            allowed
        else { return nil }
        let runs = failed.compactMap { check -> RunID? in
            if case .actions(_, let run) = check.source { run } else { nil }
        }
        return Set(runs).sorted()
    }

    // MARK: - The fix

    // Whether a finished fix is still needed.
    enum FixNeed: Sendable, Equatable {
        case needed(HeadRead)
        // GitHub doesn't say, so the fix waits for the user.
        case unclear(CIHoldReason)
        // The head passed or moved, or the PR closed.
        case over(CIUnused)
    }

    // read: the fresh read of the head, or nil when it failed, which can't say, so the fix waits.
    // A PR that merged or isn't the user's, and a gate that closed, drop the fix. One that closed
    // can open again, so its fix is kept as out of date.
    static func need(
        _ read: HeadRead?, for failure: Failure, viewer: String?, allowed: Bool
    ) throws(CIDropped) -> FixNeed {
        guard allowed else { throw .turnedOff }
        guard let read, let viewer else { return .unclear(.cantTell) }
        guard read.state != .merged else { throw .merged }
        guard isYours(read, viewer) else { throw .notYours }
        guard read.state == .open else { return .over(.closed) }
        guard read.head == failure.head else { return .over(.moved) }
        switch CIRule.need(read.checks, for: failure.key) {
        case .needed: return .needed(read)
        case .over: return .over(.passed)
        case .otherFailure:
            guard let names = failure.names else { return .unclear(.cantTell) }
            let again = read.checks.failedJobs.contains { names.contains($0.name) }
            return .unclear(again ? .ranAgain : .otherFailure)
        case .unsettled: return .unclear(.running)
        case .unknown: return .unclear(.cantTell)
        }
    }

    // A finished fix, with what its card shows. counted: the save before the push counted it in
    // the chain already, so a hold after it doesn't.
    struct MadeFix: Sendable, Equatable {
        var commit: CommitID
        var head: CommitID
        var message: String
        var paths: [String]
        var summary: String
        // What the agent reported of its checks, which a restart forgets, and what the outgoing
        // check found in it.
        var checks: ChecksState?
        var mayHold: OutgoingCheck.Hit?
        var counted = false
    }

    // How a finished fix is kept rather than pushed.
    enum Kept: Sendable, Equatable {
        // It waits for the user, for why and for what CI does now.
        case waiting(CIHoldReason, and: CIHoldReason? = nil)
        // It's out of date from the start.
        case unused(CIUnused)
        // It may be on the branch already, so it joins the chain too. question: the text of the CI
        // question when the read of the PR failed.
        case maybePushed(question: String?)
    }

    enum Way: Sendable, Equatable {
        // To the branch of this read.
        case push(HeadRead)
        case keep(Kept)
    }

    // A fix goes out by itself only when it's plainly still needed and nothing about it wants the
    // user's eyes (CIFixRule).
    static func way(_ need: FixNeed, _ route: CIFixRoute) -> Way {
        switch (need, route) {
        case (.needed(let read), .push): .push(read)
        case (.needed, .hold(let why)): .keep(.waiting(why))
        case (.unclear(let ci), .push): .keep(.waiting(ci))
        case (.unclear(let ci), .hold(let why)): .keep(.waiting(why, and: ci))
        case (.over(let why), _): .keep(.unused(why))
        }
    }

    // MARK: - The push

    // What a push that GitHub or git turned down means for the fix.
    enum Refused: Sendable, Equatable {
        case keep(Kept)
        // The round fails. mayBeThere: GitHub may have the commit that went.
        case fail(mayBeThere: Bool)
    }

    // A branch with a newer commit keeps the fix as out of date. When nobody knows how the push
    // ended, only an unsigned one knows the commit that it sent. A signed one keeps its fix, so the
    // next poll can find it in the commit that GitHub made of it (CIHold.polled).
    static func refused(_ refusal: PushRefusal, signed: Bool) -> Refused {
        switch refusal {
        case .moved, .rewritten: .keep(.unused(.moved))
        case .unknown: signed ? .keep(.maybePushed(question: nil)) : .fail(mayBeThere: true)
        default: .fail(mayBeThere: false)
        }
    }

    // What the branch says about the fix of a round that was posting when Bifrost quit.
    enum Posted: Sendable, Equatable {
        case landed(CommitID)
        case drop(CIDropped)
        case keep(Kept)
        // Not on the branch. It never got there, or it did and somebody took it off again, which
        // nothing can tell apart, so it's never pushed again from here (missing).
        case missing
    }

    static func posted(_ found: PushedLook, state: PRLifecycle) -> Posted {
        switch found {
        case .yes(let commit): .landed(commit)
        case .branchGone where state == .merged: .drop(.branchGone)
        case .branchGone: .keep(.unused(.closed))
        case .unknown: .keep(.maybePushed(question: nil))
        case .no: .missing
        }
    }

    // How a fix that isn't on the branch is kept, by whether it's still needed.
    static func missing(_ need: FixNeed) -> Kept {
        switch need {
        case .needed: .waiting(.notOnBranch)
        case .unclear(let why): .waiting(.notOnBranch, and: why)
        case .over(let why): .unused(why)
        }
    }
}
