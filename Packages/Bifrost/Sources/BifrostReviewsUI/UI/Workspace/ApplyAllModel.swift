// What the sheet of Apply all shows and sends (docs/behaviour/review-window.md, "Apply all"), apart
// from how it looks.
// - Everything about an item comes from the pull request's own flow each time it's drawn, so one
//   that's changed, gone or applied somewhere else says so while the sheet is up.
// - A tick is for the proposal you had in front of you (Question). Another one in its place isn't
//   ticked, and the flow compares them once more at the moment it sends (ProposalsFlow.applyAll).
// - A change can be for several comments, and one Apply answers all of those, so they're ticked
//   together.
// - Your words in a reply and your notes for the agent go through the flow and are saved there as
//   you type, so the card in Overview has the same ones. One with something you haven't saved or
//   sent stays behind until you have.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ApplyAllModel {
    package struct Row: Identifiable, Equatable {
        package let card: ProposalCard
        // The proposal as it's drawn, which a tick is for. nil: it's one about the checks.
        package let question: Question?
        package let state: ApplyAllState
        package let isTicked: Bool
        // Everything a tick is for, this one too. Empty: it can't be ticked.
        package let group: [NodeID]

        package var id: CardID { card.id }
    }

    package let pr: PRKey
    package private(set) var selected: CardID?
    package private(set) var isApplying = false
    // The patches as they're drawn. A missing one isn't read yet, and one without files can't be
    // shown.
    private(set) var patches: [CommitID: ShownPatch?] = [:]

    private var ticked: [NodeID: Question] = [:]
    // What the sheet has listed, as it was then.
    private var listed: [(card: ProposalCard, question: Question?)] = []
    // The ones you've sent from here.
    private var sent: Set<CardID> = []
    @ObservationIgnored private let page: ReviewPage
    @ObservationIgnored private let flow: ProposalsFlow
    // Everything you ticked went.
    @ObservationIgnored package var finished: () -> Void = {}
    // The work that runs. A test waits for it.
    @ObservationIgnored package private(set) var applying: Task<Void, Never>?
    @ObservationIgnored package private(set) var saving: Task<Void, Never>?

    // nil: there's nothing for it to be about.
    package init?(page: ReviewPage) {
        guard let flow = page.proposals.flow, flow.showsApplyAll else { return nil }
        self.page = page
        self.flow = flow
        pr = flow.pr
        let groups = Set(flow.applyAllGroups.joined())
        let cards = flow.cards.filter(Self.isOpen)
        let isReady = { (card: ProposalCard) in card.id.item.map(groups.contains) == true }
        // What goes comes first, and each part is as old as it is on the page.
        listed = (cards.filter(isReady) + cards.filter { !isReady($0) }).map {
            ($0, $0.id.item.flatMap(flow.question))
        }
        for item in groups { ticked[item] = flow.question(item) }
        selected = listed.first?.card.id
    }

    // What nobody waits for any more isn't part of this.
    private static func isOpen(_ card: ProposalCard) -> Bool {
        !card.isQuiet && !card.isUnusedFix && !card.phase.isOver
    }

    // MARK: - What it shows

    // Each read works all of it out, so the sheet reads it once.
    package var rows: [Row] {
        let cards = Dictionary(flow.cards.map { ($0.id, $0) }) { first, _ in first }
        let groups = Dictionary(
            flow.applyAllGroups.flatMap { group in group.map { ($0, group) } }
        ) { first, _ in first }
        let known = Set(listed.map(\.card.id))
        // One that came while the sheet is up isn't ticked, as you never saw it.
        let new = flow.cards.filter { !known.contains($0.id) && Self.isOpen($0) }
        // Something in one of these isn't saved or sent, so nothing that goes with it can go.
        let held = Set(
            groups.keys.filter { item in
                cards[.item(item)].map { isEditing($0) || hasNotes($0) } ?? false
            })
        return (listed + new.map { ($0, $0.id.item.flatMap(flow.question)) }).map { was in
            row(was.card, was.question, cards[was.card.id], groups, held)
        }
    }

    private func row(
        _ was: ProposalCard, _ asked: Question?, _ now: ProposalCard?,
        _ groups: [NodeID: [NodeID]], _ held: Set<NodeID>
    ) -> Row {
        let item = was.id.item
        guard let now else {
            // Reviews can stop halfway, and what went before that still went.
            let state: ApplyAllState =
                switch flow.phase(of: was.id) {
                case .done(let text)?: .applied(text)
                case .blocked(let text)?: .failed(text)
                default: .removed
                }
            return Row(card: was, question: asked, state: state, isTicked: false, group: [])
        }
        let question = item.flatMap(flow.question)
        let free = item.flatMap { groups[$0] }
        let state = state(now, question, asked, isFree: free != nil)
        let group = isApplying || !held.isDisjoint(with: free ?? []) ? [] : free ?? []
        return Row(
            card: now, question: question ?? asked, state: state,
            isTicked: !group.isEmpty
                && group.allSatisfy { ticked[$0] != nil && ticked[$0] == flow.question($0) },
            group: group)
    }

    private func state(
        _ card: ProposalCard, _ question: Question?, _ asked: Question?, isFree: Bool
    ) -> ApplyAllState {
        switch card.phase {
        case .done(let text): return .applied(text)
        case .gone, .lost: return .removed
        case .applying: return .applying
        case .reworking, .working: return .working
        default: break
        }
        if sent.contains(card.id), let text = card.phase.text { return .failed(text) }
        if isEditing(card) { return .waits(ApplyAllText.unsaved) }
        if hasNotes(card) { return .waits(ApplyAllText.unsent) }
        if isFree { return question == asked ? .ready : .changed }
        return .waits(ApplyAllText.waits(card, isInDraft: isInDraft(card)))
    }

    private func isInDraft(_ card: ProposalCard) -> Bool {
        ReadyFix(card).map(page.fixes.isInDraft) ?? false
    }

    // Everything that goes with this one, for what an Apply of it does.
    package func together(_ row: Row, in rows: [Row]) -> [ProposalCard] {
        guard case .change(let change)? = row.card.ask else { return [row.card] }
        return rows.map(\.card).filter { card in
            if case .change(let other)? = card.ask { other.commit == change.commit } else { false }
        }
    }

    // "a.txt:12", or the field of a ticket.
    func place(_ card: ProposalCard) -> String {
        if case .ticket(let edit)? = card.ask {
            let field = ProposalTexts.fieldName(edit.field)
            return field.prefix(1).uppercased() + field.dropFirst()
        }
        let thread = card.id.item.flatMap(page.writing.thread)
        if let place = thread.flatMap({ PRText.talk($0).place }) { return place }
        // The author is in the title already.
        guard let author = card.author else { return card.place }
        let end = ProposalTexts.place("", author: author)
        return card.place.hasSuffix(end) ? String(card.place.dropLast(end.count)) : card.place
    }

    // Who gets asked for another review. nil while nobody knows.
    package func asked(_ rows: [Row]) -> [String]? {
        let items = rows.filter(\.isTicked).compactMap(\.id.item)
        return page.proposals.asked { $0.asksAgain(afterAll: items, $1, viewer: $2) }
    }

    // MARK: - What you do

    package func select(_ id: CardID) { selected = id }

    package func step(_ step: Int) {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        let now = selected.flatMap(ids.firstIndex) ?? 0
        selected = ids[min(max(0, now + step), ids.count - 1)]
    }

    // row: as it was drawn, so a tick is never for something you haven't seen.
    package func toggle(_ row: Row) {
        guard !isApplying, !row.group.isEmpty else { return }
        if row.isTicked {
            for item in row.group { ticked[item] = nil }
            return
        }
        for item in row.group {
            let question = item == row.id.item ? row.question : flow.question(item)
            ticked[item] = question
            if let at = listed.firstIndex(where: { $0.card.id == .item(item) }) {
                listed[at].question = question
            } else if let card = flow.card(.item(item)) {
                listed.append((card, question))
            }
        }
        // One that's changed comes up on the right as well.
        if row.state == .changed { selected = row.id }
    }

    package func toggleSelected() {
        if let row = rows.first(where: { $0.id == selected }) { toggle(row) }
    }

    package var canApply: Bool { !isApplying && page.links.sendsFixes && flow.isOpen }

    // Only your own click, and only for what's ticked right now. A second one finds it running, or
    // nothing ticked any more.
    package func apply(click: UserClick) {
        guard canApply else { return }
        let rows = rows
        let going = rows.filter(\.isTicked)
        guard !going.isEmpty else { return }
        var questions: [NodeID: Question] = [:]
        for row in going { if let item = row.id.item { questions[item] = row.question } }
        let asking = asked(rows)
        let ids = Set(going.map(\.id))
        isApplying = true
        sent.formUnion(ids)
        ticked = ticked.filter { questions[$0.key] == nil }
        applying = Task { [questions] in
            await flow.applyAll(questions, asking: asking)
            isApplying = false
            let ended = self.rows.filter { ids.contains($0.id) }
            // The replies are in the conversations now.
            if ended.contains(where: \.state.isApplied), page.facts.pr == pr { page.facts.read() }
            if ended.allSatisfy(\.state.isApplied) { finished() }
        }
    }

    // MARK: - Your words in a reply

    // The one whose box you opened and haven't typed in yet.
    private var opened: CardID?
    // The box that takes the keyboard as soon as it's there.
    package private(set) var focus: Box?

    package enum Box: Equatable { case reply(CardID), notes(CardID) }

    package func isEditing(_ card: ProposalCard) -> Bool {
        opened == card.id || flow.typedReply(card.id) != nil
    }

    package func canEdit(_ card: ProposalCard) -> Bool {
        !isApplying && !page.links.readsOnly && flow.canEditReply(card)
    }

    package func edit(_ card: ProposalCard) {
        guard canEdit(card) else { return }
        opened = card.id
        focus = .reply(card.id)
    }

    package func reply(_ card: ProposalCard) -> String {
        flow.typedReply(card.id) ?? saved(card)
    }

    // Without the agent's credit, which never goes to GitHub either.
    private func saved(_ card: ProposalCard) -> String {
        card.ask?.reply.map { Attribution.strip($0) } ?? ""
    }

    package func type(reply: String, _ card: ProposalCard) { flow.typeReply(card.id, reply) }

    package func cancelEdit(_ card: ProposalCard) {
        if opened == card.id { opened = nil }
        flow.dropReply(card.id)
    }

    package func canSave(_ card: ProposalCard) -> Bool {
        canEdit(card) && !reply(card).trimmed().isEmpty
    }

    // The tick it had moves on to your words, as you've just read them.
    package func save(_ card: ProposalCard) {
        guard canSave(card), let item = card.id.item, let shown = flow.question(item) else {
            return
        }
        let text = reply(card)
        guard text != saved(card) else { return cancelEdit(card) }
        saving = Task {
            guard await flow.saveReply(card.id, text, shown: shown),
                let new = flow.question(item)
            else { return }
            if opened == card.id { opened = nil }
            if ticked[item] == shown { ticked[item] = new }
            if let at = listed.firstIndex(where: { $0.card.id == card.id }),
                listed[at].question == shown
            {
                listed[at].question = new
            }
        }
    }

    // MARK: - Talking to the agent about it

    // It's the box of Revise on the card, so what you type here is in there too.
    package func talks(about card: ProposalCard) -> Bool {
        !said(about: card).isEmpty
            || card.canAskForChanges && !card.resolved && !card.isQuiet && !card.phase.isOver
    }

    package func said(about card: ProposalCard) -> [ProposalsFlow.Said] { flow.said(card.id) }

    package func canType(_ card: ProposalCard) -> Bool {
        !isApplying && page.questions.can(.askForChanges, card) && !isEditing(card)
    }

    package func notes(_ card: ProposalCard) -> String { flow.draft(card.id) }
    // What's typed for a question is its answer.
    private func hasNotes(_ card: ProposalCard) -> Bool {
        !card.asks && !notes(card).trimmed().isEmpty
    }

    package func type(notes: String, _ card: ProposalCard) {
        if notes.isEmpty { return flow.cancel(card.id) }
        flow.askForChanges(card.id)
        flow.setDraft(card.id, notes)
    }

    package func canSend(_ card: ProposalCard) -> Bool { canType(card) && hasNotes(card) }

    // The agent makes a new one of it, so the tick goes. What it was for doesn't go out any more.
    package func send(_ card: ProposalCard) {
        guard canSend(card), let item = card.id.item else { return }
        flow.askForChanges(card.id)
        saving = Task {
            await flow.send(card.id)
            guard let phase = flow.phase(of: card.id), phase == .reworking else { return }
            for other in listed.compactMap(\.card.id.item)
            where other == item || flow.phase(of: .item(other)) == .reworking {
                ticked[other] = nil
            }
        }
    }

    package func tookFocus(_ box: Box) { if focus == box { focus = nil } }

    // MARK: - The patches

    func readPatches() async { await flow.loadPatches() }

    // The patch of the held commit as the flow has it, and as it's drawn.
    func patch(of commit: CommitID) -> String? {
        if case .text(let text)? = flow.patches[commit] { text } else { nil }
    }

    func draw(_ commit: CommitID) async {
        guard patches[commit] == nil, let text = patch(of: commit) else { return }
        let shown = await ShownPatch.read(text)
        patches[commit] = .some(shown)
    }
}
