// Your private notes on the open pull request (docs/behaviour/review-window.md, "Notes"): what you
// write in them, where each one stands, and making a comment of one.
// - Like a comment, a note is in the pull request's file with every letter, and its box keeps
//   nothing itself.
// - They're never sent. A note only gets out of here when you add it to your draft, and then it
//   isn't a note any more.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewNotes {
    // Where a note's box is. The panel and the code show the same notes beside each other, Feedback
    // has the ones about the whole, and only one of them can have the box.
    package enum Side: Sendable { case code, panel, feedback }

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let writing: ReviewWriting
    @ObservationIgnored private let findings: ReviewFindings
    @ObservationIgnored private let finder: LineFinder

    // What stands between the lines of the code.
    package private(set) var cards: [CardPlace] = []
    private var open: [UUID: Side] = [:]
    // What each said when you opened it.
    @ObservationIgnored private var before: [UUID: String] = [:]
    @ObservationIgnored private var follow: Task<Void, Never>?

    init(
        links: ReviewPageLinks, files: FilesPage, writing: ReviewWriting, findings: ReviewFindings
    ) {
        self.links = links
        self.files = files
        self.writing = writing
        self.findings = findings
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

    // MARK: - What there is

    package var all: [PrivateNote] { files.pr.map { links.saved($0).notes } ?? [] }
    package func note(_ id: UUID) -> PrivateNote? { all.first { $0.id == id } }
    package func isOpen(_ id: UUID, in side: Side) -> Bool { open[id] == side }

    // Why nothing can be written now, or nil.
    package var trouble: String? {
        writing.trouble.flatMap { $0.stopsTyping ? $0.message : nil }
    }

    // MARK: - Where they stand

    func spot(_ note: PrivateNote) -> LineSpot {
        guard let anchor = note.anchor else { return .whole }
        guard let bases = files.comparison?.bases, let base = bases.base.mergeBases.first
        else { return .looking }
        return anchor.isPlaced(on: bases.head, base: base)
            ? .placed(anchor.place) : finder.spot(note.id.uuidString)
    }

    // You're writing one on those lines, so the menu of the selection would be over it.
    func isWriting(at place: FindingPlace) -> Bool {
        all.contains { open[$0.id] == .code && spot($0) == .placed(place) }
    }

    private func placed() -> [CardPlace] {
        guard files.changes == .shown else { return [] }
        return all.compactMap {
            finder.card(.privateNote($0.id), spot($0), path: $0.anchor?.place.path)
        }
    }

    private func take(_ new: [CardPlace]) { if new != cards { cards = new } }

    private func lookUp() {
        finder.find(
            all.compactMap { note in
                switch spot(note) {
                case .looking, .lost: note.anchor.map { (note.id.uuidString, $0) }
                case .whole, .placed, .changed: nil
                }
            })
    }

    func tryAgain() {
        finder.tryAgain()
        lookUp()
    }

    private func change(_ body: (inout [PrivateNote]) -> Void) {
        guard let pr = files.pr else { return }
        links.type(pr) { body(&$0.notes) }
        take(placed())
        writing.moved()
    }

    // MARK: - The pull request

    // You go to another pull request, or close the window. Every box closes, and an empty one goes,
    // but one that had a text says that again, as Cmd+Z doesn't go along.
    func left() {
        for (id, old) in before where note(id)?.isNothing == true { type(id, old) }
        open = [:]
        before = [:]
        if all.contains(where: \.isNothing) { change { $0.removeAll(where: \.isNothing) } }
    }

    func opened() {
        finder.reset()
        // An empty one is left when Bifrost quit with it open.
        left()
        take(placed())
    }

    // MARK: - Writing

    // N, or a menu of the selection.
    package func write() {
        // Out of sight, the first press only shows where you are.
        guard let place = writing.current else { return files.goToCaret() }
        write(on: place)
    }

    package func write(on place: FindingPlace) {
        guard files.comparison != nil else { return }
        let place = writing.plain(place)
        // The one you have there goes on.
        if let note = all.first(where: { spot($0) == .placed(place) }) {
            files.bringUp(place)
            return edit(note.id, in: .code)
        }
        if let why = refusal(place) {
            return writing.refuse(ReviewWriting.Refused(place: place, why: why))
        }
        guard let anchor = writing.anchor(place) else { return }
        if writing.refused != nil { writing.refuse(nil) }
        begin(PrivateNote(anchor: anchor, text: ""), in: .code)
        files.bringUp(place)
    }

    // One about the whole pull request, from the panel or on Feedback.
    package func writeOnAll(in side: Side = .panel) {
        guard files.pr != nil, trouble == nil else { return }
        if let note = all.first(where: { $0.anchor == nil && $0.isNothing }) {
            return edit(note.id, in: side)
        }
        begin(PrivateNote(anchor: nil, text: ""), in: side)
    }

    // Any line that's in the pull request can have one, also where GitHub takes no comment and when
    // it's merged. Only the left side of another comparison has lines it doesn't know.
    private func refusal(_ place: FindingPlace) -> WritingText.Refusal? {
        if let trouble = writing.trouble, trouble.stopsTyping { return .draft(trouble) }
        guard place.side == .left else { return nil }
        if files.sinceViewed.contains(place.path) { return .wholeDiff }
        return files.comparison?.scope == .sinceReview ? .allChanges : nil
    }

    private func begin(_ note: PrivateNote, in side: Side) {
        open[note.id] = side
        writing.giveFocus(note.id)
        change { $0.append(note) }
    }

    package func edit(_ id: UUID, in side: Side) {
        guard let note = note(id) else { return }
        if open[id] == nil { before[id] = note.text }
        open[id] = side
        writing.giveFocus(id)
        writing.moved()
    }

    // Every letter comes here, and goes to the file at once.
    package func type(_ id: UUID, _ text: String) {
        guard let note = note(id), note.text != text else { return }
        change { notes in
            if let at = notes.firstIndex(where: { $0.id == id }) { notes[at].text = text }
        }
    }

    // The text stays. Only an empty one goes, and when it had a text before, Cmd+Z in the code
    // brings that back.
    package func close(_ id: UUID) {
        if var note = note(id), note.isNothing {
            note.text = before[id] ?? ""
            remove(note)
        }
        shut(id)
    }

    package func delete(_ id: UUID) {
        if let note = note(id) { remove(note) }
        shut(id)
    }

    private func shut(_ id: UUID) {
        open[id] = nil
        before[id] = nil
        writing.moved()
        writing.tookFocus(id)
        writing.leave()
    }

    private func remove(_ note: PrivateNote) {
        if !note.isNothing {
            files.undo.registerUndo(withTarget: self) { $0.bringBack(note) }
        }
        change { $0.removeAll { $0.id == note.id } }
    }

    private func bringBack(_ note: PrivateNote) {
        change { $0.append(note) }
        files.undo.registerUndo(withTarget: self) { $0.delete(note.id) }
    }

    // MARK: - Into your draft

    // Why it can't go into your draft, or nil when it can. A comment on lines that have changed can
    // be made, and then waits for you to place it.
    package func whyNot(_ note: PrivateNote) -> String? {
        if let trouble { return trouble }
        return switch spot(note) {
        case .whole: findings.whyNoSummary
        case .placed(let place): writing.refusal(place)?.message
        case .looking, .changed, .lost: nil
        }
    }

    // It becomes a comment of yours like any other, with the same ID, so Cmd+Z finds it again.
    package func addToReview(_ id: UUID) {
        guard let pr = files.pr, let note = note(id), !note.isNothing, whyNot(note) == nil,
            var anchor = note.anchor
        else { return }
        if case .placed(let place) = spot(note), let bases = files.comparison?.bases,
            let base = bases.base.mergeBases.first
        {
            anchor = Anchor(commit: bases.head, base: base, place: place, text: anchor.text)
        }
        let comment = DraftNote(id: id, anchor: anchor, text: note.text, finished: true)
        links.type(pr) {
            $0.notes.removeAll { $0.id == id }
            $0.changeDraft { $0.comments.append(comment) }
        }
        files.undo.registerUndo(withTarget: self) { $0.makeNote(id) }
        gone(id)
    }

    // Cmd+Z. It's the note again, with the words the comment has by now. One that's on its way to
    // GitHub stays a comment.
    private func makeNote(_ id: UUID) {
        guard let pr = files.pr, !writing.isLocked(id), let comment = writing.note(id)
        else { return }
        links.type(pr) {
            $0.changeDraft { $0.comments.removeAll { $0.id == id } }
            $0.notes.append(PrivateNote(id: id, anchor: comment.anchor, text: comment.text))
        }
        files.undo.registerUndo(withTarget: self) { $0.addToReview(id) }
        gone(id)
    }

    // One about the whole pull request goes after what's in your summary.
    package func addToSummary(_ id: UUID) {
        guard let pr = files.pr, let note = note(id), !note.isNothing, note.anchor == nil,
            whyNot(note) == nil
        else { return }
        let new = AgentReviewText.adding(note.text, to: writing.draft.summary)
        links.type(pr) {
            $0.draft.summary = new.all
            $0.notes.removeAll { $0.id == id }
        }
        files.undo.registerUndo(withTarget: self) { $0.takeOut(new.added, note) }
        gone(id)
    }

    // Cmd+Z. Once you've changed the text in the summary it's part of that, so nothing happens.
    private func takeOut(_ added: String, _ note: PrivateNote) {
        guard let pr = files.pr, findings.whyNoSummary == nil,
            let left = AgentReviewText.taking(added, outOf: writing.draft.summary)
        else { return }
        links.type(pr) {
            $0.draft.summary = left
            $0.notes.append(note)
        }
        files.undo.registerUndo(withTarget: self) { $0.addToSummary(note.id) }
    }

    private func gone(_ id: UUID) {
        open[id] = nil
        before[id] = nil
        take(placed())
        writing.moved()
    }
}
