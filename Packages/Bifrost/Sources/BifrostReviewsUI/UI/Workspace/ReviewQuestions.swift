// What the agent asks about the open pull request and what it has ready to be posted, with your
// answers (docs/behaviour/review-window.md, "Answering Huginn" and "A reply that's ready").
// They're cards of the pull request's proposals (PageProposals), so there's one way to answer and
// to post, and what you've half typed is still there when you come back to a pull request.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewQuestions {
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let proposals: PageProposals
    @ObservationIgnored private let facts: PRFacts
    // The ones that were done with before you opened this pull request again.
    private var old: Set<Past> = []
    // Making one takes a while, and the page asks each time it's drawn.
    @ObservationIgnored private var diffs: [String: [String: [TextPiece]?]] = [:]
    // The question whose first choice, or whose box, takes the keyboard as soon as it's there.
    package private(set) var focus: CardID?
    // A test waits for it.
    @ObservationIgnored package private(set) var sending: Task<Void, Never>?

    // One proposal of an item, as a later round can bring another.
    private struct Past: Hashable {
        var id: CardID
        var at: Date?

        init(_ card: ProposalCard) { (id, at) = (card.id, card.at) }
    }

    init(links: ReviewPageLinks, proposals: PageProposals, facts: PRFacts) {
        self.links = links
        self.proposals = proposals
        self.facts = facts
    }

    package var cards: [ProposalCard] { boxes(proposals.cards) }

    // The ones of these that have their box in Overview.
    func boxes(_ cards: [ProposalCard]) -> [ProposalCard] {
        cards.filter { card in
            !card.isQuiet && !card.isFix && !(card.phase.isOver && old.contains(Past(card)))
        }
    }

    // The ones whose conversation was resolved on GitHub, so they wait for nobody.
    package var unused: [ProposalCard] {
        proposals.cards.filter { $0.isQuiet && !$0.isFix && !$0.phase.isOver }
    }

    // The questions, with the ones you've answered until the agent is done with them.
    package var all: [ProposalCard] { cards.filter(\.asks) }
    package var open: [ProposalCard] { all.filter { !$0.phase.isSettled } }
    // The replies and the ticket edits that wait for you.
    package var held: [ProposalCard] { cards.filter { !$0.asks && !$0.phase.isSettled } }

    // An answer starts the agent, which not every build can.
    package func can(_ action: CardAction, _ card: ProposalCard) -> Bool {
        !links.readsOnly && card.actions.contains(action)
    }

    // MARK: - The box

    package func hasBox(_ card: ProposalCard) -> Bool {
        switch card.tag {
        case .question, .ci: card.step == nil
        default: proposals.flow?.asking.contains(card.id) == true
        }
    }

    package func text(_ card: ProposalCard) -> String { proposals.flow?.draft(card.id) ?? "" }
    package func type(_ card: ProposalCard, _ text: String) {
        proposals.flow?.setDraft(card.id, text)
    }

    package func canSend(_ card: ProposalCard) -> Bool {
        [.send, .somethingElse, .askForChanges].contains { can($0, card) }
            && !text(card).trimmed().isEmpty
    }

    package func ask(_ id: CardID) { focus = id }
    package func tookFocus(_ id: CardID) { if focus == id { focus = nil } }
    // Another pull request is open. What was done with before then doesn't have to be said again.
    func opened() {
        focus = nil
        diffs = [:]
        old = Set(proposals.cards.filter(\.phase.isOver).map(Past.init))
    }

    // MARK: - Your answer

    package func pick(_ index: Int, _ card: ProposalCard) {
        if can(.pick, card) { run { await $0.pick(card.id, index: index) } }
    }

    package func somethingElse(_ card: ProposalCard) {
        guard can(.somethingElse, card) else { return }
        proposals.flow?.somethingElse(card.id)
        focus = card.id
    }

    package func cancel(_ card: ProposalCard) { proposals.flow?.cancel(card.id) }

    package func send(_ card: ProposalCard) {
        if canSend(card) { run { await $0.send(card.id) } }
    }

    package func tryAgain(_ card: ProposalCard) {
        if can(.tryAgain, card) { run { await $0.tryAgain(card.id) } }
    }

    package func handleMyself(_ card: ProposalCard) {
        if can(.handleMyself, card) { run { await $0.handleMyself(card.id) } }
    }

    // It counts again, and still only your own click on Apply sends it.
    package func bringBack(_ card: ProposalCard) {
        if can(.bringBack, card) { run { await $0.bringBack(card.id) } }
    }

    // The same as Discard, for one nobody waits for.
    package func clear(_ card: ProposalCard) {
        if can(.clear, card) { run { await $0.handleMyself(card.id) } }
    }

    // MARK: - What's ready to be posted

    // It goes to GitHub, and only on your own click.
    package func canApply(_ card: ProposalCard) -> Bool {
        links.sendsFixes && can(.apply, card)
    }

    // Through the flow, so two clicks can't both post it. The card goes along as you saw it, and so
    // do the names it said would be asked.
    package func apply(_ card: ProposalCard, click: UserClick) {
        guard canApply(card) else { return }
        let asking = asksAgain(card)
        run { [facts] flow in
            await flow.apply(card.id, shown: card, asking: asking)
            // The reply is in the conversation now.
            if flow.card(card.id)?.phase.isOver == true, facts.pr == flow.pr { facts.read() }
        }
    }

    // Who gets asked for another review once it's posted. nil while nobody knows.
    package func asksAgain(_ card: ProposalCard) -> [String]? {
        guard let item = card.id.item else { return nil }
        return proposals.asked { $0.asksAgain(afterReplyTo: item, $1, viewer: $2) }
    }

    // The reply as GitHub gets it. One outside a conversation quotes the comment it's about.
    package func posted(_ reply: String, _ card: ProposalCard) -> String {
        guard card.isComment else { return ReplyText.posted(reply, quoting: nil) }
        let asked = card.id.item.flatMap { facts.talk?.value?.request(of: $0)?.comment.body }
        return ReplyText.posted(reply, quoting: asked ?? card.quote ?? "")
    }

    // The new text of a ticket with what goes and what comes in. nil: it's too long for that.
    package func pieces(_ texts: TicketTexts) -> [TextPiece]? {
        if let known = diffs[texts.current]?[texts.new] { return known }
        let made = TextDiff.pieces(texts.current, texts.new)
        diffs[texts.current, default: [:]][texts.new] = made
        return made
    }

    package func revise(_ card: ProposalCard) {
        guard can(.askForChanges, card) else { return }
        proposals.flow?.askForChanges(card.id)
        focus = card.id
    }

    package func redo(_ card: ProposalCard) {
        if can(.redo, card) { run { await $0.redo(card.id) } }
    }

    private func run(_ work: @escaping @MainActor (ProposalsFlow) async -> Void) {
        guard let flow = proposals.flow else { return }
        sending = Task { await work(flow) }
    }
}

