// What stands before a push of held changes (docs/behaviour/reviews.md, "The push and the writes"):
// an Apply (ProposalApply) and the fixes of a submission (DraftFixes) ask the same questions here,
// so nothing stands before one and not before the other. What an answer means for a card is here
// too: it goes out of date, its CI fix is lost, or it says why nothing went. What each of them
// saves, sends and does after a crash is its own.
import BifrostFoundation
import BifrostSessions
import Foundation

// How an Apply, or a submission's push of fixes, stops before its writes.
enum ApplyStop: Error {
    case end(ApplyEnd)
    // The change doesn't go on the branch as the user saw it, or its commit is gone.
    case outOfDate
    // The commit of a held CI fix is gone.
    case lost
}

@MainActor
final class ApplyChecks {
    private let store: ReviewsStore
    private let github: GitHubClient
    private let repos: RepoStore
    private let writes: RoundWrites
    // The login of the user, from the last good poll.
    private let viewer: () -> String?
    private let lacksWorkflowScope: () -> Bool
    // Read the gh login's scopes again, for a workflow change while they lack the workflow scope.
    private let readScopes: () async -> Void
    // The items that the last poll shows answered by the user, whose cards say so already.
    private let answered: (PRKey) -> Set<NodeID>
    // A line for the user in the Event log.
    private let eventLine: (String) -> Void
    private let changed: () -> Void

    // The polls in a row that a kept Apply of a held CI fix couldn't be checked at.
    var unread: [PRKey: Int] = [:]
    // The comments an Apply has shown the user since their cards were written, so the next click
    // goes. It's only in memory, so after a restart the first Apply shows them again.
    var shown: [NodeID: Date] = [:]

    init(
        store: ReviewsStore, github: GitHubClient, repos: RepoStore, writes: RoundWrites,
        viewer: @escaping () -> String?, lacksWorkflowScope: @escaping () -> Bool,
        readScopes: @escaping () async -> Void, answered: @escaping (PRKey) -> Set<NodeID>,
        eventLine: @escaping (String) -> Void, changed: @escaping () -> Void
    ) {
        self.store = store
        self.github = github
        self.repos = repos
        self.writes = writes
        self.viewer = viewer
        self.lacksWorkflowScope = lacksWorkflowScope
        self.readScopes = readScopes
        self.answered = answered
        self.eventLine = eventLine
        self.changed = changed
    }

    // Whether the held change can be pushed at all, before anything's read from GitHub. The scopes
    // the card went by can be old (they're read at a start, a Refresh or a turn-on), so they're
    // read once more before a workflow change is given up on.
    func checkHeld(_ held: HeldChange, _ pr: PRKey) async throws(ApplyStop) {
        if held.touchesWorkflow && lacksWorkflowScope() {
            await readScopes()
            if lacksWorkflowScope() { throw .end(await scopeRefused(pr)) }
        }
        switch await HeldChanges(git: repos.git).find(held.commit, pr: pr) {
        case .here: break
        case .gone: throw held.owner == CIHold.item ? .lost : .outOfDate
        case .unread: throw .end(.failed(ProposalTexts.couldntReadChange))
        }
    }

    // Whether a held CI fix is still needed, as the last read before its push. nil for any other
    // change, and when nothing could be read.
    func checkCI(_ held: HeldChange, _ pr: PRKey) async throws(ApplyStop) -> HeadRead? {
        guard held.owner == CIHold.item else { return nil }
        let now = try await ciFixNow(held.commit, base: held.base, pr)
        return try await checkClicked(now, held.commit, pr)
    }

    // MARK: - A held CI fix

