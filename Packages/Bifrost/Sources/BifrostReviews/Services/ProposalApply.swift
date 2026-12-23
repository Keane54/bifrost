// Apply and resolve (docs/behaviour/reviews.md, "The push and the writes"). The click on a card is
// the user's consent, so an Apply needs Reviews on but not "Handle comments on my PRs
// automatically", and it sends exactly what the card showed:
// - A held change goes to GitHub as its held commit, a fast-forward from its base, or for signed
//   commits through the same createCommitOnBranch a fix uses. When the PR head moved, the change
//   is rebuilt on the new head and only goes when its patch comes out byte for byte the same
//   (HeldChanges.rebuild), and its questions hold the rebuilt change before anything goes, so the
//   card's diff is the one that's pushed. Anything else sends the card out of date, a held commit
//   that's gone and a git failure on the way included. A change that touches a workflow file
//   waits, before any read or git, while the gh login lacks the workflow scope.
// - A held CI fix was made for one commit's failure, so its Apply reads that head again, as the
//   last read before the push, and one that passed or moved sends the card out of date instead.
//   It's never rebuilt on a new head. One that's on the branch already is only recorded. When CI
//   doesn't say the same failure still stands, a click says so on the card first and the next one
//   goes. An Apply that goes on by itself after a quit or Watch GitHub off never goes on that: the
//   fix goes back to its card, or waits for the next poll when nothing could be read.
// - A held reply posts the session's text, which the card showed in full.
// - A ticket edit goes to the board first, through its apply job, which reads the field again and
//   writes the new text the card showed only while the field still holds the text it showed as
//   now. Then the session's reply goes as a held reply's does. A job that fails posts nothing and
//   leaves the card as it was, so the next Apply asks the board again. A write that Bifrost
//   couldn't confirm posts nothing either, and that edit is never written again: its card says to
//   check the ticket, and the next click only sends the reply (TicketEdit.doubtful).
// - Before any git, board or write, the fresh read has to say that one of the conversations still
//   needs it. When GitHub says they're resolved or gone, nothing goes and the card goes quiet, and
//   when it doesn't say, nothing goes either and the card keeps what it has. When somebody has
//   written there since the round, the first Apply only shows that (checkNeeded). RoundWrites looks
//   again before each reply and each resolve.
// - The writes go through an applying outbox (Outbox.applying) and RoundWrites, so the rules for
//   half-done writes hold: a write that may have gone is never sent twice, and a kept outbox goes
//   on as it is, never planned again. One that stopped with a reason waits for the next Apply of
//   its item or Try again, and one that a quit cut off goes on after the next poll
//   (ReviewRounds.checkApplies). When the quit was during its push and the change isn't on the
//   branch, it goes back to its card instead and waits for a click (RoundWrites.run).
// - Each Apply runs in a task of ReviewRounds apart from the queue, one for each PR, and only
//   while nothing else of the PR runs, so its push and its prune of held refs never meet a round's.
//   One that can't go ends notNow with the reason (NotNowReason), which the card shows and the
//   Event log gets once for the click, so an Apply never ends with nothing to show.
import BifrostFoundation
import BifrostSessions
import Foundation

// How the Apply of one item ended, for its card.
package enum ApplyEnd: Sendable, Equatable {
    // The writes went. pushed: the commit the "Fixed by" reply names, or nil with no push.
    // unanswered: the items that got no reply, since their conversations were resolved by then.
    // leftOpen: the items whose conversations stay open, since somebody wrote there or may have
    // opened them again.
    case done(
        pushed: CommitID?, unanswered: Set<NodeID> = [], leftOpen: Set<NodeID> = [])
    // The PR moved under the change, or its held commit is gone, so it needs redoing.
    case outOfDate
    // The commit of a held CI fix is gone from the clone, so its card went (CIHold.lose).
    case lost(LostFix)
    // The change touches a workflow file and the gh login has no workflow scope.
    case noWorkflowScope
    // Nothing went, and the reason says why, for the card and the Event log.
    case notNow(NotNowReason)
    // The board's apply job failed, so nothing was posted and the card stays as it was.
    case ticketFailed
    // Something may have been written that Bifrost couldn't confirm, so nothing was posted. The
    // edit keeps that (TicketEdit.doubtful), and its card says so.
    case ticketDoubtful
    // The writes stopped or never started, with the row's text of the reason.
    case failed(String)
}

// Why an Apply didn't go, so the card can say so rather than doing nothing visible
// (ProposalTexts.notNow, and ProposalTexts.notNowEvent for the Event log).
package enum NotNowReason: Sendable, Equatable {
    // A round of the PR runs, or its job is still doing its last steps after the round cleared.
    case roundRuns
    // Another Apply, an own request, a drop or a discard runs on the PR.
    case otherRuns
    // The PR has an outbox this Apply can't go on with, usually the unsent writes of an earlier
    // round.
    case unsentWrites
    // Reviews has no poll answer yet, or it's stopping (a stop that cuts an Apply off included)
    // or removing the clones.
    case notReady
    // The proposal changed or left the state since the card showed it, or nothing of it is left
    // to apply.
    case changed
    // The fix is in a submission of yours that isn't finished.
    case inSubmission
}

@MainActor
final class ProposalApply {
    // How an Apply stops before its writes.
    enum Stop: Error {
        case end(ApplyEnd)
        // The change doesn't go on the branch as the user saw it, or its commit is gone.
        case outOfDate
        // The commit of a held CI fix is gone.
        case lost
    }

    // How one send of an applying outbox ended. moved: the branch moved under the push.
    private enum Sent {
        case ended(ApplyEnd)
        case moved
    }

    // A submission's push of fixes uses these too (FixWork.swift).
    let store: ReviewsStore
    let github: GitHubClient
    let repos: RepoStore
    let writes: RoundWrites
    // The board that ticket edits go to now, if there's one.
    private let board: () -> (any TicketBoard)?
    // The login of the user, from the last good poll.
    private let viewer: () -> String?
    let now: () -> Date
    // The setting "Sign commits through GitHub" now. The outbox keeps it.
    let signed: () -> Bool
    private let lacksWorkflowScope: () -> Bool
    // The items that the last poll shows answered by the user, whose cards say so already.
    private let answered: (PRKey) -> Set<NodeID>
    // Read the gh login's scopes again, for a workflow change while they lack the workflow scope.
    private let readScopes: () async -> Void
    // A line for the user in the Event log.
    private let eventLine: (String) -> Void
    let changed: () -> Void

