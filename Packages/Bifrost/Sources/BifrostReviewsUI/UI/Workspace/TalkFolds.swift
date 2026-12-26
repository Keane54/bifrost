// What's folded in the conversations of Overview, the one J and K are at, and how many are drawn.
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class TalkFolds {
    // Also the resolved ones, each as a line.
    var showsAll = false
    private(set) var current: NodeID?
    // How many comments are drawn by now. Each has a text view of its own that has to be laid out,
    // so a page with a hundred of them would keep you waiting for its top. The first ones come with
    // that, and the others a few at a time, until all of them are there for good.
    private(set) var drawn = TalkFolds.step
    // Enough to fill the window, also when each is a line.
    static let step = 6
    private var folds: [TalkFold: Bool] = [:]
    private var pr: PRKey?

    // Another pull request starts with nothing opened.
    func start(_ pr: PRKey?) {
        guard pr != self.pr else { return }
        self.pr = pr
        (showsAll, current, drawn, folds) = (false, nil, Self.step, [:])
    }

    func isFolded(_ part: TalkFold, usually: Bool = false) -> Bool { folds[part] ?? usually }
    func fold(_ part: TalkFold, _ isFolded: Bool) { folds[part] = isFolded }
    func go(to id: NodeID?) {
        current = id
        drawAll()
    }

    // The next few, or nothing more to wait for.
    func drawMore(isAll: Bool) {
        if isAll { drawAll() } else if drawn != .max { drawn += Self.step }
    }
    // For whatever goes to one of them, as it could be the last.
    func drawAll() { if drawn != .max { drawn = .max } }
}

// The cards that are drawn once this many comments are, from the top.
struct DrawnCards {
    struct One: Identifiable {
        let card: TalkCard
        // How many of the conversations that hang from it, not counting the ones that don't show.
        let talks: Int
        var id: String { card.id }
    }

    private(set) var cards: [One] = []
    private(set) var isAll = true

    init(_ all: [TalkCard], most: Int, shows: (PRText.Talk) -> Bool) {
        var left = most
        for card in all {
            guard left > 0 else {
                isAll = false
                return
            }
            if card.said != nil { left -= 1 }
            var talks = 0
            for talk in card.talks where shows(talk) {
                guard left > 0 else {
                    isAll = false
                    break
                }
                left -= max(1, talk.said.count)
                talks += 1
            }
            cards.append(One(card: card, talks: talks))
        }
    }
}

extension ReviewPage {
    var talkCards: [TalkCard] { facts.talk?.value.map(TalkCard.all) ?? [] }

    // One you're answering isn't put away, even when somebody resolves it meanwhile. Nor is one the
    // agent has a question about, or something ready for, as that waits for you.
    // The agent's cards come along to all of these, as a long page would otherwise work them out
    // for each conversation (PageProposals.cards).
    func staysOpen(_ id: NodeID, _ agents: AgentCards) -> Bool {
        writing.isAnswering(id) || agents.waits(id)
    }

    private func isDone(_ talk: PRText.Talk, _ agents: AgentCards) -> Bool {
        talk.isResolved && !(talk.conversation.map { staysOpen($0, agents) } ?? false)
    }

    func shows(_ talk: PRText.Talk, _ agents: AgentCards) -> Bool {
        talkFolds.showsAll || !isDone(talk, agents)
    }

    func isFolded(_ talk: PRText.Talk, _ agents: AgentCards) -> Bool {
        guard let id = talk.conversation else { return false }
        return talkFolds.isFolded(.talk(id), usually: talk.isResolved) && !staysOpen(id, agents)
    }

    // What hangs from a review. With something in it that waits for you, it stays open.
    func isFolded(_ card: TalkCard, _ agents: AgentCards) -> Bool {
        talkFolds.isFolded(.talks(card.id))
            && !card.talks.contains { $0.conversation.map { staysOpen($0, agents) } ?? false }
    }

    // The conversations you see, from the top.
    var talkOrder: [NodeID] {
        let agents = agentCards
        return talkCards.filter { !isFolded($0, agents) }.flatMap(\.talks)
            .filter { shows($0, agents) }.compactMap(\.conversation)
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
    func fold(_ part: TalkFold) {
        talkFolds.start(pr)
        talkFolds.fold(part, !talkFolds.isFolded(part, usually: true))
    }

    // Unfolds whatever it's under, so it can be scrolled to.
    func reveal(_ id: String) {
        talkFolds.start(pr)
        talkFolds.drawAll()
        guard
            let card = talkCards.first(where: { card in
                card.id == id || card.talks.contains { $0.id == id }
            })
        else { return }
        talkFolds.fold(.words(card.id), false)
        guard let talk = card.talks.first(where: { $0.id == id }), let id = talk.conversation
        else { return }
        if !shows(talk, agentCards) { talkFolds.showsAll = true }
        talkFolds.fold(.talks(card.id), false)
        talkFolds.fold(.talk(id), false)
    }
}
