// What an Apply may do, by what Bifrost has and what a fresh read says (docs/behaviour/reviews.md,
// "The push and the writes"). ProposalApply and ReviewRounds read, ask here, and do what the answer
// says. Whether its conversations still want it is ApplyNeed.refusal.
import BifrostFoundation
import Foundation

// How the Apply of one item ended, for its card.
package enum ApplyEnd: Sendable, Equatable {
    // The writes went. pushed: the commit the "Fixed by" reply names, or nil with no push.
    // unanswered: the items that got no reply, since their conversations were resolved by then.
    // leftOpen: the items whose conversations stay open, since somebody wrote there or may have
    // opened them again.
    case done(
        pushed: CommitID?, unanswered: Set<NodeID> = [], leftOpen: Set<NodeID> = [])
    // The PR moved under the change, or its held commit is gone, so it needs redoing.
    case outOfDate
    // The commit of a held CI fix is gone from the clone, so its card went (CIHold.lose).
    case lost(LostFix)
    // The change touches a workflow file and the gh login has no workflow scope.
    case noWorkflowScope
    // Nothing went, and the reason says why, for the card and the Event log.
    case notNow(NotNowReason)
    // The board's apply job failed, so nothing was posted and the card stays as it was.
    case ticketFailed
    // Something may have been written that Bifrost couldn't confirm, so nothing was posted. The
    // edit keeps that (TicketEdit.doubtful), and its card says so.
    case ticketDoubtful
    // The writes stopped or never started, with the row's text of the reason.
    case failed(String)
}

// Why an Apply didn't go, so the card can say so rather than doing nothing visible
// (ProposalTexts.notNow, and ProposalTexts.notNowEvent for the Event log).
package enum NotNowReason: Sendable, Equatable {
    // A round of the PR runs, or its job is still doing its last steps after the round cleared.
    case roundRuns
    // Another Apply, an own request, a drop or a discard runs on the PR.
    case otherRuns
    // The PR has an outbox this Apply can't go on with, usually the unsent writes of an earlier
    // round.
    case unsentWrites
    // Reviews has no poll answer yet, or it's stopping (a stop that cuts an Apply off included)
    // or removing the clones.
    case notReady
    // The proposal changed or left the state since the card showed it, or nothing of it is left
    // to apply.
    case changed
    // The fix is in a submission of yours that isn't finished.
    case inSubmission
}

enum ApplyRule {
    // What goes on for a PR that its state doesn't hold.
    struct Now: Sendable {
        // Reviews has a poll answer, and it isn't stopping or removing the clones.
        var isReady = true
        // Another Apply, an own request, a drop or a discard of the PR runs.
        var otherRuns = false
        // The job of a round runs, also in its last steps after the round cleared.
        var jobRuns = false
        // The cards whose fix is in a submission of yours that isn't finished.
        var inSubmission: Set<NodeID> = []
    }

    // Why an Apply of the items can't start, or nil when it can.
    static func refusal(_ items: Set<NodeID>, in prState: PRState?, _ now: Now) -> NotNowReason? {
        if !items.isDisjoint(with: now.inSubmission) { return .inSubmission }
        if !now.isReady { return .notReady }
        if now.otherRuns { return .otherRuns }
        if now.jobRuns { return .roundRuns }
        guard let prState else { return .changed }
        if prState.round != nil { return .roundRuns }
        guard let outbox = prState.outbox else { return nil }
        let covers =
            outbox.applying && !outbox.seen.isEmpty && Set(outbox.seen.keys).isSubset(of: items)
        return covers ? nil : .unsentWrites
    }

    // The items that an Apply of the item covers: every item of the kept outbox that holds it,
    // every item that shares its held change, or the item alone.
    static func covered(_ item: NodeID, in prState: PRState?) -> [NodeID] {
        guard let prState else { return [item] }
        if let outbox = prState.outbox, outbox.applying, outbox.seen[item] != nil {
            return Array(outbox.seen.keys)
        }
        if case .change(let change)? = prState.questions[item]?.ask {
            let sharing = ProposalRules.sharing(change.commit, in: prState)
            if sharing.contains(item) { return sharing }
        }
        return [item]
    }

    // What a click on a card does.
    enum Click: Sendable, Equatable {
        // The kept Apply that holds the item goes on.
        case goOn(Outbox)
        case change(HeldChange)
        case reply(String)
        case ticket(TicketEdit)
        case end(ApplyEnd)
    }

    static func click(_ item: NodeID, in prState: PRState?) -> Click {
        guard let prState else { return .end(.notNow(.changed)) }
        if let outbox = prState.outbox {
            // An earlier item of this Apply all left its outbox behind when its writes stopped.
            guard outbox.applying, outbox.seen[item] != nil else {
                return .end(.notNow(.unsentWrites))
            }
            return .goOn(outbox)
        }
        guard let question = prState.questions[item], question.answer == nil else {
            return .end(.notNow(.changed))
        }
        if question.outOfDate { return .end(.outOfDate) }
        switch question.ask {
        case .change(let change):
            // The user sent this change back from a card that shares it, so it never goes, even
            // from a card the rework left alone.
            return ProposalRules.sentBack(change.commit, in: prState)
                ? .end(.notNow(.changed)) : .change(change)
        case .reply(let text): return .reply(text)
        // The ticket may have been written already, so only the reply is left.
        case .ticket(let edit): return edit.doubtful ? .reply(edit.reply) : .ticket(edit)
        case .question, .choices: return .end(.notNow(.changed))
        }
    }

    // Why nothing can go to the PR at all, by a fresh read.
    static func isShut(_ full: FullPR) -> RoundFailure? {
        if full.state != .open { return .prClosed }
        return full.isCrossRepository ? .fork : nil
    }

    // Why the reply couldn't follow, which a push or a ticket that can't be taken back has to know
    // first: the PR is somebody else's, the read is cut short, so a reply that went can hide, or
    // the user has a draft review, which the reply would go into.
    static func cantFollow(_ full: FullPR, viewer: String) -> RoundFailure? {
        if full.author.lowercased() != viewer.lowercased() { return .notYours }
        if full.truncated { return .tooManyComments }
        return full.viewerPending ? .ownPending : nil
    }

    // The user's own comments in the conversations that their cards tell them about already
    // (answered), with when each last changed.
    static func told(
        _ items: [NodeID], answered: Set<NodeID>, in full: FullPR, viewer: String
    ) -> [NodeID: Date] {
        own(items.filter(answered.contains), in: full, viewer: viewer)
    }

    // The comments that aren't new to the user: what they were shown, what Bifrost posted, and any
    // of their own where an earlier Apply may have posted (Question.sentFrom).
    static func known(
        _ items: [NodeID], questions: [NodeID: Question], posted: [NodeID], shown: [NodeID: Date],
        in full: FullPR, viewer: String
    ) -> [NodeID: Date] {
        let maySent = own(
            items.filter { questions[$0]?.sentFrom != nil }, in: full, viewer: viewer)
        var known = shown
        for id in posted + maySent.keys { known[id] = .distantFuture }
        return known
    }

    private static func own(
        _ items: [NodeID], in full: FullPR, viewer: String
    ) -> [NodeID: Date] {
        var times: [NodeID: Date] = [:]
        for thread in full.prThreads where items.contains(thread.id) {
            for comment in thread.comments
            where comment.author.login.lowercased() == viewer.lowercased() {
                times[comment.id] = comment.changedAt
            }
        }
        return times
    }
}
