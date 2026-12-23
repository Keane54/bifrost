// One request round (docs/behaviour/reviews.md, "Request rounds"): Claude fixes and answers the
// review comments on a PR of the user in a sandboxed session, and writes its result file. Bifrost
// trusts none of the result: it checks it strictly, and Bifrost itself commits, pushes and posts
// (the outbox of the writes, RoundWrites). The coordinator (RequestRounds) makes one RequestRound
// for each run of a job, and ends the round by how its steps stop.
//
// The steps:
// 1. The clone of the repository. An outbox of an earlier round that did not finish (Try again)
//    sends the rest of its writes first, so a new round never replaces them. As for a posting
//    round, Stop session, a drop and Remove all clones do not cancel those writes: the round
//    stops right after them. Then the trust read of Claude Code (as for a review round).
// 2. The full read of the PR (RequestQueries). A closed PR ends the round with nothing (the next
//    poll drops it). A PR of another author or from a fork fails.
// 3. The items (WorkRule), with the trigger of the job and the gate of the automatic rounds at
//    this time. No item ends the round and spends the click. A cut read with items fails and
//    holds them all, because the cut part can hide a reply of an earlier round. The read time and
//    the first Copilot review are saved.
// 4. The fetch of the head.
// 5. The turn in the one request session of the PR (PRSessions.beginTurn,
//    docs/behaviour/reviews.md, "PR sessions"). The turn first waits until no person can use the
//    session (prepare). An own request file of the user then goes first (OwnRequests): the round
//    stops with ownRequestFirst, and its job starts it again after the own request. Changes in
//    the worktree that no round made (RepoStore.unknownChanges) stay, and the round fails with
//    changesNotOnGitHub (Needs you). Only then does the round change the folders of the session:
//    the worktree of the last round at the new head (placeWorktree), the round folder with no
//    file of the last round (roundFolder), and the files of the round, each with the round ID of
//    a new token in its name (RoundFiles): the input file (with an item's earlier proposal and the
//    diff of its held change), the full diff (when it is not too large), the mode file and the
//    rules. The first round starts the session with the sandbox
//    (RequestSandbox) in the worktree, with --restricted, so no settings file of the user or of
//    the PR head changes its rules. A later round types its prompt into the live session, or
//    resumes the stopped session. The session stays after the round. The start of the turn
//    spends the click and takes the items out of held.
// 6. The wait for the end of the turn on the result file of this round, at most the limit. A
//    late result of an earlier round has another name, so it never ends this turn. A prompt (for
//    example the approval of a write to a settings, git or tool configuration file under
//    --restricted) stops the session at once, and its result counts only when it is good. At the
//    end of the turn, the changes that the result lists count as changes of the round
//    (RepoStore.markTurn), and any other one stays in the copy for the next round to name. An own
// request file shows that a request of the user ran in the
//    turn (a message that the user typed while the round ran): then no change counts as a change
//    of the round, so no reset removes it, and the file goes as an own request after the round.
// 7. The strict check of the result (RequestResult) against the changes of the worktree, and the
//    check that each "by" commit is a commit of the PR. Then a fresh read: a closed PR posts
//    nothing.
// 8. The held changes, before any reset touches the worktree: each change of a proposal becomes a
//    commit of only its paths on the round's head, kept under its own ref (HeldChanges). Then the
//    outcome: each Needs you item gets its question with the place of the item, each proposal its
//    question with its ask (ProposalRules), each No action item is handled, and each answered
//    question of the round goes. An item whose held change Bifrost couldn't keep is held instead,
//    and the files of that change stay in the worktree for the user. In the same save, the round
//    goes to the posting phase with the outbox of its writes (OutboxRules.plan); a failed save
//    writes nothing. The worktree keeps the fix for the commit.
// 9. The writes (RoundWrites): the fix commit, the push, the replies, the resolves and the new
//    review requests. Then the round ends, the held changes move onto the head the push left,
//    and the refs that no question names go.
// A failure from step 3 on holds the items of the round (chosen). A failure before the turn
// starts does not reset the worktree. After the turn, a reset runs only while no person uses the
// session and the worktree has no change that no round made (resetAfterTurn,
// RepoStore.resetIfKnown); the next round checks the worktree again. Writes that stop end the
// round with the items where the outbox rules put them. A round whose session ran when Bifrost
// started goes on at step 6 (resume).
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
final class RequestRound {
    // How the steps of a round stop.
    enum Stop: Error {
        case failed(RoundFailure)
        // The clone needs the trust of the user. refused: claude refused the start.
        case waitForTrust(refused: Bool)
        // The task of the round was cancelled.
        case halted
        // An own request file of the user waits. The round changed nothing: the own request goes
        // first, then the job starts the round again.
        case ownRequestFirst
        // The writes of an outbox stopped. The outbox rules put the items (handled, held, or in
        // the outbox that stays for Try again).
        case wrote(RoundFailure)
    }

    // How a good round ended.
    enum Ended {
        // No item is work now. The click is spent.
        case nothing
        // The PR merged or closed. Nothing was posted.
        case closed
        // The round saved its outcome. added: the open questions that the round added.
        case accepted(RequestOutcome, added: Int)
    }

    // The services of the rounds.
    struct Parts {
        let store: ReviewsStore
        let github: GitHubClient
        let repos: RepoStore
        let setup: RepoSetup
        let sessions: PRSessions
        let writes: RoundWrites
        let own: OwnRequests
        let skills: URL
        // The home of the user in the user database, which holds the secret paths of the sandbox.
        let userHome: URL
        let now: () -> Date
    }

    private static let logger = Logger(bifrost: "reviews")
    // The Bifrost mode of the skill, below the skills folder.
    static let modeFile = "skills/bifrost-resolve-comments/bifrost-mode.md"

