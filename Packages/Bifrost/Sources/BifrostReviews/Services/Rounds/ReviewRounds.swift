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
//   the merge. The extension in ConflictRounds.swift holds the poll, Resolve conflicts, the jobs
//   and the ends of this kind, and ConflictRound the steps of one round. Each failure goes to the
//   conflict mark of the PR, never to lastError.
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
// in a task of PRSideWork while no round of the PR runs, and no round of the PR starts while it
// runs. Like a posting round, a drop and Remove all clones wait for its writes. An Apply of the
// user's proposals (ProposalApply) works the same way, so its prune of held refs never meets a
// round's snapshot of them.
//
// The tasks of the rounds have owners: the queue owns the task of each round, PRSideWork the task
// of each drop, own request, Apply and discard, ReviewRounds the task of each PR's ticket texts
// (ticketPreps) and of Remove all clones, and PRSessions its claude commands. stop() cancels the
// rounds, the own requests, the Applies and the ticket texts, and waitForEnd() waits for each of
// those tasks, so no git, gh or claude of the rounds outlives Reviews.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
package final class ReviewRounds {
    // The time limit of a review session and of a request session.
    package static let limit = Duration.seconds(30 * 60)
    // How long the agent of a review waits for your answer. It has no slot in that time.
    package static let answerLimit = Duration.seconds(24 * 60 * 60)

    package let sessions: PRSessions
    // The writes of the request rounds (RequestRounds.swift).
    private(set) lazy var writes = RoundWrites(
        store: store, github: github, repos: repos, clock: clock, now: now,
        viewer: { [weak self] in self?.answer()?.viewer },
        eventLine: { [weak self] in self?.eventLine($0) },
        inUse: { [weak self] in self?.sessions.requestInUse($0) ?? false },
        coAuthor: { [weak self] in self?.config.coAuthor },
        outgoing: { [sessions, userHome] in sessions.outgoing(home: userHome) }, turns: turns,
        log: { [weak self] in self?.log ?? LogWriter.none })
    // The own requests of the user (RequestRounds.swift).
    private(set) lazy var own = OwnRequests(
        store: store, repos: repos, writes: writes, now: now,
        signed: { [weak self] in self?.config.signedCommits ?? false },
        eventLine: { [weak self] in self?.eventLine($0) },
        changed: { [weak self] in self?.changed() })
    // The checks that an Apply and the fixes of a submission share.
    private lazy var applyChecks = ApplyChecks(
        store: store, github: github, repos: repos, writes: writes,
        viewer: { [weak self] in self?.answer()?.viewer },
        lacksWorkflowScope: { [weak self] in self?.lacksWorkflowScope() ?? false },
        readScopes: { [weak self] in await self?.readScopes() },
        answered: { [weak self] in self?.answeredThreads($0) ?? [] },
        eventLine: { [weak self] in self?.eventLine($0) },
        changed: { [weak self] in self?.changed() })
    // The Applies of the user's proposals (applyProposals, in ProposalApply.swift).
    private(set) lazy var proposals = ProposalApply(
        store: store, repos: repos, writes: writes, checks: applyChecks,
        board: { [weak self] in self?.board }, now: now,
        signed: { [weak self] in self?.config.signedCommits ?? false },
        changed: { [weak self] in self?.changed() })
    // The fixes of a submission (FixWork.swift).
    private(set) lazy var draftFixes = DraftFixes(
        store: store, github: github, repos: repos, writes: writes, checks: applyChecks, now: now,
        signed: { [weak self] in self?.config.signedCommits ?? false },
        changed: { [weak self] in self?.changed() })
    // The queue runs the round of each job (run).
    package private(set) lazy var queue: ReviewQueue = {
        let queue = ReviewQueue(maxSessions: config.maxSessions) { [weak self] job in
            await self?.run(job)
        }
        queue.isReady = { [weak self] in self?.isReady($0) ?? false }
        queue.isHeldUp = { [weak self] in self?.isHeldUp($0) ?? false }
        queue.heldUpChanged = { [weak self] in self?.changed() }
        return queue
    }()

    // What runs on a PR beside its rounds.
    private(set) lazy var sideWork = PRSideWork(
        changed: { [weak self] in self?.queue.updateHeldUp() },
        ended: { [weak self] in self?.sideWorkEnded($0, on: $1) })

    // The last good poll: the viewer and the PRs. A round waits for the first one.
    package var answer: @MainActor () -> PollAnswer? = { nil }
    // The state changed: the rows build again.
    package var changed: @MainActor () -> Void = {}
    // A round ended: a poll runs at once, so the row shows the result of GitHub.
    package var ended: @MainActor () -> Void = {}
    package var notify: @MainActor (ReviewsNotice) -> Void = { _ in }
    // A line for the Event log: the reason of git or of GitHub for a write that stopped.
    package var eventLine: @MainActor (String) -> Void = { _ in }
    // The Event log's records of the rounds that failed, and that one worked again.
    package var log: LogWriter = .none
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
    // The PRs whose last update of the findings didn't work, until you ask again, and why. The
    // findings are as they were.
    private var failedUpdates: [PRKey: String] = [:]
    // The clock of the wait between two GitHub writes.
    private let clock: any Clock<Duration>
    let turns: PRTurns
    // The time since the start on clock, for the wait after a failed full read.
    let timeline: Timeline
    // The time of the last request round of each PR that failed before it chose its items, so
    // nothing holds them: no clone, or no full read. The poll waits after it before it queues the
    // PR again (waitsAfterEarlyFailure).
    var earlyFailures: [PRKey: Duration] = [:]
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
    var quietPairs: [PRKey: (pair: ConflictPair, at: Duration)] = [:]
    // The head and the failed job IDs of the poll of each PR whose last CI round ended with no
    // text, and the time of that end. The poll waits WorkRule.readRetry after it
    // (waitsAfterQuietCI).
    var quietCI: [PRKey: (head: CommitID, key: [JobID], at: Duration)] = [:]
    // The finished fix of each PR that git couldn't read, and how many polls have tried it again
    // (retryUnreadFixes).
    var unreadFixes: [PRKey: (fix: CommitID, count: Int)] = [:]
    private(set) var config: ReviewsConfig
    // Remove all clones while it runs (removeAll). Its result is the failure of the removal of
    // the folders.
    private var removal: Task<String?, Never>?
    // True after stop(): a poll starts no drop and no own request.
    private(set) var stopped = false
    // The files that the last question of Discard changes named, as they were then.
    var discardAsked: [PRKey: [String: PathStamp]] = [:]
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
        now: @escaping () -> Date, clock: any Clock<Duration> = ContinuousClock(),
        turns: PRTurns = PRTurns()
    ) {
        self.turns = turns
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
        repos.saved.eventLine = { [weak self] in self?.eventLine($0) }
        sessions.addedFolders = config.folders
    }

    // MARK: - Start and stop

    // Take the rounds of the state: a posting review round fails, a posting request round sends
    // the rest of its writes, a preparing round goes back to the queue (or fails when the user
    // stopped it), and a running round waits for its session. A request round that fails holds its
    // items. A conflict round that runs goes on in its job, which also ends a round that the user
    // stopped; its failures go to its conflict mark. A posting merge or CI fix is looked for on
    // the branch and never pushed again by itself: one that isn't there is kept for a click. A CI
    // round never writes lastError: a posting re-run is never sent again and its head gets the
    // question that sends the user to GitHub, a running round waits for its session, a stopped
    // round gets the stop question on its head, and a preparing round goes back to the queue with
    // the job key of its head cleared (it never got its turn). Then queue each entry of the file,
    // oldest first.
    package func start() {
        // The end of a turn of a request session: an own request of the user can go now.
        sessions.requestFree = { [weak self] pr in self?.checkOwnRequest(pr) }
        sessions.start()
        repos.saved.carryOn()
        var resumed: [QueuedJob] = []
        var cutOff: [PRKey] = []
        let time = now()
        store.change { state in
            for (pr, prState) in state.prs {
                guard let round = prState.round else { continue }
                // An update that didn't get to ask, or that you stopped, only leaves the findings
                // as they were. You can ask for it again.
                if round.updates != nil, round.phase == .preparing || round.stoppedByUser {
                    state.prs[pr]?.round = nil
                    if !round.stoppedByUser { failedUpdates[pr] = "" }
                    continue
                }
                var next = prState
                let kind = round.kind
                // A request round that fails holds its items and spends its click.
                func failed(_ failure: RoundFailure) {
                    next.round = nil
                    next.fail(failure, kind)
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
                        state.queue.append(
                            QueueEntry(pr: pr, kind: kind, at: round.at, isFull: round.isFull))
                    }
                }
                switch (kind, round.phase) {
                case (.ci, _):
                    switch next.takeOverCI(round, at: time) {
                    case .over: break
                    case .startsAgain: requeue()
                    case .goesOn:
                        resumed.append(QueuedJob(pr: pr, kind: kind, since: round.at))
                    }
                case (.conflict, _):
                    switch next.takeOverConflict(round) {
                    case .over: break
                    case .startsAgain: requeue()
                    case .goesOn:
                        resumed.append(QueuedJob(pr: pr, kind: kind, since: round.at))
                    }
                case (.request, .posting):
                    resumed.append(QueuedJob(pr: pr, kind: kind, since: round.at))
                case (_, .posting):
                    failed(.closedWhilePosting)
                    cutOff.append(pr)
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
        // Only a review gets here in posting.
        for pr in cutOff {
            logFailure(RoundFailure.closedWhilePosting.record(for: pr, kind: .review))
        }
        for var job in resumed {
            job.rank = .goesOn
            queue.add(job)
        }
        for entry in store.state.queue { queue.add(job(of: entry)) }
    }

    // The job of an entry of the file, with the click that the state saved.
    private func job(of entry: QueueEntry) -> QueuedJob {
        let prState = store.state.prs[entry.pr]
        let trigger = entry.kind == .request ? Self.requestTrigger(prState) : nil
        let asked =
            switch entry.kind {
            // Only a click starts a review.
            case .review: true
            case .request: trigger != nil && trigger != .newWork
            case .conflict: prState?.resolveNow == true
            case .ci: prState?.ci?.question?.answer != nil || prState?.ci?.asked != nil
            }
        return QueuedJob(
            pr: entry.pr, kind: entry.kind, since: entry.at, trigger: trigger,
            rank: asked ? .asked : .automatic)
    }

    // Watch GitHub off, or the quit: each round stops at its next step, and the state keeps it.
    // waitForEnd() waits for the end of the rounds.
    package func stop() {
        stopped = true
        queue.stop()
        sideWork.stop()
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
        for check in jobEndChecks.values { await check.value }
        await sideWork.waitForEnd()
        _ = await removal?.value
        await sessions.waitForEnd()
    }

    // The PRs whose session Remove all clones couldn't stop with proof. The agent may still write
    // there, so the removal of the folders leaves their copies alone.
    package private(set) var unstopped: Set<PRKey> = []

    // True while Remove all clones runs.
    var removing: Bool { removal != nil }

    // New settings: the count of the sessions, the models and the automatic rounds.
    package func apply(_ new: ReviewsConfig) {
        config = new
        sessions.addedFolders = new.folders
        queue.setMax(new.maxSessions)
    }

    // A good poll: the rounds that waited for the viewer can start, the review work of each PR
    // whose request went goes, the work of each PR of the user that merged goes (dropIfClosed has
    // the rule for one that closed), each PR of the user with new work gets a request round while
    // the automatic rounds are on, each PR of the user with conflicts gets a conflict round while
    // the automatic conflict rounds are on, and each PR of the user with a new failure of GitHub
    // Actions gets a CI round while the CI work is on. The marks in doubt settle first
    // (queueConflicts), and a queued entry of the PR stops the CI rule. Only a complete answer
    // shows that a request went or a PR closed. After any other, only a merge ends the work of a
    // PR that isn't listed, by a read of its own, or one search that always fails would keep every
    // finished copy. An Apply that a quit cut off goes on first (checkApplies), before the queue
    // starts any round of the PR.
    // Last, each PR of the user reads the texts of its ticket proposals that still need them.
    package func afterPoll(_ poll: PollAnswer) {
        guard !removing, !stopped else { return }
        checkApplies(poll)
        queue.wake()
        repos.saved.lookAgain()
        clearLeftOut(poll)
        dropGone(poll, mine: false, isWhole: !poll.toReviewCut && poll.errors.isEmpty)
        dropGone(poll, mine: true, isWhole: !poll.mineCut && poll.errors.isEmpty)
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
    // of the For review PRs, or the work of the PRs of the user (mine: the request, conflict and
    // CI rounds, which share the request session of the PR). isWhole: the poll lists every open
    // one, so a PR that isn't there has gone. Else only one that merged goes.
    private func dropGone(_ poll: PollAnswer, mine: Bool, isWhole: Bool) {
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
        for pr in keys where !open.contains(pr) {
            // Its request still has its mark, so nothing shows that it went (recordPoll).
            if !mine, isWhole, state.requests[pr] != nil { continue }
            // A review copy that stayed gets its next look after the same wait as one of the user.
            if !mine, let last = leftOutReads[pr], timeline.now() - last < WorkRule.readRetry {
                continue
            }
            // A round that posts, an own request or an Apply ends its writes first. The next poll
            // drops the PR.
            if Self.endsItself(state.prs[pr]?.round) || sideWork.isBusy(pr) { continue }
            if mine {
                // The search can leave out an open PR. The drop first reads the state of the PR.
                sideWork.start(.cleanUp, on: pr) {
                    await self.dropIfClosed(pr, onlyMerged: !isWhole)
                }
            } else if !isWhole {
                sideWork.start(.cleanUp, on: pr) { await self.dropIfMerged(pr) }
            } else if let job = queue.runningJob(of: pr) {
                if !job.kind.isMine { halt(pr, .requestGone) }
            } else {
                queue.cancel(pr)
                clearReviewClick(pr)
                // A Review clicked during the drop starts at its end.
                sideWork.start(.cleanUp, on: pr) { await self.drop(pr) }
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
    // onlyMerged: the poll didn't list every PR, so this one may just be missing from it, and
    // nothing but a merge does anything.
    private func dropIfClosed(_ pr: PRKey, onlyMerged: Bool) async {
        let kept = store.state.prs[pr]?.keptSince
        let last = leftOutReads[pr].map { timeline.now() - $0 }
        guard AwayRule.reads(since: last, keptOnlyCards: kept != nil) else { return }
        let lifecycle: PRLifecycle?
        do throws(GitHubError) {
            lifecycle = try await RequestQueries.stateOrGone(pr, client: github)
        } catch {
            Self.logger.notice(
                """
                Bifrost could not read the state of \(pr.text, privacy: .private): \
                \(error.message, privacy: .private). It keeps it.
                """)
            // The poll after this one can well be the same, with the same PRs missing.
            if onlyMerged { leftOutReads[pr] = timeline.now() }
            return
        }
        guard !removing, !stopped, !Task.isCancelled else { return }
        // A poll that ended during the read lists the PR again, so this answer can be old.
        if listedMine.contains(pr) { return }
        leftOutReads[pr] = timeline.now()
        if onlyMerged, lifecycle != .merged { return }
        let stops = AwayRule.stops(lifecycle)
        let since = lifecycle == .merged ? now() : kept ?? noteLeftOut(pr)
        // A round that posts, an own request or an Apply ends its writes first. This is a clean-up
        // itself.
        if Self.endsItself(store.state.prs[pr]?.round) || sideWork.isBusy(pr, except: [.cleanUp]) {
            leftOutReads[pr] = nil
            return
        }
        if let job = queue.runningJob(of: pr) {
            // Any other PR keeps its round: a read after the round ends does the drop.
            if let stops {
                if job.kind.isMine { halt(pr, stops) }
                leftOutReads[pr] = nil
            }
            return
        }
        // A queued round would only find the PR closed, and drop writes that could still go after
        // a reopen.
        if stops != nil, store.state.queue.contains(where: { $0.pr == pr && $0.kind.isMine }) {
            await dropQueued(pr)
        }
        // A person works in the session: the next read looks again.
        if sessions.requestInUse(pr) { return }
        // One PR after another, so many copies that stay don't all run git at the same time.
        await looks.run { [weak self] in
            await self?.dropAway(pr, lifecycle, since: since, kept: kept != nil)
        }
    }

    // The poll didn't list every review request, and this PR isn't there. Its request may well
    // still be open, so only a merge ends its review work.
    private func dropIfMerged(_ pr: PRKey) async {
        let lifecycle = try? await RequestQueries.stateOrGone(pr, client: github)
        guard !removing, !stopped, !Task.isCancelled else { return }
        leftOutReads[pr] = timeline.now()
        guard lifecycle == .merged else { return }
        if let job = queue.runningJob(of: pr) {
            if !job.kind.isMine { halt(pr, .requestGone) }
            return
        }
        queue.cancel(pr)
        clearReviewClick(pr)
        await drop(pr)
    }

    private func dropAway(
        _ pr: PRKey, _ lifecycle: PRLifecycle?, since: Date, kept: Bool
    ) async {
        let away = now().timeIntervalSince(since)
        switch AwayRule.step(lifecycle, away: away, keptOnlyCards: kept) {
        case .wait: break
        case .merged: await dropMerged(pr)
        case .copy: await leftOutDrop(pr, lifecycle, since: since)
        case .oldCards: await dropOldCards(pr, lifecycle)
        }
    }

    // True for a round that nothing may stop halfway: it posts, or it's a CI round that has made
    // its fix. That one reads the PR before it pushes, so it finds out by itself that the PR merged
    // or closed, and keeps or drops the fix.
    private static func endsItself(_ round: ActiveRound?) -> Bool {
        round?.phase == .posting || (round?.kind == .ci && round?.fixSHA != nil)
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
        // Its place is free. A copy with something in it is with the saved ones.
        case gone
        // It couldn't leave its place ("because ...").
        case stays(String)
        // The session needs it, or a stop has no proof: the next read looks again.
        case later
    }

    // Bifrost is finished with the copy of a PR. The session stops with proof first, then the copy
    // leaves its place (SavedCopies), and the chat goes last. With a session of the user's in the
    // copy nothing stops and nothing moves (PRSessions.isUsersPlace). The list of the sessions is
    // read before the stop, right before the move, and once more when nothing can start in the copy
    // any more, so a message that you type in between keeps the chat. away: false when the PR came
    // back during the waits.
    private func endCopy(
        _ pr: PRKey, _ kind: PRSessionKind = .request,
        while away: @escaping @MainActor @Sendable () -> Bool
    ) async -> CopyEnd {
        guard sessions.knowsStopped else { return .later }
        let worktree = repos.layout.worktree(pr.repo, number: pr.number)
        if await sessions.isUsersPlace(pr, worktree) {
            return .stays("because you have a session in it")
        }
        guard await !sessions.inUseNow(pr, kind), away(), await sessions.end(pr, kind)
        else { return .later }
        let sessions = sessions
        let aside = await repos.saved.setAside(pr, withInput: true) {
            if await sessions.inUseNow(pr, kind) { return false }
            if await sessions.isUsersPlace(pr, worktree) { return false }
            return away()
        }
        switch aside {
        case .inUse: return .later
        case .stays(let why): return .stays(why)
        case .free: break
        }
        guard await !sessions.inUseNow(pr, kind) else { return .later }
        await sessions.remove(pr, kind)
        return .gone
    }

    // The PR of the user merged: its cards and held changes go, and so does its copy.
    private func dropMerged(_ pr: PRKey) async {
        let proposals = proposalCount(pr)
        switch await endCopy(pr, while: { true }) {
        case .later: return
        case .stays(let why):
            await dropCards(pr)
            noteLeftOut(pr)
            noteKeptCopy(pr, .merged, why: why)
        case .gone: await dropRequest(pr)
        }
        if proposals > 0 { eventLine(Self.goneLine(pr, .merged, proposals: proposals)) }
    }

    // The PR of the user stayed away for WorkRule.leftOutLimit. Its copy goes, and the cards stay
    // (dropCopy). A PR that's still open isn't finished, only missing from the search, so a copy
    // with work in it stays in its place, and one line of the Event log says so one time. The cards
    // of a closed or missing PR, and the replies that a round never sent, go after
    // WorkRule.keptLimit.
    private func leftOutDrop(_ pr: PRKey, _ lifecycle: PRLifecycle?, since: Date) async {
        let away = now().timeIntervalSince(since)
        if AwayRule.losesCards(store.state.prs[pr], lifecycle, away: away) {
            await dropOldCards(pr, lifecycle)
        }
        if lifecycle != .open, AwayRule.hasUnsentReplies(store.state.prs[pr]) { return }
        if lifecycle == .open {
            let hasWork = await repos.copies.hasWork(pr)
            guard store.state.prs[pr]?.leftOutSince == since else { return }
            guard !hasWork, store.state.prs[pr]?.outbox == nil else {
                noteKeptCopy(pr, .open, why: "because it has changes that aren't on GitHub")
                return
            }
        }
        // A poll that listed the PR again during the waits ended its time.
        let end = await endCopy(pr) { [store] in store.state.prs[pr]?.leftOutSince == since }
        guard store.state.prs[pr]?.leftOutSince == since else { return }
        switch end {
        case .later: return
        case .stays(let why): noteKeptCopy(pr, lifecycle, why: why)
        case .gone:
            queue.cancel(pr)
            await dropCopy(pr)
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

    // One line of the Event log for each time that the PR goes away and its copy stays.
    private func noteKeptCopy(_ pr: PRKey, _ lifecycle: PRLifecycle?, why: String) {
        guard store.state.prs[pr]?.leftOutNoted != true else { return }
        store.change { state in state.prs[pr]?.leftOutNoted = true }
        let went = Self.whereItWent(pr, lifecycle, after: WorkRule.leftOutLimit)
        eventLine("Reviews: \(went). Bifrost kept its copy where it is, \(why).")
    }

    // What went, in one line. A copy that's gone had nothing in it, so nobody needs to know.
    private static func goneLine(
        _ pr: PRKey, _ lifecycle: PRLifecycle?, after limit: Duration = WorkRule.leftOutLimit,
        proposals: Int
    ) -> String {
        "Reviews: \(whereItWent(pr, lifecycle, after: limit)), so Bifrost deleted "
            + (proposals == 1 ? "1 proposal." : "\(proposals) proposals.")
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
    // goes too, and its items wait in held. A posting round that nothing runs, as Bifrost has just
    // started, goes like any other, and the rest of its writes wait for Try again.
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
        queue.dropWaiting()
        // An own request or an Apply ends its writes first, as a posting round does, and a
        // discard and a drop end.
        await sideWork.waitForEnd()
        let running = queue.running
        for pr in running where store.state.prs[pr]?.round?.phase != .posting {
            halt(pr, .clonesRemoved)
        }
        for pr in running { await queue.task(of: pr)?.value }
        unstopped = []
        for (pr, prState) in store.state.prs {
            for (kind, ref) in [
                (PRSessionKind.review, prState.reviewSession), (.request, prState.requestSession),
            ] where ref != nil {
                if await sessions.end(pr, kind) {
                    await sessions.remove(pr, kind)
                } else {
                    unstopped.insert(pr)
                }
            }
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
                // The items of an Apply keep their proposals, which go out of date at their next
                // Apply now that the clone is gone.
                if let outbox = prState.outbox, outbox.posts.contains(where: Self.needsClone) {
                    state.prs[pr]?.dropOutbox(now: time, hold: !outbox.applying)
                }
                guard let round = prState.round else { continue }
                state.prs[pr]?.round = nil
                switch round.kind {
                case .request where round.phase == .posting:
                    // Its outcome is saved, so each item has its place already.
                    if state.prs[pr]?.outbox != nil {
                        state.prs[pr]?.fail(.endFailed, .request)
                    }
                case .request: state.prs[pr]?.hold(Self.ordered(round.items))
                case .conflict:
                    state.prs[pr]?.resolveNow = false
                    state.prs[pr]?.conflict = ConflictRule.withoutWorking(prState.conflict)
                case .ci:
                    state.prs[pr]?.ci = CIRule.untriedKey(prState.ci, head: round.headSHA)
                case .review: break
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
    // no entry. A PR with a failed check that has to pass gets no review. isFull: Full re-review,
    // which reads everything again.
    package func review(_ pr: PRKey, isFull: Bool = false) async {
        guard !removing, let polled = answer()?.toReview.first(where: { $0.key == pr }),
            !polled.checksStopReview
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
            state.queue.append(QueueEntry(pr: pr, kind: .review, at: time, isFull: isFull))
        }
        changed()
        queue.add(QueuedJob(pr: pr, kind: .review, since: time, rank: .asked))
    }

    // How the findings of the PR's last review stand, while its session is there to ask for them
    // again. nil: there's nothing to update.
    package func findingsUpdate(of pr: PRKey) -> FindingsUpdate? {
        guard let (run, row) = updatable(pr) else { return nil }
        let (failure, held) = (failedUpdates[pr], whyNoUpdate(pr, row))
        return FindingsUpdate(
            canStart: held == nil, hasTalked: run.hasTalked(row), hasFailed: failure != nil,
            why: held ?? failure.flatMap { $0.isEmpty ? nil : $0 }, change: run.change,
            readAt: run.readAt)
    }

    private func whyNoUpdate(_ pr: PRKey, _ session: SessionRow) -> String? {
        if !PRSessions.isFree(session) { return "Huginn is busy." }
        guard queue.runningJob(of: pr) == nil, !isHeldUp(pr) else {
            return "Another action is running on this pull request."
        }
        return nil
    }

    // The run of the PR's last review and the session that wrote it, while nothing else goes on.
    private func updatable(_ pr: PRKey) -> (run: ReviewRun, session: SessionRow)? {
        let state = store.state
        guard !removing, !stopped, let prState = state.prs[pr], prState.round == nil,
            !state.queue.contains(where: { $0.pr == pr }), let run = sessions.runToUpdate(pr),
            let row = session(of: pr)
        else { return nil }
        return (run, row)
    }

    // Update findings: ask the session of the review for them again. It takes no slot of its own,
    // as that session is running already.
    package func updateFindings(_ pr: PRKey) async {
        guard let (run, row) = updatable(pr), whyNoUpdate(pr, row) == nil else {
            // The box says why (findingsUpdate).
            return changed()
        }
        let time = now()
        failedUpdates[pr] = nil
        await store.update { state in
            guard state.prs[pr]?.round == nil else { return }
            state.prs[pr]?.round = ActiveRound(
                phase: .preparing, startedAt: time, at: time, headSHA: run.commit,
                baseSHA: run.base?.mergeBases.first, shortID: row.shortId,
                sessionID: SessionID(row.sessionId), kind: .review, base: run.base,
                updates: run.id)
        }
        changed()
        queue.add(QueuedJob(pr: pr, kind: .review, since: time, rank: .goesOn))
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
    // PR stop and stay, so the user can open their chat. An answer or a Revise from during the
    // round is a click of its own, so its round starts once the sessions have stopped. Cancel is
    // there for that one. An update of the findings only stops its turn, so you can ask again.
    package func stopSession(_ pr: PRKey) async {
        let later = queue.waitingJobs(of: pr)
        let round = store.state.prs[pr]?.round
        if let round, round.phase != .posting {
            await store.update { $0.prs[pr]?.round?.stoppedByUser = true }
            if queue.runningJob(of: pr) != nil { halt(pr, .userStop) }
        }
        if let round, round.updates != nil {
            if round.phase == .running, let id = round.sessionID?.text {
                await sessions.interrupt(id: id, byUser: true)
            }
        } else {
            await sessions.stop(pr, .review, byUser: true)
        }
        await sessions.stop(pr, .request, byUser: true)
        // One that was cancelled by now stays out. The queue holds the others until the stopped
        // round has ended.
        for job in later
        where store.state.queue.contains(where: { $0.pr == pr && $0.kind == job.kind }) {
            queue.add(job)
        }
    }

    // The session row of the review of the PR while it is not parked: the user can open its chat.
    package func session(of pr: PRKey) -> SessionRow? {
        sessions.row(pr, .review)
    }

    // MARK: - The queue

    // A job can start after the first poll, while its repository needs no trust step and no own
    // request, Apply, discard or drop of its PR runs.
    private func isReady(_ job: QueuedJob) -> Bool {
        guard answer() != nil, !removing, !isHeldUp(job.pr) else { return false }
        // A round that runs or posts after a restart can always go on.
        switch store.state.prs[job.pr]?.round?.phase {
        case .running?, .posting?: return true
        default: break
        }
        let repo = job.pr.repo
        return !setup.clones.needsTrust.contains(repo) || setup.hasOneStart(repo)
    }

    // True while your own request, an Apply, a discard or a drop runs on the PR: each round of it
    // waits, and its row says so (RowText.queued).
    private func isHeldUp(_ pr: PRKey) -> Bool { sideWork.isBusy(pr) }

    // A job of the PR that waited for it can start now. Your own request or an Apply that left its
    // writes may have begun a push after the click of that job, so the click says nothing about
    // sending it again. The cards of an Apply stop spinning.
    private func sideWorkEnded(_ kind: SideWork, on pr: PRKey) {
        switch kind {
        case .ownRequest, .apply:
            if store.state.prs[pr]?.outbox != nil { queue.forgetClick(of: pr) }
        case .discard, .cleanUp: break
        }
        if kind == .apply { changed() }
        queue.wake()
    }

    // A job that went on with a round of the state could have taken the place of the PR's entry
    // of the same kind in the file, since the queue keeps one job of each and the start adds the
    // round's job first. So once that round ended, an entry that's still there gets its job back,
    // with the click the state saved, and it starts after this one.
    private func requeueEntry(_ pr: PRKey, kind: PRSessionKind) {
        guard let entry = store.state.queue.first(where: { $0.pr == pr && $0.kind == kind })
        else { return }
        queue.add(job(of: entry))
    }

    // The round of a job of the queue. At the end of a job on a PR of the user, an own request
    // file of the user that waits (for example one that ran in the turn of a request round) can
    // go: the check runs in a new task, after the queue frees the PR, and starts an own request
    // only when the file is there.
    private func run(_ job: QueuedJob) async {
        let pr = job.pr
        defer {
            if job.kind.isMine {
                sessions.roundEnded()
                checkAtJobEnd(pr)
            }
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
            case (.review, .preparing) where saved.updates != nil:
                let round = makeRound(pr)
                await settle(job, round) { () async throws(ReviewRound.Stop) in
                    try await round.update(saved)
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
        if answer()?.toReview.first(where: { $0.key == pr })?.checksStopReview == true {
            // The click no longer counts as an act, and the row says why nothing started.
            await store.update { state in
                state.queue.removeAll { $0.pr == pr && $0.kind == .review }
                state.prs[pr]?.actedAt = nil
                state.prs[pr]?.fail(.ciFailing, .review)
            }
            changed()
            return
        }
        let time = now()
        await store.update { state in
            let isFull = state.queue.contains { $0.pr == pr && $0.kind == .review && $0.isFull }
            state.queue.removeAll { $0.pr == pr && $0.kind == .review }
            var prState = state.prs[pr] ?? PRState()
            prState.round = ActiveRound(
                phase: .preparing, startedAt: time, at: job.since, kind: .review)
            prState.round?.isFull = isFull
            state.prs[pr] = prState
        }
        // The user acts on the request again, so a review result that Bifrost keeps for the PR
        // ends.
        reviewStarted(pr)
        failedUpdates[pr] = nil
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
            changed: { [weak self] in self?.changed() },
            waits: { [weak self] in self?.queue.setWaits(pr, $0) },
            asked: { [weak self] in self?.notify(.reviewAsks(pr)) })
    }

    // Run the steps of the review round, then end it by how they stopped: a good end notifies
    // once and polls at once, and a failure shows its reason.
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
            log.worked(.round(.review, pr))
            ended()
        } catch {
            // A cancel stops the round, whatever the step that saw it gave.
            let stop: ReviewRound.Stop = Task.isCancelled ? .halted : error
            switch stop {
            case .failed(let failure):
                await fail(pr, failure)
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
        let isUpdate = store.state.prs[pr]?.round?.updates != nil
        var record = failure.record(for: pr, kind: .review)
        if isUpdate {
            // The review is still good, so nothing on its row changes.
            record?.text = "Updating the findings of \(pr.text) failed."
            record?.next = nil
            if failure != .stopped {
                failedUpdates[pr] = failure.whyNotUpdated ?? record?.why ?? ""
            }
        }
        logFailure(record)
        await store.update { state in
            state.prs[pr]?.round = nil
            if !isUpdate { state.prs[pr]?.fail(failure, .review) }
        }
        changed()
    }

    // Why a round failed, as a record in the Event log. The system log has it as well, as private
    // text.
    func logFailure(_ record: LogRecord?) {
        guard let record else { return }
        let line = [record.text, record.why, record.detail].compactMap { $0 }
            .joined(separator: " ")
        Self.logger.error("\(TokenMask.mask(line, token: nil), privacy: .private)")
        log.record(record)
    }

    // The clone needs the trust of the user: the job goes back to the queue with its first time,
    // and waits until the repository is trusted. Its conflict counts as not tried, for a Cancel.
    func waitForTrust(_ job: QueuedJob, refused: Bool) async {
        await store.update { state in
            let isFull = state.prs[job.pr]?.round?.isFull ?? false
            state.prs[job.pr]?.round = nil
            if job.kind == .conflict {
                let mark = state.prs[job.pr]?.conflict
                state.prs[job.pr]?.conflict = ConflictRule.withoutWorking(mark)
            }
            if !state.queue.contains(where: { $0.pr == job.pr && $0.kind == job.kind }) {
                state.queue.append(
                    QueueEntry(pr: job.pr, kind: job.kind, at: job.since, isFull: isFull))
                state.queue.sort { $0.at < $1.at }
            }
        }
        setup.waitsForTrust(job.pr.repo, refusedByClaude: refused)
        changed()
        // Its round is over, so it takes a slot like any other when it starts again.
        var job = job
        job.rank = max(job.rank, .asked)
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
            await failRequest(pr, .stopped, hold: items, early: items.isEmpty)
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
                prState.ci = CIRule.stopped(prState.ci, head: round?.headSHA, at: time)
                state.prs[pr] = prState
            }
            changed()
        case (.requestGone?, .review):
            // The agent still works, so it stops first. Without proof of that, the list still
            // shows the session, and the drop keeps the copy.
            clearReviewClick(pr)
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
                    state.prs[pr]?.conflict = ConflictRule.withoutWorking(mark)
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
    // round made stays (WorkingCopies.resetIfKnown), such as one a person made in the turn.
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
                await repos.copies.resetIfKnown(pr)
            }
        case .conflict:
            if let head = round?.headSHA ?? ConflictRule.working(prState?.conflict)?.head {
                await repos.copies.resetIfKnown(pr, to: head)
            }
        case .ci:
            if round?.sessionID != nil, let head = round?.headSHA {
                await repos.copies.resetIfKnown(pr, to: head)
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
        repos.copies.forgetLeftovers(pr)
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
                prState.ci = CIRule.untriedKey(prState.ci, head: prState.round?.headSHA)
            }
            prState.conflict = ConflictRule.withoutWorking(prState.conflict)
            prState.clearClicks()
            if prState.round?.kind.isMine == true { prState.round = nil }
            state.prs[pr] = prState
        }
        changed()
    }

    // The request of the PR went, so the click on Review that it had goes too. That's before the
    // drop awaits anything: a click that comes during the drop is for the request that came back.
    private func clearReviewClick(_ pr: PRKey) {
        store.change { state in
            state.queue.removeAll { $0.pr == pr && $0.kind == .review }
            state.prs[pr]?.actedAt = nil
        }
    }

    // The request of the PR went: its review fields go, and so do its copy and its review session
    // (endCopy). Its click went before (clearReviewClick). Nothing posts. A copy that couldn't
    // leave its place keeps its session, and a later poll looks at it again.
    private func drop(_ pr: PRKey) async {
        var kept: String?
        var keeps = false
        switch await endCopy(pr, .review, while: { true }) {
        case .later: keeps = true
        case .stays(let why): (keeps, kept) = (true, why)
        case .gone: break
        }
        leftOutReads[pr] = keeps ? timeline.now() : nil
        if let kept, store.state.prs[pr]?.leftOutNoted != true {
            eventLine(
                "Reviews: \(pr.text) isn't waiting for your review any more. Bifrost kept its copy "
                    + "where it is, \(kept).")
        }
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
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
