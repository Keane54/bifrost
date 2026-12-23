// The CI part of the PR rounds (docs/behaviour/reviews.md, "My PRs"): the poll, the CI question
// and its answer, and the run and the end of each CI job, as an extension of ReviewRounds, which
// owns the queue, the gates (the halts, the one start of an untrusted clone, Remove all clones)
// and the other parts. CIRound holds the steps of one round.
// - A good poll queues a CI round for each PR of the user that CIRule.startsRound accepts: the
//   setting "Fix failing CI automatically" and its consent, a failed Actions job on the head, and
//   one round for each failure (the head and the failed job IDs that the CI mark keeps).
// - A CI round keeps each failure in the CI question of its head, never in lastError, so the row
//   shows Needs you and no automatic round starts on that head before the user answers.
// - An end where Claude did not try the failure (no text, a busy session, the work of a person,
//   an own request, the trust step, Remove all clones) puts back the job key that the round
//   replaced, so the same failure can start a round later. An end with no text waits
//   WorkRule.readRetry on the same head and jobs (in memory, as for the conflict rounds).
// - A pushed fix joins the chain of the head, and a pushed fix and a re-run poll at once. An
//   answered question goes at the end of the round that used it.
// - An answer of the user queues one round into the same session and clears the job key of its
//   head, so a round that does not try the failure leaves the answer for the next poll; "I'll
//   handle it" marks the head as the head of the user, so no CI round starts on it. A poll that
//   shows the head passed takes an unanswered question away.
// - A finished fix that git couldn't read at a start stays in the CI question (CIQuestion.fix), and
//   the next few polls give it another go as the posting round it was, until it's on a card.
// - When a commit of Bifrost's was taken off the branch again, no round starts by itself on the
//   commit below it (CIRule.takenOff). It gets a question, and an answer starts one.
// - A fix that CIFixRule holds waits as a held change (CIHold), and so does one that may not be
//   needed any more (CIRule.need), out of date from the start once its head passed or moved. A poll
//   sends a current one out of date in the same way, and Ask for changes turns it into an answered
//   CI question, as an answer to the CI card does.
import BifrostFoundation
import BifrostSessions
import Foundation

extension ReviewRounds {
    // How many polls try a finished fix that git can't read again before the PR gets on without it.
    static let maxUnreadTries = 3

    // MARK: - The poll

    // Queue a CI round for each PR of the user of the poll that CIRule accepts, unless the same
    // head and jobs wait after an end with no text. busy is as for the conflict rounds
    // (conflictBusy). A conflict entry that queueConflicts added first stops the rule.
    func queueCIWork(_ poll: PollAnswer) {
        let state = store.state
        let config = config
        guard state.allowsCIFix(config.fixCI) else { return }
        retryUnreadFixes(poll)
        let keys = poll.mine.filter { pr in
            !waitsAfterQuietCI(pr)
                && CIRule.startsRound(
                    pr, state.prs[pr.key] ?? PRState(), state: state, config: config,
                    busy: conflictBusy(pr.key))
        }.map(\.key)
        guard !keys.isEmpty else { return }
        let time = now()
        var added: [PRKey] = []
        store.change { state in
            for pr in keys where !state.queue.contains(where: { $0.pr == pr }) {
                state.queue.append(QueueEntry(pr: pr, kind: .ci, at: time))
                added.append(pr)
            }
        }
        changed()
        for pr in added { queue.add(QueuedJob(pr: pr, kind: .ci, since: time)) }
    }

    // Give each finished fix that git couldn't read another go, as the posting round it was
    // (CIRound.resumePosting), so it looks on the branch and holds the fix like any start. The
    // question stays until then. Nothing else may be going on with the PR. After maxUnreadTries it
    // stops, so a damaged commit never holds up the PR's other rounds.
    private func retryUnreadFixes(_ poll: PollAnswer) {
        let free = poll.mine.map(\.key).filter { !conflictBusy($0) }
        let time = now()
        var again: [PRKey] = []
        store.change { state in
            for pr in free where !state.queue.contains(where: { $0.pr == pr }) {
                guard let prState = state.prs[pr], let question = prState.ci?.question,
                    let fix = question.fix, question.answer == nil, prState.round == nil,
                    prState.outbox == nil, prState.waiting == nil,
                    unreadTries(pr, fix) < Self.maxUnreadTries
                else { continue }
                state.prs[pr]?.round = ActiveRound(
                    phase: .posting, startedAt: time, at: time, headSHA: question.head,
                    baseSHA: question.head, kind: .ci, fixSHA: fix)
                again.append(pr)
            }
        }
        guard !again.isEmpty else { return }
        changed()
        for pr in again { queue.add(QueuedJob(pr: pr, kind: .ci, since: time)) }
    }

