// The fixes Bifrost has ready for the open pull request, and the page of one of them
// (docs/behaviour/review-window.md, "A fix").
// - The fixes are cards of the pull request's proposals (PageProposals), and one that isn't needed
//   any more is quiet everywhere at once.
// - What the page shows is the commit that would be pushed on the newest head. When the fix doesn't
//   come out the same there, the page says which commit came, and none of its buttons sends the
//   fix anywhere.
// - Nothing here goes to GitHub, to the agent or into your draft while links.sendsFixes is off. One
//   that's in the draft already can still be taken out.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewFixes {
    package enum Box: Equatable { case message, notes }

    // What the page was made for. With another commit or another head it's made again.
    private struct Version: Equatable {
        var pr: PRKey
        var commit: CommitID
        var head: CommitID
    }

    // The fix a message is for. A round gives it another commit, and it's still the same fix.
    private struct MessageKey: Hashable {
        var pr: PRKey
        var fix: NodeID
    }

    // Everything the page follows.
    private struct Seen: Equatable, Sendable {
        var look: Version?
        var stale: [NodeID]
        // The commits whose patch Apply all has to have.
        var unread: [CommitID]
    }

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    @ObservationIgnored private let writing: ReviewWriting
    @ObservationIgnored private let proposals: PageProposals
    private var flow: ProposalsFlow? { proposals.flow }

    // The fix whose page is up, and the one that's open in Huginn's card. The page is over the
    // card, so everything here is about that one while it's there.
    private var pageID: CardID?
    private(set) var cardID: CardID?
    package var openID: CardID? { pageID ?? cardID }

    private var made: (look: Version, fix: FixShown)?
    private var trouble: (look: Version, problem: ReadyFix.Problem)?
    @ObservationIgnored private var asked: Version?
    // How long until a patch Git couldn't hand over is read again.
    nonisolated package static let patchWait = Duration.seconds(5)
    @ObservationIgnored private let patchTimer: TimerSlot
    package let code: CommitCode

    // The message whose box is open with nothing changed in it yet. What you type is saved with
    // your draft (SavedReview.messages).
    private var editing: MessageKey?
    package private(set) var messageProblem: String?
    package private(set) var isSaving = false
    // The box that takes the keyboard as soon as it's there.
    package private(set) var focus: Box?

    // The work that runs. A test waits for it.
    @ObservationIgnored package private(set) var loading: Task<Void, Never>?
    @ObservationIgnored package private(set) var saving: Task<Void, Never>?
    @ObservationIgnored private var follow: Task<Void, Never>?

    init(
        links: ReviewPageLinks, files: FilesPage, facts: PRFacts, writing: ReviewWriting,
        proposals: PageProposals, clock: any Clock<Duration>
    ) {
        self.links = links
        self.files = files
        self.facts = facts
        self.writing = writing
        self.proposals = proposals
        patchTimer = TimerSlot(clock: clock)
        code = CommitCode(links: links, files: files)
        let changes = Observations { [weak self] in self?.seen }
        follow = Task { [weak self] in
            for await seen in changes {
                guard let self, let seen else { continue }
                takeOutStale(seen.stale)
                load(seen.look)
                if !seen.unread.isEmpty { await flow?.loadPatches() }
            }
        }
    }

    isolated deinit { stop() }

    // The window closed, so this page changes nothing in the draft any more.
    func stop() {
        follow?.cancel()
        loading?.cancel()
    }

    // MARK: - What there is

    package var all: [ReadyFix] { proposals.cards.compactMap(ReadyFix.init) }
    // The ones that wait for you, and the ones nobody needs any more.
    package var waiting: [ReadyFix] { all.filter { !$0.isUnused && !$0.card.phase.isSettled } }
    package var unused: [ReadyFix] { all.filter(\.isUnused) }
    // The first one you still have to decide about. One in your draft only waits for you to submit.
    var next: ReadyFix? { waiting.first { !isInDraft($0) } ?? waiting.first }

    // The fix for a conversation or a comment, by its ID.
    package func fix(for item: NodeID) -> ReadyFix? { all.first { $0.id == .item(item) } }

    package func isInDraft(_ fix: ReadyFix) -> Bool {
        writing.draft.fixes.contains { $0.id == fix.change.owner }
    }

    // MARK: - The page

    package var isOpen: Bool { pageID != nil }
    // nil when it has gone while you had it open.
    package var open: ReadyFix? { openID.flatMap { id in all.first { $0.id == id } } }

    package func open(_ id: CardID) {
        if pageID != id { change { pageID = id } }
    }

    package func close() {
        if isOpen { change { pageID = nil } }
    }

    // nil folds it again.
    func showInCard(_ id: CardID?) {
        if cardID != id { change { cardID = id } }
    }

    // What's been read is about the one fix, so it stays when its page opens from the card.
    private func change(_ change: () -> Void) {
        let before = openID
        leaveMessage()
        change()
        focus = nil
        guard openID != before else { return }
        messageProblem = nil
        loading?.cancel()
        patchTimer.stop()
        asked = nil
        made = nil
        trouble = nil
        code.clear()
        guard openID != nil else { return }
        load(seen.look)
        if !facts.isTalkNew { facts.read() }
    }

    private var seen: Seen { Seen(look: look, stale: stale, unread: unread) }

    // Only a fix whose patch has been read can be applied, and with more than one thing ready that
    // has to be known before you open any, as Apply all counts them.
    private var unread: [CommitID] {
        guard let flow, links.sendsFixes else { return [] }
        let ready = proposals.cards.filter { !$0.asks && !$0.isQuiet && !$0.phase.isSettled }
        guard ready.count > 1 else { return [] }
        return ready.compactMap(ReadyFix.init).map(\.change.commit).filter {
            flow.patches[$0] == nil
        }
    }

    private var look: Version? {
        guard let pr = files.pr, let fix = open, !fix.card.phase.isSettled,
            let head = facts.head?.value?.read.head
        else { return nil }
        return Version(pr: pr, commit: fix.change.commit, head: head)
    }

    // The commit that would go right now, or nil while that isn't known.
    package var current: FixShown? { made.flatMap { $0.look == look ? $0.fix : nil } }
    // What's drawn. It's the one from before while a new one is made, or when that didn't work.
    package var drawn: FixShown? { made?.fix }

    package var problem: ReadyFix.Problem? {
        if openID != nil, open == nil { return .gone }
        if case .unread(let why)? = facts.head { return .notRead(why) }
        return trouble.flatMap { $0.look == look ? $0.problem : nil }
    }

    package func tryAgain() {
        if case .unread? = facts.head { return facts.read() }
        asked = nil
        trouble = nil
        load(look)
    }

    private func load(_ look: Version?) {
        guard let look, look != asked, let flow, let fix = open,
            let head = facts.head?.value
        else { return }
        asked = look
        loading?.cancel()
        patchTimer.stop()
        loading = Task { [links] in
            var problem: ReadyFix.Problem?
            do {
                // Whether it can be shown at all, which an Apply asks for as well.
                await flow.loadPatches()
                let answer = try await links.fix(look.pr, fix.change, head)
                guard !Task.isCancelled, asked == look else { return }
                switch answer {
                case .success(let new) where flow.patches[look.commit] == .unread:
                    take(new, look)
                    problem = .notRead(nil)
                    waitForPatch(look)
                case .success(let new): take(new, look)
                case .failure(let why): problem = Self.problem(why, look)
                }
            } catch {
                guard !Task.isCancelled, asked == look else { return }
                problem = .notRead(PRFacts.reason(error))
            }
            trouble = problem.map { (look, $0) }
        }
    }

    // The page stays as it is until the patch can be read, and then it's made again.
    private func waitForPatch(_ look: Version) {
        patchTimer.start(after: Self.patchWait) { [weak self] in
            guard let flow = self?.flow else { return }
            await flow.loadPatches()
            guard !Task.isCancelled, let self, asked == look else { return }
            if flow.patches[look.commit] == .unread { return waitForPatch(look) }
            asked = nil
            load(self.look)
        }
    }

    private static func problem(_ why: FixProblem, _ look: Version) -> ReadyFix.Problem {
        switch why {
        case .doesNotFit: .newCommit(look.head)
        case .gone: .gone
        case .changed: .notRead(ProposalTexts.fixesChanged)
        case .notRead: .notRead(nil)
        case .notNow(let reason): .notRead(ProposalTexts.notNow(reason))
        }
    }

    private func take(_ new: FixShown, _ look: Version) {
        made = (look, new)
        code.show(new.comparison)
    }

    // MARK: - The message

    private var messageKey: MessageKey? {
        guard let pr = files.pr, let fix = open else { return nil }
        return MessageKey(pr: pr, fix: fix.change.owner)
    }

    // As it goes to GitHub.
    package var message: String {
        (current?.push.message ?? open?.change.message ?? "").trimmed()
    }
    // What's in the box, or nil when it isn't open. It's only a text of yours until you save it,
    // so whatever pushes the fix meanwhile still has the message from before.
    package var typedMessage: String? {
        guard let key = messageKey else { return nil }
        return links.saved(key.pr).messages[key.fix] ?? (editing == key ? message : nil)
    }

    // The commit's present message, for above the box. What you typed is kept by comment, so it can
    // be from an earlier fix, and then it'd hide what this one says.
    package var messageAboveBox: String? {
        guard let key = messageKey, let typed = links.saved(key.pr).messages[key.fix],
            typed.trimmed() != message
        else { return nil }
        return message
    }

    private func keep(_ text: String?, _ key: MessageKey) {
        guard links.saved(key.pr).messages[key.fix] != text else { return }
        links.type(key.pr) { $0.messages[key.fix] = text }
    }

    // Something that's applied, sent back or in the draft stays as it is.
    package var canEditMessage: Bool {
        guard let fix = open, current != nil else { return false }
        return fix.card.actions.contains(.apply) && !isInDraft(fix)
    }

    package func editMessage() {
        guard canEditMessage, let key = messageKey else { return }
        editing = key
        focus = .message
    }

    package func type(message: String) {
        guard let key = messageKey, let old = typedMessage, old != message else { return }
        keep(message, key)
        messageProblem = nil
    }

    // Esc, or the page closes. What you typed stays, but a box with nothing new in it goes.
    package func leaveMessage() {
        editing = nil
        guard let key = messageKey, let text = typedMessage?.trimmed() else { return }
        if text.isEmpty || text == message { keep(nil, key) }
    }

    package func cancelMessage() {
        messageKey.map { keep(nil, $0) }
        editing = nil
        messageProblem = nil
        tookFocus(.message)
    }

    // The box closes once it's saved. When that doesn't work it stays, with the reason.
    package func saveMessage() {
        guard let key = messageKey, let fix = open, let text = typedMessage, !isSaving else {
            return
        }
        if text.trimmed() == message { return cancelMessage() }
        guard !text.trimmed().isEmpty else { return }
        isSaving = true
        messageProblem = nil
        saving = Task { [links] in
            let why = await links.rewordFix(key.pr, fix.change.commit, text.trimmed())
            isSaving = false
            if why == nil, links.saved(key.pr).messages[key.fix] == text {
                keep(nil, key)
                if editing == key { editing = nil }
            }
            if key == messageKey { messageProblem = why }
        }
    }

    package func dropFocus() { if focus != nil { focus = nil } }
    package func tookFocus(_ box: Box) { if focus == box { focus = nil } }

    // MARK: - Your draft

    // The one commit on the page is what would go, all of it can be seen, and nothing holds it.
    private var isReady: Bool {
        guard let fix = open, current != nil, problem == nil, typedMessage == nil, !isSaving
        else { return false }
        return code.unloaded.isEmpty && fix.card.actions.contains(.apply) && !isInDraft(fix)
    }

    package var canAdd: Bool {
        links.sendsFixes && isReady && hasConversations && writing.trouble?.stopsTyping != true
    }

    // Until they've been read nobody knows what it answers, and it'd go without its reply. An older
    // read may not have the one it's for.
    package var hasConversations: Bool { open?.card.isCI == true || facts.isTalkNew }

    // The open conversations it's for, which you can answer.
    package func conversations(of fix: ReadyFix) -> [NodeID] {
        all.filter { $0.change.commit == fix.change.commit && !$0.isUnused }
            .compactMap(\.id.item)
            .filter { writing.thread($0).map { !$0.thread.isResolved } ?? false }
    }

    package func answers(to fix: ReadyFix) -> [ReadyFix.Answer] {
        let isIn = isInDraft(fix)
        return conversations(of: fix).map { id in
            let reply = writing.reply(in: id)
            let canReply = writing.thread(id)?.viewerCanReply == true
            // Adding it again finishes the one that waited for it.
            let waited = reply.map { $0.fix == fix.change.owner && !writing.isOpen($0.id) } ?? true
            return ReadyFix.Answer(
                conversation: id, text: reply?.text ?? (canReply && !isIn ? FixText.reply : nil),
                isFinished: reply?.finished == true || !isIn && waited || reply == nil,
                resolves: writing.isTicked(id) || !isIn && writing.canResolve(id))
        }
    }

    // The comments it's for that aren't in a conversation. Only an Apply answers those.
    package func comments(of fix: ReadyFix) -> Int {
        guard fix.card.isCI || facts.talk?.value != nil else { return 0 }
        return all.count {
            $0.change.commit == fix.change.commit && !$0.isUnused && !$0.card.isCI
                && $0.id.item.flatMap(writing.thread) == nil
        }
    }

    // What an Apply answers once the fix is pushed, in the words it posts (OutboxRules.planApply).
    // Only the ID of its commit isn't there yet, as the push can still make a new one.
    package func going(with fix: ReadyFix) -> [SheetText.Going] {
        let items = all.filter { $0.change.commit == fix.change.commit && !$0.isUnused }
        let replies = items.filter { !$0.card.isCI }.compactMap(\.id.item).map { item in
            guard let talk = facts.talk?.value else {
                return SheetText.Going(
                    id: item.text, kind: .reply, text: FixText.fixedBy, note: FixText.namesCommit)
            }
            if let thread = writing.thread(item) {
                return SheetText.Going(
                    id: item.text, kind: .reply, place: SheetText.place(thread),
                    text: FixText.fixedBy, note: "\(FixText.namesCommit). \(SheetText.resolves)")
            }
            let asked = talk.request(of: item)?.comment
            let whose = asked.map { "\($0.author.login)\u{2019}s comment" } ?? "The comment"
            return SheetText.Going(
                id: item.text, kind: .comment, place: "\(whose) outside a conversation",
                text: ReplyText.comment(
                    quote: asked.map { ReplyText.quoted($0.body) } ?? "", reply: FixText.fixedBy),
                note: FixText.namesCommit)
        }
        return replies.isEmpty ? [] : replies + asking(with: fix)
    }

    // Whose comments an Apply answers.
    func answered(by fix: ReadyFix) -> [String] {
        var seen: Set<String> = []
        return all.filter { $0.change.commit == fix.change.commit && !$0.isUnused }
            .compactMap(\.card.author).filter { seen.insert($0).inserted }
    }

    // The people it asks for another review, who each get a notification. A row for each, so no
    // name is ever cut off.
    private func asking(with fix: ReadyFix) -> [SheetText.Going] {
        guard let people = asked(with: fix) else {
            return [SheetText.Going(id: "asks", kind: .request, note: FixText.asksSomebody)]
        }
        return people.map {
            SheetText.Going(
                id: "asks:\($0)", kind: .request, name: withoutHiddenCharacters($0),
                note: FixText.asksAgain)
        }
    }

    // Their logins, which a yes to the sheet is for. nil while it can't name anybody.
    package func asked(with fix: ReadyFix) -> [String]? {
        proposals.asked { $0.asksAgain(after: fix.change, $1, viewer: $2) }
    }

    // How many other fixes go in the same commit.
    package func others(than fix: ReadyFix) -> Int {
        writing.draft.fixes.count { $0.id != fix.change.owner }
    }

    // Another conversation has the same fix, so discarding it here leaves it there.
    package func isShared(_ fix: ReadyFix) -> Bool {
        all.contains {
            $0.id != fix.id && $0.change.commit == fix.change.commit && !$0.isUnused
        }
    }

    // It goes with your next submission, with a reply in each conversation it's for.
    package func addToDraft() {
        guard canAdd, let fix = open else { return }
        writing.add(
            DraftFix(id: fix.change.owner, commit: fix.change.commit),
            answering: conversations(of: fix))
    }

    package var canTakeOut: Bool { open.map { canTakeOut($0.change.owner) } ?? false }
    package func takeOut() { if let fix = open { takeOut(fix.change.owner) } }

    // While a submission has it, it stays.
    func canTakeOut(_ fix: NodeID) -> Bool {
        guard let pr = files.pr else { return false }
        let saved = links.saved(pr)
        return saved.draft.fixes.contains { $0.id == fix } && !saved.held.fixes.contains(fix)
    }

    func takeOut(_ fix: NodeID) { if canTakeOut(fix) { writing.takeOut([fix]) } }

    // The fixes of the draft that can't be pushed any more: somebody resolved the conversation, or
    // it was applied, discarded or sent back. A submission that isn't finished settles its own.
    private var stale: [NodeID] {
        guard let pr = files.pr, let flow, flow.isOpen else { return [] }
        let saved = links.saved(pr)
        if saved.submission?.isOpen == true { return [] }
        return saved.draft.fixes.map(\.id).filter { !flow.holdsFix($0) }
    }

    private func takeOutStale(_ fixes: [NodeID]) {
        if !fixes.isEmpty, fixes == stale { writing.takeOut(fixes) }
    }

    // MARK: - What you do with it

    // Off in a build that doesn't push (Bifrost Inside and the trial build), as it goes to GitHub.
    package var canApply: Bool { links.sendsFixes && isReady }

    // Whether that's still what would go. The fix can change while the sheet asks about it.
    package func canApply(_ push: SentPush) -> Bool { canApply && current?.push == push }

    // Only your own click, and only for the push you were asked about. Everything else that stands
    // before a push is in the Apply itself. asking: the people the sheet named (asked).
    package func apply(_ push: SentPush, asking: [String]?, click: UserClick) async {
        guard canApply(push), let fix = open, let flow else { return }
        await flow.apply(fix.id, shown: fix.card, asking: asking)
    }

    package func can(_ action: CardAction) -> Bool {
        guard let fix = open, fix.card.actions.contains(action), !isInDraft(fix) else {
            return false
        }
        switch action {
        // The agent's round after these can push something else.
        case .askForChanges, .redo: return links.sendsFixes
        default: return true
        }
    }

    // Discard, and Clear on one that isn't used. A conversation it was for stays open.
    package func discard() async {
        guard can(.handleMyself) || can(.clear), let fix = open, let flow, let key = messageKey
        else { return }
        await flow.handleMyself(fix.id)
        let left = flow.cards.compactMap(ReadyFix.init)
        // It didn't work, so everything stays, and what you typed too.
        if left.contains(where: { $0.id == fix.id }) { return }
        if !left.contains(where: { $0.change.owner == key.fix }) { keep(nil, key) }
        guard files.pr == key.pr else { return }
        if pageID == fix.id { close() }
        if cardID == fix.id { showInCard(nil) }
    }

    package func bringBack() async {
        if can(.bringBack), let fix = open { await flow?.bringBack(fix.id) }
    }

    package func redo() async {
        if can(.redo), let fix = open { await flow?.redo(fix.id) }
    }

    // MARK: - Notes for the agent

    // nil while the box isn't open.
    package var notes: String? {
        guard let flow, let id = openID, flow.asking.contains(id) else { return nil }
        return flow.draft(id)
    }

    package func revise() {
        guard can(.askForChanges), let id = openID else { return }
        flow?.askForChanges(id)
        focus = .notes
    }

    package func type(notes: String) {
        if let id = openID { flow?.setDraft(id, notes) }
    }

    package func cancelNotes() {
        if let id = openID { flow?.cancel(id) }
        tookFocus(.notes)
    }

    package func sendNotes() async {
        if can(.askForChanges), let id = openID { await flow?.send(id) }
    }
}
