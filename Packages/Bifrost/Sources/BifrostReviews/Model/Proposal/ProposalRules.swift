// The rules of the proposals a round stores (docs/behaviour/reviews.md, "The result and the
// outcome" and "The push and the writes"): what each proposal of a checked result asks of the
// user, which of them Apply takes, and how one the user sent back goes to the next round.
import Foundation

package enum ProposalRules {
    // The answer Redo sends for a proposal that went out of date. Only the session reads it,
    // since the card just says it's reworking.
    package static let redoAnswer =
        "Someone pushed to the PR and the earlier change doesn't apply any more. Make it again on "
        + "the new head."

    // The items whose question is a proposal the user answered, with notes, Redo, a pick or
    // their own option. The user still applies what comes back, so the round's result must keep
    // each of them a needs-you item (RequestResult).
    package static func mustPropose(
        _ items: some Sequence<NodeID>, in questions: [NodeID: Question]
    ) -> Set<NodeID> {
        Set(
            items.filter { id in
                questions[id].map { $0.ask.isProposal && $0.answer != nil } ?? false
            })
    }

    // True when the item's card can go back to the session now (Revise, Redo, a
    // pick, Something else or an answer), which ReviewRounds and the panel both ask. It can't
    // while an Apply covers it (applying: the items of an Apply that runs), while an applying
    // outbox holds it, running or kept after a stop, since the next round would send that outbox
    // first, or once the request round of the PR has taken it, since that round's outcome
    // replaces the question and the answer with it. A round has taken its items from the moment
    // it reads the questions for its input, and a round that's posting saved its outcome already.
    package static func takesAnswer(
        _ item: NodeID, in prState: PRState, applying: Set<NodeID>
    ) -> Bool {
        if applying.contains(item) { return false }
        if let outbox = prState.outbox, outbox.applying, outbox.seen[item] != nil { return false }
        if let round = prState.round, round.kind == .request, round.phase != .posting,
            round.items[item] != nil
        {
            return false
        }
        return true
    }

    // True when Clear can take the item's quiet card away now. A kept Apply doesn't stop it, since
    // Clear drops that too, but one that runs does, and so does a round while one is kept: the
    // round sends it first.
    package static func canClear(
        _ item: NodeID, in prState: PRState, applying: Set<NodeID>
    ) -> Bool {
        var rest = prState
        if isKept(item, in: prState) {
            if prState.round != nil { return false }
            rest.outbox = nil
        }
        return takesAnswer(item, in: rest, applying: applying)
    }

    // True when an Apply that stopped or was cut off still holds the item.
    package static func isKept(_ item: NodeID, in prState: PRState) -> Bool {
        prState.outbox?.applying == true && prState.outbox?.seen[item] != nil
    }

    // The ask the round stores for a proposal. A change takes the held change the round made for
    // it, or for the item its sameAs names. A ticket edit only stays one when its key is one of
    // the PR's own (TicketKeys), and otherwise, or when the PR names no key at all, it's a plain
    // question that tells the user to update the ticket by hand, so a comment can never point an
    // edit at another ticket. The round holds an item whose change Bifrost couldn't keep and never
    // asks for it, so a change with no held change only falls back to an off-limits question,
    // which has nothing to apply.
    package static func ask(for plan: ProposalPlan, held: HeldChange?, keys: Set<String>) -> Ask {
        switch plan.kind {
        case .change, .sameChange:
            guard let held else { return .question(.offLimits) }
            return .change(held)
        case .ticket(let ticket):
            guard keys.contains(ticket.key) else { return .question(.unrelatedTicket) }
            return .ticket(
                TicketEdit(
                    key: ticket.key, field: ticket.field, change: ticket.change,
                    reply: ticket.reply))
        case .reply(let reply):
            return .reply(reply)
        case .choices(let choices):
            return .choices(choices)
        }
    }

    // The items Apply all takes, in card order (the question's time, then its ID): each unanswered
    // proposal that isn't out of date and is ready as it is. That's a held change, once for each
    // commit since one Apply covers every item that shares it and never one the user sent back
    // (sentBack), a held reply, and a ticket edit whose texts Bifrost has and whose field the board
    // can edit now, unless it may have been written already (TicketEdit.doubtful). Choices and
    // plain questions wait for the user, and so does a proposal that may hold something private
    // (Question.mayHold), which needs its own Apply. The same goes for anything whose conversation
    // was resolved since, also once it's open again or brought back (Question.thread), since the
    // user has to look at that one by itself.
    package static func applicable(_ prState: PRState, canEdit: (TicketField) -> Bool)
        -> [NodeID]
    {
        var commits: Set<CommitID> = []
        let ready = open(prState).filter { goesWithOthers($0.question) }
        return ready.compactMap { id, question -> NodeID? in
            switch question.ask {
            case .change(let change):
                !sentBack(change.commit, in: prState) && commits.insert(change.commit).inserted
                    ? id : nil
            case .reply: id
            case .ticket(let edit):
                edit.texts != nil && !edit.doubtful && canEdit(edit.field) ? id : nil
            case .question, .choices: nil
            }
        }
    }

    private static func goesWithOthers(_ question: Question) -> Bool {
        question.thread == nil && question.mayHold == nil
    }

    // Each of those with everything its Apply covers, itself first: a shared change goes for every
    // card that holds it. When one of them has to be looked at by itself, none of them is here.
    package static func applicableGroups(_ prState: PRState, canEdit: (TicketField) -> Bool)
        -> [[NodeID]]
    {
        applicable(prState, canEdit: canEdit).compactMap { item in
            guard case .change(let held)? = prState.questions[item]?.ask else { return [item] }
            let others = sharing(held.commit, in: prState).filter { $0 != item }
            let isFree = others.allSatisfy { prState.questions[$0].map(goesWithOthers) == true }
            return isFree ? [item] + others : nil
        }
    }

    // How many unanswered proposals and plain questions the PR has, for its row, and how many quiet
    // ones (Question.isQuiet) are kept beside them, answered or not. Ask.isProposal decides which
    // is which, and an out-of-date proposal still counts since it waits for Redo. A held CI fix
    // that's out of date waits for nothing, so it doesn't (CIHold.hasUnused). The CI question isn't
    // stored here, so MyPRRules adds it to the questions.
    package static func openCounts(_ prState: PRState)
        -> (proposals: Int, questions: Int, quiet: Int)
    {
        let open = prState.questions.filter { id, question in
            question.answer == nil && !question.isQuiet
                && !(id == CIHold.item && question.outOfDate)
        }.values
        let proposals = open.count(where: \.ask.isProposal)
        return (
            proposals, open.count - proposals, prState.questions.values.count(where: \.isQuiet)
        )
    }

    // How many of those proposals are something else than a change to look at.
    package static func openKinds(_ prState: PRState)
        -> (choices: Int, replies: Int, ticketEdits: Int)
    {
        var (choices, replies, ticketEdits) = (0, 0, 0)
        for question in prState.questions.values where question.answer == nil && !question.isQuiet {
            switch question.ask {
            case .choices: choices += 1
            case .reply: replies += 1
            case .ticket: ticketEdits += 1
            case .change, .question: break
            }
        }
        return (choices, replies, ticketEdits)
    }

    // The item and every other card that holds the same held change, unanswered, out of date ones
    // included: the cards one Revise or Redo answers together (ReviewRounds.rework),
    // which the panel marks as reworking too. A card of another kind is on its own.
    package static func sharers(of item: NodeID, in prState: PRState) -> [NodeID] {
        guard case .change(let held)? = prState.questions[item]?.ask else { return [item] }
        return prState.questions.compactMap { id, question -> NodeID? in
            guard case .change(let other) = question.ask, other.commit == held.commit,
                question.answer == nil
            else { return nil }
            return id
        }
    }

    // True when an answered question holds the held commit: the user sent that change back, so
    // no Apply may push it, even from a card that shares it and wasn't answered.
    package static func sentBack(_ commit: CommitID, in prState: PRState) -> Bool {
        prState.questions.values.contains { question in
            guard question.answer != nil, case .change(let held) = question.ask else {
                return false
            }
            return held.commit == commit
        }
    }

    // The items whose questions hold the held commit, in card order, unanswered and not out of
    // date: the items one Apply of that change replies to and resolves.
    package static func sharing(_ commit: CommitID, in prState: PRState) -> [NodeID] {
        open(prState).compactMap { id, question -> NodeID? in
            if case .change(let change) = question.ask, change.commit == commit { id } else { nil }
        }
    }

    // The items whose conversations the threads show answered by the user since the round read them
    // (ThreadNeed). A reply that an earlier Apply may have posted (Question.sentFrom) looks like
    // the user's, so that item is never one of them.
    package static func answered(
        _ threads: [PRThread], _ questions: [NodeID: Question], viewer: String?,
        posted: [PostedComment]
    ) -> Set<NodeID> {
        guard let viewer else { return [] }
        let ours = Set(posted.map(\.id))
        return Set(
            threads.compactMap { thread in
                guard let question = questions[thread.id], question.sentFrom == nil,
                    ThreadNeed.of(
                        thread, viewer: viewer, posted: ours, since: question.seenUntil)
                        == .answered
                else { return nil }
                return thread.id
            })
    }

    // The unanswered questions that aren't out of date, in card order.
    private static func open(_ prState: PRState) -> [(id: NodeID, question: Question)] {
        prState.questions.filter { $0.value.answer == nil && !$0.value.outOfDate }
            .sorted { ($0.value.at, $0.key.text) < ($1.value.at, $1.key.text) }
            .map { (id: $0.key, question: $0.value) }
    }
}