    let pr: PRKey
    // The items of the round, oldest first, once it chose them. A failure from then on holds them.
    private(set) var chosen: [NodeID] = []
    // The changes that the safety net found and that stopped the round, sorted. The reason of the
    // row keeps them for Discard these changes.
    private(set) var unsavedFiles: [String] = []

    private let parts: Parts
    private let trigger: RoundTrigger
    private let isClick: Bool
    private let model: ModelChoice
    // The setting "Sign commits through GitHub" at the start of the round. The outbox keeps it.
    private let signed: Bool
    // The co-author that each commit of the round names, from "Add an AI co-author line to
    // commits" at its start. The held changes are committed with it at once, and the fix commit
    // takes the setting again when it's made (RoundWrites.commitMessage).
    private let coAuthor: CoAuthor?
    // The setting "Handle comments on my PRs automatically". The consent of the state completes
    // the gate (ReviewsState.allowsAutoFix).
    private let autoFix: () -> Bool
    private let hooks: RoundHooks
    // Called before and after the writes of an earlier round, which a halt does not cancel. The
    // second call gives true when a halt came while they ran.
    private let holdHalts: () -> Void
    private let releaseHalts: () -> Bool

    init(
        pr: PRKey, parts: Parts, trigger: RoundTrigger, isClick: Bool, model: ModelChoice,
        signed: Bool, coAuthor: CoAuthor?, autoFix: @escaping () -> Bool, hooks: RoundHooks,
        holdHalts: @escaping () -> Void, releaseHalts: @escaping () -> Bool
    ) {
        self.pr = pr
        self.parts = parts
        self.trigger = trigger
        self.isClick = isClick
        self.model = model
        self.signed = signed
        self.coAuthor = coAuthor
        self.autoFix = autoFix
        self.hooks = hooks
        self.holdHalts = holdHalts
        self.releaseHalts = releaseHalts
    }

    private var store: ReviewsStore { parts.store }
    private var repos: RepoStore { parts.repos }
    private var sessions: PRSessions { parts.sessions }
    // The steps that this round shares with the conflict round.
    private var shared: RequestSessionTurn {
        RequestSessionTurn(
            pr: pr, kind: .request, repos: repos, sessions: sessions, own: parts.own,
            skills: parts.skills, userHome: parts.userHome, model: model)
    }

    // MARK: - The steps

    // Steps 1 to 8 of a new round, whose state is preparing.
    func start() async throws(Stop) -> Ended {
        guard let viewer = hooks.viewer() else { throw .failed(.readFailed(.notLoggedIn)) }
        do throws(RepoError) {
            try await repos.ensureClone(pr.repo)
        } catch {
            Self.logger.error("\(error.message, privacy: .private)")
            throw .failed(.prepareFailed)
        }
        try checkHalt()
        if let outbox = store.state.prs[pr]?.outbox {
            if CIHold.isApply(outbox) {
                // Nobody clicked for the CI fix now, so it goes back to its card.
                var said: [CIHoldReason] = []
                await store.update { [pr] state in
                    if var prState = state.prs[pr] {
                        said = CIHold.takeBack(&prState, why: nil)
                        state.prs[pr] = prState
                    }
                }
                hooks.changed()
                if !said.isEmpty { parts.writes.event(ProposalTexts.ciApplyHeld(pr, said)) }
            } else {
                try await sendEarlier(outbox)
            }
        }
        guard await parts.setup.trustsForStart(pr.repo) || hooks.takeTryOnce() else {
            throw .waitForTrust(refused: false)
        }
        try checkHalt()
        let full = try await read()
        guard full.state == .open else {
            await end(full, spent: false)
            return .closed
        }
        guard full.author.lowercased() == viewer.lowercased() else { throw .failed(.notYours) }
        guard !full.isCrossRepository else { throw .failed(.fork) }
        let state = store.state
        let wanted = WorkRule.wanted(
            full, state.prs[pr] ?? PRState(), fixFrom: state.fixFrom ?? state.turnedOnAt,
            viewer: viewer, trigger: trigger, autoFix: state.allowsAutoFix(autoFix()),
            baseline: Set(state.baseline), posted: Set(state.posted.map(\.id)))
        if full.truncated && !wanted.isEmpty {
            chosen = wanted.map(\.id)
            await markRead(full)
            throw .failed(.tooManyComments)
        }
        let items = Array(wanted.prefix(WorkRule.maxItems))
        guard !items.isEmpty else {
            await end(full, spent: true)
            return .nothing
        }
        await markRead(full)
        chosen = items.map(\.id)
        guard let base = BranchName(full.baseRef) else { throw .failed(.prepareFailed) }
        let (pr, repos) = (pr, repos)
        let fetched = try await git { () async throws(RepoError) in
            try await repos.fetchPR(pr, base: base)
        }
        try checkHalt()
        let token = UUID().uuidString.lowercased()
        // The preparation writes the input of the round. Each way to start a turn prepares it.
        var written: RequestInput?
        let begun = try await beginTurn { () async throws(RoundFailure) -> MineTurn in
            let prepared = try await prepare(
                full: full, items: items, fetched: fetched, viewer: viewer, token: token)
            written = prepared.input
            return prepared.turn
        }
        guard let input = written else { throw .failed(.startFailed) }
        let row = begun.row
        let (time, taken) = (parts.now(), Set(chosen))
        let seen = Self.seen(items, in: full)
        await store.update { state in
            guard var prState = state.prs[pr], var round = prState.round else { return }
            round.phase = .running
            round.headSHA = fetched.head
            // The base of a request round is the merge base: the check of a "by" commit uses it.
            round.baseSHA = fetched.mergeBase
            round.shortID = row.shortId
            round.sessionID = SessionID(row.sessionId)
            round.token = token
            round.items = seen
            // The time limit counts from the start of the turn.
            round.startedAt = time
            prState.round = round
            // Only a turn that started spends the click and takes its items out of held.
            prState.handleOlder = false
            prState.handleCopilot = false
            prState.spendRework(took: taken)
            prState.held.removeAll { taken.contains($0) }
            state.prs[pr] = prState
        }
        hooks.changed()
        return try await finish(
            input: input, session: row.sessionId, startedAt: begun.startedAt,
            begun: row)
    }

