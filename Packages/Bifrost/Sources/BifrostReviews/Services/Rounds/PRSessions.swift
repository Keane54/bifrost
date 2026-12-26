// The PR sessions (docs/behaviour/reviews.md, "PR sessions"): the Claude Code background sessions
// of the rounds. A PR session is a normal Bifrost session: it shows in the Overview.
//
// - start runs "claude --bg" with the flags of its kind (PRSessionArgs) in the worktree of the PR.
//   The earlier session of the PR and kind goes first: each review round starts a new session,
//   because the input file holds the history. The registry expects the name as a PR session
//   before the start and marks the row after it, so the row gets no yellow box and no Resume all.
//   The state keeps the session of the PR (PRState.reviewSession), so a restart finds it.
// - beginTurn begins a turn of the request session of a PR of the user. This session stays
//   across the rounds of the PR, so Claude keeps the history. A later turn types its prompt into
//   the live session (PromptInput), or resumes the stopped session with no start flag: the
//   session restores the flags of its start, and the note of claude must name each limit
//   (PRSessionArgs.resumeNote). The turn waits up to busyWait while a person can use the session
//   (it works, shows a box or has unsent text) and while a list still shows it as active, and
//   never stops it for that. A session whose own turn is over, when a command that it left is all
//   that still runs, is stopped for a turn that takes an answer of the user, and for any turn while
//   it's up in the PR Workspace. The preparation of the turn (the worktree,
//   the files of the round) changes the folders of the session, so it runs only when no person can
//   use the session. A new session starts after maxRounds rounds, for a worktree that Bifrost made
//   again, for other flags (the profile), and for a session that is gone or is not the session of
//   the PR.
// - waitForTurnEnd follows RoundEnd on the real signals: it checks again at each change of the
//   rows and at each applied session list (Observations), at each change of the result file
//   (FileWatch: the file lands) and at the next deadline of the rule (one TimerSlot). Nothing
//   ticks. The result counts only when it passes the check of the round; the read follows no
//   link, and an unchanged file is not read again. The wait gives the value that the check
//   accepted, so a round uses the bytes that ended the turn and never reads the file again. The
//   wait reads the rows only when it wakes, and Observations can join changes, so it can miss a
//   working row. An idle row with a busy sample of the session list after the last row that the
//   wait saw (lastBusyAt) worked in between. An end with no result also needs a session list
//   that started after the settle time and still shows the row idle: the idle sample that
//   started the settle time can be old, because a hidden window lists each 15 s and a busy Mac
//   can list later still.
// - A session stays after its round, so the user can open its chat. A session with no round that
//   is idle with no box (no open question) for idleStop gets one stop. The check runs at each
//   change of the rows and at the next deadline, never on a tick. One whose agent left a command
//   running gets its stop as the round ends, since it's never idle and nothing else could start.
// - A request session whose row is idle with no box, with another last activity than at the
//   last free row, ended a turn: requestFree tells the owner, so an own request of the user can
//   go (docs/behaviour/reviews.md, "Your own requests"). The check runs at each change of the
//   rows. The last activity changes with each change of state, so a change of the rows that the
//   follow did not see (Observations can join changes) does not lose the end of a turn.
// - remove stops and deletes the session through the session commands, then the registry forgets
//   its name. A session that is the user's own (isYours: they renamed it, or have it open in a
//   terminal) stays as it is, and only Bifrost's hold on it goes.
// - The idle stops and the clean-up of a start that failed run in tasks of PRSessions. stop() ends
//   the follow of the rows and the timer, and waitForEnd() waits for those tasks, so no claude
//   command of PRSessions outlives Reviews.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog
import Observation

