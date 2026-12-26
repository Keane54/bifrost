// The conflict part of the PR rounds (docs/behaviour/reviews.md, "Merge conflicts"): the poll,
// Resolve conflicts, Push merge and Discard, and the run and the end of each conflict job, as an
// extension of ReviewRounds, which owns the queue, the gates (the halts, the one start of an
// untrusted clone, Remove all clones) and the other parts. ConflictRound holds the steps of one
// round.
// - A good poll queues a conflict round for each PR of the user that ConflictRule accepts: the
//   setting "Resolve merge conflicts automatically" and its consent, and one attempt for each
//   pair of a head and a base (the conflict mark). Resolve conflicts starts one also with the gate
//   closed, and also on a pair that was tried.
// - A conflict round keeps each failure in the conflict mark of its pair, never in lastError, so
//   the row shows "Conflicts" with the reason and no automatic round tries the pair again. A
//   round that ends with no text (the PR closed, GitHub sees no conflict now, the head moved, the
//   gate closed) removes its working mark: the pair was not tried. A round that the work of a
//   person stops (the safety net, or an own request file of its turn) removes its working mark
//   too, and the row shows Requires attention.
// - A finished merge waits in the mark (ConflictMark.kept) until the user pushes or discards it, or
//   goes by itself where they allow that and nothing stands against it. A failed push and one that
//   a quit cut off leave it there too. No round starts on that head by itself, and only Push merge
//   pushes it. When the branch or the target moves on it no longer fits, and it's never pushed.
// - A pushed merge keeps its commit in the mark, goes on the CI chain of the head, and polls at
//   once.
// - A record of a PR that Bifrost could not read in full can lack the mark of a pair that a
//   round tried, or the CI mark of its head. Each such PR counts its pair of the next poll as
//   tried and spends the CI budget of its head, so the damage never starts a second automatic try
//   (settleMarksInDoubt).
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

extension ReviewRounds {
    private static let conflictLogger = Logger(bifrost: "reviews")

    // MARK: - The poll

    // Queue a conflict round for each PR of the user of the poll that ConflictRule accepts. busy
    // is true while a job of the PR or anything beside its rounds runs, or a person uses its
    // request session: a round started then could only wait or fail as busy.
    func queueConflicts(_ poll: PollAnswer) {
        settleMarksInDoubt(poll)
        let state = store.state
        let config = config
        guard state.allowsConflictFix(config.resolveConflicts) else { return }
        let keys = poll.mine.filter { pr in
            !waitsAfterQuietEnd(pr)
                && ConflictRule.startsRound(
                pr, state.prs[pr.key] ?? PRState(), state: state, config: config,
                busy: conflictBusy(pr.key))
        }.map(\.key)
        guard !keys.isEmpty else { return }
        let time = now()
        var added: [PRKey] = []
        store.change { state in
            for pr in keys where !state.queue.contains(where: { $0.pr == pr }) {
                state.queue.append(QueueEntry(pr: pr, kind: .conflict, at: time))
                added.append(pr)
            }
        }
        changed()
        for pr in added { queue.add(QueuedJob(pr: pr, kind: .conflict, since: time)) }
    }

    // True while a round ended with no text on this head and base less than WorkRule.readRetry
    // ago (for example, the poll said conflicting and the fresh read did not). A poll that sees
    // the same pair waits, so a flap of GitHub costs no clone check and no read at each poll. A
    // new head or base, and a click, never wait. The wait is in memory only.
    private func waitsAfterQuietEnd(_ pr: PullRequest) -> Bool {
        guard let quiet = quietPairs[pr.key], quiet.pair == ConflictRule.pair(pr) else {
            return false
        }
        return timeline.now() - quiet.at < WorkRule.readRetry
    }

    // The CI rounds use the same rule (queueCIWork).
    func conflictBusy(_ pr: PRKey) -> Bool {
        queue.runningJob(of: pr) != nil || sideWork.isBusy(pr) || sessions.requestInUse(pr)
    }

    // The records that the read of the file could not read in full count their pair as tried and
    // their CI budget as spent (ReviewsState.settleMarksInDoubt).
    private func settleMarksInDoubt(_ poll: PollAnswer) {
        let state = store.state
        guard state.marksInDoubt || state.prs.values.contains(where: \.markInDoubt) else { return }
        let time = now()
        var (tried, spent): ([PRKey], [PRKey]) = ([], [])
        store.change { (tried, spent) = $0.settleMarksInDoubt(poll, at: time) }
        for pr in tried {
            Self.conflictLogger.notice(
                """
                The record of \(pr.text, privacy: .private) did not read in full, so Bifrost \
                counts its head and base as tried.
                """)
        }
        for pr in spent {
            Self.conflictLogger.notice(
                """
                The record of \(pr.text, privacy: .private) did not read in full, so Bifrost \
                counts the CI budget of its head as spent.
                """)
        }
        changed()
    }