    // The polls in a row that a kept Apply of a held CI fix couldn't be checked at, and how many
    // of them it waits for.
    private var unread: [PRKey: Int] = [:]
    private static let unreadTries = 5
    // The comments an Apply has shown the user since their cards were written, so the next click
    // goes. It's only in memory, so after a restart the first Apply shows them again.
    var shown: [NodeID: Date] = [:]
    // The ticket edits whose texts an Apply made old by writing to the same field, until the
    // rounds have them read again (ReviewRounds.applyProposals).
    var forgotten: Set<NodeID> = []

    init(
        store: ReviewsStore, github: GitHubClient, repos: RepoStore, writes: RoundWrites,
        board: @escaping () -> (any TicketBoard)?, viewer: @escaping () -> String?,
        now: @escaping () -> Date, signed: @escaping () -> Bool,
        lacksWorkflowScope: @escaping () -> Bool, readScopes: @escaping () async -> Void,
        answered: @escaping (PRKey) -> Set<NodeID>, eventLine: @escaping (String) -> Void,
        changed: @escaping () -> Void
    ) {
        self.store = store
        self.github = github
        self.repos = repos
        self.writes = writes
        self.board = board
        self.viewer = viewer
        self.now = now
        self.signed = signed
        self.lacksWorkflowScope = lacksWorkflowScope
        self.readScopes = readScopes
        self.answered = answered
        self.eventLine = eventLine
        self.changed = changed
    }

    // Apply the proposal of the item, or go on with the kept applying outbox that holds it. The
    // caller runs it only while nothing else of the PR runs (ReviewRounds.applyProposals).
    // asking: the people the click said yes to by name, or nil when it showed no names.
    func apply(_ pr: PRKey, item: NodeID, asking: [String]? = nil) async -> ApplyEnd {
        guard let prState = store.state.prs[pr] else { return .notNow(.changed) }
        if var outbox = prState.outbox {
            // An earlier item of this Apply all left its outbox behind when its writes stopped.
            guard outbox.applying, outbox.seen[item] != nil else { return .notNow(.unsentWrites) }
            // A new yes takes the place of the last one. A click without names leaves that alone.
            if let asking {
                outbox.confirmed = asking
                let saved = await store.update { [outbox] in $0.prs[pr]?.outbox = outbox }
                if !saved { return .failed(RoundFailure.notSaved.message(for: .request)) }
            }
            let head: HeadRead?
            switch await checkKept(outbox, pr, click: true) {
            case .goes(let read): head = read
            case .ends(let end): return end
            }
            switch await send(outbox, pr, kept: true, head: head) {
            case .ended(let end): return end
            case .moved:
                return await moved(
                    Self.heldCommit(outbox), pr, tries: 1, asking: outbox.confirmed)
            }
        }
        guard let question = prState.questions[item], question.answer == nil else {
            return .notNow(.changed)
        }
        if question.outOfDate { return .outOfDate }
        switch question.ask {
        case .change(let change):
            // The user sent this change back from a card that shares it, so it never goes, even
            // from a card the rework left alone.
            if ProposalRules.sentBack(change.commit, in: prState) { return .notNow(.changed) }
            return await applyChange(change, pr, tries: 2, asking: asking)
        case .reply(let text): return await applyReply(text, of: question.ask, item: item, pr)
        // The ticket may have been written already, so only the reply is left.
        case .ticket(let edit) where edit.doubtful:
            return await applyReply(edit.reply, of: question.ask, item: item, pr)
        case .ticket(let edit): return await applyTicket(edit, item: item, pr)
        case .question, .choices: return .notNow(.changed)
        }
    }

    // Go on with the PR's kept applying outbox, as it is. tries: the new Applies left when the
    // branch moved under its push. Try again, a click, gets one, which rebuilds the change on the
    // new head. After a poll there are none and the change goes out of date, since only a click
    // plans an Apply again.
    func resume(_ pr: PRKey, tries: Int = 0) async {
        guard let outbox = store.state.prs[pr]?.outbox, outbox.applying else { return }
        let head: HeadRead?
        switch await checkKept(outbox, pr, click: tries > 0) {
        case .goes(let read): head = read
        case .ends(let end):
            // The row's reason is all that Try again shows.
            if case .failed(let text) = end, outbox.stopped {
                await store.update { $0.prs[pr]?.lastError = text }
                changed()
            }
            return
        }
        switch await send(outbox, pr, kept: true, head: head, byItself: tries == 0) {
        case .moved:
            _ = await moved(
                Self.heldCommit(outbox), pr, tries: tries, asking: outbox.confirmed)
        case .ended: break
        }
    }

    // The items that an Apply of the item covers: every item of the kept outbox that holds it,
    // every item that shares its held change, or the item alone.
    func covered(_ pr: PRKey, item: NodeID) -> [NodeID] {
        guard let prState = store.state.prs[pr] else { return [item] }
        if let outbox = prState.outbox, outbox.applying, outbox.seen[item] != nil {
            return Array(outbox.seen.keys)
        }
        if case .change(let change)? = prState.questions[item]?.ask {
            let sharing = ProposalRules.sharing(change.commit, in: prState)
            if sharing.contains(item) { return sharing }
        }
        return [item]
    }

    // MARK: - The kinds

