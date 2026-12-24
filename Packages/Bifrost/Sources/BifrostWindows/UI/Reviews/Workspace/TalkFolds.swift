// What's folded in the conversations of Overview, and the one J and K are at.
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class TalkFolds {
    // What a fold is about. A card can have two: its long text, and what hangs from it.
    enum Part: Hashable {
        case words(String)
        case talks(String)
        case talk(NodeID)
        case replies(NodeID)
        // A long text the agent wrote: the reply, and the new text of a ticket.
        case held(CardID), ticket(CardID)
        // The points that are lists: the new commits, and what was said to you.
        case commits, said
    }

    // Also the resolved ones, each as a line.
    var showsAll = false
    private(set) var current: NodeID?
    private var folds: [Part: Bool] = [:]
    private var pr: PRKey?

    // Another pull request starts with nothing opened.
    func start(_ pr: PRKey?) {
        guard pr != self.pr else { return }
        self.pr = pr
        (showsAll, current, folds) = (false, nil, [:])
    }

    func isFolded(_ part: Part, usually: Bool = false) -> Bool { folds[part] ?? usually }
    func fold(_ part: Part, _ isFolded: Bool) { folds[part] = isFolded }
    func go(to id: NodeID?) { current = id }
}

extension ReviewPage {
    var talkCards: [TalkCard] { facts.talk?.value.map(TalkCard.all) ?? [] }

    // One you're answering isn't put away, even when somebody resolves it meanwhile. Nor is one the
    // agent has a question about, or something ready for, as that waits for you.
    func staysOpen(_ id: NodeID) -> Bool {
        writing.isAnswering(id) || questions.about(id).map { !$0.phase.isOver } ?? false
    }

    private func isDone(_ talk: PRText.Talk) -> Bool {
        talk.isResolved && !(talk.conversation.map(staysOpen) ?? false)
    }

    func shows(_ talk: PRText.Talk) -> Bool { talkFolds.showsAll || !isDone(talk) }

    func isFolded(_ talk: PRText.Talk) -> Bool {
        guard let id = talk.conversation else { return false }
        return talkFolds.isFolded(.talk(id), usually: talk.isResolved) && !staysOpen(id)
    }

    // What hangs from a review. With something in it that waits for you, it stays open.
    func isFolded(_ card: TalkCard) -> Bool {
        talkFolds.isFolded(.talks(card.id))
            && !card.talks.contains { $0.conversation.map(staysOpen) ?? false }
    }

    // The conversations you see, from the top.
    var talkOrder: [NodeID] {
        talkCards.filter { !isFolded($0) }.flatMap(\.talks).filter(shows)
            .compactMap(\.conversation)
    }

    // Overview has the keys, and conversations to go to.
    var stepsTalks: Bool {
        pr != nil && section == .overview && !showsTable && !isPageOpen && !talkOrder.isEmpty
    }

    // J and K in Overview.
    package func stepTalk(_ step: Int) {
        let order = talkOrder
        guard !order.isEmpty else { return }
        let now = talkFolds.current.flatMap(order.firstIndex)
        let next = now.map { min(max(0, $0 + step), order.count - 1) } ?? 0
        talkFolds.go(to: order[next])
    }

    // Opens a point that's a list, or folds it again.
    func fold(_ part: TalkFolds.Part) {
        talkFolds.start(pr)
        talkFolds.fold(part, !talkFolds.isFolded(part, usually: true))
    }

    // Unfolds whatever it's under, so it can be scrolled to.
    func reveal(_ id: String) {
        talkFolds.start(pr)
        guard
            let card = talkCards.first(where: { card in
                card.id == id || card.talks.contains { $0.id == id }
            })
        else { return }
        talkFolds.fold(.words(card.id), false)
        guard let talk = card.talks.first(where: { $0.id == id }), let id = talk.conversation
        else { return }
        if !shows(talk) { talkFolds.showsAll = true }
        talkFolds.fold(.talks(card.id), false)
        talkFolds.fold(.talk(id), false)
    }
}
