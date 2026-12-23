// One CI round (docs/behaviour/reviews.md, "My PRs"): GitHub Actions failed on the head of a PR
// of the user, and Claude reads the logs of the failed jobs in the one request session of the PR.
// Claude decides fix, retry or needs-you in its result file, and Bifrost acts on it: it commits
// and pushes the fix (RoundWrites, never force), re-runs the failed jobs, or asks the user (the CI
// question of the Proposals panel). Claude never commits, pushes or reaches GitHub, and Bifrost
// trusts none of the logs and none of the result (CIResult). The coordinator (CIRounds) makes one
// CIRound for each run of a job, and ends the round by how its steps stop. Each failure goes to
// the CI question of the PR (CIStop), never to lastError.
//
// The steps:
// 1. The clone and the trust read, as for a conflict round. Writes that wait (an outbox) end the
//    round with no text: their fix can be in the worktree.
// 2. The fresh read of the head (HeadQueries). A closed PR, a PR of another author, a fork, a PR
//    with conflicts (the conflict round goes first), checks that are not done, no failed Actions
//    job and a closed gate (the setting and its consent) end the round with no text.
// 3. The mark of the chain of the head (CIRule.chainMark) and the step (CIRule.step). With no fix
//    and no re-run left, the round asks its question with no session (limits).
// 4. One save of the mark, the job key of the failure and the head of the round, so no automatic
//    round takes the same failure again. Each end where Claude did not try the failure puts the
//    old key back (the coordinator).
// 5. The logs of the failed jobs (CILogs), the fetch of the head and of the base, and the turn in
//    the one request session of the PR (PRSessions.beginTurn). The turn first waits until no
//    person can use the session. Only then does the round change the folders of the session
//    (prepare): the safety net first, then the worktree at the head, the round folder and the
//    files of the round, each with the round ID of a new token in its name. In a repository with
//    a submodule, where Bifrost never commits, no session starts and the round asks its question.
// 6. The wait for the end of the turn on the result file of the round, at most the limit.
// 7. needs-you: the copy goes back to the head, and the question goes to the Proposals panel.
// 8. retry: the copy goes back to the head. A fresh read must show the same head and the same
//    failed jobs, and the gate must be open. One save of the re-run (posting), then one re-run
//    write for each workflow run of the failed jobs, in the order of the run IDs, each with the
//    gate checked again just before it. After a write that fails, the rest does not go, and a
//    write that GitHub may have made never goes again.
// 9. fix: the work of a person stops the fix (an own request file, or an edit of a listed file
//    that no round made), then the commit of the fix (RoundWrites.commit, with its checks of the
//    listed paths), a fresh read and the gate again, which say whether the fix is still needed
//    (FixNeed), and the rule that holds a fix for the user (CIFixRule) on the paths and the patch
//    git gives for the commit. A fix that goes has one save of the fix (posting), the gate again,
//    and the push (RoundWrites.push: Pusher with BranchMoved.stop, or SignedPusher, never force).
//    A fix that waits, for the rule or because nothing says it's still needed, goes under a held
//    ref, and one save adds its question (CIHold), counts it and ends the round, before the
//    worktree goes back to the head. So does a fix whose head passed or moved, also when only the
//    push finds the move, but its question is out of date from the start.
// From step 5 on, each failure resets the worktree to the head while nobody uses the session, and
// only when the worktree has no change that no round made (RepoStore.resetIfKnown). A round whose
// session ran when Bifrost started goes on at step 6 (resume). One that was posting its fix looks
// for the fix on the branch before anything else (resumePosting), so a fix on GitHub is recorded
// and goes no second time, and only one that isn't there goes through step 9's checks again.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
final class CIRound {
    // How the steps of a round stop.
    enum Stop: Error {
        // The CI question of the PR gets the text of the stop (CIStop.question). An empty text is
        // a quiet end.
        case failed(CIStop)
        // The round ends with no text: Claude did not try the failure. The key goes back, and the
        // same failure waits WorkRule.readRetry.
        case quiet
        // The same, with no wait: a busy session, or an own request of the turn that goes after
        // the round.
        case untried
        // The work of a person in the worktree stops the round, and the worktree stays as it is.
        // Claude did not try the failure.
        case forYou(WaitsForYou)
        // The clone needs the trust of the user. refused: claude refused the start.
        case waitForTrust(refused: Bool)
        // An own request file of the user waits. The round changed nothing: the own request goes
        // first, then the job starts the round again.
        case ownRequestFirst
        // The task of the round was cancelled.
        case halted
    }

    // How a good round ended.
    enum Ended {
        // Bifrost pushed the fix. The commit is on the branch: the fix, or for a signed push the
        // commit that GitHub made.
        case pushed(CommitID)
        // Bifrost re-ran the failed jobs.
        case retried
        // Claude asks the user, with the text of the question.
        case asked(String)
        // The fix waits for the user as a held change. The round saved it and ended itself.
        case held
        // The failure was over, or the PR closed, before the fix could go, so it's kept as a held
        // change that's out of date. The round saved it and ended itself.
        case unused(CIUnused)
        // The chain has no fix and no re-run left. The round had no session.
        case limits
        // The PR is back on a commit that Bifrost already made another one for (CIRule.takenOff).
        // The round had no session.
        case takenOff
    }

    // The services of the rounds.
    struct Parts {
        let store: ReviewsStore
        let github: GitHubClient
        let repos: RepoStore
        let setup: RepoSetup
        let sessions: PRSessions
        let own: OwnRequests
        let writes: RoundWrites
        let skills: URL
        // The home of the user in the user database, which holds the secret paths of the sandbox.
        let userHome: URL
        let now: () -> Date
    }