    private func unreadTries(_ pr: PRKey, _ fix: CommitID) -> Int {
        guard let tried = unreadFixes[pr], tried.fix == fix else { return 0 }
        return tried.count
    }

    // A held CI fix goes out of date once a poll shows the head moved off it or passed
    // (CIHold.isStale), so its card only offers I'll handle it and it stops blocking a new round.
    // When the head it moved to is the fix itself, it got there after all, so it's recorded. One
    // that may be on GitHub (its commit is in the chain) is looked for on the branch first
    // (lookForCIFix). One that an Apply covers, as it runs or in an applying outbox, stays, so that
    // Apply can go on. A pass ends the CI question and Retrying CI too.
    func markStaleCIFixes(_ poll: PollAnswer) {
        endPassedCI(poll)
        let state = store.state
        var (landed, moved, stale): ([PRKey: CommitID], [PRKey], [PRKey]) = ([:], [], [])
        for pr in poll.mine {
            guard let prState = state.prs[pr.key], let held = CIHold.waiting(in: prState),
                ProposalRules.takesAnswer(
                    CIHold.item, in: prState, applying: taken(pr.key))
            else { continue }
            let change = held.change
            if pr.headSHA == change.commit.hex {
                landed[pr.key] = change.commit
            } else if held.question.outOfDate || !CIHold.isStale(pr, change) {
                continue
            } else if pr.headSHA != change.base.hex,
                prState.ci?.chain.contains(change.commit) == true
            {
                moved.append(pr.key)
            } else {
                stale.append(pr.key)
            }
        }
        for pr in moved { lookForCIFix(pr) }
        guard !stale.isEmpty || !landed.isEmpty else { return }
        store.change { state in
            for (pr, commit) in landed {
                guard var prState = state.prs[pr] else { continue }
                CIHold.land(commit, in: &prState)
                state.prs[pr] = prState
            }
            for pr in stale {
                state.prs[pr]?.questions[CIHold.item]?.outOfDate = true
                state.prs[pr]?.dropStaleScopeReason()
            }
        }
        changed()
    }

    // A head that passed has nothing left to ask about and no re-run to wait for, so its unanswered
    // question and its Retrying CI go, and a later failure there starts afresh. The chain and its
    // counts stay. An answer you've given goes too once no round waits to read it, and a CI round
    // that runs ends by itself. A question that keeps a finished fix stays until the fix has been
    // read (retryUnreadFixes).
    private func endPassedCI(_ poll: PollAnswer) {
        let state = store.state
        let passed = poll.mine.filter { pr in
            guard pr.checks.verdict == .passed, let prState = state.prs[pr.key],
                prState.round?.kind != .ci, let ci = prState.ci
            else { return false }
            return ci.retrying?.hex == pr.headSHA
                || (ci.question?.head.hex == pr.headSHA && Self.isIdle(ci, pr.key, state))
        }.map(\.key)
        guard !passed.isEmpty else { return }
        store.change { state in
            for pr in passed {
                state.prs[pr]?.ci?.retrying = nil
                if let ci = state.prs[pr]?.ci, Self.isIdle(ci, pr, state) {
                    state.prs[pr]?.ci?.question = nil
                }
            }
        }
        changed()
    }

    // True when the CI question has no answer and keeps no fix, or no queued round is there to read
    // the answer it has.
    private static func isIdle(_ ci: CIMark, _ pr: PRKey, _ state: ReviewsState) -> Bool {
        if ci.question?.answer == nil { return ci.question?.fix == nil }
        return !state.queue.contains(where: { $0.pr == pr && $0.kind == .ci })
    }

    // True while a round ended with no text on this head and these failed jobs less than
    // WorkRule.readRetry ago (for example, the poll showed the failure and the fresh read showed
    // the checks still running). A new head or new jobs never wait. The wait is in memory only.
    private func waitsAfterQuietCI(_ pr: PullRequest) -> Bool {
        guard let quiet = quietCI[pr.key], quiet.head.hex == pr.headSHA,
            quiet.key == pr.checks.jobKey
        else { return false }
        return timeline.now() - quiet.at < WorkRule.readRetry
    }

