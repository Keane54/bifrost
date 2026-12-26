// The Reviews watcher (docs/behaviour/reviews.md, "The watcher"): it polls GitHub while Watch
// GitHub is on, records what each poll says in the Reviews state, and gives the rows to the
// panel. It is the one owner of the poll, so a poll never overlaps another.
//
// - The poll follows the timer of the app: a poll, then one TimerSlot waits for the next one. A
//   refresh ends the wait at once. A refresh during a poll starts one more poll at the end of
//   that poll, because the poll that runs can hold an answer from before the change of the user.
//   Several refreshes during one poll give one more poll. A new interval counts from the start
//   of the wait that runs.
// - The scopes of the gh login (GitHubScopes) are read in a task of their own, with the first start
//   of Reviews in a run of the app and at each refresh. A poll never waits for them. A login with
//   no workflow scope (lacksWorkflowScope) makes Settings warn before a round fails.
// - Each good poll first records its marks in the state (ReviewsState.recordPoll), then builds
//   the rows. So the first poll after the first turn-on never flashes an open request. Then the
//   new requests notify (ReviewsState.recordNotices): a request whose CI fails waits until its
//   row flashes.
// - A poll that fails keeps the last good answer and its rows. problem holds the reason, and the
//   Event log has one record for all the failed polls in a row (LogTask.refresh).
// - A second TimerSlot wakes the rows at the earliest end of a pause. No tick runs here: the
//   panel asks for new time texts on its own display clock (refreshTimes).
// - A store that did not open (refusal) means no poll: the panel shows the message.
// - Each good poll goes to the clones of Reviews after its rows (answered: RepoSetup.run), and
//   the rows read the clone states (clones), so a queued round shows why it waits.
// - A For review row whose PR has the progress of a review write (held: ReviewWrites.held) stays
//   when a poll drops the PR, so the row shows the progress to its end (ReviewRows.holding).
// - A For review row of a review that GitHub confirmed says You approved, You requested changes or
//   You commented until a poll shows the review (reviewedHere: ReviewWrites.reviewedHere), so a
//   poll that is behind GitHub never brings Approve or Claude's draft back.
// - The watcher counts the polls that start and keeps the number of the poll of the last good
//   answer (polls). A review write that may have gone waits for a good answer of a poll that
//   started after its result (ReviewWrites.waitsForPoll).
// - The Reviewed and Closed rows come from the PRs the state keeps until you clear them
//   (ReviewedMarks.swift), which each good poll brings up to date in the same update as its
//   requests. A PR with a For review row shows only there, so a re-request moves it back. A review
//   you give in Bifrost makes its mark as soon as GitHub confirms it, or a check finds an unsure
//   Comment (noteReview). The mark takes the PR from the start of the write, so it's made even
//   when a poll has already dropped the request, and the PR lands in Reviewed when its For review
//   row goes while GitHub's search still lags. Neither tab ever lights the attention dot.
import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

// The polls of the watcher: the number of the polls that started, and the number of the poll of
// the last good answer. The polls never overlap, so a good answer is of the poll that started
// last.
package struct PollCount: Sendable, Equatable {
    package var started: Int
    package var answered: Int

    package init(started: Int = 0, answered: Int = 0) {
        self.started = started
        self.answered = answered
    }
}

// A notification that other parts of Reviews ask for (the rounds of later tasks).
package enum ReviewsNotice: Sendable, Equatable {
    case newRequest(PRKey)
    // More than AlertRules.maxNotifications new requests in one poll.
    case newRequests(Int)
    case draftReady(PRKey)
    // A review round ended with Claude's Approve: nothing was posted. The text counts the
    // findings of the mark, or says that Claude found nothing to flag.
    case reviewed(PRKey)
    case needsYou(PRKey, questions: Int)
    // The agent of a review asked you something and waits.
    case reviewAsks(PRKey)
    // A CI round held its fix for the user (CIHold).
    case ciFixHeld(PRKey)
    case trustNeeded(RepoName)
}

