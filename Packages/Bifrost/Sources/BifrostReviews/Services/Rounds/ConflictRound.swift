// One conflict round (docs/behaviour/reviews.md, "Merge conflicts"): Bifrost merges the base branch
// into the head of a PR of the user in its clone, Claude resolves the conflicts in the one request
// session of the PR, and Bifrost checks the result and commits the merge (never signed). It then
// waits on this Mac for the user, unless they let Bifrost push merges by itself and nothing stands
// against it (MergeWait). A push is Pusher's, never force. Claude never commits, pushes or reaches
// GitHub, and Bifrost trusts none of the result file (ConflictResult). The coordinator
// (ConflictRounds) makes one ConflictRound for each run of a job, and ends the round by how its
// steps stop. Each failure goes to the conflict mark of the pair of the round (ConflictMark), never
// to lastError.
//
// The steps:
// 1. The clone and the trust read, as for a request round. Writes that wait (an outbox) end the
//    round with no text: their fix can be in the worktree.
// 2. The fresh read of the head (HeadQueries). A closed PR, a PR with no conflicts now, and an
//    automatic round whose gate is closed (the setting and its consent) end with no text. A PR of
//    another author or from a fork fails.
// 3. The mark of the pair of the read (working), so no automatic round tries this pair again.
// 4. The fetch of the head and of the base branch. A head that moved since the read ends with no
//    text. Then the merge in the clone (ConflictMerge.start). One that git finished with
//    merge=union goes on at step 8, with no session.
// 5. The turn in the one request session of the PR (PRSessions.beginTurn). The turn first waits
//    until no person can use the session. Only then does the round change the folders of the
//    session (prepare): an own request file of the user goes first, and changes that no round
//    made stop the round with Requires attention (the safety net). Then the worktree moves to the
//    merge with the markers (placeWorktree), ConflictMerge.checkWorktree refuses a filter attribute
//    or a submodule before Claude starts, and the round folder gets the files of the round, each
//    with the round ID of a new token in its name.
// 6. The wait for the end of the turn on the result file of the round, at most the limit. An
//    own request file at the end of the turn shows that Claude changed files for a request in the
//    turn: Bifrost refuses the file, commits nothing, keeps the worktree and asks the user
//    (Requires attention). A result of needs-you fails with the reason of Claude.
// 7. The commit of the merge (ConflictMerge.commit): "Merge <base> into <branch>". A change of the
//    worktree that no round made, before or after the commit, stops the round with Requires
//    attention, and the merge does not go.
// 8. The merge gets its held ref, and the round takes the turn of the PR. A fresh read again: a
//    closed PR, a head that moved, and an automatic round whose gate is closed now end with no
//    text. Unless it may go by itself (whyItWaits), the merge is resolved here: the worktree goes
//    back to the head, and the mark keeps the merge for Push merge (pushKept) or Discard.
// 9. The posting phase with the merge, then the push (Pusher): the parents of the merge must be
//    the head and the base, and a branch with new commits gets nothing (BranchMoved.stop).
// 10. The end. A push that went: the worktree goes to the merge. A push that did not go: the
//    worktree goes back to the head, and the merge stays kept. A moved or a rewritten branch ends
//    with no text.
// From step 5 on, each failure resets the worktree to the head while nobody uses the session, and
// only when the worktree has no change that no round made (WorkingCopies.resetIfKnown). A round
// whose session ran when Bifrost started goes on at step 6 (resume). A posting round never pushes
// again by itself: a merge that isn't on the branch is kept for Push merge (resumePosting,
// pushKept).
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
final class ConflictRound {
    // A good end of a round.
    enum End: Sendable, Equatable {
        // The merge is on GitHub.
        case pushed(CommitID)
        // It's ready and waits for the user. why: what stopped it from going by itself, or empty.
        case resolved(KeptMerge, why: String)
    }

    // How the steps of a round stop.
    enum Stop: Error {
        // The mark of the pair of the round gets the text of the failure. An empty text (a moved
        // or a rewritten branch) is a quiet end.
        case failed(ConflictFailure)
        // The round ends with no text, and its working mark goes: the pair was not tried.
        case quiet
        // The work of a person in the worktree stops the round, and the worktree stays as it is.
        // The working mark goes. The row shows Requires attention with the reason, or with the
        // reason that the row has already (nil).
        case forYou(WaitsForYou?)
        // The clone needs the trust of the user. refused: claude refused the start.
        case waitForTrust(refused: Bool)
        // An automatic round found the session in use by a person. The round ends with no text and
        // its working mark goes, as for quiet, but the next free poll may start it again.
        case busy
        // The task of the round was cancelled.
        case halted
        // An own request file of the user waits. The round changed nothing: the own request goes
        // first, then the job starts the round again.
        case ownRequestFirst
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
        let turns: PRTurns
        let skills: URL
        // The home of the user in the user database, which holds the secret paths of the sandbox.
        let userHome: URL
        let now: () -> Date
    }

