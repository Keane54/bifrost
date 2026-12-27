// Everything you write in the review window (docs/behaviour/review-window.md, "Writing"): comments,
// replies and ticks to resolve, and where each stands in the code.
// - It has no text of its own. Each letter goes into your draft in the pull request's file, so
//   whatever closes a box, there's nothing in it to lose. A box is only open or shut.
// - Nothing here goes to GitHub.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewWriting {
    package struct Answers: Sendable, Equatable {
        // The ones you're answering: with a reply, with a tick, or by changing what you've sent.
        var conversations: Set<NodeID> = []
        var ticked: Set<NodeID> = []
        // Their tick is on its way, so it stays.
        var locked: Set<NodeID> = []
        // Your sent comments that you're changing.
        var edited: Set<NodeID> = []
        // A box of this draft is open.
        var hasBox = false
    }

    package struct Refused: Equatable {
        package var place: FindingPlace
        package var why: WritingText.Refusal
    }

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts

    // What stands between the lines of the code, in its order.
    package private(set) var cards: [CardPlace] = []
    // The lines the conversations and your comments are about, for the ones that stand under them.
    package private(set) var lines: [FindingPlace] = []
    // A box stands where the menu under the selection would be. It's kept and not worked out by the
    // view, as that would then draw the code again with every letter.
    package private(set) var hidesMenu = false
    // The lines the open boxes are about, kept for the same reason.
    package private(set) var picked: [FindingPlace] = []
    // What the conversations have of your draft. It's kept for the same reason: a page with a
    // hundred of them would draw each again with every letter you type in one.
    package private(set) var answers = Answers()
    // The line you wanted to comment on that takes none.
    package private(set) var refused: Refused?
    // The box that takes the keyboard as soon as it's there. Until then a letter is nobody's.
    package private(set) var focus: UUID?
    private var open: Set<UUID> = []
    // What a finished text said when you opened it again. While it still says that it's finished.
    @ObservationIgnored private var before: [UUID: String] = [:]
    // What your draft says about the whole pull request. GitHub has one text for that, the summary
    // of the review, so it's edited like a comment but has no ID of its own.
    package static let summary = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    // The comparison your draft was last moved to.
    private var movedTo: UUID?
    package private(set) var isMoving = false
    package private(set) var moveProblem: String?
    // Something to say about a conversation, under it.
    package private(set) var says: [NodeID: String] = [:]

    // Where the conversations are in the version that's up. After a push GitHub gives the lines of
    // the new one, and nothing may move while you still read the old.
    @ObservationIgnored private var known: (head: CommitID, places: [NodeID: FindingPlace?])?
    @ObservationIgnored private var follow: Task<Void, Never>?
    @ObservationIgnored private var followTicks: Task<Void, Never>?
    // The work that runs. A test waits for it.
    @ObservationIgnored package private(set) var moving: Task<Void, Never>?
    // Gives the keyboard back, once a box is done with it.
    @ObservationIgnored var leave: () -> Void = {}
    // Whether you're typing in that box now.
    @ObservationIgnored var hasKeyboard: (UUID) -> Bool = { _ in false }
    // Something else stands under that line already.
    @ObservationIgnored var isCovered: (FindingPlace) -> Bool = { _ in false }

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts) {
        self.links = links
        self.files = files
        self.facts = facts
        files.onPressed = { [weak self] in self?.comment(on: $0) }
        files.onMoved = { [weak self] in self?.moved() }
        // GitHub, another comparison and the sheet change what's to be shown as well.
        let changes = Observations { [weak self] in self?.placed() }
        follow = Task { [weak self] in
            for await new in changes { new.map { self?.take($0) } }
        }
        let lost = Observations { [weak self] in self?.lostTicks ?? [] }
        followTicks = Task { [weak self] in
            for await gone in lost where !gone.isEmpty {
                self?.change { $0.resolves.removeAll { gone.contains($0.conversation) } }
            }
        }
    }

    isolated deinit { stop() }

    // The window closed. The next one has a page of its own on the same draft, and this one would
    // take out a tick on a conversation it never heard of.
    func stop() {
        follow?.cancel()
        followTicks?.cancel()
    }

    // MARK: - The draft

    private var saved: SavedReview { files.pr.map(links.saved) ?? SavedReview() }
    package var draft: ReviewDraft { saved.draft }
    package var trouble: DraftTrouble? { files.pr.flatMap(links.draftTrouble) }

    package func note(_ id: UUID) -> DraftNote? { draft.comments.first { $0.id == id } }
    package func reply(in conversation: NodeID) -> DraftReply? {
        draft.replies.first { $0.conversation == conversation }
    }
    package func isTicked(_ conversation: NodeID) -> Bool {
        draft.resolves.contains { $0.conversation == conversation }
    }
    // You've said something to it or ticked it, and Bifrost keeps what was newest there for that.
    // So it's shown whole from then on, or that would be something you haven't seen.
    package func isAnswering(_ conversation: NodeID) -> Bool {
        answers.conversations.contains(conversation)
    }

    private func answersNow() -> Answers {
        let (saved, draft) = (saved, draft)
        var now = Answers()
        now.ticked = Set(draft.resolves.map(\.conversation))
        now.edited = Set(saved.edits.map(\.comment))
        now.conversations = now.ticked.union(draft.replies.map(\.conversation))
        if !now.edited.isEmpty {
            for full in facts.talk?.value?.threads ?? []
            where full.thread.comments.contains(where: { now.edited.contains($0.id) }) {
                now.conversations.insert(full.thread.id)
            }
        }
        now.locked = Set(
            sent.compactMap { if case .resolve(let tick) = $0 { tick.conversation } else { nil } })
        now.hasBox =
            open.contains(Self.summary)
            || (draft.comments.map(\.id) + draft.replies.map(\.id)).contains(where: open.contains)
        return now
    }

    // You've changed a sent comment (SentComments), or a box opened or closed.
    func changed() { take(placed()) }

    // Replies to conversations that GitHub doesn't have any more. While it gives only a part of
    // them, nobody can tell.
    package var lostReplies: [DraftReply] {
        guard let talk = facts.talk?.value, !talk.truncated else { return [] }
        let there = Set(talk.threads.map(\.thread.id))
        return draft.replies.filter { !there.contains($0.conversation) }
    }

    // Ticks of conversations that GitHub doesn't have any more. There's nothing left to resolve and
    // nowhere to untick them, and one would hold the whole submission.
    private var lostTicks: [NodeID] {
        // One you've ticked since can be missing from an older read.
        guard facts.isTalkNew, let talk = facts.talk?.value, !talk.truncated, talk.key == files.pr
        else { return [] }
        let there = Set(talk.threads.map(\.thread.id))
        return draft.resolves.map(\.conversation).filter {
            !there.contains($0) && !isLocked($0)
        }
    }

    package func thread(_ id: NodeID) -> FullThread? {
        facts.talk?.value?.threads.first { $0.thread.id == id }
    }

    package func isOpen(_ id: UUID) -> Bool { open.contains(id) }
    // Nothing you type in one that's being sent would be kept.
    package func hasBox(_ id: UUID) -> Bool { isOpen(id) && !isLocked(id) }

    // A part of a submission that isn't done yet stays as it was sent.
    package func isLocked(_ id: UUID) -> Bool {
        if id == Self.summary { return saved.submission?.isOpen ?? false }
        return sent.contains {
            switch $0 {
            case .review(let review): review.notes.contains(id)
            case .reply(let reply): reply.draft == id
            default: false
            }
        }
    }
    package func isLocked(_ conversation: NodeID) -> Bool {
        sent.contains {
            if case .resolve(let tick) = $0 { tick.conversation == conversation } else { false }
        }
    }
    private var sent: [Submission.Operation.Content] {
        guard let submission = saved.submission, submission.isOpen else { return [] }
        return submission.operations.compactMap(\.content)
    }

    private func change(_ body: (inout ReviewDraft) -> Void) {
        guard let pr = files.pr else { return }
        links.type(pr) { $0.changeDraft(body) }
        take(placed())
        moved()
    }

    // MARK: - The pull request

    // You go to another pull request, or close the window. Boxes with nothing in them go, and the
    // others are as you left them when you come back. A finished one you've emptied says again what
    // it said, as Cmd+Z doesn't go along.
    func left() {
        focus = nil
        for (id, old) in before where id != Self.summary && !old.trimmed().isEmpty {
            guard text(id)?.trimmed().isEmpty == true else { continue }
            type(id, old)
            open.remove(id)
            before[id] = nil
        }
        let empty =
            draft.comments.filter { $0.text.trimmed().isEmpty }.map(\.id)
            + draft.replies.filter { $0.text.trimmed().isEmpty }.map(\.id)
        guard !empty.isEmpty else { return }
        open.subtract(empty)
        change { draft in
            draft.comments.removeAll { empty.contains($0.id) }
            draft.replies.removeAll { empty.contains($0.id) }
        }
    }

    func opened() {
        moving?.cancel()
        isMoving = false
        refused = nil
        movedTo = nil
        moveProblem = nil
        says = [:]
        open.remove(Self.summary)
        before[Self.summary] = nil
        // An empty one is left when Bifrost quit with it open.
        left()
        take(placed())
        moved()
    }

    // A private note's box takes its turn for the keyboard here too, as only one can have it.
    func giveFocus(_ id: UUID) { focus = id }

    // Nothing waits for the keyboard any more.
    package func dropFocus() { if focus != nil { focus = nil } }

    // The box has the keyboard.
    package func tookFocus(_ id: UUID) { if focus == id { focus = nil } }

    // The line you're on is another one, or what stands under it is.
    func moved() {
        let place = files.reading.currentLine.map(plain)
        let hides =
            place.map { place in
                isCovered(place)
                    || draft.comments.contains { open.contains($0.id) && $0.anchor.place == place }
            } ?? false
        if hides != hidesMenu { hidesMenu = hides }
        let about = draft.comments.filter { open.contains($0.id) && isPlaced($0) }
            .map(\.anchor.place)
        if about != picked { picked = about }
    }

    // MARK: - A comment

    // The line a key acts on. In a folded file the caret waits at the header, and a box there would
    // be out of sight.
    var current: FindingPlace? {
        files.reading.currentLine.flatMap { files.file($0.path)?.folded == false ? $0 : nil }
    }

    // C, or a menu of the selection.
    package func comment() {
        // Out of sight, the first press only shows where you are.
        guard let place = current else { return files.goToCaret() }
        comment(on: place)
    }

    package func comment(on place: FindingPlace) {
        guard files.comparison != nil else { return }
        // One you haven't finished there goes on.
        if let note = draft.comments.first(where: {
            !$0.finished && $0.anchor.place == plain(place) && isPlaced($0)
        }) {
            files.bringUp(place)
            return edit(note.id)
        }
        if let why = refusal(place) {
            return refuse(Refused(place: place, why: why))
        }
        guard let anchor = anchor(place) else { return }
        refused = nil
        let note = DraftNote(anchor: anchor, text: "", finished: false)
        open.insert(note.id)
        focus = note.id
        change { $0.comments.append(note) }
        files.bringUp(place)
    }

    // A finding of the agent becomes a comment of yours. It's finished, as that's what you asked
    // for, and you can still edit it.
    func add(_ anchor: Anchor, _ text: String, finding: String) {
        guard !draft.comments.contains(where: { $0.finding == finding }) else { return }
        let note = DraftNote(anchor: anchor, text: text, finished: true, finding: finding)
        change { $0.comments.append(note) }
        files.undo.registerUndo(withTarget: self) { $0.delete(note.id) }
    }

    // A fix goes into your draft, with an answer in each conversation it's for and its Resolve
    // ticked. One you've written there already is the answer then, and one that waited for the fix
    // is finished again.
    func add(_ fix: DraftFix, answering conversations: [NodeID]) {
        let locked = Set(draft.replies.map(\.id).filter(isLocked))
        let ticks = Set(
            conversations.filter { canResolve($0) && !isLocked($0) && !isTicked($0) })
        change { draft in
            draft.include(fix)
            for conversation in conversations {
                guard let thread = thread(conversation), let seen = newest(conversation) else {
                    continue
                }
                if ticks.contains(conversation) {
                    draft.resolves.append(
                        ResolveTick(conversation: conversation, lastSeen: seen, fix: fix.id))
                }
                guard
                    let at = draft.replies.firstIndex(where: { $0.conversation == conversation })
                else {
                    guard thread.viewerCanReply else { continue }
                    draft.replies.append(
                        DraftReply(
                            conversation: conversation, lastSeen: seen, text: FixText.reply,
                            finished: true, fix: fix.id))
                    continue
                }
                let reply = draft.replies[at]
                if locked.contains(reply.id) { continue }
                if reply.fix == fix.id, !open.contains(reply.id), !reply.text.trimmed().isEmpty {
                    draft.replies[at].finished = true
                    draft.replies[at].lastSeen = seen
                }
                draft.replies[at].fix = fix.id
            }
        }
    }

    func canResolve(_ conversation: NodeID) -> Bool {
        thread(conversation).map { $0.viewerCanResolve && !$0.thread.isResolved } ?? false
    }

    // There's something to do about it, or something of yours to see.
    func hasAnswer(_ conversation: NodeID) -> Bool {
        guard let thread = thread(conversation) else { return false }
        return isAnswering(conversation) || thread.viewerCanReply || canResolve(conversation)
            || says[conversation] != nil
    }

    // These fixes leave your draft without having been pushed.
    func takeOut(_ fixes: [NodeID]) {
        change { draft in fixes.forEach { draft.takeOut($0) } }
    }

    // Says under the line why it can't be written on, or stops saying it.
    func refuse(_ new: Refused?) {
        refused = new
        take(placed())
    }

    package func dismissRefusal() {
        refuse(nil)
        leave()
    }

    // Why those lines can't take a comment, or nil.
    package func refusal(_ place: FindingPlace) -> WritingText.Refusal? {
        guard let comparison = files.comparison else { return nil }
        if let trouble, trouble.stopsTyping { return .draft(trouble) }
        if let state = facts.head?.value?.read.state, state != .open { return .notOpen(state) }
        let diff = files.wholeDiff(place.path)
        if place.side == .left || comparison.unread.contains(place.path) && diff == nil {
            if files.sinceViewed.contains(place.path) { return .wholeDiff }
            if comparison.scope == .sinceReview { return .allChanges }
        }
        return comparison.takes(plain(place), diff: diff) ? nil : .outside
    }

    // GitHub takes a range only when it has more than one line.
    func plain(_ place: FindingPlace) -> FindingPlace {
        var place = place
        if place.startLine == place.line { place.startLine = nil }
        return place
    }

    // The lines as they are now, with their text.
    func anchor(_ place: FindingPlace) -> Anchor? {
        guard let bases = files.comparison?.bases, let base = bases.base.mergeBases.first,
            let diff = files.file(place.path)?.diff
        else { return nil }
        let place = plain(place)
        let first = place.startLine ?? place.line
        guard first >= 1, first <= place.line, place.line <= diff.lineCount(place.side) else {
            return nil
        }
        let text = (first...place.line).map { diff.line($0, place.side) }
        return Anchor(
            commit: bases.head, base: base, place: place, text: text.joined(separator: "\n"))
    }

    // MARK: - A reply

    // R: answers the conversation on the line you're on.
    package func reply() {
        guard let place = current else { return files.goToCaret() }
        let lines = min(place.startLine ?? place.line, place.line)...place.line
        for card in cards.reversed() {
            guard let under = card.under, card.path == place.path, under.side == place.side,
                lines.contains(under.line),
                case .conversation(let id)? = WritingCardID(card.id),
                let thread = thread(id), !thread.thread.isResolved, thread.viewerCanReply
            else { continue }
            files.bringUp(FindingPlace(path: card.path, line: under.line, side: under.side))
            return reply(to: id)
        }
    }

    package func reply(to conversation: NodeID) {
        if let trouble, trouble.stopsTyping, reply(in: conversation) == nil {
            says[conversation] = trouble.message
            return
        }
        stopSaying(conversation)
        if let reply = reply(in: conversation) { return edit(reply.id) }
        guard let seen = newest(conversation) else { return }
        let reply = DraftReply(
            conversation: conversation, lastSeen: seen, text: "", finished: false)
        open.insert(reply.id)
        focus = reply.id
        change { $0.replies.append(reply) }
    }

    // It works again.
    private func stopSaying(_ conversation: NodeID) {
        if says[conversation] != nil { says[conversation] = nil }
    }

    // The newest thing that's been said there and that's on the screen. It's of the full read, as
    // only that one knows about edits.
    private func newest(_ conversation: NodeID) -> Date? {
        facts.talk?.value?.newestTime(of: conversation)
    }

    // MARK: - A box

    package func text(_ id: UUID) -> String? {
        if id == Self.summary { return draft.summary }
        return note(id)?.text ?? draft.replies.first { $0.id == id }?.text
    }

    package func edit(_ id: UUID) {
        guard !isLocked(id), let text = text(id) else { return }
        let isFinished =
            id == Self.summary
            || (note(id)?.finished ?? draft.replies.first { $0.id == id }?.finished ?? false)
        if isFinished, before[id] == nil { before[id] = text }
        open.insert(id)
        focus = id
        changed()
        moved()
    }

    // Every letter comes here, and goes to the draft at once.
    package func type(_ id: UUID, _ text: String) {
        guard !isLocked(id), self.text(id) != text else { return }
        let isFinished = before[id] == text
        change { draft in
            if id == Self.summary {
                draft.summary = text
            } else if let at = draft.comments.firstIndex(where: { $0.id == id }) {
                draft.comments[at].text = text
                draft.comments[at].finished = isFinished
            } else if let at = draft.replies.firstIndex(where: { $0.id == id }) {
                draft.replies[at].text = text
                draft.replies[at].finished = isFinished
            }
        }
    }

    // Add to draft: it goes with the next submission.
    package func finish(_ id: UUID) {
        guard let text = text(id), !text.trimmed().isEmpty, !isLocked(id) else { return close(id) }
        change { draft in
            if let at = draft.comments.firstIndex(where: { $0.id == id }) {
                draft.comments[at].finished = true
            } else if let at = draft.replies.firstIndex(where: { $0.id == id }) {
                draft.replies[at].finished = true
                // You want to say it without the fix, so it's a reply like any other.
                if draft.lacksFix(draft.replies[at]) { draft.replies[at].fix = nil }
                // You've had what was said there meanwhile right above it.
                if let seen = newest(draft.replies[at].conversation) {
                    draft.replies[at].lastSeen = seen
                }
            }
        }
        shut(id)
    }

    // You opened one that's in your draft already.
    package func isChanging(_ id: UUID) -> Bool { before[id] != nil }

    // It says what it said before, and Cmd+Z brings your change back.
    package func cancel(_ id: UUID) {
        guard let old = before[id], !isLocked(id), let new = text(id) else { return close(id) }
        put(old, in: id, insteadOf: new)
        shut(id)
    }

    // The sheet has the summary from here on, so its box goes with nothing left to put back. Cancel
    // would otherwise bring back what you've sent, or take away what you wrote in the sheet.
    func closeSummary() {
        open.remove(Self.summary)
        before[Self.summary] = nil
        changed()
        tookFocus(Self.summary)
    }

    private func put(_ text: String, in id: UUID, insteadOf other: String) {
        guard text != other, self.text(id) == other, !isLocked(id) else { return }
        change { draft in
            if id == Self.summary {
                draft.summary = text
            } else if let at = draft.comments.firstIndex(where: { $0.id == id }) {
                (draft.comments[at].text, draft.comments[at].finished) = (text, true)
            } else if let at = draft.replies.firstIndex(where: { $0.id == id }) {
                (draft.replies[at].text, draft.replies[at].finished) = (text, true)
            }
        }
        guard !other.trimmed().isEmpty else { return }
        files.undo.registerUndo(withTarget: self) { $0.put(other, in: id, insteadOf: text) }
    }

    // The text stays, as unfinished when you've changed it. Only an empty box is gone, and when it
    // was a finished one, Cmd+Z in the code brings it back as it was.
    package func close(_ id: UUID) {
        if text(id)?.trimmed().isEmpty == true {
            if let old = before[id] {
                type(id, old)
                keepForUndo(id)
            }
            remove(id)
        }
        shut(id)
    }

    private func shut(_ id: UUID) {
        open.remove(id)
        before[id] = nil
        changed()
        moved()
        tookFocus(id)
        leave()
    }

    // Cmd+Z in the code brings it back.
    package func delete(_ id: UUID) {
        guard !isLocked(id) else { return }
        keepForUndo(id)
        remove(id)
        shut(id)
    }

    private func keepForUndo(_ id: UUID) {
        if id == Self.summary {
            let text = draft.summary
            guard !text.trimmed().isEmpty else { return }
            files.undo.registerUndo(withTarget: self) { $0.bringBack(text) }
        } else if let note = note(id), !note.text.trimmed().isEmpty {
            files.undo.registerUndo(withTarget: self) { $0.bringBack(note) }
        } else if let reply = draft.replies.first(where: { $0.id == id }),
            !reply.text.trimmed().isEmpty
        {
            files.undo.registerUndo(withTarget: self) { $0.bringBack(reply) }
        }
    }

    private func remove(_ id: UUID) {
        change { draft in
            if id == Self.summary { draft.summary = "" }
            draft.comments.removeAll { $0.id == id }
            draft.replies.removeAll { $0.id == id }
        }
    }

    // After what you've written there since.
    private func bringBack(_ summary: String) {
        guard !isLocked(Self.summary) else { return }
        change { $0.summary = AgentReviewText.adding(summary, to: $0.summary).all }
        files.undo.registerUndo(withTarget: self) { $0.delete(Self.summary) }
    }

    private func bringBack(_ note: DraftNote) {
        // Its finding is in your draft again, or it has gone out.
        let findings = saved.runs.lazy.flatMap(\.findings)
        let state = findings.first { $0.id == note.finding }?.state
        if state == .drafted || state == .submitted { return }
        change { $0.comments.append(note) }
        files.undo.registerUndo(withTarget: self) { $0.delete(note.id) }
    }

    private func bringBack(_ reply: DraftReply) {
        // You may have begun another one there. Two in a conversation can't go, so they're one.
        if let other = self.reply(in: reply.conversation) {
            if isLocked(other.id) { return bringBackLater(reply) }
            let text = [reply.text, other.text].filter { !$0.trimmed().isEmpty }
            type(other.id, text.joined(separator: "\n\n"))
        } else {
            change { $0.replies.append(reply) }
            files.undo.registerUndo(withTarget: self) { $0.delete(reply.id) }
        }
    }

    // The other one is on its way, so this waits for another Cmd+Z. Until the one that's running is
    // over, that would be for Redo.
    private func bringBackLater(_ reply: DraftReply) {
        let pr = files.pr
        Task { [weak self] in
            guard let self, files.pr == pr else { return }
            files.undo.registerUndo(withTarget: self) { $0.bringBack(reply) }
        }
    }

    // Puts the lines into the box as a suggestion. GitHub takes one for new lines only.
    package func suggest(_ id: UUID) {
        guard let note = note(id), note.anchor.place.side == .right else { return }
        type(id, WritingText.suggesting(note.anchor.text, after: note.text))
        focus = id
    }

    // MARK: - Resolve

    // Only a tick in the draft. It has the newest that was on the screen, so a question that comes
    // later is seen before it goes.
    package func resolve(_ conversation: NodeID, _ isOn: Bool) {
        guard !isLocked(conversation) else { return }
        if isOn, let trouble, trouble.stopsTyping {
            says[conversation] = trouble.message
            return
        }
        stopSaying(conversation)
        let seen = newest(conversation)
        change { draft in
            draft.resolves.removeAll { $0.conversation == conversation }
            if isOn, let seen {
                draft.resolves.append(ResolveTick(conversation: conversation, lastSeen: seen))
            }
        }
    }

    // MARK: - After a push

    // The comments with a text whose lines aren't surely the ones on the screen.
    package var unplaced: [DraftNote] {
        guard let bases = files.comparison?.bases, let base = bases.base.mergeBases.first
        else { return [] }
        return draft.notPlaced(on: bases.head, base: base).filter { !$0.text.trimmed().isEmpty }
    }

    package func isPlaced(_ note: DraftNote) -> Bool {
        guard let bases = files.comparison?.bases, let base = bases.base.mergeBases.first
        else { return true }
        return !draft.notPlaced(on: bases.head, base: base).contains { $0.id == note.id }
    }

    // Your draft was moved to this comparison, so what's left are lines that have changed.
    package var hasMoved: Bool { movedTo == files.comparisonID }

    // Moves the whole draft to the version that's up. A comment whose lines read otherwise stays,
    // and you say where it goes.
    package func moveDraft() {
        guard !isMoving, let pr = files.pr, let comparison = files.comparison,
            let base = comparison.bases.base.mergeBases.first
        else { return }
        let (id, head, now) = (files.comparisonID, comparison.bases.head, draft)
        let from = now.notPlaced(on: head, base: base).map(\.anchor)
        isMoving = true
        moveProblem = nil
        moving = Task { [links] in
            do {
                // All at once, as the comments on one file share the work.
                let to = try await links.move(pr, from, comparison)
                let moves = try await now.moves(to: head, base: base) { anchor in
                    zip(from, to).first { $0.0 == anchor }?.1
                }
                guard !Task.isCancelled else { return }
                isMoving = false
                guard files.comparisonID == id else { return }
                movedTo = id
                change { $0.move(moves, to: head, base: base) }
            } catch {
                guard !Task.isCancelled else { return }
                isMoving = false
                moveProblem = PRFacts.reason(error) ?? "Couldn\u{2019}t move your draft"
            }
        }
    }

    // Puts one comment on the line you're on.
    package var canMoveHere: Bool {
        current.map { refusal($0) == nil } ?? false
    }

    package func moveHere(_ id: UUID) {
        guard !isLocked(id), let place = current, refusal(place) == nil,
            let anchor = anchor(place)
        else { return }
        change { draft in
            if let at = draft.comments.firstIndex(where: { $0.id == id }) {
                draft.comments[at].anchor = anchor
            }
        }
        files.bringUp(place)
    }

    // MARK: - Where it stands

    private struct Placed: Sendable, Equatable {
        var answers = Answers()
        var cards: [CardPlace] = []
        var lines: [FindingPlace] = []
    }

    private func take(_ new: Placed) {
        if new.answers != answers { answers = new.answers }
        if new.cards != cards { cards = new.cards }
        if new.lines != lines { lines = new.lines }
    }

    // The conversations of a line first, then yours, then why it takes none.
    private func placed() -> Placed {
        var all = Placed(answers: answersNow())
        guard files.changes == .shown, let comparison = files.comparison else { return all }
        let head = comparison.bases.head
        func add(_ id: WritingCardID, path: String, _ place: FindingPlace?) {
            let line = place.map { LinePlace(path: $0.path, side: $0.side, line: $0.line) }
            let under = shown(line, comparison)
            all.cards.append(CardPlace(id: id.text, path: path, under: under))
            if let place, under != nil { all.lines.append(place) }
        }
        if let talk = facts.talk?.value {
            let isSame = talk.headSHA == head
            var places = known?.head == head ? known?.places ?? [:] : [:]
            for full in talk.threads {
                let thread = full.thread
                guard !thread.comments.isEmpty else { continue }
                // One whose line is gone is in Feedback.
                if full.isOutdated, isSame || !places.keys.contains(thread.id) { continue }
                if isSame { places.updateValue(full.place, forKey: thread.id) }
                add(.conversation(thread.id), path: thread.path, places[thread.id] ?? nil)
            }
            known = (head, places)
        }
        for note in draft.comments {
            let place = note.anchor.place
            add(.note(note.id), path: place.path, isPlaced(note) ? place : nil)
        }
        if let place = refused?.place {
            all.cards.append(
                CardPlace(
                    id: WritingCardID.refusal.text, path: place.path,
                    under: LinePlace(path: place.path, side: place.side, line: place.line)))
        }
        return all
    }

    // Since your review, or since you viewed a file, the left side has other lines than the pull
    // request, so nothing about an old line can stand there. It's under the header then.
    func shown(_ place: LinePlace?, _ comparison: Comparison) -> LinePlace? {
        guard let place, place.side == .left else { return place }
        let isOther =
            comparison.scope == .sinceReview || files.sinceViewed.contains(place.path)
        return isOther ? nil : place
    }

    // MARK: - The sheet

    // The list says so until the conversations are there.
    package var isOwn: Bool {
        guard let author = facts.talk?.value?.author, let account = links.list().account
        else { return files.pr.flatMap { links.list().queue[$0] }?.isYours == true }
        return author.lowercased() == account.lowercased()
    }

    package var submitTitle: String { WritingText.submit(saved, isOwn: isOwn) }

    // What the sheet starts from, or nil while something of it isn't here.
    package var submitFacts: SubmitFacts? {
        guard let now = files.now, let comparison = files.comparison, files.changes == .shown,
            let talk = facts.talk?.value, let account = links.list().account
        else { return nil }
        let draft = draft
        // What you'd seen when you wrote, and nothing that came later: that has to be shown to you.
        var seen: [NodeID: Date] = [:]
        for tick in draft.resolves { seen[tick.conversation] = tick.lastSeen }
        for reply in draft.replies {
            seen[reply.conversation] = max(
                reply.lastSeen, seen[reply.conversation] ?? .distantPast)
        }
        var comments: [NodeID: Date] = [:]
        for thread in talk.prThreads {
            guard let last = seen[thread.id] else { continue }
            for comment in thread.comments where comment.changedAt <= last {
                comments[comment.id] = comment.changedAt
            }
        }
        let known = talk.reviews.filter {
            $0.author.login.lowercased() == account.lowercased() && $0.state != .pending
        }
        let whole = Dictionary(
            comparison.unread.compactMap { path in files.wholeDiff(path).map { (path, $0) } },
            uniquingKeysWith: { first, _ in first })
        return SubmitFacts(
            now: now, mergeBases: comparison.bases.base.mergeBases, account: account,
            isOwn: isOwn, known: known.map(\.id.text),
            // With an older read nobody knows who has decided what since.
            reviewers: isOwn && facts.isTalkNew
                ? ReviewerRules.reviewersToOffer(talk, viewer: account) : [],
            comments: comments,
            shows: { comment in
                // Nobody has looked at a file Git was too slow for, so there GitHub decides.
                if comparison.unread.contains(comment.path), whole[comment.path] == nil {
                    return true
                }
                return comparison.takes(
                    FindingPlace(
                        path: comment.path, line: comment.line, side: comment.side,
                        startLine: comment.startLine), diff: whole[comment.path])
            })
    }
}
