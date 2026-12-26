// The services of Reviews while its store is open (docs/behaviour/reviews.md). ReviewsParts makes
// one at each open and lets go of it at the close.
//
// - init builds every service, and connect() ties them to the watcher and to each other, then
//   starts the rounds. ReviewsParts turns the polls on after that, so nothing misses the first one.
// - polled(_:) is the one place that says what happens after a good poll, and in which order.
// - The clones (docs/behaviour/reviews.md, "Clones and trust"): a RepoSetup clones the
//   repositories of each good poll and lists the ones that need trust. The rows read its clone
//   states, and each change of them builds the rows again. The trust panel reads the trust and
//   opens the trust runs through it.
// - The PR rounds (docs/behaviour/reviews.md, "Review rounds" and "Request rounds"): while the
//   app has claude, the registry and the session commands, ReviewRounds runs the rounds of the
//   queue in PR sessions. The rounds read the last good poll of the watcher (the viewer and the
//   PRs), drop the work of a request that went or of a PR of the user that closed, and queue the
//   request rounds of new work while the automatic rounds are on; a change of the state builds the
//   rows again, and the end of a round polls at once. A request session runs in the sandbox of
//   RequestSandbox, which refuses the secret paths of the home of the user (SessionParts.userHome).
//   The request rounds of a PR share one session: a later turn types its prompt through the session
//   input of the shell (input), which the rounds read at the time of each turn.
//   At the start of the rounds, a request round that was posting when Bifrost quit sends the rest
//   of its writes (RequestRound.resumePosting). The reason of git or of GitHub for a write that
//   stopped goes to the Event log (eventLine). A repository whose trust step ended wakes the queue
//   (RepoSetup.onTrusted). The rounds read the texts of ticket proposals through the board the app
//   gives the part (BoardTickets), and the rounds of each open get the same one.
// - What writes on a click (docs/behaviour/reviews.md, "Approve" and "Huginn's
//   proposals"): the Approve button approves through one ApproveFlow. It reads the viewer of the
//   last good poll, asks for a poll after a write, and sends the reason of GitHub to the Event log.
//   While the rounds run, the PR Workspace gets a ProposalsFlow for each PR, whose clicks go to the
//   rounds and whose cards read the board, the workflow scope the watcher knows and the held
//   commits in the PR's clone.
//   One ReviewWrites keeps the progress and the result of the approvals, and hears of the reviews
//   a submission sends. The watcher keeps the row of a PR with a progress (ReviewWrites.held) and
//   reads the reviews that GitHub confirmed (ReviewWrites.reviewedHere), and the end of a progress
//   builds the rows again. The start of a new review round of a PR ends its confirmed review
//   (ReviewWrites.forget). Each review that GitHub confirmed also gives its PR a Reviewed mark at
//   once (ReviewWrites.confirmedReview to ReviewsWatcher.noteReview).
import BifrostFoundation
import BifrostReviews
import BifrostSessions
import Foundation
import Observation

// What each open builds its services with. It stays the same for the run of the app.
struct ReviewsTools {
    let client: GitHubClient
    // The clones (nil: no clone work, for a test of the other parts), the PTYs of the trust
    // runs, and the home of the ~/.claude.json of the trust read.
    let repos: RepoStore?
    let ptys: PTYManager?
    let trustHome: URL?
    // The parts of the PR sessions. With none, no round runs.
    let sessions: SessionParts?
    // The board that ticket proposals edit, for the rounds. With none, no ticket text is read.
    let board: (any TicketBoard)?
    // Whether what you do in the review window goes to GitHub, and whether it pushes there.
    let sends: Bool
    let sendsFixes: Bool
    let clock: any Clock<Duration>
    let now: () -> Date
    // A line for the Event log: the reason of git or of GitHub for a write of a request round
    // that stopped.
    let eventLine: @MainActor (String) -> Void
    // The Event log's records of what went wrong.
    let records: LogWriter
}

@MainActor
final class OpenReviews {
    let store: ReviewsStore
    let watcher: ReviewsWatcher
    // nil when the app gave no clones.
    let setup: RepoSetup?
    // nil when the app gave nothing to start sessions with.
    let rounds: ReviewRounds?
    let approver: ApproveFlow
    let merger: MergeFlow
    let updater: BranchFlow
    let rerunner: RerunFlow
    let writes: ReviewWrites
    let submitter: Submitter
    let ownChanges: OwnChanges
    // The last run of the clones after a poll. A test waits for it.
    private(set) var setupTask: Task<Void, Never>?

    private let tools: ReviewsTools
    private var config: ReviewsConfig
    // nil when the app gave no clones.
    private let outside: OutsideReviews?
    // The follow of the clone states for the rows.
    private var clonesFollow: Task<Void, Never>?

