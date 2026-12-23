// The writes of a request round (docs/behaviour/reviews.md, "The push and the writes"): the fix
// commit, the push, then the GitHub writes, in the order of the outbox (OutboxRules.plan). Each
// write goes exactly once:
// - The outbox is saved before each write, with the write as sending, and after it, with the
//   write as done. A save that fails stops the writes before the next write.
// - A write that a quit or an unknown answer cut off stays sending. The next run looks on GitHub
//   for it first: a reply or a PR comment of the viewer with the same text, made at most
//   OutboxRules.sentWindow before the start of the outbox. The fix commit of an earlier run is
//   found in the worktree (FixCommit), the push checks the branch first (Pusher, SignedPusher), a
//   resolve skips a resolved thread, and a review request skips a reviewer that GitHub lists as
//   requested.
// - A write that GitHub may have made (GitHubError.writeMayHaveHappened) is never sent again by
//   itself: the writes stop, the outbox stays, and only Try again goes on with it. A push that a
//   quit cut off is the same when it isn't on the branch: it never got there, or somebody took it
//   off again, and nothing tells those apart. So a run with no click behind it (byItself) sends
//   nothing then. A round and an own request wait for Try again, and an Apply goes back to its
//   card (ProposalApply).
// - A write into a conversation asks whether it may still go (MayGo), by the full read and by the
//   small read right before the write. When GitHub doesn't say, the write waits
//   (RoundFailure.notChecked). A reply that only says what's on GitHub already, a pushed fix or a
//   ticket edit, still goes under a new comment. Any other doesn't: an Apply goes back to its card
//   and shows the comment, and a round's item waits for a round that has read it. No conversation
//   with a comment the user hasn't seen is resolved, whoever wrote it, and neither is one whose
//   resolve may have gone before: somebody may have opened it again.
// - The writes of a PR wait for its turn (PRTurns), and a round leaves out a conversation that an
//   open submission of your draft holds, or it would answer beside you. The item waits for a later
//   round. An Apply is your own click, so it goes.
// - A push for a conversation that was resolved, deleted or answered by the user meanwhile doesn't
//   go. One that may have gone already is looked for on the branch first. A push that GitHub
//   refuses, or that can't merge, would stop the same way in each run. The change is never thrown
//   away in either case: an Apply's goes back to its card, and a round's fix gets one (holdFix),
//   while the replies that have nothing to do with it go.
// - A write that GitHub refuses in each run (OutboxRules.lasts) drops the outbox, so it never
//   blocks the PR. A failure of the network or of the login of gh keeps the outbox for Try again.
//   The user can drop a kept outbox (ReviewRounds.dropOutbox).
// - Each write goes to a thread or a comment of a fresh read of the PR. A merged or closed PR, a
//   PR that is not the user's, a fork and a cut read stop the writes. A draft review of the user
//   stops them too, because the replies would go into it. Before each later write, a read of
//   the state of the PR checks that it is still open.
// - A cancel (a quit) stops the writes at once and keeps the state, also in the fix commit and in
//   the push: a resume goes on from the write that was sending.
// - The writes wait postGap between two writes, for the limits of GitHub.
// - A fix that Bifrost can't commit, for a file that breaks a rule or a failure of git, stays in
//   the worktree and counts as a change of a person from then on, so no reset takes it. The writes
//   that say "Fixed by" drop, the other writes go, the items wait in held, and the row shows Needs
//   you with the files (RoundFailure.fixNotCommitted).
// - An item whose writes all went is handled. Each posted reply is kept with its ID and its text.
//   Each reviewer whose latest review requests changes and whose threads are all resolved gets a
//   new review request, one time for each head commit, never a bot.
// - A person can use the request session of the PR after its turn. While its row works or shows
//   a box (inUse), the writes do not reset the worktree, so the work of the person stays. The
//   next round resets the worktree after its wait, when the changes are changes of a round
//   (RepoStore.unknownChanges).
// - The outbox of an own request of the user (Outbox.own, OwnRequests) has only the commit and
//   the push. It writes no reply, so a cut read and a draft review of the user do not stop it. It
//   never resets the worktree: after a good commit the changes that the file does not list stay,
//   and a commit that is refused or that does not reach GitHub becomes changes again
//   (RepoStore.uncommit). The outgoing check looks at its commit before the push, and a hit, or
//   an outbox that's marked already (Outbox.stopped), keeps it there until the user has looked.
// - A fix commit never holds an edit of a person. Before the commit, a listed path with a change
//   that no round made (RepoStore.unknownChanges) stops the fix, and after the commit a listed
//   path with another stamp than before it does the same: the commit goes back to changes
//   (RepoStore.uncommit), the writes that say "Fixed by" drop, the other writes go, the items
//   wait in held, and the row shows Needs you (RoundFailure.fixHadEdits). The outbox keeps the
//   stamps of its listed paths (Outbox.stamps): the round saves them from its record at the end
//   of the turn, an own request from the read of its file. They stay after a restart. A change
//   gives uncommit, and an own outbox stays for a later run. An outbox with no stamps takes the
//   files that are there with no record as the changes of the round.
// - A round outbox that drops before its push went also resets the worktree to the head of the
//   round (its commit is made), unless a person uses the session, so the next own request
//   commits on its head.
// - A reset after the fix commit of a round runs only when the worktree has no change that no
//   round made (RepoStore.resetIfKnown), so a change of a person after the turn stays. Each reset
//   of a round follows the one rule of RequestSessionTurn.resetUnlessInUse.
// - A CI round (CIRound) commits and pushes its fix through commit and push, with the same checks
//   of the listed paths and of the push target, and with no outbox.
// - The outbox of an Apply (Outbox.applying, ProposalApply) has its held commit made already, so
//   no fix commit runs and the worktree is never reset. Its push stops on a branch that moved
//   rather than merging, so a held commit never goes through the merge and its fix-commit check
//   (Pusher.checkMerge): Apply rebuilds the change with the held rule and tries again instead. A
//   push that doesn't go sends nothing else, since every reply of the outbox says the change went.
//   When it drops, its items keep their proposals and aren't held. When it stays, it's marked
//   stopped, so only a click sends the rest, and the next run clears the mark before any write.
//   When it goes, the proposals that went leave the questions and one whose answer may have gone
//   keeps its card with a mark to look for it first (PRState.dropApplied), and the held refs the
//   PR no longer needs go, wherever the outbox runs from: Apply, Try again or a round.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
package final class RoundWrites {
    // The wait between two writes, against the secondary rate limit of GitHub.
    package static let postGap = Duration.seconds(1)

    private static let logger = Logger(bifrost: "reviews")

    private let store: ReviewsStore
    private let github: GitHubClient
    private let repos: RepoStore
    private let clock: any Clock<Duration>
    private let now: () -> Date
    private let viewer: () -> String?
    // A line for the user in the Event log: the reason of git or of GitHub for a write that
    // stopped. The row shows a fixed text.
    private let eventLine: (String) -> Void
    // True while a person can use the request session of the PR (PRSessions.requestInUse).
    private let inUse: (PRKey) -> Bool
    // The co-author of a commit now, from "Add an AI co-author line to commits"
    // (commitMessage).
    private let coAuthor: () -> CoAuthor?
    // The look for something private in a fix that goes on a card (holdFix), in the commit of an
    // own request or in a submission.
    let outgoing: () -> OutgoingCheck
    private let turns: PRTurns
    // The Event log's records of what stopped (record), and of a request round that ends here
    // (resume).
    let log: () -> LogWriter

    package init(
        store: ReviewsStore, github: GitHubClient, repos: RepoStore, clock: any Clock<Duration>,
        now: @escaping () -> Date, viewer: @escaping () -> String?,
        eventLine: @escaping (String) -> Void, inUse: @escaping (PRKey) -> Bool = { _ in false },
        coAuthor: @escaping () -> CoAuthor? = { nil },
        outgoing: @escaping () -> OutgoingCheck = { OutgoingCheck(environment: [:], homes: []) },
        turns: PRTurns = PRTurns(), log: @escaping () -> LogWriter = { .none }
    ) {
        self.turns = turns
        self.log = log
        self.outgoing = outgoing
        self.store = store
        self.github = github
        self.repos = repos
        self.clock = clock
        self.now = now
        self.viewer = viewer
        self.eventLine = eventLine
        self.inUse = inUse
        self.coAuthor = coAuthor
    }

    // The message as Bifrost commits it now: any AI credit out, also from a message stored before
    // the read took it out, then the trailer of the co-author when the setting is on
    // (Attribution.commitMessage). Every commit of a session's change goes through it.
    package func commitMessage(_ message: String) -> String {
        Attribution.commitMessage(message, coAuthor: coAuthor())
    }

    // Send the writes of the outbox of the PR that are not done or dropped, in order. The caller
    // saved the outbox first. At the end the state holds the outbox rules of the end: after the
    // last write, each done item is handled and the outbox goes; after a stop, the outbox goes
    // (its done items are handled, the others held) when the stop would come again in each run,
    // else it stays for Try again. The round of the state does not change. A cancel (a quit)
    // stops at once, also in the fix commit or the push, and keeps the state as it is. The
    // result is the outbox as the writes left it, so a round can read the pushed head from it.
    // head: a read of the head the caller made just now, for an outbox with only a commit and a
    // push. It takes the place of the read of the whole PR, so nothing is read between what the
    // caller decided on it and the push. byItself: no click started this run, so a push that a
    // quit cut off isn't sent again. shown: the comments the user saw before they clicked, with
    // when each one last changed, which aren't new to them.
    @discardableResult
    package func run(
        _ outbox: Outbox, for pr: PRKey, head: HeadRead? = nil, byItself: Bool = false,
        shown: [NodeID: Date] = [:]
    ) async throws(RoundFailure) -> Outbox {
        guard let viewer = viewer() else { throw .readFailed(.notLoggedIn) }
        // While your own submission goes, what the caller read of the head can get old.
        let head = turns.isTaken(pr) ? nil : head
        await turns.take(pr)
        defer { turns.give(pr) }
        var outbox = outbox
        if outbox.applying && outbox.stopped {
            // A click goes on with an Apply that stopped with a reason (its card, Try again or a
            // round that sends it first), so its mark goes before any write and a quit from here
            // on leaves the rest for the next poll.
            outbox.stopped = false
            let saved = await store.update { [outbox] state in
                guard state.prs[pr]?.outbox != nil else { return }
                state.prs[pr]?.outbox = outbox
            }
            guard saved, store.state.prs[pr]?.outbox == outbox else { throw .notSaved }
        }
        let owner = WritesOwner(outbox)
        let sending = OutboxSend(
            pr: pr, outbox: outbox, viewer: viewer, parts: self, head: head, byItself: byItself,
            shown: shown)
        let end: OutboxEnd
        let failure: RoundFailure?
        do throws(WriteStop) {
            try await sending.send()
            (end, failure) = (sending.fixStayed == nil ? .done : .drop, sending.fixStayed)
        } catch {
            switch error {
            case .halted: throw .stopped
            case .drop(let reason): (end, failure) = (.drop, reason)
            case .keep(let reason): (end, failure) = (.keep, reason)
            }
        }
        await finish(pr, sending.outbox, end, asked: sending.asked)
        // An Apply only stops like this when no click sends it again.
        if outbox.applying && end == .drop, case .pushFailed(.unknown)? = failure {
            await sayNotOnBranch(outbox, pr)
        }
        // The proposals that went left the questions, so their held refs can go too. An Apply
        // runs this only while no round of the PR runs, and a round only in its own job, so it
        // never overlaps a round's snapshot of held changes.
        if outbox.applying {
            let keeping = store.state.prs[pr]?.heldCommits ?? []
            await HeldChanges(git: repos.git).prune(pr, keeping: keeping)
        }
        // The change of the user did not reach GitHub, and its outbox goes: it stays in the
        // worktree as changes.
        if outbox.own && end == .drop { await repos.uncommit(pr, to: outbox.headSHA) }
        // A round whose fix commit is made but not pushed (its writes dropped before the push)
        // leaves the fix as HEAD: the worktree goes back to the head of the round, so the
        // next own request commits on it. A pushed fix stays. A held commit was never in the
        // worktree, so an applying outbox leaves the worktree alone.
        let posts = sending.outbox.posts
        let fix = posts.lazy.compactMap { post -> (commit: CommitID, paths: [String])? in
            // The commit ID is there once the commit was made (a dropped fix keeps it).
            guard case .commit(let paths, _, let made?) = post.write else { return nil }
            return (made, paths)
        }.first
        let pushed = posts.contains { post in
            if case .push = post.write { post.state == .done } else { false }
        }
        if let fix, !outbox.own && !outbox.applying && end == .drop && !pushed
            && !sending.resetBlocked
        {
            await takeBack(fix.commit, paths: fix.paths, to: outbox.headSHA, pr)
        }
        if let failure {
            Self.logger.notice(
                """
                The writes of \(pr.text, privacy: .private) stopped. \
                \(failure.message(for: .request), privacy: .private)
                """)
            throw failure
        }
        // The end of a round says it for the round.
        if owner != .round { log().worked(.writes(of: owner, pr)) }
        return sending.outbox
    }

    // At start: a request round that was posting when Bifrost quit sends the writes of its outbox
    // that are not done, then ends. A posting round with no outbox (a damaged outbox goes at the
    // read of the file) fails, and its items wait in held. A cancel keeps the round for the next
    // start.
    package func resume(_ pr: PRKey) async {
        guard let round = store.state.prs[pr]?.round, round.kind == .request,
            round.phase == .posting
        else { return }
        guard let outbox = store.state.prs[pr]?.outbox else {
            await endRound(pr, .endFailed, hold: Self.ordered(round.items))
            return
        }
        do throws(RoundFailure) {
            try await run(outbox, for: pr, byItself: true)
            await endRound(pr, nil, hold: [])
        } catch {
            if Task.isCancelled { return }
            // The files of a fix that stayed in the copy, for the row.
            let files = error.waitsForYou ? (await repos.unknownChanges(pr) ?? []) : []
            await endRound(pr, error, hold: [], files: files)
        }
    }

    // MARK: - The end

    private enum OutboxEnd {
        // Each write went: the done items are handled, and the outbox goes.
        case done
        // The outbox goes: its done items are handled, and the others are held, or keep their
        // proposals for an applying outbox.
        case drop
        // The outbox stays for Try again: its done items are handled.
        case keep
    }

    // Save the end of the outbox, the reviewers that the writes asked, and each posted reply.
    // An applying outbox that goes takes the proposals that went with it, and one that stays is
    // marked stopped. Its proposals stay until it goes, so its card can send the rest.
    private func finish(
        _ pr: PRKey, _ outbox: Outbox, _ end: OutboxEnd, asked: [String: CommitID]
    ) async {
        let time = now()
        let posted = OutboxRules.posted(outbox, pr: pr, at: time)
        await store.update { state in
            guard var prState = state.prs[pr], prState.outbox != nil else { return }
            switch end {
            case .done:
                OutboxRules.settle(&prState, outbox, now: time)
                prState.dropApplied(outbox)
                prState.outbox = nil
            case .drop:
                prState.outbox = outbox
                prState.dropOutbox(now: time, hold: !outbox.applying)
            case .keep:
                OutboxRules.settle(&prState, outbox, now: time)
                prState.outbox = outbox
                if outbox.applying { prState.outbox?.stopped = true }
            }
            prState.askedReviewers.merge(asked) { _, new in new }
            state.prs[pr] = prState
            let known = Set(state.posted.map(\.id))
            state.posted = Array(
                (state.posted + posted.filter { !known.contains($0.id) })
                    .suffix(ReviewsState.maxPosted))
        }
    }

    // The change of an Apply that a quit cut off isn't on the branch, and the Apply is gone: its
    // cards say why they wait for a click.
    private func sayNotOnBranch(_ outbox: Outbox, _ pr: PRKey) async {
        await store.update { state in
            for (id, question) in state.prs[pr]?.questions ?? [:] {
                if case .change(let change) = question.ask, outbox.seen[id] != nil,
                    change.commit == OutboxRules.fixCommit(outbox)
                {
                    state.prs[pr]?.questions[id]?.line = ProposalTexts.notOnBranch(question.line)
                }
            }
        }
    }

    // The end of a resumed round: the round clears, with the reason of a failure.
    private func endRound(
        _ pr: PRKey, _ failure: RoundFailure?, hold: [NodeID], files: [String] = []
    ) async {
        if let failure {
            if let record = failure.record(for: pr, kind: .request) { log().record(record) }
        } else {
            log().worked(.round(.request, pr))
        }
        await store.update { state in
            guard var prState = state.prs[pr], prState.round?.kind == .request else { return }
            // A posting round saved its outcome already, so an answered item now is a click that
            // came after, which it never took.
            prState.spendRework(took: prState.round?.phase == .posting ? [] : hold)
            prState.round = nil
            if let failure, failure.waitsForYou {
                prState.waiting = WaitsForYou(
                    reason: failure.message(for: .request), files: files, kind: .other)
                prState.lastError = nil
            } else if let failure {
                prState.fail(failure, .request)
            } else {
                prState.lastError = nil
            }
            prState.handleOlder = false
            prState.handleCopilot = false
            prState.hold(hold)
            state.prs[pr] = prState
        }
    }

    // The items of a round in the order of their times, then of their IDs.
    private static func ordered(_ items: [NodeID: Date]) -> [NodeID] {
        items.sorted { ($0.value, $0.key.text) < ($1.value, $1.key.text) }.map(\.key)
    }

    // MARK: - The parts of a run

    fileprivate var storeState: ReviewsState { store.state }

    // Your own submission still has something to say in the conversation.
    fileprivate func isHeld(_ conversation: NodeID, of pr: PRKey) -> Bool {
        store.files[pr].held.conversations.contains(conversation)
    }

    // Save the outbox of the PR. A failed save, or a PR whose outbox went (a drop), stops the
    // writes.
    fileprivate func save(_ outbox: Outbox, for pr: PRKey) async throws(WriteStop) {
        let saved = await store.update { state in
            guard state.prs[pr]?.outbox != nil else { return }
            state.prs[pr]?.outbox = outbox
        }
        guard saved, store.state.prs[pr]?.outbox == outbox else { throw .keep(.endFailed) }
    }

    fileprivate func read(_ pr: PRKey) async throws(GitHubError) -> FullPR {
        try await RequestQueries.full(pr, client: github)
    }

    fileprivate func readHead(_ pr: PRKey) async throws(GitHubError) -> HeadRead {
        try await HeadQueries.read(pr, client: github)
    }

    fileprivate func state(_ pr: PRKey, thread: NodeID?) async throws(GitHubError)
        -> (pr: PRLifecycle, thread: MayGo.Newest)
    {
        try await RequestQueries.state(pr, thread: thread, client: github)
    }

    // The questions of the PR take what a read of this run says about their conversations.
    fileprivate func hear(_ threads: [PRThread], of pr: PRKey) async {
        await store.update { $0.prs[pr]?.hear(threads) }
    }

    fileprivate func write(_ write: GitHubWrite) async throws(GitHubError) -> Data {
        try await github.write(write)
    }

    fileprivate func pause() async throws(WriteStop) {
        await waitBetweenWrites()
        if Task.isCancelled { throw .halted }
    }

    // The wait of postGap between two writes to GitHub, on the clock of the writes. The re-run
    // writes of a CI round wait too.
    func waitBetweenWrites() async {
        try? await clock.sleep(for: Self.postGap)
    }

    // What the outgoing check finds in the commit of an own request.
    fileprivate func found(
        in fix: CommitID, _ paths: [String], message: String, _ head: CommitID, _ pr: PRKey
    ) async -> OutgoingCheck.Hit? {
        await outgoing().hit(
            fix, from: head, paths: paths, message: commitMessage(message), of: pr, in: repos)
    }

    // The result of the fix commit: the commit, or the listed paths with an edit that no round
    // made. In the second case the worktree holds no commit of the run.
    enum CommitResult {
        case made(CommitID)
        case edited([String])
    }

    func commit(
        _ paths: [String], message: String, head: CommitID, pr: PRKey, own: Bool,
        stamps: [String: PathStamp]?
    ) async throws(FixCommitFailure) -> CommitResult {
        // The stamps of the listed files before git reads them. The outbox keeps them from the
        // result of the round or from the read of the own request file, also after a restart.
        var before = stamps
        if let kept = before {
            let changed = await repos.pathsChanged(pr, paths, since: kept)
            if !changed.isEmpty {
                // A commit of an earlier run (a quit in the commit) must not stay as HEAD.
                guard await repos.uncommit(pr, to: head) else { throw .uncommitFailed }
                return .edited(changed)
            }
        } else if !own {
            // An outbox with no stamps comes from a version that saved none. With no record of
            // the worktree (a restart), the listed files as they are now count as the round's.
            if !repos.hasRecord(pr) { await repos.markLeftovers(pr, only: Set(paths)) }
            // The stamps come first: an edit before them shows in the check of the record, and
            // an edit after them shows in the compare after the commit. No edit fits between.
            before = await repos.pathStamps(pr, paths)
            guard let unknown = await repos.unknownChanges(pr) else {
                throw .git("Bifrost couldn't read the changes of its copy.")
            }
            let listed = Set(paths)
            let edited = unknown.filter { listed.contains($0) }
            if !edited.isEmpty { return .edited(edited) }
        }
        if before == nil { before = await repos.pathStamps(pr, paths) }
        let fix = try await FixCommit.make(
            paths: paths, message: commitMessage(message), head: head, pr: pr, git: repos.git)
        // A listed file that changed while git made the commit can be in it: the commit goes back
        // to changes, so no edit of a person goes to GitHub inside it.
        if let before {
            let changed = await repos.pathsChanged(pr, paths, since: before)
            if !changed.isEmpty {
                guard await repos.uncommit(pr, to: head) else { throw .uncommitFailed }
                return .edited(changed)
            }
        }
        // The files of the session that the commit does not hold go, unless a person uses the
        // session now or the worktree has a change that no round made. The changes of an own
        // request that the file does not list stay.
        if !own {
            await RequestSessionTurn.resetUnlessInUse(
                pr, to: fix, repos: repos, inUse: inUse(pr), stoppedIt: false)
        }
        return .made(fix)
    }

    // Reset the worktree of the PR to the head of the round, also when a refused fix commit is
    // its HEAD, unless a person uses the session now. The worktree of an own request keeps its
    // files, and only a commit that git made goes back to changes. The result is true when the
    // worktree is at the head.
    @discardableResult
    fileprivate func resetWorktree(_ pr: PRKey, to head: CommitID, own: Bool) async -> Bool {
        if own { return await repos.uncommit(pr, to: head) }
        return await RequestSessionTurn.resetUnlessInUse(
            pr, to: head, repos: repos, inUse: inUse(pr), stoppedIt: false)
    }

    // The files of a fix that Bifrost couldn't commit stay in the copy, and from here on they count
    // as a person's, so no reset takes them. A commit that git made goes back to changes first. The
    // result is false when git couldn't move it.
    fileprivate func keepFiles(_ paths: [String], head: CommitID, _ pr: PRKey) async -> Bool {
        repos.forget(pr, paths: paths)
        return await repos.uncommit(pr, to: head, staged: true)
    }

    // A round's made fix that doesn't go leaves the copy: the reset takes it, or else only the fix
    // goes back and whatever has to stay does (RepoStore.takeBack).
    private func takeBack(_ fix: CommitID, paths: [String], to head: CommitID, _ pr: PRKey) async {
        if await resetWorktree(pr, to: head, own: false) { return }
        await repos.takeBack(pr, fix, paths: paths, to: head)
    }

    // A round's made fix that doesn't go by itself any more: each item it was for gets the card
    // that a round's end gives such a fix (RequestOutcome.holdingFix), and its writes leave the
    // outbox. The fix gets its held ref and the worktree goes back to the head before the save, so
    // a quit in between finds the fix in the outbox and does the same again. The result is the
    // outbox with the rest of its writes.
    fileprivate func holdFix(
        _ outbox: Outbox, for items: [NodeID], line: String, full: FullPR, _ pr: PRKey
    ) async throws(WriteStop) -> Outbox {
        guard let owner = items.first,
            let made = outbox.posts.first(where: { $0.id == OutboxRules.commitID }),
            case .commit(let paths, let message, let fix?) = made.write
        else { throw .keep(.commitFailed) }
        let held: HeldChange
        do throws(HeldFailure) {
            held = try await HeldChanges(git: repos.git).hold(
                fix, HeldPlan(owner: owner, message: message, paths: paths),
                head: outbox.headSHA, pr: pr)
        } catch {
            if Task.isCancelled { throw .halted }
            switch error {
            case .refused(let refusal): throw .drop(.commitRefused(refusal))
            case .git(let reason):
                record(.notKept(reason), of: .round, pr)
                throw .keep(.commitFailed)
            }
        }
        await takeBack(fix, paths: paths, to: outbox.headSHA, pr)
        let hit = await outgoing().hit(held, of: pr, in: repos)
        var rest = outbox
        rest.posts.removeAll { post in
            switch post.write {
            case .commit, .push: true
            default: post.item.map(items.contains) ?? false
            }
        }
        let time = now()
        let subject = message.split(separator: "\n").first.map(String.init) ?? ""
        let saved = await store.update { [rest] state in
            guard var prState = state.prs[pr], prState.outbox != nil else { return }
            for item in items {
                prState.questions[item] = RequestRound.question(
                    subject, ask: .change(held), line: line, item: item, full: full, at: time,
                    seenUntil: outbox.seen[item] ?? time)
                prState.questions[item]?.mayHold = hit
                prState.questions[item]?.checks = outbox.checks
            }
            prState.hear(full.prThreads)
            prState.held.removeAll { items.contains($0) }
            prState.outbox = rest
            state.prs[pr] = prState
        }
        guard saved, store.state.prs[pr]?.outbox == rest else { throw .keep(.endFailed) }
        return rest
    }

    // The push of the fix: a commit that GitHub signs (SignedPusher), or a git push (Pusher).
    // onMove: what the git push does on a branch with new commits. A signed push always stops
    // there, because GitHub refuses a branch that moved.
    func push(
        _ fix: CommitID, head: CommitID, paths: [String], signed: Bool, pr: PRKey,
        target: PushTarget, onMove: BranchMoved = .merge, sends: Bool = true
    ) async throws(PushRefusal) -> PushResult {
        let address = repos.address(of: pr.repo)
        let result: PushResult
        if signed {
            result = try await SignedPusher(
                git: repos.git, address: address, github: github, coAuthor: coAuthor()
            ).push(fix, head: head, paths: paths, pr: pr, to: target, sends: sends)
        } else {
            result = try await Pusher(git: repos.git, address: address)
                .push(fix, head: head, pr: pr, to: target, onMove: onMove, sends: sends)
        }
        await repos.markPushed(pr, fix)
        return result
    }

    // Write down what stopped, with what to do about it.
    func record(_ failure: WritesFailure, of owner: WritesOwner, _ pr: PRKey) {
        log().record(failure.record(of: owner, pr))
    }

    // An Apply that didn't go on by itself is back on its card.
    func recordHeld(_ why: RoundFailure, _ pr: PRKey) {
        if let record = why.heldRecord(for: pr) { log().record(record) }
    }

    // A fix is on GitHub, so a record of one that didn't get there is over.
    fileprivate func fixWent(_ pr: PRKey) { log().worked(.sendingFix(pr)) }

    // A line for the Event log, with each secret hidden.
    func event(_ text: String) {
        eventLine(TokenMask.mask(text, token: nil))
    }
}

