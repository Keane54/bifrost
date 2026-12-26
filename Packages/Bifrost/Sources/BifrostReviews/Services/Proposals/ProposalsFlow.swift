// The agent's proposals for one PR of the user (docs/behaviour/reviews.md, "Huginn's
// proposals"): the cards (ProposalCards) with what only the flow knows on top, and the clicks on
// them.
// - Apply and resolve, and Apply all, go to ReviewRounds.applyProposals. A card shows applying
//   while its Apply runs, then what went, and a done card stays as long as the flow does, although
//   the store dropped its question. An Apply that didn't go says why on the card and leaves its
//   buttons, and a card whose proposal left the store before its Apply could go stays to say so.
// - Revise and Redo go back to the session in a rework round (ReviewRounds.rework), except Redo on
//   a ticket edit, which only has the ticket read again (redoTicket), and Revise on a held CI fix,
//   which goes to a CI round as the answer to a CI question. A pick, Something else and a question
//   card's answer go through answerQuestions, and the CI card's through answerCI. The card then
//   says it's on its way for as long as the round that takes it waits or runs, and a round that
//   failed or was called off leaves none that says so. One that couldn't go says so and keeps its
//   text. A new flow starts when Reviews was off for a moment, and a question that was answered
//   before that says it's on its way there too.
// - A change card's patch comes from the clone, once for each held commit (loadPatches), and
//   whether it can show is checked off the main actor, since a patch can be megabytes. Apply only
//   goes once it can, whatever its size, and a held commit git can't hand over any more goes out of
//   date in the store, as Apply would make it, so Redo works on it.
// - A busy card, one that a click on it is on its way for, shows no buttons and stays out of Apply
//   all. A card the rounds can't take an answer for now, because an Apply or the running round
//   holds it (ProposalRules.takesAnswer), only keeps Apply, which goes on with a kept Apply. The
//   text typed in a box is saved with the PR's draft (SavedReview.answers) and belongs to the
//   question it was typed for, so it's there after a restart and never in the box of a later
//   question.
import BifrostFoundation
import Foundation
import Observation

// What the flow reaches outside the store, all for the flow's PR. The app joins them to the
// rounds, the board, the gh login's scopes and the clone, and a test gives fakes.
package struct ProposalsLinks {
    // ReviewRounds.applyProposals, with the items in card order, the people the user confirmed and
    // what hears how each one ended while the others still go.
    package var apply:
        @MainActor ([NodeID], [String]?, @escaping @MainActor ([NodeID: ApplyEnd]) -> Void) async ->
            [NodeID: ApplyEnd]
    // ReviewRounds.rework: the notes of Revise, or nil for Redo.
    package var rework: @MainActor (NodeID, String?) async -> Bool
    // ReviewRounds.redoTicket.
    package var redoTicket: @MainActor (NodeID) async -> Bool
    // ReviewRounds.answerQuestions.
    package var answer: @MainActor ([NodeID: QuestionAnswer]) async -> Bool
    // ReviewRounds.answerCI.
    package var answerCI: @MainActor (QuestionAnswer) async -> Bool
    // ReviewRounds.retryCI. No by default.
    package var retryCI: @MainActor () async -> Bool
    // ReviewRounds.ciQuestion.
    package var ciQuestion: @MainActor () -> OpenCIQuestion?
    // ReviewRounds.applying: the items an Apply covers while it runs, one this flow didn't
    // start included.
    package var applying: @MainActor () -> Set<NodeID>
    // ReviewRounds.lacksWorkflowScope.
    package var lacksWorkflowScope: @MainActor () -> Bool
    // The ticket board's name and fields now.
    package var board: @MainActor () -> BoardFacts
    // HeldChanges.patch in the PR's clone.
    package var patch: @MainActor (HeldChange) async -> PatchRead
    // ReviewRounds.resolvedThreads: the threads that are resolved on GitHub, whose cards only keep
    // Apply and Dismiss. None by default.
    package var resolved: @MainActor () -> Set<NodeID>
    // ReviewRounds.answeredThreads: the threads the user has answered on GitHub since their round.
    // None by default.
    package var answered: @MainActor () -> Set<NodeID>
    // A line for the Event log, for an Apply on a card whose proposal has gone. The rounds log
    // the Applies they refuse themselves. Nothing by default.
    package var eventLine: @MainActor (String) -> Void

    package init(
        apply: @escaping @MainActor (
            [NodeID], [String]?, @escaping @MainActor ([NodeID: ApplyEnd]) -> Void
        ) async -> [NodeID: ApplyEnd],
        rework: @escaping @MainActor (NodeID, String?) async -> Bool,
        redoTicket: @escaping @MainActor (NodeID) async -> Bool,
        answer: @escaping @MainActor ([NodeID: QuestionAnswer]) async -> Bool,
        answerCI: @escaping @MainActor (QuestionAnswer) async -> Bool,
        ciQuestion: @escaping @MainActor () -> OpenCIQuestion?,
        applying: @escaping @MainActor () -> Set<NodeID>,
        lacksWorkflowScope: @escaping @MainActor () -> Bool,
        board: @escaping @MainActor () -> BoardFacts,
        patch: @escaping @MainActor (HeldChange) async -> PatchRead,
        resolved: @escaping @MainActor () -> Set<NodeID> = { [] },
        answered: @escaping @MainActor () -> Set<NodeID> = { [] },
        retryCI: @escaping @MainActor () async -> Bool = { false },
        eventLine: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.apply = apply
        self.rework = rework
        self.redoTicket = redoTicket
        self.answer = answer
        self.answerCI = answerCI
        self.ciQuestion = ciQuestion
        self.applying = applying
        self.lacksWorkflowScope = lacksWorkflowScope
        self.board = board
        self.patch = patch
        self.resolved = resolved
        self.answered = answered
        self.retryCI = retryCI
        self.eventLine = eventLine
    }
}