    // MARK: - The click

    // Resolve conflicts: queue one conflict round of a PR of the user of the last poll whose row is
    // resolvable (MyPRRules.isResolvable: conflicts, not a fork, no round, no entry of its side
    // and no outbox), while nothing else of the PR runs. The click goes in the state
    // (PRState.resolveNow), so a restart keeps it, and the round spends it at its end. The
    // setting does not gate it, and it also acts on a pair that was tried.
    package func resolveNow(_ pr: PRKey) async {
        guard !removing, let polled = answer()?.mine.first(where: { $0.key == pr }) else {
            return
        }
        let state = store.state
        guard MyPRRules.isResolvable(polled, state.prs[pr] ?? PRState(), queue: state.queue),
            queue.runningJob(of: pr) == nil, !sideWork.isBusy(pr)
        else { return }
        // A click on a clone that needs trust gives one start, which claude judges.
        setup.allowOneStart(pr.repo)
        await queueClick(pr)
    }

    // Push merge: the merge that was on the screen goes to the branch, with no new session
    // (ConflictRound.pushKept). It needs all that Resolve conflicts needs, and the PR must still
    // have that merge.
    package func pushMerge(_ pr: PRKey, _ merge: CommitID, click: UserClick) async {
        guard waits(merge, on: pr) else { return }
        await queueClick(pr)
    }

    // Discard: the merge and its ref go, and the branch has its conflicts as before. No round
    // makes it again by itself until the branch has a new commit.
    package func discardMerge(_ pr: PRKey, _ merge: CommitID) async {
        guard waits(merge, on: pr) else { return }
        let time = now()
        await store.update { $0.prs[pr]?.discardMerge(merge, at: time) }
        changed()
        await dropRefs([merge], of: pr)
    }

    // True while that merge waits on the PR of the last poll, and nothing else of the PR runs.
    private func waits(_ merge: CommitID, on pr: PRKey) -> Bool {
        guard !removing, let polled = answer()?.mine.first(where: { $0.key == pr }) else {
            return false
        }
        let state = store.state
        let waiting = MyPRRules.waitingMerge(polled, state.prs[pr] ?? PRState(), queue: state.queue)
        return waiting?.commit == merge && queue.runningJob(of: pr) == nil
            && !sideWork.isBusy(pr)
    }

    // The refs of the merges that the mark doesn't keep any more.
    private func dropRefs(_ merges: [CommitID], of pr: PRKey) async {
        let held = store.state.prs[pr]?.heldCommits ?? []
        let gone = Set(merges).subtracting(held)
        if !gone.isEmpty { await HeldChanges(git: repos.git).drop(gone, of: pr) }
    }

