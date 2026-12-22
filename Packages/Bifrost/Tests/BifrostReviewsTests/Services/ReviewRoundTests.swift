// The review rounds (docs/behaviour/reviews.md, "Review rounds"), end to end: the real git on a
// local bare source with a PR head at refs/pull/7/head, a Reviews store and a trusted clone in a
// temporary folder, the in-process FakeGitHub, and the real registry on scripted session lists
// with a fake claude (FakeActionDeps). The test plays the session: it shows its rows and writes
// its result file. No test reaches GitHub, runs claude or reads the real ~/.claude.json.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

@MainActor
private final class RoundFixture {
    static let id = "11111111-2222-3333-4444-555555555555"
    static let name = "bifrost-test-Repo-A-7-review"
    static let shortID = ShortID("abcdef12")
    static let comment = DraftComment(
        path: "src/a.swift", line: 11, side: .right, body: "Use `<` here.")

    let repos: RepoFixture
    let deps = FakeActionDeps()
    let store: ReviewsStore
    let github: FakeGitHub
    let setup: RepoSetup
    private(set) var rounds: ReviewRounds
    let skills: URL
    let config: ReviewsConfig
    // The last good poll of the rounds: PR 7 and PR 8 of the repository.
    let answer: PollAnswer
    let notices = Recorder<ReviewsNotice>()
    let polls = Recorder<Bool>()
    // The lines of the Event log.
    let events = Recorder<String>()
    let pr: PRKey
    let head: CommitID