    // The turn of the round in the session: its input, the head, the session and its start on
    // the clock of the sessions.
    private struct Turn {
        var input: CIInput
        var head: CommitID
        var session: String
        var startedAt: Duration
        // The row of the session when the turn began, or nil after a restart.
        var begun: SessionRow?
    }

    // Whether a finished fix is still needed, by a fresh read of the head (need).
    private enum FixNeed {
        case needed(HeadRead)
        // GitHub doesn't say, so the fix waits for the user.
        case unclear(CIHoldReason)
        // The head passed or moved, or the PR closed.
        case over(CIUnused)
    }

    // How a finished fix is kept rather than pushed.
    private enum Kept {
        // It waits for the user, for why and for what CI does now.
        case waiting(CIHoldReason, and: CIHoldReason? = nil)
        // It's out of date from the start.
        case unused(CIUnused)
        // It may be on the branch already, so it joins the chain too. question: the text of the CI
        // question when the read of the PR failed.
        case maybePushed(question: String?)
    }

    // A finished fix, with what its card shows. counted: the save before the push counted it in
    // the chain already, so a hold after it doesn't.
    private struct MadeFix {
        var commit: CommitID
        var head: CommitID
        var message: String
        var paths: [String]
        var summary: String
        // What the agent reported of its checks, which a restart forgets, and what the outgoing
        // check found in it.
        var checks: ChecksState?
        var mayHold: OutgoingCheck.Hit?
        var counted = false
    }

    private static let logger = Logger(bifrost: "reviews")
    // The Bifrost mode of the skill, below the skills folder.
    static let modeFile = "skills/bifrost-fix-ci/bifrost-mode.md"

    // The job key that a round saved (on its head), and the key that it replaced.
    typealias SavedKey = (head: CommitID, key: [JobID], before: (CommitID?, [JobID]))

    let pr: PRKey
    // The job key that this round saved at step 4, and the key that it replaced. nil before
    // step 4. A round that goes on after a restart (resume, resumePosting) has the key of its
    // head, and no key before it.
    private(set) var saved: SavedKey?
    // The head of the round (for the question): the head of the poll at first, then the head of
    // the fresh read.
    private(set) var head: CommitID?
    // The names of the failed jobs of the round, for the question.
    private(set) var jobNames: [String]
    // The names of the jobs behind key, or nil after a restart, which only has their IDs.
    private var takenNames: Set<String>?
    // The mark of the chain of the head at step 3, and the job key of the fresh read.
    private(set) var mark: CIMark?
    private(set) var key: [JobID] = []
    // The local fix of an unsigned push whose outcome Bifrost can't tell, so it can join the
    // chain.
    private(set) var unknownFix: CommitID?
    // The fix of a posting round that git couldn't read, so no card can hold it yet. The CI
    // question keeps it for the next poll.
    private(set) var unreadFix: CommitID?
    // The fix of a round that was posting when Bifrost quit. Its push may have begun, so it joins
    // the chain however the round ends (CIRule.takenOff).
    private(set) var begunFix: CommitID?
    // The head of a re-run that the round saved and did not send: the gate closed before the
    // first write. nil once a write goes, because GitHub can then have the re-run.
    private(set) var unsentRetry: CommitID?
    // The commit of the fix that this round made in the copy, and the files to put back when the
    // fix leaves it.
    private var made: (fix: CommitID, paths: [String])?

    private let parts: Parts
    // The title of the PR in the poll, for the input file.
    private let title: String
    private let model: ModelChoice
    private let hooks: RoundHooks
    // The setting "Sign commits through GitHub" now.
    private let signed: () -> Bool
    // The proof of the gate now (ReviewsState.ciConsent): the setting and its consent.
    private let consent: () -> CIConsent?
    // True when the round answers a CI question of the user on its head.
    private var answered = false
    // The changes that the safety net found, sorted.
    private var unsavedFiles: [String] = []
    // True once the preparation moved the worktree to the head.
    private var placed = false

    init(
        pr: PRKey, parts: Parts, head: CommitID?, jobNames: [String], title: String,
        model: ModelChoice, signed: @escaping () -> Bool,
        consent: @escaping () -> CIConsent?, hooks: RoundHooks
    ) {
        self.pr = pr
        self.parts = parts
        self.head = head
        self.jobNames = jobNames
        self.title = title
        self.model = model
        self.signed = signed
        self.consent = consent
        self.hooks = hooks
    }

    private var store: ReviewsStore { parts.store }
    private var repos: RepoStore { parts.repos }
    // The steps that this round shares with the request and conflict rounds.
    private var shared: RequestSessionTurn {
        RequestSessionTurn(
            pr: pr, kind: .ci, repos: repos, sessions: parts.sessions, own: parts.own,
            skills: parts.skills, userHome: parts.userHome, model: model)
    }

    // MARK: - The steps