// How the writes of an outbox stop.
private enum WriteStop: Error {
    // A cancel: the state stays as it is.
    case halted
    // The outbox goes: the stop would come again in each run.
    case drop(RoundFailure)
    // The outbox stays for Try again.
    case keep(RoundFailure)
}

// One run of the writes of an outbox: the outbox as it changes, and what the run read.
@MainActor
private final class OutboxSend {
    let pr: PRKey
    private(set) var outbox: Outbox
    // The reviewers that the run asked, with the head commit of each request.
    private(set) var asked: [String: CommitID] = [:]
    // Why the fix of a round is still in the copy with no commit (fixHadEdits, fixNotCommitted),
    // so the writes of the fix dropped.
    private(set) var fixStayed: RoundFailure?
    // True when a commit with an edit of a person stays as HEAD: no reset may remove it.
    private(set) var resetBlocked = false

    private let viewer: String
    private let parts: RoundWrites
    // The read of the head that the caller made just before the run, or nil.
    private let head: HeadRead?
    // The writes that were sending at the start: a quit or an unknown answer cut them off.
    private let cutOff: Set<String>
    // True when no click started the run (RoundWrites.run).
    private let byItself: Bool
    // The comments the user saw before their click (RoundWrites.run).
    private let shown: [NodeID: Date]
    // The newest full read of the PR in this run.
    private var full: FullPR?
    // True after the first write of this run, for the wait between two writes.
    private var wrote = false
    // True from a fresh read of the PR to the next write: that write needs no other check of the
    // state of the PR.
    private var readFresh = false