    // The names of the base branch and of the head branch, for the message of the merge.
    private struct Names {
        var base: String
        var branch: String
    }

    // The turn of the round in the session: its input, the merge to resolve, the head, the base
    // tip of the merge and the name of its branch (nil for a round of 1.7), the session and its
    // start on the clock of the sessions.
    private struct Turn {
        var input: ConflictInput
        var start: MergeStart
        var head: CommitID
        var base: CommitID
        var target: String?
        var session: String
        var startedAt: Duration
        // The row of the session when the turn began, or nil after a restart.
        var begun: SessionRow?
    }

    private static let logger = Logger(bifrost: "reviews")
    // The Bifrost mode of the skill, below the skills folder.
    static let modeFile = "skills/bifrost-resolve-conflicts/bifrost-mode.md"

    let pr: PRKey
    // The pair of the attempt: the pair of the poll at first, then the pair of the fresh read.
    private(set) var pair: ConflictPair?
    // The finished merge, once it has its held ref.
    private(set) var kept: KeptMerge?

    private let parts: Parts
    // The title of the PR in the poll, for the input file.
    private let title: String
    // True for a round of a Resolve conflicts or Push merge click: the setting does not gate it.
    private let clicked: Bool
    private let model: ModelChoice
    // The co-author that the merge commit names, from "Add an AI co-author line to commits" at
    // the start of the round.
    private let coAuthor: CoAuthor?
    // The gate of an automatic round now: the setting and its consent
    // (ReviewsState.allowsConflictFix).
    private let allowed: () -> Bool
    // Whether Bifrost may push a merge by itself now (ReviewsState.allowsMergePush).
    private let pushes: () -> Bool
    private let hooks: RoundHooks
    // A failure of the preparation of the turn that is a failure of the merge (the check of the
    // worktree, the input), which the turn gives as a failure of the session.
    private var refused: ConflictFailure?
    // The changes that the safety net found, sorted.
    private var unsavedFiles: [String] = []
    // True once the preparation moved the worktree to the merge with the markers.
    private var placed = false

    init(
        pr: PRKey, parts: Parts, pair: ConflictPair?, title: String, clicked: Bool,
        model: ModelChoice, coAuthor: CoAuthor?, allowed: @escaping () -> Bool,
        pushes: @escaping () -> Bool, hooks: RoundHooks
    ) {
        self.pr = pr
        self.parts = parts
        self.pair = pair
        self.title = title
        self.clicked = clicked
        self.model = model
        self.coAuthor = coAuthor
        self.allowed = allowed
        self.pushes = pushes
        self.hooks = hooks
    }

    private var store: ReviewsStore { parts.store }
    private var repos: RepoStore { parts.repos }
    private var sessions: PRSessions { parts.sessions }
    // The steps that this round shares with the request round.
    private var shared: RequestSessionTurn { sharedAtEnd(conflicted: []) }

    // The conflicted files count only at the end of the turn (RequestSessionTurn.Kind).
    private func sharedAtEnd(conflicted: [String]) -> RequestSessionTurn {
        RequestSessionTurn(
            pr: pr, kind: .conflict(Set(conflicted)), repos: repos, sessions: sessions,
            own: parts.own, skills: parts.skills, userHome: parts.userHome, model: model,
            wait: parts.writes.wait)
    }

    // MARK: - The steps

