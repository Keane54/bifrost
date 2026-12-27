// The comments you've sent, in the conversations of the open pull request: what you may do about
// each, and what you're changing (docs/behaviour/review-window.md, "Changing what you've sent").
// - New words for one are in the pull request's file with every letter, like everything you type.
//   They only go with a click of their own, and never with your draft.
// - OwnChanges sends them. Without it, as in Bifrost Inside, which only reads, there's nothing here
//   to click.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class SentComments {
    private struct Seen: Equatable {
        var yours: [NodeID] = []
        var results: [NodeID: OwnChangeResult] = [:]
    }

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    @ObservationIgnored private let writing: ReviewWriting

    // What GitHub lets you do. It's asked for apart from the conversations, so an error there only
    // costs these buttons.
    private var known: [NodeID: SentComment] = [:]
    @ObservationIgnored private var asked: Set<NodeID> = []
    private var open: Set<UUID> = []
    // The results that something has been done about.
    @ObservationIgnored private var handled: [NodeID: OwnChangeResult] = [:]
    @ObservationIgnored private var follow: Task<Void, Never>?
    // A test waits for them.
    @ObservationIgnored package private(set) var reading: Task<Void, Never>?
    @ObservationIgnored package private(set) var sending: Task<Void, Never>?

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts, writing: ReviewWriting) {
        self.links = links
        self.files = files
        self.facts = facts
        self.writing = writing
        let changes = Observations { [weak self] in self?.seen }
        follow = Task { [weak self] in
            for await seen in changes {
                guard let self, let seen else { continue }
                ask(seen.yours)
                handled = handled.filter { seen.results[$0.key] != nil }
                for (id, result) in seen.results { await handle(id, result) }
            }
        }
    }

    isolated deinit {
        follow?.cancel()
        reading?.cancel()
    }

    // MARK: - What there is

    private var changes: OwnChanges? { links.ownChanges?() }

    private var seen: Seen {
        guard let pr = files.pr, let changes, let account = links.list().account?.lowercased(),
            let talk = facts.talk?.value
        else { return Seen() }
        var results: [NodeID: OwnChangeResult] = [:]
        for (place, result) in changes.results where place.pr == pr {
            if let id = place.comment { results[id] = result }
        }
        let yours = talk.prThreads.flatMap(\.comments).filter {
            $0.author.login.lowercased() == account
        }
        return Seen(yours: yours.map(\.id), results: results)
    }

    private func comment(_ id: NodeID) -> PRComment? {
        facts.talk?.value?.prThreads.lazy.flatMap(\.comments).first { $0.id == id }
    }

    private func result(_ id: NodeID) -> OwnChangeResult? {
        files.pr.flatMap { changes?.results[OwnChanges.Place($0, id)] }
    }

    package var edits: [CommentEdit] { files.pr.map { links.saved($0).edits } ?? [] }
    package func edit(of id: NodeID) -> CommentEdit? { edits.first { $0.comment == id } }
    package func isOpen(_ edit: CommentEdit) -> Bool { open.contains(edit.id) }
    var hasOpenBox: Bool { !open.isEmpty }

    package func canEdit(_ id: NodeID) -> Bool {
        changes != nil && known[id]?.canEdit == true && comment(id) != nil
    }
    package func canDelete(_ id: NodeID) -> Bool {
        changes != nil && known[id]?.canDelete == true && comment(id) != nil
    }

    // On its way, or done and the conversation is being read again.
    package func isBusy(_ id: NodeID) -> Bool {
        guard let pr = files.pr, let changes else { return false }
        if changes.running.contains(OwnChanges.Place(pr, id)) { return true }
        if case .done? = result(id) { return true } else { return false }
    }

    package func isInDoubt(_ id: NodeID) -> Bool {
        files.pr.flatMap { changes?.isInDoubt(OwnChanges.Place($0, id)) } ?? false
    }

    package func message(_ id: NodeID) -> String? {
        isBusy(id) ? "Sending\u{2026}" : result(id)?.message
    }

    // What GitHub has, when that isn't what you started from.
    package func theirs(_ edit: CommentEdit) -> String? {
        var now = comment(edit.comment)?.body
        if case .changed(let text)? = result(edit.comment) { now = text }
        guard let now, !ReplyText.isSame(now, as: edit.was) else { return nil }
        return now
    }

    // The words of a comment that was deleted on GitHub meanwhile. While GitHub gives only a part
    // of the conversations, nobody can tell.
    package var lost: [CommentEdit] {
        guard let talk = facts.talk?.value, !talk.truncated else { return [] }
        let there = Set(talk.prThreads.flatMap(\.comments).map(\.id))
        return edits.filter { !there.contains($0.comment) && !$0.isNothing }
    }

    // The words of the comment as they are on GitHub, with what a template hides in them.
    package func text(_ id: NodeID) -> String? { comment(id)?.body }

    // MARK: - The pull request

    // Boxes close, and one without a change of yours is gone.
    func left() {
        open = []
        if edits.contains(where: \.isNothing) { change { $0.removeAll(where: \.isNothing) } }
    }

    func opened() {
        reading?.cancel()
        known = [:]
        asked = []
        handled = [:]
        if let pr = files.pr, let changes {
            for place in changes.results.keys where place.pr == pr { changes.forget(place) }
        }
        left()
    }

    private func change(_ body: (inout [CommentEdit]) -> Void) {
        guard let pr = files.pr else { return }
        links.type(pr) { body(&$0.edits) }
        writing.changed()
    }

    // Asks what you may do about the ones that are new here. One that fails is asked for again
    // after the next look at GitHub.
    private func ask(_ yours: [NodeID]) {
        let new = yours.filter { !asked.contains($0) }
        guard !new.isEmpty, let changes else { return }
        asked.formUnion(new)
        let before = reading
        reading = Task {
            await before?.value
            guard !Task.isCancelled else { return }
            let answer = try? await changes.comments(new)
            guard !Task.isCancelled else { return }
            if let answer { known.merge(answer) { $1 } } else { asked.subtract(new) }
        }
    }

    // MARK: - Writing

    package func edit(_ id: NodeID) {
        guard writing.trouble?.stopsTyping != true else { return }
        let edit: CommentEdit
        if let old = self.edit(of: id) {
            edit = old
        } else {
            guard canEdit(id), let body = comment(id)?.body else { return }
            files.pr.map { changes?.forget(OwnChanges.Place($0, id)) }
            edit = CommentEdit(comment: id, was: body, text: body)
            change { $0.append(edit) }
        }
        open.insert(edit.id)
        writing.giveFocus(edit.id)
    }

    package func type(_ edit: UUID, _ text: String) {
        guard edits.first(where: { $0.id == edit })?.text != text else { return }
        change { edits in
            if let at = edits.firstIndex(where: { $0.id == edit }) { edits[at].text = text }
        }
    }

    // What you've changed stays.
    package func close(_ edit: UUID) {
        change { $0.removeAll { $0.id == edit && $0.isNothing } }
        shut(edit)
    }

    // Cmd+Z in the code brings it back.
    package func discard(_ edit: UUID) {
        if let old = edits.first(where: { $0.id == edit }), !old.isNothing {
            files.undo.registerUndo(withTarget: self) { $0.bringBack(old) }
        }
        change { $0.removeAll { $0.id == edit } }
        shut(edit)
    }

    private func bringBack(_ edit: CommentEdit) {
        guard self.edit(of: edit.comment) == nil else { return }
        change { $0.append(edit) }
        files.undo.registerUndo(withTarget: self) { $0.discard(edit.id) }
    }

    private func shut(_ edit: UUID) {
        open.remove(edit)
        writing.tookFocus(edit)
        writing.leave()
    }

    // MARK: - The clicks

    // theirs: what the button said it would replace, when that isn't what you started from.
    package func save(_ edit: CommentEdit, over theirs: String?, click: UserClick) {
        guard !edit.isNothing else { return }
        send(.edit(edit.comment, from: theirs ?? edit.was, to: edit.text), click: click)
    }

    // text: what the question said.
    package func delete(_ id: NodeID, text: String, click: UserClick) {
        send(.delete(id, text: text), click: click)
    }

    private func send(_ change: OwnChange, click: UserClick) {
        guard let pr = files.pr, let changes, let id = change.comment, !isBusy(id),
            !isInDoubt(id)
        else { return }
        handled[id] = nil
        sending = Task {
            await changes.make(change, on: pr, click: click)
            guard files.pr == pr, let result = result(id) else { return }
            await handle(id, result)
        }
    }

    // It has no way to send anything.
    package func checkAgain() {
        guard let changes else { return }
        sending = Task { await changes.check() }
    }

    // The conversation is read again before anything here goes away, so the old words are never up
    // as if nothing had happened. When that doesn't work, it waits for the next read that does.
    private func handle(_ id: NodeID, _ result: OwnChangeResult) async {
        guard handled[id] != result, let pr = files.pr else { return }
        handled[id] = result
        switch result {
        case .done(let change):
            guard await facts.freshTalk() else {
                handled[id] = nil
                return
            }
            guard files.pr == pr else { return }
            settled(change)
            changes?.clear(OwnChanges.Place(pr, id))
        case .changed, .gone: facts.read()
        case .switchedOff, .busy, .notOpen, .asksOthers, .notAllowed, .failed, .notConfirmed,
            .notThere:
            break
        }
    }

    private func settled(_ change: OwnChange) {
        guard let id = change.comment, let edit = edit(of: id) else { return }
        if case .edit(_, _, let text) = change, edit.text != text {
            // You went on writing while it was on its way.
            self.change { edits in
                if let at = edits.firstIndex(where: { $0.id == edit.id }) { edits[at].was = text }
            }
            return
        }
        self.change { $0.removeAll { $0.id == edit.id } }
        guard open.contains(edit.id) else { return }
        // You may be writing in another box by now, and that one keeps the keyboard.
        if writing.focus == edit.id || writing.hasKeyboard(edit.id) { return shut(edit.id) }
        open.remove(edit.id)
    }
}
