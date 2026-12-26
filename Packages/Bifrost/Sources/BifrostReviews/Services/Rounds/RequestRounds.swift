// The request part of the PR rounds (docs/behaviour/reviews.md, "Request rounds" and "The push and
// the writes"): the clicks on a PR of the user, the automatic rounds of a poll, and the run and
// the end of each request job, as an extension of ReviewRounds, which owns the queue, the gates
// (the halts, the one start of an untrusted clone, Remove all clones) and the review part.
// - A good poll queues a round for each PR of the user with new work only while the automatic
//   rounds are on and the user confirmed them in this app (ReviewsState.allowsAutoFix). Address
//   comments, Address Copilot comments, Try again and an answer start one also with the gate
//   closed, and so do Revise and Redo on a proposal, whose round takes only the
//   answered items.
// - A round (RequestRound) sends the writes of an earlier outbox first, then works, then sends
//   its own writes (RoundWrites). A round that was posting when Bifrost quit sends the rest of
//   its writes at the next start.
// - A failed round holds its items, so nothing tries it again by itself, and sends no
//   notification; a round that adds questions notifies once. A round whose full read failed
//   chose no items, so the poll waits WorkRule.readRetry before it queues the PR again. A round
//   whose writes stopped keeps the items where the outbox rules put them. Don't send the rest
//   drops an outbox that stays for Try again, and sends nothing (dropOutbox).
// - An own request of the user (OwnRequests) goes when a turn of the request session of the PR
//   ends and after each poll, while no round of the PR runs and nobody uses the session
//   (checkOwnRequest). A round that finds an own request file before it changes the worktree
//   lets the own request go first, then starts again (settleRequest).
// - After a round's outcome and after each poll, the PR's ticket proposals get the field's text
//   now and after the change from the board (prepareTickets), so the card can show both.
import BifrostFoundation
import BifrostSessions
import Foundation

extension ReviewRounds {
    // MARK: - The poll

    // Queue a request round for each PR of the user of the poll with new work, while the
    // automatic rounds are on (ReviewsState.allowsAutoFix). A PR from a fork, an ignored PR, a PR
    // with a round, an outbox or an entry of a round on a PR of the user (a request, conflict or
    // CI entry), and a PR that waits after a failed full read get none.
    func queueNewWork(_ poll: PollAnswer) {
        let state = store.state
        let config = config
        guard state.allowsAutoFix(config.autoFix) else { return }
        let fixFrom = state.fixFrom ?? state.turnedOnAt
        let baseline = Set(state.baseline)
        let posted = Set(state.posted.map(\.id))
        let time = now()
        let keys = poll.mine.filter { pr in
            let prState = state.prs[pr.key] ?? PRState()
            return !IgnoreRule.matches(config.ignore, pr.key.repo) && gate(pr.key).isFreeForNewWork
                && !waitsAfterEarlyFailure(pr.key, prState)
                && WorkRule.startsRound(
                    pr, prState, fixFrom: fixFrom, viewer: poll.viewer, baseline: baseline,
                    posted: posted, held: store.files[pr.key].held.conversations)
        }.map(\.key)
        guard !keys.isEmpty else { return }
        var added: [PRKey] = []
        store.change { state in
            for pr in keys where !state.queue.contains(where: { $0.pr == pr && $0.kind.isMine }) {
                state.queue.append(QueueEntry(pr: pr, kind: .request, at: time))
                added.append(pr)
            }
        }
        changed()
        for pr in added {
            queue.add(QueuedJob(pr: pr, kind: .request, since: time, trigger: .newWork))
        }
    }

    // True while the last round of the PR failed before it chose its items and its error stays: for
    // WorkRule.readRetry after a failure that the same again can get past, and until a click after
    // one that it can't. A clone or a read that keeps failing then costs one try in each wait, not
    // one at each poll. A good round clears the error, a click never waits, and a new start of
    // Bifrost tries once.
    func waitsAfterEarlyFailure(_ pr: PRKey, _ prState: PRState) -> Bool {
        guard prState.lastError != nil, let failed = earlyFailures[pr] else { return false }
        return !prState.next.offersTryAgain || timeline.now() - failed < WorkRule.readRetry
    }

    // MARK: - The own requests