    // A held change, on the branch as it is now, with its "Fixed by" replies. tries: the pushes
    // left when the branch moves under one.
    private func applyChange(
        _ held: HeldChange, _ pr: PRKey, tries: Int, asking: [String]?
    ) async -> ApplyEnd {
        var outbox: Outbox
        let change: HeldChange
        var head: HeadRead?
        do throws(Stop) {
            try await checkHeld(held, pr)
            let full = try await read(pr)
            try await checkNeeded(
                ProposalRules.sharing(held.commit, in: store.state.prs[pr] ?? PRState()), full, pr)
            let placed = try await place(held, full: full, pr: pr)
            change = placed.change
            head = try await checkCI(change, pr)
            let prState = store.state.prs[pr] ?? PRState()
            let items = ProposalRules.sharing(change.commit, in: prState)
            guard !items.isEmpty else { throw .end(.notNow(.changed)) }
            outbox = OutboxRules.planApply(
                items: items, change: change, reply: nil, full: full,
                seen: Self.seen(items, prState), startedAt: now(), signed: placed.signed,
                sent: Self.sent(items, prState))
            outbox.confirmed = asking
            try await save(outbox, pr)
        } catch {
            if Task.isCancelled { return .notNow(.notReady) }
            switch error {
            case .end(let end): return end
            case .outOfDate: return await outOfDate(held.commit, pr)
            case .lost: return await lost(held.commit, pr)
            }
        }
        switch await send(outbox, pr, kept: false, head: head) {
        case .ended(let end): return end
        case .moved: return await moved(change.commit, pr, tries: tries - 1, asking: asking)
        }
    }

    // Whether the held change can be pushed at all, before anything's read from GitHub. The scopes
    // the card went by can be old (they're read at a start, a Refresh or a turn-on), so they're
    // read once more before a workflow change is given up on.
    func checkHeld(_ held: HeldChange, _ pr: PRKey) async throws(Stop) {
        if held.touchesWorkflow && lacksWorkflowScope() {
            await readScopes()
            if lacksWorkflowScope() { throw .end(await scopeRefused(pr)) }
        }
        switch await HeldChanges(git: repos.git).find(held.commit, pr: pr) {
        case .here: break
        case .gone: throw held.owner == CIHold.item ? .lost : .outOfDate
        case .unread: throw .end(.failed(ProposalTexts.couldntReadChange))
        }
    }

    // Whether a held CI fix is still needed, as the last read before its push. nil for any other
    // change, and when nothing could be read.
    func checkCI(_ held: HeldChange, _ pr: PRKey) async throws(Stop) -> HeadRead? {
        guard held.owner == CIHold.item else { return nil }
        let now = try await ciFixNow(held.commit, base: held.base, pr)
        return try await checkClicked(now, held.commit, pr)
    }

    // The reply of an ask that has nothing else to send, posted as the session wrote it.
    private func applyReply(_ text: String, of ask: Ask, item: NodeID, _ pr: PRKey) async
        -> ApplyEnd
    {
        let outbox: Outbox
        do throws(Stop) {
            let full = try await read(pr)
            try await checkNeeded([item], full, pr)
            let prState = store.state.prs[pr] ?? PRState()
            guard let question = prState.questions[item], question.answer == nil,
                !question.outOfDate, question.ask == ask
            else { throw .end(.notNow(.changed)) }
            outbox = OutboxRules.planApply(
                items: [item], change: nil, reply: text, full: full,
                seen: Self.seen([item], prState), startedAt: now(), signed: signed(),
                sent: Self.sent([item], prState))
            try await save(outbox, pr)
        } catch {
            if Task.isCancelled { return .notNow(.notReady) }
            if case .end(let end) = error { return end }
            return .outOfDate
        }
        switch await send(outbox, pr, kept: false) {
        case .ended(let end): return end
        case .moved: return .outOfDate
        }
    }

    // A ticket edit, written through the board, then the session's reply. Only a field the board
    // can edit now, with the texts the card showed, goes. The PR checks of the writes run before
    // the job, since a ticket that's written can't be taken back: the reply has to be able to
    // follow it. The job reads the field again and writes the new text only while it still holds
    // the text the card showed as now. changed: someone changed the field since, so nothing is
    // written and the card goes out of date. A job that fails (nil) posts nothing and leaves the
    // card as it was, and a doubtful write posts nothing and marks the edit.
    private func applyTicket(_ edit: TicketEdit, item: NodeID, _ pr: PRKey) async -> ApplyEnd {
        // The card offers no Apply without them, so the board or the texts changed since it did.
        guard let board = board(), board.canEdit(edit.field), let texts = edit.texts else {
            // An earlier edit of this Apply all wrote to the same field. The card goes back to
            // reading, and the user sees the new text before it goes.
            return edit.texts == nil && forgotten.contains(item) ? .outOfDate : .notNow(.changed)
        }
        let full: FullPR
        do throws(Stop) {
            full = try await read(pr)
            try check(full)
            try await checkNeeded([item], full, pr)
        } catch {
            if Task.isCancelled { return .notNow(.notReady) }
            if case .end(let end) = error { return end }
            return .outOfDate
        }
        // The read took a moment, so the card may have moved on.
        guard let question = store.state.prs[pr]?.questions[item], question.answer == nil,
            !question.outOfDate, question.ask == .ticket(edit)
        else { return .notNow(.changed) }
        // A text stored before Bifrost took AI credit out of it loses it here.
        let write = await board.apply(
            pr, key: edit.key, field: edit.field, expected: texts.current,
            new: texts.withoutCredit.new)
        switch write {
        case nil: return Task.isCancelled ? .notNow(.notReady) : .ticketFailed
        case .changed?: return await ticketOutOfDate(edit, item: item, pr)
        case .doubtful?: return await ticketDoubtful(edit, item: item, pr)
        case .written?: break
        }
        // The ticket is written, so the reply's outbox is saved and sent even after a stop, which
        // keeps it for the next poll rather than asking the board again. Its times come from the
        // question as the re-check found it, since the card can change while the job runs (an
        // I'll handle it, for one), and the reply still has to go.
        let outbox = OutboxRules.planApply(
            items: [item], change: nil, reply: edit.reply, full: full,
            seen: [item: question.seenUntil], startedAt: now(), signed: signed(),
            sent: question.sentFrom.map { [item: $0] } ?? [:])
        do throws(Stop) {
            try await save(outbox, pr)
        } catch {
            if case .end(let end) = error { return end }
            return .outOfDate
        }
        await store.update { forgotten.formUnion($0.forgetTexts(of: edit, but: item)) }
        switch await send(outbox, pr, kept: false) {
        case .ended(let end): return end
        case .moved: return .outOfDate
        }
    }

    // MARK: - A held CI fix