    // pending: the pending reviews of the PR on GitHub. pendingNow: the answer of the fresh read
    // of the pending review of the user. saved: the state that the store holds before the start
    // of the rounds, as an earlier run left it.
    // trusted: the .claude.json of the home trusts the clone.
    init(
        pending: JSONValue = [], pendingNow: JSONValue? = nil, config: ReviewsConfig = .init(),
        trusted: Bool = true, runner: any CommandRunner = ProcessRunner(),
        saved: (inout ReviewsState, CommitID) -> Void = { _, _ in }
    ) async throws {
        self.config = config
        answer = Rows.answer(toReview: [
            try Rows.pull("Owner-A/Repo-A#7"), try Rows.pull("Owner-A/Repo-A#8"),
        ])
        repos = try RepoFixture(runner: runner)
        let repo = try #require(RepoName("Owner-A/Repo-A"))
        pr = try #require(PRKey(repo: repo, number: 7))
        head = try await repos.shared("review") { repos in
            let lines = (1...20).map { "line \($0)" }
            try await repos.source(
                repo, files: ["src/a.swift": lines.joined(separator: "\n") + "\n"])
            // The head of the PR: a second commit, at refs/pull/7/head of the source.
            let work = repos.root + "/work/" + repo.key
            var changed = lines
            changed[10] = "line eleven"
            changed.insert("line 11b", at: 11)
            try (changed.joined(separator: "\n") + "\n").write(
                toFile: work + "/src/a.swift", atomically: false, encoding: .utf8)
            try await repos.setup(["commit", "-q", "-am", "two"], in: work)
            try await repos.setup(
                [
                    "push", "-q", repos.root + "/sources/" + repo.key + ".git",
                    "HEAD:refs/pull/7/head",
                ],
                in: work)
            let parsed = await ProcessRunner().run(
                Command(
                    testGit, ["-C", work, "rev-parse", "HEAD"], environment: repos.env,
                    timeout: .seconds(30)))
            return try #require(CommitID(parsed.stdout.trimmed()))
        }
        store = try await ReviewsStore.open(layout: repos.layout, log: Recorder<StoreEvent>())
        // Claude Code trusts the clone (the .claude.json of the temporary home).
        let clone = String(repos.clone(repo).dropLast())
        try "{\"projects\": {\"\(clone)\": {\"hasTrustDialogAccepted\": \(trusted)}}}".write(
            toFile: repos.root + "/.claude.json", atomically: false, encoding: .utf8)
        let skillsPath = repos.root + "/skills"
        skills = URL(filePath: skillsPath, directoryHint: .isDirectory)
        for (path, text) in [
            "skills/bifrost-review/bifrost-mode.md": "The mode.\n",
            "skills/bifrost-humanise/rules.md": "The rules.\n",
        ] {
            let file = skillsPath + "/" + path
            try FileManager.default.createDirectory(
                atPath: (file as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try text.write(toFile: file, atomically: false, encoding: .utf8)
        }
        var answers: [String: Result<Data, GitHubError>] = [
            ReviewQueries.contextName: .success(Self.context(head: head, pending: pending)),
            FakeGitHub.pendingReviewKey: .success(
                ReviewData.json(["state": "PENDING", "node_id": "PRR_new", "id": 1])),
        ]
        if let pendingNow {
            answers[ReviewQueries.reviewName] = .success(
                ReviewData.json(["data": ["node": pendingNow]]))
        }
        github = FakeGitHub(answers: answers)
        let notices = notices
        setup = RepoSetup(
            repos: repos.store, store: store, ptys: nil,
            home: URL(filePath: repos.root, directoryHint: .isDirectory),
            notify: { notices.record($0) }, now: { Rows.now })
        rounds = Self.rounds(
            store: store, deps: deps, github: github, repos: repos, setup: setup, skills: skills,
            config: config, answer: answer, notices: notices, polls: polls, events: events)
        deps.calls.answerClaude { args in
            args.first == "--bg"
                ? ExecResult(.exited(0), stdout: "backgrounded \u{B7} abcdef12 \u{B7} name\n")
                : ExecResult(.exited(0))
        }
        let head = head
        await store.update { saved(&$0, head) }
        await deps.start()
        rounds.start()
    }

    // The rounds on the parts of the fixture.
    private static func rounds(
        store: ReviewsStore, deps: FakeActionDeps, github: FakeGitHub, repos: RepoFixture,
        setup: RepoSetup, skills: URL, config: ReviewsConfig, answer: PollAnswer,
        notices: Recorder<ReviewsNotice>, polls: Recorder<Bool>, events: Recorder<String>
    ) -> ReviewRounds {
        let sessions = PRSessions(
            store: store, registry: deps.registry, actions: deps.makeActions(),
            claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now }, testPrefix: true)
        let rounds = ReviewRounds(
            store: store, github: GitHubClient(access: github), repos: repos.store, setup: setup,
            sessions: sessions, skills: skills,
            userHome: URL(filePath: repos.root, directoryHint: .isDirectory), config: config,
            now: { Rows.now })
        rounds.answer = { answer }
        rounds.notify = { notices.record($0) }
        rounds.ended = { polls.record(true) }
        rounds.eventLine = { events.record($0) }
        return rounds
    }

    // A quit and a new start of Bifrost on the same state: the rounds stop, and new rounds take
    // the state over.
    func restart() async throws {
        rounds.stop()
        await rounds.waitForEnd()
        rounds = Self.rounds(
            store: store, deps: deps, github: github, repos: repos, setup: setup, skills: skills,
            config: config, answer: answer, notices: notices, polls: polls, events: events)
        rounds.start()
    }

    func end() async {
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
        repos.folder.remove()
    }

    // The answer of the context read: the PR at the head, with its pending reviews.
    static func context(head: CommitID, pending: JSONValue) -> Data {
        ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "title": "Fix the parser", "body": "The body.",
                        "url": "https://github.com/Owner-A/Repo-A/pull/7", "state": "OPEN",
                        "author": ["login": "user-a"], "baseRefName": "main",
                        "headRefName": "feat", "headRefOid": .string(head.hex),
                        "pending": ["nodes": pending],
                        "reviews": [
                            "nodes": [], "pageInfo": ["hasNextPage": false, "endCursor": .null],
                        ],
                    ]
                ]
            ]
        ])
    }

    var input: String { repos.layout.inputFolder(pr.repo, number: 7).plainPath }
    var worktree: String { GitPlace.worktree(pr, repos.layout) }
    // The names beside the copy, and in the folder that stands in for the Trash.
    var copies: [String] { names((worktree as NSString).deletingLastPathComponent) }
    var trashed: [String] { names(repos.trash) }

    private func names(_ folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }

    // The token of the round comes from its input.json, as the session reads it.
    private var token: String? {
        let file = try? Data(contentsOf: URL(filePath: input + "/input.json"))
        return file.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?
            .object?["round"]?.string
    }

    // A good version 1 result file of the review of the head.
    func result(_ change: (inout [String: JSONValue]) -> Void = { _ in }) -> Data {
        let (head, token) = (head, token)
        return ReviewData.result {
            $0["headSha"] = .string(head.hex)
            if let token { $0["round"] = .string(token) }
            change(&$0)
        }
    }

    // A good version 2 result file of the review of the head.
    func resultV2(_ change: (inout [String: JSONValue]) -> Void = { _ in }) -> Data {
        let (head, token) = (head, token)
        return ReviewData.resultV2 {
            $0["headSha"] = .string(head.hex)
            if let token { $0["round"] = .string(token) }
            change(&$0)
        }
    }

    // The click on Review, and the task of its round.
    func review() async throws -> Task<Void, Never> {
        await rounds.review(pr)
        return try #require(rounds.queue.task(of: pr))
    }

    // The session starts: claude --bg ran, and its row works. The call ends when the wait for
    // the turn end has seen the working row, so a later idle row is an end after work. The wait
    // then holds the timer of the time limit, the earliest sleeper of the clock (the registry
    // sleeps for days).
    func sessionWorks() async {
        await waitUntil {
            self.deps.calls.claudeRuns.contains { $0.first == "--bg" }
        }
        await show(.busy)
        await waitUntil {
            self.store.state.prs[self.pr]?.round?.phase == .running
        }
        await waitUntil {
            guard let next = self.deps.clock.nextDeadline?.offset else { return false }
            return next <= self.deps.clock.now.offset + ReviewRounds.limit
        }
    }

    func show(_ status: AgentStatus) async {
        let entry = AgentEntry(
            sessionId: Self.id, cwd: worktree, isBackground: true, startedAt: 1, name: Self.name,
            status: status, pid: 4242, id: Self.shortID)
        await deps.show([entry]) { rows in
            rows.contains { $0.sessionId == Self.id && ($0.state == .working) == (status == .busy) }
        }
    }

    // The turn ends: the result file lands and the row is idle, which ends the turn at once when
    // the result passes the check. With no result (or a bad one), the clock moves to the end of
    // the settle time after work, and a later session list still shows the row idle. Until that
    // list, the wait holds only the timer of its time limit.
    func endTurn(result: Data?, passes: Bool = true) async throws {
        if let result {
            try result.write(to: URL(filePath: input + "/result.json"))
        }
        let limit = deps.clock.nextDeadline?.offset
        await show(.idle)
        guard result == nil || !passes else { return }
        let due = deps.clock.now.offset + RoundEnd.settle
        await waitUntil { self.deps.clock.nextDeadline?.offset == due }
        deps.clock.advance(by: RoundEnd.settle)
        await waitUntil { self.deps.clock.nextDeadline?.offset == limit }
        await deps.poll()
    }

    var writes: [GitHubWrite] {
        github.calls.compactMap { if case .write(let write) = $0 { write } else { nil } }
    }
}