    // Steps 1 to 9 of a new round, whose state is preparing.
    func start() async throws(Stop) -> Ended {
        guard let viewer = hooks.viewer() else {
            throw .failed(.session(.readFailed(.notLoggedIn)))
        }
        do throws(RepoError) {
            try await repos.ensureClone(pr.repo)
        } catch {
            throw .failed(.session(.prepareFailed(StepReason(error.message))))
        }
        try checkHalt()
        guard store.state.prs[pr]?.outbox == nil else { throw .quiet }
        guard await parts.setup.trustsForStart(pr.repo) || hooks.takeTryOnce() else {
            throw .waitForTrust(refused: false)
        }
        try checkHalt()
        let read = try await readHead()
        head = read.head
        let listed = read.checks.failedJobs
        if !listed.isEmpty { jobNames = listed.map(\.name) }
        guard read.state == .open, read.author.lowercased() == viewer.lowercased(), !read.isFork,
            read.mergeable != .conflicting, case .failing(let failed) = read.checks.verdict,
            !failed.isEmpty, consent() != nil
        else { throw .quiet }
        let mark = CIRule.chainMark(store.state.prs[pr]?.ci, head: read.head)
        self.mark = mark
        key = read.checks.jobKey
        takenNames = Set(failed.map(\.name))
        answered = Self.isAnswered(mark, head: read.head)
        if !answered, CIRule.takenOff(mark, head: read.head) { return .takenOff }
        let allowed: Set<CIAction>
        switch CIRule.step(mark, answered: answered) {
        case .limits: return .limits
        case .round(let actions): allowed = actions
        }
        try await saveKey(mark, head: read.head)
        let logs = await CILogs.read(failed, repo: pr.repo, client: parts.github)
        try checkHalt()
        guard let branch = BranchName(read.baseRef) else {
            throw .failed(.session(.badBase))
        }
        let fetched: FetchedPR
        do throws(RepoError) {
            fetched = try await repos.fetchPR(pr, base: branch)
        } catch {
            try checkHalt()
            throw .failed(.session(.prepareFailed(StepReason(error.message))))
        }
        try checkHalt()
        guard fetched.head == read.head else { throw .quiet }
        let token = UUID().uuidString.lowercased()
        var written: CIInput?
        let begun = try await beginTurn(head: read.head) { () async throws(RoundFailure) in
            let made = try await prepare(
                read: read, fetched: fetched, logs: logs, allowed: allowed, mark: mark,
                viewer: viewer, token: token)
            written = made.input
            return made.turn
        }
        guard let input = written else {
            throw .failed(.session(.startFailed(.unknown)))
        }
        let row = begun.row
        let (pr, time) = (pr, parts.now())
        await store.update { state in
            guard var prState = state.prs[pr], var round = prState.round, round.kind == .ci
            else { return }
            round.phase = .running
            round.headSHA = read.head
            // The base of a CI round is the merge base of its full diff.
            round.baseSHA = fetched.mergeBase
            round.shortID = row.shortId
            round.sessionID = SessionID(row.sessionId)
            round.token = token
            // The time limit counts from the start of the turn.
            round.startedAt = time
            prState.round = round
            state.prs[pr] = prState
        }
        hooks.changed()
        let turn = Turn(
            input: input, head: read.head, session: row.sessionId, startedAt: begun.startedAt,
            begun: row)
        return try await finish(turn)
    }

    // A round whose session ran when Bifrost started: wait for its end, then go on from step 6
    // with the head, the token and the session that the state saved. The minimal input has the
    // values that the check of the result uses, and the allowed outcomes of the mark now.
    func resume(_ round: ActiveRound) async throws(Stop) -> Ended {
        head = round.headSHA ?? head
        // The user stopped it before the quit.
        guard !round.stoppedByUser else { throw .failed(.session(.stopped)) }
        // A round with no token has no result that can count.
        guard let head = round.headSHA, let token = round.token, let id = round.sessionID?.text,
            let viewer = hooks.viewer()
        else { throw .failed(.session(.noResult)) }
        let mark = CIRule.chainMark(store.state.prs[pr]?.ci, head: head)
        self.mark = mark
        if mark.handledHead == head {
            key = mark.handled
            // The key that the round replaced is not known after a restart. An end where Claude
            // did not try the failure clears the key, so the failure can start a round again.
            saved = (head, mark.handled, (nil, []))
        }
        answered = Self.isAnswered(mark, head: head)
        let base = round.baseSHA ?? head
        let files = RoundFiles(
            folder: repos.layout.inputFolder(pr.repo, number: pr.number), token: token)
        let input = CIInput(
            pr: pr, round: token, url: pr.webURL.absoluteString, title: title, baseRef: "",
            headRef: "", headSHA: head, baseSHA: base, mergeBase: base, viewer: viewer,
            failed: [], other: [], allowed: CIRule.allowed(mark, answered: answered),
            tried: CIInput.Tried(fixes: mark.fixes, retries: mark.retries), answer: nil,
            files: CIInput.Files(files, fullDiff: false))
        let turn = Turn(
            input: input, head: head, session: id,
            startedAt: shared.resumedStart(since: round.startedAt, now: parts.now()), begun: nil)
        return try await finish(turn)
    }