    init(
        pr: PRKey, outbox: Outbox, viewer: String, parts: RoundWrites, head: HeadRead?,
        byItself: Bool, shown: [NodeID: Date]
    ) {
        self.byItself = byItself
        self.shown = shown
        self.head = head
        self.pr = pr
        self.outbox = outbox
        self.viewer = viewer
        self.parts = parts
        cutOff = Set(outbox.posts.filter { $0.state == .sending }.map(\.id))
    }

    func send() async throws(WriteStop) {
        if Task.isCancelled { throw .halted }
        // Before any read, so a failed one never takes the place of the reason on the row.
        try await waitForLook()
        // An own outbox has only a commit and a push, which need the state, the author, the fork
        // flag and the push target of the PR. The small read of the head gives them, so no thread
        // page is read. A write of another kind reads the whole PR, as before.
        let target: PushTarget?
        if let head {
            target = try check(head)
        } else if outbox.own {
            target = try await freshHead()
        } else {
            let read = try await freshRead()
            target = PushTarget(read)
            if outbox.applying {
                try await checkApply(read, target)
            } else {
                try await checkFix(read, target)
            }
        }
        while let index = OutboxRules.next(outbox) {
            if Task.isCancelled { throw .halted }
            let post = outbox.posts[index]
            switch post.write {
            case .commit(let paths, let message, _):
                try await commit(index, paths: paths, message: message)
            case .push(_, let signed):
                try await waitForLook()
                try await push(index, signed: signed, target: target)
            case .reply(let item, _, _, _):
                try await reply(index, item: item)
            case .resolve(let item):
                try await resolve(index, item: item)
            case .comment(let item, _, _, _, _):
                try await comment(index, item: item)
            case .rerequest:
                try await rerequest(index)
            }
        }
    }

