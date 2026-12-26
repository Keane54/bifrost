// Apply and resolve (docs/behaviour/reviews.md, "The push and the writes"). The click on a card is
// the user's consent, so an Apply needs Reviews on but not "Address comments on my PRs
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
//   written there since the round, the first Apply only shows that (ApplyChecks.checkNeeded).
//   RoundWrites looks again before each reply and each resolve.
// - The writes go through an applying outbox (Outbox.applying) and RoundWrites, so the rules for
//   half-done writes hold: a write that may have gone is never sent twice, and a kept outbox goes
//   on as it is, never planned again. One that stopped with a reason waits for the next Apply of
//   its item or Try again, and one that a quit cut off goes on after the next poll
//   (ReviewRounds.checkApplies). When the quit was during its push and the change isn't on the
//   branch, it goes back to its card instead and waits for a click (RoundWrites.run).
// - Each Apply runs in a task of PRSideWork apart from the queue, one for each PR, and only
//   while nothing else of the PR runs, so its push and its prune of held refs never meet a round's.
//   One that can't go ends notNow with the reason (NotNowReason), which the card shows and the
//   Event log gets once for the click, so an Apply never ends with nothing to show.
import BifrostFoundation
import BifrostSessions
import Foundation

@MainActor
final class ProposalApply {
    // How one send of an applying outbox ended. moved: the branch moved under the push.
    private enum Sent {
        case ended(ApplyEnd)
        case moved
    }

    private let store: ReviewsStore
    private let repos: RepoStore
    private let writes: RoundWrites
    private let checks: ApplyChecks
    // The board that ticket edits go to now, if there's one.
    private let board: () -> (any TicketBoard)?
    private let now: () -> Date
    // The setting "Sign commits through GitHub" now. The outbox keeps it.
    private let signed: () -> Bool
    private let changed: () -> Void

    // How many polls in a row a kept Apply of a held CI fix waits for when it can't be checked.
    private static let unreadTries = 5
    // The ticket edits whose texts an Apply made old by writing to the same field, until the
    // rounds have them read again (ReviewRounds.applyProposals).
    var forgotten: Set<NodeID> = []

    init(
        store: ReviewsStore, repos: RepoStore, writes: RoundWrites, checks: ApplyChecks,
        board: @escaping () -> (any TicketBoard)?, now: @escaping () -> Date,
        signed: @escaping () -> Bool, changed: @escaping () -> Void
    ) {
        self.store = store
        self.repos = repos
        self.writes = writes
        self.checks = checks
        self.board = board
        self.now = now
        self.signed = signed
        self.changed = changed
    }

    // Apply the proposal of the item, or go on with the kept applying outbox that holds it. The
    // caller runs it only while nothing else of the PR runs (ReviewRounds.applyProposals).
    // asking: the people the click said yes to by name, or nil when it showed no names.
    func apply(_ pr: PRKey, item: NodeID, asking: [String]? = nil) async -> ApplyEnd {
        switch ApplyRule.click(item, in: store.state.prs[pr]) {
        case .goOn(let outbox): return await goOn(outbox, pr, asking: asking)
        case .change(let change): return await applyChange(change, pr, tries: 2, asking: asking)
        case .reply(let text): return await applyReply(text, item: item, pr, asking: asking)
        case .ticket(let edit): return await applyTicket(edit, item: item, pr, asking: asking)
        case .end(let end): return end
        }
    }

