// What the end of a conflict round, a start of Bifrost, a click and a damaged record change in the
// state of a PR, in one save each, so a quit finds the round as it was or as it ended and nothing
// in between.
import BifrostFoundation
import Foundation

// How a conflict round ended, with what the state needs to know of it.
enum ConflictRoundEnd: Sendable, Equatable {
    // The merge is on the branch.
    case pushed(CommitID)
    // It's finished and waits for the user. why: what stopped it from going by itself, or empty.
    case resolved(KeptMerge, why: String)
    // kept: the finished merge of this round, for Push merge.
    case failed(ConflictFailure, kept: KeptMerge? = nil)
    // The pair counts as not tried.
    case quiet
    // The same, for the work of a person in the copy. nil: the row has a reason already.
    case forYou(WaitsForYou?)
}

extension PRState {
    // The end of a conflict round: the round and its click go, and the mark of the pair gets the
    // result. With no pair, the working mark names it.
    mutating func endConflictRound(
        _ end: ConflictRoundEnd, pair: ConflictPair?, at time: Date
    ) {
        let hadSession = round?.sessionID != nil
        if round?.kind == .conflict { round = nil }
        resolveNow = false
        func mark(_ outcome: ConflictOutcome, _ kept: KeptMerge? = nil) -> ConflictMark? {
            pair.map {
                ConflictMark(head: $0.head, base: $0.base, at: time, outcome: outcome, kept: kept)
            }
        }
        switch end {
        // After a good end an old reason to wait no longer holds, as a round with a session proved
        // the copy clean before it began. One without never looked at the copy.
        case .pushed(let merge):
            if hadSession { waiting = nil }
            guard let pair else { return }
            conflict = mark(.pushed(merge))
            joinChain(merge, on: pair.head)
            // The branch has moved on, as after a CI fix that landed (CIHold.land).
            ci?.dropAsked(about: pair.head)
        case .resolved(let merge, let why):
            if hadSession { waiting = nil }
            if pair != nil { conflict = mark(.resolved(why), merge) }
        case .failed(let failure, let made):
            guard let pair = pair ?? ConflictRule.working(conflict) else { return }
            // A merge that the mark of this head keeps already stays kept.
            let kept = made ?? keptMerge(on: pair.head)
            let message = failure.message(kept: kept != nil)
            guard !message.isEmpty else {
                // The branch moved before the push, so the merge fits nothing any more.
                conflict = ConflictRule.withoutWorking(conflict)
                if let kept, conflict?.kept?.commit == kept.commit { conflict = nil }
                return
            }
            conflict = ConflictMark(
                head: pair.head, base: pair.base, at: time, outcome: .failed(message), kept: kept)
            if let made, failure.mayHaveLanded { joinChain(made.commit, on: pair.head) }
        case .quiet: conflict = ConflictRule.withoutWorking(conflict)
        case .forYou(let waiting):
            conflict = ConflictRule.withoutWorking(conflict)
            // A reason that the row has already (an own request that did not go) says more; the
            // files of the round are newer.
            if let waiting { keepWaiting(waiting, adoptsKind: true) }
        }
    }

    // The finished merge that the mark keeps for this head.
    func keptMerge(on head: CommitID?) -> KeptMerge? {
        conflict.flatMap { $0.head == head ? $0.kept : nil }
    }

    // The merge joins the CI chain of its head, so a failure on it keeps that budget.
    private mutating func joinChain(_ merge: CommitID, on head: CommitID) {
        if ci?.chain.contains(head) == true { ci?.join(merge) }
    }

    // What a start of Bifrost does with a conflict round that the last one left. A stopped one that
    // never got its turn is over, with the text of the stop, so nothing tries its pair again.
    mutating func takeOverConflict(_ round: ActiveRound) -> TakeOver {
        switch round.phase {
        case .running, .posting: return .goesOn
        case .preparing where round.stoppedByUser:
            self.round = nil
            resolveNow = false
            conflict = ConflictRule.stopped(conflict)
            return .over
        case .preparing: return .startsAgain
        }
    }

    // Discard: the merge goes, and nothing makes it again by itself until the branch has a new
    // commit. Nothing changes when the PR has another one by now, or something began with it.
    mutating func discardMerge(_ merge: CommitID, at time: Date) {
        guard round == nil, !resolveNow, conflict?.kept?.commit == merge else { return }
        conflict?.kept = nil
        conflict?.outcome = .discarded
        conflict?.at = time
    }
}

extension ReviewsState {
    // The records that the read of the file could not read in full: each PR of the poll with such
    // a record, or each PR of the poll when the file lost records, counts the pair of the poll as
    // tried (a failed mark with no reason, so the row offers Resolve conflicts), and spends the
    // CI budget of the head of the poll (a CI mark of that head with no fix and no re-run left), so
    // its next failure gets the limits question. The CI part needs only the head. The doubt of a
    // record ends at the first poll that lists the PR with its head and its base, so both parts
    // ran; the doubt of lost records ends at the first complete poll.
    mutating func settleMarksInDoubt(
        _ poll: PollAnswer, at time: Date
    ) -> (tried: [PRKey], spent: [PRKey]) {
        var tried: [PRKey] = []
        var spent: [PRKey] = []
        for pr in poll.mine {
            guard marksInDoubt || prs[pr.key]?.markInDoubt == true, let head = CommitID(pr.headSHA)
            else { continue }
            var prState = prs[pr.key] ?? PRState()
            if prState.ci?.chain.contains(head) != true {
                prState.ci = CIMark(
                    chain: [head], fixes: CIRule.maxFixes, retries: CIRule.maxRetries)
                spent.append(pr.key)
            }
            if let base = CommitID(pr.baseSHA) {
                prState.markInDoubt = false
                if prState.conflict?.holds(pr) != true {
                    prState.conflict = ConflictMark(
                        head: head, base: base, at: time, outcome: .failed(""))
                    tried.append(pr.key)
                }
            }
            prs[pr.key] = prState
        }
        if !poll.mineCut && poll.errors.isEmpty { marksInDoubt = false }
        return (tried, spent)
    }
}