// The tests run real git, a second or two of process starts each, so they sit in lanes: a
// lane runs its tests one at a time and the lanes run side by side. That keeps the suite
// quick without starting the git of every test at once, which overloads a small machine.
@MainActor
@Suite("the review rounds", .timeLimit(.minutes(3)), .tags(.realProcess))
struct ReviewRoundTests {
    @MainActor @Suite("a review round", .serialized)
    struct Rounds {}
    @MainActor @Suite("the removals, the restarts and the results", .serialized)
    struct Results {}
}

extension ReviewRoundTests.Rounds {
    // A round writes the input folder (input.json, the full diff, the mode file and the rules),
    // starts the read-only session in the worktree, and creates the pending review on the
    // reviewed commit with the summary and the comments. The draft texts are kept.
    @Test func aRoundWritesTheInputAndCreatesThePendingReview() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: f.input)) ?? []
        #expect(Set(names) == ["input.json", "full.diff", "mode.md", "humanise-rules.md"])
        let input = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: URL(filePath: f.input + "/input.json")))
        #expect(input.object?["pr"]?.object?["key"] == "Owner-A/Repo-A#7")
        #expect(input.object?["pr"]?.object?["headSha"] == .string(f.head.hex))
        #expect(input.object?["review"]?.object?["kind"] == "first")
        let token = try #require(input.object?["round"]?.string)
        #expect(f.store.state.prs[f.pr]?.round?.token == token)
        #expect(input.object?["changedFiles"] == ["src/a.swift"])
        let mode = try String(contentsOfFile: f.input + "/mode.md", encoding: .utf8)
        #expect(mode == "The mode.\n")
        let start = try #require(f.deps.calls.claudeRuns.first { $0.first == "--bg" })
        #expect(start.contains("--restricted") && !start.contains("Bash"))
        #expect(start.suffix(2).first == RoundFixture.name)
        #expect(start.last == "/bifrost-review bifrost-input=\(f.input)/input.json")
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(
            f.writes == [
                .createPendingReview(
                    f.pr, commit: f.head, body: "One bug blocks this.",
                    comments: [RoundFixture.comment])
            ])
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        #expect(state.recommendation?.reviewID == (try ReviewData.node("PRR_new")))
        #expect(state.recommendation?.value == .requestChanges)
        #expect(state.lastReviewedCommit == f.head)
        #expect(state.reviewSession?.name == RoundFixture.name)
        #expect(f.store.state.drafts.map(\.path) == ["src/a.swift", ""])
        #expect(f.polls.values.count == 1)
        await f.end()
    }

    // The user submitted the pending review on GitHub after the read: the fresh read just before
    // the write sees it, and Bifrost writes nothing to it.
    @Test func aReviewSubmittedMeanwhileIsNotEdited() async throws {
        let f = try await RoundFixture(pendingNow: ["state": "COMMENTED", "viewerDidAuthor": true])
        // The pending review of the user is on the head commit.
        f.github.answers[ReviewQueries.contextName] = .success(
            RoundFixture.context(
                head: f.head,
                pending: [
                    [
                        "id": "PRR_mine", "body": "My notes.", "viewerDidAuthor": true,
                        "commit": ["oid": .string(f.head.hex)],
                    ]
                ]))
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.writes.isEmpty)
        #expect(f.github.calls.contains(.read(ReviewQueries.reviewName)))
        #expect(f.store.state.prs[f.pr]?.lastError == RoundFailure.notPending.message)
        #expect(f.notices.values.isEmpty)
        await f.end()
    }

    // The round follows the row and the result file, with no poll: a good result written while
    // the session works does not end the round, and the only timer is the time limit. The idle
    // row then ends the turn at once, with no settle time.
    @Test func theRoundWaitsForTheTurnEndWithNoPoll() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try f.result().write(to: URL(filePath: f.input + "/result.json"))
        let limit = f.deps.clock.now.offset + ReviewRounds.limit
        await waitUntil { f.deps.clock.nextDeadline?.offset == limit }
        let reads = f.github.calls.count
        f.deps.clock.advance(by: .seconds(60))
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        #expect(f.github.calls.count == reads)
        let time = f.deps.clock.now
        await f.show(.idle)
        await ended(round)
        #expect(f.deps.clock.now == time)
        #expect(f.writes.count == 1)
        await f.end()
    }

    // A result of another session (here one with no token of this round, as an earlier session
    // or a session that a stop left would write) is no end and never counts.
    @Test func aResultWithoutTheTokenOfTheRoundIsRefused() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result { $0["round"] = nil }, passes: false)
        await ended(round)
        #expect(
            f.store.state.prs[f.pr]?.lastError
                == RoundFailure.badResult(ResultRefusal("the round field is missing")).message)
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // A drop that comes before the task of a round ran (the first poll after a click, with the
    // request gone) stops it: its entry goes, and no round stays in the state.
    @Test func aDropBeforeTheRoundRanStopsIt() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        f.rounds.afterPoll(Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#8")]))
        await ended(round)
        await waitUntil { f.store.state.queue.isEmpty }
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(f.store.state.prs[f.pr]?.actedAt == nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "--bg" })
        await f.end()
    }

    // A result file that does not pass the check is no end: the round ends at the end of the
    // settle time after work, and fails with the reason of the check.
    @Test func aBadResultIsNoEnd() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result { $0["why"] = "" }, passes: false)
        await ended(round)
        #expect(
            f.store.state.prs[f.pr]?.lastError
                == RoundFailure.badResult(ResultRefusal("the why field is empty")).message)
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // Stop session during the turn: the round ends with nothing posted, and the session stops
    // and stays.
    @Test func aStoppedSessionFailsTheRoundAndPostsNothing() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        let stop = Task { await f.rounds.stopSession(f.pr) }
        await ended(round)
        await waitUntil { f.deps.calls.claudeRuns.contains { $0 == ["stop", "abcdef12"] } }
        // The stop waits for the row to park; its time limit ends the wait.
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(stop)
        #expect(f.writes.isEmpty)
        #expect(f.store.state.prs[f.pr]?.lastError == RoundFailure.stopped.message)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.notices.values.isEmpty)
        await f.end()
    }

    // A session that ends with no result fails the round: the row shows "Review failed" with
    // the reason and offers Try again, and no notification goes out.
    @Test func aFailedRoundShowsTryAgainAndSendsNoNotification() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: nil)
        await ended(round)
        let reason = RoundFailure.noResult.message
        #expect(f.store.state.prs[f.pr]?.lastError == reason)
        #expect(f.writes.isEmpty)
        #expect(f.notices.values.isEmpty)
        let rows = Rows.toReview(
            Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#7")]), f.store.state)
        #expect(rows.first?.toReviewState == .failed(reason))
        #expect(rows.first?.status.text == "Review failed")
        #expect(rows.first?.status.tip == reason)
        #expect(rows.first?.reviewable == true)
        await f.end()
    }

    // A pending review on an older commit, Claude's or the user's own, can't take the result of a
    // new round. So Review starts no session, posts nothing, keeps Claude's mark, and the row says
    // why. Claude's draft can still be opened from that row.
    @Test(arguments: [true, false])
    func aDraftOnAnOlderCommitStartsNoSession(byClaude: Bool) async throws {
        let older = try ReviewData.commit()
        let draft = try ReviewData.node("PRR_old")
        let f = try await RoundFixture(
            pending: [
                [
                    "id": "PRR_old", "body": "Mine.", "viewerDidAuthor": true,
                    "commit": ["oid": .string(older.hex)],
                ]
            ])
        #expect(older != f.head)
        if byClaude {
            let pr = f.pr
            await f.store.update { state in
                state.prs[pr, default: PRState()].recommendation = RecommendationMark(
                    value: .requestChanges, why: "", headSHA: older, reviewID: draft,
                    at: Rows.at(-60))
            }
        }
        await f.rounds.review(f.pr)
        func started() -> Bool { f.deps.calls.claudeRuns.contains { $0.first == "--bg" } }
        await waitUntil { started() || f.store.state.prs[f.pr]?.lastError != nil }
        #expect(!started())
        let reason = RoundFailure.otherCommit.message
        #expect(f.writes.isEmpty && f.notices.values.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == reason)
        #expect((state.recommendation?.reviewID == draft) == byClaude)
        var request = try Rows.pull(f.pr.text, pending: "PRR_old")
        request.headSHA = f.head.hex
        let row = try #require(
            Rows.toReview(Rows.answer(toReview: [request]), f.store.state).first)
        #expect(row.toReviewState == .failed(reason) && row.status.tip == reason)
        #expect(row.draft == (byClaude ? .requestChanges : nil))
        await f.end()
    }

    // A review round still starts a new session at each round, with the fixed names of its
    // input folder: Try again deletes the session of the last round first, then starts another.
    @Test func aReviewRoundStillStartsAFreshSession() async throws {
        let f = try await RoundFixture()
        let first = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: nil)
        await ended(first)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        let second = try await f.review()
        await waitUntil { f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count == 2 }
        let runs = f.deps.calls.claudeRuns
        let removed = try #require(runs.firstIndex(of: ["rm", "abcdef12"]))
        let started = try #require(runs.lastIndex { $0.first == "--bg" })
        #expect(removed < started)
        let input = URL(filePath: f.input + "/input.json", directoryHint: .notDirectory)
        #expect(runs[started].last == PRSessionArgs.reviewPrompt(input))
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(second)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A comment that GitHub confirmed in Bifrost stays as You commented, and a poll never shows a
    // comment. A new review round of the PR ends it: the row shows the round, then the draft of
    // the round, not You commented.
    @Test func aNewRoundEndsAKeptReviewResult() async throws {
        let f = try await RoundFixture()
        let writes = ReviewWrites(clock: ManualClock())
        f.rounds.reviewStarted = { writes.forget($0) }
        let head = f.head.hex
        try await writes.send(f.pr, .comment, busy: .busy) {
            () async throws(DraftRefusal) -> SubmittedReview in SubmittedReview(head: head)
        }
        var request = try Rows.pull(f.pr.text)
        request.headSHA = head
        func row(_ request: PullRequest) -> ReviewRow? {
            let answer = Rows.answer(toReview: [request])
            return ReviewRows.toReview(
                answer, f.store.state, ReviewsConfig(), reviewedHere: writes.reviewedHere(answer),
                now: Rows.now
            ).first
        }
        #expect(row(request)?.toReviewState == .youCommented)
        let round = try await f.review()
        await f.sessionWorks()
        #expect(row(request)?.toReviewState == .reviewing)
        try await f.endTurn(result: f.result())
        await ended(round)
        var drafted = request
        drafted.viewerPendingReviewID = try ReviewData.node("PRR_new")
        let shown = try #require(row(drafted))
        #expect(shown.toReviewState == .draftReady && shown.draft == .requestChanges)
        #expect(row(request)?.toReviewState != .youCommented)
        await f.end()
    }

    // A round that left a draft notifies once; later changes of the state notify nothing more.
    @Test func draftReadyNotifiesOnce() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        f.rounds.afterPoll(Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#7")]))
        await f.rounds.cancel(f.pr)
        #expect(f.notices.values == [.draftReady(f.pr)])
        await f.end()
    }
}

