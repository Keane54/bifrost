// The findings of the agent's last review of the open pull request, where each stands, and what you
// did to it (docs/behaviour/review-window.md, "The agent's findings").
// - They're yours alone. The only ways out of here are Add to draft, which makes a comment in your
//   draft, and Add to summary, which puts the text into its summary. Both are edited and sent like
//   anything else you write.
// - After a push a finding is looked for by the rule of your own comments: its lines have to read
//   exactly the same. It happens by itself, as nothing about a finding is public.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewFindings {
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    @ObservationIgnored private let writing: ReviewWriting

    // What stands between the lines of the code. It's only set when it changes, so the code isn't
    // drawn again for nothing.
    package private(set) var cards: [CardPlace] = []
    @ObservationIgnored private let finder: LineFinder
    @ObservationIgnored private var follow: Task<Void, Never>?

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts, writing: ReviewWriting) {
        self.links = links
        self.files = files
        self.facts = facts
        self.writing = writing
        finder = LineFinder(links: links, files: files, writing: writing)
        let changes = Observations { [weak self] in self?.placed() }
        follow = Task { [weak self] in
            for await cards in changes {
                guard let self, let cards else { continue }
                take(cards)
                lookUp()
            }
        }
    }

    isolated deinit { follow?.cancel() }

    // In the code a finding is one line until you open it.
    package private(set) var unfolded: Set<String> = []

    package func fold(_ id: String) {
        if unfolded.remove(id) == nil { unfolded.insert(id) }
    }

    package func unfold(_ id: String) { unfolded.insert(id) }

    func opened() {
        unfolded = []
        finder.reset()
        take(placed())
    }

    // MARK: - What there is

    // nil: there's no agent, so none of this is there.
    package var agent: AgentReview? { files.pr.flatMap(links.agentReview) }

    package var run: ReviewRun? {
        guard agent != nil, let pr = files.pr else { return nil }
        return links.saved(pr).runs.last
    }

    package func finding(_ id: String) -> SavedFinding? { run?.findings.first { $0.id == id } }

    // The ones you haven't done anything with. Bug and minor start as included, which
    // isn't something you did.
    package var open: [SavedFinding] {
        guard let pr = files.pr else { return [] }
        // Nor what's in a review that may already be on its way.
        let used = Set(writing.draft.comments.compactMap(\.finding))
            .union(links.saved(pr).submission?.review?.findings ?? [])
        return run?.findings.filter {
            ($0.state == .open || $0.state == .included) && !used.contains($0.id)
        } ?? []
    }

    package var dismissed: [SavedFinding] {
        run?.findings.filter { $0.state == .dismissed } ?? []
    }

    // What the agent is doing, and what its last review was about.
    package var says: [String] {
        let head = facts.head?.value?.read.head ?? files.comparison?.bases.head
        return [
            agent.flatMap(AgentReviewText.status),
            run.flatMap { AgentReviewText.about($0, head: head) },
        ].compactMap { $0 }
    }

    // The comment still says what the agent wrote, word for word. It can be from a review before
    // the last one.
    package func isAgentsWords(_ note: DraftNote) -> Bool {
        guard let id = note.finding, let pr = files.pr else { return false }
        return links.saved(pr).runs.contains { run in
            run.findings.contains {
                $0.id == id && Attribution.strip($0.finding.body) == note.text
            }
        }
    }

    // How many comments go out like that when you submit now.
    package var agentsWords: Int {
        writing.draft.comments.count { $0.finished && isAgentsWords($0) }
    }

    package var note: String? { run.flatMap { Self.text($0.note) } }
    package var summary: String? { run.flatMap { Self.text(Attribution.strip($0.currentSummary)) } }
    // You've put it there already.
    package var isInSummary: Bool {
        summary.map { writing.draft.summary.contains($0) } ?? false
    }

    private static func text(_ text: String) -> String? {
        let text = text.trimmed()
        return text.isEmpty ? nil : text
    }

    // MARK: - Where it stands

    package func spot(_ saved: SavedFinding) -> LineSpot {
        guard let place = saved.finding.place else { return .whole }
        guard let run, let bases = files.comparison?.bases, let base = bases.base.mergeBases.first
        else { return .looking }
        if run.commit == bases.head,
            place.side == .right || run.base?.mergeBases.first == base
        {
            return .placed(place)
        }
        return anchor(saved) == nil ? .lost : finder.spot(saved.id)
    }

    // The lines as the agent saw them. nil when the round didn't keep them.
    private func anchor(_ saved: SavedFinding) -> Anchor? {
        guard let run, let place = saved.finding.place, let lines = saved.lines else { return nil }
        // A new line is one of the commit, whatever that was compared with.
        let base =
            run.base?.mergeBases.first
            ?? (place.side == .right ? files.comparison?.bases.base.mergeBases.first : nil)
        return base.map { Anchor(commit: run.commit, base: $0, place: place, text: lines) }
    }

    private func take(_ new: [CardPlace]) { if new != cards { cards = new } }

    private func placed() -> [CardPlace] {
        guard files.changes == .shown else { return [] }
        return open.compactMap {
            finder.card(.finding($0.id), spot($0), path: $0.finding.place?.path)
        }
    }

    // All of them, so one that you bring back later has its place too.
    private func lookUp() {
        finder.find(
            run?.findings.compactMap { saved in
                spot(saved) == .looking ? anchor(saved).map { (saved.id, $0) } : nil
            } ?? [])
    }

    // MARK: - What you do with it

    // Why it can't go into your draft, or nil when it can.
    package func whyNot(_ saved: SavedFinding) -> String? {
        if let trouble = writing.trouble, trouble.stopsTyping { return trouble.message }
        switch spot(saved) {
        case .whole: return whyNoSummary
        case .placed(let place):
            if let why = writing.refusal(place) { return why.message }
        case .looking, .changed, .lost: break
        }
        return target(saved) == nil ? WritingText.Refusal.outside.message : nil
    }

    // Where the comment goes: on the lines of now, or else on the ones the agent saw. Then it's a
    // comment from before a push like any other, which you place yourself before it can be sent.
    private func target(_ saved: SavedFinding) -> Anchor? {
        let old = anchor(saved)
        guard case .placed(let place) = spot(saved), let bases = files.comparison?.bases,
            let base = bases.base.mergeBases.first
        else { return saved.finding.onDiff ? old : nil }
        return old.map { Anchor(commit: bases.head, base: base, place: place, text: $0.text) }
            ?? writing.anchor(place)
    }

    package func addToReview(_ id: String) {
        guard let saved = open.first(where: { $0.id == id }), whyNot(saved) == nil,
            let anchor = target(saved)
        else { return }
        writing.add(anchor, Attribution.strip(saved.current.body), finding: id)
        take(placed())
    }

    // Why nothing can go into your draft's summary, or nil. While a submission isn't finished the
    // summary stays as it is, in the sheet too.
    package var whyNoSummary: String? {
        if let trouble = writing.trouble, trouble.stopsTyping { return trouble.message }
        let isOpen = files.pr.flatMap { links.saved($0).submission?.isOpen } ?? false
        return isOpen ? AgentReviewText.isSubmitting : nil
    }

    // The agent's summary goes after what you've typed.
    package func addToSummary() {
        guard let summary, !isInSummary else { return }
        put(summary, of: nil)
    }

    // The same for a finding about the whole pull request.
    package func addToSummary(_ id: String) {
        guard let saved = open.first(where: { $0.id == id }), spot(saved) == .whole,
            let text = saved.summaryText
        else { return }
        put(text, of: id)
    }

    private func put(_ text: String, of id: String?) {
        guard let pr = files.pr, whyNoSummary == nil else { return }
        let before = id.flatMap(finding)?.state
        let new = AgentReviewText.adding(text, to: writing.draft.summary)
        links.type(pr) {
            $0.draft.summary = new.all
            if let id { $0.mark(id, .drafted) }
        }
        files.undo.registerUndo(withTarget: self) {
            $0.takeOut(new.added, text, of: id, before)
        }
    }

    // Cmd+Z. Only what was put in goes, and what you've typed since stays. Once you've changed the
    // text itself it's yours, so nothing happens.
    private func takeOut(
        _ added: String, _ text: String, of id: String?, _ before: SavedFinding.State?
    ) {
        guard let pr = files.pr, whyNoSummary == nil,
            let left = AgentReviewText.taking(added, outOf: writing.draft.summary)
        else { return }
        links.type(pr) {
            $0.draft.summary = left
            if let id, let before { $0.mark(id, before) }
        }
        files.undo.registerUndo(withTarget: self) { $0.put(text, of: id) }
    }

    package func dismiss(_ id: String) { mark(id, .dismissed) }
    package func bringBack(_ id: String) { mark(id, .open) }

    // Cmd+Z in the code takes it back.
    private func mark(_ id: String, _ state: SavedFinding.State) {
        guard let pr = files.pr, let before = finding(id)?.state, before != state,
            writing.trouble?.stopsTyping != true
        else { return }
        links.type(pr) { $0.mark(id, state) }
        files.undo.registerUndo(withTarget: self) { $0.mark(id, before) }
        take(placed())
    }
}