    // MARK: - The question

    // The CI question that the row of the PR counts (CIRule.visibleQuestion): a question with no
    // answer on the head of the PR of the last poll, while the setting and its consent allow the
    // CI work. The failed jobs are the names of the failed Actions jobs of that poll, or the names
    // of the question when the poll has none.
    package func ciQuestion(of pr: PRKey) -> OpenCIQuestion? {
        guard let polled = answer()?.mine.first(where: { $0.key == pr }) else { return nil }
        let state = store.state
        guard
            let question = CIRule.visibleQuestion(
                polled, state.prs[pr]?.ci, allowed: state.allowsCIFix(config.fixCI))
        else { return nil }
        let names = polled.checks.failedJobs.map(\.name)
        return OpenCIQuestion(question: question, failedJobs: names.isEmpty ? question.jobs : names)
    }

    // The answer of the user to the CI question of the PR (ciQuestion). A text has from 1 to
    // Question.maxAnswer UTF-16 units after the trim: it becomes the answer of the question, and
    // one CI round goes into the queue (with one start of an untrusted clone). The same save
    // clears the job key of the head: the queued entry stops a second round, the round of the
    // answer saves the key again, and a round that ends with no try leaves no key, so the next
    // poll starts a round that reads the answer. "I'll handle it"
    // marks the head as the head of the user, the question goes, and no round starts. Nothing
    // changes while Remove all clones runs, when the question is hidden or answered, while a round
    // has the fix of the question in hand, or for a text of the wrong length. The result is true
    // when the state saved the answer.
    @discardableResult
    package func answerCI(_ pr: PRKey, _ answer: QuestionAnswer) async -> Bool {
        guard !removing, let open = ciQuestion(of: pr),
            open.question.fix == nil || store.state.prs[pr]?.round == nil
        else { return false }
        let head = open.question.head
        switch answer {
        case .text(let raw):
            let text = raw.trimmed()
            guard !text.isEmpty, text.utf16.count <= Question.maxAnswer else { return false }
            let time = now()
            let saved = await store.update { state in
                guard var ci = state.prs[pr]?.ci, var question = ci.question,
                    question.head == head, question.answer == nil
                else { return }
                question.answer = text
                ci.question = question
                if ci.userHandles == head { ci.userHandles = nil }
                if ci.handledHead == head {
                    ci.handledHead = nil
                    ci.handled = []
                }
                state.prs[pr]?.ci = ci
                if !state.queue.contains(where: { $0.pr == pr && $0.kind == .ci }) {
                    state.queue.append(QueueEntry(pr: pr, kind: .ci, at: time))
                }
            }
            changed()
            guard store.state.prs[pr]?.ci?.question?.answer == text else { return false }
            // An answer on a clone that needs trust gives one start, which claude judges.
            setup.allowOneStart(pr.repo)
            queue.add(QueuedJob(pr: pr, kind: .ci, since: time, rank: .asked))
            return saved
        case .handleMyself:
            let saved = await store.update { state in
                guard var ci = state.prs[pr]?.ci, ci.question?.head == head else { return }
                ci.userHandles = head
                ci.question = nil
                state.prs[pr]?.ci = ci
            }
            changed()
            return saved && store.state.prs[pr]?.ci?.userHandles == head
        }
    }

    // Try again on the CI card, after a failure that no hint for the agent changes
    // (CIQuestion.step): the question goes, or the one that the failed round took comes back with
    // its answer, and one CI round goes into the queue, which looks at the checks of now first. The
    // same save clears the job key of the head, as an answer does.
    // The result is true when the state took the click.
    @discardableResult
    package func retryCI(_ pr: PRKey) async -> Bool {
        guard !removing, let question = ciQuestion(of: pr)?.question, question.step != nil,
            question.fix == nil
        else { return false }
        let time = now()
        var took = false
        await store.update { state in
            guard var ci = state.prs[pr]?.ci, ci.question == question else { return }
            ci.question = question.triedAgain
            if ci.handledHead == question.head {
                ci.handledHead = nil
                ci.handled = []
            }
            state.prs[pr]?.ci = ci
            if !state.queue.contains(where: { $0.pr == pr && $0.kind == .ci }) {
                state.queue.append(QueueEntry(pr: pr, kind: .ci, at: time))
            }
            took = true
        }
        guard took else { return false }
        changed()
        // The click gives one start on a clone that needs trust, which claude judges.
        setup.allowOneStart(pr.repo)
        queue.add(QueuedJob(pr: pr, kind: .ci, since: time, rank: .asked))
        return true
    }

