// The agent's proposals for the open pull request, for everything on the page that shows them or
// answers them: its questions, replies and ticket edits (ReviewQuestions) and its fixes
// (ReviewFixes). They're all cards of one ProposalsFlow, so there's one way to answer and to apply.
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
final class PageProposals {
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    // One for each pull request you've had open, as it holds how far your clicks there have got.
    private var flows: [PRKey: ProposalsFlow] = [:]

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts) {
        self.links = links
        self.files = files
        self.facts = facts
    }

    // Reviews can be turned off and on while the window is open, and then its flow is an old one.
    func renew() {
        guard let pr = files.pr, flows[pr]?.isOpen != true else { return }
        let new = links.proposals(pr)
        if new != nil || flows[pr] != nil { flows[pr] = new }
    }

    var flow: ProposalsFlow? { files.pr.flatMap { flows[$0] } }

    // Each read works them all out, so whatever shows many of them reads this once.
    var cards: [ProposalCard] { flow?.cards ?? [] }

    // Who an Apply asks for another review, by login. nil while nobody knows.
    func asked(_ ask: (ProposalsFlow, FullPR, String) -> [String]) -> [String]? {
        guard facts.isTalkNew, let talk = facts.talk?.value, let account = links.list().account,
            let flow
        else { return nil }
        return ask(flow, talk, account)
    }
}

// What the agent has about each conversation and comment, from one read of the cards.
struct AgentCards: Equatable {
    // A question, a reply or a ticket edit.
    private(set) var about: [NodeID: ProposalCard] = [:]
    private(set) var fixes: [NodeID: ReadyFix] = [:]

    init(_ cards: [ProposalCard], fixes: [ReadyFix]) {
        for card in cards { if let item = card.id.item { about[item] = card } }
        for fix in fixes { if let item = fix.id.item { self.fixes[item] = fix } }
    }

    // It waits for you, or for the agent.
    func waits(_ id: NodeID) -> Bool { about[id].map { !$0.phase.isOver } ?? false }
}

extension ReviewPage {
    var agentCards: AgentCards {
        let cards = proposals.cards
        return AgentCards(questions.boxes(cards), fixes: cards.compactMap(ReadyFix.init))
    }
}
