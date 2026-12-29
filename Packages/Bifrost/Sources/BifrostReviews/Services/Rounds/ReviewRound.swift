// One review round (docs/behaviour/reviews.md, "Review rounds"): Claude reviews the PR of another
// person in a read-only session. The result stays on this Mac, and the round writes nothing to
// GitHub: only a click in the Review panel sends it. The coordinator
// (ReviewRounds) makes one ReviewRound for each run of a job, and ends the round by how its steps
// stop.
//
// The steps, after a click on Review:
// 1. The clone of the repository (a click tries a failed clone again at once), and the trust read
//    of Claude Code. A clone with no trust waits for the trust step, unless the round has the one
//    start of a click or of the end of a trust step: claude then judges the trust itself, and
//    Bifrost never answers a trust prompt (a background start has none: it fails).
// 2. A read of the PR on GitHub, and the fetch of its head and its base branch. A PR that closed,
//    or whose head moved during the read, fails. A pending review of the user on GitHub doesn't
//    matter here, as the round never touches it.
// 3. The earlier session of the PR goes first, so it can never write into the folders of this
//    round. Then the worktree at the head, and the input folder: input.json, full.diff, since.diff
//    for a re-review (Baseline), mode.md and humanise-rules.md. The diffs have the place of each
//    line in front of it (DiffLines.numbered). input.json holds a new token of the round, which
//    result.json must give back: a result of another session (an earlier one, a session that a stop
//    left, or the session of another PR) never counts.
// 4. The session (PRSessions.start), then the wait for the end of its turn
//    (PRSessions.waitForTurnEnd). Then the worktree is reset and its changes counted.
// 5. The strict check of result.json (ReviewResult), made at the end of the turn: the round uses
//    that checked result and never reads the file again. The result goes in the saved review of
//    the PR (ReviewRun), with its summary, its note and each finding, and the mark of the PR shows
//    it on the row.
// A round whose session ran when Bifrost started goes on at step 4 (resume).
//
// An update of the findings (update) is steps 4 and 5 alone, in the session of the review: GitHub
// is read again, and a message asks for the whole result, with a token and files of its own. It
// goes into the run it's about. Its commit is the one of that review, whatever has been pushed
// since.
//
// A question of the agent doesn't end the round. It waits for your answer without a slot, for at
// most a day.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
final class ReviewRound {
    // How the steps of a round stop.
    enum Stop: Error {
        case failed(RoundFailure)
        // The clone needs the trust of the user. refused: claude refused the start.
        case waitForTrust(refused: Bool)
        // The task of the round was cancelled.
        case halted
    }

    // How a good round ended: with a review to check and send (drafted), or with a suggestion to
    // approve (reviewed).
    enum Ended {
        case drafted, reviewed
    }

    // The services of the rounds.
    struct Parts {
        let store: ReviewsStore
        let github: GitHubClient
        let repos: RepoStore
        let setup: RepoSetup
        let sessions: PRSessions
        let skills: URL
        let now: () -> Date
    }

    private static let logger = Logger(bifrost: "reviews")

    let pr: PRKey

    private let parts: Parts
    private let model: ModelChoice
    private let viewer: () -> String?
    // True when the user stopped the round with Stop session.
    private let stopRequested: () -> Bool
    // Take the one start of the repository that a click or the end of a trust step gave, when
    // there is one.
    private let takeTryOnce: () -> Bool
    // A session started in the clone: Claude Code trusts it.
    private let startedSession: () -> Void
    private let changed: () -> Void
    // The round waits for your answer, or goes on, and whether you have to hear of it.
    private let waits: (Bool) -> Void
    private let asked: () -> Void

    init(
        pr: PRKey, parts: Parts, model: ModelChoice, viewer: @escaping () -> String?,
        stopRequested: @escaping () -> Bool, takeTryOnce: @escaping () -> Bool,
        startedSession: @escaping () -> Void, changed: @escaping () -> Void,
        waits: @escaping (Bool) -> Void, asked: @escaping () -> Void
    ) {
        self.pr = pr
        self.parts = parts
        self.model = model
        self.viewer = viewer
        self.stopRequested = stopRequested
        self.takeTryOnce = takeTryOnce
        self.startedSession = startedSession
        self.changed = changed
        self.waits = waits
        self.asked = asked
    }