    // Ask for changes on the held CI fix of the PR: it goes back to the session as the answer to
    // a CI question about the head it was made for, which a CI round takes with one more fix, as
    // an answer to the CI card does (answerCI). The same save drops the held fix and clears the
    // job key of that head, and the ref of its commit goes after it. The round makes the fix
    // again, and CIFixRule checks the new one like any other. A fresh read of the head comes first:
    // when it passed or the PR moved on, there's nothing to redo, so the fix stays and goes out of
    // date. A round only starts on a head that failed, so while CI runs, or when Bifrost can't read
    // it, the fix stays too, its line says so, and the notes have to be sent again. Otherwise
    // nothing changes while Remove all
    // clones runs, while an Apply holds the card, for a fix that's gone out of date (its head
    // moved or its checks passed, so a round would have nothing to fix, and its card only offers
    // I'll handle it), for Redo it (no notes), while the PR has a CI question about another head,
    // answered or not, which this one would replace, or for notes of the wrong length. The result
    // is true when the state took the answer.
    func reworkCI(_ pr: PRKey, notes: String?) async -> Bool {
        guard !removing, let notes, let prState = store.state.prs[pr],
            let held = CIHold.waiting(in: prState), !held.question.outOfDate,
            ProposalRules.takesAnswer(
                CIHold.item, in: prState, applying: taken(pr))
        else { return false }
        let answer = notes.trimmed()
        guard !answer.isEmpty, answer.utf16.count <= Question.maxAnswer else { return false }
        let base = held.change.base
        if let other = prState.ci?.question, other.head != base { return false }
        let read = try? await HeadQueries.read(pr, client: github)
        // The read took a moment, and an Apply or Remove all clones may have started in it.
        guard !removing else { return false }
        let applying = taken(pr)
        if let read, read.head != base || read.checks.verdict == .passed {
            await store.update { state in
                guard let prState = state.prs[pr],
                    prState.questions[CIHold.item] == held.question,
                    ProposalRules.takesAnswer(CIHold.item, in: prState, applying: applying)
                else { return }
                state.prs[pr]?.questions[CIHold.item]?.outOfDate = true
                state.prs[pr]?.dropStaleScopeReason()
            }
            changed()
            return false
        }
        guard case .failing(let failed)? = read?.checks.verdict, !failed.isEmpty else {
            let why = read?.checks.verdict == .running ? CIHoldReason.running : .cantTell
            await store.update { state in
                guard let prState = state.prs[pr],
                    prState.questions[CIHold.item] == held.question,
                    ProposalRules.takesAnswer(CIHold.item, in: prState, applying: applying)
                else { return }
                state.prs[pr]?.questions[CIHold.item]?.line = ProposalTexts.ciHeld(
                    held.question.line, now: why)
            }
            changed()
            return false
        }
        let time = now()
        let asked = CIHold.sentBack(held.question, change: held.change, answer: answer, at: time)
        var took = false
        await store.update { state in
            guard var prState = state.prs[pr], prState.questions[CIHold.item] == held.question,
                ProposalRules.takesAnswer(CIHold.item, in: prState, applying: applying)
            else { return }
            prState.questions[CIHold.item] = nil
            var ci = prState.ci ?? CIMark(chain: [base])
            ci.question = asked
            if ci.handledHead == base {
                ci.handledHead = nil
                ci.handled = []
            }
            prState.ci = ci
            prState.dropStaleScopeReason()
            state.prs[pr] = prState
            if !state.queue.contains(where: { $0.pr == pr && $0.kind == .ci }) {
                state.queue.append(QueueEntry(pr: pr, kind: .ci, at: time))
            }
            took = true
        }
        guard took else { return false }
        changed()
        // The ref goes before the round can start, so the two never meet in the clone.
        let commit = held.change.commit
        if store.state.prs[pr]?.heldCommits.contains(commit) != true,
            await repos.hasClone(pr.repo)
        {
            await HeldChanges(git: repos.git).drop([commit], of: pr)
        }
        // The answer gives one start on a clone that needs trust, which claude judges.
        setup.allowOneStart(pr.repo)
        queue.add(QueuedJob(pr: pr, kind: .ci, since: time, rank: .asked))
        return true
    }

