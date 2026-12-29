// The Reviews part of the app (docs/behaviour/reviews.md, "The panel" and "Settings > Pull
// requests"): the store of the Reviews state, the GitHub client, the watcher and the consents of
// the automatic work on the PRs of the user. ShellReviews links the Reviews panel to them.
//
// - The part follows the Reviews settings (ReviewsConfig of the settings), from start() to
//   stop(). While Watch GitHub is on, it opens the store and makes the watcher with the result
//   of the open. A store that did not open gives a watcher that never polls, and storeProblem
//   holds the reason for the panel. A turn-off stops the watcher, which tells the health log
//   that Reviews stopped, and closes the store, so its lock is free. Each open waits for the end
//   of the open and the close before it, so two stores of one run never hold the lock together.
// - ReviewsConsents has the consents of the automatic work on the PRs of the user. At each open it
//   turns off each of these settings that's on with no consent in the store.
// - Remove all clones runs in the repo store while the store is open. With no open store, it takes
//   the lock of the Reviews folder for the removal, so it never deletes the clones of another copy
//   of Bifrost that runs Reviews.
// - The services of the open store are in OpenReviews, which builds them, ties them to the watcher
//   and says what happens after each poll. Remove all clones first stops the rounds, the queued
//   rounds and the PR sessions.
import BifrostFoundation
import BifrostLayout
import BifrostReviews
import BifrostReviewsUI
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Foundation
import Observation

extension ReviewsConfig {
    // The Reviews settings, the Row flash setting and the setting of the notifications, in the
    // types of the rules and the services. A bad entry of the ignore list is left out.
    package init(_ settings: Settings) {
        self.init(
            watch: settings.reviewsWatch, autoFix: settings.reviewsAutoFix,
            resolveConflicts: settings.reviewsResolveConflicts,
            pushMerges: settings.reviewsPushMerges, fixCI: settings.reviewsFixCI,
            teamRequests: settings.reviewsTeamRequests,
            signedCommits: settings.reviewsSignedCommits, aiCoAuthor: settings.reviewsAICoAuthor,
            rowFlash: settings.rowFlash,
            notifications: settings.notifications, maxSessions: settings.reviewsMaxSessions,
            pause: .seconds(settings.reviewsPauseMinutes * 60),
            pollInterval: .seconds(settings.reviewsPollMinutes * 60),
            requestModel: settings.reviewsRequestModel, reviewModel: settings.reviewsReviewModel,
            ignore: settings.reviewsIgnore.compactMap(IgnoreEntry.init),
            folders: settings.reviewsFolders)
    }
}