    // running gives the rounds while Reviews is on. From a close on it gives nil, though the last
    // steps of the rounds can still run then. shown is the session that's up in the PR Workspace,
    // and input the text input of the sessions.
    init(
        _ tools: ReviewsTools, store: ReviewsStore, watcher: ReviewsWatcher,
        config: ReviewsConfig, running: @escaping @MainActor () -> ReviewRounds?,
        shown: SessionID?, input: @escaping @MainActor () -> (any PromptInput)?
    ) {
        self.tools = tools
        self.store = store
        self.watcher = watcher
        self.config = config
        let (client, repos, files) = (tools.client, tools.repos, store.files)
        let (clock, now, records) = (tools.clock, tools.now, tools.records)
        let refresh: @MainActor () -> Void = { [weak watcher] in watcher?.refresh() }
        let pause: @MainActor () async -> Void = {
            try? await clock.sleep(for: RoundWrites.postGap)
        }
        let setup: RepoSetup? =
            if let repos, let home = tools.trustHome {
                RepoSetup(
                    repos: repos, store: store, ptys: tools.ptys, home: home,
                    notify: { [weak watcher] in watcher?.notify($0) }, now: now)
            } else { nil }
        self.setup = setup
        let seen = repos.map { SeenCommits(git: $0.git) }
        seen?.tidy { files.mayHold($0) }
        let writes = ReviewWrites(
            files: files, clock: clock,
            progressEnded: { [weak watcher] in watcher?.refreshTimes() }, seen: seen)
        self.writes = writes
        approver = ApproveFlow(
            store: store, github: client, writes: writes,
            viewer: { [weak watcher] in watcher?.answer?.viewer }, ended: refresh, log: records)
        let turns = PRTurns()
        submitter = Submitter(
            sends: tools.sends, sendsFixes: tools.sendsFixes, files: files, github: client,
            writes: writes, turns: turns, target: { await repos?.git.target($0, since: $1) },
            pause: pause, ended: refresh, log: records, now: now)
        ownChanges = OwnChanges(
            sends: tools.sends, github: client, turns: turns, ended: refresh,
            eventLine: tools.eventLine, log: records, now: now)
        // Nothing merges while Bifrost works on the PR: the rounds know what runs, and with no
        // rounds the state is all there is.
        let works: @MainActor (PRKey) -> Bool = { [weak store] pr in
            guard let store else { return true }
            return running()?.isBusy(pr) ?? MergeRule.ownWorkWaits(pr, in: store.state)
        }
        let worksOrWrites: @MainActor (PRKey) -> Bool = { [weak writes] in
            works($0) || writes?.running.contains($0) ?? true
        }
        merger = MergeFlow(
            github: client, polls: { [weak watcher] in watcher?.polls ?? PollCount() },
            busy: works, ended: refresh, eventLine: tools.eventLine, log: records, turns: turns,
            now: now)
        updater = BranchFlow(
            sends: tools.sends, github: client, merger: merger, turns: turns,
            busy: worksOrWrites, ended: refresh, eventLine: tools.eventLine, log: records,
            now: now)
        // The trial build has one pull request that it writes to, and its jobs aren't in that.
        rerunner = RerunFlow(
            sends: tools.sendsFixes, github: client, turns: turns, busy: worksOrWrites,
            pause: pause, ended: refresh, eventLine: tools.eventLine, log: records, now: now)
        if let setup, let repos, let parts = tools.sessions {
            let sessions = PRSessions(
                store: store, registry: parts.registry, actions: parts.actions,
                claude: parts.claude, clock: clock, awake: parts.awake, now: now,
                testPrefix: parts.testPrefix, input: input)
            sessions.show(shown?.text)
            rounds = ReviewRounds(
                store: store, github: client, repos: repos, setup: setup, sessions: sessions,
                skills: parts.skills, userHome: parts.userHome, config: config, now: now,
                turns: turns)
        } else {
            rounds = nil
        }
        outside = repos.flatMap { repos in
            seen.map {
                OutsideReviews(
                    git: repos.git, files: files, seen: $0,
                    read: { pr, login in
                        try? await DraftQueries.ownReviews(pr, viewer: login, on: client)
                    })
            }
        }
        connect(running: running)
    }

    isolated deinit {
        clonesFollow?.cancel()
    }

    // MARK: - After a poll

    // What happens after each good poll, in this order. The steps with a task of their own only
    // start here, so all of them come after the ones that don't.
    private func polled(_ answer: PollAnswer) {
        let now = tools.now
        runSetup(answer)
        tools.repos?.clones.maintain()
        rounds?.afterPoll(answer)
        // Look again for each write that may have reached GitHub, as no poll can show it.
        Task { [weak submitter] in await submitter?.checkAll() }
        Task { [weak merger] in await merger?.check() }
        Task { [weak updater] in await updater?.check() }
        Task { [weak rerunner] in await rerunner?.check() }
        Task { [weak ownChanges] in await ownChanges?.check() }
        // The reviews you wrote on github.com go by what's saved, so they come before the tidy.
        outside?.polled(answer, now: now())
        store.tidy(now: now(), isGone: answer.isGone)
    }

    // Read the trust of the poll's repositories, and clone the ones where a round can start by
    // itself (RepoSetup.run), after the run before it.
    private func runSetup(_ answer: PollAnswer) {
        guard let setup else { return }
        let state = store.state
        let startsAlone =
            state.allowsAutoFix(config.autoFix)
            || state.allowsConflictFix(config.resolveConflicts)
            || state.allowsCIFix(config.fixCI)
        setupTask = Task { [ignore = config.ignore] in
            await setup.run(for: answer, ignoring: ignore, startsAlone: startsAlone)
        }
    }

