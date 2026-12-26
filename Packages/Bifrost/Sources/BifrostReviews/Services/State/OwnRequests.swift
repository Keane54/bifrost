// The own requests of the user (docs/behaviour/reviews.md, "Your own requests"). Between rounds,
// the user can ask Claude in the request session of a PR for a change. Claude makes the change and
// writes the own request file (OwnRequestFile) with the paths and a commit message. Claude never
// commits or pushes, and never reaches GitHub: Bifrost commits and pushes the change through the
// writes of the fix of a round (RoundWrites), with an outbox that holds only the commit and the
// push (Outbox.own). So the change gets the same file rules, the same signed commit, the same
// checks of the push target, the same fetch and the same outcomes as a fix. After the commit, the
// changes that the file does not list stay in the worktree (a ruling of the user): the next round
// then stops with Requires attention, so the user decides about them.
// - The caller runs run(_:) only while no round of the PR holds its session and nobody uses the
//   session (ReviewRounds.checkOwnRequest), or in a round before the round changes the worktree
//   (the own request goes first, then the round starts again).
// - The file goes once the outbox that holds its change is saved, or after a refusal, and before
//   the commit, so no later run or round reads it again. A quit before that leaves it for the
//   next run. The check is as strict as the check of a round result: the PR, the commit that the
//   worktree is at, and the rules of the commit of a round (OwnRequestFile).
// - A refusal or writes that stop give the row Requires attention with the reason
//   (PRState.waitsForYou), and the change stays in the worktree: a commit that did not reach GitHub
//   becomes changes again (RoundWrites, WorkingCopies.uncommit). Each outcome goes to the Event
//   log.
// - The worktree can hold the merge with the markers of a conflict round, which is not on GitHub.
//   An own request on it is refused (OwnRequestStop.conflictMerge): a commit on it would push
//   that merge. A conflict round that finds the file at the end of its turn refuses it too
//   (refuse).
// - A listed file that changes between the read of the file and the end of the commit never goes
//   into the commit: the outbox keeps the stamps of the listed paths (Outbox.stamps),
//   and a change gives uncommit and a later run (the next poll or turn end while the session is
//   free).
// - Before the push, the outgoing check looks at the commit (RoundWrites). A hit keeps the commit
//   and the push in the outbox, marked (Outbox.stopped), and the row says Requires attention. So
//   does a file that Bifrost can't tell the user asked for: one that a turn of a round left, or one
//   that was there already when Bifrost opened. Only Try again pushes it, and Don't send the rest
//   puts the change back in the worktree. Address comments, or a round that starts by itself,
//   leaves it.
// - An own outbox that a quit cut off (with no reason on the row) sends the rest at the next run.
//   An outbox that waits for Try again, or the outbox of a round, stays as it is. Try again
//   sends a kept own outbox through resend, from the first step of a round.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
final class OwnRequests {
    private static let logger = Logger(bifrost: "reviews")

    private let store: ReviewsStore
    private let repos: RepoStore
    private let writes: RoundWrites
    private let now: () -> Date
    // The setting "Sign commits through GitHub" now. The outbox keeps it.
    private let signed: () -> Bool
    // A line for the user in the Event log.
    private let eventLine: (String) -> Void
    private let changed: () -> Void
    // The PRs whose session Bifrost has seen at rest with no own request file, and with no turn of
    // a round since. Only the user can start the turn that leaves the next file, so that one goes
    // out by itself. Any other file may be from a round (no hook runs in a PR session), so it
    // waits. A new start knows nothing of any PR, and nothing has to be saved for it.
    private var atRest: Set<PRKey> = []

    init(
        store: ReviewsStore, repos: RepoStore, writes: RoundWrites, now: @escaping () -> Date,
        signed: @escaping () -> Bool, eventLine: @escaping (String) -> Void,
        changed: @escaping () -> Void
    ) {
        self.store = store
        self.repos = repos
        self.writes = writes
        self.now = now
        self.signed = signed
        self.eventLine = eventLine
        self.changed = changed
    }

    // True when an item is at the path of the own request file of the PR.
    func waits(_ pr: PRKey) async -> Bool {
        await repos.copies.hasOwnRequest(pr)
    }

