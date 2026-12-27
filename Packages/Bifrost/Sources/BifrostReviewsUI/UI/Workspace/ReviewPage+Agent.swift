// What the page knows about the agent, for the bar, Huginn's card and Feedback, and what a click on
// one of its buttons does (docs/behaviour/review-window.md, "Huginn's work"). AgentWork has the
// rules.
import BifrostReviews
import Foundation

extension ReviewPage {
    package var agentWork: AgentWork? {
        guard let pr, let facts = links.agent(pr) else { return nil }
        var known = AgentWork.Known(now: now)
        known.facts = facts
        known.run = findings.run
        known.findings = findings.open.count
        known.head = self.facts.head?.value?.read.head ?? files.comparison?.bases.head
        // Only when you and the agent looked at the same commit is this about the agent too.
        if let new = files.newCommits, let run = known.run, new.from == run.commit,
            new.to == known.head
        {
            known.newCommits = new.count
        }
        let row = links.list().queue[pr]
        known.conflicts = row.flatMap { row in
            ([row.reason] + row.others).first { $0.step == .resolve }?.text
        }
        // Each read works them all out.
        let cards = proposals.cards
        let boxes = questions.boxes(cards)
        let asked = boxes.filter { $0.asks && !$0.phase.isSettled }
        known.canAnswer = !asked.isEmpty
        if asked.count == 1 { (known.question, known.asked) = (asked[0].summary, asked[0].id) }
        if let id = questions.typedInCard, asked.contains(where: { $0.id == id }) {
            known.opened = .question(id)
        }
        ready(cards, boxes, in: &known)
        known.canOpenSession = links.openSession(pr) != nil
        known.canTrust = links.openTrust != nil
        known.readsOnly = links.readsOnly
        if case .mine(_, .proposals)? = facts.row?.state, links.sendsFixes,
            let flow = proposals.flow, flow.showsApplyAll
        {
            known.applyAll = flow.applyAllCount
        }
        return AgentWork.make(known)
    }

    // What the card calls the things that are ready. One that's on its way is still there, so you
    // see how it goes.
    private func ready(
        _ cards: [ProposalCard], _ boxes: [ProposalCard], in known: inout AgentWork.Known
    ) {
        let all = cards.compactMap(ReadyFix.init).filter { !$0.isUnused && !$0.card.phase.isOver }
        if let opened = all.first(where: { $0.id == fixes.cardID }) {
            known.opened = .fix(opened.id)
        }
        known.fixes = all.map { fix in
            AgentWork.Item(
                id: fix.id, state: FixText.state(fix, isInDraft: fixes.isInDraft(fix)),
                name: FixText.name(fix.change.message))
        }
        let held = boxes.filter { !$0.asks && !$0.phase.isOver }
        if held.count == 1, let card = held.first {
            known.held = AgentWork.Item(
                id: card.id, state: HeldText.state(card), name: HeldText.about(card))
        }
    }

    // A click on one of its buttons or in its menu. It only does what's on offer now, as the list
    // can have changed under an open menu.
    package func run(_ action: AgentAction) {
        guard let pr, let work = agentWork, work.acts(action) else { return }
        switch action {
        case .findings: showInFeedback(.findings)
        case .fixes: if let fix = fixes.next { open(fix: fix.id) }
        case .replies: if let next = nextHeld(.reply) { showInFeedback(.held(next)) }
        case .ticketEdits: if let next = nextHeld(.ticket) { showInFeedback(.held(next)) }
        case .merge: openMerge()
        case .applyAll: applyAll()
        case .trust: links.openTrust?(pr.repo)
        case .item(.openSession): openSession()
        case .item(.answerClaude): answer()
        case .item(let item):
            if let row = links.agent(pr)?.row, let command = ReviewsMenu.command(item, row) {
                links.run(command)
            }
        }
    }
}
