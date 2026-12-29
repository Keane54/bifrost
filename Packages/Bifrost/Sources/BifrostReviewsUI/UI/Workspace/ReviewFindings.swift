// The findings of the agent's last review of the open pull request, where each stands, and what you
// did to it (docs/behaviour/review-window.md, "Huginn's findings").
// - They're yours alone. The only way out of here is Add to draft. It makes a comment in your
//   draft, or puts one about the whole pull request, or about lines outside the diff, into its
//   summary, as GitHub has no other place for that. Both are edited and sent like anything else you
//   write.
// - After a push a finding is looked for by the rule of your own comments: its lines have to read
//   exactly the same. It happens by itself, as nothing about a finding is public.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewFindings {
    @ObservationIgnored let links: ReviewPageLinks
    @ObservationIgnored let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    @ObservationIgnored let writing: ReviewWriting

    // What stands between the lines of the code. It's only set when it changes, so the code isn't
    // drawn again for nothing.
    package private(set) var cards: [CardPlace] = []
    // The lines of the ones that stand under theirs, kept for the same reason.
    package private(set) var lines: [FindingPlace] = []
    // What you're saying about one you've dismissed (ReviewFindings+Rules.swift).
    var ruling = FindingRuling()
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
            for await placed in changes {
                guard let self, let placed else { continue }
                take(placed)
                forgetLine()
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
        ruling = FindingRuling()
        boxes = [:]
        finder.reset()
        take(placed())
    }

    // MARK: - What there is

    // Without an agent none of this is there.
    package var run: ReviewRun? {
        guard let pr = files.pr, links.agent(pr) != nil else { return nil }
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

    // Every one of them waits in your draft.
    var areInDraft: Bool {
        let drafted = Set(writing.draft.comments.compactMap(\.finding) + inSummary.map(\.id))
        return run?.findings.allSatisfy { drafted.contains($0.id) } == true
    }

    package var dismissed: [SavedFinding] {
        run?.findings.filter { $0.state == .dismissed } ?? []
    }

    // What the last review was about.
    package var says: String? {
        let head = facts.head?.value?.read.head ?? files.comparison?.bases.head
        return run.flatMap { AgentReviewText.about($0, head: head) }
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

    package func author(_ note: DraftNote) -> DraftAuthor {
        note.finding == nil ? .you : isAgentsWords(note) ? .agent : .edited
    }

    // The same for what your draft says about the whole pull request.
    package var summaryAuthor: DraftAuthor {
        if inSummary.isEmpty, !hasAgentsSummary { return .you }
        return isSummaryAgentsWords ? .agent : .edited
    }

    // How many comments go out like that when you submit now. The summary is one of them.
    package var agentsWords: Int {
        writing.draft.comments.count { $0.finished && isAgentsWords($0) }
            + (isSummaryAgentsWords ? 1 : 0)
    }

    package var note: String? { run.flatMap { Self.text($0.note) } }
    package var summary: String? { run.flatMap { Self.text(Attribution.strip($0.currentSummary)) } }
    // You've put it there already.
    package var isInSummary: Bool {
        run?.isSummaryTaken == true
            || (summary.map { writing.draft.summary.contains($0) } ?? false)
    }

    // The findings that your draft's summary has, of any review.
    package var inSummary: [SavedFinding] {
        guard let pr = files.pr, !writing.draft.summary.trimmed().isEmpty else { return [] }
        return links.saved(pr).runs.flatMap(\.findings).filter(\.isInSummary)
    }

    package var hasAgentsSummary: Bool {
        files.pr.map(links.saved)?.runs.contains { $0.summaryState == .drafted } ?? false
    }

    // Everything in there is still as the agent wrote it.
    package var isSummaryAgentsWords: Bool {
        guard let pr = files.pr else { return false }
        var left = writing.draft.summary
        guard !left.trimmed().isEmpty else { return false }
        let texts =
            inSummary.compactMap(\.agentsSummaryText)
            + links.saved(pr).runs.filter { $0.summaryState == .drafted }.map(\.summary)
        for text in texts {
            guard let text = Self.text(Attribution.strip(text)),
                let rest = AgentReviewText.taking(text, outOf: left)
            else { return false }
            left = rest
        }
        return left.trimmed().isEmpty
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
        let origin = saved.origin(in: run)
        if origin.commit == bases.head, place.side == .right || origin.base == base {
            return .placed(place)
        }
        return anchor(saved) == nil ? .lost : finder.spot(saved.id)
    }

    // The lines as the agent saw them. nil when the round didn't keep them.
    private func anchor(_ saved: SavedFinding) -> Anchor? {
        guard let run, let place = saved.finding.place, let lines = saved.lines else { return nil }
        // A new line is one of the commit, whatever that was compared with.
        let origin = saved.origin(in: run)
        let base =
            origin.base
            ?? (place.side == .right ? files.comparison?.bases.base.mergeBases.first : nil)
        return base.map { Anchor(commit: origin.commit, base: $0, place: place, text: lines) }
    }

    func commit(of saved: SavedFinding) -> String {
        run.map { saved.origin(in: $0).commit.short } ?? ""
    }

    // What the agent says now about the one that a comment of yours was made from.
    func saved(for note: DraftNote) -> SavedFinding? {
        guard let id = note.finding, let pr = files.pr else { return nil }
        return links.saved(pr).runs.lazy.flatMap(\.findings).first { $0.id == id }
    }

    private struct Placed: Sendable, Equatable {
        var cards: [CardPlace] = []
        var lines: [FindingPlace] = []
    }

    private func take(_ new: Placed) {
        if new.cards != cards { cards = new.cards }
        if new.lines != lines { lines = new.lines }
    }

    func placeAgain() { take(placed()) }

    private func placed() -> Placed {
        guard files.changes == .shown else { return Placed() }
        // One you've just dismissed keeps its place for a line about that.
        let (open, dismissed) = (Set(open.map(\.id)), justDismissed)
        let shown = run?.findings.filter { open.contains($0.id) || $0.id == dismissed } ?? []
        return shown.reduce(into: Placed()) { all, saved in
            let spot = spot(saved)
            guard
                let card = finder.card(
                    .finding(saved.id), spot, path: saved.finding.place?.path)
            else { return }
            all.cards.append(card)
            // Under the file's header it's about no line you can see.
            if case .placed(let place) = spot, card.under != nil, saved.id != dismissed {
                all.lines.append(place)
            }
        }
    }

    // All of them, so one that you bring back later has its place too.
    private func lookUp() {
        finder.find(
            run?.findings.compactMap { saved in
                switch spot(saved) {
                case .looking, .lost: anchor(saved).map { (saved.id, $0) }
                case .whole, .placed, .changed: nil
                }
            } ?? [])
    }

    func tryAgain() {
        finder.tryAgain()
        lookUp()
    }

    // MARK: - Your words for it

    // A finding's ID, or nil for the agent's summary.
    package typealias Subject = String?

    private struct Box {
        // Whose turn it is for the keyboard goes by this (ReviewWriting).
        let id = UUID()
        // The review it's of. What you've typed is saved with that one.
        let run: String
        var text: String
        let before: String?
    }

    // The ones you're changing before they're in your draft. Each letter is saved with the finding
    // too, apart from an empty text, as that leaves nothing to read.
    private var boxes: [Subject: Box] = [:]

    // One of an earlier review isn't open any more, as the agent's new words aren't what you were
    // changing.
    private func opened(_ subject: Subject) -> Box? {
        boxes[subject].flatMap { $0.run == run?.id ? $0 : nil }
    }

    package func box(_ subject: Subject) -> UUID? { opened(subject)?.id }

    package func text(_ subject: Subject) -> String {
        if let box = opened(subject) { return box.text }
        guard let subject else { return summary ?? "" }
        return Attribution.strip(finding(subject)?.current.body ?? "")
    }

    package func edit(_ subject: Subject) {
        guard let run, writing.trouble?.stopsTyping != true else { return }
        if opened(subject) == nil {
            let before = subject == nil ? run.editedSummary : subject.flatMap(finding)?.edited
            boxes[subject] = Box(run: run.id, text: text(subject), before: before)
        }
        boxes[subject].map { writing.giveFocus($0.id) }
    }

    package func type(_ subject: Subject, _ text: String) {
        guard let box = opened(subject), box.text != text else { return }
        boxes[subject]?.text = text
        let agents = subject == nil ? run?.summary : subject.flatMap(finding)?.finding.body
        let isSame = agents.map { Attribution.strip($0) } == text
        save(subject, isSame || text.trimmed().isEmpty ? nil : text)
    }

    // It says what it said before, and Cmd+Z brings your change back.
    package func cancel(_ subject: Subject) {
        guard let box = opened(subject) else { return }
        let new = edited(subject)
        shut(subject)
        put(box.before, for: subject, insteadOf: new)
    }

    private func edited(_ subject: Subject) -> String? {
        guard let subject else { return run?.editedSummary }
        return finding(subject)?.edited
    }

    private func put(_ text: String?, for subject: Subject, insteadOf other: String?) {
        guard text != other, edited(subject) == other else { return }
        save(subject, text)
        files.undo.registerUndo(withTarget: self) { $0.put(other, for: subject, insteadOf: text) }
    }

    private func save(_ subject: Subject, _ text: String?) {
        guard let pr = files.pr, let run else { return }
        links.type(pr) { $0.change(run: run.id) { $0.edit(subject, text) } }
    }

    private func shut(_ subject: Subject) {
        guard let box = boxes.removeValue(forKey: subject) else { return }
        writing.tookFocus(box.id)
        writing.leave()
    }

    // MARK: - What you do with it

    // Add to draft, on one with a line or without, or on the agent's summary.
    package func add(_ subject: Subject) {
        guard opened(subject)?.text.trimmed().isEmpty != true else { return }
        if let subject {
            guard let saved = open.first(where: { $0.id == subject }) else { return }
            if goesInSummary(saved) { addToSummary(subject) } else { addToReview(subject) }
        } else {
            addToSummary()
        }
    }

    // Why it can't go into your draft, or nil when it can.
    package func whyNot(_ saved: SavedFinding) -> String? {
        if let trouble = writing.trouble, trouble.stopsTyping { return trouble.message }
        if goesInSummary(saved) { return whyNoSummary }
        if case .placed(let place) = spot(saved), let why = writing.refusal(place) {
            return why.message
        }
        return target(saved) == nil ? WritingText.Refusal.outside.message : nil
    }

    // GitHub takes no comment on it, as it's about the whole pull request or about lines that
    // aren't in the diff.
    private func goesInSummary(_ saved: SavedFinding) -> Bool {
        switch spot(saved) {
        case .whole: true
        case .placed(let place):
            writing.refusal(place) == .outside && (!saved.finding.onDiff || hasHunks(place.path))
        case .looking, .changed, .lost: !saved.finding.onDiff
        }
    }

    // Git can be too slow for the hunks of a file, and then only its whole diff says what's
    // outside.
    private func hasHunks(_ path: String) -> Bool {
        files.comparison?.unread.contains(path) != true || files.wholeDiff(path) != nil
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
        guard let saved = open.first(where: { $0.id == id }), !goesInSummary(saved),
            whyNot(saved) == nil, let anchor = target(saved)
        else { return }
        shut(id)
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

    // The same for a finding that can't be a comment.
    package func addToSummary(_ id: String) {
        guard let saved = open.first(where: { $0.id == id }), goesInSummary(saved),
            let text = saved.summaryText
        else { return }
        put(text, of: id)
    }

    private func put(_ text: String, of id: String?) {
        guard let pr = files.pr, let run = run?.id, whyNoSummary == nil else { return }
        shut(id)
        let before = id.flatMap(finding)?.state
        let new = AgentReviewText.adding(text, to: writing.draft.summary)
        links.type(pr) {
            $0.draft.summary = new.all
            if let id {
                $0.putInSummary(id)
            } else {
                $0.change(run: run) { $0.markSummary(.drafted) }
            }
        }
        files.undo.registerUndo(withTarget: self) {
            $0.takeOut(new.added, text, of: id, before, run)
        }
        take(placed())
    }

    // Cmd+Z. Only what was put in goes, and what you've typed since stays. Once you've changed the
    // text itself it's yours, so nothing happens.
    private func takeOut(
        _ added: String, _ text: String, of id: String?, _ before: SavedFinding.State?,
        _ run: String
    ) {
        guard let pr = files.pr, whyNoSummary == nil,
            let left = AgentReviewText.taking(added, outOf: writing.draft.summary)
        else { return }
        links.type(pr) {
            $0.draft.summary = left
            if let id, let before { $0.mark(id, before) }
            if id == nil { $0.change(run: run) { $0.markSummary(.open) } }
        }
        files.undo.registerUndo(withTarget: self) { $0.put(text, of: id) }
        take(placed())
    }

    package func dismiss(_ id: String) { mark(id, .dismissed) }
    // A rule you made of it goes too, and one that merely covers it stays.
    package func bringBack(_ id: String) {
        mark(id, .open)
        if finding(id)?.state == .open, let rule = rule(from: id) { delete(rule) }
    }

    // Cmd+Z in the code takes it back, but not once it has gone into your draft since.
    private func mark(
        _ id: String, _ state: SavedFinding.State, insteadOf old: SavedFinding.State? = nil
    ) {
        guard let pr = files.pr, let before = finding(id)?.state, before != state,
            old == nil || old == before, writing.trouble?.stopsTyping != true
        else { return }
        shut(id)
        links.type(pr) { $0.mark(id, state) }
        files.undo.registerUndo(withTarget: self) { $0.mark(id, before, insteadOf: state) }
        take(placed())
    }
}