    private var store: ReviewsStore { parts.store }
    private var repos: RepoStore { parts.repos }
    private var sessions: PRSessions { parts.sessions }

    // MARK: - The steps

    // Steps 1 to 5 of a new round, whose state is preparing.
    func start() async throws(Stop) -> Ended {
        guard let viewer = viewer() else { throw .failed(.readFailed(.notLoggedIn)) }
        // With nowhere to keep its result, a round would be for nothing.
        if let shut = store.files.shut(pr) { throw .failed(.shut(shut)) }
        do throws(RepoError) {
            try await repos.clones.ensureClone(pr.repo)
        } catch {
            throw .failed(.prepareFailed(StepReason(error.message)))
        }
        try checkHalt()
        // The trust follows the real state: it is read again before each round. The one start of
        // a click lets claude judge a clone that the read calls untrusted.
        guard await parts.setup.trustsForStart(pr.repo) || takeTryOnce() else {
            throw .waitForTrust(refused: false)
        }
        try checkHalt()
        let context = try await github { () async throws(GitHubError) in
            try await ReviewQueries.context(pr, viewer: viewer, on: parts.github)
        }
        guard context.state == .open else { throw .failed(.prClosed) }
        guard let base = BranchName(context.baseRef) else { throw .failed(.badBase) }
        let (pr, repos) = (pr, repos)
        let fetched = try await git { () async throws(RepoError) in
            try await repos.git.fetchPR(pr, base: base)
        }
        guard fetched.head == context.headSHA else { throw .failed(.prChanged) }
        try checkHalt()
        // Each round starts a new session. The earlier one stops with proof before its copy can
        // move, so it never writes into the folders of this round. Its chat goes once the copy is
        // safe, and the new session can take its name then. An earlier one that the user made
        // theirs stays (PRSessions.remove), so the round only starts while nobody works in it.
        if sessions.isYours(pr, .review) {
            guard await !sessions.inUseNow(pr, .review) else { throw .failed(.sessionBusy) }
        } else {
            guard await sessions.end(pr, .review) else {
                throw .failed(
                    .prepareFailed(StepReason("The last review's session is still running.")))
            }
        }
        try checkHalt()
        let worktree = try await git { () async throws(RepoError) in
            try await repos.copies.reviewWorktree(pr, head: fetched.head)
        }
        await sessions.remove(pr, .review)
        try checkHalt()
        let token = UUID().uuidString.lowercased()
        let input = try await writeInput(
            context: context, fetched: fetched, viewer: viewer, token: token)
        try checkHalt()
        let args = PRSessionArgs.review(
            name: sessions.name(pr, .review), model: model,
            inputFolder: input.files.result.deletingLastPathComponent(), skills: parts.skills,
            prompt: PRSessionArgs.reviewPrompt(input.files.input))
        let row: SessionRow
        do throws(RoundFailure) {
            row = try await sessions.start(pr, .review, args: args, in: worktree)
        } catch .notTrusted {
            throw .waitForTrust(refused: true)
        } catch {
            throw .failed(error)
        }
        startedSession()
        let reviewed = ReviewedBase(branch: context.baseRef, mergeBases: fetched.mergeBases)
        let startedAt = sessions.time
        let time = parts.now()
        await store.update { state in
            guard var round = state.prs[pr]?.round else { return }
            round.phase = .running
            round.headSHA = fetched.head
            round.baseSHA = fetched.mergeBase
            round.shortID = row.shortId
            round.sessionID = SessionID(row.sessionId)
            round.token = token
            round.base = reviewed
            // The time limit counts from the start of the session.
            round.startedAt = time
            state.prs[pr]?.round = round
        }
        changed()
        return try await finish(
            input: input, base: reviewed, session: row.sessionId, startedAt: startedAt,
            corrects: true)
    }

