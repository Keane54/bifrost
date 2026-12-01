// Redo it on a ticket edit (docs/behaviour/reviews.md, "Applying a ticket edit"). A ticket card
// goes out of date when someone changed the field after Bifrost read it. The session's described
// edit still stands, so Redo it needs no round: Bifrost forgets the texts it read and reads the
// field again, and the card then shows the edit made to the new text.
import Foundation

extension ReviewRounds {
    // Redo it on the PR's out-of-date ticket edit of the item, while no Apply runs on it: the edit
    // drops its texts, its failed read and its out-of-date mark, and the PR's ticket texts are
    // read again (prepareTickets), with no round. Anything else changes nothing and gives false.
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

    // An unanswered ticket edit that's out of date.
    private static func redoable(_ question: Question) -> Bool {
        guard case .ticket = question.ask else { return false }
        return question.answer == nil && question.outOfDate
    }
}