@MainActor
package final class PRSessions {
    package static let idleStop = Duration.seconds(600)
    // The time limit of the start of claude, and the time that a start waits for its row.
    package static let startLimit = Duration.seconds(60)
    package static let rowWait = Duration.seconds(30)
    // The longest that it waits for its row when no list has come at all.
    private static let listWait = Duration.seconds(180)
    // The time from the SIGTERM of a start that a stop ends to its SIGKILL. It is shorter than
    // the wait of the quit, so a quit ends the start.
    package static let stopGrace = Duration.seconds(1)
    // The longest time that a turn waits for a live session to get idle with no box.
    package static let busyWait = Duration.seconds(120)
    // The rounds of one request session. The next turn starts a new session, so the context of
    // the session does not grow with no limit.
    package static let maxRounds = 10

    private static let logger = Logger(bifrost: "reviews")
    private static let neverListed = StepReason(
        "The session started, but Claude Code's list never showed it.")

    private let store: ReviewsStore
    private let registry: RegistryService
    private let actions: SessionActions
    private let claude: ClaudeRunner
    // clock goes on while the Mac sleeps, and awake doesn't. The turns go by awake, as an agent
    // does nothing during a sleep.
    private let clock: any Clock<Duration>
    private let awake: any Clock<Duration>
    private let timeline: Timeline
    private let wall: Timeline
    private let now: () -> Date
    private let testPrefix: Bool
    // The text input of the sessions, or nil when the app has none yet.
    private let input: @MainActor () -> (any PromptInput)?
    private let idleTimer: TimerSlot
    private var idleFollow: Task<Void, Never>?
    // The sessions that got their idle stop. A row that works again leaves the set.
    private var idleStopped: Set<String> = []
    // When Claude Code last failed to stop each session, which gets another try after idleStop.
    private var stopFailed: [String: Date] = [:]
    // The request sessions with a command that the agent of a good round left running, each with
    // its last activity then. One that has done anything since isn't stopped for it.
    private var leftCommand: [String: Int] = [:]
    // The session that's up in the PR Workspace, and when each earlier one was let go there.
    package private(set) var shown: String?
    private var lastShown: [String: Date] = [:]
    // The count of the starts and resumes of PRSessions that expected each name. A remove in a
    // command task releases a name only when no start expected the name again in the meantime.
    private var nameClaims: [String: Int] = [:]
    // The last activity of each request session whose row was free (idle with no box) at the
    // last change of the rows, by session ID.
    private var freeAt: [String: Int] = [:]
    // The claude commands that run apart from a round (an idle stop, the clean-up of a start), by
    // number. Each one leaves the list at its end.
    private var commands: [Int: Task<Void, Never>] = [:]
    private var commandCount = 0

    // The PR of a request session that ended a turn: its row is free again, with a new last
    // activity. The owner sets it before start(). The default does nothing.
    package var requestFree: @MainActor (PRKey) -> Void = { _ in }
    // A round resumed the session with this row ID, so a chat of it that ended can go on.
    package var resumed: @MainActor (String) -> Void = { _ in }

    // testPrefix: a test home, whose session names start with bifrost-test-. input gives the
    // text input of the sessions at the time of a turn.
    package init(
        store: ReviewsStore, registry: RegistryService, actions: SessionActions,
        claude: ClaudeRunner, clock: any Clock<Duration>, awake: (any Clock<Duration>)? = nil,
        now: @escaping () -> Date, testPrefix: Bool,
        input: @escaping @MainActor () -> (any PromptInput)? = { nil }
    ) {
        self.store = store
        self.registry = registry
        self.actions = actions
        self.claude = claude
        self.clock = clock
        self.awake = awake ?? clock
        timeline = Timeline(self.awake)
        wall = Timeline(clock)
        self.now = now
        self.testPrefix = testPrefix
        self.input = input
        idleTimer = TimerSlot(clock: clock)
    }

    isolated deinit {
        idleFollow?.cancel()
    }

    // The time on the clock of the turns, for the start of a round.
    package var time: Duration { timeline.now() }

    // The environment that claude starts with, and so the one that the commands of a session get.
    package var environment: [String: String] { claude.environment }

    // The folders that the user added in Settings for rounds to read (ReviewsConfig.folders).
    package var addedFolders: [String] = []

    // The check on what a round is about to send, with the variables that its commands didn't get
    // and the home of the user by each of its paths.
    func outgoing(home: URL) -> OutgoingCheck {
        let home = home.plainPath
        return OutgoingCheck(environment: environment, homes: [home, RealPath.of(home) ?? home])
    }

    // The places that the earlier rounds of the PR were refused, for the next one.
    func refusedBefore(_ pr: PRKey) -> [RefusedPlace] {
        store.state.prs[pr]?.checksNote?.refused ?? []
    }

    // True when the turn's settings or another flag differ from those of the PR's session, so the
    // turn starts a new one.
    func hasOtherFlags(_ turn: MineTurn) -> Bool {
        ref(turn.pr, .request).map { $0.profile != Self.profile(turn) } ?? false
    }

    // Empty the list of refused places and keep what the row says.
    func forgetRefused(_ pr: PRKey) async {
        guard let note = store.state.prs[pr]?.checksNote, !note.refused.isEmpty else { return }
        await keepNote(note.tip.map { ChecksNote(tip: $0, refused: []) }, for: pr)
    }

    // What the user should know about the checks of the turn that ended, or nil for nothing.
    func keepNote(_ note: ChecksNote?, for pr: PRKey) async {
        guard store.state.prs[pr]?.checksNote != note else { return }
        await store.update { state in
            guard state.prs[pr] != nil else { return }
            state.prs[pr]?.checksNote = note
        }
    }

    // The row of a session by its ID, also of one that stopped.
    func anyRow(id: String) -> SessionRow? {
        registry.rows.first { $0.sessionId == id }
    }

    // The text input that a turn gets now. A test reads it.
    package var currentInput: (any PromptInput)? { input() }

    // MARK: - The idle stop

    // Follow the rows for the idle stops and the ends of the turns until stop().
    package func start() {
        guard idleFollow == nil else { return }
        let registry = registry
        // The end of the first look for terminals counts as a change, as checkIdle waits for it.
        let changes = Observations { (registry.rows, registry.knowsTerminals) }
        idleFollow = Task { [weak self] in
            for await (rows, _) in changes {
                self?.checkIdle(rows)
                self?.checkTurns(rows)
            }
        }
    }

    // Each request session whose row is free now, and was not free with this last activity at the
    // last change, ended a turn: requestFree gets its PR.
    private func checkTurns(_ rows: [SessionRow]) {
        var free: [String: Int] = [:]
        for (pr, state) in store.state.prs {
            guard let id = state.requestSession?.sessionID.text,
                let row = rows.first(where: { $0.sessionId == id }), Self.isFree(row)
            else { continue }
            free[id] = row.lastActivity
            if freeAt[id] != row.lastActivity { requestFree(pr) }
        }
        freeAt = free
    }

    // True once the follow has seen this row free, so the end of its turn has reached
    // requestFree. The follow runs in its own task and can lag the registry, so a test waits for
    // this before it acts on what the end of the turn started.
    package func sawFree(_ row: SessionRow) -> Bool {
        freeAt[row.sessionId] == row.lastActivity
    }

    // Stop the follow of the rows and the timer of the idle stops.
    package func stop() {
        idleFollow?.cancel()
        idleFollow = nil
        idleTimer.stop()
    }

    // Wait until each claude command of PRSessions that runs now ended.
    package func waitForEnd() async {
        for task in commands.values { await task.value }
    }

    // Run a claude command apart from a round, in a task that PRSessions keeps until its end.
    private func command(_ work: @escaping @MainActor () async -> Void) {
        commandCount += 1
        let number = commandCount
        commands[number] = Task { [weak self] in
            await work()
            self?.commands[number] = nil
        }
    }

    // The task of the timer of the next idle stop, or nil. A test waits for it.
    package var idleTimerTask: Task<Void, Never>? { idleTimer.task }

    // The PR's last review, when its findings can be asked for again.
    func runToUpdate(_ pr: PRKey) -> ReviewRun? {
        // A review that failed since had a session of its own.
        guard let prState = store.state.prs[pr], prState.lastError == nil,
            let mark = prState.recommendation, FindingsPlan.offers(mark),
            let run = store.files[pr].run(of: mark), run.base?.mergeBases.isEmpty == false
        else { return nil }
        return run
    }

    // Say which session is up in the PR Workspace, or nil for none. It counts as open, so it gets
    // no idle stop, and its 10 minutes start once it's gone from there.
    package func show(_ id: String?) {
        guard id != shown else { return }
        let last = shown
        shown = id
        if let id { idleStopped.remove(id) }
        guard let last else { return }
        lastShown[last] = now()
        if idleFollow != nil { checkIdle(registry.rows) }
    }

    // The turn of a good round ended. When a command that the agent started still runs, the session
    // goes at the end of the round (roundEnded).
    func turnEnded(id: String) {
        leftCommand[id] = anyRow(id: id).flatMap {
            SessionSignal($0) == .command ? $0.lastActivity : nil
        }
    }

    // A round of a PR of the user is over, and the state has its questions.
    func roundEnded() {
        if idleFollow != nil { checkIdle(registry.rows) }
    }

    // Stop each PR session with no round that is idle with no box for idleStop, one time, and one
    // that a good round left with a command at once. Then plan the check at the earliest next end
    // of the idle time. After a restart of Bifrost a session counts as idle since its start, so
    // nothing stops before the first look for terminals is done. A stop would take the text that
    // the user is typing with it, so a session with some waits for the next check.
    private func checkIdle(_ rows: [SessionRow]) {
        guard registry.knowsTerminals else { return }
        let time = now()
        var next: Date?
        for (pr, state) in store.state.prs
        where state.round == nil && state.questions.values.allSatisfy(\.isQuiet) {
            for ref in [state.reviewSession, state.requestSession].compactMap({ $0 }) {
                guard let row = rows.first(where: { $0.sessionId == ref.sessionID.text }) else {
                    continue
                }
                if row.state == .working { idleStopped.remove(row.sessionId) }
                guard !Self.isYours(row, ref), row.sessionId != shown else { continue }
                let again = stopFailed[row.sessionId]?.addingTimeInterval(Self.idleStop.seconds)
                if SessionSignal(row) == .command, leftCommand[row.sessionId] == row.lastActivity {
                    if let wait = hasUnsentText(row) ? time + Self.idleStop.seconds : again,
                        wait > time
                    {
                        next = min(next ?? wait, wait)
                        continue
                    }
                    leftCommand[row.sessionId] = nil
                    Self.logger.info(
                        "A round of \(pr.text, privacy: .private) left a command, so it stops.")
                    stopLater(row.sessionId, leftCommand: row.lastActivity)
                    continue
                }
                guard Self.isFree(row), !idleStopped.contains(row.sessionId) else { continue }
                let active = Date(timeIntervalSince1970: Double(row.lastActivity) / 1000)
                var end = max(active, lastShown[row.sessionId] ?? active)
                    .addingTimeInterval(Self.idleStop.seconds)
                end = max(end, again ?? end)
                // A review session can't be resumed, so what you've talked about would go with it.
                if ref == state.reviewSession, let talk = runToUpdate(pr)?.lastTalk(row) {
                    end = max(end, talk.addingTimeInterval(ReviewRounds.answerLimit.seconds))
                }
                if end <= time, hasUnsentText(row) { end = time + Self.idleStop.seconds }
                guard end <= time else {
                    next = min(next ?? end, end)
                    continue
                }
                idleStopped.insert(row.sessionId)
                lastShown[row.sessionId] = nil
                Self.logger.info(
                    "A PR session of \(pr.text, privacy: .private) was idle, so Bifrost stops it.")
                stopLater(row.sessionId)
            }
        }
        guard let next else {
            idleTimer.stop()
            return
        }
        let registry = registry
        idleTimer.start(after: .seconds(next.timeIntervalSince(time))) { [weak self] in
            self?.checkIdle(registry.rows)
        }
    }

    // leftCommand: the note of the command that it's stopped for (turnEnded).
    private func stopLater(_ id: String, leftCommand note: Int? = nil) {
        stopFailed[id] = nil
        command { [weak self, actions] in
            do throws(ActionRefusal) {
                _ = try await actions.run(.stop(id))
            } catch {
                Self.logger.error(
                    "Bifrost couldn't stop a PR session. \(error.message, privacy: .private)")
                guard let self else { return }
                stopFailed[id] = now()
                idleStopped.remove(id)
                if leftCommand[id] == nil { leftCommand[id] = note }
                if idleFollow != nil { checkIdle(registry.rows) }
            }
        }
    }

    // Whether the prompt of the session holds text that nobody sent, by the guess that a send into
    // a chat goes by.
    private func hasUnsentText(_ row: SessionRow) -> Bool {
        input()?.hasUnsentText(row.sessionId) ?? false
    }

    // MARK: - The start

    // The name of a new session of the PR: the short name, or the name with the owner when a
    // row has the short name.
    package func name(_ pr: PRKey, _ kind: PRSessionKind) -> String {
        let inUse = Set(registry.rows.flatMap { [$0.name, $0.claudeName] })
        return SessionNames.free(pr, kind, inUse: inUse, testPrefix: testPrefix)
    }

    // Start the session of the round in the folder, after the remove of the earlier session of
    // the PR and kind. args hold the name after --name. The result is the row of the new
    // session. A trust error gives notTrusted; each other failure gives startFailed with the text
    // of claude.
    // The start waits for the end of claude also after a stop, so its output is complete. A
    // start that failed, timed out or stopped after claude gave the short ID of a session still
    // made that session, so the session goes (removeLater): no session of a round runs with no
    // round.
    package func start(
        _ pr: PRKey, _ kind: PRSessionKind, args: [String], in folder: URL
    ) async throws(RoundFailure) -> SessionRow {
        guard let at = args.firstIndex(of: "--name"), args.indices.contains(at + 1) else {
            throw .startFailed(.unknown)
        }
        let name = args[at + 1]
        await remove(pr, kind)
        if Task.isCancelled { throw .stopped }
        expectName(name)
        let result = await claude.run(
            args, directory: folder.path(percentEncoded: false), timeout: Self.startLimit,
            killSignal: .terminate, terminateGrace: Self.stopGrace, waitsForEnd: true)
        let started = ClaudeOutput.shortId(result.stdout)
        if ClaudeOutput.isTrustError(result.stdout) || ClaudeOutput.isTrustError(result.stderr) {
            failedStart(started, name: name)
            throw .notTrusted
        }
        guard result.succeeded, let shortID = started else {
            Self.logger.error(
                """
                The PR session of \(pr.text, privacy: .private) did not start. \
                \(ClaudeOutput.claudeFailure(result).message, privacy: .private)
                """)
            if started == nil, result.end == .cancelled {
                Self.logger.notice(
                    """
                    A stop ended the start of a PR session of \(pr.text, privacy: .private) \
                    before claude gave its short ID.
                    """)
            }
            failedStart(started, name: name)
            throw .startFailed(StepReason(ClaudeOutput.claudeFailure(result)))
        }
        let row: SessionRow
        do throws(RowWaitError) {
            row = try await waitForRow(shortID)
        } catch {
            // The session can still run: it goes, so no session of a round runs with no round.
            removeLater(shortID, name: name)
            throw error == .timeout ? .startFailed(Self.neverListed) : .stopped
        }
        registry.markPrSession(row.sessionId)
        registry.markStarted(row.sessionId)
        if let id = SessionID(row.sessionId) {
            let ref = SessionRef(sessionID: id, name: name, shortID: shortID)
            await store.update { state in
                var prState = state.prs[pr] ?? PRState()
                // The rounds on a PR of the user share its request session.
                switch kind {
                case .review: prState.reviewSession = ref
                case .request, .conflict, .ci: prState.requestSession = ref
                }
                state.prs[pr] = prState
            }
        }
        return row
    }

    // The row of the session that claude just started or resumed. The list is read at once. On a
    // busy Mac one read can take longer than the whole wait, so the wait goes on for a while until
    // a list that started after the session is there and doesn't have it.
    private func waitForRow(_ shortID: ShortID) async throws(RowWaitError) -> SessionRow {
        let before = registry.startedLists
        let limit = timeline.now() + Self.listWait
        command { [registry] in _ = await registry.checkActive() }
        while true {
            do throws(RowWaitError) {
                return try await registry.waitForRow(timeout: Self.rowWait) {
                    $0.shortId == shortID && $0.kind == .owned && $0.state != .parked
                        && $0.pid != nil
                }
            } catch {
                guard error == .timeout, registry.appliedListTurn <= before,
                    timeline.now() < limit
                else { throw error }
            }
        }
    }

    // A start that failed. A session that claude made (it gave the short ID) goes. With no
    // session, the name goes from the registry at once: a later row with this name must not get
    // the PR rule, because it can be a session of the user.
    private func failedStart(_ started: ShortID?, name: String) {
        if let started {
            removeLater(started, name: name)
        } else {
            registry.releasePrSession(name)
        }
    }

    // A session whose start ran but whose round ended first: stop and delete it by its short ID,
    // in a command task of PRSessions, because the task of the round can end first. The name goes
    // from the registry also when the delete fails: no round holds the session, and a later row
    // with the name can be a session of the user. A nil name stays: another session has it. A
    // start that expected the name while the delete ran keeps it: the start owns the name now.
    private func removeLater(_ shortID: ShortID, name: String?) {
        let (claude, registry) = (claude, registry)
        let claim = name.map { nameClaims[$0, default: 0] }
        command { [weak self] in
            _ = await claude.run(["stop", shortID.text], timeout: Self.startLimit)
            _ = await claude.run(["rm", shortID.text], timeout: Self.startLimit)
            guard let name else { return }
            if let self, self.nameClaims[name, default: 0] != claim { return }
            registry.releasePrSession(name)
        }
    }

    // The registry expects the name as a PR session, and the claim count of the name grows.
    private func expectName(_ name: String) {
        nameClaims[name, default: 0] += 1
        registry.expectPrSession(name)
    }

    // MARK: - The turns of a PR of the user

    // Begin a turn of the request session of the PR in the worktree. prepare makes the turn: the
    // worktree at the head, the files of the round and the sandbox. It changes the folders of the
    // session, so the turn runs it only when no person can use the session: the session is free
    // (idle with no box), stopped or gone, or the row is not the session of the PR. A session
    // that stays busy never sees a change of its folders. The first rule that holds:
    // 0. Another session that works in the worktree (isCopyInUse) gives sessionBusy at once.
    // 1. A new session (the old one goes, then prepare): no session, no row of the session, or a
    //    row that is not the session of the PR in the worktree (isSession). A renamed session is
    //    the user's own, so it stays, and the new one starts after the wait of 2.
    // 2. The wait (waitForTurn), busyWait at most from the start of the turn, else sessionBusy.
    //    A working row and a row with a box wait: a person can work in the session or answer
    //    its box. A parked row that a list still shows as active waits too.
    // 3. At the first free or stopped row, prepare. Then a new session (the old one goes) after
    //    maxRounds rounds, for a worktree that Bifrost made again, and for other flags (a resume
    //    can't change them). A row that is not free after the preparation (a person typed) gives
    //    sessionBusy, and nothing changes the folders again.
    // 4. A free row gets the prompt (type). A prompt box at the send goes back to the wait. No
    //    input or another refusal stops the session, and the wait then waits for the stopped row,
    //    rowWait at least: a list can show the stopped row late.
    // 5. A stopped row resumes (resume).
    // A turn that it prepared and that waited again (a prompt box at the send, a stop, a resume
    // that did not go) runs recheck before the next send, resume or new session: a person can
    // change the folders in that time, and recheck refuses the turn then. A new session before
    // the preparation also runs recheck first, before the old session goes.
    // Then the state keeps the session with the profile and one more round.
    // answersYou: the round takes an answer or notes of the user, so a session that only a command
    // keeps busy is stopped for it and resumed (leavesCommand), as it is for any round while it's
    // up in the PR Workspace. One that can't be stopped is busy.
    package func beginTurn(
        _ pr: PRKey, worktree: URL, answersYou: Bool = false,
        prepare: () async throws(RoundFailure) -> MineTurn,
        recheck: () async throws(RoundFailure) -> Void = {}
    ) async throws(RoundFailure) -> BegunTurn {
        let known = ref(pr, .request)
        if await isCopyInUse(worktree, besides: known) { throw .sessionBusy }
        guard let ref = known else { return try await startFresh(pr, prepare, recheck) }
        let id = ref.sessionID.text
        guard let row = registry.rows.first(where: { $0.sessionId == id }) else {
            return try await startFresh(pr, prepare, recheck, because: "no row")
        }
        // A renamed session stays, so the new one waits below until nobody works in it.
        let isRenamed = row.name != ref.name
        guard await isSession(row, of: ref, in: worktree) || isRenamed else {
            return try await startFresh(pr, prepare, recheck, because: "another session")
        }
        var deadline = timeline.now() + Self.busyWait
        // The last refused send or failed resume: the wait needs something new after it.
        var last: Refused?
        var stoppedIt = false
        // The turn and its profile, after the preparation.
        var prepared: (turn: MineTurn, profile: String)?
        while true {
            let waited = await waitForTurn(
                ref, until: deadline, after: last, stoppedIt: stoppedIt, answersYou: answersYou)
            // A turn that is prepared already waited again: the folders can have changed.
            let again = prepared != nil
            switch waited {
            case .free(var free):
                guard Self.keepsIdentity(free, of: ref) else {
                    if let prepared {
                        try await recheck()
                        return try await startFresh(prepared.turn, because: "another session")
                    }
                    return try await startFresh(pr, prepare, recheck, because: "another session")
                }
                if again { try await recheck() }
                if prepared == nil {
                    let made = try await prepareTurn(prepare, ref: ref)
                    if let reason = made.newSession {
                        // The new session removes the old one: only when nobody uses it.
                        try checkNobodyUses(id, after: "prepared the turn")
                        return try await startFresh(made.turn, because: reason)
                    }
                    prepared = (made.turn, made.profile)
                    // A person can type into the session during the preparation.
                    guard let now = registry.rows.first(where: { $0.sessionId == id }),
                        Self.isFree(now), Self.keepsIdentity(now, of: ref)
                    else {
                        Self.logger.notice(
                            """
                            The session of \(pr.text, privacy: .private) got busy while Bifrost \
                            prepared the turn.
                            """)
                        throw .sessionBusy
                    }
                    free = now
                }
                guard let turn = prepared?.turn else { throw .startFailed(.unknown) }
                switch try await type(turn, ref: ref, into: free) {
                case .begun(let begun): return begun
                case .prompt: last = Refused(row: free, lists: registry.startedLists)
                case .failed:
                    await stop(id: id)
                    stoppedIt = true
                    // With a hidden window, a list shows the stopped row only after up to 15 s.
                    // A deadline before that would give a new session, which loses the history.
                    deadline = max(deadline, timeline.now() + Self.rowWait)
                }
            case .stopped(let parked):
                guard Self.keepsIdentity(parked, of: ref) else {
                    if let prepared {
                        try await recheck()
                        return try await startFresh(prepared.turn, because: "another session")
                    }
                    return try await startFresh(pr, prepare, recheck, because: "another session")
                }
                if again { try await recheck() }
                if prepared == nil {
                    let made = try await prepareTurn(prepare, ref: ref)
                    if let reason = made.newSession {
                        // A person can resume the session during the preparation.
                        try checkNobodyUses(id, after: "prepared the turn")
                        return try await startFresh(made.turn, because: reason)
                    }
                    prepared = (made.turn, made.profile)
                }
                guard let ready = prepared else { throw .startFailed(.unknown) }
                if let begun = try await resume(ready.turn, ref: ref, profile: ready.profile) {
                    return begun
                }
                last = Refused(row: parked)
            case .gone:
                if let prepared {
                    try await recheck()
                    return try await startFresh(prepared.turn, because: "no row")
                }
                return try await startFresh(pr, prepare, recheck, because: "no row")
            case .command:
                // Another stop of it may still go on, and the list can be some seconds old.
                await waitForEnd()
                guard case .applied = await registry.checkActive() else { throw .sessionBusy }
                if Task.isCancelled { throw .stopped }
                guard let now = anyRow(id: id), leavesCommand(now, ref, answersYou: answersYou)
                else { continue }
                guard await end(pr, .request) else { throw .sessionBusy }
                Self.logger.info(
                    """
                    Bifrost stopped a command in the session of \(pr.text, privacy: .private) \
                    for its next round.
                    """)
                // As after a failed send, a list can show the stopped row late.
                deadline = max(deadline, timeline.now() + Self.rowWait)
            case .busy:
                if stoppedIt, let prepared {
                    try await recheck()
                    return try await startFresh(prepared.turn, because: "no stop")
                }
                throw .sessionBusy
            case .cancelled: throw .stopped
            }
        }
    }

    // The turn of the preparation and its profile, and the reason for a new session, or nil when
    // the turn can go to the session of the ref.
    private func prepareTurn(
        _ prepare: () async throws(RoundFailure) -> MineTurn, ref: SessionRef
    ) async throws(RoundFailure) -> (turn: MineTurn, profile: String, newSession: String?) {
        if Task.isCancelled { throw .stopped }
        let turn = try await prepare()
        if Task.isCancelled { throw .stopped }
        let profile = Self.profile(turn)
        let reason: String? =
            if ref.rounds >= Self.maxRounds {
                "it ran its rounds"
            } else if !turn.worktree.isKept {
                "a new worktree"
            } else if ref.profile != profile {
                "other flags"
            } else {
                nil
            }
        return (turn, profile, reason)
    }

    // The arguments of the start of a request session for the turn.
    private static func startArgs(_ turn: MineTurn, name: String) -> [String] {
        PRSessionArgs.request(
            name: name, model: turn.model, inputFolder: turn.inputFolder, skills: turn.skills,
            settings: turn.settings, prompt: turn.prompt)
    }

    // The profile of the start arguments of the turn.
    private static func profile(_ turn: MineTurn) -> String {
        PRSessionArgs.profile(startArgs(turn, name: ""))
    }

    // Rule 1 before the preparation: recheck, then the old session goes, then prepare, then a
    // new session. recheck runs first, so a turn that the safety net stops keeps the old session,
    // and the person can still use it.
    private func startFresh(
        _ pr: PRKey, _ prepare: () async throws(RoundFailure) -> MineTurn,
        _ recheck: () async throws(RoundFailure) -> Void, because reason: String? = nil
    ) async throws(RoundFailure) -> BegunTurn {
        if Task.isCancelled { throw .stopped }
        try await recheck()
        logNewSession(pr, reason)
        await remove(pr, .request)
        if Task.isCancelled { throw .stopped }
        return try await startNew(try await prepare())
    }

    // A new session for a turn that is prepared: the old session goes first.
    private func startFresh(
        _ turn: MineTurn, because reason: String
    ) async throws(RoundFailure) -> BegunTurn {
        if Task.isCancelled { throw .stopped }
        logNewSession(turn.pr, reason)
        await remove(turn.pr, .request)
        return try await startNew(turn)
    }

    // The reason of a new session that replaces one goes to the log.
    private func logNewSession(_ pr: PRKey, _ reason: String?) {
        guard let reason else { return }
        Self.logger.notice(
            """
            The session of \(pr.text, privacy: .private) starts again: \
            \(reason, privacy: .public).
            """)
    }

    // A new session of the turn, with the prompt. The state keeps it with the profile and one
    // round.
    private func startNew(_ turn: MineTurn) async throws(RoundFailure) -> BegunTurn {
        if Task.isCancelled { throw .stopped }
        let startedAt = timeline.now()
        let row = try await start(
            turn.pr, .request, args: Self.startArgs(turn, name: name(turn.pr, .request)),
            in: turn.worktree.url)
        if let id = SessionID(row.sessionId), let ref = ref(turn.pr, .request),
            ref.sessionID == id
        {
            var counted = ref
            counted.profile = Self.profile(turn)
            counted.rounds = 1
            await keep(turn.pr, counted, replacing: id)
        }
        return BegunTurn(row: row, startedAt: startedAt, how: .started)
    }

    // A live row that is idle with no box: no person uses the session now. One whose command or
    // agent still runs isn't free, as that can wake it at any time.
    static func isFree(_ row: SessionRow) -> Bool {
        row.state == .idle && row.alert == .none && SessionSignal(row) == .idle
    }

    // Read the row of the session again before a step that removes the session: the row must be
    // free, stopped or gone. Else a person uses the session (for example a person typed, or
    // resumed it, while Bifrost prepared the turn), and the turn fails as busy. after names the
    // step for the log.
    private func checkNobodyUses(_ id: String, after step: String) throws(RoundFailure) {
        guard let row = registry.rows.first(where: { $0.sessionId == id }),
            !Self.isFree(row), !Self.isStopped(row)
        else { return }
        Self.logger.notice(
            """
            A PR session got busy while Bifrost \(step, privacy: .public), so Bifrost keeps it.
            """)
        throw .sessionBusy
    }

    // True when another session works in the worktree or shows a box there, such as one that the
    // user made their own. Two agents would write in the same files.
    private func isCopyInUse(_ worktree: URL, besides ref: SessionRef?) async -> Bool {
        await Self.isAny(
            registry.rows.filter {
                SessionSignal($0) != .idle && $0.sessionId != ref?.sessionID.text
            }, in: worktree)
    }

    // True once the stopped sessions have been read. Before that one can be anywhere.
    package var knowsStopped: Bool { registry.knowsStopped }

    // True when a session of the user's has its folder in the worktree, running or stopped: the
    // PR's own when they made it theirs, or any other one that Bifrost didn't start for a PR.
    // Without the worktree that session couldn't go on. Only sure once knowsStopped is true.
    package func isUsersPlace(_ pr: PRKey, _ worktree: URL) async -> Bool {
        let state = store.state.prs[pr]
        let refs = [state?.reviewSession, state?.requestSession].compactMap { $0 }
        return await Self.isAny(
            registry.rows.filter { row in
                guard let ref = refs.first(where: { $0.sessionID.text == row.sessionId }) else {
                    return !row.prSession || row.inTerminal
                }
                return Self.isYours(row, ref)
            }, in: worktree)
    }

    // True when one of the rows has its folder in the worktree.
    private static func isAny(_ rows: [SessionRow], in worktree: URL) async -> Bool {
        let folders = rows.map(\.cwd)
        guard !folders.isEmpty else { return false }
        let tree = worktree.plainPath
        return await BlockingExecutor.run {
            guard let tree = RealPath.of(tree) else { return false }
            return folders.contains { folder in
                RealPath.of(folder).map { FolderRule.isInside($0, tree) } ?? false
            }
        }
    }

    // True when the session is the user's own now: they gave it another name, or a terminal has it
    // open. Bifrost doesn't stop or delete it, and a round that can't go on in it starts another.
    private static func isYours(_ row: SessionRow, _ ref: SessionRef) -> Bool {
        row.name != ref.name || row.inTerminal
    }

    // True when the session of the PR and kind is the user's own.
    func isYours(_ pr: PRKey, _ kind: PRSessionKind) -> Bool {
        guard let ref = ref(pr, kind), let row = anyRow(id: ref.sessionID.text) else {
            return false
        }
        return Self.isYours(row, ref)
    }

    // True while a terminal has the session open.
    func isInTerminal(id: String) -> Bool { anyRow(id: id)?.inTerminal ?? false }

    // isInTerminal for the session of the PR and kind.
    func isInTerminal(_ pr: PRKey, _ kind: PRSessionKind) -> Bool {
        ref(pr, kind).map { isInTerminal(id: $0.sessionID.text) } ?? false
    }

    // True when a person can use the session now: its row runs, and it works or shows a box.
    // Then Bifrost does not reset the worktree of the session.
    package func inUse(id: String) -> Bool {
        guard let row = registry.rows.first(where: { $0.sessionId == id }), row.state != .parked
        else { return false }
        return !Self.isFree(row)
    }

    // inUse for the request session of the PR.
    package func requestInUse(_ pr: PRKey) -> Bool {
        ref(pr, .request).map { inUse(id: $0.sessionID.text) } ?? false
    }

    // True while a round would have to wait for the request session of the PR: it works, shows a
    // box or has text that nobody sent. A command that the round may stop doesn't count.
    func holdsUpRounds(_ pr: PRKey) -> Bool {
        guard let ref = ref(pr, .request), let row = row(pr, .request) else { return false }
        if Self.isFree(row), !hasUnsentText(row) { return false }
        return !leavesCommand(row, ref, answersYou: false)
    }

    // inUse after a fresh poll of the active list, for a step that moves the worktree away.
    // The registry polls only each few seconds, so a turn that a person just started can be
    // missing in its rows. A poll that fails counts as in use.
    package func inUseNow(_ pr: PRKey, _ kind: PRSessionKind) async -> Bool {
        guard let ref = ref(pr, kind) else { return false }
        guard case .applied = await registry.checkActive() else { return true }
        return inUse(id: ref.sessionID.text)
    }

    // True when the row is the session of the ref in the worktree: the same session ID, an owned
    // session with the mark of a PR session, the same name, and the worktree as its folder (real
    // paths). Only then does a turn type into the session or resume it.
    private func isSession(_ row: SessionRow, of ref: SessionRef, in worktree: URL) async -> Bool {
        guard row.sessionId == ref.sessionID.text, Self.keepsIdentity(row, of: ref) else {
            return false
        }
        let (cwd, tree) = (row.cwd, worktree.plainPath)
        let real = await BlockingExecutor.run { (RealPath.of(cwd), RealPath.of(tree)) }
        guard let folder = real.0 else { return false }
        return folder == real.1
    }

    // The fields of the identity that can change while the session runs: the kind, the mark of
    // a PR session and the name (a rename). The session ID and the folder do not change.
    private static func keepsIdentity(_ row: SessionRow, of ref: SessionRef) -> Bool {
        row.kind == .owned && row.prSession && row.name == ref.name
    }

    // True when the turn of the session is over, only a command that it left still runs, and
    // a round may stop it: for an answer of the user, or while it's up in the PR Workspace, where
    // the user sees it happen. Not one that's theirs or has text they haven't sent. Before the
    // first look for terminals nobody can tell.
    private func leavesCommand(_ row: SessionRow, _ ref: SessionRef, answersYou: Bool) -> Bool {
        registry.knowsTerminals && SessionSignal(row) == .command
            && (answersYou || row.sessionId == shown)
            && Self.keepsIdentity(row, of: ref) && !Self.isYours(row, ref) && !hasUnsentText(row)
    }

    // The last send that the session refused, or the last resume that didn't go.
    private struct Refused {
        // The row then. A changed one says something new.
        var row: SessionRow
        // The lists that had started by then, when the reason may never have been in the row (text
        // that nobody sent, or a list that couldn't be read). A later list then counts as new too.
        var lists: Int?
    }

    // How the wait for the session of a turn ended.
    private enum TurnWait {
        // A live row that is idle with no box.
        case free(SessionRow)
        // A row that is stopped (isStopped).
        case stopped(SessionRow)
        // Only a command that a turn left keeps the session busy (leavesCommand).
        case command
        case gone
        // The deadline came first.
        case busy
        case cancelled
    }

    // Wait until the row of the session can take the turn, or the deadline: a live row that is
    // idle with no box and no unsent text, or a stopped row. After a refusal it waits for something
    // new. stoppedIt: this turn stopped the session, so a row that still looks idle is from before
    // that. The wait checks again at each change of the row and each list (Observations) and at the
    // deadline (one TimerSlot). Nothing ticks.
    private func waitForTurn(
        _ ref: SessionRef, until deadline: Duration, after last: Refused?, stoppedIt: Bool,
        answersYou: Bool
    ) async -> TurnWait {
        let id = ref.sessionID.text
        let (wakes, wake) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let registry = registry
        let changes = Observations {
            (
                registry.rows.first { $0.sessionId == id }, registry.knowsTerminals,
                registry.appliedListTurn
            )
        }
        let follow = Task {
            for await _ in changes { wake.yield() }
        }
        let timer = TimerSlot(clock: awake)
        defer {
            follow.cancel()
            timer.stop()
            wake.finish()
        }
        timer.start(after: max(deadline - timeline.now(), .zero)) { wake.yield() }
        wake.yield()
        for await _ in wakes {
            guard let row = registry.rows.first(where: { $0.sessionId == id }) else {
                return .gone
            }
            let isNew = last.map { last in
                row != last.row || last.lists.map { registry.appliedListTurn > $0 } == true
            }
            if isNew != false {
                if Self.isStopped(row) { return .stopped(row) }
                if Self.isFree(row), !stoppedIt, !hasUnsentText(row) { return .free(row) }
                if leavesCommand(row, ref, answersYou: answersYou) { return .command }
            }
            if timeline.now() >= deadline { return .busy }
        }
        return .cancelled
    }

    // How the send of a prompt ended.
    private enum Typed {
        case begun(BegunTurn)
        // A prompt box refused the text: the turn waits again.
        case prompt
        // No input, or another refusal: the turn stops the session and resumes it.
        case failed
    }

    // Type the prompt into the live session. An Interrupt of the user (a cancelled send) stops
    // the turn: the session stays as the user left it.
    private func type(
        _ turn: MineTurn, ref: SessionRef, into row: SessionRow
    ) async throws(RoundFailure) -> Typed {
        guard let input = input() else {
            Self.logger.notice("Bifrost has no input for a PR session yet, so it resumes it.")
            return .failed
        }
        if Task.isCancelled { throw .stopped }
        let startedAt = timeline.now()
        do throws(InputRefusal) {
            try await input.send(row.sessionId, turn.prompt)
        } catch .prompt {
            return .prompt
        } catch .unchecked {
            // A prompt can be open that no list showed yet, so the turn waits like behind one.
            return .prompt
        } catch .unsent {
            // A stop would lose the text that the user is typing, so the turn waits here too.
            return .prompt
        } catch .cancelled {
            throw .stopped
        } catch .unconfirmed {
            // It may well have it, so typing it again after a resume could be the second time.
            Self.logger.notice("A PR session may not have its prompt, so Bifrost waits for it.")
        } catch {
            Self.logger.error(
                """
                Bifrost couldn't type into the session of \(turn.pr.text, privacy: .private), \
                so it resumes it. \(error.message, privacy: .public)
                """)
            return .failed
        }
        var counted = ref
        counted.rounds += 1
        await keep(turn.pr, counted, replacing: ref.sessionID)
        return .begun(BegunTurn(row: row, startedAt: startedAt, how: .typed))
    }

    // A parked row with no process that no session list shows as active. Only such a row
    // resumes: a resume of a session that runs starts a copy.
    private static func isStopped(_ row: SessionRow) -> Bool {
        row.state == .parked && row.pid == nil && !row.listedActive
    }

    // Resume the stopped session in the worktree, with no start flag, through the steps of a
    // start: the registry expects the name, the short ID comes from the output, and the row gets
    // the mark. The row is read again just before the run, with no wait in between, and only a
    // stopped row resumes: else the result is nil. The note of claude must name the woken
    // session and each limit; else the woken session goes and the turn fails, because the
    // session can run without its sandbox. A new session ID makes the old session go by its
    // short ID, and the name stays. A trust error gives notTrusted. A stop during the run or the
    // row wait stops the woken session and keeps it. Another failure gives rule 1.
    private func resume(
        _ turn: MineTurn, ref: SessionRef, profile: String
    ) async throws(RoundFailure) -> BegunTurn? {
        guard let row = registry.rows.first(where: { $0.sessionId == ref.sessionID.text }),
            Self.isStopped(row)
        else { return nil }
        guard let id = row.continueId, let old = row.shortId ?? ref.shortID else {
            return try await startFresh(turn, because: "no resume ID")
        }
        if Task.isCancelled { throw .stopped }
        expectName(ref.name)
        let startedAt = timeline.now()
        let result = await claude.run(
            PRSessionArgs.resume(id, prompt: turn.prompt),
            directory: turn.worktree.url.path(percentEncoded: false), timeout: Self.startLimit,
            killSignal: .terminate, terminateGrace: Self.stopGrace, waitsForEnd: true)
        let woken = ClaudeOutput.shortId(result.stdout)
        if ClaudeOutput.isTrustError(result.stdout) || ClaudeOutput.isTrustError(result.stderr) {
            if let woken { stopWoken(woken, old: old) }
            throw .notTrusted
        }
        if Task.isCancelled {
            if let woken { stopWoken(woken, old: old) }
            throw .stopped
        }
        guard result.succeeded, let shortID = woken else {
            Self.logger.error(
                """
                The session of \(turn.pr.text, privacy: .private) did not resume. \
                \(ClaudeOutput.claudeFailure(result).message, privacy: .private)
                """)
            if let woken { await dropResumed(turn.pr, ref, woken: woken, old: old) }
            return try await startFresh(turn, because: "no resume")
        }
        let note = PRSessionArgs.resumeNote(result.stdout + "\n" + result.stderr, session: shortID)
        guard note == .kept else {
            Self.logger.error(
                """
                The resumed session of \(turn.pr.text, privacy: .private) can lack its limits, \
                so Bifrost removes it. \(note.message, privacy: .private)
                """)
            await dropResumed(turn.pr, ref, woken: shortID, old: old)
            throw .startFailed(
                StepReason("The old session came back without its limits. \(note.message)"))
        }
        let resumed: SessionRow
        do throws(RowWaitError) {
            resumed = try await waitForRow(shortID)
        } catch .timeout {
            await dropResumed(turn.pr, ref, woken: shortID, old: old)
            return try await startFresh(turn, because: "no resumed row")
        } catch {
            stopWoken(shortID, old: old)
            throw .stopped
        }
        registry.markPrSession(resumed.sessionId)
        registry.markStarted(resumed.sessionId)
        if shortID != old { removeLater(old, name: nil) }
        if let resumedID = SessionID(resumed.sessionId) {
            let counted = SessionRef(
                sessionID: resumedID, name: ref.name, shortID: shortID, profile: profile,
                rounds: ref.rounds + 1)
            await keep(turn.pr, counted, replacing: ref.sessionID)
        }
        self.resumed(resumed.sessionId)
        return BegunTurn(row: resumed, startedAt: startedAt, how: .resumed)
    }

    // A resume that a trust error or a stop ended after claude woke a session: the session
    // stops, and the session of the PR stays. A new session goes.
    private func stopWoken(_ woken: ShortID, old: ShortID) {
        guard woken == old else {
            removeLater(woken, name: nil)
            return
        }
        let claude = claude
        command { _ = await claude.run(["stop", woken.text], timeout: Self.startLimit) }
    }

    // A resume that failed after claude woke a session: the woken session and the old one go by
    // their short IDs, and the state forgets the session. The rows can still show the woken
    // session as parked, so the remove does not go through the session commands.
    private func dropResumed(_ pr: PRKey, _ ref: SessionRef, woken: ShortID, old: ShortID) async {
        removeLater(woken, name: ref.name)
        if woken != old { removeLater(old, name: nil) }
        idleStopped.remove(ref.sessionID.text)
        await forget(pr, .request, ref)
    }

    // Keep the session of a turn in the state, in the place of the session with the ID old. A
    // remove that ran in between keeps its result.
    private func keep(_ pr: PRKey, _ ref: SessionRef, replacing old: SessionID) async {
        await store.update { state in
            guard var prState = state.prs[pr], prState.requestSession?.sessionID == old else {
                return
            }
            prState.requestSession = ref
            state.prs[pr] = prState
        }
    }

    // MARK: - The end of the turn

    // Wait until the turn of the session with this row ID ends (RoundEnd). After a restart, the
    // round knows only the ID of its session, and the rows can lack it. check gives the value of
    // the bytes of the result file when they pass the check of the round, else nil. The end
    // gives the value that the last check accepted: ended at the end of the turn, blocked at a
    // prompt. The time limit gives timeout, and a session that went or a cancel gives stopped.
    // begun: the row of the session when the turn began (BegunTurn.row), or nil after a restart.
    // An idle row with a later busy sample (lastBusyAt) worked in the turn, also when the wait
    // did not see it work. With no begun row, the first row of the wait gives the start.
    // refusal: why the bytes of a file that check refused break the form. The session then gets
    // that text one time and the turn goes on, within the same time limit. nil for a round that
    // went on after a restart, as nothing says whether it had its correction.
    // questions: with it, a question doesn't end the turn. The wait then stands still until you've
    // answered, for at most a time of its own (QuestionWait), which is a time on the wall.
    package func waitForTurnEnd<Accepted: Sendable>(
        id: String, startedAt: Duration, resultFile: URL, limit: Duration,
        begun: SessionRow? = nil, check: @escaping @Sendable (Data) -> Accepted?,
        refusal: (@Sendable (Data) -> ResultRefusal?)? = nil,
        questions: QuestionWait? = nil
    ) async throws(RoundFailure) -> TurnEnd<Accepted> {
        let (wakes, wake) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let registry = registry
        let changes = Observations {
            (registry.rows.first { $0.sessionId == id }, registry.appliedListTurn)
        }
        let follow = Task {
            for await _ in changes { wake.yield() }
        }
        let watch = FileWatch(
            file: resultFile.path(percentEncoded: false),
            folder: resultFile.deletingLastPathComponent().path(percentEncoded: false),
            label: "bifrost.result-watch", changed: { wake.yield() })
        watch.start()
        let timer = TimerSlot(clock: awake)
        let answerTimer = TimerSlot(clock: clock)
        defer {
            follow.cancel()
            watch.stop()
            timer.stop()
            answerTimer.stop()
            wake.finish()
        }
        let rowsSince = timeline.now()
        // The start without the time that went on questions, when the open one came, and the time
        // on the wall when its wait ends.
        var startedAt = startedAt
        var askedAt = questions?.askedAt
        var answerEnd =
            questions.map { wall.now() + ($0.askedAt ?? rowsSince) - rowsSince + $0.limit }
            ?? .zero
        var seenWorking = false
        var idleSince: Duration?
        // The latest busy sample that the wait knows of, and whether it knows the start of the
        // turn (the begun row, or the first row of the wait).
        var lastBusy = begun?.lastBusyAt
        var knowsStart = begun != nil
        // The count of the started session lists when the rule first ended the turn with no
        // result, in this idle time. Only a list that started later can confirm that end.
        var confirmAfter: Int?
        var mayCorrect = refusal != nil
        var result = ResultProbe(path: resultFile.path(percentEncoded: false), check: check)
        wake.yield()
        for await _ in wakes {
            let accepted = await result.accepted()
            let now = timeline.now()
            let row = registry.rows.first { $0.sessionId == id }
            var signal = row.map(SessionSignal.init)
            let idleBefore = idleSince
            var worked = signal == .working
            switch signal {
            case .working?:
                seenWorking = true
                idleSince = nil
            // It says nothing about this turn: the command can be left from the one before.
            case .command?:
                idleSince = nil
            case .prompt?:
                idleSince = nil
            case .idle?:
                // A busy sample after the last row that the wait saw: the session worked between
                // two wakes of the wait, and is idle again from now.
                if knowsStart, let busy = row?.lastBusyAt, busy > (lastBusy ?? Int.min) {
                    seenWorking = true
                    worked = true
                    idleSince = now
                }
                if idleSince == nil { idleSince = now }
            case nil:
                break
            }
            if let row {
                knowsStart = true
                if let busy = row.lastBusyAt { lastBusy = max(lastBusy ?? busy, busy) }
            }
            // Work, or a new idle time, needs a new confirm.
            if idleSince != idleBefore { confirmAfter = nil }
            if let questions, let asked = askedAt {
                if worked || accepted != nil {
                    startedAt += now - asked
                    askedAt = nil
                    answerTimer.stop()
                    await questions.answered()
                } else if row.map(Self.isStopped) != false {
                    // Nobody can answer a session that's gone.
                    signal = nil
                } else {
                    let left = answerEnd - wall.now()
                    guard left > .zero else { return .blocked(accepted: nil) }
                    timer.stop()
                    answerTimer.start(after: left) { wake.yield() }
                    continue
                }
            }
            let began = startedAt + (askedAt.map { now - $0 } ?? .zero)
            let check = RoundEnd.check(
                RoundEndInput(
                    row: signal, seenWorking: seenWorking, idleSince: idleSince,
                    startedAt: began, rowsSince: rowsSince, now: now,
                    resultReady: accepted != nil, limit: limit))
            switch check {
            case .ended where accepted == nil:
                // The settle time (or the time with no start) ended. A list that started after
                // now must still show the row idle; until it comes, only the time limit can end
                // the turn.
                if let after = confirmAfter, registry.appliedListTurn > after {
                    // It ended its turn to ask, and not because it was done.
                    if let questions, row?.jobState == .blocked {
                        (askedAt, answerEnd) = (now, wall.now() + questions.limit)
                        await questions.asked(false)
                        wake.yield()
                        continue
                    }
                    guard mayCorrect, let refusal,
                        await correct(id, resultFile, refusal)
                    else { return .ended(accepted: nil) }
                    // A new turn in the same session, so it has to work and go idle again.
                    mayCorrect = false
                    (seenWorking, idleSince, confirmAfter) = (false, nil, nil)
                    wake.yield()
                    continue
                }
                if confirmAfter == nil { confirmAfter = registry.startedLists }
                timer.start(after: max(startedAt + limit - now, .zero)) { wake.yield() }
            case .ended: return .ended(accepted: accepted)
            case .blocked:
                guard let questions, accepted == nil else { return .blocked(accepted: accepted) }
                (askedAt, answerEnd) = (now, wall.now() + questions.limit)
                await questions.asked(true)
                wake.yield()
            // A session that's stopped by now ended before the limit did, as after a restart of the
            // Mac. It has to be asked here, as the round stops the session itself after a timeout.
            case .timeout: throw row.map(Self.isStopped) == true ? .sessionEnded : .timeout
            case .gone: throw .sessionEnded
            case .wait(let next?): timer.start(after: next - now) { wake.yield() }
            case .wait(nil): timer.stop()
            }
        }
        throw .stopped
    }

    // Type a message of Bifrost's into the session of the review. One that may have got there
    // counts as sent, as the session can be on it already, and the wait for the turn ends soon
    // enough when it isn't.
    func tell(_ id: String, _ text: String) async throws(InputRefusal) {
        guard let input = input() else { throw .noPid }
        do throws(InputRefusal) {
            try await input.send(id, text)
        } catch {
            guard error == .unconfirmed else { throw error }
        }
    }

    // Type the one correction into the session of a turn that ended with a file that breaks the
    // form. The result is true when the text went: with no file, a fix whose checks failed
    // (ResultRefusal.isFinal), a session that a person uses or that needs one, and a text that
    // didn't go, the turn ends as it is.
    private func correct(
        _ id: String, _ file: URL, _ refusal: @Sendable @escaping (Data) -> ResultRefusal?
    ) async -> Bool {
        let path = file.plainPath
        let why = await BlockingExecutor.run { () -> ResultRefusal? in
            guard
                case .data(let data) = RepoFolders.readRegular(path, limit: ReviewResult.maxBytes)
            else { return nil }
            return refusal(data)
        }
        guard let why, !why.isFinal, !Task.isCancelled, input() != nil,
            let row = registry.rows.first(where: { $0.sessionId == id }), Self.isFree(row),
            row.pid != nil, row.jobState != .blocked, row.jobState != .failed
        else { return false }
        do throws(InputRefusal) {
            try await tell(id, PRSessionArgs.correction(why))
        } catch {
            Self.logger.notice(
                """
                Bifrost couldn't ask a session to correct its result. \
                \(error.message, privacy: .public)
                """)
            return false
        }
        Self.logger.notice(
            "A result broke a rule (\(why.message, privacy: .public)), so Bifrost asked once more.")
        return true
    }

    // Why a turn ended with no result: a session that finished without one still has its process,
    // and Claude Code can say what it waits for or that it failed. One that a crash or a stop
    // somewhere else ended is parked with none, or has no row.
    func noResult(_ failure: RoundFailure, of id: String) -> RoundFailure {
        guard failure == .noResult else { return failure }
        guard let row = registry.rows.first(where: { $0.sessionId == id }), !Self.isStopped(row)
        else { return .sessionEnded }
        if row.jobState == .blocked { return .sessionNeedsYou }
        if row.jobState == .failed { return .sessionFailed }
        if case .red(.error, _) = row.alert { return .sessionFailed }
        return failure
    }

    // MARK: - Stop and remove

    // The row of the session of the PR and kind, while it is not parked.
    package func row(_ pr: PRKey, _ kind: PRSessionKind) -> SessionRow? {
        guard let ref = ref(pr, kind) else { return nil }
        return registry.rows.first { $0.sessionId == ref.sessionID.text && $0.state != .parked }
    }

    // Stop the session of the PR and kind when it runs. The session stays, so the user can open
    // its chat. byUser: the user chose Stop session, so it stops in a terminal too.
    package func stop(_ pr: PRKey, _ kind: PRSessionKind, byUser: Bool = false) async {
        guard let row = row(pr, kind) else { return }
        await stop(id: row.sessionId, byUser: byUser)
    }

    // End the turn of the session and leave it up, so what it knows isn't lost: a review session
    // can't be resumed. One that can't be interrupted stops.
    func interrupt(id: String, byUser: Bool = false) async {
        guard registry.rows.contains(where: { $0.sessionId == id && $0.state != .parked }) else {
            return
        }
        do throws(InputRefusal) {
            guard let input = input() else { throw .noPid }
            try await input.interrupt(id)
        } catch {
            Self.logger.notice(
                """
                Bifrost couldn't interrupt a PR session, so it stops the session. \
                \(error.message, privacy: .public)
                """)
            await stop(id: id, byUser: byUser)
        }
    }

    // Stop the session with this row ID when it runs, is not parked, and no terminal has it open.
    func stop(id: String, byUser: Bool = false) async {
        if !byUser, isInTerminal(id: id) {
            Self.logger.notice("A PR session is open in a terminal, so Bifrost doesn't stop it.")
            return
        }
        guard registry.rows.contains(where: { $0.sessionId == id && $0.state != .parked }) else {
            return
        }
        do throws(ActionRefusal) {
            _ = try await actions.run(.stop(id))
        } catch {
            Self.logger.error(
                "Bifrost couldn't stop a PR session. \(error.message, privacy: .private)")
        }
    }

    // Stop the session of the PR and prove that its process went. False when the stop failed or
    // took too long: the agent may still write in the copy then. With no row, or a stopped one, a
    // fresh poll of the active list has to show that no session runs. False too for a session that
    // a terminal has open, or may have before the first look for terminals: it runs on.
    package func end(_ pr: PRKey, _ kind: PRSessionKind) async -> Bool {
        guard ref(pr, kind) != nil else { return true }
        if row(pr, kind).map(Self.isStopped) ?? true {
            guard case .applied = await registry.checkActive() else { return false }
        }
        guard let row = row(pr, kind), !Self.isStopped(row) else { return true }
        guard registry.knowsTerminals, !row.inTerminal else { return false }
        do throws(ActionRefusal) {
            _ = try await actions.run(.end(row.sessionId))
        } catch {
            Self.logger.error(
                """
                Bifrost couldn't prove that the PR session of \(pr.text, privacy: .private) \
                stopped. \(error.message, privacy: .private)
                """)
            return false
        }
        return true
    }

    // Stop and delete the session of the PR and kind, then the registry forgets its name and
    // the state forgets the session. A session with no row has nothing to delete. The user's own
    // session (isYours) runs on, and becomes a session like any other. One whose delete failed
    // gets another by its short ID (removeLater), as nothing would know of it once the next round
    // has a session of its own.
    package func remove(_ pr: PRKey, _ kind: PRSessionKind) async {
        guard let ref = ref(pr, kind) else { return }
        let row = anyRow(id: ref.sessionID.text)
        let isKept = row.map { Self.isYours($0, ref) } ?? false
        var left: ShortID?
        if let row, !isKept {
            do throws(ActionRefusal) {
                _ = try await actions.run(.remove(ref.sessionID.text, confirmed: true, seen: nil))
            } catch {
                Self.logger.error(
                    """
                    Bifrost couldn't remove a PR session of \(pr.text, privacy: .private). \
                    \(error.message, privacy: .private)
                    """)
                left = row.shortId ?? ref.shortID
                guard left != nil, error != .cancelled else { return }
            }
        }
        if let left {
            removeLater(left, name: ref.name)
        } else {
            registry.releasePrSession(ref.name)
        }
        if isKept { registry.unmarkPrSession(ref.sessionID.text) }
        idleStopped.remove(ref.sessionID.text)
        await forget(pr, kind, ref)
    }

    // The state forgets the session of the PR and kind, when it is still this session.
    private func forget(_ pr: PRKey, _ kind: PRSessionKind, _ ref: SessionRef) async {
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            if kind.isMine, prState.requestSession == ref {
                prState.requestSession = nil
            } else if !kind.isMine, prState.reviewSession == ref {
                prState.reviewSession = nil
            } else {
                return
            }
            state.prs[pr] = prState
        }
    }

    private func ref(_ pr: PRKey, _ kind: PRSessionKind) -> SessionRef? {
        let state = store.state.prs[pr]
        return kind == .review ? state?.reviewSession : state?.requestSession
    }
}