    // What a fresh read of the head and a look on the branch say about a held CI fix that isn't
    // pushed yet or may be. While the same failure still stands, the look is left out.
    private enum CIFixNow {
        // The same failure still stands.
        case needed(HeadRead)
        // The fix is on the branch, as this commit, and only needs recording.
        case landed(HeadRead, CommitID)
        // The writes refuse the PR, and say why.
        case goes(HeadRead)
        // The head passed or moved, and the fix isn't on the branch.
        case over
        // GitHub doesn't say the failure still stands, and the fix isn't on the branch.
        case unclear(CIHoldReason, HeadRead)
        // The PR can't be read.
        case unread
        // The branch can't be read, and the same failure isn't there or the fix may be on it. over:
        // the head passed or moved.
        case unseen(PushRefusal, CIHoldReason, HeadRead, over: Bool)
    }

    // looks: look on the branch whatever CI says, for a fix whose push had begun.
    private func ciFixNow(
        _ commit: CommitID, base: CommitID, _ pr: PRKey, looks: Bool = false
    ) async throws(Stop) -> CIFixNow {
        let read: HeadRead
        do throws(GitHubError) {
            read = try await HeadQueries.read(pr, client: github)
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            return .unread
        }
        guard read.state == .open, let target = PushTarget(read) else { return .goes(read) }
        let mark = store.state.prs[pr]?.ci
        let failure = mark?.handledHead == base ? mark?.handled ?? [] : []
        let need = read.head == base ? CIRule.need(read.checks, for: failure) : .over
        if need == .needed && !looks { return .needed(read) }
        let why = need == .unsettled ? CIHoldReason.running : .cantTell
        let pusher = Pusher(git: repos.git, address: repos.address(of: pr.repo))
        do throws(PushRefusal) {
            let remote = try await pusher.fetchBranch(target.branch, pr: pr)
            if try await pusher.isAncestor(commit, of: remote, pr: pr) {
                return .landed(read, commit)
            }
            if let made = try await Self.landed(commit, on: base, remote: remote, pusher, pr) {
                return .landed(read, made)
            }
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            return .unseen(error, why, read, over: need == .over)
        }
        switch need {
        case .needed: return .needed(read)
        case .over: return .over
        case .otherFailure, .unsettled, .unknown: return .unclear(why, read)
        }
    }

    // What a click on Apply or Try again does about what CI says now. The result is the read the
    // writes go by, or nil when the PR couldn't be read, which they then do themselves.
    private func checkClicked(_ now: CIFixNow, _ commit: CommitID, _ pr: PRKey)
        async throws(Stop) -> HeadRead?
    {
        switch now {
        case .needed(let read), .goes(let read), .landed(let read, _): return read
        case .over: throw .outOfDate
        case .unclear(let why, let read):
            try await sayFirst(why, commit, pr)
            return read
        case .unread:
            try await sayFirst(.cantTell, commit, pr)
            return nil
        case .unseen(let refusal, _, _, over: true):
            throw .end(.failed(RoundFailure.pushFailed(refusal).message(for: .request)))
        case .unseen(_, let why, let read, over: false):
            try await sayFirst(why, commit, pr)
            return read
        }
    }

    // Goes on when the card says this about CI already. Else the card's line says it from now on,
    // and this click ends with the same reason and sends nothing.
    private func sayFirst(_ why: CIHoldReason, _ commit: CommitID, _ pr: PRKey) async throws(Stop) {
        guard let held = CIHold.waiting(in: store.state.prs[pr]), held.change.commit == commit
        else { throw .end(.notNow(.changed)) }
        if ProposalTexts.ciSays(held.question.line, why) { return }
        await store.update { state in
            guard let now = CIHold.waiting(in: state.prs[pr]), now.change.commit == commit else {
                return
            }
            state.prs[pr]?.questions[CIHold.item]?.line = ProposalTexts.ciHeld(
                now.question.line, now: why)
        }
        changed()
        throw .end(.failed(ProposalTexts.ciUnclear(why)))
    }

    private enum KeptCheck {
        case goes(HeadRead?)
        case ends(ApplyEnd)
    }

    // The check of a kept Apply before it goes on, which only a held CI fix needs. A fix nobody
    // needs loses its outbox, with the reason the row had for it, and its card goes out of date.
    // click: false for an Apply that goes on by itself. The click it came from can be hours old, so
    // only the same failure lets it go, and only while its push hadn't begun: one that may have
    // gone never goes a second time without a click. Otherwise the fix goes back to its card. When
    // GitHub can't be read, the outbox stays for the next poll, and after unreadTries polls the
    // fix goes back too, so it never holds up the PR's other work.
    private func checkKept(_ outbox: Outbox, _ pr: PRKey, click: Bool) async -> KeptCheck {
        guard CIHold.isApply(outbox), let commit = Self.heldCommit(outbox) else {
            return .goes(nil)
        }
        if CIHold.isPushed(outbox) {
            await takeBack(nil, looked: true, pr)
            return .ends(.done(pushed: OutboxRules.pushedHead(outbox)))
        }
        let began = CIHold.pushBegan(outbox)
        do throws(Stop) {
            let now = try await ciFixNow(
                commit, base: outbox.headSHA, pr, looks: began && !click)
            switch now {
            case .landed, .goes, .over: break
            case .needed, .unclear, .unread, .unseen:
                // Without its commit it can't go, now or at any later poll.
                if await HeldChanges(git: repos.git).find(commit, pr: pr) == .gone {
                    return .ends(await lost(commit, pr))
                }
            }
            if click {
                let read = try await checkClicked(now, commit, pr)
                unread[pr] = nil
                return .goes(read)
            }
            switch now {
            case .needed where began: await takeBack(nil, looked: true, pr)
            case .needed(let read), .goes(let read), .landed(let read, _):
                unread[pr] = nil
                return .goes(read)
            case .over: throw .outOfDate
            case .unclear(let why, _): await takeBack(why, looked: true, pr)
            case .unread, .unseen:
                unread[pr, default: 0] += 1
                if unread[pr, default: 0] >= Self.unreadTries {
                    await takeBack(nil, looked: false, pr)
                }
            }
            return .ends(.notNow(.notReady))
        } catch {
            if case .end(let end) = error { return .ends(end) }
            unread[pr] = nil
            await store.update { state in
                guard state.prs[pr]?.outbox == outbox else { return }
                state.prs[pr]?.outbox = nil
                if outbox.stopped { state.prs[pr]?.lastError = nil }
            }
            return .ends(await outOfDate(commit, pr))
        }
    }