@MainActor
@Observable
package final class ReviewsWatcher {
    // The last good answer. It stays after a poll that fails.
    package private(set) var answer: PollAnswer?
    package private(set) var toReview: [ReviewRow] = []
    package private(set) var mine: [ReviewRow] = []
    // The PRs you've reviewed that are still open, and the ones that merged or closed since.
    package private(set) var reviewed: [ReviewRow] = []
    package private(set) var closed: [ReviewRow] = []
    // The reason of the last poll, when it failed. This is the gh line of the panel.
    package private(set) var problem: GitHubError?
    // The time of the last good poll.
    package private(set) var lastPoll: Date?
    // The polls that started and the poll of the last good answer. The count never goes back, also
    // after a stop.
    package private(set) var polls = PollCount()
    // Why Reviews does not run: the store did not open.
    package private(set) var refusal: ReviewsStoreError?

    // The scopes of the gh login at the last read, or nil while they are unknown: not read yet, no
    // scope header (a fine-grained token), or a read that failed.
    package private(set) var scopes: GitHubScopes?

    // True when the scopes are known and have no workflow scope.
    package var lacksWorkflowScope: Bool { scopes?.lacksWorkflow ?? false }

    // True from a click on Refresh until the poll that the click asked for ends, also when that
    // poll fails. A click during a poll asks for one more poll, so the flag stays until that poll
    // ends. A poll of the timer and the first poll leave it false. The panel turns its Refresh
    // icon while it is true.
    package private(set) var refreshing = false

    // True when the window has the focus. The shell reads it from the window. The default counts
    // the window as not focused.
    @ObservationIgnored package var focused: @MainActor () -> Bool = { false }

    // True when a row flashes or needs the user: a new request whose CI does not fail
    // (ReviewRow.flash), a draft to check, a review whose agent waits for an answer, or a question
    // or work that waits for the user on a PR of the user. Somebody else's draft waits for its
    // author, and Reviewed and Closed stay quiet, so none of those count.
    package var attention: Bool {
        toReview.contains {
            $0.flash || $0.asks || $0.state == .toReview(.draftReady) && !$0.isDraft
        }
            || mine.contains {
                if case .mine(_, let claude) = $0.state { claude.needsTheUser } else { false }
            }
    }

    private enum Phase {
        case stopped
        // On, and no poll runs. The timer waits for the next poll.
        case waiting
        // On, and this poll runs.
        // again is true when a refresh came during the poll: one more poll follows at once.
        case polling(Task<Void, Never>, again: Bool)
    }

    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let store: ReviewsStore?
    @ObservationIgnored private let notifier: any Notifier
    @ObservationIgnored private let health: HealthReporter
    @ObservationIgnored private let log: any ReviewsLog
    @ObservationIgnored private let timeline: Timeline
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let clicked: @MainActor (ReviewsNotice) -> Void
    @ObservationIgnored private let pollTimer: TimerSlot
    @ObservationIgnored private let pauseTimer: TimerSlot
    @ObservationIgnored private var config = ReviewsConfig()
    @ObservationIgnored private var phase = Phase.stopped
    // The read of the scopes that runs, whether one has answered in this run of the app, and if
    // the last one failed.
    @ObservationIgnored private var scopesTask: Task<Void, Never>?
    @ObservationIgnored private var hasReadScopes = false
    @ObservationIgnored private var scopesFailed = false
    // The start of the wait that runs, on the timeline.
    @ObservationIgnored private var waitStart: Duration = .zero
    // The Event log. The shell gives it.
    @ObservationIgnored package var events = LogWriter.none
    // macOS refused a notification. The shell adds one line to the Event log, as for the alerts.
    @ObservationIgnored package var refused: @MainActor () -> Void = {}
    // The clone states of the rows (RepoSetup.clones). The default has no clone state.
    @ObservationIgnored package var clones: @MainActor () -> CloneStates = { CloneStates() }
    // The poll's answer with the reviews you really gave (OutsideReviews.told), for the marks. The
    // default takes GitHub's word for it.
    @ObservationIgnored package var told: @MainActor (PollAnswer) -> PollAnswer = { $0 }
    // A good poll, after its rows and its notifications: the clones of its repositories.
    @ObservationIgnored package var answered: @MainActor (PollAnswer) -> Void = { _ in }
    // The PRs whose For review row stays when a poll drops them (ReviewWrites.held). The default
    // holds no row.
    @ObservationIgnored package var held: @MainActor () -> Set<PRKey> = { [] }
    // The reviews of the user that GitHub confirmed and that the answer does not show yet
    // (ReviewWrites.reviewedHere). Their rows say what the user did. The default has none.
    @ObservationIgnored package var reviewedHere:
        @MainActor (PollAnswer) -> [PRKey: ConfirmedReview] = { _ in [:] }

    // store is the result of the open of the store. A store that did not open gives a watcher
    // that does nothing on GitHub.
    package init(
        github: GitHubClient, store: Result<ReviewsStore, ReviewsStoreError>,
        notifier: any Notifier, health: HealthReporter, log: any ReviewsLog,
        clock: any Clock<Duration>, now: @escaping () -> Date,
        clicked: @escaping @MainActor (ReviewsNotice) -> Void
    ) {
        self.github = github
        self.notifier = notifier
        self.health = health
        self.log = log
        self.now = now
        self.clicked = clicked
        timeline = Timeline(clock)
        pollTimer = TimerSlot(clock: clock)
        pauseTimer = TimerSlot(clock: clock)
        switch store {
        case .success(let opened):
            self.store = opened
        case .failure(let failure):
            self.store = nil
            refusal = failure
            log.record(.notStarted(failure))
        }
    }

    // The task of the poll that runs, or nil. A test waits for it.
    package var pollTask: Task<Void, Never>? {
        if case .polling(let task, _) = phase { task } else { nil }
    }

    // The task of the read of the scopes that runs or ran last, or nil. A test waits for it.
    package var scopesReadTask: Task<Void, Never>? { scopesTask }

    // The task of the timer of the next poll, or nil. A test waits for it.
    package var pollTimerTask: Task<Void, Never>? { pollTimer.task }

    // The task of the timer of the end of a pause, or nil. A test waits for it.
    package var pauseTimerTask: Task<Void, Never>? { pauseTimer.task }

    // MARK: - The settings

    // Take the settings. Watch GitHub turns the polls on or off. A change of another setting
    // builds the rows again, and a new interval counts from the start of the wait that runs.
    package func apply(_ new: ReviewsConfig) {
        let old = config
        config = new
        guard store != nil else { return }
        switch (new.watch, phase) {
        case (true, .stopped):
            log.record(.started(interval: new.pollInterval))
            phase = .waiting
            poll()
            if !hasReadScopes { readScopes() }
        case (false, .stopped):
            break
        case (false, _):
            stop()
        case (true, _):
            rebuild()
            if old.pollInterval != new.pollInterval, case .waiting = phase {
                schedule(elapsed: timeline.now() - waitStart)
            }
        }
    }

    // End the polls and the timers, and clear the rows. The state stays as it is. The call of a
    // stop at the quit of the app ends each task of the watcher. A click before the stop changed
    // the state at once, and the close of the store waits for its save.
    package func stop() {
        if case .stopped = phase { return }
        if case .polling(let task, _) = phase { task.cancel() }
        scopesTask?.cancel()
        refreshing = false
        phase = .stopped
        pollTimer.stop()
        pauseTimer.stop()
        answer = nil
        toReview = []
        mine = []
        reviewed = []
        closed = []
        problem = nil
        lastPoll = nil
        health.record(.stopped(.reviews))
        log.record(.stopped)
    }

    // MARK: - The poll

    // Poll now, also in the wait for the next poll. During a poll, one more poll follows at the
    // end of that poll.
    package func refresh() {
        switch phase {
        case .stopped: return
        case .waiting: poll()
        case .polling(let task, _): phase = .polling(task, again: true)
        }
        // What has to pass can have changed on GitHub.
        failures = [:]
        refreshing = true
        readScopes()
    }

    // Read the scopes of the login again, in a task of their own. A read that runs ends first, so
    // the answer of the last read is the one that stays. A read that fails changes nothing. The
    // read is one call of gh, never a poll, and it keeps only the names of the scopes.
    package func readScopes() {
        scopesTask?.cancel()
        scopesFailed = false
        scopesTask = Task { [weak self, github] in
            let read: GitHubScopes?
            do throws(GitHubError) {
                read = try await github.scopes()
            } catch {
                // A read that fails keeps the last answer, so a good warning stays. With none yet,
                // the next good poll reads again.
                if !Task.isCancelled { self?.scopesFailed = true }
                return
            }
            guard !Task.isCancelled, let self else { return }
            hasReadScopes = true
            if read != scopes { scopes = read }
        }
    }

    // Read the scopes of the login and wait for the answer. Settings calls it before a turn-on
    // confirm, so the confirm has the warning of the answer of now.
    package func readScopesNow() async {
        readScopes()
        await scopesTask?.value
    }

    private func poll() {
        guard case .waiting = phase else { return }
        pollTimer.stop()
        polls.started += 1
        phase = .polling(Task { [weak self] in await self?.run() }, again: false)
    }

    private func run() async {
        let result = await fetch()
        // A stop cancelled this poll, so it changes nothing.
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let fresh): accept(fresh)
        case .failure(let failure): reject(failure)
        }
        guard !Task.isCancelled else { return }
        var again = false
        if case .polling(_, let more) = phase { again = more }
        phase = .waiting
        if again {
            poll()
        } else {
            refreshing = false
            schedule(elapsed: .zero)
        }
    }

    // The IDs that GitHub said aren't conversations (completed).
    @ObservationIgnored private var noConversation: Set<NodeID> = []

    private func fetch() async -> Result<PollAnswer, GitHubError> {
        do throws(GitHubError) {
            let answer = await completed(try await github.poll())
            return .success(await withFailures(answer))
        } catch {
            return .failure(error)
        }
    }

    // The answer with the conversations that something waits on (PRState.unresolvedItems) and that
    // a cut list left out, asked for by their IDs in one small call for all the PRs. Without such a
    // conversation there's no call, and one that fails leaves the answer as it is, so nothing
    // changes until the next poll. An ID that GitHub says is something else isn't asked for again:
    // a failed round also holds comments, and nothing says which they are.
    private func completed(_ answer: PollAnswer) async -> PollAnswer {
        guard let store else { return answer }
        var missing: [PRKey: Set<NodeID>] = [:]
        for pr in answer.mine where pr.truncatedThreads {
            let listed = pr.threads.map(\.id) + pr.comments.map(\.id) + pr.reviews.map(\.id)
            missing[pr.key] = store.state.prs[pr.key]?.unresolvedItems.subtracting(listed)
                .subtracting(noConversation)
        }
        let ids = missing.values.flatMap(\.self)
        guard !ids.isEmpty, let read = try? await ThreadQueries.resolved(ids, client: github)
        else { return answer }
        noConversation.formUnion(read.others)
        var answer = answer
        for index in answer.mine.indices {
            for id in missing[answer.mine[index].key] ?? [] {
                guard let resolved = read.resolved[id] else { continue }
                // It has no comments, so it's never an open item of its own.
                answer.mine[index].threads.append(
                    PRThread(
                        id: id, resolved: resolved, path: "", line: nil, reviewID: nil,
                        comments: [], commentsCut: true))
            }
        }
        return answer
    }

    // A failure as a poll shows it, and whether only optional checks failed.
    private struct Failure {
        var head, base: String
        var names: [String]
        var isOptional: Bool
    }

    @ObservationIgnored private var failures: [PRKey: Failure] = [:]

    // The answer with whether the failed checks of each For review PR have to pass. It's one small
    // call for all of them, and there's none while each failure has had its answer already. A poll
    // that can't list every check of a PR can't tell a new failure either, so that one is asked for
    // each time. Without an answer it isn't known, and a failed check then stops a review.
    private func withFailures(_ answer: PollAnswer) async -> PollAnswer {
        var answer = answer
        var known: [PRKey: Failure] = [:]
        var open: [PRKey: [String]] = [:]
        for pr in answer.toReview where pr.ci == .failing && pr.checks.rollup == .failing {
            let names = pr.checks.checks.filter(\.isFailed).map(\.name).sorted()
            if let old = failures[pr.key], old.head == pr.headSHA, old.base == pr.baseRef,
                old.names == names, !pr.checks.cut
            {
                known[pr.key] = old
            } else {
                open[pr.key] = names
            }
        }
        if !open.isEmpty,
            let read = try? await FailedChecksQuery.read(open.keys.sorted(), client: github)
        {
            for pr in answer.toReview {
                guard let names = open[pr.key], let said = read[pr.key], said.head == pr.headSHA
                else { continue }
                known[pr.key] = Failure(
                    head: pr.headSHA, base: pr.baseRef, names: names, isOptional: said.isOptional)
            }
        }
        failures = known
        for index in answer.toReview.indices {
            answer.toReview[index].failsOnlyOptional =
                known[answer.toReview[index].key]?.isOptional
        }
        return answer
    }

    // A good answer. The marks go into the state first, the requests and the reviewed PRs in one
    // update, and the update runs only when the state changes. Then the rows are built, so the
    // first poll shows no flash and the requests that arrived with this poll are known.
    private func accept(_ fresh: PollAnswer) {
        guard let store else { return }
        let time = now()
        // The check runs on a copy, so the store writes only when the poll changes the state.
        var probe = store.state
        probe.recordPoll(fresh, now: time)
        let reviews = told(fresh)
        probe.recordReviewed(reviews, now: time)
        var arrived: Set<PRKey> = []
        if probe != store.state {
            store.change { state in
                arrived = state.recordPoll(fresh, now: time)
                state.recordReviewed(reviews, now: time)
            }
        }
        answer = fresh
        problem = nil
        events.worked(.refresh)
        lastPoll = time
        polls.answered = polls.started
        health.record(.poll(.reviews, .ok))
        rebuild()
        notifyNew(arrived)
        answered(fresh)
        if scopesFailed, !hasReadScopes { readScopes() }
    }

    // Your reviews of the last poll have been read since, so the marks can follow them.
    package func reviewsRead() {
        guard let store, let answer, let lastPoll else { return }
        let reviews = told(answer)
        var probe = store.state
        probe.recordReviewed(reviews, now: lastPoll)
        guard probe != store.state else { return }
        store.change { $0.recordReviewed(reviews, now: lastPoll) }
        rebuild()
    }

    // The notifications of the new requests, after the rows of a good poll. A new request
    // notifies one time, at the first poll where its row flashes, so a request that a failed check
    // stops waits (ReviewsState.recordNotices). The waits go into the state only when they change.
    // At most maxNotifications requests show one notification each. More give one summary.
    private func notifyNew(_ arrived: Set<PRKey>) {
        guard let store else { return }
        let rows = toReview
        var probe = store.state
        let due = probe.recordNotices(rows, arrived: arrived)
        if probe != store.state {
            store.change { _ = $0.recordNotices(rows, arrived: arrived) }
        }
        if due.count > AlertRules.maxNotifications {
            notify(.newRequests(due.count))
        } else {
            for pr in due { notify(.newRequest(pr)) }
        }
    }

    // A poll that failed. The last good answer and its rows stay. With no answer yet, the rows are
    // the ones of the state.
    private func reject(_ failure: GitHubError) {
        if problem != failure { log.record(.pollFailed(failure)) }
        problem = failure
        if answer == nil { rebuild() }
        let needsYou = failure == .notInstalled || failure == .notLoggedIn
        events.record(
            LogRecord(
                .refresh, "Bifrost couldn't check GitHub.", failure, severity: .warning,
                next: needsYou ? nil : LogRecord.retrying))
        switch failure {
        case .notInstalled, .notLoggedIn:
            health.record(.poll(.reviews, .noData))
        case .notSent, .readOnly, .refused, .timedOut, .badAnswer, .unknownOutcome:
            health.record(.poll(.reviews, .failed))
        }
    }

    // Start the timer of the next poll. elapsed is the part of the wait that has passed.
    private func schedule(elapsed: Duration) {
        waitStart = timeline.now() - elapsed
        let remaining = config.pollInterval - elapsed
        if remaining <= .zero {
            poll()
        } else {
            pollTimer.start(after: remaining) { [weak self] in self?.poll() }
        }
    }

    // MARK: - The rows

    // Build the rows again at the time of now, with no poll, so the time texts ("5m ago",
    // "Paused 42m") are correct between two polls. The panel calls it on its display clock, and
    // the end of the progress of a review write calls it, so a held row goes. It does nothing while
    // stopped.
    package func refreshTimes() {
        rebuild()
    }

    // Build the tabs again from the last good answer, the state and the settings, and plan the
    // wake at the end of the first pause. A held row stays. Reviewed and Closed come after To
    // review, as a PR with a For review row, held or not, shows only there. Those two only need the
    // state, so they're there before the first good answer too.
    private func rebuild() {
        guard let store else { return }
        if case .stopped = phase { return }
        let time = now()
        if let answer {
            let clones = clones()
            let rows = ReviewRows.holding(
                held(), old: toReview,
                new: ReviewRows.toReview(
                    answer, store.state, config, clones: clones,
                    reviewedHere: reviewedHere(answer), now: time))
            if rows != toReview { toReview = rows }
            let own = ReviewRows.mine(answer, store.state, config, clones: clones, now: time)
            if own != mine { mine = own }
        }
        let requested = Set(toReview.map(\.id))
        let open = ReviewRows.reviewed(store.state, config, excluding: requested, now: time)
        if open != reviewed { reviewed = open }
        let ended = ReviewRows.closed(store.state, config, excluding: requested, now: time)
        if ended != closed { closed = ended }
        planPauseEnd(store.state, now: time)
    }

    private func planPauseEnd(_ state: ReviewsState, now time: Date) {
        guard let end = state.pauses.values.filter({ $0 > time }).min() else {
            pauseTimer.stop()
            return
        }
        pauseTimer.start(after: .seconds(end.timeIntervalSince(time))) { [weak self] in
            self?.rebuild()
        }
    }

    // MARK: - The clicks on a row

    // Pause a new request. The pause holds the row until the end of the pause setting, and it
    // stops the flash when the row has one. The pause is an act of the user on the request, so a
    // notice that waits for its CI goes with no notification.
    package func pause(_ pr: PRKey) {
        guard toReview.contains(where: { $0.id == pr && $0.state == .toReview(.newRequest) })
        else { return }
        let until = now().addingTimeInterval(config.pause.seconds)
        edit { state in
            state.pauses[pr] = until
            state.requests[pr]?.endWait()
        }
    }

    // End the pause of a PR at once.
    package func endPause(_ pr: PRKey) {
        guard store?.state.pauses[pr] != nil else { return }
        edit { $0.pauses[pr] = nil }
    }

    // Remove the row of a PR that others approved. Nothing changes on GitHub.
    package func remove(_ pr: PRKey) {
        guard toReview.contains(where: { $0.id == pr && $0.isRemovable }),
            let request = answer?.toReview.first(where: { $0.key == pr })
        else { return }
        let time = now()
        edit { $0.hide(request, now: time) }
    }

    // Clear the Reviewed and Closed rows of these PRs from Bifrost. Nothing changes on GitHub, and
    // a PR comes back only when you review it again. Only a key with one of those rows now counts,
    // so a clear never reaches a PR that moved back to For review or that a poll hasn't shown.
    package func clear(_ keys: [PRKey]) {
        let shown = Set((reviewed + closed).map(\.id))
        let cleared = keys.filter(shown.contains)
        guard !cleared.isEmpty else { return }
        let time = now()
        edit { $0.clearReviewed(cleared, now: time) }
    }

    // A review you gave in Bifrost that GitHub confirmed (ReviewWrites.confirmedReview), with the
    // For review PR as it was when the write started. The PR gets its mark at once, as GitHub's
    // reviewed search can take a while to list it, whether or not a poll has dropped the request
    // since. Only the state changes: a confirmed write keeps its held For review row until the hold
    // ends or a poll comes, and the check of an unsure Comment builds the rows itself. A build
    // now would read the answer from before the write, and a head there that differs from the
    // reviewed one would end that row's You approved.
    package func noteReview(_ request: PullRequest, _ review: ConfirmedReview) {
        guard let store else { return }
        let time = now()
        store.change { $0.noteReview(request, review, now: time) }
    }

    // The list of the review window, from the rows of now. The window reads it many times for one
    // change, so it's only made when something it's made from is different.
    package var queue: PRQueue {
        let facts = PRQueueFacts(
            toReview: toReview, mine: mine, reviewed: reviewed, closed: closed, answer: answer,
            state: store?.state ?? ReviewsState())
        return keptQueue.value(for: facts, make: PRQueue.make)
    }
    @ObservationIgnored package private(set) var keptQueue = Kept<PRQueueFacts, PRQueue>()

    // The PR you had open in the review window last.
    package var lastOpened: PRKey? {
        store?.state.opened.max { $0.value < $1.value }?.key
    }

    // You had the PR open in the review window, with what was said in it until then.
    package func noteOpened(_ pr: PRKey, at time: Date) {
        store?.change { $0.noteOpened(pr, now: time) }
    }

    // Change the state at once, then build the rows again. The store saves the change.
    private func edit(_ change: (inout ReviewsState) -> Void) {
        guard let store else { return }
        store.change(change)
        rebuild()
    }

    // MARK: - The notifications

    // Show a notification of Reviews. It shows only with Notifications on in Settings and with
    // no focus in the window. The shell knows where a click goes.
    package func notify(_ notice: ReviewsNotice) {
        guard config.notifications, !focused() else { return }
        let note = AlertNote(title: Self.title(notice), body: body(notice), source: .reviews)
        notifier.show(
            note, onClick: { [clicked] _ in clicked(notice) },
            onFailed: { [weak self] in self?.refused() })
    }

    private static func title(_ notice: ReviewsNotice) -> String {
        switch notice {
        case .newRequest: "New review request"
        case .newRequests: "New review requests"
        case .draftReady: RowText.reviewReady
        case .reviewed: RowText.suggests(.approve)
        case .needsYou: "Comments require attention"
        case .reviewAsks: RowText.question
        case .ciFixHeld: "Fix ready"
        case .trustNeeded: RowText.requiresTrust
        }
    }

    private func body(_ notice: ReviewsNotice) -> String {
        switch notice {
        case .newRequest(let pr):
            let title = answer?.toReview.first { $0.key == pr }?.title
            return [pr.text, title].compactMap { $0 }.joined(separator: ": ")
        case .newRequests(let count):
            return "\(count) pull requests wait for your review."
        case .draftReady(let pr):
            return "\(pr.text). Not sent to GitHub yet."
        case .reviewed(let pr):
            let findings = store?.state.prs[pr]?.recommendation?.findings ?? []
            guard !findings.isEmpty else {
                return "\(pr.text), no findings. Nothing was posted."
            }
            return "\(pr.text), \(RowText.findingsList(findings)) to check."
        case .needsYou(let pr, let questions):
            return questions == 1
                ? "1 comment on \(pr.text)"
                : "\(questions) comments on \(pr.text)"
        case .reviewAsks(let pr):
            return "\(pr.text). Reply to continue the review."
        case .ciFixHeld(let pr):
            return pr.text
        case .trustNeeded(let repo):
            return "Trust \(repo) to start."
        }
    }
}

extension Duration {
    // The span in seconds.
    fileprivate var seconds: Double {
        let (whole, atto) = components
        return Double(whole) + Double(atto) / 1e18
    }
}