// The text input of the sessions (SessionInput): a turn types its prompt into a session that
// runs. A test gives a fake.
@MainActor
package protocol PromptInput: AnyObject {
    func send(_ session: String, _ text: String) async throws(InputRefusal)
    func interrupt(_ session: String) async throws(InputRefusal)
    // Whether the prompt of the session holds text that nobody sent, as far as Bifrost can tell.
    func hasUnsentText(_ session: String) -> Bool
}

extension SessionInput: PromptInput {}

// How a turn waits for your answer (PRSessions.waitForTurnEnd).
@MainActor
package struct QuestionWait {
    // When a question from before a restart came.
    package var askedAt: Duration?
    package var limit: Duration
    // True for a prompt, which the session list alerts you to by itself.
    package var asked: @MainActor (Bool) async -> Void
    package var answered: @MainActor () async -> Void
}

// A turn of the request session of a PR of the user (PRSessions.beginTurn).
package struct MineTurn: Sendable {
    package var pr: PRKey
    package var model: ModelChoice
    // The real path of the input folder of the PR (--add-dir).
    package var inputFolder: URL
    // The bundled skills folder (--plugin-dir).
    package var skills: URL
    // The --settings value of the sandbox (RequestSandbox).
    package var settings: String
    package var prompt: String
    package var worktree: WorktreePlace

    package init(
        pr: PRKey, model: ModelChoice, inputFolder: URL, skills: URL, settings: String,
        prompt: String, worktree: WorktreePlace
    ) {
        self.pr = pr
        self.model = model
        self.inputFolder = inputFolder
        self.skills = skills
        self.settings = settings
        self.prompt = prompt
        self.worktree = worktree
    }
}