    // What a fresh read of the head and a look on the branch say about a held CI fix that isn't
    // pushed yet or may be (CIApplyRule.now). looks: look on the branch whatever CI says, for a
    // fix whose push had begun.
    func ciFixNow(
        _ commit: CommitID, base: CommitID, _ pr: PRKey, looks: Bool = false
    ) async throws(ApplyStop) -> CIApplyRule.Now {
        let read: HeadRead
        do throws(GitHubError) {
            read = try await HeadQueries.read(pr, client: github)
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            return .unread
        }
        let mark = store.state.prs[pr]?.ci
        if let now = CIApplyRule.now(read, base: base, mark: mark, looks: looks) { return now }
        guard let target = PushTarget(read) else { return .goes(read) }
        let pusher = Pusher(git: repos.git, address: repos.clones.address(of: pr.repo))
        let look: CIApplyRule.Look
        do throws(PushRefusal) {
            let remote = try await pusher.fetchBranch(target.branch, pr: pr)
            if try await pusher.isAncestor(commit, of: remote, pr: pr) {
                look = .success(commit)
            } else {
                look = .success(
                    try await Self.landed(commit, on: base, remote: remote, pusher, pr))
            }
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            look = .failure(error)
        }
        return CIApplyRule.now(read, base: base, mark: mark, look: look)
    }

    // What a click on Apply or Try again does about what CI says now. The result is the read the
    // writes go by, or nil when the PR couldn't be read, which they then do themselves.
    func checkClicked(_ now: CIApplyRule.Now, _ commit: CommitID, _ pr: PRKey)
        async throws(ApplyStop) -> HeadRead?
    {
        switch CIApplyRule.click(now) {
        case .go(let read): return read
        case .outOfDate: throw .outOfDate
        case .say(let why, let read):
            try await sayFirst(why, commit, pr)
            return read
        case .fail(let refusal):
            throw .end(.failed(RoundFailure.pushFailed(refusal).message(for: .request)))
        }
    }

    // Goes on when the card says this about CI already. Else the card's line says it from now on,
    // and this click ends with the same reason and sends nothing.
    private func sayFirst(_ why: CIHoldReason, _ commit: CommitID, _ pr: PRKey)
        async throws(ApplyStop)
    {
        guard let held = CIHold.waiting(in: store.state.prs[pr]), held.change.commit == commit
        else { throw .end(.notNow(.changed)) }
        if ProposalTexts.ciSays(held.question.line, why) { return }
        await store.update { state in
            guard let now = CIHold.waiting(in: state.prs[pr]), now.change.commit == commit else {
                return
            }
            state.prs[pr]?.questions[CIHold.item]?.line = ProposalTexts.ciHeld(
                now.question.line, now: why)
        }
        changed()
        throw .end(.failed(ProposalTexts.ciUnclear(why)))
    }

    // MARK: - The fresh read

    // A fresh read before any git: an open PR that isn't a fork. RoundWrites checks the rest
    // before each write.
    func read(_ pr: PRKey) async throws(ApplyStop) -> FullPR {
        let full: FullPR
        do throws(GitHubError) {
            full = try await RequestQueries.full(pr, client: github)
        } catch {
            if Task.isCancelled { throw .end(.notNow(.notReady)) }
            writes.log().record(.notRead(pr, error))
            throw .end(.failed(RoundFailure.readFailed(error).message(for: .request)))
        }
        writes.log().worked(.reading(pr))
        if let shut = ApplyRule.isShut(full) {
            throw .end(.failed(shut.message(for: .request)))
        }
        return full
    }

    // Whether the Apply of the items may still go, by the fresh read (ApplyNeed.refusal). Nothing
    // goes when it may not, and the resolved ones go quiet. When somebody has written there since
    // the round read it, the card shows that first and the next click goes. A reply an earlier
    // Apply may have posted isn't new (Question.sentFrom), as RoundWrites looks for it, and neither
    // is an answer of the user's own that the card tells them about already. RoundWrites refuses a
    // cut read before any write, with its own reason. isNeeded: a conversation that isn't among
    // the items still waits for the change.
    func checkNeeded(
        _ items: [NodeID], _ full: FullPR, _ pr: PRKey, isNeeded: Bool = false
    ) async throws(ApplyStop) {
        await store.update { $0.prs[pr]?.hear(full.prThreads) }
        guard !full.truncated else { return }
        let prState = store.state.prs[pr] ?? PRState()
        let viewer = viewer() ?? ""
        shown.merge(
            ApplyRule.told(items, answered: answered(pr), in: full, viewer: viewer)
        ) { _, new in new }
        let refusal = ApplyNeed.refusal(
            items, full: full, questions: prState.questions, seen: Self.seen(items, prState),
            known: ApplyRule.known(
                items, questions: prState.questions, posted: store.state.posted.map(\.id),
                shown: shown, in: full, viewer: viewer),
            viewer: viewer, isNeeded: isNeeded)
        guard let refusal else { return }
        changed()
        if case .newComment(let comment, _, _) = refusal { shown[comment.id] = comment.changedAt }
        throw .end(.failed(refusal.message(for: .request)))
    }