    // After a poll: the own request of each PR of the user with a request session or an own
    // outbox. A cut list of the PRs of the user can lack a PR, so it acts on the PRs it has.
    func checkOwnRequests(_ poll: PollAnswer) {
        let state = store.state
        for pr in poll.mine {
            guard let prState = state.prs[pr.key],
                prState.requestSession != nil || prState.outbox?.own == true
            else { continue }
            checkOwnRequest(pr.key, in: poll)
        }
    }

    // Act on the own request of the user on the PR (OwnRequests) in a task of PRSideWork, while
    // no round of the PR runs and nobody uses its request session (it is idle with no box,
    // stopped or gone). A PR that the poll does not list as a PR of the user, a PR from a fork,
    // a PR with a drop or an Apply, and a PR whose own request runs get nothing. While Remove all
    // clones runs or after stop(), nothing starts.
    func checkOwnRequest(_ pr: PRKey, in poll: PollAnswer? = nil) {
        guard let polled = (poll ?? answer())?.mine.first(where: { $0.key == pr }),
            gate(pr).canTakeOwnRequest(polled)
        else { return }
        let own = own
        sideWork.start(.ownRequest, on: pr) {
            await own.run(pr)
            if let head = CommitID(polled.headSHA) { await own.endWaiting(pr, head: head) }
        }
    }

    // The round of the job found an own request of the user before it changed the worktree. The
    // own request goes first, in the task of the round: like the writes of an earlier round, a
    // halt does not cancel it, and a halt that came while it ran stops the round right after it.
    // Then the round starts again from its first step, so it reads the new head of the PR. A
    // round yields at most maxYields times; after that it fails as busy.
    // When the own request left its writes, the click of this job and of the ones that wait came
    // before the user could look at them, so it doesn't send them.
    // The conflict round and the CI round do the same (ConflictRounds, CIRounds). busy: the end of
    // a round that yielded too many times. chosen: the items that a halt gives back. restart: the
    // round again, with its job as it is now and the count of its yields.
    func yieldToOwnRequest(
        _ job: QueuedJob, yields: Int, chosen: [NodeID], busy: () async -> Void,
        restart: (_ job: QueuedJob, _ yields: Int) async -> Void
    ) async {
        var job = job
        let pr = job.pr
        guard yields < Self.maxYields else {
            await busy()
            return
        }
        holdHalts(pr)
        await own.run(pr)
        if store.state.prs[pr]?.outbox != nil {
            job.isClick = false
            queue.forgetClick(of: pr)
        }
        let halted = releaseHalts(pr)
        if halted || Task.isCancelled {
            await Task { [job] in await self.halted(job, chosen: chosen) }.value
            return
        }
        changed()
        await restart(job, yields + 1)
    }

    // The most times that one request job lets an own request go first.
    static let maxYields = 2

    // MARK: - Discard changes

    // The check of Discard changes when the user picks it: the changed files of the worktree
    // of the PR, sorted, for the confirm. discardNow takes only these, as they are now. A copy with
    // no change now gives nothing, and the reason of the row clears (there is nothing to discard).
    // notNow while the discard can't run (RequestGate.canDiscard), failed when git fails.
    package func changesToDiscard(_ pr: PRKey) async -> DiscardOutcome {
        guard gate(pr).canDiscard() else { return .notNow }
        guard let files = await repos.copies.stamps(pr) else { return .failed }
        guard gate(pr).canDiscard() else { return .notNow }
        guard !files.isEmpty else {
            await clearWaiting(pr)
            return .nothing
        }
        discardAsked[pr] = files
        return .files(files.keys.sorted())
    }

    // Discard changes, after the confirm of the user (docs/behaviour/reviews.md, "Your own
    // requests"), in a task of PRSideWork: no round, own request or second discard
    // of the PR starts while it runs, and waitForEnd() waits for it. The files that the
    // confirm named go back to the commit that the worktree is at (WorkingCopies.discard), an own
    // request file goes, and the reason of the row clears, so Address comments can start the round.
    // A file that changed or came after the question stays, and so does the reason.
    package func discardChanges(_ pr: PRKey, click: UserClick) async -> DiscardOutcome {
        guard gate(pr).canDiscard() else { return .notNow }
        return await sideWork.start(.discard, on: pr) { await self.discardNow(pr) }.value
    }