    // A round that was posting its fix when Bifrost quit. The push may have landed, so the branch
    // comes first, before CI, the gate or a closed PR can end the round:
    // - The fix is on the branch: the round ends as pushed, and nothing goes.
    // - It isn't: it never got there, or it did and somebody took it off again, which nothing can
    //   tell apart. So it's never pushed again from here. One that's still needed, or may be, is
    //   held for a click and joins the chain, and else it's kept as unused or dropped (need). The
    //   save before the push counted it, so nothing counts it again.
    // - Bifrost can't read the PR or can't fetch the branch: the fix is held and joins the chain,
    //   as it may be there. Its Apply looks on the branch first too.
    // As for resume, the round has the key of its head and no key before it, so an end with no text
    // clears the key.
    func resumePosting(_ round: ActiveRound) async throws(Stop) -> Ended {
        head = round.headSHA ?? head
        guard let head = round.headSHA, let fix = round.fixSHA else {
            throw .failed(.session(.endFailed))
        }
        begunFix = fix
        // The record of the turn went with the quit, so its files can't be put back one by one.
        made = (fix, [])
        if let mark = store.state.prs[pr]?.ci, mark.handledHead == head {
            saved = (head, mark.handled, (nil, []))
            key = mark.handled
        }
        let read: HeadRead
        do throws(Stop) {
            read = try await readHead()
        } catch {
            guard case .failed(let stop) = error else { throw error }
            let posted = try await postedFix(fix, head: head)
            return try await hold(posted, as: .maybePushed(question: stop.question))
        }
        let pusher = Pusher(git: repos.git, address: repos.address(of: pr.repo))
        let found = await pusher.look(for: fix, on: head, read: read, pr: pr, signed: true)
        if case .yes = found {} else { try checkHalt() }
        switch found {
        case .yes(let commit): return .pushed(commit)
        case .branchGone where read.state == .merged:
            throw await drop(.branchGone, head: head)
        case .branchGone:
            let posted = try await postedFix(fix, head: head)
            return try await hold(posted, as: .unused(.closed))
        case .unknown:
            let posted = try await postedFix(fix, head: head)
            return try await hold(posted, as: .maybePushed(question: nil))
        case .no: break
        }
        let need = try await need(read, head: head)
        let posted = try await postedFix(fix, head: head)
        switch need {
        case .needed: return try await hold(posted, as: .waiting(.notOnBranch))
        case .unclear(let why): return try await hold(posted, as: .waiting(.notOnBranch, and: why))
        case .over(let why): return try await hold(posted, as: .unused(why))
        }
    }

    // Step 5: the turn in the one session of the PR. A failure after the preparation moved the
    // worktree puts it back at the head. The work of a person stays (forYou).
    private func beginTurn(
        head: CommitID, _ prepare: () async throws(RoundFailure) -> MineTurn
    ) async throws(Stop) -> BegunTurn {
        if hooks.stopRequested() { throw .failed(.session(.stopped)) }
        let begun: BegunTurn
        do throws(RoundFailure) {
            begun = try await shared.begin(
                prepare: prepare,
                recheck: { () async throws(RoundFailure) in try await checkWorktree() })
        } catch .notTrusted {
            throw .waitForTrust(refused: true)
        } catch .ownRequestWaits {
            throw .ownRequestFirst
        } catch .changesNotOnGitHub {
            throw .forYou(waiting(unsavedFiles))
        } catch {
            // Before the preparation, the worktree holds only the work of a person: it stays.
            if placed { await resetWorktree(to: head) }
            try checkHalt()
            // A person uses the session. An automatic round did not try the failure, so it ends
            // with no text. A round that answers a question gets the reason.
            if error == .sessionBusy, !answered { throw .untried }
            throw .failed(.session(error))
        }
        hooks.startedSession()
        return begun
    }

    // Before the round changes the worktree: an own request of the user goes first, and changes
    // that no round made stay (the safety net). In both cases the round changes nothing.
    private func checkWorktree() async throws(RoundFailure) {
        try await shared.checkWorktree { unsavedFiles = $0 }
    }