extension ReviewRoundTests.Results {
    // Remove all clones: the review session of the PR goes (claude rm), and the review that waits
    // in the queue (here an entry of an earlier run that waits for the trust step of the user,
    // which claude refused) goes with its entry.
    @Test func removeAllClonesStopsTheSessionsAndDropsTheQueuedReviews() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.reviewSession != nil)
        f.setup.waitsForTrust(f.pr.repo, refusedByClaude: true)
        await f.store.update { $0.queue.append(QueueEntry(pr: f.pr, kind: .review, at: Rows.now)) }
        f.rounds.queue.add(QueuedJob(pr: f.pr, kind: .review, since: Rows.now))
        #expect(f.rounds.queue.waiting == [f.pr])
        #expect(f.store.state.queue.map(\.pr) == [f.pr])
        #expect(await f.rounds.removeAll(then: { nil }) == nil)
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.reviewSession == nil)
        #expect(f.rounds.queue.waiting.isEmpty && f.store.state.queue.isEmpty)
        await f.end()
    }

    // Remove all clones with one slot, one running round and one waiting round: the waiting round
    // never starts, also when the running one ends, and a click, a poll and a trust end during
    // the removal start nothing. The running round goes with its session.
    @Test func removeAllClonesStartsNoWaitingRound() async throws {
        var config = ReviewsConfig()
        config.maxSessions = 1
        let f = try await RoundFixture(config: config)
        let other = try ReviewData.pr("Owner-A/Repo-A#8")
        _ = try await f.review()
        await f.sessionWorks()
        await f.rounds.review(other)
        #expect(f.rounds.queue.waiting == [other])
        let failure = await f.rounds.removeAll {
            await f.rounds.review(other)
            f.rounds.afterPoll(f.answer)
            f.rounds.trusted(other.repo)
            #expect(f.rounds.queue.waiting.isEmpty && f.rounds.queue.running.isEmpty)
            #expect(f.store.state.queue.isEmpty)
            return "The folder is busy."
        }
        #expect(failure == "The folder is busy.")
        #expect(f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count == 1)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(f.store.state.prs[f.pr]?.reviewSession == nil)
        #expect(f.rounds.queue.running.isEmpty && f.rounds.queue.waiting.isEmpty)
        #expect(f.writes.isEmpty)
        // After the removal, a click starts a round again.
        await f.rounds.review(other)
        #expect(f.store.state.queue.map(\.pr) == [other])
        await f.end()
    }

    // A second Remove all clones during a removal waits for the first and gives its result. The
    // folders go once, and nothing runs again after the first call.
    @Test func aSecondRemoveAllWaitsForTheFirst() async throws {
        let f = try await RoundFixture()
        let started = Recorder<Void>()
        let second = Mutex<Task<String?, Never>?>(nil)
        let first = await f.rounds.removeAll {
            let task = Task {
                // The call reaches the wait for the first removal in the same turn.
                started.record(())
                return await f.rounds.removeAll { "The second removal ran." }
            }
            second.withLock { $0 = task }
            await waitUntil { !started.values.isEmpty }
            #expect(f.rounds.removing)
            return "The folder is busy."
        }
        #expect(first == "The folder is busy.")
        let secondTask = try #require(second.withLock { $0 })
        #expect(await ended(secondTask) == "The folder is busy.")
        #expect(!f.rounds.removing)
        await f.end()
    }

    // The round uses the result that ended the turn. A session that writes another text into
    // result.json after the end (here at the first read of GitHub) changes nothing.
    @Test func aResultWrittenAfterTheTurnEndChangesNothing() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        let (file, late) = (f.input + "/result.json", Recorder<Bool>())
        f.github.onRead = { _ in
            late.record((try? Data("{ not json".utf8).write(to: URL(filePath: file))) != nil)
        }
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(late.values.first == true)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        #expect(!f.writes.isEmpty)
        await f.end()
    }

    // A round whose state another change cleared never posts: the save of the posting phase
    // finds no round, and the round fails with notSaved.
    @Test func aClearedRoundNeverPosts() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        await f.store.update { $0.prs[f.pr]?.round = nil }
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.writes.isEmpty)
        #expect(f.store.state.prs[f.pr]?.lastError == RoundFailure.notSaved.message)
        await f.end()
    }

    // The trust read says no, but Claude Code trusts the clone. The round waits at Trust needed;
    // a click then gives one start that claude judges, the session starts, and from then on the
    // clone counts as trusted.
    @Test func aClickGivesOneStartToACloneThatTheReadCallsUntrusted() async throws {
        let f = try await RoundFixture(trusted: false)
        let first = try await f.review()
        await ended(first)
        #expect(f.setup.clones.needsTrust == [f.pr.repo])
        #expect(f.rounds.queue.waiting == [f.pr])
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "--bg" })
        await f.rounds.cancel(f.pr)
        let round = try await f.review()
        await f.sessionWorks()
        #expect(f.setup.clones.needsTrust.isEmpty)
        #expect(await f.setup.trustsForStart(f.pr.repo))
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.writes.count == 1)
        await f.end()
    }

    // claude refuses the one start for trust: the round goes back to the queue, and no start
    // follows until a trust step ends, which gives one more start.
    @Test func aRefusedStartWaitsForTheTrustStep() async throws {
        let f = try await RoundFixture(trusted: false)
        await ended(try f.review())
        await f.rounds.cancel(f.pr)
        f.deps.calls.answerClaude { args in
            args.first == "--bg"
                ? ExecResult(.exited(1), stderr: "Workspace not trusted. Run claude first.")
                : ExecResult(.exited(0))
        }
        let refused = try await f.review()
        await ended(refused)
        let starts = { f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count }
        #expect(starts() == 1)
        #expect(f.rounds.queue.waiting == [f.pr])
        #expect(f.setup.clones.needsTrust == [f.pr.repo])
        #expect(!(await f.setup.trustsForStart(f.pr.repo)))
        f.rounds.afterPoll(f.answer)
        #expect(starts() == 1)
        f.deps.calls.answerClaude { args in
            args.first == "--bg"
                ? ExecResult(.exited(0), stdout: "backgrounded \u{B7} abcdef12 \u{B7} name\n")
                : ExecResult(.exited(0))
        }
        f.rounds.trustStepEnded(f.pr.repo)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        #expect(starts() == 2)
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.writes.count == 1)
        await f.end()
    }

    // At the start, a round of an earlier run that was posting fails and posts nothing again, a
    // preparing round that the user stopped fails, and a preparing round goes back to the queue
    // and starts.
    @Test func theRoundsOfAnEarlierRunAreTakenOver() async throws {
        let other = try ReviewData.pr("Owner-A/Repo-A#8")
        let stopped = try ReviewData.pr("Owner-A/Repo-A#9")
        let stoppedRunning = try ReviewData.pr("Owner-A/Repo-A#10")
        let f = try await RoundFixture { state, head in
            let time = Rows.at(-5)
            for pr in [other, stopped] {
                state.prs[pr] = PRState()
            }
            state.prs[other]?.round = ActiveRound(
                phase: .posting, startedAt: time, at: time, headSHA: head, kind: .review)
            state.prs[stopped]?.round = ActiveRound(
                phase: .preparing, startedAt: time, at: time, stoppedByUser: true, kind: .review)
            state.prs[stoppedRunning] = PRState()
            state.prs[stoppedRunning]?.round = ActiveRound(
                phase: .running, startedAt: time, at: time, headSHA: head,
                stoppedByUser: true, kind: .review)
            let pr = try? ReviewData.pr()
            if let pr {
                state.prs[pr] = PRState()
                state.prs[pr]?.round = ActiveRound(
                    phase: .preparing, startedAt: time, at: time, kind: .review)
            }
        }
        #expect(f.store.state.prs[other]?.round == nil)
        #expect(f.store.state.prs[other]?.lastError == RoundFailure.closedWhilePosting.message)
        #expect(f.store.state.prs[stopped]?.lastError == RoundFailure.stopped.message)
        // A running round that the user stopped before the quit never waits again.
        #expect(f.store.state.prs[stoppedRunning]?.round == nil)
        #expect(f.store.state.prs[stoppedRunning]?.lastError == RoundFailure.stopped.message)
        await f.sessionWorks()
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // A round whose session ran when Bifrost quit waits for the end of that session after the
    // next start, and then posts its draft with the diff of the clone.
    @Test func aRunningRoundGoesOnAfterARestart() async throws {
        let f = try await RoundFixture()
        _ = try await f.review()
        await f.sessionWorks()
        try await f.restart()
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.writes.count == 1)
        #expect(f.store.state.prs[f.pr]?.recommendation?.reviewID != nil)
        #expect(f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count == 1)
        await f.end()
    }

    // A round that recommends Approve never writes to GitHub, also with findings. The mark keeps
    // the note and each finding with onDiff, for the Review panel.
    @Test func anApproveRoundPostsNothingAndKeepsTheFindings() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        let result = f.resultV2 {
            $0["recommendation"] = "approve"
            $0["summary"] = ""
            $0["findings"] = [
                ReviewData.item("minor", line: 11, body: "The log line says the wrong count."),
                ReviewData.item("nit", line: 99, body: "`n` says less than `retries`."),
            ]
        }
        try await f.endTurn(result: result)
        await ended(round)
        #expect(f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        #expect(state.lastReviewedCommit == f.head)
        let mark = try #require(state.recommendation)
        #expect(mark.value == .approve && mark.reviewID == nil && !mark.deleted)
        #expect(mark.note == ReviewData.note)
        #expect(
            mark.findings == [
                ReviewData.finding(
                    .minor, line: 11, body: "The log line says the wrong count.", onDiff: true),
                ReviewData.finding(.nit, line: 99, body: "`n` says less than `retries`."),
            ])
        #expect(f.store.state.drafts.isEmpty)
        #expect(f.notices.values == [.reviewed(f.pr)])
        await f.end()
    }

    // A Request changes round leaves a pending review with the summary, the bug on the diff as
    // a line comment and the minor finding off the diff as a paragraph of the summary. The nit
    // stays off GitHub. The mark keeps all three findings.
    @Test func aChangesRoundDraftsTheBugAndMinorFindings() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        let findings: JSONValue = [
            ReviewData.item("bug", line: 11, body: "Use `<` here."),
            ReviewData.item("minor", line: 99, body: "The log line says the wrong count."),
            ReviewData.item("nit", line: 11, body: "`n` says less than `retries`."),
        ]
        try await f.endTurn(result: f.resultV2 { $0["findings"] = findings })
        await ended(round)
        #expect(
            f.writes == [
                .createPendingReview(
                    f.pr, commit: f.head,
                    body: "One bug blocks this.\n\n`src/a.swift` line 99: "
                        + "The log line says the wrong count.",
                    comments: [RoundFixture.comment])
            ])
        let mark = try #require(f.store.state.prs[f.pr]?.recommendation)
        #expect(mark.value == .requestChanges)
        #expect(mark.reviewID == (try ReviewData.node("PRR_new")))
        #expect(mark.note == ReviewData.note)
        #expect(mark.findings.map(\.kind) == [.bug, .minor, .nit])
        #expect(mark.findings.map(\.onDiff) == [true, false, true])
        await f.end()
    }

    // Claude's note is for the user only: no write of a round holds it. A Request changes round
    // writes its review without the note, and a later Approve round writes nothing.
    @Test func theNoteNeverGoesToGitHub() async throws {
        let note = "PRIVATE-NOTE-4c1e"
        let f = try await RoundFixture()
        let first = try await f.review()
        await f.sessionWorks()
        let findings: JSONValue = [
            ReviewData.item("bug", line: 11, body: "Use `<` here."),
            ReviewData.item("minor", line: 99, body: "The log line says the wrong count."),
            ReviewData.item("nit", body: "The names of the two tests swap."),
        ]
        try await f.endTurn(
            result: f.resultV2 {
                $0["note"] = .string(note)
                $0["findings"] = findings
            })
        await ended(first)
        #expect(f.writes.count == 1)
        #expect(f.store.state.prs[f.pr]?.recommendation?.note == note)
        let second = try await f.review()
        await waitUntil { f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count == 2 }
        await f.sessionWorks()
        try await f.endTurn(
            result: f.resultV2 {
                $0["recommendation"] = "approve"
                $0["note"] = .string(note)
                $0["summary"] = ""
                $0["findings"] = findings
            })
        await ended(second)
        let mark = try #require(f.store.state.prs[f.pr]?.recommendation)
        #expect(mark.value == .approve && mark.note == note)
        #expect(f.writes.count == 1)
        for write in f.writes {
            #expect(!String(decoding: write.input, as: UTF8.self).contains(note))
        }
        await f.end()
    }

    // A round that ran when Bifrost quit can end with a version 1 result, because its input
    // folder holds the old mode file. Its Approve summary becomes one minor finding on the whole
    // PR, and the round writes nothing.
    @Test func aResumedRoundTakesAnOldApproveResult() async throws {
        let f = try await RoundFixture()
        _ = try await f.review()
        await f.sessionWorks()
        try await f.restart()
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        let result = f.result {
            $0["recommendation"] = "approve"
            $0["summary"] = "Two small points."
            $0["comments"] = []
        }
        try await f.endTurn(result: result)
        await ended(round)
        #expect(f.writes.isEmpty)
        let mark = try #require(f.store.state.prs[f.pr]?.recommendation)
        #expect(mark.value == .approve && mark.reviewID == nil && mark.note == "")
        #expect(
            mark.findings == [
                Finding(kind: .minor, place: nil, body: "Two small points.", onDiff: false)
            ])
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A file that is in the copy after a review can be one that you saved there, so nothing resets
    // it. The next review of the same commit moves that copy beside its place, whole, and gets a
    // new one.
    @Test func theNextReviewKeepsWhatIsInTheCopy() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try "stray\n".write(toFile: f.worktree + "/stray.txt", atomically: false, encoding: .utf8)
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(FileManager.default.fileExists(atPath: f.worktree + "/stray.txt"))
        let copy = try await f.repos.store.reviewWorktree(f.pr, head: f.head).plainPath
        #expect(copy == f.worktree)
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/stray.txt"))
        let kept = try #require(f.copies.first { $0.hasPrefix("7~kept-") })
        let stray = (f.worktree as NSString).deletingLastPathComponent + "/\(kept)/stray.txt"
        #expect(FileManager.default.fileExists(atPath: stray))
        #expect(f.repos.events.values.isEmpty && f.events.values.count == 1)
        await f.end()
    }

    // A copy with no work in it at the commit of the review is used as it is: the same folder, with
    // the files that git ignores. At another commit it goes to the Trash whole.
    @Test func aCleanCopyIsUsedAgainAtTheSameCommitOnly() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        let inode = f.repos.inode(f.worktree)
        _ = try await f.repos.store.reviewWorktree(f.pr, head: f.head)
        #expect(f.repos.inode(f.worktree) == inode && f.trashed.isEmpty)
        let base = await f.repos.gitOutput(["rev-parse", "HEAD~1"], in: f.worktree)
        _ = try await f.repos.store.reviewWorktree(f.pr, head: try #require(CommitID(base)))
        #expect(f.repos.inode(f.worktree) != inode && f.trashed.count == 1)
        await f.end()
    }

    // The review request went while the session was still writing. The session stops first, and
    // then the clean copy goes.
    @Test func aRequestThatGoesDuringARoundStopsTheSessionFirst() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        f.deps.stopEmptiesTheList()
        f.rounds.afterPoll(Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#8")]))
        await ended(round)
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(f.deps.calls.claudeRuns.contains(["stop", "abcdef12"]))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.reviewSession == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree) && f.trashed.count == 1)
        #expect(f.writes.isEmpty && f.events.values.count == 1)
        await f.end()
    }

    // The review request went. A clean copy goes to the Trash with its session deleted. One with a
    // file in it stays with the session, and so does one whose session you're using.
    @Test(arguments: ["clean", "file", "busy"])
    func aRequestThatWentKeepsWork(_ kind: String) async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        if kind == "file" {
            try "mine\n".write(
                toFile: f.worktree + "/mine.txt", atomically: false, encoding: .utf8)
        }
        if kind == "busy" { await f.show(.busy) }
        for _ in 0..<2 {
            f.rounds.afterPoll(Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#8")]))
            await waitUntil { f.rounds.drops[f.pr] == nil }
        }
        let goes = kind == "clean"
        #expect(FileManager.default.fileExists(atPath: f.worktree) == !goes)
        #expect((f.store.state.prs[f.pr]?.reviewSession == nil) == goes)
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]) == goes)
        #expect(f.trashed.count == (goes ? 1 : 0))
        #expect(f.events.values.count == (kind == "busy" ? 0 : 1))
        await f.end()
    }
}