@MainActor
@Observable
package final class ReviewsParts {
    // The watcher while Watch GitHub is on and the open of the store ended, else nil.
    package var watcher: ReviewsWatcher? {
        switch phase {
        case .on(let open): open.watcher
        case .refused(_, let watcher): watcher
        case .off, .opening: nil
        }
    }
    // The open store, or nil.
    package var store: ReviewsStore? { open?.store }
    package var client: GitHubClient { tools.client }
    // Why the store did not open, while Watch GitHub is on.
    package var storeProblem: ReviewsStoreError? {
        if case .refused(let problem, _) = phase { problem } else { nil }
    }
    // What you said to the automatic work on your own pull requests.
    package let consents: ReviewsConsents
    // The clones of the polls and their trust, while the store is open.
    package var setup: RepoSetup? { open?.setup }
    // The review rounds, while the store is open and the part can start sessions.
    package var rounds: ReviewRounds? { open?.rounds }
    // The Approve button, while the store is open.
    package var approver: ApproveFlow? { open?.approver }
    // The Merge button, while the store is open.
    package var merger: MergeFlow? { open?.merger }
    // Update branch of the review window, while the store is open.
    package var updater: BranchFlow? { open?.updater }
    // Re-run failed of the review window, while the store is open.
    package var rerunner: RerunFlow? { open?.rerunner }
    // The progress and the result of the review writes of the rows, while the store is open.
    package var writes: ReviewWrites? { open?.writes }
    // What sends your draft from the review window.
    package var submitter: Submitter? { open?.submitter }
    // Ready for review, and Edit and Delete of a comment you've sent.
    package var ownChanges: OwnChanges? { open?.ownChanges }
    // What the review window reads of the pull request that's open in it, while the store is open.
    package var reader: OpenPRReader? {
        guard let store, let repos else { return nil }
        return OpenPRReader(github: client, repos: repos, files: store.files)
    }
    // The text input of the sessions. The shell owns it and sets it when it makes it. A turn of
    // a request round types its prompt through it (PRSessions.beginTurn).
    @ObservationIgnored package weak var input: (any PromptInput)?
    // A round resumed the session with this row ID, so the shell can bring back a chat of it that
    // ended with the stop (PRSessions.resumed).
    @ObservationIgnored package var sessionResumed: @MainActor (String) -> Void = { _ in }
    // The session that's up in the PR Workspace, which the idle stop leaves alone.
    @ObservationIgnored package var shownSession: SessionID? {
        didSet { rounds?.sessions.show(shownSession?.text) }
    }

    private enum Phase {
        case off
        // The open of the store with this number runs.
        case opening(Int)
        // The store did not open: the watcher never polls, and the panel shows why.
        case refused(ReviewsStoreError, ReviewsWatcher)
        case on(OpenReviews)
    }

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let layout: ReviewsLayout
    @ObservationIgnored private let notifier: any Notifier
    @ObservationIgnored private let health: HealthReporter
    @ObservationIgnored private let storeLog: any StoreLog
    @ObservationIgnored private let log: any ReviewsLog
    // What every open builds its services with.
    @ObservationIgnored private let tools: ReviewsTools
    @ObservationIgnored private let focused: @MainActor () -> Bool
    @ObservationIgnored private let refused: @MainActor () -> Void
    @ObservationIgnored private let clicked: @MainActor (ReviewsNotice) -> Void
    // Reviews stopped (a turn-off, a stop or the quit): the trust panel closes and its
    // claude ends.
    @ObservationIgnored private let closed: @MainActor () -> Void
    // The steps of the safe writes of the store. A test holds a save with them.
    @ObservationIgnored private let steps: WriteSteps
    // The clones, or nil when the app gave none.
    var repos: RepoStore? { tools.repos }
    // The home folder of the user that the rounds close, for the check of a folder in Settings.
    package var userHome: URL? { tools.sessions?.userHome }
    // The one worker of the opens and the closes of the store, the removals with no open store
    // and the edits of the settings. Each work starts after the work before it ended, so two
    // stores of one run never hold the lock together, and the quit waits for the last save.
    @ObservationIgnored private let lifecycle: SerialWork
    // The next look whether another copy of Bifrost has given its lock back.
    @ObservationIgnored private let lockTimer: TimerSlot
    // The last command of the panel on the rounds. A test waits for it.
    @ObservationIgnored package private(set) var commandTask: Task<Void, Never>?
    // The last run of the clones after a poll. A test waits for it.
    package var setupTask: Task<Void, Never>? { open?.setupTask }
    private var phase = Phase.off
    // The settings of the last change that the part took, or nil before start(). A test waits
    // for a change.
    @ObservationIgnored package private(set) var config: ReviewsConfig?
    @ObservationIgnored private var following: Task<Void, Never>?
    // The number of the last open. An open that ends after a newer open or a close is stale.
    @ObservationIgnored private var opens = 0

    // access is the way to GitHub (gh in the app). focused tells whether the window has the
    // focus, refused runs when macOS refuses a notification, and openPanel opens the Reviews
    // panel at a click on a notification. steps are the steps of the safe writes of the store.
    // repos makes the clones, ptys opens the trust runs, and trustHome holds the .claude.json
    // of the trust read. closed runs at each close of Reviews. eventLine adds a line to the Event
    // log, and records is for what went wrong. board is the ticket board of the rounds. readsOnly:
    // this build only reads GitHub, so nothing you do in the review window goes there. isTrial:
    // it's the trial build, where all of it goes but a push, and only to one PR (TrialWrites).
    package init(
        settings: SettingsStore, layout: ReviewsLayout, access: any GitHubAccess,
        notifier: any Notifier, health: HealthReporter, storeLog: any StoreLog,
        log: any ReviewsLog, clock: any Clock<Duration>, now: @escaping () -> Date,
        focused: @escaping @MainActor () -> Bool, refused: @escaping @MainActor () -> Void,
        clicked: @escaping @MainActor (ReviewsNotice) -> Void, steps: WriteSteps = .system,
        repos: RepoStore? = nil, readsOnly: Bool = false, isTrial: Bool = false,
        ptys: PTYManager? = nil, trustHome: URL? = nil,
        sessions: SessionParts? = nil, closed: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in },
        records: LogWriter = .none,
        board: (any TicketBoard)? = nil
    ) {
        self.settings = settings
        self.layout = layout
        lifecycle = SerialWork()
        lockTimer = TimerSlot(clock: clock)
        consents = ReviewsConsents(
            settings: settings, edits: lifecycle, now: now, eventLine: eventLine)
        tools = ReviewsTools(
            client: GitHubClient(access: access), repos: repos, ptys: ptys, trustHome: trustHome,
            sessions: sessions, board: board, sends: !readsOnly || isTrial,
            sendsFixes: !readsOnly, clock: clock, now: now, eventLine: eventLine,
            records: records)
        self.notifier = notifier
        self.health = health
        // The part lives for the run, so each dropped field of state.json is logged one time.
        self.storeLog = ReviewsStoreLog(base: storeLog)
        self.log = log
        self.focused = focused
        self.refused = refused
        self.clicked = clicked
        self.steps = steps
        self.closed = closed
    }

    isolated deinit {
        following?.cancel()
    }

    // The services of the open store, or nil.
    private var open: OpenReviews? {
        if case .on(let open) = phase { open } else { nil }
    }

    // Take the settings of now, then follow each change until stop().
    package func start() {
        guard following == nil else { return }
        let settings = settings
        apply(ReviewsConfig(settings.settings))
        let changes = Observations { ReviewsConfig(settings.settings) }
        following = Task { [weak self] in
            for await config in changes { self?.apply(config) }
        }
    }

    // Stop to follow the settings, stop the watcher and close the store. At a quit, each task of
    // the watcher ends. A second call does nothing more.
    package func stop() {
        following?.cancel()
        following = nil
        close()
    }

    // The quit (Shell.quit): stop to follow the settings, then stop the watcher, the rounds and
    // the clones at once (close). The store closes after the edits of the part and the end of
    // the rounds, while the clones stop. Each git of a clone or of a round ends within
    // RepoGit.stopGrace (1 s) after its SIGTERM, inside the 2 s wait of the quit. The task ends
    // when each git ended and the store wrote its last save and freed its lock, so the quit
    // waits for both. A later stop() does nothing more.
    package func closeForQuit() -> Task<Void, Never> {
        following?.cancel()
        following = nil
        close()
        let lifecycle = lifecycle
        return Task { await lifecycle.idle() }
    }

    // Wait until each open, close, removal and edit of the settings that the part started has
    // ended. A test waits for it.
    package func settled() async {
        await lifecycle.idle()
    }

    // MARK: - The panel

    // True while a pull request waits for the user (ReviewsWatcher.attention): the Reviews button
    // of the side bar shows its dot.
    package var attention: Bool { watcher?.attention ?? false }

    // Run a command of the panel on the watcher or the rounds.
    package func run(_ command: ReviewsCommand) {
        guard let watcher else { return }
        switch command {
        case .refresh:
            watcher.refresh()
            lookForLock()
        case .pause(let pr): watcher.pause(pr)
        case .endPause(let pr): watcher.endPause(pr)
        case .remove(let pr): watcher.remove(pr)
        case .review(let pr): roundCommand { await $0.review(pr) }
        case .fullReview(let pr): roundCommand { await $0.review(pr, isFull: true) }
        case .cancelReview(let pr): roundCommand { await $0.cancel(pr) }
        case .updateFindings(let pr): roundCommand { await $0.updateFindings(pr) }
        case .stopSession(let pr): roundCommand { await $0.stopSession(pr) }
        case .handleNow(let pr): roundCommand { await $0.handle(pr, copilot: false) }
        case .handleCopilot(let pr): roundCommand { await $0.handle(pr, copilot: true) }
        case .resolveNow(let pr): roundCommand { await $0.resolveNow(pr) }
        case .pushMerge(let pr, let merge, let click):
            roundCommand { await $0.pushMerge(pr, merge, click: click) }
        case .discardMerge(let pr, let merge):
            roundCommand { await $0.discardMerge(pr, merge) }
        case .answerPushes(let yes): if let store { consents.answerPushes(yes, in: store) }
        case .tryAgain(let pr): roundCommand { await $0.tryAgain(pr) }
        case .cancelRequest(let pr): roundCommand { await $0.cancelRequest(pr) }
        case .dropUpdates(let pr, let click):
            roundCommand { await $0.dropOutbox(pr, click: click) }
        case .clear(let prs): watcher.clear(prs)
        }
    }

    private func roundCommand(_ work: @escaping @MainActor (ReviewRounds) async -> Void) {
        guard let rounds else { return }
        commandTask = Task { await work(rounds) }
    }

    // True while the rounds would leave a click on the resolved merge of the PR undone.
    package func isBusy(_ pr: PRKey) -> Bool { rounds?.isBusy(pr) ?? true }

    // The step of the round of the PR, or nil when no round runs.
    package func round(of pr: PRKey) -> RoundPhase? {
        store?.state.prs[pr]?.round?.phase
    }

    // The row of a PR session of the PR in the rows while it is not parked, or nil: the session
    // of its round, else its review session, else its request session.
    package func session(of pr: PRKey, in rows: [SessionRow]) -> SessionRow? {
        guard let state = store?.state.prs[pr] else { return nil }
        let ids = [
            state.round?.sessionID, state.reviewSession?.sessionID,
            state.requestSession?.sessionID,
        ].compactMap { $0?.text }
        for id in ids {
            if let row = rows.first(where: { $0.sessionId == id && $0.state != .parked }) {
                return row
            }
        }
        return nil
    }

    // What the Reviews panel shows, from the settings, the part and whether the services found
    // no claude. With no settings yet, or with Watch GitHub off, Reviews is off. With Watch
    // GitHub on and no part, Reviews starts while the services look for claude, and it says that
    // Claude Code is missing when they found none. With no watcher yet, Reviews starts.
    package static func snapshot(
        settings: Settings?, parts: ReviewsParts?, claudeMissing: Bool
    ) -> ReviewsSnapshot {
        let rowFlash = settings?.rowFlash ?? true
        guard settings?.reviewsWatch == true else {
            return ReviewsSnapshot(phase: .off, rowFlash: rowFlash)
        }
        if parts == nil && claudeMissing {
            return ReviewsSnapshot(phase: .noClaude, rowFlash: rowFlash)
        }
        if let problem = parts?.storeProblem {
            return ReviewsSnapshot(phase: .refused(problem), rowFlash: rowFlash)
        }
        guard let parts, let watcher = parts.watcher else {
            return ReviewsSnapshot(phase: .starting, rowFlash: rowFlash)
        }
        return ReviewsSnapshot(
            phase: .on, toReview: watcher.toReview, mine: watcher.mine,
            reviewed: watcher.reviewed, closed: watcher.closed, problem: watcher.problem,
            lastPoll: watcher.lastPoll, gaps: watcher.answer?.gaps ?? PollAnswer.Gaps(),
            needsConsent: parts.consents[.autoFix] != true,
            rowFlash: rowFlash, needsTrust: parts.setup?.needsTrust ?? [:],
            refreshing: watcher.refreshing, asksAboutPushes: parts.asksAboutPushes)
    }

    // MARK: - The clones

    // The change events of ~/.claude.json of the trust read, for the trust panel. With no home,
    // the stream ends at once.
    package func trustChanges() -> AsyncStream<Void> {
        guard let trustHome = tools.trustHome else { return AsyncStream { $0.finish() } }
        return TrustCheck.changes(home: trustHome)
    }

    // The saved copies of the pull requests that Bifrost is finished with, for Settings.
    package func savedCopies() async -> [SavedCopy] { await repos?.saved.list() ?? [] }

    // Who git commits as in each clone, for Settings.
    package func identities() async -> [RepoName: String] {
        await repos?.clones.identities() ?? [:]
    }

    package func sizeOfSavedCopy(_ id: String) async -> UInt64? { await repos?.saved.size(of: id) }

    package func deleteSavedCopy(_ id: String) async -> String? {
        guard let saved = repos?.saved else { return nil }
        await opening()
        if open != nil { return await saved.delete(id) }
        return await withLock { await saved.delete(id) }
    }

    // The clones that the last removal left because git couldn't read them.
    @ObservationIgnored package private(set) var damagedClones: [URL] = []

    // Remove all clones. While the store is open, the repo store removes them after the clone
    // that runs, and the set-up runs again at once with the last poll, so it clones the
    // repositories of that poll again. With no open store, the removal takes the lock of the
    // Reviews folder after the open and the close before it, and a copy that a session runs in
    // stays, as nothing stops one then. The result is the friendly text of a failure or of the
    // clones that stay, or nil.
    package func removeAllClones() async -> String? {
        damagedClones = []
        guard let repos else { return nil }
        let removal: @MainActor @Sendable () async -> String? = { [weak self] in
            do throws(RepoError) {
                let unstopped = self?.open?.rounds?.unstopped
                let busy = if let unstopped { unstopped } else { await self?.inUse() ?? [] }
                let kept = try await repos.removeAllClones(busy: busy)
                self?.damagedClones = kept.unreadable.map(repos.layout.clone)
                return kept.text(repos.layout)
            } catch {
                return error.message
            }
        }
        await opening()
        guard let open else { return await withLock { await removal() } }
        // The rounds hold their gate from their stop to the end of the removal.
        let left =
            if let rounds = open.rounds {
                await rounds.removeAll(then: removal)
            } else {
                await removal()
            }
        // Also after a failure, as other clones can have gone.
        self.open?.clonesWent()
        return left
    }

    // Wait for a store that's just opening. It takes the lock first, so without this Bifrost would
    // find its own lock and take itself for another copy.
    private func opening() async {
        while case .opening = phase { await lifecycle.idle() }
    }

    // The PRs with a running session in their copy.
    private func inUse() async -> Set<PRKey> {
        guard let registry = tools.sessions?.registry else { return [] }
        // One that has just started may not be in the rows yet.
        _ = await registry.checkActive()
        let folders = registry.rows.filter { $0.state != .parked }.map(\.cwd)
        let root = layout.reposRoot.path(percentEncoded: false)
        return await BlockingExecutor.run {
            guard let root = RealPath.of(root) else { return [] }
            let real = folders.compactMap(RealPath.of)
            return Set(real.compactMap { ReviewsLayout.pr(at: $0, below: root) })
        }
    }

    // Run the work with the lock of the Reviews folder, which an open store holds itself.
    private func withLock(_ work: @escaping @MainActor @Sendable () async -> String?) async
        -> String?
    {
        let layout = layout
        return await lifecycle.run {
            let lock: FileLock
            do throws(ReviewsStoreError) {
                lock = try await BlockingExecutor.run { () throws(ReviewsStoreError) in
                    try ReviewsStore.takeLock(layout)
                }
            } catch {
                return error.message
            }
            defer { lock.release() }
            return await work()
        }
    }

    // MARK: - The settings

    private func apply(_ new: ReviewsConfig) {
        let old = config
        config = new
        guard new != old else { return }
        consents.follow(new)
        switch (new.watch, phase) {
        case (true, .off): openStore()
        case (false, .off): break
        case (false, _): close()
        case (true, .opening): break
        case (true, .refused(_, let watcher)): watcher.apply(new)
        case (true, .on(let open)): open.apply(new)
        }
    }

    // True when the watcher knows that the gh login has no workflow scope. Settings shows a
    // warning then. With no watcher the scopes are unknown.
    package var workflowScopeMissing: Bool { watcher?.lacksWorkflowScope ?? false }

    // Read the scopes of the gh login again (ReviewsLinks.readScopes). With no watcher, the first
    // start of Reviews reads them.
    package func readScopes() async {
        await watcher?.readScopesNow()
    }

    // You confirmed the turn-on of one in Settings, and the setting saved (ReviewsLinks.confirmed).
    package func confirmed(_ work: AutomaticSwitch) { consents.confirmed(work, in: store) }

    package var asksAboutPushes: Bool { consents.asksAboutPushes }

    // MARK: - The store

    // Open the store after the open and the close before it, then make the watcher.
    private func openStore() {
        opens += 1
        let number = opens
        phase = .opening(number)
        let (layout, storeLog, steps, clock) = (layout, storeLog, steps, tools.clock)
        lifecycle.add { [weak self] in
            let result: Result<ReviewsStore, ReviewsStoreError>
            do throws(ReviewsStoreError) {
                let store = try await ReviewsStore.open(
                    layout: layout, log: storeLog, steps: steps, clock: clock)
                result = .success(store)
            } catch {
                result = .failure(error)
            }
            guard let self else {
                if case .success(let store) = result { await store.close().value }
                return
            }
            await self.opened(result, number: number)?.value
        }
    }

    // The end of an open. A stale open closes its store at once, and the result is the close.
    private func opened(
        _ result: Result<ReviewsStore, ReviewsStoreError>, number: Int
    ) -> Task<Void, Never>? {
        guard case .opening(let current) = phase, current == number else {
            if case .success(let store) = result { return store.close() }
            return nil
        }
        let watcher = ReviewsWatcher(
            github: client, store: result, notifier: notifier, health: health, log: log,
            clock: tools.clock, now: tools.now, clicked: clicked)
        watcher.focused = focused
        watcher.refused = refused
        watcher.events = tools.records
        switch result {
        case .success(let store):
            consents.read(store)
            phase = .on(
                OpenReviews(
                    tools, store: store, watcher: watcher, config: config ?? ReviewsConfig(),
                    running: { [weak self] in self?.rounds }, shown: shownSession,
                    input: { [weak self] in self?.input }))
            rounds?.sessions.resumed = { [weak self] in self?.sessionResumed($0) }
            consents.settle(store)
        case .failure(let failure):
            phase = .refused(failure, watcher)
            waitForLock()
        }
        if let config { watcher.apply(config) }
        return nil
    }

    // Another copy of Bifrost has the lock. It can quit any time, so this one looks again at the
    // pace of the polls, and opens the store once the lock is free.
    private func waitForLock() {
        guard storeProblem == .otherCopy, let config else { return }
        lockTimer.start(after: config.pollInterval) { [weak self] in self?.lookForLock() }
    }

    private func lookForLock() {
        guard storeProblem == .otherCopy else { return }
        lifecycle.add { [weak self, layout] in
            let isFree = await BlockingExecutor.run {
                guard let lock = try? ReviewsStore.takeLock(layout) else { return false }
                lock.release()
                return true
            }
            guard let self, case .refused(.otherCopy, let watcher) = phase else { return }
            guard isFree else { return waitForLock() }
            watcher.stop()
            openStore()
        }
    }

    // A new flow of the PR's proposals, or nil while the rounds don't run.
    package func proposalsFlow(for pr: PRKey) -> ProposalsFlow? { open?.proposalsFlow(for: pr) }

    // Stop the watcher, the rounds and the clones at once, close the panels of Reviews, and
    // close the store after the end of the rounds, while the clones stop. The worker ends this
    // close when the store and the clones ended, so the next open never overlaps an old store,
    // round or clone.
    private func close() {
        let old = phase
        if case .off = old { return }
        phase = .off
        lockTimer.stop()
        closed()
        consents.clear()
        var (store, rounds): (ReviewsStore?, ReviewRounds?) = (nil, nil)
        switch old {
        case .on(let open):
            open.stop()
            (store, rounds) = (open.store, open.rounds)
        case .refused(_, let watcher):
            watcher.stop()
        case .off, .opening:
            // The open sees the close and closes its store at once.
            break
        }
        // It ends when each git of a clone ended and its temporary folder went.
        let stopping = Task { [repos] in await repos?.clones.cancelClones() }
        lifecycle.add {
            await rounds?.waitForEnd()
            await store?.close().value
            await stopping.value
        }
    }
}

// The parts of the PR sessions of Reviews: claude, the registry of the session rows, the session
// commands (Stop and Delete), the bundled skills (AppServices.skillsSource), the home of the user
// in the user database (StartPlan.realHome), whose secret paths the sandbox of a request session
// refuses, and whether each session name starts with bifrost-test- (a test home). awake is the
// clock of the turns, which stands still while the Mac sleeps, or nil for the clock of Reviews.
package struct SessionParts {
    package let claude: ClaudeRunner
    package let registry: RegistryService
    package let actions: SessionActions
    package let skills: URL
    package let userHome: URL
    package let testPrefix: Bool
    let awake: (any Clock<Duration>)?

    package init(
        claude: ClaudeRunner, registry: RegistryService, actions: SessionActions, skills: URL,
        userHome: URL, testPrefix: Bool, awake: (any Clock<Duration>)? = nil
    ) {
        self.claude = claude
        self.registry = registry
        self.actions = actions
        self.skills = skills
        self.userHome = userHome
        self.testPrefix = testPrefix
        self.awake = awake
    }
}
