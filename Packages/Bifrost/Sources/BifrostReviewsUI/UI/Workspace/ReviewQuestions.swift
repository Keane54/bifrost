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
    // It's the one in Huginn's card that does, and not the one in its conversation.
    private var isFocusInCard = false
    // The one you're typing an answer to, and the tab when that's in Huginn's card. It's only set
    // when it's another one, as whatever reads it would be drawn again with every letter.
    private(set) var typed: Typed?
    // A test waits for it.
    @ObservationIgnored package private(set) var sending: Task<Void, Never>?

    struct Typed: Equatable {
        var id: CardID
        var cardIn: ReviewSection?
    }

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

    // The ones of these that have their box in Feedback.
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
    package func type(_ card: ProposalCard, _ text: String) { type(card, text, cardIn: nil) }
    func type(_ card: ProposalCard, _ text: String, cardIn: ReviewSection?) {
        proposals.flow?.setDraft(card.id, text)
        let new = Typed(id: card.id, cardIn: cardIn)
        if typed != new { typed = new }
    }
    // It keeps its box in Huginn's card while something else comes in.
    var typedInCard: CardID? { typed.flatMap { $0.cardIn == nil ? nil : $0.id } }

    package func canSend(_ card: ProposalCard) -> Bool {
        [.send, .somethingElse, .askForChanges].contains { can($0, card) }
            && !text(card).trimmed().isEmpty
    }

    package func ask(_ id: CardID) { ask(id, inCard: false) }
    func ask(_ id: CardID, inCard: Bool) { (focus, isFocusInCard) = (id, inCard) }
    func wantsFocus(_ id: CardID, inCard: Bool) -> Bool { focus == id && isFocusInCard == inCard }
    package func tookFocus(_ id: CardID) { if focus == id { focus = nil } }
    // Another pull request is open. What was done with before then doesn't have to be said again.
    func opened() {
        focus = nil
        typed = nil
        diffs = [:]
        old = Set(proposals.cards.filter(\.phase.isOver).map(Past.init))
    }

    // MARK: - Your answer

    package func pick(_ index: Int, _ card: ProposalCard) {
        if can(.pick, card) { run { await $0.pick(card.id, index: index) } }
    }

    package func somethingElse(_ card: ProposalCard) { somethingElse(card, inCard: false) }
    func somethingElse(_ card: ProposalCard, inCard: Bool) {
        guard can(.somethingElse, card) else { return }
        proposals.flow?.somethingElse(card.id)
        ask(card.id, inCard: inCard)
    }

    package func cancel(_ card: ProposalCard) {
        typed = nil
        proposals.flow?.cancel(card.id)
    }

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
        ask(card.id)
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
    // It has a page of its own (ReviewFixes), and everything else has a box in Feedback.
    var isFix: Bool { !asks && tag != .reply && tag != .ticket }
}

extension CardPhase {
    // Nothing comes after it.
    var isOver: Bool {
        if case .done = self { true } else { isGone }
    }
}

extension CardID {
    // What Feedback scrolls to: the conversation or the comment it's about.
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
        let strays = Set(strays.map(\.id))
        let places = talkItems(talkCards, agentCards).map(\.id)
        return open.min { place($0.id, strays, places) < place($1.id, strays, places) }?.id
    }

    private func place(_ id: CardID, _ strays: Set<CardID>, _ places: [String]) -> Int {
        strays.contains(id) ? -1 : places.firstIndex(of: id.place) ?? places.count
    }

    // Feedback unfolds the card it's in and gives it the keyboard.
    package func answer() {
        if nextQuestion != nil { showInFeedback(.questions) }
    }

    // The same for the one Huginn's card is about, from the card.
    func answer(_ id: CardID) {
        questions.ask(id)
        showInFeedback(.held(id))
    }

    // What the agent has for you, from a row or an alert in the main window: the first question or
    // reply, or else the first fix, or else what nobody needs any more.
    func showProposals() {
        if !questions.open.isEmpty || !questions.held.isEmpty {
            showInFeedback(.proposals)
        } else if let fix = fixes.next {
            section = .feedback
            open(fix: fix.id)
        } else if !questions.unused.isEmpty || !fixes.unused.isEmpty {
            showInFeedback(.unused)
        }
    }

    // Where Feedback goes now, once it has anything to go to. Going to what the agent has never
    // takes the keyboard, as a Return you typed for something else could send an answer.
    var goal: ReviewGoal? {
        guard facts.isRead else { return nil }
        let next: CardID?
        switch wanted {
        case .proposals:
            next = nextQuestion ?? first(questions.held)
            if next == nil { return nil }
        case .questions: next = nextQuestion
        case .held(let id): next = id
        default: return wanted
        }
        return wanted == .proposals ? next.map(ReviewGoal.held) : wanted
    }

    func showInFeedback(_ goal: ReviewGoal) {
        wantsTable = false
        closePage()
        section = .feedback
        wanted = goal
    }

    // Goes to an item of the sheet of Apply all, with a line around it so you see which it is.
    func show(card id: CardID) {
        showInFeedback(.held(id))
        marked = id
    }

    // The question that's answered in Huginn's card on that tab. On Feedback one about a
    // conversation is answered there, so there's one box for it. Until that has been read nobody
    // knows where it is, and one you've begun to type in stays.
    func question(_ need: AgentWork.Need?, in section: ReviewSection) -> ProposalCard? {
        guard case .question(let id)? = need?.inside,
            let card = questions.open.first(where: { $0.id == id })
        else { return nil }
        if section != .feedback || questions.typed == .init(id: id, cardIn: .feedback) {
            return card
        }
        guard let item = id.item else { return card }
        return facts.talk == nil || talkPlaces.contains(item.text) ? nil : card
    }

    // The one that's in the card on Feedback.
    var cardQuestion: CardID? { question(agentWork?.needsYou, in: .feedback)?.id }

    // Where Feedback has it: with its conversation, or in Huginn's card when it's a fix or the one
    // question and has none, or in a box under that.
    func place(of id: CardID) -> String {
        guard !talkPlaces.contains(id.place) else { return id.box }
        return id == cardQuestion || fixes.all.contains { $0.id == id } ? HuginnCard.place : id.box
    }
}