    // A round whose session ran when Bifrost started: wait for its end, then check its result
    // against the items, the head and the token that the state saved. The answered proposals
    // among the items come from the questions of the state, as the input of the round had them.
    func resume(_ round: ActiveRound) async throws(Stop) -> Ended {
        chosen = round.items.sorted { ($0.value, $0.key.text) < ($1.value, $1.key.text) }
            .map(\.key)
        // The user stopped it before the quit.
        guard !round.stoppedByUser else { throw .failed(.stopped) }
        // A round with no token has no result that can count.
        guard let head = round.headSHA, let mergeBase = round.baseSHA, let token = round.token,
            let id = round.sessionID?.text, hooks.viewer() != nil
        else { throw .failed(.noResult) }
        let files = RoundFiles(
            folder: repos.layout.inputFolder(pr.repo, number: pr.number), token: token)
        let input = RequestInput(
            resumed: pr, round: token, headSHA: head, mergeBase: mergeBase, itemIDs: chosen,
            mustPropose: ProposalRules.mustPropose(
                chosen, in: store.state.prs[pr]?.questions ?? [:]),
            files: RequestInput.Files(files, fullDiff: false))
        let started = shared.resumedStart(since: round.startedAt, now: parts.now())
        return try await finish(input: input, session: id, startedAt: started, begun: nil)
    }

