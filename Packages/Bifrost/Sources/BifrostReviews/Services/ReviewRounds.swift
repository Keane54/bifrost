// The PR rounds (docs/behaviour/reviews.md, "Review rounds" and "Request rounds"): the owner of
// the queue and of the rounds of both kinds.
// - A review round: Claude reviews the PR of another person in a read-only session and leaves a
//   pending review that only the user sees; ReviewRound holds its steps. A failed round posts
//   nothing more and never tries again by itself: its row shows "Review failed" with the reason
//   and Try again, and no notification goes out. A round that left a draft (or an Approve with
//   nothing to post) notifies once and polls at once, so the row shows its result.
// - A request round: Claude fixes and answers the review comments on a PR of the user in a
//   sandboxed session, and Bifrost commits, pushes and posts its result; the extension in
//   RequestRounds.swift holds the clicks, the jobs and the ends of this kind, RequestRound the
//   steps of one round and RoundWrites its writes.
// - A conflict round: Bifrost merges the base branch into a PR of the user that has conflicts,
//   Claude resolves them in the request session of the PR, and Bifrost checks, commits and pushes
//   the merge. The extension in ConflictRounds.swift holds the poll, Resolve now, the jobs and the
//   ends of this kind, and ConflictRound the steps of one round. Each failure goes to the conflict
//   mark of the PR, never to lastError.
// - A CI round: GitHub Actions failed on a PR of the user, Claude reads the failed logs in the
//   request session of the PR, and Bifrost commits and pushes its fix, re-runs the failed jobs,
//   or asks the user. The extension in CIRounds.swift holds the poll, the CI question and its
//   answer, the jobs and the ends of this kind, and CIRound the steps of one round. Each failure
//   goes to the CI question of the PR, never to lastError.
//
// The state of state.json and the queue go together: a click (or a poll) adds the entry to the
// queue of the file, the start of the round moves it to the round of the PR, and the end clears
// the round. At the next start, a preparing round goes back to the queue and a running round
// waits for its session. A posting review round fails; a posting request round sends the rest
// of its writes; a posting conflict round pushes its merge again; a posting CI round pushes its
// fix again, and a posting re-run goes with nothing sent again.
//
// A round that runs stops at its next step when the request of the PR went (a review) or the PR
// merged or closed (a request), when the clones go, or when the user stops its session. A round
// that posts is never cancelled: its writes end first. A request round that sends the writes of
// an earlier round first (finishingWrites) is not cancelled either: it stops right after those
// writes. Watch GitHub off and the quit cancel each round, and the state keeps them for the next
// start. While Remove all clones runs, no round starts, and the clicks, the polls and the ends of
// trust steps change nothing.
//
// An own request of the user (OwnRequests, docs/behaviour/reviews.md, "Your own requests") runs
// in a task of ReviewRounds while no round of the PR runs, and no round of the PR starts while it
// runs. Like a posting round, a drop and Remove all clones wait for its writes. An Apply of the
// user's proposals (ProposalApply, applies) works the same way, so its prune of held refs never
// meets a round's snapshot of them.
//
// The tasks of the rounds have owners: the queue owns the task of each round, ReviewRounds the
// task of each drop, of each own request, of each Apply, of each PR's ticket texts (ticketPreps)
// and of Remove all clones, and PRSessions its claude commands. stop() cancels the rounds, the own
// requests, the Applies and the ticket texts, and waitForEnd() waits for each of those tasks, so
// no git, gh or claude of the rounds outlives Reviews.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

// The answer of the user to one open question of Claude (the Proposals panel).
package enum QuestionAnswer: Sendable, Equatable {
    // The text goes into the input of the next round.
    case text(String)
    // The user handles the item: it is handled, and no round starts for it.
    case handleMyself
}