    // The checks RoundWrites makes on its fresh read before the writes, for a submission's push,
    // which doesn't go through it, and for a ticket edit, whose board write comes before them
    // (ApplyRule.cantFollow).
    func check(_ full: FullPR) throws(ApplyStop) {
        guard let viewer = viewer() else { throw .end(.notNow(.notReady)) }
        if let refusal = ApplyRule.cantFollow(full, viewer: viewer) {
            throw .end(.failed(refusal.message(for: .request)))
        }
    }

    // MARK: - A change that can't go

    // A workflow change that the gh login can't push: the card says so while the panel is open,
    // and the row keeps the same text as its tip after that, until an Apply goes.
    func scopeRefused(_ pr: PRKey) async -> ApplyEnd {
        await store.update { $0.prs[pr]?.lastError = ProposalTexts.noWorkflowScope }
        changed()
        return .noWorkflowScope
    }

    // Every question that holds the old held commit takes the rebuilt change, so the card shows
    // the patch that goes. The result is false when the save failed.
    func replace(_ old: CommitID, with new: HeldChange, _ pr: PRKey) async -> Bool {
        let saved = await store.update { state in
            guard var questions = state.prs[pr]?.questions else { return }
            for (id, question) in questions {
                if case .change(let change) = question.ask, change.commit == old {
                    questions[id]?.ask = .change(new)
                }
            }
            state.prs[pr]?.questions = questions
        }
        changed()
        return saved
    }

    // Every question that holds the held commit goes out of date, so its card offers Redo.
    func outOfDate(_ commit: CommitID, _ pr: PRKey) async -> ApplyEnd {
        await store.update { state in
            guard var questions = state.prs[pr]?.questions else { return }
            for (id, question) in questions {
                if case .change(let change) = question.ask, change.commit == commit {
                    questions[id]?.outOfDate = true
                }
            }
            state.prs[pr]?.questions = questions
            state.prs[pr]?.dropStaleScopeReason()
        }
        changed()
        return .outOfDate
    }

    // The commit of the held CI fix is gone from the clone, so its card and its kept Apply go, with
    // a line in the Event log that says what happens to the failure (CIHold.lose).
    func lost(_ commit: CommitID, _ pr: PRKey, headMoved: Bool = false) async
        -> ApplyEnd
    {
        unread[pr] = nil
        var lost: LostFix?
        await store.update { state in
            guard var prState = state.prs[pr] else { return }
            lost = CIHold.lose(commit, from: &prState, headMoved: headMoved)
            state.prs[pr] = prState
        }
        changed()
        guard let lost else { return .notNow(.changed) }
        event(ProposalTexts.ciFixLostEvent(pr, lost))
        return .lost(lost)
    }

    // A line for the Event log, with each secret hidden.
    func event(_ text: String) {
        eventLine(TokenMask.mask(text, token: nil))
    }

    // The newest GitHub time of each item's comments when its round read them.
    static func seen(_ items: [NodeID], _ prState: PRState) -> [NodeID: Date] {
        var times: [NodeID: Date] = [:]
        for item in items { times[item] = prState.questions[item]?.seenUntil }
        return times
    }

    // GitHub's signed commit of the held change on the branch, or nil: a child of its base with its
    // exact tree, as SignedPusher finds it. The push then finds it too and sends nothing, so the
    // replies of an Apply that stopped after its push still go.
    static func landed(
        _ commit: CommitID, on base: CommitID, remote: CommitID, _ pusher: Pusher, _ pr: PRKey
    ) async throws(PushRefusal) -> CommitID? {
        let tree = try await pusher.object(commit, pr: pr).tree
        return try await pusher.signedCommit(of: tree, on: base, remote: remote, pr: pr)
    }
}