    // Step 5: the turn in the one session of the PR. When the turn does not start, the round does
    // not reset the worktree: before the preparation the worktree holds only the work of a person
    // (for example after sessionBusy, or an Interrupt at the send), and after it the next round
    // checks it again after its wait. A prepared turn that waits again checks the worktree again
    // before its next send (checkWorktree).
    private func beginTurn(
        _ prepare: () async throws(RoundFailure) -> MineTurn
    ) async throws(Stop) -> BegunTurn {
        if hooks.stopRequested() { throw .failed(.stopped) }
        let begun: BegunTurn
        do throws(RoundFailure) {
            begun = try await shared.begin(
                prepare: prepare,
                recheck: { () async throws(RoundFailure) in try await checkWorktree() })
        } catch .notTrusted {
            throw .waitForTrust(refused: true)
        } catch .ownRequestWaits {
            throw .ownRequestFirst
        } catch {
            try checkHalt()
            throw .failed(error)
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
    // of the PR: the worktree at the head, the files of the round and the sandbox. An own request
    // of the user goes first, and changes that no round made stay (the safety net): in both
    // cases the round changes nothing.
    private func prepare(
        full: FullPR, items: [WorkItem], fetched: FetchedPR, viewer: String, token: String
    ) async throws(RoundFailure) -> (input: RequestInput, turn: MineTurn) {
        let (pr, repos) = (pr, repos)
        try await checkWorktree()
        let worktree = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.placeWorktree(pr, head: fetched.head)
        }
        if Task.isCancelled { throw .stopped }
        // When git can't say, the commit asks again and refuses, and the files stay in the copy.
        let canCommit = await repos.git.holdsSubmodule(pr) != true
        let input = try await writeInput(
            full: full, items: items, fetched: fetched, viewer: viewer, token: token,
            canCommit: canCommit)
        if Task.isCancelled { throw .stopped }
        let mine = try await shared.sandboxTurn(
            worktree: worktree, resultFile: input.files.result,
            prompt: PRSessionArgs.requestPrompt(input.files.input))
        return (input, mine)
    }

    // Steps 6 to 8: the end of the turn, the checks of the result, a fresh read and the outcome.
    private func finish(
        input: RequestInput, session: String, startedAt: Duration, begun: SessionRow?
    ) async throws(Stop) -> Ended {
        // The bytes of the result that the last check of the turn end accepted. The round checks
        // these bytes and never reads the file again, so a session that writes the file after the
        // end changes nothing. The turn ends at once when the result passes the check of the
        // round.
        let ended: RequestSessionTurn.TurnEnded<Data>
        do throws(RequestSessionTurn.Stopped) {
            ended = try await shared.waitForEnd(
                session: session, startedAt: startedAt, resultFile: input.files.result,
                begun: begun,
                check: { (try? RequestResult.check($0, input: input).get()) != nil ? $0 : nil },
                listed: { data in
                    let outcome = try? RequestResult.check(data, input: input).get()
                    let held = outcome?.heldPlans.flatMap(\.paths) ?? []
                    return Set((outcome?.commit?.paths ?? []) + held)
                },
                reset: { await resetAfterTurn(session, stoppedIt: $0) })
        } catch .timeout {
            throw .failed(.timeout)
        } catch .halted {
            throw .halted
        } catch {
            throw .failed(.stopped)
        }
        let (accepted, blocked) = (ended.accepted, ended.blocked)
        try checkHalt()
        let outcome: RequestOutcome
        do throws(RoundFailure) {
            if hooks.stopRequested() || store.state.prs[pr]?.round?.stoppedByUser == true {
                throw .stopped
            }
            outcome = try await result(accepted, input: input, blocked: blocked)
        } catch {
            try checkHalt()
            await resetAfterTurn(session, stoppedIt: blocked)
            throw .failed(error)
        }
        let full: FullPR
        do throws(Stop) {
            full = try await read()
        } catch {
            await resetAfterTurn(session, stoppedIt: blocked)
            throw error
        }
        guard full.state == .open else {
            await resetAfterTurn(session, stoppedIt: blocked)
            await end(full, spent: false)
            return .closed
        }
        var checked = await checkFix(outcome, full: full, input: input)
        // Whatever the last check stops waits for the user from here on, as a held reply or change.
        let check = shared.outgoing()
        checked = checked.holding(
            await commitHit(checked.commit, check, head: input.headSHA), check)
        try checkHalt()
        // The held changes come first, while the worktree still has every file of the session.
        // Each held change sits in a commit of its own now, or Bifrost couldn't keep it, so the
        // files of the round's changes go back to the head straight away, even while a person
        // uses the session and the resets below wait: an own request can't push one without an
        // Apply, and after a restart they don't look like a person's changes. Both steps run in a
        // task of their own, as the record at the end of the turn does, so a Stop can't cut their
        // git short and leave the held files behind.
        let (held, left) = await Task { [checked] in
            let (held, putBack) = await self.holdChanges(checked, head: input.headSHA)
            return (held, await self.repos.putBack(self.pr, paths: putBack, to: input.headSHA))
        }.value
        if !left.isEmpty { parts.writes.event(ProposalTexts.putBackFailedEvent(pr, left)) }
        let found = await heldHits(held, check)
        // With no fix to commit, the other files of the session go now.
        if checked.commit == nil { await resetAfterTurn(session, stoppedIt: blocked) }
        let saved = try await accept(
            checked, full: full, held: held, found: found,
            checks: checked.hasManyChanges ? ended.checks?.together : ended.checks)
        let final = try await send(saved.outbox)
        await succeed()
        if let failure = saved.unkept { await failHeld(failure) }
        await moveHeld(held, from: input.headSHA, onto: OutboxRules.pushedHead(final))
        await pruneHeld()
        // A fix that didn't go is a card too by now, so the count comes after the writes.
        let questions = store.state.prs[pr]?.questions ?? [:]
        return .accepted(checked, added: chosen.count { questions[$0]?.isQuiet == false })
    }

    // Whether the round's fix is still wanted, by the fresh read after the turn. When somebody
    // finished every item it was for, or pushed a change to one of its files, nobody knows that it
    // still fits, so it's held for the user like any other proposal. A branch that can't be read
    // here leaves that to the push, which checks the files again (Pusher). A fix that changes a
    // workflow never goes by itself, so that's held too.
    private func checkFix(_ outcome: RequestOutcome, full: FullPR, input: RequestInput) async
        -> RequestOutcome
    {
        guard let commit = outcome.commit else { return outcome }
        if commit.paths.contains(where: { CommitFileRule.pathRefusal($0) == .workflow }) {
            return outcome.holdingFix(ProposalTexts.workflowFix)
        }
        let state = store.state
        let isOver = OutboxRules.isOver(
            outcome.fixedByRound, full: full, viewer: hooks.viewer() ?? input.viewer,
            posted: Set(state.posted.map(\.id)), seen: state.prs[pr]?.round?.items ?? [:])
        guard let isOver else { return outcome.holdingFix(ProposalTexts.uncheckedMeanwhile) }
        if isOver { return outcome.holdingFix(ProposalTexts.finishedMeanwhile) }
        guard full.headSHA != input.headSHA, let target = PushTarget(full), !target.isFork else {
            return outcome
        }
        let pusher = Pusher(git: repos.git, address: repos.address(of: pr.repo))
        guard let remote = try? await pusher.fetchBranch(target.branch, pr: pr),
            (try? await pusher.changed(commit.paths, from: input.headSHA, to: remote, pr: pr))
                == true
        else { return outcome }
        return outcome.holdingFix(ProposalTexts.pushedMeanwhile)
    }

    // Reset the worktree after the turn (RequestSessionTurn.reset). The session of the round
    // decides whether a person uses it.
    private func resetAfterTurn(_ session: String, stoppedIt: Bool) async {
        await shared.reset(use: .session(session), stoppedIt: stoppedIt)
    }

    // Step 7: the strict check of the bytes that ended the turn, against the changes of the
    // worktree. With no accepted bytes, a read of the file gives the reason, for the text only. A
    // session that asked fails with blocked when its result is missing or bad. A good outcome
    // comes back with its commit messages as Bifrost commits them (RequestOutcome.credited).
    private func result(_ accepted: Data?, input: RequestInput, blocked: Bool)
        async throws(RoundFailure) -> RequestOutcome
    {
        guard let data = accepted else {
            if blocked { throw .blocked }
            let limit = RequestResult.maxBytes
            let read = await repos.readResult(at: input.files.result, limit: limit)
            throw read.failure(limit: limit) { data in
                if case .failure(let refusal) = RequestResult.check(data, input: input) {
                    refusal
                } else {
                    nil
                }
            }
        }
        guard let changed = await repos.changedPaths(pr) else { throw .endFailed }
        let failure: RoundFailure
        switch RequestResult.check(data, input: input, changed: changed) {
        case .success(let outcome):
            guard await byCommitsAreInThePR(outcome, input: input) else {
                failure = .badResult(ResultRefusal("a by commit that is not in the pull request"))
                break
            }
            return outcome.credited(coAuthor)
        case .failure(let refusal):
            failure = .badResult(refusal)
        }
        throw blocked ? .blocked : failure
    }

    // True when each "by" commit is a commit of the PR: after the merge base, and in the head of
    // the round.
    private func byCommitsAreInThePR(_ outcome: RequestOutcome, input: RequestInput) async -> Bool {
        for item in outcome.items {
            guard case .fixed(let by?) = item.outcome else { continue }
            guard by != input.mergeBase,
                await repos.isAncestor(input.mergeBase, of: by, in: pr.repo),
                await repos.isAncestor(by, of: input.headSHA, in: pr.repo)
            else { return false }
        }
        return true
    }

    // What the outgoing check finds in the fix: its message, or the lines it adds, from a commit of
    // the listed paths that goes nowhere (pruneHeld drops its ref). When git can't make that commit
    // or hand over its patch, nobody has read the lines, so that's a hit too. A commit that the
    // rules refuse goes on, as the fix's own commit then fails with the reason.
    private func commitHit(_ plan: CommitPlan?, _ check: OutgoingCheck, head: CommitID) async
        -> OutgoingCheck.Hit?
    {
        guard let plan else { return nil }
        if let hit = check.hit(plan.message) { return hit }
        let owner = NodeID.outgoingCheck
        let trial = HeldPlan(owner: owner, message: plan.message, paths: plan.paths)
        let made = await HeldChanges(git: repos.git).snapshot([trial], head: head, pr: pr)
        let change: HeldChange
        switch made[owner] {
        case .success(let kept)?: change = kept
        case .failure(.refused)?: return nil
        case .failure(.git)?, nil: return .unread
        }
        guard
            let patch = try? await repos.diff(
                pr.repo, from: head, to: change.commit, paths: plan.paths)
        else { return .unread }
        return check.hit(patch: patch)
    }

    // What the outgoing check finds in each held change, by its owner. The user sees a held change
    // anyway, so a hit only keeps it out of Apply all. One whose lines git can't read now counts as
    // a hit, since git may read them again by the time of an Apply.
    private func heldHits(
        _ held: [NodeID: Result<HeldChange, HeldFailure>], _ check: OutgoingCheck
    ) async -> [NodeID: OutgoingCheck.Hit] {
        var found: [NodeID: OutgoingCheck.Hit] = [:]
        for (owner, result) in held {
            guard case .success(let change) = result else { continue }
            found[owner] = await check.hit(change, of: pr, in: repos)
        }
        return found
    }

    // Step 8, first part: a held commit of each change of the outcome on the round's head, by the
    // item that owns it. A change with a file that someone edited after the turn isn't all the
    // session's, so Bifrost doesn't keep it, and when git can't list those edits it keeps none.
    // Each change Bifrost couldn't keep for a reason other than the commit rules gets a line in
    // the Event log, which the row's text points to. putBack holds the paths of every kept change,
    // for the round to put back to the head (RepoStore.putBack also does nothing off the head,
    // since the fix's commit takes the whole index). The files of the others are nowhere else, so
    // they stay in the copy like a change of a person.
    private func holdChanges(_ outcome: RequestOutcome, head: CommitID) async
        -> (held: [NodeID: Result<HeldChange, HeldFailure>], putBack: [String])
    {
        let plans = outcome.heldPlans
        guard !plans.isEmpty else { return ([:], []) }
        let unknown = await repos.unknownChanges(pr)
        var held: [NodeID: Result<HeldChange, HeldFailure>] = [:]
        var clean: [HeldPlan] = []
        for plan in plans {
            guard let unknown else {
                held[plan.owner] = .failure(.git("Bifrost couldn't read the changes of its copy."))
                continue
            }
            let edited = plan.paths.filter(Set(unknown).contains)
            if edited.isEmpty {
                clean.append(plan)
            } else {
                held[plan.owner] = .failure(
                    .git(
                        "A file of the change has an edit that no round made: "
                            + "\(edited.prefix(3).joined(separator: ", "))."))
            }
        }
        let made = await HeldChanges(git: repos.git).snapshot(clean, head: head, pr: pr)
        held.merge(made) { _, new in new }
        for plan in plans {
            if case .failure(.git(let reason))? = held[plan.owner] {
                parts.writes.event(ProposalTexts.heldNotKeptEvent(pr, reason))
            }
        }
        let kept = plans.filter { (try? held[$0.owner]?.get()) != nil }.map(\.owner)
        let lost = plans.filter { !kept.contains($0.owner) }
        repos.forget(pr, paths: lost.flatMap(\.paths))
        return (held, plans.filter { kept.contains($0.owner) }.flatMap(\.paths).sorted())
    }

    // What accept saved: the outbox of the writes, and, when Bifrost couldn't keep a held change,
    // why, for the row.
    private struct Accepted {
        let outbox: Outbox
        let unkept: HeldFailure?
    }

    // Step 8: the outcome in one save. A new outcome of an item ends its question. A Needs you item
    // gets a new question, with its place and the quote of the request, and so does a proposal,
    // with its summary as the text, its line and its ask, and either keeps the sentFrom mark of the
    // question it replaces; a No action item is handled, with the time that the round read as its
    // reply time. A proposal whose held change Bifrost couldn't keep holds its item instead, so Try
    // again works it again. The ticket keys come from the fresh read. The round goes to the posting
    // phase with the outbox of its writes, so the items of the writes wait in the outbox and no
    // round starts on them by itself. A save that fails sends no write: the outbox goes, and its
    // items wait in held.
    private func accept(
        _ outcome: RequestOutcome, full: FullPR, held: [NodeID: Result<HeldChange, HeldFailure>],
        found: [NodeID: OutgoingCheck.Hit], checks: ChecksProof?
    ) async throws(Stop) -> Accepted {
        let (pr, time, signed, order) = (pr, parts.now(), signed, chosen)
        let keys = TicketKeys.of(title: full.title, branch: full.headRef, body: full.body)
        // The stamps of the listed files from the record of the end of the turn, for the commit.
        let listed = outcome.commit?.paths ?? []
        // No record (a restart in the turn that left an own request file) gives an empty record:
        // each listed path then counts as changed, so no edit of a person goes into the fix.
        let stamps = listed.isEmpty ? nil : (repos.recordedStamps(pr, listed) ?? [:])
        var unkept: (items: [NodeID], failure: HeldFailure?) = ([], nil)
        let saved = await store.update { state in
            guard var prState = state.prs[pr], var round = prState.round, round.kind == .request,
                let head = round.headSHA, let mergeBase = round.baseSHA
            else { return }
            // A mark that waited too long goes before any item reads it.
            prState.pruneSentFrom(now: time)
            for item in outcome.items {
                // A reply of an earlier Apply may be on GitHub (Question.sentFrom), so the new
                // question of the item keeps that mark, and its Apply still looks before it posts.
                // An item with no new question (no action, or a held change the round can't keep)
                // keeps it aside for its next one.
                let sentFrom =
                    prState.questions[item.id]?.sentFrom ?? prState.keptSentFrom[item.id]?.from
                prState.keptSentFrom[item.id] = nil
                prState.questions[item.id] = nil
                let until = round.items[item.id] ?? time
                switch item.outcome {
                case .noAction:
                    prState.handled[item.id] = Handled(at: time, lastReplyAt: until)
                    prState.keptSentFrom[item.id] = sentFrom.map {
                        KeptSentFrom(from: $0, at: time)
                    }
                case .needsYou(let text):
                    prState.questions[item.id] = Self.question(
                        text, item: item.id, full: full, at: time, seenUntil: until)
                    prState.questions[item.id]?.sentFrom = sentFrom
                case .proposal(let plan):
                    let change: HeldChange?
                    switch Self.heldChange(of: plan, item: item.id, in: held) {
                    case .success(let made):
                        change = made
                    case .failure(let failure):
                        unkept.items.append(item.id)
                        unkept.failure = unkept.failure ?? failure
                        prState.keptSentFrom[item.id] = sentFrom.map {
                            KeptSentFrom(from: $0, at: time)
                        }
                        continue
                    }
                    prState.questions[item.id] = Self.question(
                        plan.summary, ask: ProposalRules.ask(for: plan, held: change, keys: keys),
                        line: plan.line, item: item.id, full: full, at: time, seenUntil: until)
                    prState.questions[item.id]?.sentFrom = sentFrom
                    prState.questions[item.id]?.mayHold =
                        plan.mayHold ?? change.flatMap { found[$0.owner] }
                    if change != nil { prState.questions[item.id]?.checks = checks }
                case .fixed, .noFix:
                    break
                }
            }
            // A conversation that somebody resolved during the turn makes its question start quiet,
            // and it's nothing to notify about.
            prState.hear(full.prThreads)
            prState.hold(unkept.items)
            prState.outbox = OutboxRules.plan(
                outcome, order: order, full: full, seen: round.items, head: head,
                mergeBase: mergeBase, startedAt: time, signed: signed)
            prState.outbox?.stamps = stamps
            if outcome.commit != nil { prState.outbox?.checks = checks }
            round.phase = .posting
            prState.round = round
            prState.lastError = nil
            state.prs[pr] = prState
        }
        hooks.changed()
        let prState = store.state.prs[pr]
        guard saved, prState?.round?.phase == .posting, let outbox = prState?.outbox else {
            await store.update { $0.prs[pr]?.dropOutbox(now: time, hold: true) }
            throw .wrote(.notSaved)
        }
        return Accepted(outbox: outbox, unkept: unkept.failure)
    }

    // The held change a proposal needs: none for a kind that has none, the change the round made
    // for the item (or for the item its sameAs names), or why Bifrost couldn't keep it.
    private static func heldChange(
        of plan: ProposalPlan, item: NodeID, in held: [NodeID: Result<HeldChange, HeldFailure>]
    ) -> Result<HeldChange?, HeldFailure> {
        let owner: NodeID
        switch plan.kind {
        case .change: owner = item
        case .sameChange(let other): owner = other
        case .ticket, .reply, .choices: return .success(nil)
        }
        switch held[owner] {
        case .success(let change)?: return .success(change)
        case .failure(let failure)?: return .failure(failure)
        case nil: return .failure(.git("The round has no held change for the item."))
        }
    }

    // Step 9, and the writes of an earlier round: send the writes of the outbox. A cancel (a
    // quit) keeps the state for the next start. The result is the outbox as the writes left it.
    @discardableResult
    private func send(_ outbox: Outbox, byItself: Bool = false) async throws(Stop) -> Outbox {
        let final: Outbox
        do throws(RoundFailure) {
            final = try await parts.writes.run(outbox, for: pr, byItself: byItself)
        } catch {
            try checkHalt()
            // The files of a fix that stayed in the copy, for the row.
            if error.waitsForYou { unsavedFiles = await repos.unknownChanges(pr) ?? [] }
            throw .wrote(error)
        }
        hooks.changed()
        return final
    }

    // Step 1: the writes of an earlier round. A halt does not cancel them (only a quit does), and
    // a halt that came while they ran stops the round right after them. A stop of the user then
    // fails the round with a text that says that the earlier writes went.
    // The writes of an own request of the user go through OwnRequests, with its texts, its Event
    // log lines and its Needs you. When they do not go, the round stops: the change of the user
    // is in the worktree (or in its commit, which the outbox keeps), so the round must not move
    // the worktree. The row keeps the reason of the own request. Only a click of this start sends a
    // push again that may have gone (QueuedJob.isClick). An Apply that doesn't go on goes back to
    // its card, so the round goes on without it.
    private func sendEarlier(_ outbox: Outbox) async throws(Stop) {
        holdHalts()
        var went = true
        if outbox.own {
            went = await parts.own.resend(pr, byItself: !isClick)
        } else {
            do throws(Stop) {
                try await send(outbox, byItself: !isClick)
            } catch {
                guard !isClick, outbox.applying, store.state.prs[pr]?.outbox == nil,
                    case .wrote(let why) = error, why.isBackOnCard
                else {
                    _ = releaseHalts()
                    throw error
                }
                hooks.changed()
                parts.writes.event(ProposalTexts.applyHeld(pr, why))
            }
        }
        let halted = releaseHalts()
        if Task.isCancelled { throw .halted }
        if !went { throw .failed(.changesNotOnGitHub) }
        guard halted else { return }
        if hooks.stopRequested() { throw .failed(.stoppedAfterEarlierWrites) }
        throw .halted
    }

    // A good round: it clears with the error of an earlier round.
    private func succeed() async {
        let pr = pr
        await store.update { state in
            guard state.prs[pr]?.round?.kind == .request else { return }
            state.prs[pr]?.round = nil
            state.prs[pr]?.lastError = nil
            state.prs[pr]?.waiting = nil
        }
        hooks.changed()
    }

    // A held change Bifrost couldn't keep held its items, while the round's other work went, and
    // the row says so with the rule the commit broke, or points at the Event log for a git
    // failure. Its files are still in the copy, so the row can discard them. succeed clears the
    // error of the PR, so this comes after it.
    private func failHeld(_ failure: HeldFailure) async {
        let reason =
            switch failure {
            case .refused(let refusal): refusal.message
            case .git: ProposalTexts.eventLogDetails
            }
        let (pr, text) = (pr, ProposalTexts.heldNotKept(reason))
        let files = await repos.unknownChanges(pr) ?? []
        await store.update { state in
            state.prs[pr]?.lastError = text
            guard !files.isEmpty else { return }
            state.prs[pr]?.waiting = WaitsForYou(reason: text, files: files, kind: .other)
        }
        hooks.changed()
    }

    // After the writes, each held change the round made on its head moves onto the head the push
    // left, so Apply later pushes it on top of the fix. One that doesn't come out the same there
    // goes out of date, and one git couldn't move stays on the round's head for Apply to rebuild.
    // With no push they all stay where they are. A shared change moves once, and every question
    // that holds it follows.
    private func moveHeld(
        _ held: [NodeID: Result<HeldChange, HeldFailure>], from head: CommitID,
        onto pushed: CommitID?
    ) async {
        guard let pushed, pushed != head else { return }
        let changes = held.values.compactMap { try? $0.get() }.filter { $0.base == head }
        let keeper = HeldChanges(git: repos.git)
        var moved: [CommitID: Rebuilt] = [:]
        for change in changes.sorted(by: { $0.owner.text < $1.owner.text }) {
            do throws(HeldFailure) {
                moved[change.commit] = try await keeper.rebuild(change, onto: pushed, pr: pr)
            } catch {
                Self.logger.error(
                    """
                    Bifrost couldn't move a held change of \(self.pr.text, privacy: .private) \
                    onto the pushed fix. \(String(describing: error), privacy: .private)
                    """)
            }
        }
        guard !moved.isEmpty else { return }
        let pr = pr
        await store.update { state in
            guard var questions = state.prs[pr]?.questions else { return }
            for (id, question) in questions {
                guard case .change(let change) = question.ask, let rebuilt = moved[change.commit]
                else { continue }
                switch rebuilt {
                case .same(let new): questions[id]?.ask = .change(new)
                case .outOfDate: questions[id]?.outOfDate = true
                }
            }
            state.prs[pr]?.questions = questions
            state.prs[pr]?.dropStaleScopeReason()
        }
        hooks.changed()
    }

    // Drop every held ref of the PR that it no longer needs (PRState.heldCommits): a change that
    // moved onto the pushed head leaves its old ref behind, and so does a proposal whose item got
    // a new outcome.
    private func pruneHeld() async {
        let keeping = store.state.prs[pr]?.heldCommits ?? []
        await HeldChanges(git: repos.git).prune(pr, keeping: keeping)
    }

    // The question of a Needs you item or a proposal for the panel: the text (a proposal's
    // summary), the ask and a proposal's line, the place of the item (the file and the line, or
    // the author of the comment) and the quote of the request. Each text is cut to its limit
    // before the save. The session only asks a plain question for a comment that wants it to
    // break its rules, so one with no other ask is stored as off-limits. Nobody waits for an answer
    // to a comment that's gone, so its question starts quiet.
    static func question(
        _ text: String, ask: Ask = .question(.offLimits), line: String? = nil, item: NodeID,
        full: FullPR, at time: Date, seenUntil: Date
    ) -> Question {
        guard let request = full.request(of: item) else {
            return Question(
                text: text, ask: ask, line: line, place: "A deleted comment", at: time,
                seenUntil: seenUntil, thread: full.truncated ? nil : .resolved)
        }
        let place: String
        if request.inThread, let thread = full.threads.first(where: { $0.thread.id == item }) {
            let path = thread.thread.path
            place = thread.thread.line.map { "\(path) line \($0)" } ?? path
        } else {
            place = "Comment from \(request.comment.author.login)"
        }
        let body = request.comment.body
        let quote =
            body.trimmed().isEmpty
            ? nil
            : body.utf16.count <= Question.maxQuote
                ? body : body.cut(utf16: Question.maxQuote - 1) + "\u{2026}"
        return Question(
            text: text, ask: ask, line: line, place: place.cut(utf16: Question.maxPlace),
            author: request.comment.author.login.cut(utf16: Question.maxAuthor), body: quote,
            url: request.comment.url.flatMap { Question.commentURL($0.absoluteString) },
            kind: request.inThread ? .thread : .comment, at: time, seenUntil: seenUntil)
    }

    // MARK: - The parts of the steps

    // The read time and the first Copilot review of the full read.
    private func markRead(_ full: FullPR) async {
        let pr = pr
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.checkedAt = full.updatedAt ?? prState.checkedAt
            prState.firstCopilotReview = prState.firstCopilotReview ?? full.firstCopilotReview
            state.prs[pr] = prState
        }
    }

