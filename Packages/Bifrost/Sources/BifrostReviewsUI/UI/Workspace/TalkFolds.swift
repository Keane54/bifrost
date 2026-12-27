// What's folded in Feedback and in the code, the order of the conversations and the one J and K are
// at, and how many are drawn.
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
    // How each was the last time it was drawn, when you haven't folded or opened it.
    @ObservationIgnored private var before: [TalkFold: Bool] = [:]
    // The ones that Unfold all still has to open.
    private(set) var opening: [TalkFold] = []
    // Where each card stood the last time.
    @ObservationIgnored private var places: [String: Int] = [:]
    private var pr: PRKey?

    // Another pull request starts with nothing opened.
    func start(_ pr: PRKey?) {
        guard pr != self.pr else { return }
        self.pr = pr
        (showsAll, current, drawn, folds) = (false, nil, Self.step, [:])
        (before, opening, places) = ([:], [], [:])
    }

    // What waits for you comes first, then what's open, and what's resolved at the end. While
    // you're typing nothing moves, and what came in since is under the rest.
    func order(_ items: [TalkItem], isTyping: Bool) -> [TalkItem] {
        func rank(_ item: TalkItem) -> Int { item.isNew ? 0 : item.isResolved ? 2 : 1 }
        func sorted(_ items: [TalkItem], by key: (TalkItem) -> Int) -> [TalkItem] {
            items.enumerated().map { (key($1), $0, $1) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
                .map(\.2)
        }
        var all = sorted(items, by: rank)
        if isTyping { all = sorted(all) { places[$0.id] ?? .max } }
        places = Dictionary(
            all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return all
    }

    func isFolded(_ part: TalkFold, usually: Bool = false) -> Bool { folds[part] ?? usually }
    func fold(_ part: TalkFold, _ isFolded: Bool) { folds[part] = isFolded }

    // A new one starts open, and stays that way once you've answered it. One you've seen folded
    // opens for something new, but not while you're typing, as that would move the box.
    func isFolded(_ part: TalkFold, isNew: Bool, isTyping: Bool) -> Bool {
        if let isFolded = folds[part] { return isFolded }
        let isFolded =
            switch before[part] {
            case false: false
            case true where isTyping: true
            default: !isNew
            }
        before[part] = isFolded
        return isFolded
    }

    // Opened, each has texts that have to be laid out, so that goes a few at a time too.
    func foldAll(_ parts: [TalkFold], _ isFolded: Bool) {
        opening = []
        if isFolded { return parts.forEach { folds[$0] = true } }
        opening = parts.filter { folds[$0] != false }
        openMore()
    }
    func openMore() {
        guard !opening.isEmpty else { return }
        opening.prefix(Self.step).forEach { folds[$0] = false }
        opening.removeFirst(min(Self.step, opening.count))
    }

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

// A card of Feedback: a conversation, or what somebody said about the whole pull request.
struct TalkItem: Identifiable, Equatable {
    enum What: Equatable {
        case said(TalkCard, PRText.Talk.Said)
        case talk(PRText.Talk)
    }

    let what: What
    // It waits for an answer from you (ReviewPage.talkItems).
    var isNew = false
    init(_ card: TalkCard, _ said: PRText.Talk.Said) { what = .said(card, said) }
    init(_ talk: PRText.Talk) { what = .talk(talk) }

    var id: String {
        switch what {
        case .said(let card, _): card.id
        case .talk(let talk): talk.id
        }
    }

    var conversation: NodeID? {
        if case .talk(let talk) = what { talk.conversation } else { nil }
    }

    var fold: TalkFold { conversation.map(TalkFold.talk) ?? .words(id) }

    // On GitHub. One you've ticked stays where it is until that has gone.
    var isResolved: Bool { if case .talk(let talk) = what { talk.isResolved } else { false } }

    // How many comments are in it.
    var count: Int { if case .talk(let talk) = what { max(1, talk.said.count) } else { 1 } }
}

// The cards that are drawn once this many comments are, from the top. A folded one is a line.
struct DrawnItems {
    private(set) var items: ArraySlice<TalkItem>
    var isAll: Bool { items.count == all }
    private let all: Int

    init(_ all: [TalkItem], most: Int, isFolded: (TalkItem) -> Bool) {
        var (left, end) = (most, 0)
        while end < all.count, left > 0 {
            left -= isFolded(all[end]) ? 1 : all[end].count
            end += 1
        }
        (items, self.all) = (all[..<end], all.count)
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

    // In the order they're drawn in, without the resolved ones until you ask for them. What a
    // review says is a card when it says something. One that only approves isn't, as Overview has
    // who approved.
    func talkItems(_ cards: [TalkCard], _ agents: AgentCards) -> [TalkItem] {
        let isOwn = row?.isYours == true
        // GitHub doesn't say which one a comment on the whole answers, so yours answers all before
        // it.
        let yours = isOwn ? facts.talk?.value?.comments.filter { isYou($0.author.login) } : nil
        let answered = yours?.map(\.createdAt).max()
        let items = cards.flatMap { card in
            let item = NodeID(card.id)
            // Huginn can have something about it all the same.
            let hasMore = item.map { agents.about[$0] != nil || agents.fixes[$0] != nil } == true
            let said = card.said.flatMap { said in
                card.kind == .comment || !said.text.isEmpty || hasMore
                    ? TalkItem(card, said) : nil
            }
            return [said].compactMap(\.self)
                + card.talks.filter { shows($0, agents) }.map { TalkItem($0) }
        }.map { item in
            var item = item
            item.isNew = isNew(item, isOwn: isOwn, answered: answered)
            return item
        }
        return talkFolds.order(items, isTyping: isTyping(agents))
    }

    // A box is open here, of yours or for the agent, and nothing may move it.
    private func isTyping(_ agents: AgentCards) -> Bool {
        if writing.answers.hasBox || sent.hasOpenBox { return true }
        guard let typed = questions.typed, typed.cardIn == nil, let item = typed.id.item else {
            return false
        }
        return agents.about[item].map { !$0.phase.isSettled } ?? false
    }

    func staysOpen(_ item: TalkItem, _ agents: AgentCards) -> Bool {
        NodeID(item.id).map { staysOpen($0, agents) } ?? false
    }

    func isFolded(_ item: TalkItem, _ agents: AgentCards) -> Bool {
        let isFolded = talkFolds.isFolded(
            item.fold, isNew: item.isNew, isTyping: isTyping(agents))
        return isFolded && !staysOpen(item, agents)
    }

    func isYou(_ login: String) -> Bool { login.lowercased() == viewer.lowercased() }

    // In your own pull request that's each one somebody else spoke last in, and in another's only
    // the ones you're in. A bot that says something after them hasn't answered for you.
    private func isNew(_ item: TalkItem, isOwn: Bool, answered: Date?) -> Bool {
        switch item.what {
        case .talk(let talk):
            guard !talk.isResolved, let last = talk.said.last(where: { !$0.isBot }),
                !isYou(last.author)
            else { return false }
            return isOwn || talk.said.contains { isYou($0.author) }
        case .said(let card, let said):
            if card.kind == .review(.approved) || card.kind == .review(.dismissed) { return false }
            guard isOwn, !said.isBot, !isYou(said.author), !said.text.isEmpty else { return false }
            return said.at > answered ?? .distantPast
        }
    }

    // The conversations you see, from the top.
    var talkOrder: [NodeID] {
        talkItems(talkCards, agentCards).compactMap(\.conversation)
    }

    // Feedback has the keys, and conversations to go to.
    var stepsTalks: Bool {
        pr != nil && section == .feedback && !showsTable && !isPageOpen && !talkOrder.isEmpty
    }

    // J and K in Feedback. The one they go to opens, as there's nothing to read in a line.
    package func stepTalk(_ step: Int) {
        let order = talkOrder
        guard !order.isEmpty else { return }
        let now = talkFolds.current.flatMap(order.firstIndex)
        let next = now.map { min(max(0, $0 + step), order.count - 1) } ?? 0
        talkFolds.fold(.talk(order[next]), false)
        talkFolds.go(to: order[next])
    }

    // Opens a row of Overview, or folds it again.
    func fold(_ part: TalkFold) {
        talkFolds.start(pr)
        talkFolds.fold(part, !talkFolds.isFolded(part, usually: true))
    }

    // Opens it, with the resolved ones when it's one of those, so it can be scrolled to.
    func reveal(_ id: String) {
        talkFolds.start(pr)
        talkFolds.drawAll()
        guard
            let card = talkCards.first(where: { card in
                card.id == id || card.talks.contains { $0.id == id }
            })
        else { return }
        guard let talk = card.talks.first(where: { $0.id == id }), let id = talk.conversation
        else { return talkFolds.fold(.words(card.id), false) }
        if !shows(talk, agentCards) { talkFolds.showsAll = true }
        talkFolds.fold(.talk(id), false)
    }
}