    // A worktree at the merge with the markers of a conflict round goes back to the head of the
    // PR, so a later own request works on the head.
    private func discardNow(_ pr: PRKey) async -> DiscardOutcome {
        // Nothing was asked, so there's nothing the user agreed to.
        guard let asked = discardAsked.removeValue(forKey: pr) else { return .notNow }
        guard let at = await repos.copies.worktreeCommit(pr),
            let paths = await repos.copies.changedPaths(pr)
        else {
            eventLine("Reviews: Bifrost couldn't read its copy of \(pr.text), so it kept it.")
            return .failed
        }
        guard gate(pr).canDiscard(discarding: true) else { return .notNow }
        guard !paths.isEmpty else {
            await clearWaiting(pr)
            return .nothing
        }
        guard await repos.copies.discard(pr, asked, to: at.conflictHead ?? at.commit) else {
            eventLine(
                "Reviews: Bifrost couldn't discard the changes in its copy of \(pr.text). git "
                    + "didn't reset it.")
            return .failed
        }
        await own.clear(pr)
        // git can list a file right after it wrote it, one with old line endings for example.
        if await repos.copies.unknownChanges(pr) == [] { await clearWaiting(pr) }
        eventLine("Reviews: Bifrost discarded the changes in its copy of \(pr.text).")
        return .discarded
    }

    // The reason of the row and its files clear.
    private func clearWaiting(_ pr: PRKey) async {
        await store.update { $0.prs[pr]?.waiting = nil }
        changed()
    }

    // What goes on on the PR now, for the rules of what may start there.
    private func gate(_ pr: PRKey) -> RequestGate {
        let state = store.state
        let queued = state.queue.filter { $0.pr == pr && $0.kind.isMine }
        return RequestGate(
            state: state.prs[pr] ?? PRState(), hasQueued: !queued.isEmpty,
            hasQueuedRequest: queued.contains { $0.kind == .request },
            hasJob: queue.runningJob(of: pr) != nil, sideWork: sideWork.running(on: pr),
            isInUse: sessions.requestInUse(pr), holdsUpRounds: sessions.holdsUpRounds(pr),
            isRemoving: removing, isStopped: stopped)
    }

    // MARK: - The clicks

    // Address comments (all the work, also the older and the held items) or Address Copilot
    // comments (the threads of the later Copilot reviews): queue one request round of a PR of the
    // user.
    package func handle(_ pr: PRKey, copilot: Bool) async {
        await queueRound(pr, trigger: copilot ? .copilot : .handleNow)
    }

    // Try again on a PR of the user: one request round on the held and the older items, after
    // the rest of the writes of an earlier round. The rest of an Apply's writes go through Apply
    // instead when it can start now (tryApplyAgain), since it can rebuild its change on a branch
    // that moved. The round still comes when a failed round left items in held, and it waits
    // for the Apply.
    package func tryAgain(_ pr: PRKey) async {
        if tryApplyAgain(pr), store.state.prs[pr]?.held.isEmpty != false { return }
        await queueRound(pr, trigger: .tryAgain)
    }

    // Cancel on a PR of the user: each queued round of the PR of the user (a request, conflict
    // or CI round) goes with its click. A round that runs stays.
    package func cancelRequest(_ pr: PRKey) async {
        guard store.state.prs[pr]?.round == nil, queue.runningJob(of: pr) == nil else { return }
        await dropQueued(pr)
    }