    // A click on a card of the kept applying outbox.
    private func goOn(_ kept: Outbox, _ pr: PRKey, asking: [String]?) async -> ApplyEnd {
        var outbox = kept
        // A new yes takes the place of the last one. A click without names leaves that alone.
        if let asking {
            outbox.confirmed = asking
            let saved = await store.saveBeforeWrite { [outbox] in $0.prs[pr]?.outbox = outbox }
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
            return await moved(Self.heldCommit(outbox), pr, tries: 1, asking: outbox.confirmed)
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

    // The items that an Apply of the item covers.
    func covered(_ pr: PRKey, item: NodeID) -> [NodeID] {
        ApplyRule.covered(item, in: store.state.prs[pr])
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
        do throws(ApplyStop) {
            try await checks.checkHeld(held, pr)
            let full = try await checks.read(pr)
            try await checks.checkNeeded(
                ProposalRules.sharing(held.commit, in: store.state.prs[pr] ?? PRState()), full, pr)
            let placed = try await place(held, full: full, pr: pr)
            change = placed.change
            head = try await checks.checkCI(change, pr)
            let prState = store.state.prs[pr] ?? PRState()
            let items = ProposalRules.sharing(change.commit, in: prState)
            guard !items.isEmpty else { throw .end(.notNow(.changed)) }
            outbox = OutboxRules.planApply(
                items: items, change: change, reply: nil, full: full,
                seen: ApplyChecks.seen(items, prState), startedAt: now(), signed: placed.signed,
                sent: Self.sent(items, prState))
            outbox.confirmed = asking
            try await save(outbox, pr)
        } catch {
            if Task.isCancelled { return .notNow(.notReady) }
            switch error {
            case .end(let end): return end
            case .outOfDate: return await checks.outOfDate(held.commit, pr)
            case .lost: return await checks.lost(held.commit, pr)
            }
        }
        switch await send(outbox, pr, kept: false, head: head) {
        case .ended(let end): return end
        case .moved: return await moved(change.commit, pr, tries: tries - 1, asking: asking)
        }
    }

    // The reply of an ask that has nothing else to send, posted as the session wrote it.
    private func applyReply(
        _ text: String, item: NodeID, _ pr: PRKey, asking: [String]?
    ) async -> ApplyEnd {
        let ask = store.state.prs[pr]?.questions[item]?.ask
        var outbox: Outbox
        do throws(ApplyStop) {
            let full = try await checks.read(pr)
            try await checks.checkNeeded([item], full, pr)
            let prState = store.state.prs[pr] ?? PRState()
            guard let question = prState.questions[item], question.answer == nil,
                !question.outOfDate, question.ask == ask
            else { throw .end(.notNow(.changed)) }
            outbox = OutboxRules.planApply(
                items: [item], change: nil, reply: text, full: full,
                seen: ApplyChecks.seen([item], prState), startedAt: now(), signed: signed(),
                sent: Self.sent([item], prState))
            outbox.confirmed = asking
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
    private func applyTicket(
        _ edit: TicketEdit, item: NodeID, _ pr: PRKey, asking: [String]?
    ) async -> ApplyEnd {
        // The card offers no Apply without them, so the board or the texts changed since it did.
        guard let board = board(), board.canEdit(edit.field), let texts = edit.texts else {
            // An earlier edit of this Apply all wrote to the same field. The card goes back to
            // reading, and the user sees the new text before it goes.
            return edit.texts == nil && forgotten.contains(item) ? .outOfDate : .notNow(.changed)
        }
        let full: FullPR
        do throws(ApplyStop) {
            full = try await checks.read(pr)
            try checks.check(full)
            try await checks.checkNeeded([item], full, pr)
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
        // Dismiss, for one), and the reply still has to go.
        var outbox = OutboxRules.planApply(
            items: [item], change: nil, reply: edit.reply, full: full,
            seen: [item: question.seenUntil], startedAt: now(), signed: signed(),
            sent: question.sentFrom.map { [item: $0] } ?? [:])
        outbox.confirmed = asking
        do throws(ApplyStop) {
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

    // MARK: - A kept Apply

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
        do throws(ApplyStop) {
            let now = try await checks.ciFixNow(
                commit, base: outbox.headSHA, pr, looks: began && !click)
            switch now {
            case .landed, .goes, .over: break
            case .needed, .unclear, .unread, .unseen:
                // Without its commit it can't go, now or at any later poll.
                if await HeldChanges(git: repos.git).find(commit, pr: pr) == .gone {
                    return .ends(await checks.lost(commit, pr))
                }
            }
            if click {
                let read = try await checks.checkClicked(now, commit, pr)
                checks.unread[pr] = nil
                return .goes(read)
            }
            switch CIApplyRule.kept(now, began: began) {
            case .takeBack(let why): await takeBack(why, looked: true, pr)
            case .go(let read):
                checks.unread[pr] = nil
                return .goes(read)
            case .outOfDate: throw .outOfDate
            case .wait:
                checks.unread[pr, default: 0] += 1
                if checks.unread[pr, default: 0] >= Self.unreadTries {
                    await takeBack(nil, looked: false, pr)
                }
            }
            return .ends(.notNow(.notReady))
        } catch {
            if case .end(let end) = error { return .ends(end) }
            checks.unread[pr] = nil
            await store.update { state in
                guard state.prs[pr]?.outbox == outbox else { return }
                state.prs[pr]?.outbox = nil
                if outbox.stopped { state.prs[pr]?.lastError = nil }
            }
            return .ends(await checks.outOfDate(commit, pr))
        }
    }

    // The head of the PR moved, and the held CI fix may be under it, since nobody could say whether
    // its push arrived. A fix that's on the branch is recorded and its card goes. One that isn't
    // there goes out of date, and while GitHub can't be read the card stays for the next poll.
    func look(_ pr: PRKey) async {
        guard let held = CIHold.waiting(in: store.state.prs[pr]) else { return }
        let commit = held.change.commit
        let now: CIApplyRule.Now
        do throws(ApplyStop) {
            now = try await checks.ciFixNow(commit, base: held.change.base, pr, looks: true)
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
        case .over: _ = await checks.outOfDate(commit, pr)
        case .unread, .unseen:
            if await HeldChanges(git: repos.git).find(commit, pr: pr) == .gone {
                _ = await checks.lost(commit, pr, headMoved: true)
            }
        case .needed, .goes, .unclear: break
        }
    }

    // The fix of a kept Apply goes back to its card (CIHold.takeBack), with one line in the Event
    // log, since nobody is looking at the card.
    private func takeBack(_ why: CIHoldReason?, looked: Bool, _ pr: PRKey) async {
        checks.unread[pr] = nil
        var said: [CIHoldReason] = []
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            said = CIHold.takeBack(&prState, why: why, looked: looked)
            state.prs[pr] = prState
        }
        changed()
        if !said.isEmpty { checks.event(ProposalTexts.ciApplyHeld(pr, said)) }
    }

    // MARK: - The steps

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
    private func place(_ held: HeldChange, full: FullPR, pr: PRKey) async throws(ApplyStop)
        -> (change: HeldChange, signed: Bool)
    {
        guard let target = PushTarget(full) else {
            throw .end(.failed(RoundFailure.pushFailed(.target).message(for: .request)))
        }
        let pusher = Pusher(git: repos.git, address: repos.clones.address(of: pr.repo))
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
                    throw ApplyStop.outOfDate
                }
                // Only a signed push can find GitHub's commit, so an unsigned one rebuilds.
                let isCI = held.owner == CIHold.item
                if signed() || isCI,
                    try await ApplyChecks.landed(
                        held.commit, on: held.base, remote: remote, pusher, pr) != nil
                {
                    return (held, true)
                }
                if isCI { throw ApplyStop.outOfDate }
                rebuilt = try await HeldChanges(git: repos.git).rebuild(
                    held, onto: remote, pr: pr, message: message)
            }
        } catch let stop as ApplyStop {
            throw stop
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            guard held.owner == CIHold.item else { throw .outOfDate }
            throw .end(.failed(ProposalTexts.couldntReadChange))
        }
        guard case .same(let change) = rebuilt else { throw .outOfDate }
        guard await checks.replace(held.commit, with: change, pr) else {
            throw .end(.failed(RoundFailure.notSaved.message(for: .request)))
        }
        return (change, signed())
    }

    // Save the applying outbox while the PR has none. Nothing goes when the save fails, and the
    // outbox leaves the state again.
    private func save(_ outbox: Outbox, _ pr: PRKey) async throws(ApplyStop) {
        let saved = await store.saveBeforeWrite { state in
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
                outbox, for: pr, head: head, byItself: byItself, shown: checks.shown)
        } catch {
            if Task.isCancelled { return .ended(.notNow(.notReady)) }
            changed()
            // The card or the row shows the comment now, unless the card came back by itself.
            if case .newComment(let comment, _, _) = error,
                !byItself || store.state.prs[pr]?.outbox != nil
            {
                checks.shown[comment.id] = comment.changedAt
            }
            let isBack = byItself && store.state.prs[pr]?.outbox == nil
            switch error {
            case .pushFailed(.moved), .pushFailed(.rewritten): return .moved
            case .pushFailed(.workflowScope): return .ended(await checks.scopeRefused(pr))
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
                checks.event(ProposalTexts.nobodyToAskEvent(pr))
            }
        }
        return .ended(
            .done(
                pushed: OutboxRules.fixCommit(final), unanswered: OutboxRules.unanswered(final),
                leftOpen: OutboxRules.leftOpen(final)))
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
        guard tries > 0, let change else { return await checks.outOfDate(commit, pr) }
        return await applyChange(change, pr, tries: tries, asking: asking)
    }

    // The ticket field changed since the card read it: the question goes out of date while it
    // still holds the same edit, so its card offers Redo.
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
    // PRSideWork for the PR, apart from the queue. The result has an end for each item, and for
    // each other item an Apply covered with it, such as the second item of a shared change. All
    // are notNow, with the reason (applyRefusal), unless Reviews is on (a poll came, and no stop),
    // nothing else of the PR runs (no round, job, own request, other Apply, drop, discard or
    // Remove all clones) and the PR has no outbox, or only a kept applying one whose items are all
    // among these. While it runs, no round, own request or drop of the PR starts. The job check
    // covers a round's last steps too, after its round clears, where it moves and prunes its held
    // changes. Each reason an Apply didn't go gets one Event log line, so Apply all logs once for
    // the PR rather than once for each card, but an Apply that a stop cut off gets none: the stop
    // is the reason, and a kept outbox goes on after the next start. asking: the people the user
    // said yes to by name for another review, or nil when the click showed no names. ended: hears
    // how each one went, before the next one starts.
    package func applyProposals(
        _ pr: PRKey, items: [NodeID], asking: [String]? = nil,
        ended: @escaping @MainActor ([NodeID: ApplyEnd]) -> Void = { _ in }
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
                let new = Dictionary((group + [item]).map { ($0, end) }) { first, _ in first }
                ends.merge(new) { _, new in new }
                ended(new)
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
        sideWork.applying(pr)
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
        ApplyRule.refusal(
            items, in: store.state.prs[pr],
            ApplyRule.Now(
                isReady: !stopped && !removing && answer() != nil, otherRuns: sideWork.isBusy(pr),
                jobRuns: queue.runningJob(of: pr) != nil, inSubmission: inSubmission(pr)))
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
    // round cleared), and what the state holds (MergeRule.ownWorkWaits). A resolved merge can't go
    // or be thrown away then either, and its buttons follow this.
    package func isBusy(_ pr: PRKey) -> Bool {
        sideWork.isBusy(pr) || queue.running.contains(pr)
            || MergeRule.ownWorkWaits(pr, in: store.state)
    }

    // Start an Apply of the PR, with the items it covers. Their cards spin until it ends
    // (sideWorkEnded).
    @discardableResult
    private func startApply(
        _ pr: PRKey, items: Set<NodeID>,
        _ body: @escaping @MainActor () async -> [NodeID: ApplyEnd]
    ) -> Task<[NodeID: ApplyEnd], Never> {
        let task = sideWork.start(.apply, on: pr, items: items, body)
        changed()
        return task
    }
}