    // MARK: - The links

    // Tie the services to the watcher and to each other, then start the rounds.
    private func connect(running: @escaping @MainActor () -> ReviewRounds?) {
        // The rows read the clone states, and each change of them builds the rows again.
        if let setup {
            watcher.clones = { [weak setup] in
                var clones = setup?.clones ?? CloneStates()
                clones.heldUp = running()?.queue.heldUp ?? []
                return clones
            }
            let changes = Observations { setup.clones }
            clonesFollow = Task { [weak watcher] in
                for await _ in changes { watcher?.refreshTimes() }
            }
        }
        watcher.held = { [weak writes] in writes?.held ?? [] }
        watcher.reviewedHere = { [weak writes] in writes?.reviewedHere($0) ?? [:] }
        writes.requested = { [weak watcher] pr in
            watcher?.answer?.toReview.first { $0.key == pr }
        }
        writes.confirmedReview = { [weak watcher] in watcher?.noteReview($0, $1) }
        if let rounds { start(rounds) }
        submitter.fixes = rounds
        if let outside {
            watcher.told = { outside.told($0) }
            outside.changed = { [weak watcher] in watcher?.reviewsRead() }
        }
        watcher.answered = { [weak self] in self?.polled($0) }
    }

    // The rounds with their links to the watcher, the setup, the review writes and the ticket
    // board. The start of a new review round ends the confirmed review of its PR.
    private func start(_ rounds: ReviewRounds) {
        rounds.answer = { [weak watcher] in watcher?.answer }
        rounds.changed = { [weak watcher] in watcher?.refreshTimes() }
        rounds.ended = { [weak watcher] in watcher?.refresh() }
        rounds.notify = { [weak watcher] in watcher?.notify($0) }
        rounds.eventLine = tools.eventLine
        rounds.log = tools.records
        rounds.reviewStarted = { [weak writes] in writes?.forget($0) }
        rounds.board = tools.board
        rounds.lacksWorkflowScope = { [weak watcher] in watcher?.lacksWorkflowScope ?? false }
        rounds.readScopes = { [weak watcher] in await watcher?.readScopesNow() }
        setup?.onTrusted = { [weak rounds] in rounds?.trusted($0) }
        rounds.start()
    }

    // MARK: - While it's open

    // New settings, for the watcher and the rounds.
    func apply(_ new: ReviewsConfig) {
        config = new
        watcher.apply(new)
        rounds?.apply(new)
    }

    // Remove all clones took them, so the set-up runs again at once with the last poll.
    func clonesWent() {
        setup?.forgetClones()
        if let answer = watcher.answer { runSetup(answer) }
    }

    // Stop the rounds, the watcher and the set-up at once. The end of a round can take most of the
    // time a quit has, so what you typed goes to the disk first.
    func stop() {
        clonesFollow?.cancel()
        store.files.writeNow()
        rounds?.stop()
        watcher.stop()
        setupTask?.cancel()
        setup?.stop()
    }

    // A new flow of the PR's proposals, or nil while the rounds don't run. Apply, the answers and
    // the reworks go to the rounds, the cards read the ticket board, the workflow scope of the gh
    // login and the threads the last poll shows resolved, a change card's patch comes from the PR's
    // clone, and an Apply on a card that has gone gets its line in the Event log.
    func proposalsFlow(for pr: PRKey) -> ProposalsFlow? {
        guard let rounds, let repos = tools.repos else { return nil }
        let (watcher, board) = (watcher, tools.board)
        let held = HeldChanges(git: repos.git)
        let links = ProposalsLinks(
            apply: { [weak rounds] in
                await rounds?.applyProposals(pr, items: $0, asking: $1, ended: $2) ?? [:]
            },
            rework: { [weak rounds] in await rounds?.rework(pr, item: $0, notes: $1) ?? false },
            redoTicket: { [weak rounds] in await rounds?.redoTicket(pr, item: $0) ?? false },
            answer: { [weak rounds] in await rounds?.answerQuestions(pr, $0) ?? false },
            answerCI: { [weak rounds] in await rounds?.answerCI(pr, $0) ?? false },
            ciQuestion: { [weak rounds] in rounds?.ciQuestion(of: pr) },
            applying: { [weak rounds] in rounds?.applying(pr) ?? [] },
            lacksWorkflowScope: { [weak watcher] in watcher?.lacksWorkflowScope ?? false },
            board: {
                guard let board else { return .none }
                return BoardFacts(name: board.name, wait: board.wait) { board.canEdit($0) }
            },
            patch: { await held.patch($0, pr: pr) },
            resolved: { [weak rounds] in rounds?.resolvedThreads(pr) ?? [] },
            answered: { [weak rounds] in rounds?.answeredThreads(pr) ?? [] },
            retryCI: { [weak rounds] in await rounds?.retryCI(pr) ?? false },
            eventLine: tools.eventLine)
        return ProposalsFlow(pr: pr, store: store, links: links)
    }
}