    // Each queued round of a PR of the user goes with its click.
    func dropQueued(_ pr: PRKey) async {
        queue.cancel(pr)
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind.isMine }
            state.prs[pr]?.clearClicks()
        }
        changed()
    }

    // Don't send the rest, on a PR of the user whose writes stopped and wait for Try again (a
    // kept outbox): the outbox goes, its done items are handled and the others wait in held (or,
    // for an Apply, keep their proposals), and the reason of the stop clears. Nothing goes to
    // GitHub. A round that runs or posts, and an own request or an Apply that runs, keep the
    // outbox, and while Remove all clones runs nothing changes.
    package func dropOutbox(_ pr: PRKey, click: UserClick) async {
        guard gate(pr).canDropOutbox else { return }
        let time = now()
        let outbox = store.state.prs[pr]?.outbox
        await store.update { state in
            guard var prState = state.prs[pr], prState.round == nil else { return }
            prState.dropOutbox(now: time, hold: prState.outbox?.applying != true)
            prState.lastError = nil
            prState.waiting = nil
            state.prs[pr] = prState
        }
        changed()
        // The commit of an own request did not reach GitHub: the change of the user stays in the
        // worktree as changes.
        if let outbox, outbox.own { await repos.copies.uncommit(pr, to: outbox.headSHA) }
    }

    // The answers of the user to the open questions of the PR: a text for a question, a pick or
    // the user's own option for choices, or Dismiss (PRState.texts and PRState.take). The texts
    // queue one request round, after the round that runs. False: nothing changed.
    @discardableResult
    package func answerQuestions(_ pr: PRKey, _ answers: [NodeID: QuestionAnswer]) async -> Bool {
        let click = cardClick(pr)
        guard !removing, let texts = store.state.prs[pr]?.texts(of: answers, click) else {
            return false
        }
        let time = now()
        let queued = store.state.queue.contains { $0.pr == pr && $0.kind == .request }
        var (dropped, refused): (Set<CommitID>, Bool) = ([], false)
        await store.update { state in
            guard let gone = state.prs[pr]?.take(answers, texts: texts, click, at: time) else {
                refused = true
                return
            }
            dropped = gone
            if !texts.isEmpty && !queued {
                state.queue.append(QueueEntry(pr: pr, kind: .request, at: time))
            }
        }
        if refused { return false }
        changed()
        if !texts.isEmpty {
            setup.allowOneStart(pr.repo)
            queue.add(
                QueuedJob(
                    pr: pr, kind: .request, since: time, trigger: .answer, rank: .asked))
        }
        // Only the refs of these commits go, so a round of the PR that holds new changes right
        // now keeps them.
        if !dropped.isEmpty, await repos.clones.hasClone(pr.repo) {
            await HeldChanges(git: repos.git).drop(dropped, of: pr)
        }
        return true
    }

    // Revise (notes) or Redo (no notes) on an open proposal of the PR: the answer goes
    // back to the session in a rework round, which takes only the answered items, even with the
    // automatic rounds on, and has to give each one a new proposal. PRState.rework says which
    // cards it answers. A request job that's already waiting becomes the rework round, unless a
    // click of the user (Address comments, Address Copilot comments or Try again) queued it, and
    // then it takes the items along with its own work. False: nothing changed.
    @discardableResult
    package func rework(_ pr: PRKey, item: NodeID, notes: String?) async -> Bool {
        // A held CI fix goes to a CI round instead, and only with notes.
        if item == CIHold.item { return await reworkCI(pr, notes: notes) }
        let click = cardClick(pr)
        guard !removing, let rework = store.state.prs[pr]?.rework(item, notes: notes, click)
        else { return false }
        let time = now()
        var asked = false
        await store.update { state in
            asked = state.prs[pr]?.take(rework, click, at: time) == true
            if asked, !state.queue.contains(where: { $0.pr == pr && $0.kind == .request }) {
                state.queue.append(QueueEntry(pr: pr, kind: .request, at: time))
            }
        }
        guard asked else { return false }
        changed()
        setup.allowOneStart(pr.repo)
        queue.add(QueuedJob(pr: pr, kind: .request, since: time, trigger: .rework, rank: .asked))
        queue.retrigger(pr, kind: .request, to: .rework) { trigger in
            trigger == .newWork || trigger == .answer
        }
        return true
    }

    private func cardClick(_ pr: PRKey) -> CardClick {
        CardClick(applying: taken(pr), resolved: resolvedThreads(pr), isWriting: isWriting(pr))
    }

    // True while a kept Apply could be going out. A discard and a clean-up send nothing.
    private func isWriting(_ pr: PRKey) -> Bool {
        store.state.prs[pr]?.round != nil || queue.runningJob(of: pr) != nil
            || sideWork.isBusy(pr, except: [.discard, .cleanUp])
    }

    // The threads of the PR that are resolved on GitHub: the ones the last poll shows, and the ones
    // a question remembers, since the poll only lists the newest (Question.thread). The panel reads
    // it too, so a card on one offers no Revise.
    package func resolvedThreads(_ pr: PRKey) -> Set<NodeID> {
        let polled = answer()?.mine.first { $0.key == pr }
        let marked = (store.state.prs[pr]?.questions ?? [:]).filter {
            $0.value.thread == .resolved || $0.value.thread == .broughtBack
        }
        return Set(polled?.threads.filter(\.isResolved).map(\.id) ?? []).union(marked.keys)
    }

    // The items of the PR whose conversations the last poll shows the user has answered since their
    // round (ProposalRules.answered). Their cards say so and stay out of Apply all.
    package func answeredThreads(_ pr: PRKey) -> Set<NodeID> {
        guard let answer = answer(), let polled = answer.mine.first(where: { $0.key == pr }) else {
            return []
        }
        return ProposalRules.answered(
            polled.threads, store.state.prs[pr]?.questions ?? [:], viewer: answer.viewer,
            posted: store.state.posted)
    }

    // Queue one request round of a PR of the user of the last poll that has no round and no
    // entry, with the click in the state, so a restart keeps it. A PR from a fork gets none.
    private func queueRound(_ pr: PRKey, trigger: RoundTrigger) async {
        guard gate(pr).canQueue(answer()?.mine.first { $0.key == pr }) else { return }
        let time = now()
        setup.allowOneStart(pr.repo)
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            if trigger == .copilot {
                prState.handleCopilot = true
            } else {
                prState.handleOlder = true
            }
            prState.lastError = nil
            prState.waiting = nil
            state.prs[pr] = prState
            state.queue.append(QueueEntry(pr: pr, kind: .request, at: time))
        }
        changed()
        queue.add(
            QueuedJob(
                pr: pr, kind: .request, since: time, trigger: trigger,
                isClick: trigger != .copilot, rank: .asked))
    }

    // MARK: - The jobs

    // The round of a request job. saved: the round of the state, of a job that goes on after a
    // restart: a running round waits for its session, and a posting round sends the rest of its
    // writes. yields: the times that the job let an own request go first.
    func runRequest(_ job: QueuedJob, saved: ActiveRound?, yields: Int = 0) async {
        let pr = job.pr
        if let saved {
            let round = makeRequestRound(job)
            await settleRequest(job, round) { () async throws(RequestRound.Stop) in
                saved.phase == .posting
                    ? try await round.resumePosting(saved) : try await round.resume(saved)
            }
            return
        }
        let time = now()
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind == .request }
            var prState = state.prs[pr] ?? PRState()
            prState.round = ActiveRound(
                phase: .preparing, startedAt: time, at: job.since, kind: .request)
            state.prs[pr] = prState
        }
        changed()
        let round = makeRequestRound(job)
        await settleRequest(job, round, yields: yields) { () async throws(RequestRound.Stop) in
            try await round.start()
        }
    }

    // One request round of the job on the services of the rounds. A job with no trigger (an
    // entry of the file) takes the click that the state saved. The outbox of the round keeps the
    // setting of the signed commits of now, and its held changes the co-author of now.
    private func makeRequestRound(_ job: QueuedJob) -> RequestRound {
        let pr = job.pr
        return RequestRound(
            pr: pr,
            parts: RequestRound.Parts(
                store: store, github: github, repos: repos, setup: setup, sessions: sessions,
                writes: writes, own: own, skills: skills, userHome: userHome, now: now),
            trigger: job.trigger ?? Self.requestTrigger(store.state.prs[pr]), isClick: job.isClick,
            model: config.requestModel, signed: config.signedCommits, coAuthor: config.coAuthor,
            autoFix: { [weak self] in self?.config.autoFix ?? false },
            hooks: roundHooks(pr),
            holdHalts: { [weak self] in self?.holdHalts(pr) },
            releaseHalts: { [weak self] in self?.releaseHalts(pr) ?? false })
    }

    // Run the steps of the request round, then end it by how they stopped: an outcome notifies
    // once when it added questions, and polls at once; a failure holds the items of the round
    // and shows its reason, with no notification; writes that stopped show their reason, notify of
    // the questions that the round had saved, and poll at once, because GitHub can hold a part of
    // them; an own request of the user goes first, then the round starts again. A round that a poll
    // started and that met somebody in the session holds nothing, so a later poll starts it again.
    private func settleRequest(
        _ job: QueuedJob, _ round: RequestRound, yields: Int = 0,
        _ steps: () async throws(RequestRound.Stop) -> RequestRound.Ended
    ) async {
        let pr = job.pr
        func endBusy() async {
            let isOurs = job.trigger == .newWork && job.rank == .automatic
            await failRequest(
                pr, .sessionBusy, hold: isOurs ? [] : round.chosen, early: isOurs)
        }
        do throws(RequestRound.Stop) {
            let end = try await steps()
            earlyFailures[pr] = nil
            switch end {
            case .accepted(let added):
                if added > 0 { notify(.needsYou(pr, questions: added)) }
                log.worked(.round(.request, pr))
                ended()
                prepareTickets(pr)
            case .nothing: log.worked(.round(.request, pr))
            case .closed: break
            }
        } catch {
            let stop: RequestRound.Stop = Task.isCancelled ? .halted : error
            switch stop {
            case .failed(.sessionBusy): await endBusy()
            case .failed(let failure):
                await failRequest(
                    pr, failure, hold: round.chosen, files: round.unsavedFiles,
                    early: round.chosen.isEmpty)
            case .wrote(let failure):
                await failRequest(pr, failure, hold: [], files: round.unsavedFiles)
                await round.nameUnkept()
                let open = round.openQuestions
                if open > 0 { notify(.needsYou(pr, questions: open)) }
                ended()
            case .waitForTrust(let refused): await waitForTrust(job, refused: refused)
            case .ownRequestFirst:
                await yieldToOwnRequest(
                    job, yields: yields, chosen: round.chosen,
                    busy: { await endBusy() },
                    restart: { await runRequest($0, saved: nil, yields: $1) })
            case .halted:
                await Task { await self.halted(job, chosen: round.chosen) }.value
            }
        }
    }

    // MARK: - The ticket texts

    // The most ticket texts that one pass of a PR's read gets. The rest wait for the next read.
    static let maxTicketPreps = 5

    // After a poll: the ticket texts of each PR of the user that has proposals waiting for them.
    func prepareTickets(_ poll: PollAnswer) {
        for pr in poll.mine { prepareTickets(pr.key) }
    }

    // Read the texts of the PR's ticket proposals that need them (ticketsToPrepare) from the
    // board, in a task of ReviewRounds (ticketPreps): one task for each PR, which takes the oldest
    // maxTicketPreps and runs their jobs one after another. A call while the PR's read runs starts
    // nothing beside it, but the read makes one more pass at its end (ticketPrepsAgain), so the
    // proposals of a round that ended meanwhile don't wait for the next poll. A PR with nothing to
    // read gets nothing, and after stop() nothing starts.
    func prepareTickets(_ pr: PRKey) {
        guard !stopped, let board else { return }
        if ticketPreps[pr] != nil {
            ticketPrepsAgain.insert(pr)
            return
        }
        guard !Self.ticketsToPrepare(store.state.prs[pr], board: board).isEmpty else { return }
        ticketPreps[pr] = Task {
            repeat {
                ticketPrepsAgain.remove(pr)
                await prepareTicketsNow(pr)
            } while ticketPrepsAgain.contains(pr) && !Task.isCancelled
            ticketPrepsAgain.remove(pr)
            ticketPreps[pr] = nil
        }
    }

    // Each job asks the board for the field's text now and after the change, and the answer is
    // saved only while the question still holds the same key, field and change, so a round that
    // changed it in the meantime keeps its new form. A job that failed marks the edit
    // (prepareFailed), so only a click tries it again (redoTicket), and the board wrote why to the
    // Event log. A field switched off while its job waited for a turn isn't a failure either: its
    // card points at Settings, and a later read takes it once it's set up again. Nor is a board
    // that can't run its jobs for now (TicketRead.later): the read ends with nothing saved, and
    // the next poll tries again. Nor is a stop: the edit waits for the next start. The new text
    // loses any AI credit the job added, while a line the field already held stays, so the card
    // shows what the apply job writes.
    private func prepareTicketsNow(_ pr: PRKey) async {
        guard let board else { return }
        let chosen = Self.ticketsToPrepare(store.state.prs[pr], board: board)
        for (id, edit) in chosen.prefix(Self.maxTicketPreps) {
            if Task.isCancelled { return }
            // An earlier job took a while, so the question or the settings may have moved on.
            guard case .ticket(let now)? = store.state.prs[pr]?.questions[id]?.ask, now == edit,
                board.canEdit(edit.field)
            else { continue }
            let read = await board.prepare(
                pr, key: edit.key, field: edit.field, change: edit.change)
            if Task.isCancelled { return }
            let texts: TicketTexts?
            switch read {
            case .texts(let found): texts = found.withoutCredit
            case .failed, .tooLong: texts = nil
            // The rest of the PR's edits would get the same answer.
            case .later: return
            }
            if texts == nil && !board.canEdit(edit.field) { continue }
            await store.update { state in
                guard case .ticket(var saved)? = state.prs[pr]?.questions[id]?.ask,
                    saved.key == edit.key, saved.field == edit.field, saved.change == edit.change
                else { return }
                if let texts { saved.texts = texts } else { saved.prepareFailed = true }
                saved.tooLong = read == .tooLong
                state.prs[pr]?.questions[id]?.ask = .ticket(saved)
            }
            changed()
        }
    }

    // The ticket proposals of the PR whose texts Bifrost still needs, oldest first: no texts yet,
    // no failed read, not quiet, and a field the board can edit now. A field that can't be edited
    // is left alone, so its card points at Settings, and a later read takes it once it's set up.
    static func ticketsToPrepare(_ prState: PRState?, board: any TicketBoard)
        -> [(id: NodeID, edit: TicketEdit)]
    {
        var waiting: [(id: NodeID, edit: TicketEdit, at: Date)] = []
        for (id, question) in prState?.questions ?? [:] {
            guard case .ticket(let edit) = question.ask, edit.texts == nil, !edit.prepareFailed,
                !question.isQuiet, board.canEdit(edit.field)
            else { continue }
            waiting.append((id, edit, question.at))
        }
        waiting.sort { ($0.at, $0.id.text) < ($1.at, $1.id.text) }
        return waiting.map { ($0.id, $0.edit) }
    }

    // MARK: - The ends

    // A failed request round (PRState.failRequest), with no notification.
    // files: the changes that the safety net found (WaitsForYou.files). After a turn with none, it
    // looks at what the agent left in the copy. An own request file keeps its changes for that one.
    func failRequest(
        _ pr: PRKey, _ failure: RoundFailure, hold items: [NodeID], files: [String] = [],
        early: Bool = false
    ) async {
        earlyFailures[pr] = early ? timeline.now() : nil
        var files = files
        if files.isEmpty, !failure.waitsForYou, store.state.prs[pr]?.round?.phase == .running,
            await !own.waits(pr)
        {
            files = await repos.copies.unknownChanges(pr) ?? []
        }
        logFailure(failure.record(for: pr, kind: .request))
        await store.update { state in
            state.prs[pr]?.failRequest(failure, hold: items, files: files)
        }
        changed()
    }

    // The work of a PR of the user that merged goes: its copy (dropCopy) and its cards
    // (dropCards). The handled items and the asked reviewers stay. Nothing posts.
    func dropRequest(_ pr: PRKey) async {
        await dropCopy(pr)
        await dropCards(pr)
        await store.update { $0.prs[pr]?.loseMerged() }
        leftOutReads[pr] = nil
        changed()
    }

    // The copy and the request session of a PR of the user went (endCopy). Its queue entries
    // (request, conflict and CI) and its clicks go too. Its cards stay (PRState.hasCards), and
    // their held refs stay with them, as those live in the clone. keptSince gets the time that the
    // PR went away.
    func dropCopy(_ pr: PRKey) async {
        earlyFailures[pr] = nil
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind.isMine }
            state.prs[pr]?.loseCopy()
        }
        changed()
    }

    // The cards and the marks of a PR of the user go (PRState.clearCards), and each held ref that
    // nothing needs any more leaves the clone.
    func dropCards(_ pr: PRKey) async {
        await store.update { $0.prs[pr]?.clearCards() }
        // With no clone there's no ref to drop, and git would only fail to list them.
        if await repos.clones.hasClone(pr.repo) {
            let keeping = store.state.prs[pr]?.heldCommits ?? []
            await HeldChanges(git: repos.git).prune(pr, keeping: keeping)
        }
        changed()
    }

    // The click that an entry of the file waits with: Address comments, Address Copilot comments,
    // Revise or Redo, or new work (an automatic round or an answer).
    static func requestTrigger(_ prState: PRState?) -> RoundTrigger {
        if prState?.handleOlder == true { return .handleNow }
        if prState?.handleCopilot == true { return .copilot }
        return prState?.reworkOnly == true ? .rework : .newWork
    }
}