    private func queueClick(_ pr: PRKey) async {
        let time = now()
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.resolveNow = true
            state.prs[pr] = prState
            if !state.queue.contains(where: { $0.pr == pr && $0.kind == .conflict }) {
                state.queue.append(QueueEntry(pr: pr, kind: .conflict, at: time))
            }
        }
        changed()
        queue.add(QueuedJob(pr: pr, kind: .conflict, since: time, rank: .asked))
    }

    // MARK: - The jobs

    // The round of a conflict job. saved: the round of the state, of a job that goes on after a
    // restart: a running round waits for its session, and a posting round looks for its merge on
    // the branch.
    // yields: the times that the job let an own request go first.
    func runConflict(_ job: QueuedJob, saved: ActiveRound?, yields: Int = 0) async {
        let pr = job.pr
        let round = makeConflictRound(job)
        let polled = answer()?.mine.first { $0.key == pr }.flatMap(ConflictRule.pair)
        if let saved {
            await settleConflict(job, round, polled: polled) {
                () async throws(ConflictRound.Stop) in
                saved.phase == .posting
                    ? try await round.resumePosting(saved) : try await round.resume(saved)
            }
            return
        }
        let time = now()
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind == .conflict }
            var prState = state.prs[pr] ?? PRState()
            prState.round = ActiveRound(
                phase: .preparing, startedAt: time, at: job.since, kind: .conflict)
            state.prs[pr] = prState
        }
        changed()
        await settleConflict(job, round, polled: polled, yields: yields) {
            () async throws(ConflictRound.Stop) in
            if let end = try await round.pushKept() { return end }
            return try await round.start()
        }
    }

    // One conflict round of the job on the services of the rounds. The pair of the poll names
    // the attempt until the round reads the head.
    private func makeConflictRound(_ job: QueuedJob) -> ConflictRound {
        let pr = job.pr
        let polled = answer()?.mine.first { $0.key == pr }
        return ConflictRound(
            pr: pr,
            parts: ConflictRound.Parts(
                store: store, github: github, repos: repos, setup: setup, sessions: sessions,
                writes: writes, own: own, turns: turns, skills: skills, userHome: userHome,
                now: now),
            pair: polled.flatMap(ConflictRule.pair), title: polled?.title ?? "",
            clicked: store.state.prs[pr]?.resolveNow == true, model: config.requestModel,
            coAuthor: config.coAuthor,
            allowed: { [weak self] in
                guard let self else { return false }
                return self.store.state.allowsConflictFix(self.config.resolveConflicts)
            },
            pushes: { [weak self] in
                guard let self else { return false }
                return self.store.state.allowsMergePush(self.config.pushMerges)
            },
            hooks: roundHooks(pr))
    }

    // Run the steps of the conflict round, then end it by how they stopped: a pushed merge polls at
    // once; a resolved one waits in the mark; a failure goes to the mark, and a push that may have
    // reached GitHub polls at once; an own request of the user goes first, then the round starts
    // again.
    private func settleConflict(
        _ job: QueuedJob, _ round: ConflictRound, polled: ConflictPair?, yields: Int = 0,
        _ steps: () async throws(ConflictRound.Stop) -> ConflictRound.End
    ) async {
        let pr = job.pr
        let before = store.state.prs[pr]?.conflict?.kept?.commit
        do throws(ConflictRound.Stop) {
            let end = try await steps()
            quietPairs[pr] = nil
            log.worked(.round(.conflict, pr))
            switch end {
            case .pushed(let merge):
                await endConflict(pr, .pushed(merge), pair: round.pair)
                ended()
            case .resolved(let merge, let why):
                await endConflict(pr, .resolved(merge, why: why), pair: round.pair)
            }
        } catch {
            // A cancel stops the round, whatever the step that saw it gave.
            let stop: ConflictRound.Stop = Task.isCancelled ? .halted : error
            switch stop {
            case .failed(let failure):
                await failConflict(pr, failure, pair: round.pair, kept: round.kept)
                if case .push = failure { ended() }
            case .quiet:
                // The pair of the poll waits, so the next polls do not start the same round.
                // A closed setting keeps no wait, so turning it on works at the next poll.
                if let polled, store.state.allowsConflictFix(config.resolveConflicts) {
                    quietPairs[pr] = (polled, timeline.now())
                }
                await endConflict(pr, .quiet, pair: round.pair)
            case .busy: await endConflict(pr, .quiet, pair: round.pair)
            case .forYou(let waiting): await endConflict(pr, .forYou(waiting), pair: round.pair)
            case .waitForTrust(let refused): await waitForTrust(job, refused: refused)
            case .ownRequestFirst:
                await yieldToOwnRequest(
                    job, yields: yields, chosen: [],
                    busy: { await failConflict(pr, .session(.sessionBusy), pair: round.pair) },
                    restart: { await runConflict($0, saved: nil, yields: $1) })
            case .halted: await Task { await self.halted(job, chosen: []) }.value
            }
        }
        // A merge that the mark let go can lose its ref.
        await dropRefs([before, round.kept?.commit].compactMap(\.self), of: pr)
    }

    // MARK: - The ends

    // The state after the round, in one save (PRState.endConflictRound).
    private func endConflict(
        _ pr: PRKey, _ end: ConflictRoundEnd, pair: ConflictPair?
    ) async {
        let time = now()
        await store.update { $0.prs[pr]?.endConflictRound(end, pair: pair, at: time) }
        changed()
    }

    // A failed conflict round: the mark of the pair gets the text (ConflictFailure.message), so the
    // row shows it and no automatic round tries the pair again. The detail of git or of the push
    // goes to the Event log. kept: the finished merge that waits for Push merge.
    func failConflict(
        _ pr: PRKey, _ failure: ConflictFailure, pair: ConflictPair?, kept: KeptMerge? = nil
    ) async {
        let prState = store.state.prs[pr]
        // With no mark to show the text, the Event log keeps a trace of each end.
        let attempt = pair ?? ConflictRule.working(prState?.conflict)
        let isKept = kept != nil || prState?.keptMerge(on: attempt?.head) != nil
        logFailure(failure.record(for: pr, kept: isKept, shown: attempt != nil))
        if !failure.message.isEmpty { quietPairs[pr] = nil }
        await endConflict(pr, .failed(failure, kept: kept), pair: pair)
    }

    // The pair of the attempt of the PR for a stop: the working mark of the state, else the pair
    // of the last poll.
    func conflictPair(_ pr: PRKey) -> ConflictPair? {
        ConflictRule.working(store.state.prs[pr]?.conflict)
            ?? answer()?.mine.first { $0.key == pr }.flatMap(ConflictRule.pair)
    }
}