    // A round whose session ran when Bifrost started: wait for its end, then finish it with the
    // diff of the clone. The diff never comes from the input folder, which the session can change.
    func resume(_ round: ActiveRound) async throws(Stop) -> Ended {
        // The user stopped it before the quit.
        guard !round.stoppedByUser else { throw .failed(.stopped) }
        guard let id = round.sessionID?.text else { throw .failed(.noResult) }
        let input = try await input(of: round, token: round.token)
        // The time that went on an open question isn't part of the round's.
        let now = parts.now()
        let elapsed = max((round.askedAt ?? now).timeIntervalSince(round.startedAt), 0)
        let askedAt = round.askedAt.map { asked in
            sessions.time - .seconds(max(now.timeIntervalSince(asked), 0))
        }
        if askedAt != nil { waits(true) }
        return try await finish(
            input: input, base: round.base, session: id,
            startedAt: (askedAt ?? sessions.time) - .seconds(elapsed), corrects: false,
            askedAt: askedAt)
    }

    // The findings again from the same session, for the run that the round of the state names.
    func update(_ round: ActiveRound) async throws(Stop) -> Ended {
        guard let id = round.sessionID?.text else { throw .failed(.noResult) }
        let token = UUID().uuidString.lowercased()
        guard let viewer = viewer() else { throw .failed(.readFailed(.notLoggedIn)) }
        let context = try await github { () async throws(GitHubError) in
            try await ReviewQueries.context(pr, viewer: viewer, on: parts.github)
        }
        let input = try await input(of: round, token: token, context: context)
        do throws(RepoError) {
            try await repos.copies.writeInput(pr, input.jsonFiles)
        } catch {
            throw .failed(.inputFailed(StepReason(error.message)))
        }
        guard let row = sessions.anyRow(id: id) else { throw .failed(.sessionEnded) }
        let startedAt = sessions.time
        let time = parts.now()
        // It's on disk before the message goes, so after a restart Bifrost knows which result to
        // wait for.
        await store.update { state in
            state.prs[pr]?.round?.phase = .running
            state.prs[pr]?.round?.token = token
            state.prs[pr]?.round?.startedAt = time
        }
        changed()
        try checkHalt()
        do throws(InputRefusal) {
            try await sessions.tell(id, PRSessionArgs.update(input.files, token: token))
        } catch {
            try checkHalt()
            throw .failed(.startFailed(StepReason(error.message)))
        }
        return try await finish(
            input: input, base: round.base, session: id, startedAt: startedAt, corrects: true,
            begun: row)
    }

    // What the result of a round of the state is checked against. The diff comes from the clone and
    // never from the input folder, which the session can change. The round's baseSHA is the merge
    // base that it started with. context: GitHub was just read for it, so it has to be whole.
    private func input(
        of round: ActiveRound, token: String?, context: ReviewContext? = nil
    ) async throws(Stop) -> ReviewInput {
        guard let token, let head = round.headSHA, let mergeBase = round.baseSHA,
            let viewer = viewer()
        else { throw .failed(.noResult) }
        let (pr, repos) = (pr, repos)
        let text = try await git { () async throws(RepoError) in
            try await repos.git.diff(pr.repo, from: mergeBase, to: head)
        }
        guard let text else { throw .failed(.tooLarge) }
        let folder = repos.layout.inputFolder(pr.repo, number: pr.number)
        let saved = store.files[pr]
        var full: FullPR?
        do {
            full = try await github { () async throws(GitHubError) in
                try await RequestQueries.full(pr, client: parts.github)
            }
        } catch {
            // For a round that goes on it's only for the links in the result. Without it a point
            // is simply not one that's been made before.
            if context != nil || Task.isCancelled { throw error }
        }
        var about = context ?? ReviewContext(pr: pr, headSHA: head)
        about.headSHA = head
        let isUpdate = round.updates != nil
        var input = ReviewInput(
            context: about, round: token, viewer: viewer, baseSHA: mergeBase, mergeBase: mergeBase,
            baseline: Baseline(kind: isUpdate ? .update : .first), lastRound: saved.lastRound,
            discussion: full.map { Discussion($0, viewer: viewer, read: saved.discussionReadAt) }
                ?? Discussion(),
            unsent: full?.unsent(saved.draft) ?? [:], earlierFindings: saved.earlierFindings,
            rules: store.state.rules[pr.repo], checks: nil,
            files: ReviewInput.Files(
                folder: folder, reReview: false, update: isUpdate ? token : nil),
            diff: DiffLines.parse(text))
        input.hasNewerCommits = context.map { $0.headSHA != head } ?? false
        return input
    }