    // The preparation of the turn, which PRSessions runs only when no person can use the session
    // of the PR: the safety net, the worktree at the head, the round folder, the full diff, the
    // files of the round and the sandbox.
    private func prepare(
        read: HeadRead, fetched: FetchedPR, logs: [JobLog], allowed: Set<CIAction>,
        mark: CIMark, viewer: String, token: String
    ) async throws(RoundFailure) -> (input: CIInput, turn: MineTurn) {
        let (pr, repos) = (pr, repos)
        try await checkWorktree()
        let worktree = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.placeWorktree(pr, head: read.head)
        }
        placed = true
        // No fix could go here, so no session starts. When git can't say, the commit asks again.
        if await repos.git.holdsSubmodule(pr) == true {
            throw .commitRefused(.repositoryWithSubmodule)
        }
        if Task.isCancelled { throw .stopped }
        let folder = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.roundFolder(pr)
        }
        let text = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.diff(pr.repo, from: fetched.mergeBase, to: read.head)
        }
        let diff = text.flatMap { $0.utf8.count <= ReviewInput.maxDiffBytes ? $0 : nil }
        let input = try await writeInput(
            read: read, fetched: fetched, logs: logs, allowed: allowed, mark: mark,
            viewer: viewer, token: token, folder: folder, diff: diff)
        if Task.isCancelled { throw .stopped }
        let mine = try await shared.sandboxTurn(
            worktree: worktree, resultFile: input.files.result,
            prompt: PRSessionArgs.ciPrompt(input.files.input))
        return (input, mine)
    }

    // The files of the round in the round folder: the mode file, the input file, the full diff
    // (when it is not over ReviewInput.maxDiffBytes) and one file for each log with text.
    private func writeInput(
        read: HeadRead, fetched: FetchedPR, logs: [JobLog], allowed: Set<CIAction>,
        mark: CIMark, viewer: String, token: String, folder: URL, diff: String?
    ) async throws(RoundFailure) -> CIInput {
        let files = RoundFiles(folder: folder, token: token)
        let failed = logs.map { log in
            let file = log.check.job.map { CIInput.Files.log(files, job: $0) }
            return CIInput.Failed(log, file: log.text == nil ? nil : file)
        }
        let answer: CIInput.Answer? =
            if answered, let question = mark.question, let text = question.answer {
                CIInput.Answer(question: question.text, answer: text)
            } else {
                nil
            }
        let input = CIInput(
            pr: pr, round: token, url: pr.webURL.absoluteString,
            title: title, baseRef: read.baseRef, headRef: read.headRef, headSHA: read.head,
            baseSHA: fetched.base, mergeBase: fetched.mergeBase, viewer: viewer, failed: failed,
            other: read.checks.others.map(CIInput.Other.init), allowed: allowed,
            tried: CIInput.Tried(fixes: mark.fixes, retries: mark.retries), answer: answer,
            files: CIInput.Files(files, fullDiff: diff != nil))
        let (skills, modeFile) = (parts.skills, Self.modeFile)
        let mode = await BlockingExecutor.run {
            FileManager.default.contents(
                atPath: skills.appending(path: modeFile).path(percentEncoded: false))
        }
        guard let mode else { throw .skillsMissing }
        let names = input.files
        var written: [(name: String, data: Data)] = [
            (names.mode.lastPathComponent, mode), (names.input.lastPathComponent, input.fileData),
        ]
        if let diff, let path = names.fullDiff {
            written.append((path.lastPathComponent, Data(diff.utf8)))
        }
        for (log, entry) in zip(logs, failed) {
            if let text = log.text, let file = entry.log {
                written.append((file.lastPathComponent, Data(text.utf8)))
            }
        }
        do throws(RepoError) {
            try await repos.writeInput(pr, written)
        } catch {
            throw .inputFailed(StepReason(error.message))
        }
        return input
    }

    // Steps 6 to 9: the end of the turn, then the outcome of Claude.
    private func finish(_ turn: Turn) async throws(Stop) -> Ended {
        let outcome = try await result(of: turn)
        switch outcome.decision {
        case .needsYou(let question):
            await resetWorktree(to: turn.head)
            return .asked(question)
        case .retry:
            await resetWorktree(to: turn.head)
            return try await retry(turn)
        case .fix(let plan, let checks, let changesBehaviour):
            return try await fix(
                plan, changesBehaviour: changesBehaviour, summary: outcome.reason, checks: checks,
                turn: turn)
        }
    }

    // Step 6: the end of the turn, and the outcome of the result. With no good result, a read of
    // the file gives the reason, for the text only. A session that asked fails as blocked when its
    // result is missing or bad.
    private func result(of turn: Turn) async throws(Stop) -> CIOutcome {
        let input = turn.input
        let ended: RequestSessionTurn.TurnEnded<CIOutcome>
        do throws(RequestSessionTurn.Stopped) {
            ended = try await shared.waitForEnd(
                session: turn.session, startedAt: turn.startedAt, resultFile: input.files.result,
                begun: turn.begun, check: { try? CIResult.check($0, input: input).get() },
                refusal: { CIResult.check($0, input: input).refusal },
                listed: { answer in
                    if case .fix(let plan, _, _) = answer.decision { Set(plan.paths) } else { [] }
                },
                reset: { await resetWorktree(to: turn.head, stoppedIt: $0) })
        } catch .timeout {
            throw .failed(.session(.timeout))
        } catch .halted {
            throw .halted
        } catch {
            throw .failed(.session(.sessionEnded))
        }
        let (accepted, blocked) = (ended.accepted, ended.blocked)
        try checkHalt()
        if hooks.stopRequested() || store.state.prs[pr]?.round?.stoppedByUser == true {
            await resetWorktree(to: turn.head, stoppedIt: blocked)
            throw .failed(.session(.stopped))
        }
        if let accepted { return accepted }
        await resetWorktree(to: turn.head, stoppedIt: blocked)
        if blocked { throw .failed(.session(.blocked)) }
        let limit = CIResult.maxBytes
        let read = await repos.readResult(at: input.files.result, limit: limit)
        let failure = read.failure(limit: limit) { CIResult.check($0, input: input).refusal }
        throw .failed(.session(parts.sessions.noResult(failure, of: turn.session)))
    }

    // Step 8: a fresh read, the gate, one save of the re-run, then one re-run write for each
    // workflow run of the failed jobs. Nothing goes unless the head still fails with the same jobs
    // and nothing's running, so a re-run never goes over somebody else's or after a pass. The copy
    // is at the head already. The gate is checked again just before each write, and a closed gate
    // sends no more writes: with no write sent, the round ends with no text (unsentRetry), else as
    // a re-run. The spent re-run stays spent.
    private func retry(_ turn: Turn) async throws(Stop) -> Ended {
        let read = try await readHead()
        guard read.state == .open, read.head == turn.head,
            case .failing = read.checks.verdict, read.checks.jobKey == key, consent() != nil
        else { throw .quiet }
        let (pr, head) = (pr, turn.head)
        let saved = await store.update { state in
            guard var prState = state.prs[pr], var round = prState.round, round.kind == .ci,
                var ci = prState.ci
            else { return }
            ci.retries += 1
            ci.retrying = head
            prState.ci = ci
            round.phase = .posting
            prState.round = round
            state.prs[pr] = prState
        }
        hooks.changed()
        guard saved, store.state.prs[pr]?.round?.phase == .posting else {
            throw .failed(.session(.notSaved))
        }
        unsentRetry = head
        let runs = Set(
            read.checks.failedJobs.compactMap { check -> RunID? in
                if case .actions(_, let run) = check.source { run } else { nil }
            }
        ).sorted()
        for (index, run) in runs.enumerated() {
            if index > 0 { await parts.writes.waitBetweenWrites() }
            try checkHalt()
            guard let proof = consent() else {
                if index == 0 { throw .quiet }
                return .retried
            }
            unsentRetry = nil
            do throws(GitHubError) {
                _ = try await parts.github.write(.rerunFailedJobs(pr.repo, run, consent: proof))
            } catch {
                try checkHalt()
                throw .failed(.rerun(error))
            }
        }
        return .retried
    }

    // Step 9: the checks of the work of a person, the commit, whether the fix is still needed, the
    // rule that holds a fix, then one save of the fix and the push, or the hold.
    private func fix(
        _ plan: CommitPlan, changesBehaviour: Bool, summary: String, checks: ChecksState, turn: Turn
    ) async throws(Stop) -> Ended {
        let head = turn.head
        switch await shared.personWork() {
        case .none:
            break
        case .ownRequest:
            // The own request goes after the round, at the end of the job. Its change can be in
            // the listed files, so the fix does not go, and the worktree stays.
            throw .untried
        case .changes(let files):
            // A file that the fix doesn't have stays out of its commit, and stays in the copy for
            // the next round to name.
            guard files.contains(where: Set(plan.paths).contains) else { break }
            Self.logger.notice(
                """
                A file of the fix of the CI round of \(self.pr.text, privacy: .private) changed \
                after its turn, so Bifrost doesn't push the fix.
                """)
            throw .forYou(waiting(files))
        case .unreadable:
            throw .failed(.commit(.git("git didn't show the changes in its copy.")))
        }
        let result: RoundWrites.CommitResult
        do throws(FixCommitFailure) {
            result = try await parts.writes.commit(
                plan.paths, message: plan.message, head: head, pr: pr, own: false, stamps: nil)
        } catch {
            if Task.isCancelled { throw .halted }
            // A commit with an edit that git could not move back stays as it is: a reset would
            // remove the edit from the worktree.
            if error != .uncommitFailed { await resetWorktree(to: head) }
            throw .failed(.commit(error))
        }
        let fix: CommitID
        switch result {
        case .made(let commit): fix = commit
        case .edited(let files):
            // git moved the commit back to changes already.
            throw .forYou(waiting(files))
        }
        made = (fix, plan.paths)
        // From here the round's commit is known to be Bifrost's own, and a PR that merges or closes
        // lets the round decide about the fix itself (ReviewRounds.endsItself).
        await save(fix)
        try checkHalt()
        let need = try await need(of: head)
        let message = parts.writes.commitMessage(plan.message)
        let (choice, paths, hit) = try await route(
            fix, message: message, head: head, changesBehaviour: changesBehaviour)
        var ready = MadeFix(
            commit: fix, head: head, message: message, paths: paths, summary: summary,
            checks: checks, mayHold: hit)
        let read: HeadRead
        switch (need, choice) {
        case (.needed(let fresh), .push): read = fresh
        case (.needed, .hold(let why)): return try await hold(ready, as: .waiting(why))
        case (.unclear(let ci), .push): return try await hold(ready, as: .waiting(ci))
        case (.unclear(let ci), .hold(let why)):
            return try await hold(ready, as: .waiting(why, and: ci))
        case (.over(let why), _): return try await hold(ready, as: .unused(why))
        }
        let pr = pr
        let saved = await store.update { state in
            guard var prState = state.prs[pr], var round = prState.round, round.kind == .ci,
                var ci = prState.ci
            else { return }
            ci.fixes += 1
            prState.ci = ci
            round.phase = .posting
            round.fixSHA = fix
            prState.round = round
            state.prs[pr] = prState
        }
        hooks.changed()
        guard saved, store.state.prs[pr]?.round?.fixSHA == fix else {
            await resetWorktree(to: head)
            throw .failed(.session(.notSaved))
        }
        ready.counted = true
        return try await push(ready, read: read)
    }

    // The commit of the fix on the round, which still runs: nothing has begun to push it.
    private func save(_ fix: CommitID) async {
        let pr = pr
        await store.update { state in
            guard state.prs[pr]?.round?.kind == .ci else { return }
            state.prs[pr]?.round?.fixSHA = fix
        }
    }

    // Whether the finished fix is still needed (CIRule.need), by a fresh read of the head. A read
    // that fails can't say, so the fix waits. A PR that merged or isn't the user's, and a gate that
    // closed, drop it. One that closed can open again, so its fix is kept as out of date.
    private func need(of head: CommitID) async throws(Stop) -> FixNeed {
        var read: HeadRead?
        do throws(Stop) {
            read = try await readHead()
        } catch .halted {
            await resetWorktree(to: head)
            throw .halted
        } catch {}
        return try await self.need(read, head: head)
    }

    private func need(_ read: HeadRead?, head: CommitID) async throws(Stop) -> FixNeed {
        guard consent() != nil else { throw await drop(.turnedOff, head: head) }
        guard let read, let viewer = hooks.viewer() else { return .unclear(.cantTell) }
        guard read.state != .merged else { throw await drop(.merged, head: head) }
        guard read.author.lowercased() == viewer.lowercased(), !read.isFork else {
            throw await drop(.notYours, head: head)
        }
        guard read.state == .open else { return .over(.closed) }
        guard read.head == head else { return .over(.moved) }
        switch CIRule.need(read.checks, for: key) {
        case .needed: return .needed(read)
        case .over: return .over(.passed)
        case .otherFailure:
            guard let takenNames else { return .unclear(.cantTell) }
            let again = read.checks.failedJobs.contains { takenNames.contains($0.name) }
            return .unclear(again ? .ranAgain : .otherFailure)
        case .unsettled: return .unclear(.running)
        case .unknown: return .unclear(.cantTell)
        }
    }

    // The finished fix goes, with one line in the Event log, and the round ends with no text.
    private func drop(_ why: CIDropped, head: CommitID) async -> Stop {
        parts.writes.event(why.eventLine(for: pr))
        await resetWorktree(to: head)
        return .quiet
    }

    // Whether the fix goes or waits (CIFixRule), from the paths that the commit changes against
    // the head and their patch, as git gives them in the clone, never from the result. A patch git
    // can't hand over is nil, so a test-only fix waits. git failing to list the paths stops the
    // fix, and the worktree goes back to the head.
    // A fix that would go still waits when the outgoing check finds something in it, and one that
    // waits anyway keeps what it found, for its card.
    private func route(_ fix: CommitID, message: String, head: CommitID, changesBehaviour: Bool)
        async throws(Stop) -> (CIFixRoute, [String], OutgoingCheck.Hit?)
    {
        let listed = await repos.git.run(.changedPaths(head, fix), in: .clone(pr.repo))
        guard listed.succeeded else {
            try checkHalt()
            await resetWorktree(to: head)
            throw .failed(.commit(.git(RepoStore.reason(listed))))
        }
        let paths = listed.stdout.split(separator: "\0").map(String.init)
        var patch: String?
        if !paths.isEmpty {
            let diff = await repos.git.run(.pathDiff(head, fix, paths), in: .clone(pr.repo))
            if diff.end != .overflow && diff.succeeded { patch = diff.stdout }
        }
        try checkHalt()
        let choice = CIFixRule.route(
            paths: paths, patch: patch, changesBehaviour: changesBehaviour)
        let check = shared.outgoing()
        let hit = check.hit(message) ?? check.hit(read: patch)
        if choice == .push, let hit { return (.hold(.mayHold(hit)), paths, hit) }
        return (choice, paths, hit)
    }

    // A fix that's kept rather than pushed: its commit goes under a held ref, and one save adds its
    // question to the PR, counts it as a fix of the chain unless the save before its push did,
    // drops a CI question the round answered, clears an old reason to wait (the round proved the
    // copy clean) and ends the round, so a quit after the save never holds or counts the fix twice,
    // and a quit before it finds the commit again. A fix that may be on the branch joins the chain
    // in that save, and so does an unused one whose push had begun, as somebody may have taken it
    // off (CIRule.takenOff). Then the worktree goes back to the head, and the ref of a held fix it
    // replaced goes. A fix Bifrost couldn't hold stops as a commit that didn't go.
    private func hold(_ fix: MadeFix, as kept: Kept) async throws(Stop) -> Ended {
        let head = fix.head
        let plan = HeldPlan(owner: CIHold.item, message: fix.message, paths: fix.paths)
        let keeper = HeldChanges(git: repos.git)
        let held: HeldChange
        do throws(HeldFailure) {
            held = try await keeper.hold(fix.commit, plan, head: head, pr: pr)
        } catch {
            try checkHalt()
            await resetWorktree(to: head)
            switch error {
            case .refused(let refusal): throw .failed(.commit(.refused(refusal)))
            case .git(let line) where fix.counted: throw await unread(fix.commit, line)
            case .git(let line): throw .failed(.commit(.git(line)))
            }
        }
        let pr = pr
        var (question, end): (Question, Ended) =
            switch kept {
            case .waiting(let why, let ci):
                (
                    CIHold.question(
                        held, why: why, and: ci, summary: fix.summary, at: parts.now()), .held
                )
            case .unused(let why):
                (CIHold.unused(held, summary: fix.summary, at: parts.now()), .unused(why))
            case .maybePushed:
                (
                    CIHold.question(
                        held, why: .maybePushed, summary: fix.summary, at: parts.now()), .held
                )
            }
        question.checks = fix.checks
        question.mayHold = fix.mayHold
        let (names, time, taken) = (jobNames, parts.now(), saved)
        var replaced: CommitID?
        var done = false
        await store.update { state in
            guard var prState = state.prs[pr], prState.round?.kind == .ci, var ci = prState.ci
            else { return }
            if let old = CIHold.waiting(in: prState)?.change.commit, old != held.commit {
                replaced = old
                question.line = ProposalTexts.replacingUnused(question.line)
                    .cut(utf16: Question.maxLine)
            }
            if !fix.counted { ci.fixes += 1 }
            if ci.question?.answer != nil || ci.question?.fix == fix.commit { ci.question = nil }
            let (reached, text): (Bool, String?) =
                switch kept {
                case .maybePushed(let text): (true, text)
                case .waiting(.notOnBranch, _): (true, nil)
                case .waiting, .unused: (fix.counted, nil)
                }
            if reached {
                if !ci.chain.contains(fix.commit) { ci.chain.append(fix.commit) }
                if let text {
                    ci.question = CIQuestion(
                        text: text, head: head, jobs: names, at: time, byClaude: false)
                }
            }
            // A PR that opens again with the same failure gets a round for it, or the question
            // about a fix that was taken off.
            if case .unused(.closed) = kept { ci = ReviewRounds.keyBack(ci, taken) ?? ci }
            prState.ci = ci
            prState.questions[CIHold.item] = question
            prState.waiting = nil
            prState.round = nil
            state.prs[pr] = prState
            done = true
        }
        hooks.changed()
        guard done else {
            await resetWorktree(to: head)
            if store.state.prs[pr]?.heldCommits.contains(held.commit) != true {
                await keeper.drop([held.commit], of: pr)
            }
            throw .failed(.session(.notSaved))
        }
        await resetWorktree(to: head)
        if let replaced { await keeper.drop([replaced], of: pr) }
        return end
    }

    // The push of the fix to the head branch of the fresh read, with the gate checked again just
    // before it. A cancel (a quit) keeps the posting round for the next start. A push that did
    // not go puts the worktree back at the head, and one that finds a newer commit on the branch
    // keeps the fix as out of date.
    private func push(_ fix: MadeFix, read: HeadRead) async throws(Stop) -> Ended {
        let head = fix.head
        guard let target = PushTarget(read) else {
            await resetWorktree(to: head)
            throw .failed(.push(.target))
        }
        guard consent() != nil else { throw await drop(.turnedOff, head: head) }
        let signed = signed()
        let result: PushResult
        do throws(PushRefusal) {
            result = try await parts.writes.push(
                fix.commit, head: head, paths: fix.paths, signed: signed, pr: pr, target: target,
                onMove: .stop)
        } catch {
            if Task.isCancelled { throw .halted }
            // The fix can be on GitHub. Only an unsigned push knows the commit that it sent.
            if case .unknown = error, !signed { unknownFix = fix.commit }
            if error == .moved || error == .rewritten {
                return try await hold(fix, as: .unused(.moved))
            }
            await resetWorktree(to: head)
            throw .failed(.push(error))
        }
        return .pushed(result.commit)
    }

    // MARK: - The parts of the steps

    // Step 4: the mark of the chain, with the job key of the failure and the head of the round,
    // in one save. The round keeps the key that it replaced.
    private func saveKey(_ mark: CIMark, head: CommitID) async throws(Stop) {
        let pr = pr
        var next = mark
        next.handledHead = head
        next.handled = key
        let wanted = next
        let done = await store.update { state in
            guard var prState = state.prs[pr], var round = prState.round, round.kind == .ci
            else { return }
            prState.ci = wanted
            round.headSHA = head
            prState.round = round
            state.prs[pr] = prState
        }
        hooks.changed()
        saved = (head, key, (mark.handledHead, mark.handled))
        guard done, store.state.prs[pr]?.ci == wanted else { throw .failed(.session(.notSaved)) }
    }

    // The fix of a round that was posting when Bifrost quit, from its commit: the paths against the
    // head and the message. The session's reason isn't in the state, so the first line of the
    // message stands for it. The commit is saved before the outgoing check looks at it, so that
    // check runs here for the card. The save before the push counted it. When git can't read it,
    // the fix stays for the next poll (unread), unless its commit is gone.
    private func postedFix(_ fix: CommitID, head: CommitID) async throws(Stop) -> MadeFix {
        let listed = await repos.git.run(.changedPaths(head, fix), in: .clone(pr.repo))
        let read = await repos.git.run(.catFile(fix.hex), in: .clone(pr.repo))
        guard listed.succeeded, read.succeeded, let object = CommitObject(read.stdout) else {
            try checkHalt()
            await resetWorktree(to: head)
            let line = RepoStore.reason(listed.succeeded ? read : listed)
            if await HeldChanges(git: repos.git).isGone(fix, pr: pr) {
                throw .failed(.push(.git(line)))
            }
            throw await unread(fix, line)
        }
        let message = object.message.trimmed()
        let paths = listed.stdout.split(separator: "\0").map(String.init)
        let check = shared.outgoing()
        let patch = try? await repos.diff(pr.repo, from: head, to: fix, paths: paths)
        return MadeFix(
            commit: fix, head: head, message: message, paths: paths,
            summary: String(message.prefix { $0 != "\n" }),
            mayHold: check.hit(message) ?? check.hit(read: patch), counted: true)
    }

    // The finished fix that git couldn't read stays under its held ref, and the round ends with a
    // question that keeps it (failCI).
    private func unread(_ fix: CommitID, _ line: String) async -> Stop {
        await HeldChanges(git: repos.git).keep(fix, pr: pr)
        unreadFix = fix
        return .failed(.unread(line))
    }

    // The reason of the row and the files for a round that the work of a person stopped.
    private func waiting(_ files: [String]) -> WaitsForYou {
        WaitsForYou(
            reason: RoundFailure.changesNotOnGitHub.message(for: .ci), files: files,
            kind: .unpushedCI)
    }

    // True when the mark has a question on the head with an answer of the user.
    private static func isAnswered(_ mark: CIMark, head: CommitID) -> Bool {
        guard let question = mark.question else { return false }
        return question.head == head && question.answer != nil
    }

    // The fresh read of the head of the PR.
    private func readHead() async throws(Stop) -> HeadRead {
        let read: HeadRead
        do throws(GitHubError) {
            read = try await HeadQueries.read(pr, client: parts.github)
        } catch {
            try checkHalt()
            Self.logger.error(
                """
                A head read of \(self.pr.text, privacy: .private) failed. \
                \(error.message, privacy: .private)
                """)
            throw .failed(.session(.readFailed(error)))
        }
        try checkHalt()
        return read
    }

    // Put the worktree at the head of the round: the files of the session go. It does not run
    // while a person can use the session (it works or shows a box), and it keeps a change that no
    // round made (RepoStore.resetIfKnown). stoppedIt: the round stopped the session, so nobody
    // uses it. When it doesn't run, the fix still leaves the copy (RepoStore.takeBack).
    private func resetWorktree(to commit: CommitID, stoppedIt: Bool = false) async {
        if await shared.reset(to: commit, use: .request, stoppedIt: stoppedIt) { return }
        if let made { await repos.takeBack(pr, made.fix, paths: made.paths, to: commit) }
    }

    private func checkHalt() throws(Stop) {
        if Task.isCancelled { throw .halted }
    }
}