    // The commit of an own request that the user has to look at first stays, with its push.
    private func waitForLook() async throws(WriteStop) {
        guard outbox.own, outbox.stopped else { return }
        for post in outbox.posts where post.state == .done {
            guard case .commit(let paths, let message, let fix?) = post.write else { continue }
            let hit = await parts.found(in: fix, paths, message: message, outbox.headSHA, pr)
            if Task.isCancelled { throw .halted }
            throw .keep(.ownWaits(hit))
        }
    }

    // The push that hasn't gone yet, or that may have.
    private var openPush: (index: Int, signed: Bool, began: Bool)? {
        for (index, post) in outbox.posts.enumerated() {
            if case .push(_, let signed) = post.write, post.state == .todo || post.state == .sending
            {
                return (index, signed, post.state == .sending)
            }
        }
        return nil
    }

    // Whether an Apply may still go, by the fresh read, before anything is pushed
    // (OutboxRules.refusal). One that may not goes back to its card. A push that may have gone is
    // looked for first, since nothing else stops it once it's there and each reply then checks its
    // own conversation. A ticket edit is on its board before its outbox is made, so it always goes
    // on, and so does an Apply whose push is done.
    private func checkApply(_ full: FullPR, _ target: PushTarget?) async throws(WriteStop) {
        let items = outbox.seen.keys
        if items.contains(where: isTicket) || OutboxRules.pushDone(outbox) { return }
        let refusal = OutboxRules.refusal(
            items, full: full, questions: parts.storeState.prs[pr]?.questions ?? [:],
            seen: outbox.seen, known: known, viewer: viewer)
        guard let refusal else { return }
        if let push = openPush {
            if push.began {
                if refusal == .notChecked { throw .keep(refusal) }
                if try await isOnBranch(push.index, signed: push.signed, target) { return }
            }
        } else if !outbox.posts.allSatisfy({ $0.state == .todo }) {
            // Once a reply may be there, it's looked for before its conversation is checked.
            return
        }
        try await stopApply(refusal, full)
    }