    // Steps 4 and 5: the end of the turn, the check of the result and its save. The worktree stays
    // as the session left it, as a file in it can be one that a person saved. The next review looks
    // at it (WorkingCopies.reviewWorktree). corrects: a bad result gets its one correction.
    private func finish(
        input: ReviewInput, base: ReviewedBase?, session: String, startedAt: Duration,
        corrects: Bool, askedAt: Duration? = nil, begun: SessionRow? = nil
    ) async throws(Stop) -> Ended {
        // The result that the last check of the turn end accepted. The round uses this result and
        // never reads the file again, so a session that writes the file after the end changes
        // nothing.
        let accepted: ReviewOutcome?
        var blocked = false
        let refusal: @Sendable (Data) -> ResultRefusal? = {
            ReviewResult.check($0, input: input).refusal
        }
        // An update leaves its session up, or you couldn't ask for the findings again.
        let isUpdate = store.state.prs[pr]?.round?.updates != nil
        let endTurn = { [sessions] () async in
            await isUpdate ? sessions.interrupt(id: session) : sessions.stop(id: session)
        }
        do throws(RoundFailure) {
            // The turn ends at once when the result passes the check of the round.
            let end = try await sessions.waitForTurnEnd(
                id: session, startedAt: startedAt, resultFile: input.files.result,
                limit: ReviewRounds.limit, begun: begun,
                check: { try? ReviewResult.check($0, input: input).get() },
                refusal: corrects ? refusal : nil, questions: questions(askedAt))
            switch end {
            case .ended(let outcome):
                accepted = outcome
            case .blocked(let outcome):
                // Nobody answered in time, or it asked with its result written. That one counts
                // when it's good.
                (accepted, blocked) = (outcome, true)
                await endTurn()
            }
        } catch .timeout {
            await endTurn()
            throw .failed(.timeout)
        } catch {
            // Stop session cancels the round, so here nobody stopped it.
            try checkHalt()
            throw .failed(.sessionEnded)
        }
        try checkHalt()
        guard let outcome = accepted else {
            let failure = await resultFailure(input: input)
            throw .failed(blocked ? .blocked : sessions.noResult(failure, of: session))
        }
        return try await post(outcome, input: input, base: base)
    }

    // An open question is in the state too, so a restart goes on waiting where it was.
    private func questions(_ askedAt: Duration?) -> QuestionWait {
        QuestionWait(
            askedAt: askedAt, limit: ReviewRounds.answerLimit,
            asked: { [self] isPrompt in
                let time = parts.now()
                await store.update { [pr] in $0.prs[pr]?.round?.askedAt = time }
                waits(true)
                changed()
                if !isPrompt { asked() }
            },
            answered: { [self] in
                let time = parts.now()
                await store.update { [pr] state in
                    guard var round = state.prs[pr]?.round, let asked = round.askedAt else {
                        return
                    }
                    round.startedAt += max(time.timeIntervalSince(asked), 0)
                    round.askedAt = nil
                    state.prs[pr]?.round = round
                }
                waits(false)
                changed()
            })
    }