// How a turn began: a new session, a resume of the parked session, or the prompt typed into the
// live session.
package enum TurnStart: Sendable {
    case started, resumed, typed
}

// A turn that began: the row of its session, and the time on the clock of the sessions just
// before the start, the resume or the send.
package struct BegunTurn: Sendable {
    package var row: SessionRow
    package var startedAt: Duration
    package var how: TurnStart
}

extension SessionSignal {
    // A red box of a prompt, a row that works, or any other row. Only the state of the job tells a
    // command that was left running from a turn, so a list with none is a turn.
    init(_ row: SessionRow) {
        if row.alert.blocksPrompt {
            self = .prompt
        } else if row.state == .working || row.activity.state == .waitingForAgents {
            self = .working
        } else if row.status == .busy, row.status.ofTurn(row.jobState) == .idle {
            self = .command
        } else {
            self = .idle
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

// How the turn of a session ended (PRSessions.waitForTurnEnd), with the value of the last result
// that passed the check of the round, or nil.
package enum TurnEnd<Accepted: Sendable>: Sendable {
    // The turn ended.
    case ended(accepted: Accepted?)
    // The session shows a prompt: a session of a round must never ask.
    case blocked(accepted: Accepted?)
}

// The result file of a turn, when it is there and passes the check of the round. A file whose
// stamp did not change since the last read gives the last value, so a change of the rows does
// not read the file again. The read and the check run off the main actor.
private struct ResultProbe<Accepted: Sendable> {
    let path: String
    let check: @Sendable (Data) -> Accepted?
    private var last: (stamp: FileStamp, accepted: Accepted?)?

    init(path: String, check: @escaping @Sendable (Data) -> Accepted?) {
        self.path = path
        self.check = check
    }

    mutating func accepted() async -> Accepted? {
        guard let stamp = FileStamp(path) else {
            last = nil
            return nil
        }
        if let last, last.stamp == stamp { return last.accepted }
        let (path, check) = (path, check)
        let accepted = await BlockingExecutor.run { () -> Accepted? in
            guard case .data(let data) = RepoFolders.readRegular(path, limit: ReviewResult.maxBytes)
            else { return nil }
            return check(data)
        }
        last = (stamp, accepted)
        return accepted
    }
}

// The identity and the change times of a regular file (lstat): a write or a new file at the path
// gives another stamp. nil when no regular file is at the path.
private struct FileStamp: Equatable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modified: Int
    let modifiedNanoseconds: Int
    let changed: Int
    let changedNanoseconds: Int

    init?(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modified = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}