    // The head of the PR moved, and the held CI fix may be under it, since nobody could say whether
    // its push arrived. A fix that's on the branch is recorded and its card goes. One that isn't
    // there goes out of date, and while GitHub can't be read the card stays for the next poll.
    func look(_ pr: PRKey) async {
        guard let held = CIHold.waiting(in: store.state.prs[pr]) else { return }
        let commit = held.change.commit
        let now: CIFixNow
        do throws(Stop) {
            now = try await ciFixNow(commit, base: held.change.base, pr, looks: true)
        } catch {
            return
        }
        switch now {
        case .landed(_, let made):
            await store.update { state in
                guard var prState = state.prs[pr],
                    CIHold.waiting(in: prState)?.change.commit == commit
                else { return }
                CIHold.land(made, in: &prState)
                state.prs[pr] = prState
            }
            changed()
        case .over: _ = await outOfDate(commit, pr)
        case .unread, .unseen:
            if await HeldChanges(git: repos.git).find(commit, pr: pr) == .gone {
                _ = await lost(commit, pr, headMoved: true)
            }
        case .needed, .goes, .unclear: break
        }
    }

    // The fix of a kept Apply goes back to its card (CIHold.takeBack), with one line in the Event
    // log, since nobody is looking at the card.
    private func takeBack(_ why: CIHoldReason?, looked: Bool, _ pr: PRKey) async {
        unread[pr] = nil
        var said: [CIHoldReason] = []
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            said = CIHold.takeBack(&prState, why: why, looked: looked)
            state.prs[pr] = prState
        }
        changed()
        if !said.isEmpty { event(ProposalTexts.ciApplyHeld(pr, said)) }
    }

    // MARK: - The steps

    // A fresh read before any git: an open PR that isn't a fork. RoundWrites checks the rest
    // before each write.
    func read(_ pr: PRKey) async throws(Stop) -> FullPR {
        let full: FullPR
        do throws(GitHubError) {
            full = try await RequestQueries.full(pr, client: github)
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            writes.log().record(.notRead(pr, error))
            throw .end(.failed(RoundFailure.readFailed(error).message(for: .request)))
        }
        writes.log().worked(.reading(pr))
        guard full.state == .open else {
            throw .end(.failed(RoundFailure.prClosed.message(for: .request)))
        }
        guard !full.isCrossRepository else {
            throw .end(.failed(RoundFailure.fork.message(for: .request)))
        }
        return full
    }

    // Whether the Apply of the items may still go, by the fresh read (OutboxRules.refusal). Nothing
    // goes when it may not, and the resolved ones go quiet. When somebody has written there since
    // the round read it, the card shows that first and the next click goes. A reply an earlier
    // Apply may have posted isn't new (Question.sentFrom), as RoundWrites looks for it, and neither
    // is an answer of the user's own that the card tells them about already. RoundWrites refuses a
    // cut read before any write, with its own reason. isNeeded: a conversation that isn't among
    // the items still waits for the change.
    func checkNeeded(
        _ items: [NodeID], _ full: FullPR, _ pr: PRKey, isNeeded: Bool = false
    ) async throws(Stop) {
        await store.update { $0.prs[pr]?.hear(full.prThreads) }
        guard !full.truncated else { return }
        let prState = store.state.prs[pr] ?? PRState()
        let viewer = viewer() ?? ""
        let answered = answered(pr)
        var known = Dictionary(
            store.state.posted.map { ($0.id, Date.distantFuture) }) { first, _ in first }
        for thread in full.prThreads where items.contains(thread.id) {
            let mine = thread.comments.filter {
                $0.author.login.lowercased() == viewer.lowercased()
            }
            let isSent = prState.questions[thread.id]?.sentFrom != nil
            for comment in mine {
                if answered.contains(thread.id) { shown[comment.id] = comment.changedAt }
                if isSent { known[comment.id] = .distantFuture }
            }
        }
        let refusal = OutboxRules.refusal(
            items, full: full, questions: prState.questions, seen: Self.seen(items, prState),
            known: known.merging(shown) { max($0, $1) }, viewer: viewer, isNeeded: isNeeded)
        guard let refusal else { return }
        changed()
        if case .newComment(let comment, _, _) = refusal { shown[comment.id] = comment.changedAt }
        throw .end(.failed(refusal.message(for: .request)))
    }

    // The checks RoundWrites makes on its fresh read before the writes, for a submission's push,
    // which doesn't go through it, and for a ticket edit, whose board write comes before them: the
    // user's PR, a read that isn't cut short, so a reply that went can't hide, and no draft review
    // of the user, which the reply would go into.
    func check(_ full: FullPR) throws(Stop) {
        guard let viewer = viewer() else { throw .end(.notNow(.notReady)) }
        guard full.author.lowercased() == viewer.lowercased() else {
            throw .end(.failed(RoundFailure.notYours.message(for: .request)))
        }
        guard !full.truncated else {
            throw .end(.failed(RoundFailure.tooManyComments.message(for: .request)))
        }
        guard !full.viewerPending else {
            throw .end(.failed(RoundFailure.ownPending.message(for: .request)))
        }
    }

    // The held change on the branch as GitHub has it now. A branch still at the base takes it as
    // it is, and so does one that has the held commit already, or with signed commits GitHub's
    // commit of it (the push of an earlier Apply whose writes stopped after it), where the push
    // finds it and sends nothing. A branch with new commits on the base takes it rebuilt, but only
    // when the patch comes out the same, and its questions hold the rebuilt change first. A CI fix
    // is never rebuilt, since it's for the failure of its own base. signed: whether the push looks
    // for GitHub's commit, which it also has to for a CI fix that's there with signing off by now.
    // Anything else is out of date, and so is a git failure on the way, which a session can make
    // again. A CI fix that git failed on stays as it is and says so, since out of date means that
    // nobody needs it. A change that's going takes the message Bifrost commits now
    // (RoundWrites.commitMessage), so one held before AI credit came out of it goes without.
    private func place(_ held: HeldChange, full: FullPR, pr: PRKey) async throws(Stop)
        -> (change: HeldChange, signed: Bool)
    {
        guard let target = PushTarget(full) else {
            throw .end(.failed(RoundFailure.pushFailed(.target).message(for: .request)))
        }
        let pusher = Pusher(git: repos.git, address: repos.address(of: pr.repo))
        let remote: CommitID
        do throws(PushRefusal) {
            remote = try await pusher.fetchBranch(target.branch, pr: pr)
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            if error.detail != nil { writes.record(.push(error), of: .apply, pr) }
            throw .end(.failed(RoundFailure.pushFailed(error).message(for: .request)))
        }
        let message = writes.commitMessage(held.message)
        let rebuilt: Rebuilt
        do {
            if remote == held.base {
                guard message != held.message else { return (held, signed()) }
                rebuilt = .same(
                    try await HeldChanges(git: repos.git).reword(held, message: message, pr: pr))
            } else {
                if try await pusher.isAncestor(held.commit, of: remote, pr: pr) {
                    return (held, signed())
                }
                guard try await pusher.isAncestor(held.base, of: remote, pr: pr) else {
                    throw Stop.outOfDate
                }
                // Only a signed push can find GitHub's commit, so an unsigned one rebuilds.
                let isCI = held.owner == CIHold.item
                if signed() || isCI,
                    try await Self.landed(
                        held.commit, on: held.base, remote: remote, pusher, pr) != nil
                {
                    return (held, true)
                }
                if isCI { throw Stop.outOfDate }
                rebuilt = try await HeldChanges(git: repos.git).rebuild(
                    held, onto: remote, pr: pr, message: message)
            }
        } catch let stop as Stop {
            throw stop
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            guard held.owner == CIHold.item else { throw .outOfDate }
            throw .end(.failed(ProposalTexts.couldntReadChange))
        }
        guard case .same(let change) = rebuilt else { throw .outOfDate }
        guard await replace(held.commit, with: change, pr) else {
            throw .end(.failed(RoundFailure.notSaved.message(for: .request)))
        }
        return (change, signed())
    }

    // Save the applying outbox while the PR has none. Nothing goes when the save fails, and the
    // outbox leaves the state again.
    private func save(_ outbox: Outbox, _ pr: PRKey) async throws(Stop) {
        let saved = await store.update { state in
            guard state.prs[pr] != nil, state.prs[pr]?.outbox == nil else { return }
            state.prs[pr]?.outbox = outbox
        }
        guard saved, store.state.prs[pr]?.outbox == outbox else {
            store.change { state in
                if state.prs[pr]?.outbox == outbox { state.prs[pr]?.outbox = nil }
            }
            throw .end(.failed(RoundFailure.notSaved.message(for: .request)))
        }
        changed()
    }

    // Send the applying outbox. RoundWrites settles its end: the proposals that went leave the
    // questions, their held refs go, and a drop keeps the others' proposals. kept: the outbox is
    // in the state already. One that stopped with a reason loses the row's reason first, since
    // the click goes on with it, and RoundWrites clears its mark. head: the read that said a held
    // CI fix can go, which RoundWrites then goes by rather than reading the PR again.
    // byItself: no click sends it (RoundWrites.run).
    private func send(
        _ outbox: Outbox, _ pr: PRKey, kept: Bool, head: HeadRead? = nil, byItself: Bool = false
    ) async -> Sent {
        if kept && outbox.stopped {
            await store.update { $0.prs[pr]?.lastError = nil }
            changed()
        }
        let final: Outbox
        do throws(RoundFailure) {
            final = try await writes.run(
                outbox, for: pr, head: head, byItself: byItself, shown: shown)
        } catch {
            if Task.isCancelled { return .ended(.notNow(.notReady)) }
            changed()
            // The card or the row shows the comment now, unless the card came back by itself.
            if case .newComment(let comment, _, _) = error,
                !byItself || store.state.prs[pr]?.outbox != nil
            {
                shown[comment.id] = comment.changedAt
            }
            let isBack = byItself && store.state.prs[pr]?.outbox == nil
            switch error {
            case .pushFailed(.moved), .pushFailed(.rewritten): return .moved
            case .pushFailed(.workflowScope): return .ended(await scopeRefused(pr))
            case .pushFailed(.unknown) where isBack:
                writes.recordHeld(error, pr)
                return .ended(.failed(ProposalTexts.notOnBranch))
            default:
                // It went back to its card, where nobody is looking.
                if isBack { writes.recordHeld(error, pr) }
                let text = error.message(for: .request)
                // An outbox that stays is marked stopped (RoundWrites) and waits for Try again or
                // the next Apply of its item, and the row says why.
                if store.state.prs[pr]?.outbox?.applying == true {
                    await store.update { $0.prs[pr]?.fail(error, .request) }
                    changed()
                }
                return .ended(.failed(text))
            }
        }
        // A scope refusal of an earlier Apply has its answer now.
        if store.state.prs[pr]?.lastError == ProposalTexts.noWorkflowScope {
            await store.update { $0.prs[pr]?.lastError = nil }
        }
        changed()
        // Everybody the user confirmed had dropped out by then.
        for post in final.posts where post.state == .done {
            if case .rerequest(nil, let confirmed?) = post.write, !confirmed.isEmpty {
                event(ProposalTexts.nobodyToAskEvent(pr))
            }
        }
        return .ended(
            .done(
                pushed: OutboxRules.fixCommit(final), unanswered: OutboxRules.unanswered(final),
                leftOpen: OutboxRules.leftOpen(final)))
    }

    // A workflow change that the gh login can't push: the card says so while the panel is open,
    // and the row keeps the same text as its tip after that, until an Apply goes.
    private func scopeRefused(_ pr: PRKey) async -> ApplyEnd {
        await store.update { $0.prs[pr]?.lastError = ProposalTexts.noWorkflowScope }
        changed()
        return .noWorkflowScope
    }

    // The branch moved under the push of the held commit. While tries are left, a new Apply of
    // the change rebuilds it on the new head, else it goes out of date. It asks the same people.
    private func moved(
        _ commit: CommitID?, _ pr: PRKey, tries: Int, asking: [String]?
    ) async -> ApplyEnd {
        guard let commit else { return .outOfDate }
        var change: HeldChange?
        for question in (store.state.prs[pr]?.questions ?? [:]).values
        where question.answer == nil && !question.outOfDate {
            if case .change(let held) = question.ask, held.commit == commit { change = held }
        }
        guard tries > 0, let change else { return await outOfDate(commit, pr) }
        return await applyChange(change, pr, tries: tries, asking: asking)
    }

    // Every question that holds the old held commit takes the rebuilt change, so the card shows
    // the patch that goes. The result is false when the save failed.
    func replace(_ old: CommitID, with new: HeldChange, _ pr: PRKey) async -> Bool {
        let saved = await store.update { state in
            guard var questions = state.prs[pr]?.questions else { return }
            for (id, question) in questions {
                if case .change(let change) = question.ask, change.commit == old {
                    questions[id]?.ask = .change(new)
                }
            }
            state.prs[pr]?.questions = questions
        }
        changed()
        return saved
    }

    // Every question that holds the held commit goes out of date, so its card offers Redo it.
    func outOfDate(_ commit: CommitID, _ pr: PRKey) async -> ApplyEnd {
        await store.update { state in
            guard var questions = state.prs[pr]?.questions else { return }
            for (id, question) in questions {
                if case .change(let change) = question.ask, change.commit == commit {
                    questions[id]?.outOfDate = true
                }
            }
            state.prs[pr]?.questions = questions
            state.prs[pr]?.dropStaleScopeReason()
        }
        changed()
        return .outOfDate
    }

    // The commit of the held CI fix is gone from the clone, so its card and its kept Apply go, with
    // a line in the Event log that says what happens to the failure (CIHold.lose).
    func lost(_ commit: CommitID, _ pr: PRKey, headMoved: Bool = false) async
        -> ApplyEnd
    {
        unread[pr] = nil
        var lost: LostFix?
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            lost = CIHold.lose(commit, from: &prState, headMoved: headMoved)
            state.prs[pr] = prState
        }
        changed()
        guard let lost else { return .notNow(.changed) }
        event(ProposalTexts.ciFixLostEvent(pr, lost))
        return .lost(lost)
    }

    // The ticket field changed since the card read it: the question goes out of date while it
    // still holds the same edit, so its card offers Redo it.
    private func ticketOutOfDate(_ edit: TicketEdit, item: NodeID, _ pr: PRKey) async
        -> ApplyEnd
    {
        await store.update { state in
            guard state.prs[pr]?.questions[item]?.ask == .ticket(edit) else { return }
            state.prs[pr]?.questions[item]?.outOfDate = true
        }
        changed()
        return .outOfDate
    }

    // Bifrost couldn't confirm what the ticket says now, so the question keeps that while it still
    // holds the same edit, also after a restart.
    private func ticketDoubtful(_ edit: TicketEdit, item: NodeID, _ pr: PRKey) async -> ApplyEnd {
        await store.update { state in
            forgotten.formUnion(state.forgetTexts(of: edit, but: item))
            guard state.prs[pr]?.questions[item]?.ask == .ticket(edit) else { return }
            var doubtful = edit
            doubtful.doubtful = true
            state.prs[pr]?.questions[item]?.ask = .ticket(doubtful)
        }
        changed()
        return .ticketDoubtful
    }

    // A line for the Event log, with each secret hidden.
    private func event(_ text: String) {
        eventLine(TokenMask.mask(text, token: nil))
    }

    // The newest GitHub time of each item's comments when its round read them.
    private static func seen(_ items: [NodeID], _ prState: PRState) -> [NodeID: Date] {
        var times: [NodeID: Date] = [:]
        for item in items { times[item] = prState.questions[item]?.seenUntil }
        return times
    }

    // GitHub's signed commit of the held change on the branch, or nil: a child of its base with its
    // exact tree, as SignedPusher finds it. The push then finds it too and sends nothing, so the
    // replies of an Apply that stopped after its push still go.
    private static func landed(
        _ commit: CommitID, on base: CommitID, remote: CommitID, _ pusher: Pusher, _ pr: PRKey
    ) async throws(PushRefusal) -> CommitID? {
        let tree = try await pusher.object(commit, pr: pr).tree
        return try await pusher.signedCommit(of: tree, on: base, remote: remote, pr: pr)
    }

    // The start of an earlier Apply whose answer to the item may be on GitHub, for each item that
    // has one (Question.sentFrom).
    private static func sent(_ items: [NodeID], _ prState: PRState) -> [NodeID: Date] {
        var times: [NodeID: Date] = [:]
        for item in items { times[item] = prState.questions[item]?.sentFrom }
        return times
    }

    // The held commit of an applying outbox, or nil for a held reply.
    private static func heldCommit(_ outbox: Outbox) -> CommitID? {
        for post in outbox.posts {
            if case .commit(_, _, let commit?) = post.write { return commit }
        }
        return nil
    }
}