    // A round that ends with no session: no item (the click is spent), or a closed PR. The error
    // of an earlier round stays.
    private func end(_ full: FullPR, spent: Bool) async {
        let pr = pr
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            prState.checkedAt = full.updatedAt ?? prState.checkedAt
            prState.firstCopilotReview = prState.firstCopilotReview ?? full.firstCopilotReview
            if spent {
                prState.handleOlder = false
                prState.handleCopilot = false
                // A rework round that finds nothing to take spent its own click: what's still
                // answered isn't work for any round. Any other round only spends what it took.
                if trigger == .rework { prState.reworkOnly = false }
                prState.spendRework(took: [])
            }
            prState.round = nil
            state.prs[pr] = prState
        }
        hooks.changed()
    }

    private func read() async throws(Stop) -> FullPR {
        let full: FullPR
        do throws(GitHubError) {
            full = try await RequestQueries.full(pr, client: parts.github)
        } catch {
            try checkHalt()
            Self.logger.error(
                """
                A read of \(self.pr.text, privacy: .private) failed. \
                \(error.message, privacy: .private)
                """)
            throw .failed(.readFailed(error))
        }
        try checkHalt()
        return full
    }

    // A git step of the repo store. A failure goes to the log, and the row gets a fixed text.
    private func git<Value>(_ step: () async throws(RepoError) -> Value) async throws(Stop)
        -> Value
    {
        let value: Value
        do throws(RepoError) {
            value = try await step()
        } catch {
            try checkHalt()
            Self.logger.error("\(error.message, privacy: .private)")
            throw .failed(.prepareFailed)
        }
        try checkHalt()
        return value
    }

    // The files of the round in the round folder, each with the round ID of the token in its
    // name. The full diff comes from git in the clone, the rules from the skills. A full diff
    // over ReviewInput.maxDiffBytes stays out: the session reads the files.
    private func writeInput(
        full: FullPR, items: [WorkItem], fetched: FetchedPR, viewer: String, token: String,
        canCommit: Bool
    ) async throws(RoundFailure) -> RequestInput {
        let (pr, repos) = (pr, repos)
        let text = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.diff(pr.repo, from: fetched.mergeBase, to: fetched.head)
        }
        let diff = text.flatMap { $0.utf8.count <= ReviewInput.maxDiffBytes ? $0 : nil }
        let folder = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.roundFolder(pr)
        }
        let round = RoundFiles(folder: folder, token: token)
        // The round takes its items in the same save that reads their questions, so from here on
        // a click on one of them is refused (ProposalRules.takesAnswer) instead of going into an
        // answer the input doesn't have, which this round's outcome would then drop.
        var questions: [NodeID: Question] = [:]
        let seen = Self.seen(items, in: full)
        await store.update { state in
            questions = state.prs[pr]?.questions ?? [:]
            guard state.prs[pr]?.round?.kind == .request else { return }
            state.prs[pr]?.round?.items = seen
        }
        hooks.changed()
        let held = await heldDiffs(of: items, in: questions)
        var input = RequestInput(
            full: full, items: items, questions: questions, heldDiffs: held, round: token,
            viewer: viewer, baseSHA: fetched.base, headSHA: fetched.head,
            mergeBase: fetched.mergeBase, files: RequestInput.Files(round, fullDiff: diff != nil))
        input.canCommit = canCommit
        let (skills, modeFile) = (parts.skills, Self.modeFile)
        let rules = await BlockingExecutor.run { () -> (mode: Data, rules: Data)? in
            guard
                let mode = FileManager.default.contents(
                    atPath: skills.appending(path: modeFile).path(percentEncoded: false)),
                let rules = FileManager.default.contents(
                    atPath: skills.appending(path: "skills/bifrost-humanise/rules.md")
                        .path(percentEncoded: false))
            else { return nil }
            return (mode, rules)
        }
        guard let rules else { throw .inputFailed }
        let names = input.files
        var files: [(name: String, data: Data)] = [
            (names.mode.lastPathComponent, rules.mode),
            (names.rules.lastPathComponent, rules.rules),
            (names.input.lastPathComponent, input.fileData),
        ]
        if let diff, let path = names.fullDiff {
            files.append((path.lastPathComponent, Data(diff.utf8)))
        }
        do throws(RepoError) {
            try await repos.writeInput(pr, files)
        } catch {
            Self.logger.error("\(error.message, privacy: .private)")
            throw .inputFailed
        }
        return input
    }

    // Each item of the round with the newest GitHub time of its comments in the read.
    private static func seen(_ items: [WorkItem], in full: FullPR) -> [NodeID: Date] {
        Dictionary(items.map { ($0.id, full.newestTime(of: $0.id) ?? $0.since) }) { first, _ in
            first
        }
    }

    // The diff of each held change that a question of the round's items holds, by its commit, so
    // the session can make the change again: the commit itself isn't in the worktree. One git
    // can't read is left out, and the input says so with a null diff.
    private func heldDiffs(of items: [WorkItem], in questions: [NodeID: Question]) async
        -> [CommitID: String]
    {
        let keeper = HeldChanges(git: repos.git)
        var diffs: [CommitID: String] = [:]
        for item in items {
            guard case .change(let held)? = questions[item.id]?.ask, diffs[held.commit] == nil
            else { continue }
            if let text = await keeper.diffText(held, pr: pr) { diffs[held.commit] = text }
        }
        return diffs
    }

    private func checkHalt() throws(Stop) {
        if Task.isCancelled { throw .halted }
    }
}