@MainActor
@Observable
package final class ProposalsFlow {
    package let pr: PRKey
    // The cards whose text box is open: Revise, or Something else on a choice. One with a text from
    // the last time starts open.
    package private(set) var asking: Set<CardID> = []
    // The patch of each held change as the clone gave it. A missing key is still loading.
    package private(set) var patches: [CommitID: PatchRead] = [:]
    // The held commits whose patch can show (HeldPatch.canShow). Only those can be applied.
    private var showable: Set<CommitID> = []

    // What the flow knows of a card after a click: the phase, and the card and question at the
    // click, which a card the store no longer shows keeps.
    private struct Mark {
        var phase: CardPhase
        var card: ProposalCard
        var question: Question?
        // The CI question that was answered, for the CI card.
        var ci: CIQuestion?
    }

    // What you sent with Revise, and what the agent said about the proposal that came back.
    private struct Turn {
        var asked: String
        // The question it was about. The next one has the answer.
        var at: Date
        var answer: String?
    }

    // One of the two saying something.
    package struct Said: Sendable, Equatable {
        package let isAgent: Bool
        package let text: String
    }

    private var marks: [CardID: Mark] = [:]
    // The cards that a click runs on now, and the items its Applies cover.
    private var busy: Set<CardID> = []
    private var applyingItems: Set<NodeID> = []
    // The ones of those whose own Apply is over, while the rest of the same click still goes.
    private var endedItems: Set<NodeID> = []
    // What you and the agent have said about a proposal since the flow began, oldest first.
    private var turns: [CardID: [Turn]] = [:]
    @ObservationIgnored private var loading: Set<CommitID> = []
    @ObservationIgnored private let store: ReviewsStore
    @ObservationIgnored private let links: ProposalsLinks

    package init(pr: PRKey, store: ReviewsStore, links: ProposalsLinks) {
        self.pr = pr
        self.store = store
        self.links = links
        for answer in store.files[pr].answers where !answer.isNothing {
            let id = answer.question.card
            guard let item = id.item, asked(id) == answer.question,
                store.state.prs[pr]?.questions[item]?.ask.isProposal == true
            else { continue }
            asking.insert(id)
        }
    }

    // MARK: - The cards

    // False once Reviews was turned off. It needs a new flow after that.
    package var isOpen: Bool { store.isOpen }

    // Whether a fix of your draft, by its owner, could still be pushed.
    package func holdsFix(_ owner: NodeID) -> Bool {
        store.state.prs[pr]?.heldChange(of: owner) != nil
    }

    // Who an Apply of the change would ask for a new review, by login.
    package func asksAgain(
        after change: HeldChange, _ full: FullPR, viewer: String
    ) -> [String] {
        ReviewerRules.reviewersToAsk(after: change, full, of: pr, viewer: viewer, in: store.state)
            .map(\.login)
    }

    // The same for all of these items together, one Apply after the other.
    package func asksAgain(
        afterAll items: [NodeID], _ full: FullPR, viewer: String
    ) -> [String] {
        ReviewerRules.reviewersToAsk(afterAll: items, full, of: pr, viewer: viewer, in: store.state)
            .map(\.login)
    }

    // The same for an Apply of the reply that's held for the item.
    package func asksAgain(
        afterReplyTo item: NodeID, _ full: FullPR, viewer: String
    ) -> [String] {
        ReviewerRules.reviewersToAsk(
            afterReplyTo: item, full, of: pr, viewer: viewer, in: store.state
        ).map(\.login)
    }

    // The CI card first, then the comment cards, oldest first: each unanswered or quiet question of
    // the store, a card waiting on its round, and a card whose Apply went. Reviews that's off has
    // none.
    package var cards: [ProposalCard] {
        guard store.isOpen else { return [] }
        let prState = store.state.prs[pr] ?? PRState()
        var cards: [ProposalCard] = []
        if let ci = links.ciQuestion() {
            var card = ProposalCards.card(ci: ci)
            card.busy = busy.contains(.ci)
            if let mark = marks[.ci], mark.ci == ci.question, case .blocked = mark.phase {
                card.phase = mark.phase
            }
            cards.append(card)
        } else if let stored = prState.ci?.question, stored.answer != nil, isDue(.ci, prState) {
            if let mark = marks[.ci], let asked = mark.ci, stored.head == asked.head,
                stored.at == asked.at
            {
                cards.append(mark.card)
            } else {
                let card = ProposalCards.card(
                    ci: OpenCIQuestion(question: stored, failedJobs: stored.jobs))
                cards.append(settled(card, .working))
            }
        }
        let board = links.board()
        let lacksScope = links.lacksWorkflowScope()
        let applying = applyingItems.union(links.applying()).subtracting(endedItems)
        // An unfinished submission has these, so the card says where its fix is and nothing more.
        let submitted = prState.items(holding: store.files[pr].held.fixes)
        let (resolved, answered) = (links.resolved(), links.answered())
        var items: [(at: Date, id: String, card: ProposalCard)] = []
        for (id, question) in prState.questions {
            let mark = marks[.item(id)]
            if question.answer == nil || question.isQuiet {
                var card = ProposalCards.card(
                    id, question, board: board, lacksWorkflowScope: lacksScope)
                if case .change(let held) = question.ask {
                    card = ProposalCards.showing(
                        card, patch: patches[held.commit],
                        shows: showable.contains(held.commit))
                }
                if applying.contains(id) {
                    card.phase = .applying
                    card.canApply = false
                } else if let mark, mark.question == question, !mark.phase.isGone {
                    card.phase = mark.phase
                    if mark.phase.isSettled { card.canApply = false }
                }
                if submitted.contains(id) {
                    card.phase = .blocked(ProposalTexts.notNow(.inSubmission))
                    card.canApply = false
                }
                card.busy = busy.contains(.item(id))
                let taken = applying.union(submitted)
                card.takesAnswer = ProposalRules.takesAnswer(id, in: prState, applying: taken)
                card.canClear = ProposalRules.canClear(id, in: prState, applying: taken)
                card.resolved = resolved.contains(id)
                if card.note == nil, answered.contains(id) { card.note = ProposalTexts.youReplied }
                if card.note == card.phase.text { card.note = nil }
                items.append((question.at, id.text, card))
            } else if !isDue(.request, prState) {
                continue
            } else if let mark, mark.phase == .reworking || mark.phase == .working {
                items.append((question.at, id.text, mark.card))
            } else if question.ask.onlyAsks {
                let card = ProposalCards.card(
                    id, question, board: board, lacksWorkflowScope: lacksScope)
                items.append((question.at, id.text, settled(card, .working)))
            }
        }
        for (cardID, mark) in marks {
            guard let item = cardID.item, let at = mark.card.at else { continue }
            // A done card stays once the store dropped its question, and a gone one while the
            // store has no open question for it.
            switch mark.phase {
            case .done: guard prState.questions[item] == nil else { continue }
            case .gone, .lost: guard !Self.isOpen(item, prState) else { continue }
            default: continue
            }
            items.append((at, item.text, mark.card))
        }
        items.sort { ($0.at, $0.id) < ($1.at, $1.id) }
        return cards + items.map(\.card)
    }

    package func card(_ id: CardID) -> ProposalCard? {
        cards.first { $0.id == id }
    }

    // What your last click on the card came to, which is still known once Reviews has stopped.
    package func phase(of id: CardID) -> CardPhase? { marks[id]?.phase }

    // The round that takes an answer waits or runs. It's in the queue from the save that has the
    // answer, and it goes in the save that has what came of it.
    private func isDue(_ kind: PRSessionKind, _ prState: PRState) -> Bool {
        prState.round?.kind == kind
            || store.state.queue.contains { $0.pr == pr && $0.kind == kind }
    }

    // What Apply all can apply, in card order: what's ready as it is (ProposalRules.applicable),
    // each with the other cards of the same change, as one Apply goes for all of those. Every one
    // of them has Apply on now, so a busy card keeps its change out, and so does one the user has
    // answered on GitHub or a fix that's in the draft already.
    package var applyAllGroups: [[NodeID]] {
        let ready = Set(cards.filter { $0.actions.contains(.apply) }.compactMap(\.id.item))
            .subtracting(links.answered())
        guard !ready.isEmpty, let prState = store.state.prs[pr] else { return [] }
        let drafted = prState.items(holding: Set(store.files[pr].draft.fixes.map(\.id)))
        return ProposalRules.applicableGroups(prState, canEdit: links.board().canEdit)
            .filter { ready.subtracting(drafted).isSuperset(of: $0) }
    }

    // The first of each, which is the one that's sent.
    package var applyAllItems: [NodeID] { applyAllGroups.compactMap(\.first) }

    // The cards Apply all covers, which "Apply all (<n>)" counts.
    package var applyAllCount: Int { applyAllGroups.reduce(0) { $0 + $1.count } }

    // Apply all shows from two cards.
    package var showsApplyAll: Bool { applyAllCount >= 2 }

    // The question behind a card, which says whether a proposal is still the one you looked at.
    package func question(_ item: NodeID) -> Question? { store.state.prs[pr]?.questions[item] }

    // The question that the card shows now.
    private func asked(_ id: CardID) -> AskedQuestion? {
        guard let item = id.item else {
            return (links.ciQuestion()?.question).map(AskedQuestion.init)
        }
        return store.state.prs[pr]?.questions[item].map { AskedQuestion(item, $0) }
    }

    // The text typed in each card's box, which only counts for the question it was typed for, so a
    // later one starts with an empty box. A CI question that comes after a round that failed or was
    // stopped starts with the answer that round took, until the user changes it.
    package var drafts: [CardID: String] {
        var drafts: [CardID: String] = [:]
        let question = links.ciQuestion()?.question
        for answer in store.files[pr].answers {
            let id = answer.question.card
            let now = id == .ci ? question.map(AskedQuestion.init) : asked(id)
            if now == answer.question { drafts[id] = answer.text }
        }
        if drafts[.ci] == nil, question?.step == nil {
            drafts[.ci] = question?.answered?.answer
        }
        return drafts
    }

    package func draft(_ id: CardID) -> String { drafts[id] ?? "" }

    // The text of a card's box, saved as the user types. One that's too long to send stays whole,
    // and its card says so at Send. An empty one goes, unless the box would start with the answer
    // of an earlier round again.
    package func setDraft(_ id: CardID, _ text: String) {
        guard let question = asked(id) else { return }
        let startsFull = id == .ci && links.ciQuestion()?.question.answered != nil
        guard !text.isEmpty || startsFull else { return dropDraft(id) }
        store.type(pr) { $0.keepAnswer(text, to: question) }
    }

    private func dropDraft(_ id: CardID) {
        guard store.files[pr].answers.contains(where: { $0.question.card == id }) else { return }
        store.type(pr) { $0.dropAnswer(on: id) }
    }

    // MARK: - Your words in a reply

    // What you're typing over the reply and haven't saved. nil: nothing.
    package func typedReply(_ id: CardID) -> String? {
        guard let question = asked(id) else { return nil }
        return store.files[pr].replies.first { $0.question == question }?.text
    }

    // Saved as you type, like the text of a box.
    package func typeReply(_ id: CardID, _ text: String) {
        guard let question = asked(id) else { return }
        store.type(pr) { $0.keepReply(text.cut(utf16: RequestResult.maxReply), to: question) }
    }

    package func dropReply(_ id: CardID) {
        guard store.files[pr].replies.contains(where: { $0.question.card == id }) else { return }
        store.type(pr) { $0.dropReply(on: id) }
    }

    package func canEditReply(_ card: ProposalCard) -> Bool {
        card.ask?.reply != nil && !card.isQuiet && card.canApply && card.takesAnswer
            && !card.busy && !card.phase.isSettled
            && card.id.item.flatMap(question)?.sentFrom == nil
    }

    // The reply gets your words, on every place that shows it, and an Apply posts those. It's still
    // only sent on your own click. shown: the question the text was typed for. False: it's another
    // one by now or it can't change, and what you typed stays.
    package func saveReply(_ id: CardID, _ text: String, shown: Question) async -> Bool {
        guard let item = id.item, let card = card(id), canEditReply(card) else { return false }
        let applying = applyingItems.union(links.applying())
        var isSaved = false
        await store.update { [pr] state in
            isSaved =
                state.prs[pr]?.edit(item, reply: text, shown: shown, applying: applying) == true
        }
        if isSaved { dropReply(id) }
        return isSaved
    }

    // MARK: - What's been said about one

    // Your notes and what the agent said to each, oldest first. The last one has no answer while
    // the agent is at it.
    package func said(_ id: CardID) -> [Said] {
        let question = id.item.flatMap(question)
        var said: [Said] = []
        for turn in turns[id] ?? [] {
            said.append(Said(isAgent: false, text: turn.asked))
            if let answer = turn.answer ?? answer(to: turn, in: question) {
                said.append(Said(isAgent: true, text: answer))
            }
        }
        // Bifrost was restarted since, and the notes are still with the proposal.
        if said.isEmpty, let asked = question?.answer, asked != ProposalRules.redoAnswer {
            said = [Said(isAgent: false, text: asked)]
        }
        return said
    }

    private func answer(to turn: Turn, in question: Question?) -> String? {
        guard let question, question.answer == nil, question.at != turn.at else { return nil }
        return question.line ?? question.text
    }

    private func keepTurn(_ id: CardID, _ text: String, about question: Question?) {
        guard let question else { return }
        var all = turns[id] ?? []
        if let last = all.indices.last, all[last].answer == nil {
            all[last].answer = answer(to: all[last], in: question)
        }
        all.append(Turn(asked: text, at: question.at))
        turns[id] = all
    }

    // MARK: - The clicks

    // Apply and resolve on one card. shown: the card as it was at the click, so a
    // card whose proposal left the store since still says why nothing went, and the Event log
    // gets a line. A busy card, or one that's still there without Apply, already shows why.
    // asking: the people the click said yes to by name, or nil when it showed no names.
    package func apply(
        _ id: CardID, shown: ProposalCard? = nil, asking: [String]? = nil
    ) async {
        guard let item = id.item, !busy.contains(id), store.isOpen else { return }
        guard let card = card(id) else {
            links.eventLine(ProposalTexts.notNowEvent(pr, .changed))
            if let shown, shown.id == id, shown.at != nil {
                marks[id] = Mark(phase: .gone, card: settled(shown, .gone), question: nil, ci: nil)
                closeBox(id)
            }
            return
        }
        guard card.actions.contains(.apply) else { return }
        await run([item], asking: asking)
    }

    // Apply all: the ones you've ticked, in one call and in card order. ticked: each with the
    // question it had on the screen, so one that's changed or gone since isn't sent, and neither is
    // a change when you haven't ticked every card it's for. asking: as in apply.
    package func applyAll(_ ticked: [NodeID: Question], asking: [String]? = nil) async {
        let items = applyAllGroups.filter { group in
            group.allSatisfy { ticked[$0] != nil && ticked[$0] == question($0) }
        }.compactMap(\.first)
        guard !items.isEmpty else { return }
        await run(items, asking: asking)
    }

    // Revise opens the card's box for the notes, which Send sends.
    package func askForChanges(_ id: CardID) {
        guard !busy.contains(id), card(id)?.actions.contains(.askForChanges) == true else { return }
        asking.insert(id)
    }

    // Something else opens a choice card's box for the user's own option, which Send sends.
    package func somethingElse(_ id: CardID) {
        guard !busy.contains(id), card(id)?.actions.contains(.somethingElse) == true else { return }
        asking.insert(id)
    }

    // Cancel closes the card's box and drops its text.
    package func cancel(_ id: CardID) {
        asking.remove(id)
        dropDraft(id)
    }

    // Send the text of the card's box: the notes of Revise, a choice's own option, or a
    // question or CI card's answer. Blank text sends nothing.
    package func send(_ id: CardID) async {
        guard !busy.contains(id), let card = card(id) else { return }
        let text = draft(id).trimmed()
        guard !text.isEmpty else { return }
        begin(id)
        defer { busy.remove(id) }
        guard text.utf16.count <= Question.maxAnswer else {
            return refuse(card, ProposalTexts.tooLongToSend)
        }
        let phase: CardPhase
        var answered: CIQuestion?
        switch card.tag {
        case .ci:
            guard card.actions.contains(.send), let asked = links.ciQuestion()?.question
            else { return }
            guard await links.answerCI(.text(text)) else { return refuse(card) }
            phase = .working
            answered = asked
        case .question:
            guard card.actions.contains(.send), let item = id.item else { return }
            guard await links.answer([item: .text(text)]) else { return refuse(card) }
            phase = .working
        case .choice:
            guard asking.contains(id), card.actions.contains(.somethingElse), let item = id.item
            else { return }
            guard await links.answer([item: .text(text)]) else { return refuse(card) }
            phase = .working
        case .workflow, .code, .ticket, .reply:
            guard asking.contains(id), card.actions.contains(.askForChanges), let item = id.item
            else { return }
            let (sharers, about) = (sharers(of: item), question(item))
            guard await links.rework(item, text) else {
                if item != CIHold.item || !keepNotes(card) { refuse(card) }
                return
            }
            keepTurn(id, text, about: about)
            if item == CIHold.item {
                settleCIRework(card)
            } else {
                settleReworking(card, sharers)
            }
            return
        }
        settle(card, phase, ci: answered)
    }

    // A pick on a choice card goes back as the answer, with the option's label.
    package func pick(_ id: CardID, index: Int) async {
        guard !busy.contains(id), let item = id.item, let card = card(id),
            card.actions.contains(.pick), case .choices(let choices)? = card.ask,
            choices.indices.contains(index)
        else { return }
        begin(id)
        defer { busy.remove(id) }
        guard await links.answer([item: .text(choices[index].label)]) else { return refuse(card) }
        settle(card, .working, ci: nil)
    }

    // Redo on a card that's out of date, or Try again on a ticket that couldn't be read. A held
    // change or reply goes back to the session; a ticket edit only has its field read again, so its
    // card shows the edit made to the new text once the board answers. A held CI fix never offers
    // it (ProposalCard.actions).
    package func redo(_ id: CardID) async {
        guard !busy.contains(id), let item = id.item, let card = card(id),
            card.actions.contains(.redo)
        else { return }
        begin(id)
        defer { busy.remove(id) }
        if case .ticket? = card.ask {
            if !(await links.redoTicket(item)) { refuse(card) }
            return
        }
        // Notes typed in the box before the card went out of date go as the answer, so they're
        // not lost to the fixed line.
        let notes = draft(id).trimmed()
        guard notes.utf16.count <= Question.maxAnswer else {
            return refuse(card, ProposalTexts.tooLongToSend)
        }
        let sharers = sharers(of: item)
        guard await links.rework(item, notes.isEmpty ? nil : notes) else { return refuse(card) }
        settleReworking(card, sharers)
    }

    // Try again on the CI card: the question goes, and a round looks at the checks again.
    package func tryAgain(_ id: CardID) async {
        guard !busy.contains(id), let card = card(id), card.actions.contains(.tryAgain)
        else { return }
        begin(id)
        defer { busy.remove(id) }
        if !(await links.retryCI()) { refuse(card) }
    }

    // Dismiss: the item is the user's now, or the failed CI on this head is, and the card
    // goes. Clear on a quiet card does the same.
    package func handleMyself(_ id: CardID) async {
        guard !busy.contains(id), let card = card(id),
            card.actions.contains(.handleMyself) || card.actions.contains(.clear)
        else { return }
        begin(id)
        defer { busy.remove(id) }
        let handled: Bool
        if let item = id.item {
            handled = await links.answer([item: .handleMyself])
        } else {
            handled = await links.answerCI(.handleMyself)
        }
        guard handled else { return refuse(card) }
        closeBox(id)
        marks[id] = nil
    }

    // Bring back on a quiet card: the proposal counts again although its conversation is resolved,
    // and only its own Apply sends it.
    package func bringBack(_ id: CardID) async {
        guard let item = id.item, card(id)?.actions.contains(.bringBack) == true else { return }
        await store.update { [pr] state in
            guard state.prs[pr]?.questions[item]?.isQuiet == true else { return }
            state.prs[pr]?.questions[item]?.thread = .broughtBack
        }
        marks[id] = nil
    }

    // MARK: - The patches

    // Read the patch of each open change card's held commit that the flow hasn't read yet, or that
    // git couldn't hand over last time. One that git doesn't have any more sends every question
    // that holds it out of date in the store first, unless an Apply runs on it, so the card and
    // Redo agree with the state. A CI fix that's gone says so instead (loseCIFix). The commit
    // stays loading until its patch is checked, so a read that comes meanwhile skips it.
    package func loadPatches() async {
        guard store.isOpen, let prState = store.state.prs[pr] else { return }
        var wanted: [HeldChange] = []
        for question in prState.questions.values where question.answer == nil {
            guard case .change(let held) = question.ask, Self.wantsRead(patches[held.commit]),
                !loading.contains(held.commit),
                !wanted.contains(where: { $0.commit == held.commit })
            else { continue }
            wanted.append(held)
        }
        loading.formUnion(wanted.map(\.commit))
        for held in wanted {
            let read = await links.patch(held)
            if read == .missing {
                await loseCIFix(held)
                await goneOutOfDate(held.commit)
            }
            if case .text(let text) = read, await Self.canShow(text) {
                showable.insert(held.commit)
            }
            // The same answer again isn't a change, or a view of it would read it in a loop.
            if patches[held.commit] != read { patches[held.commit] = read }
            loading.remove(held.commit)
        }
    }

    private static func wantsRead(_ patch: PatchRead?) -> Bool {
        patch == nil || patch == .unread
    }

    // Off the main actor, so a large patch doesn't hold the window up.
    @concurrent private static func canShow(_ patch: String) async -> Bool {
        HeldPatch.canShow(patch)
    }

    // MARK: - The steps

    // Run one Apply of the items. A change covers each card that holds its commit, so they all
    // show applying, and none of them takes a click until it ends. With several, each card says how
    // its own went as soon as that's known.
    private func run(_ items: [NodeID], asking: [String]? = nil) async {
        let shown = cards
        guard let prState = store.state.prs[pr] else { return }
        var covered = Set(items)
        for item in items {
            if case .change(let held)? = prState.questions[item]?.ask {
                covered.formUnion(ProposalRules.sharing(held.commit, in: prState))
            }
        }
        let ids = Set(covered.map(CardID.item))
        guard busy.isDisjoint(with: ids) else { return }
        busy.formUnion(ids)
        applyingItems.formUnion(covered)
        for id in ids { marks[id] = nil }
        var settled: Set<NodeID> = []
        let settle = { [self] (ends: [NodeID: ApplyEnd]) in
            for (item, end) in ends where settled.insert(item).inserted {
                guard let card = shown.first(where: { $0.id == .item(item) }),
                    let question = prState.questions[item]
                else { continue }
                self.settle(card, question, end)
            }
        }
        let ends = await links.apply(items, asking) { [self] ends in
            endedItems.formUnion(covered.intersection(ends.keys))
            settle(ends)
        }
        busy.subtract(ids)
        applyingItems.subtract(covered)
        endedItems.subtract(covered)
        settle(ends)
    }

    // The card after its Apply: what went, or why it didn't. An out-of-date end and a doubtful
    // ticket are in the store already (ProposalApply marks the question), so the card shows them
    // from there. One that didn't go says why and keeps its buttons, so the user can try again, or
    // says the proposal has gone when the store has no open question for it any more.
    private func settle(_ card: ProposalCard, _ question: Question, _ end: ApplyEnd) {
        let phase: CardPhase
        switch end {
        case .done(let pushed, let unanswered, let leftOpen):
            let isUnanswered = card.id.item.map(unanswered.contains) ?? false
            let isOpen = card.id.item.map(leftOpen.contains) ?? false
            switch question.ask {
            case .change(let held):
                let commit = pushed ?? held.commit
                phase = .done(
                    card.id == .item(CIHold.item)
                        ? ProposalTexts.pushedFix(commit)
                        : isUnanswered
                            ? ProposalTexts.pushedUnanswered(commit)
                            : isOpen
                                ? ProposalTexts.pushedOpen(commit) : ProposalTexts.pushed(commit))
            case .ticket(let edit) where !edit.doubtful:
                phase = .done(
                    isUnanswered
                        ? ProposalTexts.updatedUnanswered(edit.key)
                        : isOpen
                            ? ProposalTexts.updatedOpen(edit.key)
                            : ProposalTexts.updated(edit.key))
            case .ticket, .reply, .question, .choices:
                phase = .done(
                    isUnanswered
                        ? ProposalTexts.alreadyResolved
                        : isOpen ? ProposalTexts.repliedOpen : ProposalTexts.replied)
            }
        case .noWorkflowScope:
            phase = .noWorkflowScope
        case .ticketFailed:
            guard case .ticket(let edit) = question.ask else { return }
            phase = .blocked(ProposalTexts.couldntUpdate(edit.key))
        case .failed(let text):
            phase = .blocked(text)
        case .notNow(let reason):
            let prState = store.state.prs[pr] ?? PRState()
            let open = card.id.item.map { Self.isOpen($0, prState) } ?? false
            phase = open ? .blocked(ProposalTexts.notNow(reason)) : .gone
        case .lost(let lost):
            phase = .lost(lost)
        case .outOfDate, .ticketDoubtful:
            return
        }
        // The first Apply on unclear CI changes the card's line, and its reason stays with that.
        var asked = question
        if case .failed = end, let item = card.id.item,
            let now = store.state.prs[pr]?.questions[item], now.ask == question.ask
        {
            asked = now
        }
        marks[card.id] = Mark(phase: phase, card: settled(card, phase), question: asked, ci: nil)
        switch phase {
        case .done, .gone, .lost: closeBox(card.id)
        default: break
        }
    }

    // A new try takes back what the last one said.
    private func begin(_ id: CardID) {
        busy.insert(id)
        switch marks[id]?.phase {
        case .blocked(let why)?, .outOfDate(let why)?:
            if [ProposalTexts.notSent, ProposalTexts.tooLongToSend].contains(why) {
                marks[id] = nil
            }
        default: break
        }
    }

    // What you clicked couldn't go. It's still open, so its card says why and everything else about
    // it stays, also that it's out of date, as only that one has Redo.
    private func refuse(_ card: ProposalCard, _ why: String = ProposalTexts.notSent) {
        let phase: CardPhase =
            if case .outOfDate = card.phase { .outOfDate(why) } else { .blocked(why) }
        marks[card.id] = Mark(
            phase: phase, card: settled(card, phase),
            question: card.id.item.flatMap { store.state.prs[pr]?.questions[$0] },
            ci: card.id == .ci ? links.ciQuestion()?.question : nil)
    }

    // The card's box closes and its text goes, once nothing can send it.
    private func closeBox(_ id: CardID) {
        asking.remove(id)
        dropDraft(id)
        dropReply(id)
    }

    // True when the store holds an unanswered question for the item, so it has a card of its own.
    private static func isOpen(_ item: NodeID, _ prState: PRState) -> Bool {
        prState.questions[item].map { $0.answer == nil } ?? false
    }

    // The card after a click that went back to the session or the CI rounds. Its box closes.
    private func settle(_ card: ProposalCard, _ phase: CardPhase, ci: CIQuestion?) {
        let question = card.id.item.flatMap { store.state.prs[pr]?.questions[$0] }
        marks[card.id] = Mark(phase: phase, card: settled(card, phase), question: question, ci: ci)
        closeBox(card.id)
    }

    // The card after a rework went back to the session: it and each card that shared its held
    // change, open before the click, say they're reworking. A sharer whose thread the last poll
    // shows resolved isn't answered, since the rework drops its question, so its card goes.
    private func settleReworking(_ card: ProposalCard, _ sharers: [ProposalCard]) {
        settle(card, .reworking, ci: nil)
        let questions = store.state.prs[pr]?.questions ?? [:]
        for sharer in sharers where sharer.id.item.flatMap({ questions[$0]?.answer }) != nil {
            settle(sharer, .reworking, ci: nil)
        }
    }

    // A held CI fix went back with Revise as the answer to a CI question about it
    // (ReviewRounds.reworkCI), so its card says it's reworking for as long as the store holds that
    // answered question, the way the CI card does after Send. Its box closes.
    private func settleCIRework(_ card: ProposalCard) {
        let asked = store.state.prs[pr]?.ci?.question
        marks[.ci] = Mark(
            phase: .reworking, card: settled(card, .reworking), question: nil, ci: asked)
        closeBox(card.id)
    }

    // The notes for a held CI fix couldn't go, as CI hasn't an answer yet (ReviewRounds.reworkCI).
    // The card says so, and its box stays open with the notes in it. False: that isn't why.
    private func keepNotes(_ card: ProposalCard) -> Bool {
        guard let held = CIHold.waiting(in: store.state.prs[pr]), !held.question.outOfDate
        else { return false }
        let whys = [CIHoldReason.running, .cantTell]
        guard let why = whys.first(where: { ProposalTexts.ciSays(held.question.line, $0) })
        else { return false }
        let phase = CardPhase.blocked(ProposalTexts.ciNotesWait(why))
        marks[card.id] = Mark(
            phase: phase, card: settled(card, phase), question: held.question, ci: nil)
        return true
    }

    // The other open cards that hold the item's held change, out of date ones included, which a
    // rework answers along with it (ProposalRules.sharers, as ReviewRounds.rework uses).
    private func sharers(of item: NodeID) -> [ProposalCard] {
        guard let prState = store.state.prs[pr] else { return [] }
        let others = Set(ProposalRules.sharers(of: item, in: prState)).subtracting([item])
        return cards.filter { $0.id.item.map(others.contains) == true }
    }

    // The phase decides only what's settled: a missing workflow scope says so but leaves Apply
    // on, as a block does, so the click works once the login has the scope.
    private func settled(_ card: ProposalCard, _ phase: CardPhase) -> ProposalCard {
        var card = card
        card.phase = phase
        if phase.isSettled { card.canApply = false }
        return card
    }

    // The commit of the held CI fix is gone from the clone, so the card goes and says so, with
    // what happens to the failure (CIHold.lose). One that an Apply holds is left to that Apply.
    private func loseCIFix(_ held: HeldChange) async {
        let id = CardID.item(CIHold.item)
        guard held.owner == CIHold.item, let card = card(id), !card.isUnusedFix,
            store.state.prs[pr]?.outbox.map(CIHold.isApply) != true,
            !applyingItems.union(links.applying()).contains(CIHold.item)
        else { return }
        let pr = pr
        var lost: LostFix?
        await store.update { state in
            guard var prState = state.prs[pr],
                prState.outbox.map(CIHold.isApply) != true
            else { return }
            lost = CIHold.lose(held.commit, from: &prState)
            state.prs[pr] = prState
        }
        guard let lost else { return }
        marks[id] = Mark(
            phase: .lost(lost), card: settled(card, .lost(lost)), question: nil, ci: nil)
        closeBox(id)
        links.eventLine(ProposalTexts.ciFixLostEvent(pr, lost))
    }

    // The held commit is gone from the clone: every open question that holds it goes out of
    // date, as an Apply would find it. One that an Apply covers, running or kept in an applying
    // outbox, stays, so that Apply can go on.
    private func goneOutOfDate(_ commit: CommitID) async {
        let (pr, applying) = (pr, applyingItems.union(links.applying()))
        await store.update { state in
            guard var questions = state.prs[pr]?.questions else { return }
            var kept: Set<NodeID> = []
            if let outbox = state.prs[pr]?.outbox, outbox.applying { kept = Set(outbox.seen.keys) }
            for (id, question) in questions
            where question.answer == nil && !applying.contains(id) && !kept.contains(id) {
                if case .change(let held) = question.ask, held.commit == commit {
                    questions[id]?.outOfDate = true
                }
            }
            state.prs[pr]?.questions = questions
            state.prs[pr]?.dropStaleScopeReason()
        }
    }
}