extension ReviewRounds {
    // Apply the items' proposals in the order given (the panel gives card order), in one task of
    // ReviewRounds for the PR, apart from the queue. The result has an end for each item, and for
    // each other item an Apply covered with it, such as the second item of a shared change. All
    // are notNow, with the reason (applyRefusal), unless Reviews is on (a poll came, and no stop),
    // nothing else of the PR runs (no round, job, own request, other Apply, drop, discard or
    // Remove all clones) and the PR has no outbox, or only a kept applying one whose items are all
    // among these. While it runs, no round, own request or drop of the PR starts. The job check
    // covers a round's last steps too, after its round clears, where it moves and prunes its held
    // changes. Each reason an Apply didn't go gets one Event log line, so Apply all logs once for
    // the PR rather than once for each card, but an Apply that a stop cut off gets none: the stop
    // is the reason, and a kept outbox goes on after the next start. asking: the people the user
    // said yes to by name for another review, or nil when the click showed no names.
    package func applyProposals(
        _ pr: PRKey, items: [NodeID], asking: [String]? = nil
    ) async -> [NodeID: ApplyEnd] {
        guard !items.isEmpty else { return [:] }
        let proposals = proposals
        let covered = Set(items.flatMap { proposals.covered(pr, item: $0) })
        if let reason = applyRefusal(pr, items: covered) {
            let end = ApplyEnd.notNow(reason)
            let ends = Dictionary(uniqueKeysWithValues: covered.map { ($0, end) })
            logNotNow(pr, items: items, ends)
            return ends
        }
        let ends = await startApply(pr, items: covered) {
            var ends: [NodeID: ApplyEnd] = [:]
            for item in items where ends[item] == nil {
                if Task.isCancelled { break }
                let group = proposals.covered(pr, item: item)
                let end = await proposals.apply(pr, item: item, asking: asking)
                for each in group + [item] { ends[each] = end }
            }
            return ends
        }.value
        // The other edits to a field this Apply wrote to are read again, the ones on other PRs
        // after the next poll.
        if !proposals.forgotten.isEmpty {
            proposals.forgotten = []
            prepareTickets(pr)
        }
        // An item the loop never reached was cut off by a stop.
        let cut = Dictionary(items.map { ($0, ApplyEnd.notNow(.notReady)) }) { first, _ in first }
        let all = cut.merging(ends) { _, end in end }
        if !stopped { logNotNow(pr, items: items, all) }
        return all
    }

