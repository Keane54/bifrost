// What the page knows about the agent, for the bar and Overview, and what a click on one of its
// buttons does (docs/behaviour/review-window.md, "Huginn's work"). AgentWork has the rules.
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
        let asked = questions.open
        known.canAnswer = !asked.isEmpty
        // One that's right under the strip doesn't have to be in it as well.
        if asked.count == 1, strayQuestions.isEmpty { known.question = asked.first?.summary }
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

    // A click on one of its buttons or in its menu. It only does what's on offer now, as the list
    // can have changed under an open menu.
    package func run(_ action: AgentAction) {
        guard let pr, let work = agentWork, work.acts(action) else { return }
        switch action {
        case .findings: showFindings()
        case .fixes: if let fix = fixes.waiting.first { open(fix: fix.id) }
        case .replies: if let next = nextHeld(.reply) { showInOverview(.held(next)) }
        case .ticketEdits: if let next = nextHeld(.ticket) { showInOverview(.held(next)) }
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

    private func showFindings() {
        section = .overview
        wanted = .findings
    }
}