    // The same for a round's fix (OutboxRules.isOver). One that nobody waits for goes on a card,
    // once it's made and unless it's on the branch already. When GitHub doesn't say, everything
    // waits for Try again.
    private func checkFix(_ full: FullPR, _ target: PushTarget?) async throws(WriteStop) {
        guard let push = openPush else { return }
        let items = outbox.posts.filter(OutboxRules.needsPush).compactMap(\.item)
        let isOver = OutboxRules.isOver(
            items, full: full, viewer: viewer,
            posted: Set(parts.storeState.posted.map(\.id)), seen: outbox.seen)
        guard let isOver else { throw .keep(.notChecked) }
        guard isOver else { return }
        if push.began, try await isOnBranch(push.index, signed: push.signed, target) { return }
        let open = outbox.posts.firstIndex { $0.id == OutboxRules.commitID && $0.state != .done }
        if let open, case .commit(let paths, let message, _) = outbox.posts[open].write {
            try await commit(open, paths: paths, message: message)
            // It has an edit of the user, or a file Bifrost can't commit, so it stays in the copy
            // and the row says so.
            if fixStayed != nil { return }
        }
        outbox = try await parts.holdFix(
            outbox, for: items,
            line: push.began ? ProposalTexts.notOnBranch : ProposalTexts.finishedMeanwhile,
            full: full, pr)
    }

