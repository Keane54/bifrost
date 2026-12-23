// Reading a ticket edit's field again (docs/behaviour/reviews.md, "Reading the texts after a round"
// and "Applying a ticket edit"), after a click or after another edit to the same field went. The
// session's described edit still stands, so it needs no round: Bifrost forgets the texts it read
// and reads the field again, and the card then shows the edit made to the new text.
import Foundation

extension ReviewsState {
    // An Apply wrote to the ticket's field, so every other edit to it that's still to go, on any
    // PR, forgets the texts from before. The result has their items. One that's out of date waits
    // for its own click, and one that may have been written keeps what the user approved.
    mutating func forgetTexts(of written: TicketEdit, but item: NodeID) -> Set<NodeID> {
        var forgotten: Set<NodeID> = []
        for (pr, prState) in prs {
            for (id, question) in prState.questions where id != item {
                guard case .ticket(var edit) = question.ask, question.answer == nil,
                    !question.outOfDate, edit.key == written.key, edit.field == written.field,
                    edit.texts != nil, !edit.doubtful
                else { continue }
                edit.texts = nil
                prs[pr]?.questions[id]?.ask = .ticket(edit)
                forgotten.insert(id)
            }
        }
        return forgotten
    }
}

extension ReviewRounds {
    // Redo on the PR's out-of-date ticket edit of the item, or Try again on one whose read
    // failed, while no Apply runs on it: the edit drops its texts, its failed read and its
    // out-of-date mark, and the PR's ticket texts are read again (prepareTickets), with no round.
    // A read that fails again waits for the next click. Anything else changes nothing and gives
    // false.
    @discardableResult
    package func redoTicket(_ pr: PRKey, item: NodeID) async -> Bool {
        guard !removing, applyItems[pr]?.contains(item) != true,
            let question = store.state.prs[pr]?.questions[item], Self.redoable(question)
        else { return false }
        var redone = false
        await store.update { state in
            guard let question = state.prs[pr]?.questions[item], Self.redoable(question),
                case .ticket(var edit) = question.ask
            else { return }
            edit.texts = nil
            edit.prepareFailed = false
            state.prs[pr]?.questions[item]?.ask = .ticket(edit)
            state.prs[pr]?.questions[item]?.outOfDate = false
            redone = true
        }
        guard redone else { return false }
        changed()
        prepareTickets(pr)
        return true
    }

    // An unanswered ticket edit that's out of date, or whose read failed and can go better.
    private static func redoable(_ question: Question) -> Bool {
        guard case .ticket(let edit) = question.ask, question.answer == nil else { return false }
        return question.outOfDate || (edit.prepareFailed && !edit.tooLong)
    }
}