extension ProposalCard {
    // It wants an answer from you.
    var asks: Bool { [.choice, .question, .ci].contains(tag) }
    // It has a page of its own (ReviewFixes), and everything else has a box in Overview.
    var isFix: Bool { !asks && tag != .reply && tag != .ticket }
}

extension CardPhase {
    // Nothing comes after it.
    var isOver: Bool {
        if case .done = self { true } else { isGone }
    }
}

extension CardID {
    // What Overview scrolls to: the conversation or the comment it's about.
    var place: String { item?.text ?? "question:checks" }
    // Its own box in there.
    var box: String { "box:\(place)" }
}

extension ReviewPage {
    // The ones about something that has no card in the conversations, such as the checks. Before
    // those have been read nobody knows about a comment.
    var strays: [ProposalCard] {
        let all = questions.cards
        guard !all.isEmpty else { return [] }
        let cards = facts.talk == nil ? nil : Set(talkPlaces)
        return all.filter { card in
            guard case .item(let item) = card.id else { return true }
            return cards.map { !$0.contains(item.text) } ?? false
        }
    }
    var strayQuestions: [ProposalCard] { strays.filter(\.asks) }

    var talkPlaces: [String] { talkCards.flatMap { [$0.id] + $0.talks.map(\.id) } }

    // The first question that's still open, from the top of the page.
    var nextQuestion: CardID? { first(questions.open) }

    // The first reply or ticket edit that waits for you.
    func nextHeld(_ tag: CardTag) -> CardID? { first(questions.held.filter { $0.tag == tag }) }

    private func first(_ open: [ProposalCard]) -> CardID? {
        guard open.count > 1 else { return open.first?.id }
        let (strays, places) = (Set(strays.map(\.id)), talkPlaces)
        return open.min { place($0.id, strays, places) < place($1.id, strays, places) }?.id
    }

    private func place(_ id: CardID, _ strays: Set<CardID>, _ places: [String]) -> Int {
        strays.contains(id) ? -1 : places.firstIndex(of: id.place) ?? places.count
    }

    // Overview unfolds the card it's in and gives it the keyboard.
    package func answer() {
        if nextQuestion != nil { showInOverview(.questions) }
    }

    // What the agent has for you, from a row or an alert in the main window: the first question or
    // reply, or else the first fix, or else what nobody needs any more.
    func showProposals() {
        if !questions.open.isEmpty || !questions.held.isEmpty {
            showInOverview(.proposals)
        } else if let fix = fixes.waiting.first {
            section = .overview
            open(fix: fix.id)
        } else if !questions.unused.isEmpty || !fixes.unused.isEmpty {
            showInOverview(.unused)
        }
    }

    // Where Overview goes now. Which question or reply comes first depends on the conversations, so
    // that waits until they've been read. It never takes the keyboard, as a Return you typed for
    // something else could send an answer.
    var goal: OverviewPoint.Goal? {
        guard wanted == .proposals else { return wanted }
        guard let next = nextQuestion ?? first(questions.held) else { return nil }
        return next.item != nil && facts.talk == nil ? nil : .held(next)
    }

    func showInOverview(_ goal: OverviewPoint.Goal) {
        wantsTable = false
        closePage()
        section = .overview
        wanted = goal
    }

    // Goes to an item of the sheet of Apply all, with a line around it so you see which it is.
    func show(card id: CardID) {
        showInOverview(.held(id))
        marked = id
    }

    // Where Overview has it: in a box of its own, or in a point when it's a fix and what it's for
    // isn't among the conversations.
    func place(of id: CardID) -> String {
        guard fixes.all.contains(where: { $0.id == id }), !talkPlaces.contains(id.place) else {
            return id.box
        }
        return points.first { $0.has(fix: id) }?.id ?? id.box
    }
}