    // Look for the change of a push that may have gone, and send nothing.
    private func isOnBranch(_ index: Int, signed: Bool, _ target: PushTarget?)
        async throws(WriteStop) -> Bool
    {
        do throws(WriteStop) {
            try await push(index, signed: signed, target: target, looks: true)
            return true
        } catch {
            guard case .drop(.pushFailed) = error else { throw error }
            return false
        }
    }

    private func stopApply(_ reason: RoundFailure, _ full: FullPR) async throws(WriteStop) {
        guard outbox.applying else { return }
        await parts.hear(full.prThreads, of: pr)
        throw .drop(reason)
    }

    // The newest full read of this run, or else a fresh one.
    private func whole() async throws(WriteStop) -> FullPR {
        if let full { return full }
        return try await freshRead()
    }

    // MARK: - The writes

    private func commit(_ index: Int, paths: [String], message: String) async throws(WriteStop) {
        // An Apply plans its held commit as made, and the worktree never held it, so a damaged
        // file is the only way here. Nothing is committed from the worktree for it.
        if outbox.applying { throw .drop(.commitFailed) }
        try await mark(index, .sending)
        let made: RoundWrites.CommitResult
        do throws(FixCommitFailure) {
            made = try await parts.commit(
                paths, message: message, head: outbox.headSHA, pr: pr, own: outbox.own,
                stamps: outbox.stamps)
        } catch {
            // A quit stopped git: the worktree keeps the fix, and the commit stays sending, so
            // the next run makes it or finds it.
            if Task.isCancelled { throw .halted }
            var refusal: CommitFileRefusal?
            switch error {
            case .uncommitFailed:
                // A commit with an edit that git could not move back stays as it is: a reset would
                // remove the edit from the worktree.
                resetBlocked = true
                record(.commitStays)
                throw .drop(.commitFailed)
            case .refused(let found): refusal = found
            case .git(let line): record(.commit(line))
            }
            if outbox.own {
                await parts.resetWorktree(pr, to: outbox.headSHA, own: true)
                throw .drop(refusal.map(RoundFailure.commitRefused) ?? .commitFailed)
            }
            if await !parts.keepFiles(paths, head: outbox.headSHA, pr) { resetBlocked = true }
            return try await leaveFix(.fixNotCommitted(refusal))
        }
        let fix: CommitID
        switch made {
        case .made(let commit): fix = commit
        case .edited(let files):
            record(.edited(files))
            // An own request stays for a run later. The stamps go, so the run commits the files
            // as they are then.
            if outbox.own {
                outbox.stamps = nil
                throw .keep(.ownFilesChanged)
            }
            return try await leaveFix(.fixHadEdits)
        }
        // The mark goes in the save that says the commit is made, so a quit can't lose the check.
        if outbox.own, !outbox.stopped {
            let hit = await parts.found(in: fix, paths, message: message, outbox.headSHA, pr)
            if Task.isCancelled { throw .halted }
            outbox.stopped = hit != nil
        }
        outbox.posts[index].write = .commit(paths: paths, message: message, commit: fix)
        try await mark(index, .done)
    }

    // A round leaves its fix in the copy: the writes that say "Fixed by" go, and the others go on.
    private func leaveFix(_ why: RoundFailure) async throws(WriteStop) {
        OutboxRules.dropFix(&outbox)
        fixStayed = why
        try await parts.save(outbox, for: pr)
    }

    // looks: only look for the change on the branch, and stop when it isn't there.
    private func push(
        _ index: Int, signed: Bool, target: PushTarget?, looks: Bool = false
    ) async throws(WriteStop) {
        var fix: CommitID?
        var paths: [String] = []
        for post in outbox.posts {
            if case .commit(let listed, _, let commit?) = post.write, post.state == .done {
                (fix, paths) = (commit, listed)
            }
        }
        guard let fix else { throw .drop(.pushFailed(.target)) }
        guard let target else { return try await refused(.target, looks: looks) }
        let sends = !looks && !(byItself && cutOff.contains(outbox.posts[index].id))
        try await beforeWrite(index)
        let result: PushResult
        do throws(PushRefusal) {
            result = try await parts.push(
                fix, head: outbox.headSHA, paths: paths, signed: signed, pr: pr, target: target,
                onMove: outbox.applying ? .stop : .merge, sends: sends)
        } catch {
            // A quit stopped git or gh: the push stays sending, and the next run checks the
            // branch first.
            if Task.isCancelled { throw .halted }
            // One with no line is on the row or on the card, and a round that fails with it has it
            // in its own record.
            if error.detail != nil { record(.push(error)) }
            // A push that can still go stays sending: the next run checks the branch first. The
            // Apply of one that isn't on the branch ends instead, and its card waits for a click.
            switch error {
            case .unknown("") where looks: throw .drop(.pushFailed(error))
            case .unknown where outbox.applying && !sends: throw .drop(.pushFailed(error))
            case .git, .unknown: throw .keep(.pushFailed(error))
            default: return try await refused(error, looks: looks)
            }
        }
        parts.fixWent(pr)
        outbox.posts[index].write = .push(commit: result.commit, signed: signed)
        try await mark(index, .done)
    }

    // The fix can't go, and trying it again by itself wouldn't help. A round's goes on a card with
    // the reason, so one click sends it later, and the replies that have nothing to do with it go
    // on. An Apply's is on its card already, and the change of an own request goes back to the
    // copy.
    private func refused(_ why: PushRefusal, looks: Bool) async throws(WriteStop) {
        if looks || outbox.applying || outbox.own { throw .drop(.pushFailed(why)) }
        outbox = try await parts.holdFix(
            outbox, for: outbox.posts.filter(OutboxRules.needsPush).compactMap(\.item),
            line: ProposalTexts.notPushed(why), full: try await whole(), pr)
    }

    private func reply(_ index: Int, item: NodeID) async throws(WriteStop) {
        if !outbox.applying, parts.isHeld(item, of: pr), !cutOff.contains(outbox.posts[index].id) {
            return try await mark(index, .dropped)
        }
        // The thread is gone, so there is nothing to reply to.
        guard let thread = try await whole().prThreads.first(where: { $0.id == item }) else {
            return try await mark(index, .done)
        }
        if let found = sent(index, in: thread.comments) {
            setComment(index, found.id)
            return try await mark(index, .done)
        }
        // The user has answered it, so a round leaves the thread as it is. An Apply shows them
        // their answer first, as any other new comment.
        if !outbox.applying, need(of: item, thread) == .answered {
            return try await mark(index, .dropped)
        }
        guard let body = OutboxRules.body(of: outbox.posts[index], in: outbox) else {
            return try await mark(index, .dropped)
        }
        let isTold = saysWhatIsThere(index, item)
        switch try await beforeWrite(index, in: thread, despiteNew: isTold) {
        case .resolved: return try await leaveOut(index, thread)
        case .newComment(nil):
            // Only the small read has it, so one more full read says who wrote what.
            _ = try await freshRead()
            return try await reply(index, item: item)
        case .newComment(let new?) where !isTold:
            if outbox.applying {
                throw .drop(
                    OutboxRules.newComment(
                        new, seen: outbox.seen[item], known: known, viewer: viewer))
            }
            // The agent hadn't read it, so the item waits for a round that has.
            return try await mark(index, .dropped)
        case .newComment, .notKnown, .yes: break
        }
        let node = try await send(.replyToThread(thread: item, body: body), index)
        // The reply went into a draft review of the user. It stays sending, so the next run looks
        // for it on GitHub after the user sends or deletes the draft.
        if node["state"]?.string == "PENDING" { throw .keep(.replyPending) }
        guard let id = node["id"]?.string.flatMap(NodeID.init) else {
            throw badAnswer()
        }
        setComment(index, id)
        try await mark(index, .done)
    }