    // One Event log line for each reason that kept items of an Apply from going, in the order of
    // the items.
    private func logNotNow(_ pr: PRKey, items: [NodeID], _ ends: [NodeID: ApplyEnd]) {
        var logged: [NotNowReason] = []
        for item in items {
            guard case .notNow(let reason)? = ends[item], !logged.contains(reason) else { continue }
            logged.append(reason)
            eventLine(ProposalTexts.notNowEvent(pr, reason))
        }
    }

    // The items that an Apply of the PR covers while it runs, for the cards. A stored outbox
    // alone never counts, so no card spins after a quit.
    package func applying(_ pr: PRKey) -> Set<NodeID> {
        applyItems[pr] ?? []
    }

    // After a poll: the kept applying outbox of each PR of the user goes on when a quit or Watch
    // GitHub off cut it off. One that stopped with a reason (Outbox.stopped) waits for the next
    // Apply of its item or Try again, so a write that may have gone is never sent again by
    // itself.
    func checkApplies(_ poll: PollAnswer) {
        for pr in poll.mine.map(\.key) {
            guard let outbox = store.state.prs[pr]?.outbox, outbox.applying, !outbox.stopped
            else { continue }
            let items = Set(outbox.seen.keys)
            guard mayApply(pr, items: items) else { continue }
            let proposals = proposals
            startApply(pr, items: items) {
                await proposals.resume(pr)
                return [:]
            }
        }
    }