    // Why the result file gave no good result (a read for the failure text only): a session that
    // ended with no accepted result.
    private func resultFailure(input: ReviewInput) async -> RoundFailure {
        let limit = ReviewResult.maxBytes
        let read = await repos.copies.readResult(at: input.files.result, limit: limit)
        return read.failure(limit: limit) {
            ReviewResult.check($0, input: input).refusal
        }
    }

    // Step 5: the result, which stays on this Mac (user decision, 2026-12-22). The round writes
    // nothing to GitHub, whatever its verdict: the run keeps the summary and the findings, and only
    // a click in the Review panel sends them. The run is on disk before the mark that shows it, so
    // a crash in between runs this step again and saves the same run once.
    private func post(
        _ outcome: ReviewOutcome, input: ReviewInput, base: ReviewedBase?
    ) async throws(Stop) -> Ended {
        let (pr, head, repos) = (pr, input.headSHA, repos)
        let time = parts.now()
        // A round that another change cleared, for example because the request went, saves nothing.
        guard let round = store.state.prs[pr]?.round else { throw .failed(.notSaved) }
        // Only for the text of the lines of each finding, so a diff that git can't give again
        // doesn't stop the result.
        let diff = try? await repos.git.diff(pr.repo, from: input.mergeBase, to: head)
        let run = ReviewRun(
            outcome, id: input.round, commit: head, at: time,
            diff: (diff ?? nil) ?? "", base: base, readAt: round.at)
        let id = round.updates ?? run.id
        let rules = Set(store.state.rules[pr.repo].map(\.id))
        let isSaved = await store.files.save(pr) {
            if round.updates == nil {
                $0.add(run, rules: rules)
            } else {
                $0.update(id, with: run, rules: rules)
            }
        }
        guard isSaved else { throw .failed(.notSaved) }
        guard let saved = store.files[pr].runs.last(where: { $0.id == id }) else {
            throw .failed(.notSaved)
        }
        let mark = RecommendationMark(
            value: saved.verdict, why: saved.reason, headSHA: saved.commit, reviewID: nil,
            at: saved.at, note: saved.note,
            findings: saved.findings.filter { $0.state != .dismissed && !$0.isWithdrawn }
                .map(\.finding),
            target: saved.base?.branch,
            approvesWithText: saved.verdict == .approve && !saved.summary.trimmed().isEmpty)
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.round = nil
            prState.lastError = nil
            prState.lastReviewedCommit = saved.commit
            prState.recommendation = mark
            state.prs[pr] = prState
        }
        changed()
        return saved.verdict == .approve ? .reviewed : .drafted
    }

    // MARK: - The parts of the steps

    private func github<Value>(_ read: () async throws(GitHubError) -> Value) async throws(Stop)
        -> Value
    {
        let value: Value
        do throws(GitHubError) {
            value = try await read()
        } catch {
            try checkHalt()
            throw .failed(.readFailed(error))
        }
        try checkHalt()
        return value
    }

    // A git step of the repo store. A failure keeps its reason for the row and the Event log.
    private func git<Value>(_ step: () async throws(RepoError) -> Value) async throws(Stop)
        -> Value
    {
        let value: Value
        do throws(RepoError) {
            value = try await step()
        } catch {
            try checkHalt()
            throw .failed(.prepareFailed(StepReason(error.message)))
        }
        try checkHalt()
        return value
    }

    // What changed since the version, as the review window would show it. It's empty when nothing
    // did, and nil when that can't be told, so the agent then gets the full diff.
    private func sinceDiff(
        _ seen: ReviewedVersion, _ context: ReviewContext, _ fetched: FetchedPR
    ) async -> String? {
        let reader = CloneReader(git: repos.git, repo: pr.repo)
        let now = PRNow(
            key: pr, head: fetched.head, target: context.baseRef, tip: fetched.base)
        do {
            let comparison = try await reader.compare(now, since: seen)
            guard comparison.scope == .sinceReview,
                let text = try await reader.text(of: comparison),
                text.utf8.count <= ReviewInput.maxDiffBytes
            else { return nil }
            // With nothing pushed, the target can still have changed what's in the diff.
            let isTold = text.isEmpty && seen.commit == fetched.head
            return isTold && !comparison.target.hasSameDiff ? nil : text
        } catch {
            Self.logger.error("\(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    // Step 3: the input folder. The diffs come from git in the clone, the rules from the skills.
    private func writeInput(
        context: ReviewContext, fetched: FetchedPR, viewer: String, token: String
    ) async throws(Stop) -> ReviewInput {
        let (pr, repos) = (pr, repos)
        let full = try await github { () async throws(GitHubError) in
            try await RequestQueries.full(pr, client: parts.github)
        }
        // Read once, as a poll can bring a newer review while git works.
        let saved = parts.store.files[pr]
        let (last, lastRound) = (
            saved.reviewed.with(context.lastSubmittedReview), saved.lastRound
        )
        var since: String?
        var baseline = Baseline.whole(last, huginns: lastRound, head: fetched.head)
        if parts.store.state.prs[pr]?.round?.isFull == true {
            baseline = Baseline(kind: .full, note: .asked)
        } else if let start = Baseline.start(
            last, at: saved.lastReviewTime(with: context.lastSubmittedReview),
            huginns: lastRound, head: fetched.head),
            let text = await sinceDiff(start, context, fetched)
        {
            baseline = Baseline(kind: .reReview, since: start.commit)
            if text.isEmpty, start.commit == fetched.head {
                baseline.note = .unchanged
            } else {
                since = text
            }
        }
        try checkHalt()
        let diff = try await git { () async throws(RepoError) in
            try await repos.git.diff(pr.repo, from: fetched.mergeBase, to: fetched.head)
        }
        guard let diff, diff.utf8.count <= ReviewInput.maxDiffBytes else {
            throw .failed(.tooLarge)
        }
        let folder = try await git { () async throws(RepoError) in
            try await repos.copies.roundFolder(pr)
        }
        let reader = OpenPRReader(
            github: parts.github, repos: repos, files: parts.store.files)
        let now = try? await reader.head(pr)
        // The repository can have another name since you made its rules.
        if let id = now?.repository { store.change { $0.rules.seen(pr.repo, as: id) } }
        let checks = await reader.optionalFailures(pr, in: now?.read, on: fetched.head)
        try checkHalt()
        let input = ReviewInput(
            context: context, round: token, viewer: viewer, baseSHA: fetched.base,
            mergeBase: fetched.mergeBase, baseline: baseline, lastRound: lastRound,
            discussion: Discussion(full, viewer: viewer, read: saved.discussionReadAt),
            unsent: full.unsent(saved.draft), earlierFindings: saved.earlierFindings,
            rules: store.state.rules[pr.repo], checks: checks,
            files: ReviewInput.Files(folder: folder, reReview: since != nil),
            diff: DiffLines.parse(diff))
        let skills = parts.skills
        let rules = await BlockingExecutor.run { () -> (mode: Data, rules: Data)? in
            guard
                let mode = FileManager.default.contents(
                    atPath: skills.appending(path: "skills/bifrost-review/bifrost-mode.md")
                        .path(percentEncoded: false)),
                let rules = FileManager.default.contents(
                    atPath: skills.appending(path: "skills/bifrost-review/writing.md")
                        .path(percentEncoded: false))
            else { return nil }
            return (mode, rules)
        }
        guard let rules else { throw .failed(.skillsMissing) }
        var files: [(name: String, data: Data)] = [
            ("full.diff", Data(DiffLines.numbered(diff).utf8)), ("mode.md", rules.mode),
            ("humanise-rules.md", rules.rules),
        ]
        files += input.jsonFiles
        if let since { files.append(("since.diff", Data(DiffLines.numbered(since).utf8))) }
        do throws(RepoError) {
            try await repos.copies.writeInput(pr, files)
        } catch {
            throw .failed(.inputFailed(StepReason(error.message)))
        }
        return input
    }

    private func checkHalt() throws(Stop) {
        if Task.isCancelled { throw .halted }
    }
}