    private func resolve(_ index: Int, item: NodeID) async throws(WriteStop) {
        guard let thread = try await whole().prThreads.first(where: { $0.id == item }),
            thread.resolved != true
        else { return try await mark(index, .done) }
        // A resolve goes only after the reply of its item.
        var reply: NodeID?
        for post in outbox.posts where post.state == .done {
            if case .reply(item, _, _, let made) = post.write { reply = made }
        }
        guard let reply else { return try await mark(index, .dropped) }
        // This resolve may have gone before, and then somebody opened the conversation again. So
        // it stays open, and the user decides.
        if cutOff.contains(outbox.posts[index].id), thread.resolved == false {
            return try await mark(index, .dropped)
        }
        switch try await beforeWrite(index, in: thread, after: reply) {
        case .resolved: return try await mark(index, .done)
        // Somebody wrote there too, so it stays open for that.
        case .newComment: return try await mark(index, .dropped)
        case .notKnown, .yes: break
        }
        let node = try await send(.resolveThread(item), index)
        guard node["isResolved"] == .bool(true) else { throw badAnswer() }
        try await mark(index, .done)
    }

    private func comment(_ index: Int, item: NodeID) async throws(WriteStop) {
        let full = try await whole()
        guard full.request(of: item) != nil else { return try await mark(index, .done) }
        if let found = sent(index, in: full.comments) {
            setComment(index, found.id)
            return try await mark(index, .done)
        }
        guard let body = OutboxRules.body(of: outbox.posts[index], in: outbox) else {
            return try await mark(index, .dropped)
        }
        guard let node = full.id else { throw badAnswer() }
        try await beforeWrite(index)
        let answer = try await send(.addPRComment(pr: node, body: body), index)
        guard let id = answer["node"]?.object?["id"]?.string.flatMap(NodeID.init) else {
            throw badAnswer()
        }
        setComment(index, id)
        try await mark(index, .done)
    }

    // Ask each reviewer of OutboxRules.reviewersToAsk for a new review, on a second fresh read
    // that shows the resolves of this run. When the user confirmed names, only those of them.
    private func rerequest(_ index: Int) async throws(WriteStop) {
        let first = try await whole()
        let full = try await freshRead()
        // A cut read can hide an open thread or a decision, so Bifrost asks nobody.
        if full.truncated { return try await mark(index, .dropped) }
        let state = parts.storeState
        var known = (state.prs[pr]?.askedReviewers ?? [:]).merging(asked) { _, new in new }
        let requested = Set(full.requested.map { $0.lowercased() })
        // A reviewer of a cut-off request that GitHub lists as requested was asked before.
        if cutOff.contains(outbox.posts[index].id),
            case .rerequest(let logins?, _) = outbox.posts[index].write
        {
            for login in logins where requested.contains(login.lowercased()) {
                asked[login] = full.headSHA
                known[login] = full.headSHA
            }
        }
        let targets = OutboxRules.reviewersToAsk(
            full, viewer: viewer,
            open: OutboxRules.openLogins(
                full, first, outbox, of: pr, viewer: viewer, in: parts.storeState),
            asked: known
        ).filter { target in
            guard let confirmed = outbox.confirmed else { return true }
            return confirmed.contains { $0.lowercased() == target.login.lowercased() }
        }
        guard !targets.isEmpty, let node = full.id else { return try await mark(index, .done) }
        outbox.posts[index].write = .rerequest(
            logins: targets.map(\.login), confirmed: outbox.confirmed)
        try await beforeWrite(index)
        _ = try await send(.requestReviews(pr: node, users: targets.compactMap(\.userID)), index)
        for target in targets { asked[target.login] = full.headSHA }
        try await mark(index, .done)
    }

    // MARK: - The steps

    // What the thread needs now, from when the round read it.
    private func need(of item: NodeID, _ thread: PRThread) -> ThreadNeed {
        ThreadNeed.of(
            thread, viewer: viewer, posted: Set(parts.storeState.posted.map(\.id)),
            since: outbox.seen[item])
    }

    // The comments that aren't new to the user: Bifrost's own replies, and what they were shown.
    private var known: [NodeID: Date] {
        let ours = outbox.posts.compactMap { post -> NodeID? in
            if case .reply(_, _, _, let id) = post.write { id } else { nil }
        }
        var known = shown
        for id in ours + parts.storeState.posted.map(\.id) { known[id] = .distantFuture }
        return known
    }

    // The stop when GitHub doesn't say how the conversation is: an Apply that has nothing on GitHub
    // yet goes back to its card, and any other outbox stays for Try again.
    private func notChecked(_ index: Int, _ item: NodeID) -> WriteStop {
        let isOut = outbox.posts.contains { post in
            if case .commit = post.write { false } else { post.state == .done }
        }
        return outbox.applying && !isOut && !saysWhatIsThere(index, item)
            ? .drop(.notChecked) : .keep(.notChecked)
    }

    // True when the reply says what GitHub or the board has already: the pushed fix, an earlier
    // commit of the PR or the ticket edit.
    private func saysWhatIsThere(_ index: Int, _ item: NodeID) -> Bool {
        if case .reply(_, nil, _, _) = outbox.posts[index].write { return true }
        return outbox.applying && isTicket(item)
    }

    private func isBroughtBack(_ item: NodeID) -> Bool {
        parts.storeState.prs[pr]?.questions[item]?.thread == .broughtBack
    }

    private func isTicket(_ item: NodeID) -> Bool {
        guard case .ticket? = parts.storeState.prs[pr]?.questions[item]?.ask else { return false }
        return true
    }

    // No reply goes into a resolved thread. When what the reply would have said is there already,
    // the pushed fix or the ticket edit, nothing is left to do for the item. Otherwise the item
    // isn't answered: a round holds it, and an Apply ends and its card goes quiet.
    private func leaveOut(_ index: Int, _ read: PRThread) async throws(WriteStop) {
        if saysWhatIsThere(index, read.id) {
            if let resolve = outbox.posts.firstIndex(where: { $0.write == .resolve(item: read.id) })
            {
                outbox.posts[resolve].state = .done
            }
            return try await mark(index, .done)
        }
        try await mark(index, .dropped)
        var thread = read
        thread.resolved = true
        await parts.hear([thread], of: pr)
        if outbox.applying { throw .drop(.alreadyResolved) }
    }