@MainActor
package final class ReviewRounds {
    // The time limit of a review session and of a request session.
    package static let limit = Duration.seconds(30 * 60)

    package let sessions: PRSessions
    // The writes of the request rounds (RequestRounds.swift).
    private(set) lazy var writes = RoundWrites(
        store: store, github: github, repos: repos, clock: clock, now: now,
        viewer: { [weak self] in self?.answer()?.viewer },
        eventLine: { [weak self] in self?.eventLine($0) },
        inUse: { [weak self] in self?.sessions.requestInUse($0) ?? false },
        coAuthor: { [weak self] in self?.config.coAuthor })
    // The own requests of the user (RequestRounds.swift).
    private(set) lazy var own = OwnRequests(
        store: store, repos: repos, writes: writes, now: now,
        signed: { [weak self] in self?.config.signedCommits ?? false },
        eventLine: { [weak self] in self?.eventLine($0) },
        changed: { [weak self] in self?.changed() })
    // The Applies of the user's proposals (applyProposals, in ProposalApply.swift).
    private(set) lazy var proposals = ProposalApply(
        store: store, github: github, repos: repos, writes: writes,
        board: { [weak self] in self?.board }, viewer: { [weak self] in self?.answer()?.viewer },
        now: now, signed: { [weak self] in self?.config.signedCommits ?? false },
        lacksWorkflowScope: { [weak self] in self?.lacksWorkflowScope() ?? false },
        readScopes: { [weak self] in await self?.readScopes() },
        eventLine: { [weak self] in self?.eventLine($0) },
        changed: { [weak self] in self?.changed() })
    // The queue runs the round of each job (run).
    package private(set) lazy var queue: ReviewQueue = {
        let queue = ReviewQueue(maxSessions: config.maxSessions) { [weak self] job in
            await self?.run(job)
        }
        queue.isReady = { [weak self] in self?.isReady($0) ?? false }
        return queue
    }()

    // The last good poll: the viewer and the PRs. A round waits for the first one.
    package var answer: @MainActor () -> PollAnswer? = { nil }
    // The state changed: the rows build again.
    package var changed: @MainActor () -> Void = {}
    // A round ended: a poll runs at once, so the row shows the result of GitHub.
    package var ended: @MainActor () -> Void = {}
    package var notify: @MainActor (ReviewsNotice) -> Void = { _ in }
    // A line for the Event log: the reason of git or of GitHub for a write that stopped.
    package var eventLine: @MainActor (String) -> Void = { _ in }
    // A new review round of the PR starts (ReviewWrites.forget). The default does nothing.
    package var reviewStarted: @MainActor (PRKey) -> Void = { _ in }
    // The board that ticket proposals edit, which the app gives. With none, no ticket text is
    // read.
    package var board: (any TicketBoard)?
    // True when the gh login's scopes are known and lack the workflow scope
    // (ReviewsWatcher.lacksWorkflowScope), so Apply leaves a workflow change alone. The default
    // says no.
    package var lacksWorkflowScope: @MainActor () -> Bool = { false }
    // Read the gh login's scopes again and wait for the answer (ReviewsWatcher.readScopesNow), so
    // Apply of a workflow change goes by the scopes of now. The default does nothing.
    package var readScopes: @MainActor () async -> Void = {}

    private static let logger = Logger(bifrost: "reviews")

    // The services of the rounds, which the request part uses too.
    let store: ReviewsStore
    let github: GitHubClient
    let repos: RepoStore
    let setup: RepoSetup
    let skills: URL
    let userHome: URL
    let now: () -> Date
    // The clock of the wait between two GitHub writes.
    private let clock: any Clock<Duration>
    // The time since the start on clock, for the wait after a failed full read.
    let timeline: Timeline
    // The time of the last failed full read of a request round of each PR. The poll waits
    // WorkRule.readRetry after it before it queues the PR again (waitsAfterReadFailure).
    var readFailures: [PRKey: Duration] = [:]
    // The time of the last state read of each own PR that the poll no longer lists. The poll does
    // not read the PR again for WorkRule.readRetry, or for WorkRule.keptRetry once only its cards
    // are left (dropIfClosed).
    var leftOutReads: [PRKey: Duration] = [:]
    // The looks at the copies of the PRs that went away, one after another.
    private let looks = SerialWork()
    // The PRs of the user that the last poll listed (clearLeftOut).
    private var listedMine: Set<PRKey> = []
    // The pair of the poll of each PR whose last automatic conflict round ended with no text, and
    // the time of that end. The poll waits WorkRule.readRetry after it (waitsAfterQuietEnd).
    var quietPairs: [PRKey: (pair: ConflictRound.Pair, at: Duration)] = [:]
    // The head and the failed job IDs of the poll of each PR whose last CI round ended with no
    // text, and the time of that end. The poll waits WorkRule.readRetry after it
    // (waitsAfterQuietCI).
    var quietCI: [PRKey: (head: CommitID, key: [JobID], at: Duration)] = [:]
    private(set) var config: ReviewsConfig
    // Remove all clones while it runs (removeAll). Its result is the failure of the removal of
    // the folders.
    private var removal: Task<String?, Never>?
    // True after stop(): a poll starts no drop and no own request.
    private(set) var stopped = false
    // The drop of each PR whose drop runs now. Each drop leaves the list at its end.
    private(set) var drops: [PRKey: Task<Void, Never>] = [:]
    // The own request of each PR that runs now apart from a round (checkOwnRequest). Each one
    // leaves the list at its end.
    var ownRuns: [PRKey: Task<Void, Never>] = [:]
    // The Apply of each PR that runs now apart from a round (applyProposals, checkApplies), with
    // its end for each item it covered, and the items it covers. Each one leaves both lists at
    // its end.
    var applies: [PRKey: Task<[NodeID: ApplyEnd], Never>] = [:]
    var applyItems: [PRKey: Set<NodeID>] = [:]
    // The discard of each PR that runs now (discardChanges). Each one leaves the list at its end.
    var discards: [PRKey: Task<DiscardOutcome, Never>] = [:]
    // The read of the ticket texts of each PR that runs now (prepareTickets). Each one leaves the
    // list at its end.
    var ticketPreps: [PRKey: Task<Void, Never>] = [:]
    // The PRs whose read got another call while it ran, so it reads again at its end.
    var ticketPrepsAgain: Set<PRKey> = []
    // The checks for an own request file at the end of a request job (run), by number. Each one
    // leaves the list at its end.
    private var jobEndChecks: [Int: Task<Void, Never>] = [:]
    private var jobEndCount = 0
    // The PRs whose request round sends the writes of an earlier round now. A halt does not
    // cancel those writes (halt).
    private var finishingWrites: Set<PRKey> = []

    // skills is the bundled skills folder (AppServices.skillsSource). userHome is the home of the
    // user in the user database, whose secret paths the sandbox of a request session refuses.
    // clock runs the wait between two GitHub writes of a request round.
    package init(
        store: ReviewsStore, github: GitHubClient, repos: RepoStore, setup: RepoSetup,
        sessions: PRSessions, skills: URL, userHome: URL, config: ReviewsConfig,
        now: @escaping () -> Date, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.store = store
        self.github = github
        self.repos = repos
        self.setup = setup
        self.sessions = sessions
        self.skills = skills
        self.userHome = userHome
        self.config = config
        self.now = now
        self.clock = clock
        timeline = Timeline(clock)
        repos.eventLine = { [weak self] in self?.eventLine($0) }
    }

    // MARK: - Start and stop

    // Take the rounds of the state: a posting review round fails, a posting request round sends
    // the rest of its writes, a preparing round goes back to the queue (or fails when the user
    // stopped it), and a running round waits for its session. A request round that fails holds
    // its items. A conflict round that runs or posts goes on in its job, which also ends a round
    // that the user stopped; its failures go to its conflict mark. A CI round never writes
    // lastError: a posting fix pushes again, a posting re-run is never sent again and its head
    // gets the question that sends the user to GitHub, a running round waits for its session, a
    // stopped round gets the stop question on its head, and a preparing round goes back to the
    // queue with the job key of its head cleared (it never got its turn). Then queue each entry
    // of the file, oldest first.
    package func start() {
        // The end of a turn of a request session: an own request of the user can go now.
        sessions.requestFree = { [weak self] pr in self?.checkOwnRequest(pr) }
        sessions.start()
        var resumed: [QueuedJob] = []
        let time = now()
        store.change { state in
            for (pr, prState) in state.prs {
                guard let round = prState.round else { continue }
                var next = prState
                let kind = round.kind
                // A request round that fails holds its items and spends its click.
                func failed(_ failure: RoundFailure) {
                    next.round = nil
                    next.lastError = failure.message(for: kind)
                    guard kind == .request else { return }
                    next.hold(Self.ordered(round.items))
                    next.handleOlder = false
                    next.handleCopilot = false
                    next.spendRework(took: round.items.keys)
                }
                // The round goes back to the queue.
                func requeue() {
                    next.round = nil
                    if !state.queue.contains(where: { $0.pr == pr && $0.kind == kind }) {
                        state.queue.append(QueueEntry(pr: pr, kind: kind, at: round.at))
                    }
                }
                switch (kind, round.phase) {
                case (.ci, .posting) where round.fixSHA != nil:
                    resumed.append(QueuedJob(pr: pr, kind: kind, since: round.at))
                case (.ci, .posting):
                    // A re-run write can be on GitHub, so it never goes again, and the user
                    // checks the pull request there.
                    next.round = nil
                    next.ci = Self.postingRerunCI(next.ci, head: round.headSHA, at: time)
                case (.ci, _) where round.stoppedByUser:
                    next.round = nil
                    next.ci = Self.stoppedCI(next.ci, head: round.headSHA, at: time)
                case (.ci, .preparing):
                    // The round never got its turn. The queued round saves the key again, so an
                    // end with no try never puts back a spent key.
                    next.ci = Self.untriedKey(next.ci, head: round.headSHA)
                    requeue()
                case (.request, .posting), (.conflict, .posting), (.conflict, .running),
                    (.ci, .running):
                    resumed.append(QueuedJob(pr: pr, kind: kind, since: round.at))
                case (_, .posting):
                    failed(.closedWhilePosting)
                case (.conflict, .preparing) where round.stoppedByUser:
                    next.round = nil
                    next.resolveNow = false
                    next.conflict = Self.stopped(next.conflict)
                case (_, .preparing) where round.stoppedByUser:
                    failed(.stopped)
                case (_, .preparing):
                    requeue()
                case (_, .running) where round.stoppedByUser:
                    // The user stopped it before the quit: it never waits for its session again.
                    failed(.stopped)
                case (_, .running):
                    resumed.append(QueuedJob(pr: pr, kind: kind, since: round.at))
                }
                state.prs[pr] = next
            }
            state.queue.sort { $0.at < $1.at }
        }
        changed()
        for job in resumed { queue.add(job) }
        for entry in store.state.queue {
            let trigger =
                entry.kind == .request ? Self.requestTrigger(store.state.prs[entry.pr]) : nil
            queue.add(
                QueuedJob(pr: entry.pr, kind: entry.kind, since: entry.at, trigger: trigger))
        }
    }

    // Watch GitHub off, or the quit: each round stops at its next step, and the state keeps it.
    // waitForEnd() waits for the end of the rounds.
    package func stop() {
        stopped = true
        queue.stop()
        for run in ownRuns.values { run.cancel() }
        for apply in applies.values { apply.cancel() }
        for check in jobEndChecks.values { check.cancel() }
        for prep in ticketPreps.values { prep.cancel() }
        sessions.stop()
    }

    // Wait until each round, each drop, each Apply, a Remove all clones that runs, each read of
    // ticket texts and each claude command of the PR sessions ended. A round that stop()
    // cancelled ends soon: each git waits for the end of its program, which a stop ends within
    // RepoGit.stopGrace, and a ticket job ends once its claude ended.
    package func waitForEnd() async {
        await queue.waitForEnd()
        for prep in ticketPreps.values { await prep.value }
        for run in ownRuns.values { await run.value }
        for apply in applies.values { _ = await apply.value }
        for check in jobEndChecks.values { await check.value }
        for discard in discards.values { _ = await discard.value }
        for drop in drops.values { await drop.value }
        _ = await removal?.value
        await sessions.waitForEnd()
    }

    // True while Remove all clones runs.
    var removing: Bool { removal != nil }

    // New settings: the count of the sessions, the models and the automatic rounds.
    package func apply(_ new: ReviewsConfig) {
        config = new
        queue.setMax(new.maxSessions)
    }

    // A good poll: the rounds that waited for the viewer can start, the review work of each PR
    // whose request went goes, the work of each PR of the user that merged goes (dropIfClosed has
    // the rule for one that closed), each PR of the user with new work gets a request round while
    // the automatic rounds are on, each PR of the user with conflicts gets a conflict round while
    // the automatic conflict rounds are on, and each PR of the user with a new failure of GitHub
    // Actions gets a CI round while the CI work is on. The marks in doubt settle first
    // (queueConflicts), and a queued entry of the PR stops the CI rule. Only a complete answer
    // shows that a request went or a PR closed. An Apply that a quit cut off goes on before any of
    // the PR's automatic work (checkApplies).
    // Last, each PR of the user reads the texts of its ticket proposals that still need them.
    package func afterPoll(_ poll: PollAnswer) {
        guard !removing, !stopped else { return }
        queue.wake()
        clearLeftOut(poll)
        if !poll.toReviewCut && poll.errors.isEmpty { dropGone(poll, mine: false) }
        if !poll.mineCut && poll.errors.isEmpty { dropGone(poll, mine: true) }
        checkApplies(poll)
        queueNewWork(poll)
        queueConflicts(poll)
        markStaleCIFixes(poll)
        queueCIWork(poll)
        // A round that starts now lets a waiting own request go first itself.
        checkOwnRequests(poll)
        prepareTickets(poll)
    }

    // A poll that lists an own PR ends the time that the search left it out.
    private func clearLeftOut(_ poll: PollAnswer) {
        let listed = Set(poll.mine.map(\.key))
        listedMine = listed
        for pr in listed { leftOutReads[pr] = nil }
        let marked = store.state.prs.filter {
            listed.contains($0.key)
                && ($0.value.leftOutSince != nil || $0.value.keptSince != nil)
        }
        guard !marked.isEmpty else { return }
        store.change { state in
            for pr in marked.keys {
                state.prs[pr]?.leftOutSince = nil
                state.prs[pr]?.leftOutNoted = false
                state.prs[pr]?.keptSince = nil
            }
        }
    }

    // Drop the work of each PR that the poll does not list as open, on one side: the review work
    // of the To review PRs, or the work of the PRs of the user (mine: the request, conflict and
    // CI rounds, which share the request session of the PR).
    private func dropGone(_ poll: PollAnswer, mine: Bool) {
        let open = Set((mine ? poll.mine : poll.toReview).map(\.key))
        let state = store.state
        var keys = Set(state.queue.filter { $0.kind.isMine == mine }.map(\.pr))
        for (pr, prState) in state.prs where prState.round?.kind.isMine == mine {
            keys.insert(pr)
        }
        for (pr, prState) in state.prs {
            let work =
                mine
                ? prState.hasCards || prState.requestSession != nil || prState.outbox != nil
                    || prState.resolveNow || prState.leftOutSince != nil
                : prState.reviewSession != nil
            if work { keys.insert(pr) }
        }
        if !mine {
            for pr in open where state.prs[pr]?.leftOutNoted == true || leftOutReads[pr] != nil {
                leftOutReads[pr] = nil
                store.change { $0.prs[pr]?.leftOutNoted = false }
            }
        }
        for pr in keys where !open.contains(pr) && drops[pr] == nil {
            // A review copy that stayed gets its next look after the same wait as one of the user.
            if !mine, let last = leftOutReads[pr], timeline.now() - last < WorkRule.readRetry {
                continue
            }
            // A round that posts, an own request or an Apply ends its writes first. The next poll
            // drops the PR.
            if state.prs[pr]?.round?.phase == .posting || ownRuns[pr] != nil
                || applies[pr] != nil || discards[pr] != nil
            {
                continue
            }
            if mine {
                // The search can leave out an open PR. The drop first reads the state of the PR.
                drops[pr] = Task {
                    await dropIfClosed(pr)
                    drops[pr] = nil
                    queue.wake()
                }
            } else if let job = queue.runningJob(of: pr) {
                if !job.kind.isMine { halt(pr, .requestGone) }
            } else {
                queue.cancel(pr)
                drops[pr] = Task {
                    await drop(pr)
                    drops[pr] = nil
                }
            }
        }
    }

    // The poll did not list the PR of the user. One read gives its state, and only a merge ends its
    // work at once (dropMerged), as nobody can go on with a merged PR. A closed PR can open again,
    // GitHub also says not found when the signed-in account just can't see the PR, and the search
    // can leave out an open one. So those three keep everything for WorkRule.leftOutLimit, then
    // lose a clean copy (leftOutDrop), and lose their cards after WorkRule.keptLimit. A poll that
    // lists the PR again ends both times (clearLeftOut).
    // After a failed read all the work stays, and the next poll reads again. A merge and a close
    // stop the round that runs. Not found and open don't: they prove nothing about the round, whose
    // own reads stop its writes. A session that a person uses puts off every drop.
    private func dropIfClosed(_ pr: PRKey) async {
        let kept = store.state.prs[pr]?.keptSince
        let wait = kept == nil ? WorkRule.readRetry : WorkRule.keptRetry
        if let last = leftOutReads[pr], timeline.now() - last < wait { return }
        let lifecycle: PRLifecycle?
        do throws(GitHubError) {
            lifecycle = try await RequestQueries.stateOrGone(pr, client: github)
        } catch {
            Self.logger.notice(
                """
                Bifrost could not read the state of \(pr.text, privacy: .private): \
                \(error.message, privacy: .private). It keeps it.
                """)
            return
        }
        guard !removing, !stopped, !Task.isCancelled else { return }
        // A poll that ended during the read lists the PR again, so this answer can be old.
        if listedMine.contains(pr) { return }
        leftOutReads[pr] = timeline.now()
        let merged = lifecycle == .merged
        let ended = merged || lifecycle == .closed
        let since = merged ? now() : kept ?? noteLeftOut(pr)
        // A round that posts, an own request or an Apply ends its writes first.
        if store.state.prs[pr]?.round?.phase == .posting || ownRuns[pr] != nil
            || applies[pr] != nil || discards[pr] != nil
        {
            leftOutReads[pr] = nil
            return
        }
        if let job = queue.runningJob(of: pr) {
            // Any other PR keeps its round: a read after the round ends does the drop.
            if ended {
                if job.kind.isMine { halt(pr, merged ? .requestGone : .prClosed) }
                leftOutReads[pr] = nil
            }
            return
        }
        // A queued round would only find the PR closed, and drop writes that could still go after
        // a reopen.
        if ended, store.state.queue.contains(where: { $0.pr == pr && $0.kind.isMine }) {
            await dropQueued(pr)
        }
        // A person works in the session: the next read looks again.
        if sessions.requestInUse(pr) { return }
        // One PR after another, so many copies that stay don't all run git at the same time.
        await looks.run { [weak self] in
            await self?.dropAway(pr, lifecycle, since: since, kept: kept != nil)
        }
    }

    private func dropAway(
        _ pr: PRKey, _ lifecycle: PRLifecycle?, since: Date, kept: Bool
    ) async {
        if lifecycle == .merged {
            await dropMerged(pr)
            return
        }
        let away = now().timeIntervalSince(since)
        if kept {
            if away >= Self.seconds(WorkRule.keptLimit) { await dropOldCards(pr, lifecycle) }
        } else if away >= Self.seconds(WorkRule.leftOutLimit) {
            await leftOutDrop(pr, lifecycle, since: since)
        }
    }

    private static func seconds(_ limit: Duration) -> TimeInterval {
        Double(limit.components.seconds)
    }

    // The first poll that left the PR out stores its time. The result is that time.
    @discardableResult
    private func noteLeftOut(_ pr: PRKey) -> Date {
        if let since = store.state.prs[pr]?.leftOutSince { return since }
        let time = now()
        store.change { state in
            state.prs[pr, default: PRState()].leftOutSince = time
            state.prs[pr]?.leftOutNoted = false
        }
        return time
    }

    // How the clean-up of the copy of a PR ended.
    private enum CopyEnd {
        // It's in the Trash, or there was none. rest: what the Event log line says after that.
        case gone(trash: String?, rest: String)
        // It has work, or it couldn't go. why follows "kept its copy in <path>".
        case stays(path: String, why: String, files: Bool)
        // The session or a program needs it, or a stop has no proof: the next read looks again.
        case later
    }

    // The clean-up of the copy and the session of a PR. Nothing here is deleted before
    // the copy is in the Trash (RepoStore.trashCopy). A copy with work stays with its session. The
    // list of the sessions is read right before the stop, and again when nobody can start a turn
    // in the copy any more, so a message that you type in between keeps both. away: false when
    // the PR came back during the waits.
    private func endCopy(
        _ pr: PRKey, _ kind: PRSessionKind = .request, while away: @MainActor () -> Bool
    ) async -> CopyEnd {
        await repos.finishMove(pr)
        let place = repos.layout.worktree(pr.repo, number: pr.number).plainPath
        func stays(_ work: CopyWork, at path: String? = nil) -> CopyEnd {
            var files = false
            if case .files = work { files = true }
            return .stays(path: path ?? place, why: CopyTexts.work(work), files: files)
        }
        if let work = await repos.copyWork(pr) { return stays(work) }
        guard await !sessions.inUseNow(pr, kind), away(), await sessions.end(pr, kind)
        else { return .later }
        let moved = await repos.trashCopy(pr) {
            await !sessions.inUseNow(pr, kind) && away()
        }
        var (trash, rest): (String?, String) = (nil, "")
        switch moved {
        case .noCopy:
            guard await !sessions.inUseNow(pr, kind), away() else { return .later }
        case .trashed(let name, let ignored):
            (trash, rest) = (CopyTexts.trash(name), CopyTexts.ignored(ignored))
        case .kept(let work?, let path): return stays(work, at: path)
        case .kept(nil, let path):
            return .stays(path: path ?? place, why: CopyTexts.taken, files: false)
        case .inUse: return .later
        case .refused(let reason):
            return .stays(path: place, why: CopyTexts.refused(reason), files: false)
        }
        await sessions.remove(pr, kind)
        if let folder = await repos.clearInput(pr) { rest += CopyTexts.input(folder) }
        return .gone(trash: trash, rest: rest)
    }

    // The PR of the user merged: its cards and held changes go, and so does its copy, unless it
    // has work that's nowhere else (endCopy). The copy itself decides, as the files that the state
    // still names (the row's, an own request's) can be gone from it by now.
    private func dropMerged(_ pr: PRKey) async {
        let proposals = proposalCount(pr)
        switch await endCopy(pr, while: { true }) {
        case .later: return
        case .stays(let path, let why, let files):
            await dropCards(pr)
            if proposals > 0 { eventLine(Self.goneLine(pr, .merged, proposals: proposals)) }
            noteLeftOut(pr)
            noteKeptCopy(pr, .merged, path: path, why: why, files: files)
        case .gone(let trash, let rest):
            await dropRequest(pr)
            guard trash != nil || proposals > 0 || !rest.isEmpty else { return }
            eventLine(Self.goneLine(pr, .merged, trash: trash, proposals: proposals, rest: rest))
        }
    }

    // The PR of the user stayed away for WorkRule.leftOutLimit. A copy with no work goes, and the
    // cards stay (dropCopy). One with work stays, and one line of the Event log says so one time.
    // The cards of a closed or missing PR, and the replies that a round never sent, go after
    // WorkRule.keptLimit even while its copy stays.
    private func leftOutDrop(_ pr: PRKey, _ lifecycle: PRLifecycle?, since: Date) async {
        let prState = store.state.prs[pr]
        let unsent = prState?.outbox.map { !$0.own } ?? false
        if lifecycle != .open, prState?.hasCards == true || unsent,
            now().timeIntervalSince(since) >= Self.seconds(WorkRule.keptLimit)
        {
            await dropOldCards(pr, lifecycle)
        }
        // Replies wait for Try again with their session. An own request waits for an open PR
        // only: a closed one has no row to send it from. The line of an open PR covers both.
        if let outbox = store.state.prs[pr]?.outbox, !outbox.own || lifecycle == .open,
            await repos.copyWork(pr) == nil
        {
            guard lifecycle == .open, store.state.prs[pr]?.leftOutSince == since else { return }
            noteKeptCopy(pr, .open, path: "", why: "", files: false)
            return
        }
        // A poll that listed the PR again during the waits ended its time.
        let end = await endCopy(pr) { store.state.prs[pr]?.leftOutSince == since }
        guard store.state.prs[pr]?.leftOutSince == since else { return }
        switch end {
        case .later: return
        case .stays(let path, let why, let files):
            noteKeptCopy(pr, lifecycle, path: path, why: why, files: files)
        case .gone(let trash, let rest):
            queue.cancel(pr)
            await dropCopy(pr)
            guard trash != nil || !rest.isEmpty else { return }
            eventLine(Self.goneLine(pr, lifecycle, trash: trash, rest: rest))
        }
    }

    // The cards, held changes and marks of a PR that stayed away for WorkRule.keptLimit go.
    private func dropOldCards(_ pr: PRKey, _ lifecycle: PRLifecycle?) async {
        let proposals = proposalCount(pr)
        await dropCards(pr)
        store.change { $0.prs[pr]?.keptSince = nil }
        if proposals > 0 {
            eventLine(
                Self.goneLine(
                    pr, lifecycle, after: WorkRule.keptLimit, proposals: proposals))
        }
    }

    private func proposalCount(_ pr: PRKey) -> Int {
        store.state.prs[pr]?.questions.values.count(where: \.ask.isProposal) ?? 0
    }

    // One line of the Event log for each time that the PR goes away with work in its copy. The line
    // of a PR that ended says where the copy is and why, as its row is gone.
    private func noteKeptCopy(
        _ pr: PRKey, _ lifecycle: PRLifecycle?, path: String, why: String, files: Bool
    ) {
        guard store.state.prs[pr]?.leftOutNoted != true else { return }
        store.change { state in state.prs[pr]?.leftOutNoted = true }
        let went = Self.whereItWent(pr, lifecycle, after: WorkRule.leftOutLimit)
        if lifecycle == .open {
            eventLine(
                "Reviews: \(went). Bifrost kept its copy, because it has changes that aren't on "
                    + "GitHub. Remove all clones deletes it.")
            return
        }
        eventLine(
            "Reviews: \(went). Bifrost kept its copy in \(CopyTexts.place(path)), \(why)."
                + (files ? "" : " Remove all clones deletes it."))
    }

    // What went, in one line. rest is one or more sentences of its own, each with a space first.
    private static func goneLine(
        _ pr: PRKey, _ lifecycle: PRLifecycle?, after limit: Duration = WorkRule.leftOutLimit,
        trash: String? = nil, proposals: Int = 0, rest: String = ""
    ) -> String {
        var did = trash.map { ["moved its copy to \($0)"] } ?? []
        if proposals > 0 {
            did.append("deleted " + (proposals == 1 ? "1 proposal" : "\(proposals) proposals"))
        }
        let what = did.isEmpty ? "removed its session" : did.joined(separator: ", and ")
        return "Reviews: \(whereItWent(pr, lifecycle, after: limit)), so Bifrost \(what).\(rest)"
    }

    // What GitHub said about a PR that the poll no longer lists. nil: GitHub didn't find it.
    private static func whereItWent(
        _ pr: PRKey, _ lifecycle: PRLifecycle?, after limit: Duration
    ) -> String {
        let days = Int(seconds(limit)) / (24 * 60 * 60)
        let span = days == 1 ? "a day" : "\(days) days"
        return switch lifecycle {
        case .merged: "\(pr.text) was merged"
        case .closed: "\(pr.text) has been closed for \(span)"
        case .open: "GitHub's search hasn't listed \(pr.text) for \(span)"
        case nil: "GitHub hasn't found \(pr.text) for \(span)"
        }
    }

    // The trust step of the repository ended: its rounds can start.
    package func trusted(_ repo: RepoName) {
        guard !removing else { return }
        queue.wake()
    }

    // The user closed the trust panel of the repository, and the trust read sees no trust: the
    // repository gets one start, which claude judges.
    package func trustStepEnded(_ repo: RepoName) {
        guard !removing else { return }
        setup.stepEnded(repo)
        queue.wake()
    }

    // Remove all clones, from the stop of the rounds to the end of removeClones (the removal of
    // the folders). The waiting jobs go first, so no round starts in a slot that a stopped round
    // frees. Then each running round stops (a round that posts ends its writes first), each PR
    // session goes, and the queued rounds go with their clicks; a request round holds its items,
    // and the working conflict mark of a conflict round goes.
    // An outbox whose fix commit or push did not go names a commit of a clone that goes, so it
    // goes too, and its items wait in held.
    // The result is the failure of removeClones. A second call while one runs waits for the end
    // of the first and gives the same result.
    package func removeAll(
        then removeClones: @escaping @MainActor @Sendable () async -> String?
    ) async -> String? {
        if let removal { return await removal.value }
        let removal = Task { await removeAllNow(then: removeClones) }
        self.removal = removal
        return await removal.value
    }

    // The steps of Remove all clones (removeAll), in the task of the removal.
    private func removeAllNow(then removeClones: @MainActor () async -> String?) async -> String? {
        for pr in queue.waiting { queue.cancel(pr) }
        // An own request or an Apply ends its writes first, as a posting round does, and a
        // discard ends.
        for run in ownRuns.values { await run.value }
        for apply in applies.values { _ = await apply.value }
        for discard in discards.values { _ = await discard.value }
        for drop in drops.values { await drop.value }
        let running = queue.running
        for pr in running where store.state.prs[pr]?.round?.phase != .posting {
            halt(pr, .clonesRemoved)
        }
        for pr in running { await queue.task(of: pr)?.value }
        for (pr, prState) in store.state.prs {
            if prState.reviewSession != nil { await sessions.remove(pr, .review) }
            if prState.requestSession != nil { await sessions.remove(pr, .request) }
        }
        let time = now()
        await store.update { state in
            for entry in state.queue where entry.kind.isMine {
                state.prs[entry.pr]?.handleOlder = false
                state.prs[entry.pr]?.handleCopilot = false
                state.prs[entry.pr]?.reworkOnly = false
                state.prs[entry.pr]?.resolveNow = false
            }
            state.queue.removeAll()
            for (pr, prState) in state.prs {
                // A request round that posts keeps its writes. The items of an Apply keep their
                // proposals, which go out of date at their next Apply now that the clone is gone.
                if prState.round?.phase != .posting, let outbox = prState.outbox,
                    outbox.posts.contains(where: Self.needsClone)
                {
                    state.prs[pr]?.dropOutbox(now: time, hold: !outbox.applying)
                }
                guard let round = prState.round, round.kind == .review || round.phase != .posting
                else { continue }
                state.prs[pr]?.round = nil
                if round.kind == .request { state.prs[pr]?.hold(Self.ordered(round.items)) }
                if round.kind == .conflict {
                    state.prs[pr]?.resolveNow = false
                    state.prs[pr]?.conflict = Self.withoutWorking(prState.conflict)
                }
            }
        }
        changed()
        setup.dropOneStarts()
        let failure = await removeClones()
        removal = nil
        queue.wake()
        return failure
    }

    // MARK: - The clicks

    // Review, or Try again: queue a review round of a PR of the last poll that has no round and
    // no entry. A PR with failing CI gets no review.
    package func review(_ pr: PRKey) async {
        guard !removing, let polled = answer()?.toReview.first(where: { $0.key == pr }),
            polled.ci != .failing
        else { return }
        let state = store.state
        guard state.prs[pr]?.round == nil,
            !state.queue.contains(where: { $0.pr == pr && $0.kind == .review }),
            queue.runningJob(of: pr) == nil
        else { return }
        let time = now()
        // A click on a clone that needs trust gives one start, which claude judges.
        setup.allowOneStart(pr.repo)
        // The click counts as an act of the user on the request. The mark of the last round
        // stays until the round ends: the round reads it to find the draft of Bifrost.
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.actedAt = time
            prState.lastError = nil
            state.prs[pr] = prState
            state.queue.append(QueueEntry(pr: pr, kind: .review, at: time))
        }
        changed()
        queue.add(QueuedJob(pr: pr, kind: .review, since: time))
    }

    // Cancel review: the queued review of the PR goes. A round that runs stays.
    package func cancel(_ pr: PRKey) async {
        guard store.state.prs[pr]?.round == nil, queue.runningJob(of: pr) == nil else { return }
        queue.cancel(pr)
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind == .review }
        }
        changed()
    }

    // Stop session: a round that has not posted yet stops and posts nothing. The sessions of the
    // PR stop and stay, so the user can open their chat.
    package func stopSession(_ pr: PRKey) async {
        if let round = store.state.prs[pr]?.round, round.phase != .posting {
            await store.update { $0.prs[pr]?.round?.stoppedByUser = true }
            if queue.runningJob(of: pr) != nil { halt(pr, .userStop) }
        }
        await sessions.stop(pr, .review)
        await sessions.stop(pr, .request)
    }

    // The session row of the review of the PR while it is not parked: the user can open its chat.
    package func session(of pr: PRKey) -> SessionRow? {
        sessions.row(pr, .review)
    }

    // MARK: - The queue

    // A job can start after the first poll, while its repository needs no trust step and no own
    // request, Apply, discard or drop of its PR runs.
    private func isReady(_ job: QueuedJob) -> Bool {
        guard answer() != nil, !removing, ownRuns[job.pr] == nil, applies[job.pr] == nil,
            discards[job.pr] == nil, drops[job.pr] == nil
        else { return false }
        // A round that runs or posts after a restart can always go on.
        switch store.state.prs[job.pr]?.round?.phase {
        case .running?, .posting?: return true
        default: break
        }
        let repo = job.pr.repo
        return !setup.clones.needsTrust.contains(repo) || setup.hasOneStart(repo)
    }

    // A job that went on with a round of the state could have taken the place of the PR's entry
    // of the same kind in the file, since the queue keeps one job of each and the start adds the
    // round's job first. So once that round ended, an entry that's still there gets its job back,
    // with the click the state saved, and it starts after this one.
    private func requeueEntry(_ pr: PRKey, kind: PRSessionKind) {
        guard let entry = store.state.queue.first(where: { $0.pr == pr && $0.kind == kind })
        else { return }
        let trigger = kind == .request ? Self.requestTrigger(store.state.prs[pr]) : nil
        queue.add(QueuedJob(pr: pr, kind: kind, since: entry.at, trigger: trigger))
    }

    // The round of a job of the queue. At the end of a job on a PR of the user, an own request
    // file of the user that waits (for example one that ran in the turn of a request round) can
    // go: the check runs in a new task, after the queue frees the PR, and starts an own request
    // only when the file is there.
    private func run(_ job: QueuedJob) async {
        let pr = job.pr
        defer {
            if job.kind.isMine { checkAtJobEnd(pr) }
        }
        // A halt that came before the task ran (a drop at the first poll, for example) stops it
        // here, with its clean-up.
        if Task.isCancelled {
            await Task { await self.halted(job, chosen: []) }.value
            return
        }
        if let saved = store.state.prs[pr]?.round {
            guard saved.kind == job.kind else { return }
            switch (job.kind, saved.phase) {
            case (.review, .running):
                let round = makeRound(pr)
                await settle(job, round) { () async throws(ReviewRound.Stop) in
                    try await round.resume(saved)
                }
            case (.request, .running), (.request, .posting):
                await runRequest(job, saved: saved)
            case (.conflict, .running), (.conflict, .posting):
                await runConflict(job, saved: saved)
            case (.ci, .running), (.ci, .posting):
                await runCI(job, saved: saved)
            default:
                // The start of the rounds puts each other round of the state back in the queue,
                // or ends it.
                break
            }
            requeueEntry(pr, kind: job.kind)
            return
        }
        guard store.state.queue.contains(where: { $0.pr == pr && $0.kind == job.kind }) else {
            return
        }
        switch job.kind {
        case .request:
            await runRequest(job, saved: nil)
            return
        case .conflict:
            await runConflict(job, saved: nil)
            return
        case .ci:
            await runCI(job, saved: nil)
            return
        case .review:
            break
        }
        // Only a review job goes on from here: a job of another kind never makes a review round.
        if answer()?.toReview.first(where: { $0.key == pr })?.ci == .failing {
            // The click no longer counts as an act, and the row says why nothing started.
            await store.update { state in
                state.queue.removeAll { $0.pr == pr && $0.kind == .review }
                state.prs[pr]?.actedAt = nil
                state.prs[pr]?.lastError = RoundFailure.ciFailing.message
            }
            changed()
            return
        }
        let time = now()
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind == .review }
            var prState = state.prs[pr] ?? PRState()
            prState.round = ActiveRound(
                phase: .preparing, startedAt: time, at: job.since, kind: .review)
            state.prs[pr] = prState
        }
        // The user acts on the request again, so a review result that Bifrost keeps for the PR
        // ends.
        reviewStarted(pr)
        changed()
        let round = makeRound(pr)
        await settle(job, round) { () async throws(ReviewRound.Stop) in try await round.start() }
    }

    // The check for an own request file at the end of a request job, in a task of ReviewRounds.
    // The task starts now and runs after the queue frees the PR. It starts an own request only
    // when the file is there.
    private func checkAtJobEnd(_ pr: PRKey) {
        jobEndCount += 1
        let number = jobEndCount
        jobEndChecks[number] = Task { [weak self] in
            if let self, await self.own.waits(pr), !Task.isCancelled { self.checkOwnRequest(pr) }
            self?.jobEndChecks[number] = nil
        }
    }

    // One review round of the PR on the services of the rounds.
    private func makeRound(_ pr: PRKey) -> ReviewRound {
        ReviewRound(
            pr: pr,
            parts: ReviewRound.Parts(
                store: store, github: github, repos: repos, setup: setup, sessions: sessions,
                skills: skills, now: now),
            model: config.reviewModel, viewer: { [weak self] in self?.answer()?.viewer },
            stopRequested: { [weak self] in self?.userStopped(pr) ?? false },
            takeTryOnce: { [weak self] in self?.setup.takeOneStart(pr.repo) ?? false },
            startedSession: { [weak self] in self?.startedSession(pr.repo) },
            changed: { [weak self] in self?.changed() })
    }

    // Run the steps of the review round, then end it by how they stopped: a good end notifies
    // once and polls at once; a failure shows its reason, and polls when GitHub can hold a part
    // of the writes.
    private func settle(
        _ job: QueuedJob, _ round: ReviewRound,
        _ steps: () async throws(ReviewRound.Stop) -> ReviewRound.Ended
    ) async {
        let pr = job.pr
        do throws(ReviewRound.Stop) {
            switch try await steps() {
            case .drafted: notify(.draftReady(pr))
            case .reviewed: notify(.reviewed(pr))
            }
            ended()
        } catch {
            // A cancel stops the round, whatever the step that saw it gave.
            let stop: ReviewRound.Stop = Task.isCancelled ? .halted : error
            switch stop {
            case .failed(let failure):
                await fail(pr, failure)
                if round.posting { ended() }
            case .waitForTrust(let refused): await waitForTrust(job, refused: refused)
            // The task of the round is cancelled, so the clean-up runs in a task of its own:
            // its git, its session commands and its file calls must not stop at the cancel.
            case .halted: await Task { await self.halted(job, chosen: []) }.value
            }
        }
    }

    // MARK: - The ends

    // A failed review round: the round clears, and the row shows the reason with Try again.
    private func fail(_ pr: PRKey, _ failure: RoundFailure) async {
        await store.update { state in
            state.prs[pr]?.round = nil
            state.prs[pr]?.lastError = failure.message
        }
        changed()
    }

    // The clone needs the trust of the user: the job goes back to the queue with its first time,
    // and waits until the repository is trusted.
    func waitForTrust(_ job: QueuedJob, refused: Bool) async {
        await store.update { state in
            state.prs[job.pr]?.round = nil
            if !state.queue.contains(where: { $0.pr == job.pr && $0.kind == job.kind }) {
                state.queue.append(QueueEntry(pr: job.pr, kind: job.kind, at: job.since))
                state.queue.sort { $0.at < $1.at }
            }
        }
        setup.waitsForTrust(job.pr.repo, refusedByClaude: refused)
        changed()
        queue.add(job)
    }

    // A cancelled round. The user stop fails it; the request that went (or the PR that merged)
    // drops the PR; a PR that closed ends the round and keeps its cards; the clones that went clear
    // it. A request round holds its items (chosen, else the items of its state). With no reason
    // (Watch GitHub off, the quit), the state keeps it.
    func halted(_ job: QueuedJob, chosen: [NodeID]) async {
        let pr = job.pr
        let saved = Self.ordered(store.state.prs[pr]?.round?.items ?? [:])
        let items = chosen.isEmpty ? saved : chosen
        switch (queue.halt(of: pr), job.kind) {
        case (.userStop?, .review):
            await fail(pr, .stopped)
        case (.userStop?, .request):
            await resetStopped(pr, .request)
            await failRequest(pr, .stopped, hold: items)
        case (.userStop?, .conflict):
            // A conflict round keeps its failures in its mark, never in lastError: the mark gets
            // the text of the stop, so no automatic round tries the pair again.
            await resetStopped(pr, .conflict)
            await failConflict(pr, .session(.stopped), pair: conflictPair(pr))
        case (.userStop?, .ci):
            // A CI round keeps its failures in its CI question, never in lastError: the question
            // of its head gets the text of the stop, so no automatic round starts on that head.
            await resetStopped(pr, .ci)
            let round = store.state.prs[pr]?.round
            let time = now()
            await store.update { state in
                guard var prState = state.prs[pr] else { return }
                if prState.round?.kind == .ci { prState.round = nil }
                prState.ci = Self.stoppedCI(prState.ci, head: round?.headSHA, at: time)
                state.prs[pr] = prState
            }
            changed()
        case (.requestGone?, .review):
            // The agent still works, so it stops first. Without proof of that, the list still
            // shows the session, and the drop keeps the copy.
            if store.state.prs[pr]?.round?.sessionID != nil { _ = await sessions.end(pr, .review) }
            await drop(pr)
        case (.requestGone?, .request), (.requestGone?, .conflict), (.requestGone?, .ci):
            // With no proof that the session stopped, the agent can still write in the copy, so
            // it stays, and the next poll looks again.
            let ended = await endTurn(pr)
            await clearRound(pr)
            if ended { await dropMerged(pr) }
        case (.prClosed?, _):
            _ = await endTurn(pr)
            await clearRound(pr)
        case (.clonesRemoved?, let kind):
            // A request round holds its items, and its click goes, as the clicks of the queue do.
            // A conflict round loses its click and its working mark: the clone of its merge went.
            // A CI round put back its job key already (CIRounds).
            await store.update { state in
                state.prs[pr]?.round = nil
                switch kind {
                case .request:
                    state.prs[pr]?.hold(items)
                    state.prs[pr]?.handleOlder = false
                    state.prs[pr]?.handleCopilot = false
                    state.prs[pr]?.reworkOnly = false
                case .conflict:
                    let mark = state.prs[pr]?.conflict
                    state.prs[pr]?.resolveNow = false
                    state.prs[pr]?.conflict = Self.withoutWorking(mark)
                case .review, .ci:
                    break
                }
            }
            changed()
        case (nil, _):
            break
        }
    }

    // The worktree of a round of the user's PR that stopped goes back to the head. A change that no
    // round made stays (RepoStore.resetIfKnown), such as one a person made in the turn.
    private func resetStopped(_ pr: PRKey, _ kind: PRSessionKind) async {
        let prState = store.state.prs[pr]
        let round = prState?.round
        switch kind {
        case .review: break
        case .request:
            // The worktree keeps a fix that the outbox has not committed yet. Before the turn of
            // the round started (no session ID), the worktree holds only the work of a person in
            // the session, so it stays too.
            if round?.sessionID != nil, prState?.outbox.map(OutboxRules.commitOpen) != true {
                await repos.resetIfKnown(pr)
            }
        case .conflict:
            if let head = round?.headSHA ?? Self.working(prState?.conflict)?.head {
                await repos.resetIfKnown(pr, to: head)
            }
        case .ci:
            if round?.sessionID != nil, let head = round?.headSHA {
                await repos.resetIfKnown(pr, to: head)
            }
        }
    }

    // The PR of the user closed or merged while its round ran. The session stops first, as the
    // agent goes on writing until then. What's in the copy stays, all of it, as a file that a
    // person saved there during the round looks the same as one of the agent's. A PR that opens
    // again shows them as changes to settle. True when the process of the session is gone.
    private func endTurn(_ pr: PRKey) async -> Bool {
        guard store.state.prs[pr]?.round?.sessionID != nil else { return true }
        let ended = await sessions.end(pr, .request)
        repos.forgetLeftovers(pr)
        return ended
    }

    // The round of a PR of the user that closed or merged ends with nothing posted and no failure:
    // its items aren't held, and its conflict or its failed CI counts as not tried, so a PR that
    // opens again gets the round again. The session, the copy and the cards are for dropIfClosed.
    private func clearRound(_ pr: PRKey) async {
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind.isMine }
            guard var prState = state.prs[pr] else { return }
            if prState.round?.kind == .ci {
                prState.ci = Self.untriedKey(prState.ci, head: prState.round?.headSHA)
            }
            prState.conflict = Self.withoutWorking(prState.conflict)
            prState.clearClicks()
            if prState.round?.kind.isMine == true { prState.round = nil }
            state.prs[pr] = prState
        }
        changed()
    }

    // The request of the PR went: its queue entry and its review fields go, and its copy and its
    // review session, when the copy has no work (endCopy). Nothing posts. A copy that stays keeps
    // its session, and a later poll looks at it again.
    private func drop(_ pr: PRKey) async {
        var kept: (path: String, why: String)?
        var keeps = false
        switch await endCopy(pr, .review, while: { true }) {
        case .later: keeps = true
        case .stays(let path, let why, _): (keeps, kept) = (true, (path, why))
        case .gone(let trash, let rest):
            if trash != nil || !rest.isEmpty {
                let what = trash.map { "moved its copy to \($0)" } ?? "removed its session"
                eventLine(
                    "Reviews: \(pr.text) isn't waiting for your review any more, so Bifrost "
                        + "\(what).\(rest)")
            }
        }
        leftOutReads[pr] = keeps ? timeline.now() : nil
        if let kept, store.state.prs[pr]?.leftOutNoted != true {
            eventLine(
                "Reviews: \(pr.text) isn't waiting for your review any more. Bifrost kept its copy "
                    + "in \(CopyTexts.place(kept.path)), \(kept.why).")
        }
        await store.update { state in
            state.queue.removeAll { $0.pr == pr && $0.kind == .review }
            guard var prState = state.prs[pr] else { return }
            prState.actedAt = nil
            prState.recommendation = nil
            if !keeps { prState.reviewSession = nil }
            prState.leftOutNoted = kept != nil || (keeps && prState.leftOutNoted)
            if prState.round == nil || prState.round?.kind == .review {
                prState.round = nil
                prState.lastError = nil
            }
            state.prs[pr] = prState
        }
        changed()
    }

    // Stop the round of the PR that runs, for the reason. A round that sends the writes of an
    // earlier round (finishingWrites) is not cancelled: the halt waits, and the round stops right
    // after those writes, as a posting round ends its writes first.
    private func halt(_ pr: PRKey, _ reason: RoundHalt) {
        queue.setHalt(reason, of: pr)
        if !finishingWrites.contains(pr) { queue.cancel(pr) }
    }

    // MARK: - The gates of the request part

    // The calls that a request round and a conflict round of the PR make back to the coordinator.
    func roundHooks(_ pr: PRKey) -> RoundHooks {
        RoundHooks(
            viewer: { [weak self] in self?.answer()?.viewer },
            stopRequested: { [weak self] in self?.userStopped(pr) ?? false },
            takeTryOnce: { [weak self] in self?.setup.takeOneStart(pr.repo) ?? false },
            startedSession: { [weak self] in self?.startedSession(pr.repo) },
            changed: { [weak self] in self?.changed() })
    }

    // The request round of the PR starts to send the writes of an earlier round: from now on, a
    // halt does not cancel it.
    func holdHalts(_ pr: PRKey) {
        finishingWrites.insert(pr)
    }

    // The writes of the earlier round ended. The result is true when a halt came while they ran,
    // so the round must stop now.
    func releaseHalts(_ pr: PRKey) -> Bool {
        finishingWrites.remove(pr)
        return queue.halt(of: pr) != nil
    }

    // True when the user stopped the round of the PR that runs.
    func userStopped(_ pr: PRKey) -> Bool {
        queue.halt(of: pr) == .userStop
    }

    // The session of a round of the repository started: the clone is trusted, and the queue can
    // start the next job.
    func startedSession(_ repo: RepoName) {
        setup.startedSession(repo)
        queue.wake()
    }

    // A write of an outbox that needs the clone: the fix commit or its push, not done or dropped.
    private static func needsClone(_ post: OutboxPost) -> Bool {
        switch post.write {
        case .commit, .push: post.state == .todo || post.state == .sending
        default: false
        }
    }

    // The items of a round in the order of their times, then of their IDs.
    nonisolated static func ordered(_ items: [NodeID: Date]) -> [NodeID] {
        items.sorted { ($0.value, $0.key.text) < ($1.value, $1.key.text) }.map(\.key)
    }
}
