// The request part of the PR rounds (docs/behaviour/reviews.md, "Request rounds" and "The push and
// the writes"): the clicks on a PR of the user, the automatic rounds of a poll, and the run and
// the end of each request job, as an extension of ReviewRounds, which owns the queue, the gates
// (the halts, the one start of an untrusted clone, Remove all clones) and the review part.
// - A good poll queues a round for each PR of the user with new work only while the automatic
//   rounds are on and the user confirmed them in this app (ReviewsState.allowsAutoFix). Address
//   now, Address Copilot comments, Try again and an answer start one also with the gate closed, and
//   so do Ask for changes and Redo it on a proposal, whose round takes only the answered items.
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
            return !IgnoreRule.matches(config.ignore, pr.key.repo) && prState.round == nil
                && prState.outbox == nil && queue.runningJob(of: pr.key) == nil
                && !state.queue.contains { $0.pr == pr.key && $0.kind.isMine }
                && !waitsAfterEarlyFailure(pr.key, prState)
                && WorkRule.startsRound(
                    pr, prState, fixFrom: fixFrom, viewer: poll.viewer, baseline: baseline,
                    posted: posted)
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

    // Act on the own request of the user on the PR (OwnRequests) in a task of ReviewRounds, while
    // no round of the PR runs and nobody uses its request session (it is idle with no box,
    // stopped or gone). A PR that the poll does not list as a PR of the user, a PR from a fork,
    // a PR with a drop or an Apply, and a PR whose own request runs get nothing. While Remove all
    // clones runs or after stop(), nothing starts. The end of the task wakes the queue: no round
    // of the PR starts while it runs (isReady).
    func checkOwnRequest(_ pr: PRKey, in poll: PollAnswer? = nil) {
        guard !removing, !stopped, ownRuns[pr] == nil, applies[pr] == nil, drops[pr] == nil,
            discards[pr] == nil, queue.runningJob(of: pr) == nil,
            store.state.prs[pr]?.round == nil,
            let polled = (poll ?? answer())?.mine.first(where: { $0.key == pr }),
            !polled.isCrossRepository, !sessions.requestInUse(pr)
        else { return }
        let own = own
        ownRuns[pr] = Task {
            await own.run(pr)
            if let head = CommitID(polled.headSHA) { await own.endWaiting(pr, head: head) }
            ownRuns[pr] = nil
            if store.state.prs[pr]?.outbox != nil { queue.forgetClick(of: pr) }
            queue.wake()
        }
    }

    // The round of the job found an own request of the user before it changed the worktree. The
    // own request goes first, in the task of the round: like the writes of an earlier round, a
    // halt does not cancel it, and a halt that came while it ran stops the round right after it.
    // Then the round starts again from its first step, so it reads the new head of the PR. A
    // round yields at most maxYields times; after that it fails as busy.
    // The conflict round does the same (ConflictRounds.swift). busy: the end of a round that
    // yielded too many times. chosen: the items that a halt gives back. restart: the round again,
    // with the count of its yields.
    func yieldToOwnRequest(
        _ job: QueuedJob, yields: Int, chosen: [NodeID], busy: () async -> Void,
        restart: (_ yields: Int) async -> Void
    ) async {
        let pr = job.pr
        guard yields < Self.maxYields else {
            await busy()
            return
        }
        holdHalts(pr)
        await own.run(pr)
        let halted = releaseHalts(pr)
        if halted || Task.isCancelled {
            await Task { await self.halted(job, chosen: chosen) }.value
            return
        }
        changed()
        await restart(yields + 1)
    }

    // The most times that one request job lets an own request go first.
    static let maxYields = 2

    // MARK: - Discard these changes

    // The check of Discard these changes when the user picks it: the changed files of the worktree
    // of the PR, sorted, for the confirm. discardNow takes only these, as they are now. A copy with
    // no change now gives nothing, and the reason of the row clears (there is nothing to discard).
    // notNow while the discard can't run (canDiscard), failed when git fails.
    package func changesToDiscard(_ pr: PRKey) async -> DiscardOutcome {
        guard canDiscard(pr) else { return .notNow }
        guard let files = await repos.stamps(pr) else { return .failed }
        guard canDiscard(pr) else { return .notNow }
        guard !files.isEmpty else {
            await clearWaiting(pr)
            return .nothing
        }
        discardAsked[pr] = files
        return .files(files.keys.sorted())
    }

    // Discard these changes, after the confirm of the user (docs/behaviour/reviews.md, "Your own
    // requests"), in a task of ReviewRounds (discards): no round, own request or second discard
    // of the PR starts while it runs, and waitForEnd() waits for it. The files that the
    // confirm named go back to the commit that the worktree is at (RepoStore.discard), an own
    // request file goes, and the reason of the row clears, so Address now can start the round. A
    // file that changed or came after the question stays, and so does the reason.
    package func discardChanges(_ pr: PRKey, click: UserClick) async -> DiscardOutcome {
        guard canDiscard(pr) else { return .notNow }
        let task = Task { await discardNow(pr) }
        discards[pr] = task
        let outcome = await task.value
        discards[pr] = nil
        queue.wake()
        return outcome
    }

    // A worktree at the merge with the markers of a conflict round goes back to the head of the
    // PR, so a later own request works on the head.
    private func discardNow(_ pr: PRKey) async -> DiscardOutcome {
        // Nothing was asked, so there's nothing the user agreed to.
        guard let asked = discardAsked.removeValue(forKey: pr) else { return .notNow }
        guard let at = await repos.worktreeCommit(pr), let paths = await repos.changedPaths(pr)
        else {
            eventLine("Reviews: Bifrost couldn't read its copy of \(pr.text), so it kept it.")
            return .failed
        }
        guard canDiscard(pr, discarding: true) else { return .notNow }
        guard !paths.isEmpty else {
            await clearWaiting(pr)
            return .nothing
        }
        await own.clear(pr)
        guard await repos.discard(pr, asked, to: at.conflictHead ?? at.commit) else {
            eventLine(
                "Reviews: Bifrost couldn't discard the changes in its copy of \(pr.text). git "
                    + "didn't reset it.")
            return .failed
        }
        // git can list a file right after it wrote it, one with old line endings for example.
        if await repos.unknownChanges(pr) == [] { await clearWaiting(pr) }
        eventLine("Reviews: Bifrost discarded the changes in its copy of \(pr.text).")
        return .discarded
    }

    // The reason of the row and its files clear.
    private func clearWaiting(_ pr: PRKey) async {
        await store.update { $0.prs[pr]?.waiting = nil }
        changed()
    }

    // True when Discard these changes can run on the PR: its row waits for the user, and nothing
    // can change its worktree now (no round, job, own request, Apply, drop, discard or kept outbox,
    // nobody uses its session, no Remove all clones). discarding: the call comes from the
    // discard itself.
    private func canDiscard(_ pr: PRKey, discarding: Bool = false) -> Bool {
        guard let prState = store.state.prs[pr] else { return false }
        return !removing && prState.waiting != nil && prState.round == nil
            && prState.outbox == nil && queue.runningJob(of: pr) == nil && ownRuns[pr] == nil
            && applies[pr] == nil && drops[pr] == nil && (discarding || discards[pr] == nil)
            && !sessions.requestInUse(pr)
    }

    // MARK: - The clicks

    // Address now (all the work, also the older and the held items) or Address Copilot comments
    // (the threads of the later Copilot reviews): queue one request round of a PR of the user.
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
        guard !removing, store.state.prs[pr]?.round == nil,
            store.state.prs[pr]?.outbox != nil, queue.runningJob(of: pr) == nil,
            ownRuns[pr] == nil, applies[pr] == nil
        else { return }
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
        if let outbox, outbox.own { await repos.uncommit(pr, to: outbox.headSHA) }
    }

    // The answers of the user to the open questions of the PR: a text for a question, a pick or
    // the user's own option for choices, or I'll handle it. Each answer names an open question,
    // a text has from 1 to Question.maxAnswer characters after the trim, and a text only goes
    // to a card that takes an answer now (ProposalRules.takesAnswer), so a round or an Apply
    // never loses it, and never to one whose thread is resolved (resolvedThreads), which no round
    // would take; else nothing changes and the result is false. An item that the user
    // handles is handled with the time of the question as its reply time, its sentFrom mark
    // waits for its next question (PRState.keptSentFrom), and the held ref of its change goes
    // once no other question holds it. An answered item leaves the held items,
    // so the round finds it as work, and the texts queue one request round (after the round that
    // runs).
    @discardableResult
    package func answerQuestions(_ pr: PRKey, _ answers: [NodeID: QuestionAnswer]) async -> Bool {
        guard !removing, !answers.isEmpty, let prState = store.state.prs[pr] else {
            return false
        }
        var texts: [NodeID: String] = [:]
        let resolved = resolvedThreads(pr)
        for (id, answer) in answers {
            // Clear also takes a quiet question that the user had answered.
            guard let question = prState.questions[id],
                question.answer == nil || (question.isQuiet && answer == .handleMyself),
                !question.isQuiet || canClear(id, prState, pr)
            else { return false }
            if case .text(let raw) = answer {
                // A held CI fix only goes back through Ask for changes or Redo it (reworkCI).
                guard id != CIHold.item else { return false }
                let text = raw.trimmed()
                guard !text.isEmpty, text.utf16.count <= Question.maxAnswer,
                    takesAnswer(id, prState, pr), !resolved.contains(id)
                else { return false }
                texts[id] = text
            }
        }
        let time = now()
        let queued = store.state.queue.contains { $0.pr == pr && $0.kind == .request }
        let applying = taken(pr)
        let writing = isWriting(pr)
        var (dropped, refused): (Set<CommitID>, Bool) = ([], false)
        await store.update { state in
            guard var prState = state.prs[pr],
                answers.keys.allSatisfy({
                    if texts[$0] != nil {
                        return ProposalRules.takesAnswer($0, in: prState, applying: applying)
                    }
                    return prState.questions[$0]?.isQuiet != true
                        || ProposalRules.canClear($0, in: prState, applying: applying)
                })
            else {
                refused = true
                return
            }
            for (id, answer) in answers {
                guard let question = prState.questions[id] else { continue }
                // Clear on a quiet card ends its kept Apply for good, so neither Try again nor a
                // start sends it. Another card it was for keeps its proposal.
                if answer == .handleMyself, question.isQuiet, !writing,
                    ProposalRules.isKept(id, in: prState)
                {
                    prState.dropOutbox(now: time, hold: false)
                    prState.lastError = nil
                }
                switch answer {
                case .text:
                    prState.questions[id]?.answer = texts[id]
                    // The user has seen what happened to the conversation, so this answer counts.
                    prState.questions[id]?.thread = nil
                case .handleMyself where id == CIHold.item:
                    // The user takes the failed CI of that head over, as I'll handle it on the CI
                    // card does, so no CI round starts on it. A fix that's out of date by now is
                    // only cleared, since its failure is over and a new one there still needs a
                    // round. It's no comment, so nothing is handled.
                    prState.questions[id] = nil
                    if case .change(let held) = question.ask {
                        dropped.insert(held.commit)
                        if !question.outOfDate, prState.ci?.chain.contains(held.base) == true {
                            prState.ci?.userHandles = held.base
                        }
                    }
                case .handleMyself:
                    prState.keepSentFrom(id, now: time)
                    prState.questions[id] = nil
                    prState.handled[id] = Handled(at: time, lastReplyAt: question.seenUntil)
                    if case .change(let held) = question.ask { dropped.insert(held.commit) }
                }
            }
            prState.held.removeAll { answers.keys.contains($0) }
            prState.pruneSentFrom(now: time)
            prState.dropStaleScopeReason()
            dropped.subtract(prState.heldCommits)
            state.prs[pr] = prState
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
        if !dropped.isEmpty, await repos.hasClone(pr.repo) {
            await HeldChanges(git: repos.git).drop(dropped, of: pr)
        }
        return true
    }

    // Ask for changes (notes) or Redo it (no notes) on an open proposal of the PR: the answer goes
    // back to the session in a rework round, which takes only the answered items, even with the
    // automatic rounds on, and has to give each one a new proposal. Every card that shares the
    // held change gets the same answer and loses its out of date mark, so none of them can push
    // the change the user just sent back. Notes have from 1 to Question.maxAnswer characters
    // after the trim. Redo it is only for a proposal that's out of date, and its answer is
    // ProposalRules.redoAnswer. The click stays in the state (reworkOnly), so a restart keeps the
    // round's shape, and a request job that's already waiting becomes the rework round, unless a
    // click of the user (Address now, Address Copilot comments or Try again) queued it, and then it
    // takes the items along with its own work. A card whose thread the last poll shows resolved
    // isn't work for any round, so it's never answered here and a click on it gives false. One
    // that shares the change goes in the same save instead, card and all, so it can't push the
    // change the user sent back either. The answered card still holds the commit, so the ref
    // stays until the rework round prunes it. Nothing marks the dropped card handled, so a later
    // round takes it as new work if its thread reopens, and its sentFrom mark waits for that
    // (PRState.keptSentFrom). Every card of the change has to take an answer now
    // (ProposalRules.takesAnswer), or none changes. Anything else changes nothing and gives false
    // too.
    @discardableResult
    package func rework(_ pr: PRKey, item: NodeID, notes: String?) async -> Bool {
        // A held CI fix goes to a CI round instead, and only with notes.
        if item == CIHold.item { return await reworkCI(pr, notes: notes) }
        guard !removing, let prState = store.state.prs[pr],
            let question = prState.questions[item], question.ask.isProposal,
            question.answer == nil
        else { return false }
        let resolved = resolvedThreads(pr)
        guard !resolved.contains(item) else { return false }
        let group = ProposalRules.sharers(of: item, in: prState)
        let items = group.filter { !resolved.contains($0) }
        let left = group.filter(resolved.contains)
        guard group.allSatisfy({ takesAnswer($0, prState, pr) }) else { return false }
        let answer: String
        if let notes {
            answer = notes.trimmed()
            guard !answer.isEmpty, answer.utf16.count <= Question.maxAnswer else { return false }
        } else {
            guard question.outOfDate else { return false }
            answer = ProposalRules.redoAnswer
        }
        let (time, applying) = (now(), taken(pr))
        var asked = false
        await store.update { state in
            guard var prState = state.prs[pr],
                group.allSatisfy({
                    prState.questions[$0]?.answer == nil
                        && ProposalRules.takesAnswer($0, in: prState, applying: applying)
                })
            else { return }
            asked = true
            for id in items {
                prState.questions[id]?.answer = answer
                prState.questions[id]?.outOfDate = false
                prState.questions[id]?.thread = nil
            }
            for id in left {
                prState.keepSentFrom(id, now: time)
                prState.questions[id] = nil
            }
            prState.pruneSentFrom(now: time)
            prState.dropStaleScopeReason()
            prState.reworkOnly = true
            prState.held.removeAll { items.contains($0) }
            state.prs[pr] = prState
            if !state.queue.contains(where: { $0.pr == pr && $0.kind == .request }) {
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

    // True when the item's card can go back to the session now, with the items of the PR's
    // running Apply.
    private func takesAnswer(_ item: NodeID, _ prState: PRState, _ pr: PRKey) -> Bool {
        ProposalRules.takesAnswer(item, in: prState, applying: taken(pr))
    }

    // The same for Clear, which also waits for whatever could be sending a kept Apply.
    private func canClear(_ item: NodeID, _ prState: PRState, _ pr: PRKey) -> Bool {
        if ProposalRules.isKept(item, in: prState), isWriting(pr) { return false }
        return ProposalRules.canClear(item, in: prState, applying: taken(pr))
    }

    private func isWriting(_ pr: PRKey) -> Bool {
        store.state.prs[pr]?.round != nil || queue.runningJob(of: pr) != nil
            || ownRuns[pr] != nil || applies[pr] != nil
    }

    // The threads of the PR that are resolved on GitHub: the ones the last poll shows, and the ones
    // a question remembers, since the poll only lists the newest (Question.thread). The panel reads
    // it too, so a card on one offers no Ask for changes.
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
        guard !removing, let polled = answer()?.mine.first(where: { $0.key == pr }),
            !polled.isCrossRepository
        else { return }
        let state = store.state
        guard state.prs[pr]?.round == nil,
            !state.queue.contains(where: { $0.pr == pr && $0.kind == .request }),
            queue.runningJob(of: pr) == nil
        else { return }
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
            switch saved.phase {
            case .running:
                let round = makeRequestRound(job)
                await settleRequest(job, round) { () async throws(RequestRound.Stop) in
                    try await round.resume(saved)
                }
            case .posting:
                await writes.resume(pr)
                earlyFailures[pr] = nil
                changed()
                ended()
            case .preparing:
                break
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
    // and shows its reason, with no notification; writes that stopped show their reason and poll
    // at once, because GitHub can hold a part of them; an own request of the user goes first,
    // then the round starts again.
    private func settleRequest(
        _ job: QueuedJob, _ round: RequestRound, yields: Int = 0,
        _ steps: () async throws(RequestRound.Stop) -> RequestRound.Ended
    ) async {
        let pr = job.pr
        do throws(RequestRound.Stop) {
            let end = try await steps()
            earlyFailures[pr] = nil
            switch end {
            case .accepted(_, let added):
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
            case .failed(let failure):
                await failRequest(
                    pr, failure, hold: round.chosen, files: round.unsavedFiles,
                    early: round.chosen.isEmpty)
            case .wrote(let failure):
                await failRequest(pr, failure, hold: [], files: round.unsavedFiles)
                ended()
            case .waitForTrust(let refused): await waitForTrust(job, refused: refused)
            case .ownRequestFirst:
                await yieldToOwnRequest(
                    job, yields: yields, chosen: round.chosen,
                    busy: { await failRequest(pr, .sessionBusy, hold: round.chosen) },
                    restart: { await runRequest(job, saved: nil, yields: $0) })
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

    // A failed request round: the round clears, its items wait in held, the click is spent, and
    // the row shows the reason with Try again. So a failure never starts again by itself. A
    // failure that only the user can clear (changes that no round made) shows Needs you with
    // its reason instead, and Address now starts the round again.
    // files: the changes that the safety net found (WaitsForYou.files).
    func failRequest(
        _ pr: PRKey, _ failure: RoundFailure, hold items: [NodeID], files: [String] = [],
        early: Bool = false
    ) async {
        earlyFailures[pr] = early ? timeline.now() : nil
        logFailure(failure.record(for: pr, kind: .request))
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            // A round that's posting saved its outcome already, so an answered item now is a
            // click that came after, which it never took.
            let round = prState.round
            let took = round?.phase == .posting ? [] : items + (round?.items.keys.map { $0 } ?? [])
            prState.spendRework(took: took)
            prState.round = nil
            if failure.waitsForYou {
                prState.keepWaiting(
                    WaitsForYou(
                        reason: failure.message(for: .request), files: files,
                        kind: failure == .changesNotOnGitHub ? .unpushedRequest : .other),
                    adoptsKind: false)
                prState.lastError = nil
            } else {
                prState.fail(failure, .request)
            }
            prState.handleOlder = false
            prState.handleCopilot = false
            prState.hold(items)
            state.prs[pr] = prState
        }
        changed()
    }

    // The work of a PR of the user that merged goes: its copy (dropCopy) and its cards
    // (dropCards). The handled items and the asked reviewers stay. Nothing posts.
    func dropRequest(_ pr: PRKey) async {
        await dropCopy(pr)
        await dropCards(pr)
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            // The user's change went with the copy, so its own request can't go any more.
            prState.outbox = nil
            prState.keptSince = nil
            if prState.round == nil { prState.lastError = nil }
            state.prs[pr] = prState
        }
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
            guard var prState = state.prs[pr] else { return }
            prState.keptSince = prState.hasCards ? prState.leftOutSince ?? prState.keptSince : nil
            prState.clearCopy()
            // The copy has none of the user's change any more, so its own request can't go.
            if prState.outbox?.own == true { prState.outbox = nil }
            state.prs[pr] = prState
        }
        changed()
    }

    // The cards and the marks of a PR of the user go (PRState.clearCards), and each held ref that
    // nothing needs any more leaves the clone.
    func dropCards(_ pr: PRKey) async {
        await store.update { $0.prs[pr]?.clearCards() }
        // With no clone there's no ref to drop, and git would only fail to list them.
        if await repos.hasClone(pr.repo) {
            let keeping = store.state.prs[pr]?.heldCommits ?? []
            await HeldChanges(git: repos.git).prune(pr, keeping: keeping)
        }
        changed()
    }

    // The click that an entry of the file waits with: Address now, Address Copilot comments, Ask
    // for changes or Redo it, or new work (an automatic round or an answer).
    static func requestTrigger(_ prState: PRState?) -> RoundTrigger {
        if prState?.handleOlder == true { return .handleNow }
        if prState?.handleCopilot == true { return .copilot }
        return prState?.reworkOnly == true ? .rework : .newWork
    }
}