    // The comment of the viewer on GitHub that holds the write at the index, when a quit or an
    // unknown answer cut it off: its text now or, from an earlier version, before the AI credit
    // came out of it (OutboxRules.sentForms).
    private func sent(_ index: Int, in comments: [PRComment]) -> PRComment? {
        guard cutOff.contains(outbox.posts[index].id) else { return nil }
        for body in OutboxRules.sentForms(of: outbox.posts[index], in: outbox) {
            if let found = OutboxRules.sentComment(
                body, in: comments, viewer: viewer, since: outbox.startedAt)
            {
                return found
            }
        }
        return nil
    }

    // A fresh read of the head of the PR for an own outbox, with the checks that stop the writes
    // (as freshRead). It gives the push target, or nil when the head branch is not a branch name.
    private func freshHead() async throws(WriteStop) -> PushTarget? {
        let read: HeadRead
        do throws(GitHubError) {
            read = try await parts.readHead(pr)
        } catch {
            if Task.isCancelled { throw .halted }
            record(.read(error))
            throw stop(error)
        }
        return try check(read)
    }

    private func check(_ read: HeadRead) throws(WriteStop) -> PushTarget? {
        if Task.isCancelled { throw .halted }
        readFresh = true
        guard read.state == .open else { throw .drop(.prClosed) }
        guard read.author.lowercased() == viewer.lowercased() else { throw .drop(.notYours) }
        guard !read.isFork else { throw .drop(.fork) }
        return PushTarget(read)
    }

    // A fresh read of the PR, and the checks that stop the writes.
    private func freshRead() async throws(WriteStop) -> FullPR {
        let full: FullPR
        do throws(GitHubError) {
            full = try await parts.read(pr)
        } catch {
            if Task.isCancelled { throw .halted }
            record(.read(error))
            throw stop(error)
        }
        if Task.isCancelled { throw .halted }
        readFresh = true
        guard full.state == .open else { throw .drop(.prClosed) }
        guard full.author.lowercased() == viewer.lowercased() else { throw .drop(.notYours) }
        guard !full.isCrossRepository else { throw .drop(.fork) }
        // An own request writes no reply.
        if outbox.own { return full }
        // A cut read can hide a sent reply or show a thread as gone.
        guard !full.truncated else { throw .drop(.tooManyComments) }
        guard !full.viewerPending else { throw .keep(.ownPending) }
        self.full = full
        return full
    }

    // Wait between two writes, check that the PR is still open (a fresh read just checked it),
    // then save the write as sending. GitHub can have the write from this point. thread: the
    // conversation the write goes into, by the full read, which the same small read asks about.
    // after: Bifrost's reply there, for a resolve. The result is whether the write may go, and
    // nothing is saved when it may not. What the full read says already needs no wait and no
    // other read. despiteNew: it goes although somebody wrote there, once the full read says who.
    @discardableResult
    private func beforeWrite(
        _ index: Int, in thread: PRThread? = nil, after reply: NodeID? = nil,
        despiteNew: Bool = false
    ) async throws(WriteStop) -> MayGo {
        func stop(_ now: MayGo.Newest?) throws(WriteStop) -> MayGo? {
            guard let thread else { return nil }
            let answer = MayGo.of(
                thread, now: now, seen: outbox.seen[thread.id], known: known, reply: reply,
                isBroughtBack: parts.storeState.prs[pr]?.questions[thread.id]?.thread
                    == .broughtBack)
            switch answer {
            case .notKnown: throw notChecked(index, thread.id)
            case .resolved, .newComment(nil): return answer
            case .newComment: return despiteNew ? nil : answer
            case .yes: return nil
            }
        }
        if let answer = try stop(nil) { return answer }
        if wrote { try await parts.pause() }
        if Task.isCancelled { throw .halted }
        // The pause makes a full read too old for a conversation.
        if !readFresh || (thread != nil && wrote) {
            let now = try await checkOpen(thread?.id)
            if let answer = try stop(now) { return answer }
        }
        readFresh = false
        wrote = true
        try await mark(index, .sending)
        return .yes
    }

    // A merged or closed PR stops the writes, and its outbox goes. The result is the conversation
    // as it is now (RequestQueries.state).
    private func checkOpen(_ thread: NodeID?) async throws(WriteStop) -> MayGo.Newest {
        let state: (pr: PRLifecycle, thread: MayGo.Newest)
        do throws(GitHubError) {
            state = try await parts.state(pr, thread: thread)
        } catch {
            if Task.isCancelled { throw .halted }
            record(.read(error))
            throw stop(error)
        }
        if Task.isCancelled { throw .halted }
        guard state.pr == .open else { throw .drop(.prClosed) }
        return state.thread
    }

    // Send one GitHub write, and give the object of its answer. A refusal (the write did not
    // happen) puts the write back to todo; a write that GitHub may have made stays sending.
    // Either way the writes stop: a refusal that would come again in each run drops the outbox,
    // and its item waits in held; else the outbox stays.
    private func send(_ write: GitHubWrite, _ index: Int) async throws(WriteStop)
        -> [String: JSONValue]
    {
        let data: Data
        do throws(GitHubError) {
            data = try await parts.write(write)
        } catch {
            // A quit stopped gh: the write stays sending, and the next run looks for it first.
            if Task.isCancelled { throw .halted }
            record(.write(error))
            if !error.writeMayHaveHappened { try? await mark(index, .todo) }
            throw stop(error)
        }
        guard let node = write.answerNode(data) else {
            throw badAnswer()
        }
        return node
    }

    // GitHub answered with something Bifrost can't use.
    private func badAnswer() -> WriteStop {
        record(.write(.badAnswer))
        return .keep(stopped(.badAnswer))
    }

    private func record(_ failure: WritesFailure) {
        parts.record(failure, of: WritesOwner(outbox), pr)
    }

    private func stopped(_ error: GitHubError) -> RoundFailure {
        let counts = OutboxRules.counts(outbox)
        return .writesStopped(done: counts.done, total: counts.total, error)
    }

    // The stop of a failed read or write of GitHub: a refusal that would come again in each run
    // drops the outbox, and each other failure keeps it for Try again.
    private func stop(_ error: GitHubError) -> WriteStop {
        guard OutboxRules.lasts(error) else { return .keep(stopped(error)) }
        let counts = OutboxRules.counts(outbox)
        return .drop(.writesRefused(done: counts.done, total: counts.total, error))
    }

    private func setComment(_ index: Int, _ id: NodeID) {
        switch outbox.posts[index].write {
        case .reply(let item, let text, let by, _):
            outbox.posts[index].write = .reply(item: item, text: text, by: by, comment: id)
        case .comment(let item, let quote, let text, let by, _):
            outbox.posts[index].write = .comment(
                item: item, quote: quote, text: text, by: by, comment: id)
        default: break
        }
    }

    // Set the state of the write and save the outbox.
    private func mark(_ index: Int, _ state: PostState) async throws(WriteStop) {
        outbox.posts[index].state = state
        try await parts.save(outbox, for: pr)
    }
}
