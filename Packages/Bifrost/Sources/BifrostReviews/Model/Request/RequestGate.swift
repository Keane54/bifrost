// When something may start on a PR of the user (docs/behaviour/reviews.md, "Request rounds" and
// "Your own requests"): a round after a click or a poll, your own request, Discard changes
// and Don't send the rest. Two of them must never work on one copy or one outbox at a time, so
// each asks the same picture of what goes on there.
import Foundation

// What can run on a PR beside its rounds (PRSideWork): your own request, an Apply, Discard changes,
// and the clean-up of a PR that went away.
enum SideWork: CaseIterable {
    case ownRequest, apply, discard, cleanUp
}

struct RequestGate {
    var state = PRState()
    // The queue holds a round of a PR of the user (a request, conflict or CI round), or one of
    // review comments only.
    var hasQueued = false, hasQueuedRequest = false
    // What runs on the PR now: the job of a round, and whatever goes on beside the rounds.
    var hasJob = false, sideWork: Set<SideWork> = []
    // Somebody uses the session of the PR, or the agent works in it.
    var isInUse = false
    // A round would have to wait for the session (PRSessions.holdsUpRounds).
    var holdsUpRounds = false
    // Remove all clones runs. Watch GitHub is off, or Bifrost quits.
    var isRemoving = false, isStopped = false

    // A click starts one round on a PR of the last poll, and none on a fork, as Bifrost can't push
    // there. It waits in the queue for whatever else runs.
    func canQueue(_ polled: PullRequest?) -> Bool {
        guard let polled, !polled.isCrossRepository else { return false }
        return !isRemoving && state.round == nil && !hasQueuedRequest && !hasJob
    }

    // A poll starts a round for new work while nothing else of the PR runs, waits or has writes
    // left, and the session can take it. The work is still there for the next poll. The caller
    // checks the gate of the automatic rounds and the wait after a failed read.
    var isFreeForNewWork: Bool {
        state.round == nil && state.outbox == nil && !hasJob && !hasQueued && !holdsUpRounds
    }

    // Your own request goes while no round of the PR runs and nobody uses its session (it is idle
    // with no box, stopped or gone).
    func canTakeOwnRequest(_ polled: PullRequest?) -> Bool {
        guard let polled, !polled.isCrossRepository else { return false }
        return !isRemoving && !isStopped && sideWork.isEmpty && !hasJob && state.round == nil
            && !isInUse
    }

    // Discard changes: the row waits for the user, and nothing can change the copy now.
    // discarding: the call comes from the discard itself.
    func canDiscard(discarding: Bool = false) -> Bool {
        !isRemoving && state.waiting != nil && state.round == nil && state.outbox == nil
            && !hasJob && sideWork.isSubset(of: discarding ? [.discard] : []) && !isInUse
    }

    // Don't send the rest: a kept outbox that nothing sends now. A clean-up never sends one, and no
    // discard starts while there is one.
    var canDropOutbox: Bool {
        !isRemoving && state.round == nil && state.outbox != nil && !hasJob
            && sideWork.isSubset(of: [.discard, .cleanUp])
    }
}

// Why the running round of a PR must stop at its next step (ReviewRounds.halt). The reason is a
// part of the running job, so it ends with that job.
package enum RoundHalt: Sendable, Equatable {
    // requestGone: the review request went, or the PR of the user merged. prClosed: the PR of the
    // user closed, so its round stops while its cards stay.
    case userStop, requestGone, prClosed, clonesRemoved
}

// What Bifrost cleans up of a PR of the user that the poll no longer lists, and when. Only a merge
// ends its work at once, as nobody can go on with a merged PR. A closed PR can open again, GitHub
// also says not found when the signed-in account just can't see the PR, and the search can leave
// out an open one. So those three keep everything for WorkRule.leftOutLimit, then lose a clean
// copy, and lose their cards after WorkRule.keptLimit.
enum AwayRule {
    enum Step: Equatable { case wait, merged, copy, oldCards }

    // The state of the PR is read at most this often. last: the time since the last read.
    static func reads(since last: Duration?, keptOnlyCards: Bool) -> Bool {
        guard let last else { return true }
        return last >= (keptOnlyCards ? WorkRule.keptRetry : WorkRule.readRetry)
    }

    // A merge and a close stop the round that runs. Not found and open don't: they prove nothing
    // about the round, whose own reads stop its writes.
    static func stops(_ lifecycle: PRLifecycle?) -> RoundHalt? {
        switch lifecycle {
        case .merged: .requestGone
        case .closed: .prClosed
        case .open, nil: nil
        }
    }

    // away: how long the poll has left the PR out. keptOnlyCards: its copy has gone already.
    static func step(_ lifecycle: PRLifecycle?, away: TimeInterval, keptOnlyCards: Bool) -> Step {
        if lifecycle == .merged { return .merged }
        if keptOnlyCards { return away >= seconds(WorkRule.keptLimit) ? .oldCards : .wait }
        return away >= seconds(WorkRule.leftOutLimit) ? .copy : .wait
    }

    // With the copy still there after WorkRule.keptLimit, the cards of a PR that isn't open go
    // first, and so do the replies that a round never sent.
    static func losesCards(_ state: PRState?, _ lifecycle: PRLifecycle?, away: TimeInterval)
        -> Bool
    {
        lifecycle != .open && (state?.hasCards == true || hasUnsentReplies(state))
            && away >= seconds(WorkRule.keptLimit)
    }

    // Replies of a round wait for Try again with their session.
    static func hasUnsentReplies(_ state: PRState?) -> Bool {
        state?.outbox.map { !$0.own } ?? false
    }

    private static func seconds(_ limit: Duration) -> TimeInterval {
        Double(limit.components.seconds)
    }
}

extension PRState {
    // The copy and the request session of the PR went. Its clicks go too. Its cards stay
    // (hasCards), and keptSince gets the time that the PR went away.
    mutating func loseCopy() {
        keptSince = hasCards ? leftOutSince ?? keptSince : nil
        clearCopy()
        // The copy has none of the user's change any more, so its own request can't go.
        if outbox?.own == true { outbox = nil }
    }

    // The PR merged, and its copy and its cards went. The handled items and the asked reviewers
    // stay.
    mutating func loseMerged() {
        // The user's change went with the copy, so its own request can't go any more.
        outbox = nil
        keptSince = nil
        if round == nil { lastError = nil }
    }
}