    // After a poll whose head moved off a held CI fix that may be on GitHub: look for it on the
    // branch (ProposalApply.look), as an Apply does, so nothing else of the PR runs meanwhile.
    func lookForCIFix(_ pr: PRKey) {
        guard mayApply(pr, items: []) else { return }
        let proposals = proposals
        startApply(pr, items: []) {
            await proposals.look(pr)
            return [:]
        }
    }

    // Try again on a PR with a kept applying outbox: the rest of its writes go through an Apply
    // in its task, as they are, with one rebuild of the change when the branch moved under its
    // push. The result is false when there's no such outbox or the Apply can't start now, so the
    // caller takes its usual path, whose round sends the rest first once it can.
    func tryApplyAgain(_ pr: PRKey) -> Bool {
        guard let outbox = store.state.prs[pr]?.outbox, outbox.applying else { return false }
        let items = Set(outbox.seen.keys)
        guard mayApply(pr, items: items) else { return false }
        let proposals = proposals
        startApply(pr, items: items) {
            await proposals.resume(pr, tries: 1)
            return [:]
        }
        return true
    }

    // True when an Apply of the items can start on the PR now (applyProposals).
    func mayApply(_ pr: PRKey, items: Set<NodeID>) -> Bool {
        applyRefusal(pr, items: items) == nil
    }

    // Why an Apply of the items can't start on the PR now, or nil when it can.
    func applyRefusal(_ pr: PRKey, items: Set<NodeID>) -> NotNowReason? {
        if !items.isDisjoint(with: inSubmission(pr)) { return .inSubmission }
        if stopped || removing || answer() == nil { return .notReady }
        if applies[pr] != nil || ownRuns[pr] != nil || drops[pr] != nil || discards[pr] != nil {
            return .otherRuns
        }
        if queue.runningJob(of: pr) != nil { return .roundRuns }
        guard let prState = store.state.prs[pr] else { return .changed }
        if prState.round != nil { return .roundRuns }
        guard let outbox = prState.outbox else { return nil }
        let covers =
            outbox.applying && !outbox.seen.isEmpty && Set(outbox.seen.keys).isSubset(of: items)
        return covers ? nil : .unsentWrites
    }

    // The cards whose fix is in a submission of yours that isn't finished, so nothing else takes
    // them.
    private func inSubmission(_ pr: PRKey) -> Set<NodeID> {
        store.state.prs[pr]?.items(holding: store.files[pr].held.fixes) ?? []
    }

    // The cards nothing can change now: the ones an Apply covers while it runs, and those.
    func taken(_ pr: PRKey) -> Set<NodeID> { applying(pr).union(inSubmission(pr)) }

    // True while Bifrost works on the PR, so the Merge button sends nothing (MergeFlow): an Apply,
    // an own request, a drop or a discard that runs, a round's job (also its last steps after the
    // round cleared), and what the state holds (MergeRule.ownWorkWaits).
    package func isBusy(_ pr: PRKey) -> Bool {
        if applies[pr] != nil || ownRuns[pr] != nil || drops[pr] != nil || discards[pr] != nil
            || queue.runningJob(of: pr) != nil
        {
            return true
        }
        return MergeRule.ownWorkWaits(pr, in: store.state)
    }

    // Start an Apply of the PR in its task, with the items it covers. Its end leaves applies and
    // wakes the queue, so a job of the PR that waited can start.
    @discardableResult
    private func startApply(
        _ pr: PRKey, items: Set<NodeID>,
        _ body: @escaping @MainActor () async -> [NodeID: ApplyEnd]
    ) -> Task<[NodeID: ApplyEnd], Never> {
        let task = Task {
            let ends = await body()
            applies[pr] = nil
            applyItems[pr] = nil
            if store.state.prs[pr]?.outbox != nil { queue.forgetClick(of: pr) }
            changed()
            queue.wake()
            return ends
        }
        applies[pr] = task
        applyItems[pr] = items
        changed()
        return task
    }
}