    // The session of the PR is at rest, with no own request file.
    func isAtRest(_ pr: PRKey) {
        atRest.insert(pr)
    }

    // Remove the own request file of the PR while its session is at rest. The result is true when
    // there was one.
    @discardableResult
    func clear(_ pr: PRKey) async -> Bool {
        let wasThere = await repos.copies.removeOwnRequest(pr)
        if await !waits(pr) { isAtRest(pr) }
        return wasThere
    }

    // A round sent its prompt, or may have.
    func turnBegan(_ pr: PRKey) {
        atRest.remove(pr)
    }

    // Act on the own request file of the PR, or send the rest of an own outbox that a quit cut
    // off. A cancel (a quit) keeps the outbox for the next run.
    func run(_ pr: PRKey) async {
        if let outbox = store.state.prs[pr]?.outbox {
            guard outbox.own, store.state.prs[pr]?.waitsForYou == nil else { return }
            _ = await send(outbox, for: pr, byItself: true)
            return
        }
        let read = await repos.copies.readOwnRequest(pr)
        // The callers run this only while nobody uses the session.
        if read == .missing { return isAtRest(pr) }
        let fromRound = !atRest.contains(pr)
        let plan: CommitPlan
        let head: CommitID
        do throws(OwnRequestStop) {
            (plan, head) = try await check(read, pr)
        } catch {
            // A quit ends git at once, which says nothing about the request.
            if Task.isCancelled { return }
            await clear(pr)
            await stop(pr, error, fromRound: fromRound)
            return
        }
        // An own request has no diff, so the merge base of its outbox is its head.
        let stamps = await repos.copies.pathStamps(pr, plan.paths)
        if Task.isCancelled { return }
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: now(), seen: [:],
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .todo,
                    write: .commit(paths: plan.paths, message: plan.message, commit: nil)),
                OutboxPost(
                    id: OutboxRules.pushID, state: .todo,
                    write: .push(commit: nil, signed: signed())),
            ],
            own: true, stamps: stamps, stopped: fromRound)
        let saved = await store.saveBeforeWrite { state in
            var prState = state.prs[pr] ?? PRState()
            guard prState.outbox == nil else { return }
            prState.outbox = outbox
            prState.waiting = nil
            state.prs[pr] = prState
        }
        // A quit can close the state before it's saved.
        if !saved, Task.isCancelled { return }
        // No later run or round reads it again.
        await clear(pr)
        guard saved, store.state.prs[pr]?.outbox == outbox else {
            await stop(pr, .notSaved, fromRound: fromRound)
            return
        }
        changed()
        Self.logger.info(
            "Bifrost commits and pushes an own request of \(pr.text, privacy: .private).")
        _ = await send(outbox, for: pr, fromRound: fromRound)
    }

    // Try again on a PR with a kept own outbox: send the rest of its writes. The result is true
    // when they went (or the PR has no own outbox), and false when they stopped, with the reason
    // on the row, or when a cancel (a quit) stopped them. byItself: the round that sends them came
    // from no click (RoundWrites.run). looked: the user chose Try again, so a commit that waited
    // for them to look at it can go. One that isn't made yet never waited, so it still will.
    func resend(_ pr: PRKey, byItself: Bool, looked: Bool) async -> Bool {
        guard var outbox = store.state.prs[pr]?.outbox, outbox.own else { return true }
        if looked && !OutboxRules.commitOpen(outbox) { outbox.stopped = false }
        await store.update { [outbox] state in
            guard state.prs[pr]?.outbox != nil else { return }
            state.prs[pr]?.waiting = nil
            state.prs[pr]?.outbox = outbox
        }
        changed()
        return await send(outbox, for: pr, byItself: byItself)
    }

    // A conflict round found the own request file of the PR at the end of its turn: the file goes
    // with no commit, and the row shows Requires attention with the reason. Bifrost can't tell
    // whether a person asked for the change, so the Event log line says that the agent made it.
    func refuse(_ pr: PRKey, _ reason: OwnRequestStop) async {
        guard await clear(pr) else { return }
        await stop(pr, reason, fromRound: true)
    }

    // After a poll: the row waits for changes in the copy that weren't on GitHub. When the copy has
    // none any more and is at the head GitHub has, somebody committed and pushed them, or undid
    // them, so the reason goes. One that names no files, as git couldn't list them then, gets them
    // now. A request that changed nothing keeps its reason, and so does anything git can't answer.
    func endWaiting(_ pr: PRKey, head: CommitID) async {
        guard let prState = store.state.prs[pr], let waiting = prState.waiting,
            waiting.kind != .askAgain, prState.outbox == nil,
            let at = await repos.copies.worktreeCommit(pr), at.conflictHead == nil,
            let paths = await repos.copies.changedPaths(pr)
        else { return }
        var next: WaitsForYou?
        if paths.isEmpty {
            guard at.commit == head, !waiting.files.isEmpty else { return }
        } else {
            guard waiting.files.isEmpty else { return }
            next = waiting
            next?.files = paths.sorted()
        }
        await store.update { state in
            if state.prs[pr]?.waiting == waiting { state.prs[pr]?.waiting = next }
        }
        changed()
    }

    // The commit of the file, and the commit that the worktree is at.
    private func check(_ read: ResultRead, _ pr: PRKey) async throws(OwnRequestStop)
        -> (CommitPlan, CommitID)
    {
        let data: Data
        switch read {
        case .data(let bytes): data = bytes
        case .tooLarge:
            throw .badFile(
                ResultRefusal(
                    "the file is larger than \(ReviewResult.count(RequestResult.maxBytes)) bytes"))
        case .notRegular, .missing:
            throw .badFile(ResultRefusal("the file is not a regular file"))
        }
        guard let at = await repos.copies.worktreeCommit(pr),
            let changed = await repos.copies.changedPaths(pr)
        else { throw .noWorktree }
        if at.conflictHead != nil { throw .conflictMerge }
        let head = at.commit
        switch OwnRequestFile.check(data, pr: pr, head: head, changed: changed) {
        case .success(let plan): return (plan, head)
        case .failure(let refusal): throw .badFile(refusal)
        }
    }

    // Send the commit and the push of the outbox. A good end clears the reason of the row. The
    // result is true when the writes went. fromRound: the file may be from the turn of a round.
    // byItself: a quit cut the outbox off and no click sends it (RoundWrites.run).
    private func send(
        _ outbox: Outbox, for pr: PRKey, fromRound: Bool = false, byItself: Bool = false
    ) async -> Bool {
        do throws(RoundFailure) {
            try await writes.run(outbox, for: pr, byItself: byItself)
        } catch {
            // A quit: the outbox stays, and the next run sends the rest.
            if Task.isCancelled { return false }
            // A listed file changed during the commit: the commit went back to changes, and the
            // outbox stays for a run at the next turn end. The row shows no reason.
            if error == .ownFilesChanged { return false }
            await stop(pr, .wrote(error), fromRound: fromRound || error == .ownWaits(nil))
            return false
        }
        await store.update { $0.prs[pr]?.waiting = nil }
        changed()
        eventLine(
            fromRound
                ? "Reviews: Bifrost committed and pushed a change that Huginn made while it "
                    + "worked on \(pr.text)."
                : "Reviews: Bifrost committed and pushed the change you asked for on \(pr.text).")
        return true
    }

    // The own request didn't go: the row shows Requires attention with the reason, and the Event
    // log gets one record of it, from here or from the step of the writes that failed. The reason
    // keeps the changed files of the worktree at this time (after a commit went back to changes),
    // so the row can offer Discard changes for them. fromRound: the file came from the turn of a
    // round.
    private func stop(_ pr: PRKey, _ reason: OwnRequestStop, fromRound: Bool) async {
        let text = reason.message
        let files = (await repos.copies.changedPaths(pr) ?? []).sorted()
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.waiting = WaitsForYou(
                reason: text, files: files, kind: reason == .conflictMerge ? .askAgain : .other)
            state.prs[pr] = prState
        }
        changed()
        Self.logger.notice(
            """
            An own request of \(pr.text, privacy: .private) did not go. \
            \(text, privacy: .private)
            """)
        if let record = reason.record(for: pr, fromRound: fromRound) { writes.log().record(record) }
    }
}