    // Steps 1 to 10 of a new round, whose state is preparing.
    func start() async throws(Stop) -> End {
        guard let viewer = hooks.viewer() else {
            throw .failed(.session(.readFailed(.notLoggedIn)))
        }
        do throws(RepoError) {
            try await repos.clones.ensureClone(pr.repo)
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
        if let base = read.base { pair = ConflictPair(head: read.head, base: base) }
        switch ConflictRoundRule.opening(
            read, viewer: viewer, clicked: clicked, allowed: allowed())
        {
        case .quiet: throw .quiet
        case .failed(let failure): throw .failed(failure)
        case .merge(let pair): await markWorking(pair)
        }
        guard let branch = BranchName(read.baseRef) else {
            throw .failed(.session(.badBase))
        }
        let fetched: FetchedPR
        do throws(RepoError) {
            fetched = try await repos.git.fetchPR(pr, base: branch)
        } catch {
            try checkHalt()
            throw .failed(.git(error.message))
        }
        try checkHalt()
        guard fetched.head == read.head else { throw .quiet }
        let start = try await merge(head: read.head, base: fetched.base)
        if start.conflicted.isEmpty { return try await finishJoined(start, read, fetched) }
        let token = UUID().uuidString.lowercased()
        var written: ConflictInput?
        let begun = try await beginTurn(head: read.head) { () async throws(RoundFailure) in
            let made = try await prepare(
                read: read, fetched: fetched, start: start, viewer: viewer, token: token)
            written = made.input
            return made.turn
        }
        guard let input = written else {
            throw .failed(.session(.startFailed(.unknown)))
        }
        let row = begun.row
        let (pr, time) = (pr, parts.now())
        await store.update { state in
            guard var prState = state.prs[pr], var round = prState.round, round.kind == .conflict
            else { return }
            round.phase = .running
            round.headSHA = read.head
            // The base of a conflict round is the tip of the base branch that it merged.
            round.baseSHA = fetched.base
            round.target = read.baseRef
            round.branch = read.headRef
            round.startSHA = start.auto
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
            input: input, start: start, head: read.head, base: fetched.base,
            target: read.baseRef, session: row.sessionId, startedAt: begun.startedAt, begun: row)
        return try await finish(turn, names: Names(base: read.baseRef, branch: read.headRef))
    }

    // A round whose session ran when Bifrost started: wait for its end, then go on from step 6
    // with the head, the base, the merge to resolve and the token that the state saved. The
    // conflicted paths come from the merge again; the worktree stays at the saved merge.
    func resume(_ round: ActiveRound) async throws(Stop) -> End {
        pair = savedPair() ?? pair
        // The user stopped it before the quit.
        guard !round.stoppedByUser else { throw .failed(.session(.stopped)) }
        // A round with no token has no result that can count.
        guard let head = round.headSHA, let base = round.baseSHA, let auto = round.startSHA,
            let token = round.token, let id = round.sessionID?.text, let viewer = hooks.viewer()
        else { throw .failed(.session(.noResult)) }
        let again = try await merge(head: head, base: base)
        let start = MergeStart(auto: auto, conflicted: again.conflicted, joined: again.joined)
        // It had its merge, and the files of the turn may have left the copy by now.
        if let made = round.fixSHA, await !HeldChanges(git: repos.git).isGone(made, pr: pr) {
            await repos.copies.markSaved(pr, in: made)
            return try await settle(
                KeptMerge(commit: made, files: start.files, target: round.target),
                head: head, base: base)
        }
        let mergeBase: CommitID
        do throws(RepoError) {
            mergeBase = try await repos.git.mergeBase(pr.repo, head, base)
        } catch {
            try checkHalt()
            throw .failed(.git(error.message))
        }
        let files = RoundFiles(
            folder: repos.layout.inputFolder(pr.repo, number: pr.number), token: token)
        let input: ConflictInput
        do throws(ConflictFailure) {
            // Only the token, the PR, the commits and the conflicts count for the check of the
            // result.
            input = try ConflictInput(
                pr: pr, round: token, url: pr.webURL.absoluteString, title: title, baseRef: "",
                headRef: "", headSHA: head, baseSHA: base, mergeBase: mergeBase, viewer: viewer,
                conflicts: start.conflicted,
                files: ConflictInput.Files(files, oursDiff: false, theirsDiff: false))
        } catch {
            throw .failed(error)
        }
        let turn = Turn(
            input: input, start: start, head: head, base: base, target: round.target,
            session: id,
            startedAt: shared.resumedStart(since: round.startedAt, now: parts.now()), begun: nil)
        var names: Names?
        if let target = round.target, let branch = round.branch {
            names = Names(base: target, branch: branch)
        }
        return try await finish(turn, names: names)
    }

    // A round that was posting when Bifrost quit, by the same rule as a CI fix
    // (CIRound.resumePosting). A merge on the branch is a good end, also when the gate is closed
    // now. One that isn't there, or may be, never goes again by itself: it's kept for Push merge.
    // It ends with no text when nobody needs it any more.
    func resumePosting(_ round: ActiveRound) async throws(Stop) -> End {
        guard let head = round.headSHA, let base = round.baseSHA, let commit = round.fixSHA else {
            throw .failed(.session(.endFailed))
        }
        pair = ConflictPair(head: head, base: base)
        await repos.copies.markSaved(pr, in: commit)
        let saved = store.state.prs[pr]?.conflict?.kept
        let merge = saved.flatMap { $0.commit == commit ? $0 : nil } ?? KeptMerge(commit: commit)
        let read: HeadRead
        do throws(Stop) {
            read = try await readHead()
        } catch {
            guard case .failed = error else { throw error }
            throw await keep(merge, head: head, .maybePushed)
        }
        let found = try await look(for: commit, head: head, read: read)
        switch ConflictRoundRule.posted(
            found, read, on: head, viewer: hooks.viewer(), isOpen: gateOpen())
        {
        case .landed(let commit):
            await moveToMerge(commit, of: [head, base])
            return .pushed(commit)
        case .keep(let why): throw await keep(merge, head: head, why)
        case .notYours:
            await resetWorktree(to: head)
            throw .failed(.session(.notYours))
        case .over:
            await resetWorktree(to: head)
            throw .quiet
        }
    }

    // Push merge on the merge that's kept for this head: look for it on the branch again, then push
    // it with no new session. A click that can't look sends nothing, and the merge stays kept. nil
    // when there's none to push: the branch moved, the PR goes into another branch, the conflicts
    // are gone, or the clone lost it. The round then starts afresh, and what it makes waits again.
    func pushKept() async throws(Stop) -> End? {
        guard clicked, let mark = store.state.prs[pr]?.conflict, let kept = mark.kept,
            let viewer = hooks.viewer(),
            await !HeldChanges(git: repos.git).isGone(kept.commit, pr: pr)
        else { return nil }
        let polled = pair
        await parts.turns.take(pr)
        defer { parts.turns.give(pr) }
        try checkHalt()
        pair = ConflictPair(head: mark.head, base: mark.base)
        let read = try await readHead()
        let found = try await look(for: kept.commit, head: mark.head, read: read)
        switch ConflictRoundRule.click(on: kept, found, read, head: mark.head, viewer: viewer) {
        case .landed(let commit):
            await moveToMerge(commit, of: [mark.head, mark.base])
            return .pushed(commit)
        case .push:
            // So a push that nobody knows the end of puts it in the CI chain (failConflict).
            self.kept = kept
            return .pushed(try await post(kept, head: mark.head, base: mark.base, read: read))
        case .startAfresh:
            pair = polled
            return nil
        case .over: throw .quiet
        case .failed(let failure): throw .failed(failure)
        }
    }

    // The merge gets its held ref and the copy goes back to the head. The coordinator saves it in
    // the mark (failConflict).
    private func keep(_ merge: KeptMerge, head: CommitID, _ why: ConflictFailure) async -> Stop {
        await holdRef(of: merge)
        await resetWorktree(to: head)
        return .failed(why)
    }

    private func holdRef(of merge: KeptMerge) async {
        await HeldChanges(git: repos.git).keep(merge.commit, pr: pr)
        kept = merge
    }

    private func look(for merge: CommitID, head: CommitID, read: HeadRead) async throws(Stop)
        -> PushedLook
    {
        let pusher = Pusher(git: repos.git, address: repos.clones.address(of: pr.repo))
        let found = await pusher.look(for: merge, on: head, read: read, pr: pr, signed: false)
        if case .yes = found {} else { try checkHalt() }
        return found
    }

    // Step 5: the turn in the one session of the PR. A failure after the preparation moved the
    // worktree to the merge puts it back at the head. The work of a person stays (forYou).
    private func beginTurn(
        head: CommitID, _ prepare: () async throws(RoundFailure) -> MineTurn
    ) async throws(Stop) -> BegunTurn {
        if hooks.stopRequested() { throw .failed(.session(.stopped)) }
        let begun: BegunTurn
        do throws(RoundFailure) {
            begun = try await shared.begin(
                answersYou: false, prepare: prepare,
                recheck: { () async throws(RoundFailure) in try await checkWorktree() })
        } catch .notTrusted {
            // The round starts again from its first step once you've trusted the repository.
            if placed { await resetWorktree(to: head) }
            throw .waitForTrust(refused: true)
        } catch .ownRequestWaits {
            throw .ownRequestFirst
        } catch .changesNotOnGitHub {
            throw .forYou(
                WaitsForYou(
                    reason: RoundFailure.changesNotOnGitHub.message(for: .conflict),
                    files: unsavedFiles, kind: .unpushed))
        } catch {
            // Before the preparation, the worktree holds only the work of a person: it stays.
            if placed { await resetWorktree(to: head) }
            try checkHalt()
            // A person uses the session. An automatic round did not try the pair, so it ends with
            // no text. A click gets the reason.
            if error == .sessionBusy, !clicked, refused == nil { throw .busy }
            throw .failed(refused ?? .session(error))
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
    // of the PR: the safety net, the worktree at the merge with the markers, its check, the files
    // of the round and the sandbox. A failure of the check or of the input is kept in refused.
    private func prepare(
        read: HeadRead, fetched: FetchedPR, start: MergeStart, viewer: String, token: String
    ) async throws(RoundFailure) -> (input: ConflictInput, turn: MineTurn) {
        let (pr, repos) = (pr, repos)
        try await checkWorktree()
        let worktree = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.copies.placeWorktree(pr, head: start.auto)
        }
        placed = true
        if Task.isCancelled { throw .stopped }
        do throws(ConflictFailure) {
            try await ConflictMerge.checkWorktree(pr: pr, start: start, git: repos.git)
        } catch {
            refused = error
            throw .prepareFailed(.unknown)
        }
        let input = try await writeInput(
            read: read, fetched: fetched, start: start, viewer: viewer, token: token)
        if Task.isCancelled { throw .stopped }
        let mine = try await shared.sandboxTurn(
            worktree: worktree, resultFile: input.files.result,
            prompt: PRSessionArgs.conflictPrompt(input.files.input))
        return (input, mine)
    }

    // The files of the round in the round folder, each with the round ID of the token in its
    // name: the input file, the mode file, and the diff of each side on the conflicted paths
    // since the merge base. A diff over ReviewInput.maxDiffBytes stays out: the session reads the
    // changes with git.
    private func writeInput(
        read: HeadRead, fetched: FetchedPR, start: MergeStart, viewer: String, token: String
    ) async throws(RoundFailure) -> ConflictInput {
        let (pr, repos, paths) = (pr, repos, start.conflicted)
        func diff(to commit: CommitID) async throws(RoundFailure) -> String? {
            let text = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
                try await repos.git.diff(pr.repo, from: fetched.mergeBase, to: commit, paths: paths)
            }
            return text.flatMap { $0.utf8.count <= ReviewInput.maxDiffBytes ? $0 : nil }
        }
        let ours = try await diff(to: read.head)
        let theirs = try await diff(to: fetched.base)
        let folder = try await RequestSessionTurn.repoStep { () async throws(RepoError) in
            try await repos.copies.roundFolder(pr)
        }
        let input: ConflictInput
        do throws(ConflictFailure) {
            input = try ConflictInput(
                pr: pr, round: token, url: pr.webURL.absoluteString, title: title,
                baseRef: read.baseRef, headRef: read.headRef, headSHA: read.head,
                baseSHA: fetched.base, mergeBase: fetched.mergeBase, viewer: viewer,
                conflicts: paths,
                files: ConflictInput.Files(
                    RoundFiles(folder: folder, token: token), oursDiff: ours != nil,
                    theirsDiff: theirs != nil))
        } catch {
            refused = error
            throw .inputFailed(.unknown)
        }
        let (skills, modeFile) = (parts.skills, Self.modeFile)
        let mode = await BlockingExecutor.run {
            FileManager.default.contents(
                atPath: skills.appending(path: modeFile).path(percentEncoded: false))
        }
        guard let mode else { throw .skillsMissing }
        let names = input.files
        var files: [(name: String, data: Data)] = [
            (names.mode.lastPathComponent, mode), (names.input.lastPathComponent, input.fileData),
        ]
        if let ours, let path = names.oursDiff {
            files.append((path.lastPathComponent, Data(ours.utf8)))
        }
        if let theirs, let path = names.theirsDiff {
            files.append((path.lastPathComponent, Data(theirs.utf8)))
        }
        do throws(RepoError) {
            try await repos.copies.writeInput(pr, files)
        } catch {
            throw .inputFailed(StepReason(error.message))
        }
        return input
    }

    // Steps 6 to 10: the end of the turn, the result, the commit, a fresh read and the push.
    // names: the names of the branches, or nil after a restart of a round that an older Bifrost
    // began (a fresh read gives them).
    private func finish(_ turn: Turn, names: Names?) async throws(Stop) -> End {
        if case .needsYou(let reason) = try await result(of: turn) {
            await resetWorktree(to: turn.head)
            throw .failed(.claude(reason))
        }
        let branches: Names
        if let names {
            branches = names
        } else {
            let read = try await readAgain(head: turn.head, target: turn.target)
            branches = Names(base: read.baseRef, branch: read.headRef)
        }
        let merge = try await commit(turn, branches)
        try await checkOutgoing(merge, head: turn.head)
        return try await settle(
            KeptMerge(commit: merge, files: turn.start.files, target: turn.target),
            head: turn.head, base: turn.base)
    }

    // A merge that git finished with merge=union. No session had a part in it, so it names no
    // co-author.
    private func finishJoined(
        _ start: MergeStart, _ read: HeadRead, _ fetched: FetchedPR
    ) async throws(Stop) -> End {
        let merge: CommitID
        do throws(ConflictFailure) {
            merge = try await ConflictMerge.finish(
                pr: pr, start: start, head: read.head, base: fetched.base,
                message: ConflictRule.mergeMessage(base: read.baseRef, branch: read.headRef),
                git: repos.git)
        } catch {
            try checkHalt()
            throw .failed(error)
        }
        try await checkOutgoing(merge, head: read.head)
        return try await settle(
            KeptMerge(commit: merge, files: start.files, target: read.baseRef),
            head: read.head, base: fetched.base)
    }

    // Step 8, and the push of a merge that may go by itself. When GitHub can't be read the merge
    // waits as well, as the work on it is done.
    private func settle(
        _ merge: KeptMerge, head: CommitID, base: CommitID
    ) async throws(Stop) -> End {
        await holdRef(of: merge)
        await saveMade(merge.commit)
        await parts.turns.take(pr)
        defer { parts.turns.give(pr) }
        try checkHalt()
        var why = ""
        do throws(Stop) {
            let read = try await readAgain(head: head, target: merge.target)
            if pushes() {
                if let wait = try await whyItWaits(merge, head: head, base: base) {
                    why = wait.message
                } else if pushes() {
                    return .pushed(try await post(merge, head: head, base: base, read: read))
                }
            }
        } catch {
            guard case .failed(.session(.readFailed)) = error else { throw error }
            if pushes() { why = MergeWait.notRead.message }
        }
        await resetWorktree(to: head)
        // A quit in there leaves the round to the next start, which puts the copy back.
        if Task.isCancelled, !hooks.stopRequested() { throw .halted }
        return .resolved(merge, why: why)
    }

    // The round has its merge, so a start goes on with that one and not with the files of the turn.
    private func saveMade(_ merge: CommitID) async {
        let pr = pr
        await store.update { state in
            guard let round = state.prs[pr]?.round, round.kind == .conflict,
                round.phase == .running
            else { return }
            state.prs[pr]?.round?.fixSHA = merge
        }
    }

    // What stands against pushing the merge without a click, or nil (ConflictRoundRule.wait).
    private func whyItWaits(
        _ merge: KeptMerge, head: CommitID, base: CommitID
    ) async throws(Stop) -> MergeWait? {
        try await ConflictRoundRule.wait(
            for: merge, on: head,
            sides: { () async throws(Stop) in
                let sides = try? await ConflictMerge.oneSided(
                    merge, head: head, base: base, pr: pr, git: repos.git)
                if sides == nil { try checkHalt() }
                return sides
            },
            now: { () async throws(Stop) in
                let now = try? await BranchQueries.merging(pr, on: parts.github)
                try checkHalt()
                return now
            },
            hasSubmission: {
                if store.files.shut(pr) != nil { return nil }
                return store.files[pr].submission?.isOpen == true
            })
    }

    // Step 6: the end of the turn, and the answer of the result. With no good result, a read of
    // the file gives the reason, for the text only. A session that asked fails as blocked when its
    // result is missing or bad.
    private func result(of turn: Turn) async throws(Stop) -> ConflictAnswer {
        let input = turn.input
        let ended: RequestSessionTurn.TurnEnded<ConflictAnswer>
        do throws(RequestSessionTurn.Stopped) {
            ended = try await sharedAtEnd(conflicted: turn.start.conflicted).waitForEnd(
                session: turn.session, startedAt: turn.startedAt, resultFile: input.files.result,
                begun: turn.begun,
                check: { try? ConflictResult.check($0, input: input).get() },
                refusal: { ConflictResult.check($0, input: input).refusal }, listed: { _ in [] },
                reset: { await resetWorktree(to: turn.head, stoppedIt: $0) })
        } catch .timeout {
            throw .failed(.session(.timeout))
        } catch .halted {
            throw .halted
        } catch {
            throw .failed(.session(.sessionEnded))
        }
        let (accepted, blocked, request) = (ended.accepted, ended.blocked, ended.ownRequest)
        try checkHalt()
        if request { try await refuseOwnRequest() }
        if hooks.stopRequested() || store.state.prs[pr]?.round?.stoppedByUser == true {
            await resetWorktree(to: turn.head, stoppedIt: blocked)
            throw .failed(.session(.stopped))
        }
        if let accepted { return accepted }
        await resetWorktree(to: turn.head, stoppedIt: blocked)
        if blocked { throw .failed(.session(.blocked)) }
        let limit = ConflictResult.maxBytes
        let read = await repos.copies.readResult(at: input.files.result, limit: limit)
        let failure = read.failure(limit: limit) {
            ConflictResult.check($0, input: input).refusal
        }
        throw .failed(.session(sessions.noResult(failure, of: turn.session)))
    }

    // An own request file of the turn, or one that came before the commit: the worktree holds the
    // merge, so Bifrost commits neither the request nor the merge. The file goes with its reason
    // on the row (OwnRequests.refuse), and the worktree stays for the user.
    private func refuseOwnRequest() async throws(Stop) -> Never {
        await parts.own.refuse(pr, .conflictMerge)
        throw .forYou(nil)
    }

    // Step 7: the commit of the merge. A person can change the worktree after the turn (a message
    // typed into the session): a change that no round made, before the commit or while git adds
    // the files, stops the round, so no part of it goes into the merge.
    private func commit(_ turn: Turn, _ names: Names) async throws(Stop) -> CommitID {
        try await checkNoPersonWork()
        let message = Attribution.commitMessage(
            ConflictRule.mergeMessage(base: names.base, branch: names.branch), coAuthor: coAuthor)
        let merge: CommitID
        do throws(ConflictFailure) {
            merge = try await shared.trying(
                again: { if case .git = $0 { true } else { false } }
            ) { () async throws(ConflictFailure) in
                try await ConflictMerge.commit(
                    pr: pr, start: turn.start, head: turn.head, base: turn.base, message: message,
                    git: repos.git)
            }
        } catch {
            try checkHalt()
            // The agent's own were found above, so this one came since then.
            if case .otherFiles = error { try await checkNoPersonWork() }
            await resetWorktree(to: turn.head)
            throw .failed(error)
        }
        try checkHalt()
        try await checkNoPersonWork()
        return merge
    }

    // The outgoing check of the lines that neither side had. A merge with a hit isn't even kept, so
    // no click can push it, and the worktree goes back to the head. A patch that git can't hand
    // over stops it as well.
    private func checkOutgoing(_ merge: CommitID, head: CommitID) async throws(Stop) {
        let diff = await repos.git.run(.mergeDiff(merge), in: .clone(pr.repo))
        try checkHalt()
        let found: (hit: OutgoingCheck.Hit, path: String)?
        if diff.end != .overflow && diff.succeeded {
            found = shared.outgoing().hit(merge: diff.stdout)
        } else {
            found = (.unread, "")
        }
        guard let found else { return }
        await resetWorktree(to: head)
        throw .failed(.mayHold(found.hit, path: found.path))
    }

    // An own request file, or a change of the worktree that no round made, stops the round with
    // Requires attention, and the worktree stays as it is (RequestSessionTurn.personWork).
    private func checkNoPersonWork() async throws(Stop) {
        switch await shared.personWork() {
        case .none:
            return
        case .ownRequest:
            try await refuseOwnRequest()
        case .unreadable:
            throw .failed(.git("Bifrost couldn't read the changes of its copy."))
        case .changes(let unknown):
            Self.logger.notice(
                """
                The copy of \(self.pr.text, privacy: .private) changed after the turn of the \
                conflict round, so Bifrost doesn't push the merge.
                """)
            throw .forYou(
                WaitsForYou(
                    reason: RoundFailure.changesNotOnGitHub.message(for: .conflict),
                    files: unknown, kind: .unpushed))
        }
    }

    // Step 8, and the names of the branches when the round didn't save them: a fresh read of the
    // head. A closed PR, a head that moved, another target than the merge's and an automatic round
    // whose gate is closed now end with no text.
    private func readAgain(head: CommitID, target: String?) async throws(Stop) -> HeadRead {
        let read: HeadRead
        do throws(Stop) {
            read = try await readHead()
        } catch {
            await resetWorktree(to: head)
            throw error
        }
        switch ConflictRoundRule.standing(
            read, on: head, target: target, viewer: hooks.viewer(), isOpen: gateOpen())
        {
        case .stands: return read
        case .over:
            await resetWorktree(to: head)
            throw .quiet
        case .notYours:
            await resetWorktree(to: head)
            throw .failed(.session(.notYours))
        }
    }

    // Step 9: the posting phase with the merge in one save, then the push. A failed save pushes
    // nothing. The mark keeps the merge until it's on the branch, so whatever stops the push, the
    // next click still has it.
    private func post(_ merge: KeptMerge, head: CommitID, base: CommitID, read: HeadRead)
        async throws(Stop) -> CommitID
    {
        let (pr, time) = (pr, parts.now())
        let saved = await store.saveBeforeWrite { state in
            guard var prState = state.prs[pr], var round = prState.round, round.kind == .conflict
            else { return }
            round.phase = .posting
            round.headSHA = head
            round.baseSHA = base
            round.fixSHA = merge.commit
            prState.round = round
            if prState.conflict?.kept != merge {
                prState.conflict = ConflictMark(
                    head: head, base: base, at: time, outcome: .resolved(""), kept: merge)
            }
            state.prs[pr] = prState
        }
        hooks.changed()
        guard saved, store.state.prs[pr]?.round?.phase == .posting else {
            await resetWorktree(to: head)
            throw .failed(.session(.notSaved))
        }
        return try await push(merge.commit, head: head, base: base, read: read)
    }

    // The push of the merge to the head branch of the fresh read, never signed. A cancel (a quit)
    // keeps the posting round for the next start. A push that went moves the worktree to the
    // merge; else the worktree goes back to the head.
    private func push(_ merge: CommitID, head: CommitID, base: CommitID, read: HeadRead)
        async throws(Stop) -> CommitID
    {
        guard let target = PushTarget(read) else {
            await resetWorktree(to: head)
            throw .failed(.push(.target))
        }
        let pusher = Pusher(git: repos.git, address: repos.clones.address(of: pr.repo))
        do throws(PushRefusal) {
            _ = try await pusher.push(
                merge, head: head, pr: pr, to: target, parents: [head, base], onMove: .stop)
        } catch {
            if Task.isCancelled { throw .halted }
            await resetWorktree(to: head)
            throw .failed(.push(error))
        }
        await moveToMerge(merge, of: [head, base])
        return merge
    }

    // After a merge on GitHub: the worktree goes to the merge. The commit with the markers has the
    // same parents, and the files are there already, so only HEAD and the index move, also when a
    // person uses the session or the worktree holds a change that no round made. That way the copy
    // isn't left on a commit that GitHub doesn't have. Anywhere else (a merge that waited, or that
    // git finished) its files are of another commit, and only a real move brings the merge's.
    private func moveToMerge(_ merge: CommitID, of parents: [CommitID]) async {
        if let now = await repos.copies.worktreeHead(pr) {
            let read = await repos.git.run(.catFile(now.hex), in: .clone(pr.repo))
            if read.succeeded, CommitObject(read.stdout)?.parents == parents {
                await repos.copies.uncommit(pr, to: merge)
            }
        }
        await resetWorktree(to: merge)
        await repos.copies.markPushed(pr, merge)
    }

    // MARK: - The parts of the steps

    // True when the round can act: a Resolve conflicts click, or the gate of the automatic rounds.
    private func gateOpen() -> Bool {
        clicked || allowed()
    }

    // Step 3: the mark of the pair, as working, so no automatic round tries the pair again.
    private func markWorking(_ pair: ConflictPair) async {
        let (pr, time) = (pr, parts.now())
        self.pair = pair
        await store.update { state in
            guard var prState = state.prs[pr], prState.round?.kind == .conflict else { return }
            prState.conflict = ConflictMark(
                head: pair.head, base: pair.base, at: time, outcome: .working)
            state.prs[pr] = prState
        }
        hooks.changed()
    }

    // The pair of the conflict mark of the state, for a round that goes on after a restart.
    private func savedPair() -> ConflictPair? {
        store.state.prs[pr]?.conflict.map { ConflictPair(head: $0.head, base: $0.base) }
    }

    // The merge of the base into the head in the clone (ConflictMerge.start).
    private func merge(head: CommitID, base: CommitID) async throws(Stop) -> MergeStart {
        let start: MergeStart
        do throws(ConflictFailure) {
            start = try await ConflictMerge.start(pr: pr, head: head, base: base, git: repos.git)
        } catch {
            try checkHalt()
            throw .failed(error)
        }
        try checkHalt()
        return start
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

    // Put the worktree at the commit (the head of the PR, or the merge that went): the merge with
    // the markers and the files of the session go. It does not run while a person can use the
    // session (it works or shows a box), and it keeps a change that no round made
    // (WorkingCopies.resetIfKnown). stoppedIt: the round stopped the session, so nobody uses it.
    // The result is true when the reset ran.
    @discardableResult
    private func resetWorktree(to commit: CommitID, stoppedIt: Bool = false) async -> Bool {
        await shared.reset(to: commit, use: .request, stoppedIt: stoppedIt)
    }

    private func checkHalt() throws(Stop) {
        if Task.isCancelled { throw .halted }
    }
}