    // MARK: - The jobs

    // The round of a CI job. saved: the round of the state, of a job that goes on after a
    // restart: a running round waits for its session, and a posting round looks for its fix on the
    // branch.
    // yields: the times that the job let an own request go first.
    func runCI(_ job: QueuedJob, saved: ActiveRound?, yields: Int = 0) async {
        let pr = job.pr
        let polled = answer()?.mine.first { $0.key == pr }
        let round = makeCIRound(job, polled: polled)
        // The failure of the poll waits after an end with no text.
        let failure = polled.flatMap { pull in
            CommitID(pull.headSHA).map { (head: $0, key: pull.checks.jobKey) }
        }
        if let saved {
            await settleCI(job, round, failure: failure) { () async throws(CIRound.Stop) in
                saved.phase == .posting
                    ? try await round.resumePosting(saved) : try await round.resume(saved)
            }
            return
        }
        let time = now()
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind == .ci }
            var prState = state.prs[pr] ?? PRState()
            prState.round = ActiveRound(
                phase: .preparing, startedAt: time, at: job.since, kind: .ci)
            state.prs[pr] = prState
        }
        changed()
        await settleCI(job, round, failure: failure, yields: yields) {
            () async throws(CIRound.Stop) in
            try await round.start()
        }
    }

    // One CI round of the job on the services of the rounds. The head and the failed jobs of the
    // poll name the failure until the round reads the head.
    private func makeCIRound(_ job: QueuedJob, polled: PullRequest?) -> CIRound {
        let pr = job.pr
        return CIRound(
            pr: pr,
            parts: CIRound.Parts(
                store: store, github: github, repos: repos, setup: setup, sessions: sessions,
                own: own, writes: writes, skills: skills, userHome: userHome, now: now),
            head: polled.flatMap { CommitID($0.headSHA) },
            jobNames: polled?.checks.failedJobs.map(\.name) ?? [], title: polled?.title ?? "",
            model: config.requestModel,
            signed: { [weak self] in self?.config.signedCommits ?? false },
            consent: { [weak self] in
                guard let self else { return nil }
                return self.store.state.ciConsent(self.config.fixCI)
            },
            hooks: roundHooks(pr))
    }

    // Run the steps of the CI round, then end it by how they stopped: a pushed fix and a re-run
    // poll at once, and so does a fix kept because its head passed or moved, with no
    // notification; a question of Claude, a held fix and the limits question notify once; a
    // failure gives the CI question its text, and a push or a re-run that GitHub can hold polls at
    // once; an end where Claude did not try the failure puts the old key back; an own request of
    // the user goes first, then the round starts again.
    private func settleCI(
        _ job: QueuedJob, _ round: CIRound, failure: (head: CommitID, key: [JobID])?,
        yields: Int = 0, _ steps: () async throws(CIRound.Stop) -> CIRound.Ended
    ) async {
        let pr = job.pr
        do throws(CIRound.Stop) {
            let end = try await steps()
            quietCI[pr] = nil
            await endedCI(pr, end, round: round)
        } catch {
            // A cancel stops the round, whatever the step that saw it gave.
            let stop: CIRound.Stop = Task.isCancelled ? .halted : error
            switch stop {
            case .failed(let failure):
                quietCI[pr] = nil
                await failCI(pr, failure, round: round)
                switch failure {
                case .push, .rerun: ended()
                case .limits, .session, .commit, .unread: break
                }
            case .quiet:
                // The failure of the poll waits, so the next polls do not start the same round.
                // A closed gate keeps no wait, so turning it on works at the next poll.
                if let failure, store.state.allowsCIFix(config.fixCI) {
                    quietCI[pr] = (failure.head, failure.key, timeline.now())
                }
                await endCI(pr) { prState in
                    prState.ci = Self.keyBack(prState.ci, round.saved)
                    prState.ci?.join(round.begunFix)
                    // The gate closed before the first re-run write, so no re-run runs.
                    if let head = round.unsentRetry, prState.ci?.retrying == head {
                        prState.ci?.retrying = nil
                    }
                }
            case .untried:
                await endCI(pr) { $0.ci = Self.keyBack($0.ci, round.saved) }
            case .forYou(let waiting):
                await endCI(pr) { prState in
                    prState.ci = Self.keyBack(prState.ci, round.saved)
                    prState.keepWaiting(waiting, adoptsKind: true)
                }
            case .ownRequestFirst:
                await putKeyBack(pr, round)
                await yieldToOwnRequest(
                    job, yields: yields, chosen: [],
                    busy: { await failCI(pr, .session(.sessionBusy), round: round) },
                    restart: { await runCI(job, saved: nil, yields: $0) })
            case .waitForTrust(let refused):
                await putKeyBack(pr, round)
                await waitForTrust(job, refused: refused)
            case .halted:
                // The task of the round is cancelled, so the clean-up runs in a task of its own.
                // The clones went, so the round did not try the failure.
                let removed = queue.halt(of: pr) == .clonesRemoved
                await Task {
                    if removed { await self.putKeyBack(pr, round) }
                    await self.halted(job, chosen: [])
                }.value
            }
        }
    }

    // MARK: - The ends

    // A good end of a round: the round goes, and the CI mark of the head gets the result.
    private func endedCI(_ pr: PRKey, _ end: CIRound.Ended, round: CIRound) async {
        let (head, jobs, time) = (round.head, round.jobNames, now())
        switch end {
        case .limits, .takenOff: break
        case .pushed, .retried, .asked, .held, .unused: log.worked(.round(.ci, pr))
        }
        switch end {
        case .pushed(let commit):
            // The fix joins the chain of the head, so it counts in the budget of that head. The
            // round proved the copy clean (the safety net before the turn, and the check of the
            // work of a person before the commit), so an old reason to wait goes.
            await endCI(pr) { prState in
                prState.waiting = nil
                guard let head else { return }
                var ci = CIRule.chainMark(prState.ci, head: head)
                if !ci.chain.contains(commit) { ci.chain.append(commit) }
                if ci.question?.answer != nil { ci.question = nil }
                prState.ci = ci
            }
            ended()
        case .retried:
            await endCI(pr) { prState in
                if prState.ci?.question?.answer != nil { prState.ci?.question = nil }
            }
            ended()
        case .asked(let text):
            await endCI(pr) { prState in
                guard let head else { return }
                var ci = CIRule.chainMark(prState.ci, head: head)
                ci.question = CIQuestion(
                    text: text, head: head, jobs: jobs, at: time, byClaude: true)
                prState.ci = ci
            }
            notify(.needsYou(pr, questions: 1))
        case .held:
            // The round saved the held fix and ended itself in one save.
            await endCI(pr) { _ in }
            notify(.ciFixHeld(pr))
        case .unused(let why):
            // The round saved the fix and ended itself in one save. The last poll is behind
            // GitHub, so a new one goes at once.
            eventLine(why.eventLine(for: pr))
            await endCI(pr) { _ in }
            ended()
        case .limits, .takenOff:
            // The round had no session: the mark of its chain keeps the failure, so it asks one
            // time.
            let (mark, key) = (round.mark, round.key)
            let text =
                if case .takenOff = end { ProposalTexts.ciFixTakenOff } else {
                    CIStop.limits.question
                }
            await endCI(pr) { prState in
                guard let head, var ci = mark else { return }
                ci.handledHead = head
                ci.handled = key
                ci.question = CIQuestion(
                    text: text, head: head, jobs: jobs, at: time, byClaude: false)
                prState.ci = ci
            }
            notify(.needsYou(pr, questions: 1))
        }
    }

    // A failed CI round: the round goes, and the CI question of the head gets the text
    // (CIStop.question), so the row shows Needs you and no automatic round starts on the head. An
    // empty text (a moved or a rewritten branch) gives no question. The line of git or of GitHub
    // goes to the Event log. A fix of an unsigned push whose outcome Bifrost can't tell joins the
    // chain, so a failure on it keeps the budget. So does one whose push a quit may have cut off,
    // and a finished fix that git couldn't read, which the question keeps. When a poll tried that
    // one again, keepUnread takes it from there.
    func failCI(_ pr: PRKey, _ failure: CIStop, round: CIRound) async {
        let (asked, unread) = (store.state.prs[pr]?.ci?.question, round.unreadFix)
        if let unread, asked?.fix == unread {
            await keepUnread(pr, unread, asked)
            return
        }
        logFailure(failure.record(for: pr))
        let (message, time, head, jobs, fix) = (
            failure.question, now(), round.head, round.jobNames,
            round.unknownFix ?? round.begunFix ?? unread
        )
        await endCI(pr) { prState in
            guard let head else { return }
            var ci = CIRule.chainMark(prState.ci, head: head)
            ci.join(fix)
            if !message.isEmpty {
                ci.question = CIQuestion(
                    text: message, head: head, jobs: jobs, at: time, byClaude: false, fix: unread,
                    step: unread == nil ? failure.step : nil,
                    answered: ci.question?.taken(on: head))
            } else if ci.question?.answer != nil {
                ci.question = nil
            }
            prState.ci = ci
        }
    }

    // git still couldn't read the finished fix at a poll. The question stays as it is, with no line
    // in the Event log, until the last try, when both say that Bifrost has stopped. A restart gives
    // it a few more tries, and says nothing twice.
    private func keepUnread(_ pr: PRKey, _ fix: CommitID, _ asked: CIQuestion?) async {
        let count = unreadTries(pr, fix) + 1
        unreadFixes[pr] = (fix, count)
        var asked = asked
        if count >= Self.maxUnreadTries, asked?.text != ProposalTexts.ciFixUnreadable {
            asked?.text = ProposalTexts.ciFixUnreadable
            eventLine(
                "Reviews: git still can't read the finished CI fix for \(pr.text), so Bifrost has "
                    + "stopped trying.")
        }
        let question = asked
        await endCI(pr) { $0.ci?.question = question }
    }

    // The end of a CI round in one save: the round goes, and the question that kept its fix, then
    // change.
    private func endCI(_ pr: PRKey, _ change: (inout PRState) -> Void) async {
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            if let round = prState.round, round.kind == .ci {
                if let fix = round.fixSHA, prState.ci?.question?.fix == fix {
                    prState.ci?.question = nil
                }
                prState.round = nil
            }
            change(&prState)
            state.prs[pr] = prState
        }
        changed()
    }

    // The job key that the round saved goes back to the key that it replaced, before the round
    // yields or waits.
    private func putKeyBack(_ pr: PRKey, _ round: CIRound) async {
        guard round.saved != nil else { return }
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            prState.ci = Self.keyBack(prState.ci, round.saved)
            state.prs[pr] = prState
        }
        changed()
    }

    // MARK: - The marks

    // The mark with the key that the round replaced, when its key is still the one that the
    // round saved. Else the mark as it is.
    nonisolated static func keyBack(_ mark: CIMark?, _ saved: CIRound.SavedKey?) -> CIMark? {
        guard var mark, let saved, mark.handledHead == saved.head, mark.handled == saved.key
        else { return mark }
        (mark.handledHead, mark.handled) = saved.before
        return mark
    }

    // The mark of a round that never got its turn: the job key of its head clears, so the round
    // of the queue saves it again.
    nonisolated static func untriedKey(_ mark: CIMark?, head: CommitID?) -> CIMark? {
        guard var mark, let head, mark.handledHead == head else { return mark }
        mark.handledHead = nil
        mark.handled = []
        return mark
    }

    // The mark of a CI round that was posting its re-run when Bifrost quit: GitHub can have the
    // re-run, so it never goes again. The question of its head sends the user to GitHub, and the
    // row does not show Retrying CI for it. With no head, the mark stays as it is.
    nonisolated static func postingRerunCI(
        _ mark: CIMark?, head: CommitID?, at time: Date
    ) -> CIMark? {
        guard let head else { return mark }
        var ci = CIRule.chainMark(mark, head: head)
        if ci.retrying == head { ci.retrying = nil }
        ci.question = CIQuestion(
            text: CIStop.unknownRerun.question, head: head, jobs: [], at: time, byClaude: false)
        return ci
    }

    // The mark of a CI round that the user stopped: the question of its head gets the text of the
    // stop. With no head, the mark stays as it is.
    nonisolated static func stoppedCI(_ mark: CIMark?, head: CommitID?, at time: Date) -> CIMark? {
        guard let head else { return mark }
        var ci = CIRule.chainMark(mark, head: head)
        ci.question = CIQuestion(
            text: CIStop.session(.stopped).question, head: head, jobs: [], at: time,
            byClaude: false, answered: ci.question?.taken(on: head))
        return ci
    }
}
