// The review rounds (docs/behaviour/reviews.md, "Review rounds"), end to end: the real git on a
// local bare source with a PR head at refs/pull/7/head, a Reviews store and a trusted clone in a
// temporary folder, the in-process FakeGitHub, and the real registry on scripted session lists
// with a fake claude (FakeActionDeps). The test plays the session: it shows its rows and writes
// its result file. No test reaches GitHub, runs claude or reads the real ~/.claude.json.
import BifrostFoundation
import BifrostReviewsTestSupport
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
    // What Bifrost types into the session, once a review is done. Before that there's no input, so
    // a bad result gets no correction.
    let prompts = RecordingPromptInput()
    let pr: PRKey
    let head: CommitID

    // pending: the pending reviews of the PR on GitHub. saved: the state that the store holds
    // before the start of the rounds, as an earlier run left it. trusted: the .claude.json of the
    // home trusts the clone.
    init(
        pending: JSONValue = [], config: ReviewsConfig = .init(),
        trusted: Bool = true, runner: any CommandRunner = ProcessRunner(),
        saved: (inout ReviewsState, CommitID) -> Void = { _, _ in }
    ) async throws {
        self.config = config
        prompts.available = false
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
        store = try await ReviewsStore.open(
            layout: repos.layout, log: Recorder<StoreEvent>(), steps: .unflushed)
        // Claude Code trusts the clone (the .claude.json of the temporary home).
        let clone = String(repos.clone(repo).dropLast())
        try "{\"projects\": {\"\(clone)\": {\"hasTrustDialogAccepted\": \(trusted)}}}".write(
            toFile: repos.root + "/.claude.json", atomically: false, encoding: .utf8)
        let skillsPath = repos.root + "/skills"
        skills = URL(filePath: skillsPath, directoryHint: .isDirectory)
        for (path, text) in [
            "skills/bifrost-review/bifrost-mode.md": "The mode.\n",
            "skills/bifrost-review/writing.md": "The rules.\n",
        ] {
            let file = skillsPath + "/" + path
            try FileManager.default.createDirectory(
                atPath: (file as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try text.write(toFile: file, atomically: false, encoding: .utf8)
        }
        github = FakeGitHub(answers: [
            ReviewQueries.contextName: .success(Self.context(head: head, pending: pending)),
            RequestQueries.contextName: .success(Self.everything(head: head)),
        ])
        let notices = notices
        setup = RepoSetup(
            repos: repos.store, store: store, ptys: nil,
            home: URL(filePath: repos.root, directoryHint: .isDirectory),
            notify: { notices.record($0) }, now: { Rows.now })
        rounds = Self.rounds(
            store: store, deps: deps, github: github, repos: repos, setup: setup, skills: skills,
            config: config, answer: answer, notices: notices, polls: polls, events: events,
            prompts: prompts)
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
        notices: Recorder<ReviewsNotice>, polls: Recorder<Bool>, events: Recorder<String>,
        prompts: RecordingPromptInput
    ) -> ReviewRounds {
        let sessions = PRSessions(
            store: store, registry: deps.registry, actions: deps.makeActions(),
            claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now }, testPrefix: true,
            input: { prompts.available ? prompts : nil })
        let rounds = ReviewRounds(
            store: store, github: GitHubClient(access: github), repos: repos.store, setup: setup,
            sessions: sessions, skills: skills,
            userHome: URL(filePath: repos.root, directoryHint: .isDirectory), config: config,
            now: { Rows.now })
        rounds.answer = { answer }
        rounds.notify = { notices.record($0) }
        rounds.ended = { polls.record(true) }
        rounds.eventLine = { events.record($0) }
        rounds.log = .joining(events)
        return rounds
    }

    // A quit and a new start of Bifrost on the same state: the rounds stop, and new rounds take
    // the state over.
    func restart() async throws {
        rounds.stop()
        await rounds.waitForEnd()
        rounds = Self.rounds(
            store: store, deps: deps, github: github, repos: repos, setup: setup, skills: skills,
            config: config, answer: answer, notices: notices, polls: polls, events: events,
            prompts: prompts)
        rounds.start()
    }

    func end() async {
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
        repos.folder.remove()
    }

    // The full read of the same PR, with what everybody said on it.
    static func everything(
        head: CommitID, threads: [JSONValue] = [], reviews: [JSONValue] = [],
        comments: [JSONValue] = []
    ) -> Data {
        func list(_ nodes: [JSONValue]) -> JSONValue {
            ["nodes": .array(nodes), "pageInfo": ["hasNextPage": false, "endCursor": .null]]
        }
        return ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "state": "OPEN", "author": ["login": "user-a"], "isCrossRepository": false,
                        "headRefOid": .string(head.hex), "latestOpinionatedReviews": list([]),
                        "reviewRequests": list([]), "pending": list([]), "reviews": list(reviews),
                        "reviewThreads": list(threads), "comments": list(comments),
                    ]
                ]
            ]
        ])
    }

    // The answer of the context read: the PR at the head, with its pending reviews.
    static func context(head: CommitID, pending: JSONValue, reviews: JSONValue = []) -> Data {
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
                            "nodes": reviews,
                            "pageInfo": ["hasNextPage": false, "endCursor": .null],
                        ],
                    ]
                ]
            ]
        ])
    }

    var input: String { repos.layout.inputFolder(pr.repo, number: 7).plainPath }
    var worktree: String { GitPlace.worktree(pr, repos.layout) }
    // The saved copies, once each finished copy is settled.
    func saved() async -> [SavedCopy] {
        await repos.store.saved.idle()
        return await repos.store.saved.list()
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
    func review(isFull: Bool = false) async throws -> Task<Void, Never> {
        await rounds.review(pr, isFull: isFull)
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

    func show(
        _ status: AgentStatus, waitingFor: String? = nil, jobState: AgentJobState? = nil
    ) async {
        let entry = AgentEntry(
            sessionId: Self.id, cwd: worktree, isBackground: true, startedAt: 1, name: Self.name,
            status: status, pid: 4242, id: Self.shortID, waitingFor: waitingFor,
            jobState: jobState)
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

    // The agent asks something: with a prompt, or by ending its turn on a question.
    func ask(_ isPrompt: Bool) async {
        if isPrompt {
            await show(.waiting, waitingFor: "permission")
        } else {
            let limit = deps.clock.nextDeadline?.offset
            await show(.idle, jobState: .blocked)
            let due = deps.clock.now.offset + RoundEnd.settle
            await waitUntil { self.deps.clock.nextDeadline?.offset == due }
            deps.clock.advance(by: RoundEnd.settle)
            await waitUntil { self.deps.clock.nextDeadline?.offset == limit }
            await deps.poll()
        }
        await waitUntil { self.round?.askedAt != nil }
        // The wait has its own timer by now.
        let end = deps.clock.now.offset + ReviewRounds.answerLimit
        await waitUntil { self.deps.clock.nextDeadline?.offset == end }
    }

    var round: ActiveRound? { store.state.prs[pr]?.round }
    var run: ReviewRun? { store.files[pr].runs.last }

    // A review with a bug, a minor finding and a nit, and what you did to them: the bug has your
    // words and the nit is dismissed.
    func reviewed() async throws {
        let round = try await review()
        await sessionWorks()
        try await endTurn(
            result: resultV2 {
                $0["findings"] = [
                    ReviewData.item("bug", line: 11, body: "Use `<` here."),
                    ReviewData.item("minor", line: 12, body: "The log says the wrong count."),
                    ReviewData.item("nit", line: 12, body: "`n` says less than `retries`."),
                ]
            })
        await ended(round)
        prompts.available = true
        _ = await store.files.save(pr) { saved in
            guard var run = saved.runs.last else { return }
            run.findings[0].edited = "My words."
            run.findings[2].state = .dismissed
            saved.keep(run)
        }
    }

    // The next review of the pull request, up to where its session works.
    func reviewAgain(isFull: Bool = false) async throws -> Task<Void, Never> {
        let round = try await review(isFull: isFull)
        await waitUntil { self.deps.calls.claudeRuns.count { $0.first == "--bg" } == 2 }
        await sessionWorks()
        return round
    }

    // A finding with the ID of the one that it was in the review before.
    func again(_ item: JSONValue, _ run: ReviewRun, _ at: Int) -> JSONValue {
        var fields = item.object ?? [:]
        fields["earlier"] = .string(run.findings[at].id)
        return .object(fields)
    }

    // The click on Update findings, up to where the session has its message.
    func update() async throws -> Task<Void, Never> {
        let sends = prompts.sends.count
        await rounds.updateFindings(pr)
        let task = try #require(rounds.queue.task(of: pr))
        await waitUntil { self.prompts.sends.count == sends + 1 }
        return task
    }

    // The session works on the update and writes its result.
    func answerUpdate(_ findings: [JSONValue], verdict: String = "approve") async throws {
        let token = try #require(round?.token)
        let file = RoundFiles(
            folder: URL(filePath: input, directoryHint: .isDirectory), token: token
        ).result
        expectEqual(prompts.sends.last?.session, Self.id)
        expectEqual(prompts.sends.last?.text.contains(token), true)
        expectEqual(prompts.sends.last?.text.contains(file.plainPath), true)
        await show(.busy)
        try ReviewData.resultV2 {
            $0["headSha"] = .string(head.hex)
            $0["round"] = .string(token)
            $0["recommendation"] = .string(verdict)
            $0["summary"] = ""
            $0["findings"] = .array(findings)
        }.write(to: file)
        await show(.idle)
    }

    // A commit that's pushed to the pull request after the review read it.
    func push() async throws {
        let work = repos.root + "/work/" + pr.repo.key
        try "later\n".write(toFile: work + "/later.txt", atomically: false, encoding: .utf8)
        try await repos.setup(["add", "-A"], in: work)
        try await repos.setup(["commit", "-q", "-m", "later"], in: work)
        try await repos.setup(
            [
                "push", "-q", repos.root + "/sources/" + pr.repo.key + ".git",
                "HEAD:refs/pull/7/head",
            ], in: work)
    }

    var writes: [GitHubWrite] {
        github.calls.compactMap { if case .write(let write) = $0 { write } else { nil } }
    }
}

// A round with a verdict, for a user with no pending review on GitHub (nil), one on the head
// commit, or one on an older commit.
struct LocalRound: Sendable, CustomTestStringConvertible {
    let verdict: String
    let pendingOnHead: Bool?
    // Only Request changes goes with a bug.
    var worst: String { verdict == "request-changes" ? "bug" : "minor" }

    static let all = ["approve", "comment", "request-changes"].flatMap { verdict in
        [nil, true, false].map { LocalRound(verdict: verdict, pendingOnHead: $0) }
    }

    var testDescription: String {
        let pending = pendingOnHead.map { $0 ? "pending on the head" : "pending on an old commit" }
        return "\(verdict), \(pending ?? "nothing pending")"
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
    @MainActor @Suite("the questions and the updates", .serialized)
    struct Talks {}
}

extension ReviewRoundTests.Rounds {
    // A round writes the input folder (input.json, the full diff, the mode file and the rules),
    // starts the read-only session in the worktree, and saves its result on this Mac: the run with
    // the summary and each finding, and the mark for the row.
    @Test func aRoundWritesTheInputAndSavesTheResult() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: f.input)) ?? []
        expectEqual(Set(names), ["input.json", "full.diff", "mode.md", "humanise-rules.md"])
        let input = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: URL(filePath: f.input + "/input.json")))
        expectEqual(input.object?["pr"]?.object?["key"], "Owner-A/Repo-A#7")
        expectEqual(input.object?["pr"]?.object?["headSha"], .string(f.head.hex))
        expectEqual(input.object?["review"]?.object?["kind"], "first")
        // The checks didn't read, and that stops nothing.
        expectEqual(input.object?["checks"], .null)
        let token = try #require(input.object?["round"]?.string)
        let active = try #require(f.store.state.prs[f.pr]?.round)
        // The base is in state.json too, so a restart in the middle keeps the one of the start.
        let base = active.base
        var dropped = DroppedFields()
        let stored = ActiveRound(stored: active.stored, dropped: &dropped)
        #expect(active.token == token && stored == active)
        expectEqual(input.object?["changedFiles"], ["src/a.swift"])
        let mode = try String(contentsOfFile: f.input + "/mode.md", encoding: .utf8)
        expectEqual(mode, "The mode.\n")
        let full = try String(contentsOfFile: f.input + "/full.diff", encoding: .utf8)
        #expect(full.contains("\nsrc/a.swift:L11| -line 11\nsrc/a.swift:R11| +line eleven\n"))
        let start = try #require(f.deps.calls.claudeRuns.first { $0.first == "--bg" })
        #expect(start.contains("--restricted") && !start.contains("Bash"))
        expectEqual(start.suffix(2).first, RoundFixture.name)
        expectEqual(start.last, "/bifrost-review bifrost-input=\(f.input)/input.json")
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        let mark = try #require(state.recommendation)
        #expect(mark.reviewID == nil && mark.value == .requestChanges)
        let run = try #require(f.store.files[f.pr].runs.first)
        #expect(f.store.files[f.pr].runs.count == 1 && run.id == token && run.matches(mark))
        #expect(run.commit == f.head && run.summary == "One bug blocks this.")
        expectEqual(run.findings.map(\.finding.body), ["Use `<` here."])
        expectEqual(run.findings.map(\.lines), ["line eleven"])
        expectEqual(mark.target, "main")
        #expect(run.base == base && base?.branch == "main" && base?.mergeBases.count == 1)
        expectEqual(state.lastReviewedCommit, f.head)
        expectEqual(state.reviewSession?.name, RoundFixture.name)
        #expect(f.store.state.drafts.isEmpty)
        expectEqual(f.polls.values.count, 1)
        await f.end()
    }

    // After a review of yours, the session gets what the review window would show since then.
    @Test func aRoundAfterAReviewGetsWhatChanged() async throws {
        let f = try await RoundFixture()
        let source = f.repos.root + "/sources/" + f.pr.repo.key + ".git"
        let read = await ProcessRunner().run(
            Command(
                testGit, ["-C", source, "rev-parse", "HEAD"], environment: f.repos.env,
                timeout: .seconds(30)))
        let start = try #require(CommitID(read.stdout.trimmed()))
        let saved = await f.store.files.save(f.pr) {
            $0.lastReview = ReviewedVersion(
                commit: start, base: ReviewedBase(branch: "main", mergeBases: [start]),
                at: Rows.now)
        }
        #expect(saved)
        let pull: JSONValue = [
            "state": "OPEN", "headRefOid": .string(f.head.hex), "isCrossRepository": false,
            "repository": ["databaseId": 5],
            "commits": [
                "nodes": [
                    ["commit": ["oid": .string(f.head.hex), "statusCheckRollup": .null]]
                ]
            ],
        ]
        // The repository had another name when the rule was made.
        let old = try #require(RepoName("Owner-A/Old-Name"))
        await f.store.update {
            $0.rules.add(
                ReviewRule(
                    id: "r-1", text: "Names can be short.", finding: "", title: "", number: 1),
                to: old)
            $0.rules.seen(old, as: 5)
        }
        f.github.answers[OpenPRReader.headName] = .success(
            ReviewData.json(["data": ["repository": ["pullRequest": pull]]]))
        let round = try await f.review()
        await f.sessionWorks()
        let input = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: URL(filePath: f.input + "/input.json")))
        expectEqual(input.object?["review"]?.object?["kind"], "re-review")
        expectEqual(input.object?["review"]?.object?["since"], .string(start.hex))
        expectEqual(input.object?["checks"], [])
        expectEqual(input.object?["rules"], [["id": "r-1", "text": "Names can be short."]])
        let since = try String(contentsOfFile: f.input + "/since.diff", encoding: .utf8)
        #expect(since.contains("\nsrc/a.swift:R11| +line eleven\n"))
        var item = ReviewData.item("nit", line: 11, body: "Name it.").object ?? [:]
        item["rule"] = "r-1"
        try await f.endTurn(result: f.resultV2 { $0["findings"] = [.object(item)] })
        await ended(round)
        expectEqual(f.run?.findings.map(\.isByRule), [true])
        expectEqual(f.store.state.prs[f.pr]?.recommendation?.findings, [])
        await f.end()
    }

    // Huginn's last round is a start of its own, and one it can't start from is no secret.
    @Test(arguments: ["pushed", "same", "no base", "only yours"])
    func aRoundStartsFromHuginnsOwn(_ mark: String) async throws {
        let f = try await RoundFixture()
        let work = f.repos.root + "/work/" + f.pr.repo.key
        let read = await ProcessRunner().run(
            Command(
                testGit, ["-C", work, "rev-parse", "HEAD~1"], environment: f.repos.env,
                timeout: .seconds(30)))
        let start = try #require(CommitID(read.stdout.trimmed()))
        let base = ReviewedBase(branch: "main", mergeBases: [start])
        let run = ReviewRun.of(
            RecommendationMark(
                value: .approve, why: "Why.", headSHA: mark == "same" ? f.head : start,
                reviewID: nil, at: Rows.at(-200), note: ""), base: mark == "no base" ? nil : base)
        let yours = ReviewedVersion(commit: f.head, base: base, at: Rows.at(-300))
        let saved = await f.store.files.save(f.pr) {
            if mark == "only yours" { $0.lastReview = yours } else { $0.keep(run) }
        }
        #expect(saved)
        _ = try await f.review()
        await f.sessionWorks()
        let input = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: URL(filePath: f.input + "/input.json")))
        let review = input.object?["review"]?.object
        let (kind, note, since): (JSONValue, JSONValue, JSONValue) =
            switch mark {
            case "pushed": ("re-review", .null, .string(start.hex))
            case "same": ("re-review", "unchanged", .string(f.head.hex))
            case "no base": ("full", "not-compared", .null)
            default: ("full", "not-read", .null)
            }
        expectEqual(review?["kind"], kind)
        expectEqual(review?["note"], note)
        expectEqual(review?["since"], since)
        #expect((review?["lastRound"] == .null) == (mark == "only yours"))
        let hasDiff = FileManager.default.fileExists(atPath: f.input + "/since.diff")
        expectEqual(hasDiff, mark == "pushed")
        #expect((input.object?["files"]?.object?["sinceDiff"] == .null) == !hasDiff)
        await f.end()
    }

    // You reviewed a timeout of 10 in Bifrost and one of 30 on GitHub, and now it's 10 again. The
    // agent gets the full diff and hears that it can't be compared, also when no poll has told of
    // the review on GitHub yet. An older review would hide that the change was taken back.
    @Test(arguments: [true, false])
    func aRoundNeverUsesAnOlderReview(_ isSaved: Bool) async throws {
        let f = try await RoundFixture()
        let work = f.repos.root + "/work/" + f.pr.repo.key
        func commit(_ name: String) async throws -> CommitID {
            let read = await ProcessRunner().run(
                Command(
                    testGit, ["-C", work, "rev-parse", name], environment: f.repos.env,
                    timeout: .seconds(30)))
            return try #require(CommitID(read.stdout.trimmed()))
        }
        func push(_ timeout: Int, _ other: String) async throws -> CommitID {
            for (name, text) in [("timeout.txt", "timeout = \(timeout)"), ("other.txt", other)] {
                try (text + "\n").write(
                    toFile: work + "/" + name, atomically: false, encoding: .utf8)
            }
            try await f.repos.setup(["add", "-A"], in: work)
            try await f.repos.setup(["commit", "-q", "-m", "next"], in: work)
            return try await commit("HEAD")
        }
        let start = try await commit("HEAD~1")
        let first = try await push(10, "a")
        let second = try await push(30, "a")
        let third = try await push(10, "b")
        try await f.repos.setup(
            [
                "push", "-q", "-f", f.repos.root + "/sources/" + f.pr.repo.key + ".git",
                "HEAD:refs/pull/7/head",
            ],
            in: work)
        let base = ReviewedBase(branch: "main", mergeBases: [start])
        var run = ReviewRun.of(
            RecommendationMark(
                value: .comment, why: "Why.", headSHA: first, reviewID: nil,
                at: Rows.at(-200), note: ""), base: base)
        run.submitted([])
        let sent = run
        let saved = await f.store.files.save(f.pr) {
            $0.keep(sent)
            if isSaved {
                $0.lastReview = ReviewedVersion(commit: second, base: nil, at: Rows.at(-100))
            }
        }
        #expect(saved)
        f.github.answers[ReviewQueries.contextName] = .success(
            RoundFixture.context(
                head: third, pending: [],
                reviews: [
                    [
                        "state": "COMMENTED", "body": "Fine.", "url": "https://github.com/x",
                        "submittedAt": .time(Rows.at(-100)), "commit": ["oid": .string(second.hex)],
                        "comments": ["nodes": []],
                    ]
                ]))
        _ = try await f.review()
        await f.sessionWorks()
        let input = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: URL(filePath: f.input + "/input.json")))
        let review = input.object?["review"]?.object
        #expect(review?["kind"] == "full" && review?["note"] == "not-compared")
        expectEqual(review?["since"], .null)
        #expect(!FileManager.default.fileExists(atPath: f.input + "/since.diff"))
        let full = try String(contentsOfFile: f.input + "/full.diff", encoding: .utf8)
        #expect(full.contains("| +timeout = 10"))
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
        expectEqual(f.store.state.prs[f.pr]?.round?.phase, .running)
        expectEqual(f.github.calls.count, reads)
        let time = f.deps.clock.now
        await f.show(.idle)
        await ended(round)
        expectEqual(f.deps.clock.now, time)
        expectEqual(f.store.files[f.pr].runs.count, 1)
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
        expectEqual(
            f.store.state.prs[f.pr]?.lastError,
            RoundFailure.badResult(ResultRefusal("the round field is missing")).message)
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
        expectEqual(
            f.store.state.prs[f.pr]?.lastError,
            RoundFailure.badResult(ResultRefusal("the why field is empty")).message)
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // Stop session during the turn: the round ends with nothing posted, and the session stops
    // and stays.
    @Test func aStoppedSessionFailsTheRoundAndPostsNothing() async throws {
        let f = try await RoundFixture()
        let events = Recorder<String>()
        f.rounds.eventLine = { events.record($0) }
        f.rounds.log = .joining(events)
        let round = try await f.review()
        await f.sessionWorks()
        let stop = Task { await f.rounds.stopSession(f.pr) }
        await ended(round)
        await waitUntil { f.deps.calls.claudeRuns.contains { $0 == ["stop", "abcdef12"] } }
        // The stop waits for the row to park, and its time limit ends the wait once that has
        // started.
        let limit = f.deps.clock.now.offset + SessionActions.parkWait
        await waitUntil { f.deps.clock.nextDeadline?.offset == limit }
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(stop)
        #expect(f.writes.isEmpty)
        expectEqual(f.store.state.prs[f.pr]?.lastError, RoundFailure.stopped.message)
        #expect(events.values.isEmpty)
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
        expectEqual(f.store.state.prs[f.pr]?.lastError, reason)
        #expect(f.writes.isEmpty)
        #expect(f.notices.values.isEmpty)
        let rows = Rows.toReview(
            Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#7")]), f.store.state)
        expectEqual(rows.first?.toReviewState, .failed(reason))
        expectEqual(rows.first?.status.text, "Review failed")
        expectEqual(rows.first?.status.tip, reason)
        expectEqual(rows.first?.reviewable, true)
        await f.end()
    }

    // A session that Claude Code didn't start says why on the row and in the Event log, with no
    // token in either.
    @Test func aStartThatFailedSaysWhy() async throws {
        let f = try await RoundFixture()
        let events = Recorder<String>()
        f.rounds.eventLine = { events.record($0) }
        f.rounds.log = .joining(events)
        let token = "ghp_" + String(repeating: "A", count: 24)
        f.deps.calls.answerClaude { _ in
            ExecResult(.exited(1), stderr: "No such model \(token)")
        }
        await ended(try await f.review())
        let why = "Claude Code reported a problem: No such model ***"
        expectEqual(
            f.store.state.prs[f.pr]?.lastError,
            "Bifrost couldn't start the review session. \(why). Nothing was posted. "
                + "Choose Try again.")
        expectEqual(events.values, ["The review of \(f.pr.text) failed. \(why)"])
        await f.end()
    }

    // git's line goes to the Event log when the repository can't be fetched, and the row keeps
    // its own sentence.
    @Test func aFailedFetchKeepsGitsLineInTheEventLog() async throws {
        let f = try await RoundFixture()
        let events = Recorder<String>()
        f.rounds.eventLine = { events.record($0) }
        f.rounds.log = .joining(events)
        let source = f.repos.root + "/sources/" + f.pr.repo.key + ".git"
        try FileManager.default.moveItem(atPath: source, toPath: source + ".away")
        await ended(try await f.review())
        expectEqual(
            f.store.state.prs[f.pr]?.lastError, RoundFailure.prepareFailed(.unknown).message)
        let start = "The review of \(f.pr.text) failed. "
        let line = try #require(events.values.first)
        #expect(events.values.count == 1 && line.hasPrefix(start) && line.contains("git"))
        await f.end()
    }

    // The session goes away in the middle of its turn, with nobody at Stop session: the row and
    // the Event log say so, and not that the user stopped it.
    @Test func aSessionThatWentAwayIsNotAStop() async throws {
        let f = try await RoundFixture()
        let events = Recorder<String>()
        f.rounds.eventLine = { events.record($0) }
        f.rounds.log = .joining(events)
        let round = try await f.review()
        await f.sessionWorks()
        await f.deps.sessionGoes(RoundFixture.id)
        await ended(round)
        expectEqual(f.store.state.prs[f.pr]?.lastError, RoundFailure.sessionEnded.message)
        expectEqual(
            events.values,
            [
                "The review of \(f.pr.text) failed. The session went away before it finished."
            ])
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
        expectEqual(runs[started].last, PRSessionArgs.reviewPrompt(input))
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(second)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A comment that GitHub confirmed in Bifrost stays as You commented, and a poll never shows a
    // comment. A new review round of the PR ends it: the row shows the round, then its
    // result, not You commented.
    @Test func aNewRoundEndsAKeptReviewResult() async throws {
        let f = try await RoundFixture()
        let writes = ReviewWrites(files: f.store.files, clock: ManualClock())
        f.rounds.reviewStarted = { writes.forget($0) }
        let head = f.head.hex
        writes.reviewedFromDraft(
            f.pr, ConfirmedReview(.comment, head: head, at: Rows.now), on: f.head)
        var request = try Rows.pull(f.pr.text)
        request.headSHA = head
        func row(_ request: PullRequest) -> ReviewRow? {
            let answer = Rows.answer(toReview: [request])
            return ReviewRows.toReview(
                answer, f.store.state, ReviewsConfig(), reviewedHere: writes.reviewedHere(answer),
                now: Rows.now
            ).first
        }
        expectEqual(row(request)?.toReviewState, .youCommented)
        let round = try await f.review()
        await f.sessionWorks()
        expectEqual(row(request)?.toReviewState, .reviewing)
        try await f.endTurn(result: f.result())
        await ended(round)
        let shown = try #require(row(request))
        #expect(shown.toReviewState == .draftReady && shown.draft == .requestChanges)
        #expect(shown.findingsPanel && !shown.offersDraft)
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
        expectEqual(f.notices.values, [.draftReady(f.pr)])
        await f.end()
    }
}

extension ReviewRoundTests.Results {
    // A review session that's open in a terminal stays when the request goes, and goes at a later
    // poll once the terminal is closed.
    @Test func aReviewInATerminalOutlivesItsRequest() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        await f.deps.openInTerminal(RoundFixture.shortID)
        let other = Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#8")])
        f.rounds.afterPoll(other)
        await waitUntil { !f.rounds.sideWork.runs(.cleanUp, on: f.pr) }
        #expect(!f.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
        #expect(f.store.state.prs[f.pr]?.reviewSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        expectEqual(
            f.events.values,
            [
                "Reviews: \(f.pr.text) isn't waiting for your review any more. Bifrost kept its "
                    + "copy where it is, because you have a session in it."
            ])
        await f.deps.openInTerminal(nil)
        // The wait for the next look is over.
        f.rounds.leftOutReads[f.pr] = nil
        f.rounds.afterPoll(other)
        await waitUntil { !f.rounds.sideWork.runs(.cleanUp, on: f.pr) }
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.reviewSession == nil)
        await f.end()
    }

    // A new review leaves the earlier session alone while a terminal has it open. It only starts
    // while nobody works in it.
    @Test func aNewReviewLeavesASessionInATerminalAlone() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        await f.deps.openInTerminal(RoundFixture.shortID)
        await f.show(.busy)
        await ended(try await f.review())
        expectEqual(f.store.state.prs[f.pr]?.lastError, RoundFailure.sessionBusy.message)
        await f.show(.idle)
        let again = try await f.review()
        await waitUntil { f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count == 2 }
        #expect(!f.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
        f.rounds.stop()
        await ended(again)
        await f.end()
    }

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
        expectEqual(f.rounds.queue.waiting, [f.pr])
        expectEqual(f.store.state.queue.map(\.pr), [f.pr])
        #expect(await f.rounds.removeAll(then: { nil }) == nil)
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.reviewSession == nil)
        #expect(f.rounds.queue.waiting.isEmpty && f.store.state.queue.isEmpty)
        await f.end()
    }

    // The click and the start of the round go by the same answer as the row.
    @Test func onlyAFailedRequiredCheckStopsARound() async throws {
        var config = ReviewsConfig()
        config.maxSessions = 1
        let f = try await RoundFixture(config: config)
        let other = try ReviewData.pr("Owner-A/Repo-A#8")
        func fail(isOptional: Bool) {
            var answer = f.answer
            for index in answer.toReview.indices where answer.toReview[index].key == other {
                answer.toReview[index].ci = .failing
                answer.toReview[index].failsOnlyOptional = isOptional
            }
            f.rounds.answer = { [answer] in answer }
        }
        let round = try await f.review()
        await f.sessionWorks()
        fail(isOptional: false)
        await f.rounds.review(other)
        #expect(f.rounds.queue.waiting.isEmpty && f.store.state.queue.isEmpty)
        fail(isOptional: true)
        await f.rounds.review(other)
        expectEqual(f.rounds.queue.waiting, [other])
        // A required one fails while it waits, so it never starts.
        fail(isOptional: false)
        let stop = Task { await f.rounds.stopSession(f.pr) }
        await ended(round)
        await waitUntil { f.store.state.queue.isEmpty }
        await waitUntil { f.store.state.prs[other]?.lastError != nil }
        expectEqual(
            f.store.state.prs[other]?.lastError, RoundFailure.ciFailing.message(for: .review))
        #expect(f.store.state.prs[other]?.round == nil)
        expectEqual(f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count, 1)
        let limit = f.deps.clock.now.offset + SessionActions.parkWait
        await waitUntil { f.deps.clock.nextDeadline?.offset == limit }
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(stop)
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
        expectEqual(f.rounds.queue.waiting, [other])
        let failure = await f.rounds.removeAll {
            await f.rounds.review(other)
            f.rounds.afterPoll(f.answer)
            f.rounds.trusted(other.repo)
            #expect(f.rounds.queue.waiting.isEmpty && f.rounds.queue.running.isEmpty)
            #expect(f.store.state.queue.isEmpty)
            return "The folder is busy."
        }
        expectEqual(failure, "The folder is busy.")
        expectEqual(f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count, 1)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(f.store.state.prs[f.pr]?.reviewSession == nil)
        #expect(f.rounds.queue.running.isEmpty && f.rounds.queue.waiting.isEmpty)
        #expect(f.writes.isEmpty)
        // After the removal, a click starts a round again.
        await f.rounds.review(other)
        expectEqual(f.store.state.queue.map(\.pr), [other])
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
        expectEqual(first, "The folder is busy.")
        let secondTask = try #require(second.withLock { $0 })
        await expectEqual(ended(secondTask), "The folder is busy.")
        #expect(!f.rounds.removing)
        await f.end()
    }

    // The round uses the result that ended the turn. A session that writes another text into
    // result.json after the end (here while git gives the diff for the lines) changes nothing.
    @Test func aResultWrittenAfterTheTurnEndChangesNothing() async throws {
        let runner = StepRunner()
        let f = try await RoundFixture(runner: runner)
        let round = try await f.review()
        await f.sessionWorks()
        let (file, late) = (f.input + "/result.json", Recorder<Bool>())
        runner.onCommand { arguments, ended in
            guard arguments.contains("diff"), !ended else { return }
            late.record((try? Data("{ not json".utf8).write(to: URL(filePath: file))) != nil)
        }
        try await f.endTurn(result: f.result())
        await ended(round)
        expectEqual(late.values.first, true)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        expectEqual(f.store.files[f.pr].runs.map(\.summary), ["One bug blocks this."])
        await f.end()
    }

    // A round whose state another change cleared saves no result: it fails with notSaved.
    @Test func aClearedRoundSavesNothing() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        await f.store.update { $0.prs[f.pr]?.round = nil }
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.writes.isEmpty && f.store.files[f.pr].runs.isEmpty)
        expectEqual(f.store.state.prs[f.pr]?.lastError, RoundFailure.notSaved.message)
        await f.end()
    }

    // The trust read says no, but Claude Code trusts the clone. The round waits at Requires trust;
    // a click then gives one start that claude judges, the session starts, and from then on the
    // clone counts as trusted.
    @Test func aClickGivesOneStartToACloneThatTheReadCallsUntrusted() async throws {
        let f = try await RoundFixture(trusted: false)
        let first = try await f.review()
        await ended(first)
        expectEqual(f.setup.clones.needsTrust, [f.pr.repo])
        expectEqual(f.rounds.queue.waiting, [f.pr])
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "--bg" })
        await f.rounds.cancel(f.pr)
        let round = try await f.review()
        await f.sessionWorks()
        #expect(f.setup.clones.needsTrust.isEmpty)
        #expect(await f.setup.trustsForStart(f.pr.repo))
        try await f.endTurn(result: f.result())
        await ended(round)
        expectEqual(f.store.files[f.pr].runs.count, 1)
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
        expectEqual(starts(), 1)
        expectEqual(f.rounds.queue.waiting, [f.pr])
        expectEqual(f.setup.clones.needsTrust, [f.pr.repo])
        #expect(!(await f.setup.trustsForStart(f.pr.repo)))
        f.rounds.afterPoll(f.answer)
        expectEqual(starts(), 1)
        f.deps.calls.answerClaude { args in
            args.first == "--bg"
                ? ExecResult(.exited(0), stdout: "backgrounded \u{B7} abcdef12 \u{B7} name\n")
                : ExecResult(.exited(0))
        }
        f.rounds.trustStepEnded(f.pr.repo)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        expectEqual(starts(), 2)
        try await f.endTurn(result: f.result())
        await ended(round)
        expectEqual(f.store.files[f.pr].runs.count, 1)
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
        expectEqual(f.store.state.prs[other]?.lastError, RoundFailure.closedWhilePosting.message)
        // It's in the Event log too, and what the user stopped isn't.
        let cutOff = try #require(
            RoundFailure.closedWhilePosting.record(for: other, kind: .review))
        expectEqual(f.events.values, [cutOff.line])
        expectEqual(f.store.state.prs[stopped]?.lastError, RoundFailure.stopped.message)
        // A running round that the user stopped before the quit never waits again.
        #expect(f.store.state.prs[stoppedRunning]?.round == nil)
        expectEqual(f.store.state.prs[stoppedRunning]?.lastError, RoundFailure.stopped.message)
        await f.sessionWorks()
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // A round whose session ran when Bifrost quit waits for the end of that session after the
    // next start, and then saves its result with the diff of the clone.
    @Test func aRunningRoundGoesOnAfterARestart() async throws {
        let f = try await RoundFixture()
        _ = try await f.review()
        await f.sessionWorks()
        try await f.restart()
        expectEqual(f.store.state.prs[f.pr]?.round?.phase, .running)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        try await f.endTurn(result: f.result())
        await ended(round)
        expectEqual(f.store.files[f.pr].runs.count, 1)
        expectEqual(f.store.state.prs[f.pr]?.recommendation?.value, .requestChanges)
        expectEqual(f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count, 1)
        await f.end()
    }

    // Whatever a round finds, and whatever pending review the user has on GitHub, it makes, changes
    // and submits nothing there. Its result waits on this Mac, also after a restart.
    @Test(arguments: LocalRound.all)
    func noResultOfARoundGoesToGitHub(_ kind: LocalRound) async throws {
        let f = try await RoundFixture()
        if let onHead = kind.pendingOnHead {
            let commit = onHead ? f.head : try ReviewData.commit()
            f.github.answers[ReviewQueries.contextName] = .success(
                RoundFixture.context(
                    head: f.head,
                    pending: [
                        [
                            "id": "PRR_mine", "body": "My notes.", "viewerDidAuthor": true,
                            "commit": ["oid": .string(commit.hex)],
                        ]
                    ]))
        }
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(
            result: f.resultV2 {
                $0["recommendation"] = .string(kind.verdict)
                $0["summary"] = kind.verdict == "approve" ? "" : "The summary."
                $0["findings"] = [
                    ReviewData.item(kind.worst, line: 11, body: "Use `<` here."),
                    ReviewData.item("nit", line: 11, body: "`n` says less than `retries`."),
                ]
            })
        await ended(round)
        #expect(f.writes.isEmpty)
        try await f.restart()
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        let mark = try #require(state.recommendation)
        #expect(mark.value.rawValue == kind.verdict && mark.reviewID == nil)
        expectEqual(mark.findings.map(\.kind.rawValue), [kind.worst, "nit"])
        #expect(f.store.state.drafts.isEmpty && f.writes.isEmpty)
        await f.end()
    }

    // A round that recommends Approve never writes to GitHub, also with findings. The mark keeps
    // the note and each finding with onDiff, for the Review panel.
    @Test func anApproveRoundPostsNothingAndKeepsTheFindings() async throws {
        let f = try await RoundFixture()
        let worked = Recorder<LogTask>()
        f.rounds.log = .joining(f.events, worked: worked)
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
        expectEqual(state.lastReviewedCommit, f.head)
        let mark = try #require(state.recommendation)
        #expect(mark.value == .approve && mark.reviewID == nil && !mark.deleted)
        #expect(worked.values == [.round(.review, f.pr)] && f.events.values.isEmpty)
        expectEqual(mark.note, ReviewData.note)
        expectEqual(
            mark.findings,
            [
                ReviewData.finding(
                    .minor, line: 11, body: "The log line says the wrong count.", onDiff: true),
                ReviewData.finding(.nit, line: 99, body: "`n` says less than `retries`."),
            ])
        #expect(f.store.state.drafts.isEmpty)
        expectEqual(f.notices.values, [.reviewed(f.pr)])
        await f.end()
    }

    // A Request changes round keeps the bug, the minor finding off the diff and the nit, with the
    // note, on this Mac. The bug and the minor finding start picked for the review.
    @Test func aChangesRoundKeepsEachFinding() async throws {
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
        #expect(f.writes.isEmpty)
        let mark = try #require(f.store.state.prs[f.pr]?.recommendation)
        #expect(mark.value == .requestChanges && mark.reviewID == nil)
        expectEqual(mark.note, ReviewData.note)
        expectEqual(mark.findings.map(\.kind), [.bug, .minor, .nit])
        expectEqual(mark.findings.map(\.onDiff), [true, false, true])
        let run = try #require(f.store.files[f.pr].runs.first { $0.matches(mark) })
        #expect(run.findings.map(\.finding) == mark.findings && run.note == mark.note)
        expectEqual(run.findings.map(\.state), [.included, .included, .open])
        await f.end()
    }

    // A second round saves its result beside the first one. It says the same again, so what the
    // user changed in the first one is on the new one now.
    @Test func aNewRoundKeepsTheEarlierResult() async throws {
        let f = try await RoundFixture()
        let first = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(first)
        var edited = try #require(f.store.files[f.pr].runs.first)
        edited.findings[0].edited = "Mine."
        let run = edited
        f.store.files.type(f.pr) { $0.keep(run) }
        let second = try await f.review()
        await waitUntil { f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count == 2 }
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(second)
        let saved = f.store.files[f.pr]
        #expect(saved.runs.count == 2 && saved.runs.first?.id == edited.id)
        let mark = try #require(f.store.state.prs[f.pr]?.recommendation)
        expectEqual(saved.run(of: mark)?.id, saved.runs.last?.id)
        expectEqual(saved.runs.map(\.typedTexts), [[], ["src/a.swift line 11\nMine."]])
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // The result can't be saved, so the round fails and says so. It never shows a result that would
    // be gone after a restart.
    @Test func aResultThatCannotBeSavedFailsTheRound() async throws {
        let f = try await RoundFixture()
        let file = f.repos.layout.reviewFile(f.pr)
        try FileManager.default.createDirectory(
            at: file.appending(path: "x"), withIntermediateDirectories: true)
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.recommendation == nil && state.lastError == RoundFailure.notSaved.message)
        #expect(state.round == nil && f.notices.values.isEmpty)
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
        expectEqual(f.store.state.prs[f.pr]?.round?.phase, .running)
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
        expectEqual(
            mark.findings,
            [
                Finding(kind: .minor, place: nil, body: "Two small points.", onDiff: false)
            ])
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A file that is in the copy after a review can be one that you saved there, so nothing resets
    // it. The next review of the same commit moves that copy to the saved ones, whole, and
    // gets a new one.
    @Test func theNextReviewKeepsWhatIsInTheCopy() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try "stray\n".write(toFile: f.worktree + "/stray.txt", atomically: false, encoding: .utf8)
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(FileManager.default.fileExists(atPath: f.worktree + "/stray.txt"))
        let copy = try await f.repos.store.copies.reviewWorktree(f.pr, head: f.head).plainPath
        expectEqual(copy, f.worktree)
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/stray.txt"))
        let kept = try #require(await f.saved().first?.folder?.plainPath)
        #expect(FileManager.default.fileExists(atPath: kept + "/stray.txt"))
        #expect(f.repos.events.values.isEmpty && f.events.values.count == 1)
        await f.end()
    }

    // A copy with no work in it at the commit of the review is used as it is: the same folder, with
    // the files that git ignores. At another commit there's a new one, and nothing to save.
    @Test func aCleanCopyIsUsedAgainAtTheSameCommitOnly() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        let inode = f.repos.inode(f.worktree)
        _ = try await f.repos.store.copies.reviewWorktree(f.pr, head: f.head)
        expectEqual(f.repos.inode(f.worktree), inode)
        let base = await f.repos.gitOutput(["rev-parse", "HEAD~1"], in: f.worktree)
        _ = try await f.repos.store.copies.reviewWorktree(f.pr, head: try #require(CommitID(base)))
        #expect(f.repos.inode(f.worktree) != inode)
        #expect(await f.saved().isEmpty)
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
        await waitUntil { !f.rounds.sideWork.runs(.cleanUp, on: f.pr) }
        #expect(f.deps.calls.claudeRuns.contains(["stop", "abcdef12"]))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.reviewSession == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(await f.saved().isEmpty)
        #expect(f.writes.isEmpty && f.events.values.isEmpty)
        await f.end()
    }

    // The review request went. A clean copy goes with its session. One with a file in it is saved,
    // and one whose session you're using stays.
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
            await waitUntil { !f.rounds.sideWork.runs(.cleanUp, on: f.pr) }
        }
        let goes = kind != "busy"
        expectEqual(FileManager.default.fileExists(atPath: f.worktree), !goes)
        expectEqual((f.store.state.prs[f.pr]?.reviewSession == nil), goes)
        expectEqual(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]), goes)
        await expectEqual(f.saved().count, (kind == "file" ? 1 : 0))
        expectEqual(f.events.values.count, (kind == "file" ? 1 : 0))
        await f.end()
    }

    // The list of review requests was cut short or came with an error, so one that isn't on it may
    // well still be there. Only a merge ends its review.
    @Test(arguments: [("MERGED", true), ("MERGED", false), ("CLOSED", true), ("OPEN", false)])
    func aPartOfTheListOnlyEndsAMergedReview(_ state: String, isCut: Bool) async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        f.github.answers[RequestQueries.stateName] = .success(
            WritesData.lifecycle(state, resolved: nil))
        f.rounds.afterPoll(
            Rows.answer(
                toReview: [try Rows.pull("Owner-A/Repo-A#8")], cut: isCut,
                errors: isCut ? [] : ["Something went wrong."]))
        await f.rounds.sideWork.waitForEnd(of: .cleanUp, on: f.pr)
        let goes = state == "MERGED"
        expectEqual(FileManager.default.fileExists(atPath: f.worktree), !goes)
        expectEqual(f.store.state.prs[f.pr]?.reviewSession == nil, goes)
        await f.end()
    }

    // A whole answer without the request, as gh is on another account for a moment. Nothing goes
    // until an answer says that you've reviewed the PR.
    @Test func aRequestMissingForNoReasonKeepsItsSession() async throws {
        let f = try await RoundFixture()
        func poll(_ answer: PollAnswer) async {
            f.store.change { $0.recordPoll(answer, now: Rows.now) }
            f.rounds.afterPoll(answer)
            await waitUntil { !f.rounds.sideWork.runs(.cleanUp, on: f.pr) }
        }
        await poll(f.answer)
        let round = try await f.review()
        await f.sessionWorks()
        var other = Rows.answer()
        other.viewer = "user-z"
        await poll(other)
        #expect(f.round != nil)
        try await f.endTurn(result: f.result())
        await ended(round)
        let kept = try #require(f.store.state.prs[f.pr])
        #expect(kept.reviewSession != nil && kept.recommendation != nil)
        await poll(other)
        await poll(f.answer)
        expectEqual(f.store.state.prs[f.pr], kept)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        #expect(!f.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })

        var done = Rows.answer()
        done.reviewed = [
            ReviewedPR(
                key: f.pr, title: "Fix the parser", author: "user-a", updatedAt: Rows.now,
                yours: YourReview(verdict: .approve, at: Rows.now), since: .none)
        ]
        await poll(done)
        #expect(f.store.state.prs[f.pr]?.reviewSession == nil)
        await f.end()
    }

    // The request came back, and you click Review while Bifrost still drops the work of the old
    // one. The click stays in the state, and its round starts as the drop ends, with no poll.
    @Test func aClickDuringADropStartsAsItEnds() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        try await f.endTurn(result: f.result())
        await ended(round)
        f.rounds.afterPoll(Rows.answer(toReview: [try Rows.pull("Owner-A/Repo-A#8")]))
        #expect(f.rounds.sideWork.runs(.cleanUp, on: f.pr))
        await f.rounds.review(f.pr)
        #expect(f.rounds.queue.waiting == [f.pr] || !f.rounds.sideWork.runs(.cleanUp, on: f.pr))
        await f.rounds.sideWork.waitForEnd(of: .cleanUp, on: f.pr)
        expectEqual(f.rounds.queue.runningJob(of: f.pr)?.kind, .review)
        let state = f.store.state
        #expect(state.prs[f.pr]?.round != nil || state.queue.contains { $0.pr == f.pr })
        #expect(state.prs[f.pr]?.actedAt != nil)
        await f.end()
    }
}

extension ReviewRoundTests.Talks {
    // A question doesn't end the review, however the agent asks it, and the time you take isn't
    // part of the 30 minutes. A prompt alerts you by itself, so only the other one needs a notice.
    @Test(arguments: [true, false])
    func aQuestionWaitsForYourAnswer(_ isPrompt: Bool) async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        await f.ask(isPrompt)
        expectEqual(f.notices.values, (isPrompt ? [] : [.reviewAsks(f.pr)]))
        let row = ToReviewRules.rows(f.answer, f.store.state, .init(), now: Rows.now)
            .first { $0.id == f.pr }
        #expect(row?.asks == true && row?.status.text == "Question")
        f.deps.clock.advance(by: ReviewRounds.limit * 4)
        await f.deps.poll()
        #expect(f.round?.askedAt != nil)
        await f.show(.busy)
        await waitUntil { f.round?.askedAt == nil }
        // There's still time left for the rest of it.
        let limit = f.deps.clock.now.offset + ReviewRounds.limit
        await waitUntil { f.deps.clock.nextDeadline.map { $0.offset <= limit } == true }
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.run?.commit == f.head && f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    @Test func aQuestionTakesNoSlot() async throws {
        let f = try await RoundFixture(config: .init(maxSessions: 1))
        _ = try await f.review()
        await f.sessionWorks()
        let other = try #require(PRKey(repo: f.pr.repo, number: 8))
        await f.rounds.review(other)
        expectEqual(f.rounds.queue.running, [f.pr])
        await f.ask(true)
        // The other one has no commit to read, so its round can be over again by now.
        await waitUntil {
            f.rounds.queue.running.contains(other)
                || f.store.state.prs[other]?.lastError != nil
        }
        #expect(f.round?.askedAt != nil)
        await f.end()
    }

    // Nobody can answer a session that has ended, so the round doesn't wait a day for that.
    @Test(arguments: [true, false])
    func aSessionThatEndsWhileItAsksEndsTheRound(_ isPrompt: Bool) async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        await f.ask(isPrompt)
        await f.deps.show([]) { rows in
            !rows.contains { $0.sessionId == RoundFixture.id && $0.pid != nil }
        }
        f.deps.clock.advance(by: RoundEnd.goneGrace)
        await f.deps.poll()
        await ended(round)
        #expect(f.round == nil)
        expectEqual(f.store.state.prs[f.pr]?.lastError, RoundFailure.sessionEnded.message)
        await f.end()
    }

    @Test func aQuestionNobodyAnswersEndsTheRoundAfterADay() async throws {
        let f = try await RoundFixture()
        let round = try await f.review()
        await f.sessionWorks()
        await f.ask(false)
        f.deps.clock.advance(by: ReviewRounds.answerLimit)
        // The session is stopped, and the stop waits for the row to park.
        await waitUntil { f.deps.calls.claudeRuns.contains(["stop", "abcdef12"]) }
        let limit = f.deps.clock.now.offset + SessionActions.parkWait
        await waitUntil { f.deps.clock.nextDeadline?.offset == limit }
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(round)
        expectEqual(
            f.store.state.prs[f.pr]?.lastError, RoundFailure.blocked.message(for: .review))
        await f.end()
    }

    // Bifrost quits, and commits come in, while the agent waits. The answer still leads to the
    // review of the commit the agent read, and the row says there's more since.
    @Test func aQuestionOutlivesARestartAndNewCommits() async throws {
        let f = try await RoundFixture()
        _ = try await f.review()
        await f.sessionWorks()
        await f.ask(false)
        try await f.push()
        try await f.restart()
        #expect(f.round?.askedAt != nil)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.show(.busy)
        await waitUntil { f.round?.askedAt == nil }
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(f.run?.commit == f.head && f.run?.findings.count == 1)
        // The poll of the test has another head than the review.
        let pull = try #require(f.answer.toReview.first { $0.key == f.pr })
        let state = ToReviewRules.state(pull, f.store.state, teamRequests: true, now: Rows.now)
        #expect(pull.headSHA != f.head.hex && state == .newCommits)
        await f.end()
    }

    // The same session writes its findings again, for the review they came from and the commit it
    // read. What you did to them stays, what's new has no tick, and no new session or slot is
    // needed.
    @Test func anUpdateGoesIntoTheReviewItIsAbout() async throws {
        let f = try await RoundFixture()
        try await f.reviewed()
        let before = try #require(f.run)
        try await f.push()
        let pushed = String(repeating: "e", count: 40)
        f.github.answers[ReviewQueries.contextName] = .success(
            RoundFixture.context(head: try ReviewData.commit(pushed), pending: []))
        let round = try await f.update()
        let token = try #require(f.round?.token)
        let folder = URL(filePath: f.input, directoryHint: .isDirectory)
        let file = RoundFiles(folder: folder, token: token).input
        let given = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)).object
        let about = given?["review"]?.object
        expectEqual(about?["kind"]?.string, "update")
        expectEqual(about?["hasNewerCommits"], true)
        expectEqual(given?["round"]?.string, token)
        expectEqual(
            given?["earlier"]?.object?["findings"]?.array?.map { $0.object?["id"]?.string },
            before.findings.map(\.id))
        try await f.answerUpdate([
            ReviewData.item("minor", line: 11, body: "Use `<` here, not `<=`."),
            ReviewData.item("minor", line: 11, body: "The limit has no test."),
        ])
        await ended(round)
        let run = try #require(f.run)
        #expect(f.store.files[f.pr].runs.count == 1 && run.id == before.id)
        #expect(run.commit == f.head && run.verdict == .approve && run.at == before.at)
        #expect(run.change?.new == 2 && run.change?.isOtherVerdict == true)
        expectEqual(
            run.findings.map(\.current.body),
            [
                "Use `<` here, not `<=`.", "The limit has no test.", "My words.",
                "`n` says less than `retries`.",
            ])
        expectEqual(run.findings.map(\.state), [.open, .open, .included, .dismissed])
        let state = try #require(f.store.state.prs[f.pr])
        let mark = try #require(state.recommendation)
        #expect(state.round == nil && state.lastError == nil)
        #expect(mark.value == .approve && mark.headSHA == f.head && run.matches(mark))
        expectEqual(f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count, 1)
        await f.end()
    }

    // The session gets what was found before. A restart in the middle makes a new input without
    // that, and the result still finds its way, as the IDs are looked up in what's saved. When
    // Bifrost crashes before the row has the result, the same step comes again and changes nothing.
    @Test func aSecondReviewKnowsTheFirst() async throws {
        let f = try await RoundFixture()
        try await f.reviewed()
        let first = try #require(f.run)
        _ = try await f.reviewAgain()
        let input = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: URL(filePath: f.input + "/input.json")))
        let given = input.object?["earlier"]?.object?["findings"]?.array?.map(\.object)
        expectEqual(given?.map { $0?["id"]?.string }, first.findings.map(\.id))
        expectEqual(given?.map { $0?["state"]?.string }, ["open", "open", "dismissed"])
        let active = try #require(f.round)
        try await f.restart()
        let result = f.resultV2 {
            $0["findings"] = [
                f.again(ReviewData.item("bug", line: 11, body: "Still `<` here."), first, 0),
                f.again(ReviewData.item("nit", line: 12, body: "Another name."), first, 2),
                ReviewData.item("nit", line: 11, body: "Name it."),
            ]
        }
        let round = try #require(f.rounds.queue.task(of: f.pr))
        try await f.endTurn(result: result)
        await ended(round)
        let saved = f.store.files[f.pr]
        let run = try #require(saved.runs.last)
        #expect(saved.runs.count == 2 && run.id == active.token)
        expectEqual(run.findings.map(\.state), [.included, .dismissed, .open])
        expectEqual(run.findings.map(\.edited), ["My words.", nil, nil])
        expectEqual(saved.earlierTexts(besides: run), [])
        // The row counts what there's to look at.
        let mark = try #require(f.store.state.prs[f.pr]?.recommendation)
        expectEqual(mark.findings.map(\.kind), [.bug, .nit])
        await f.store.update {
            $0.prs[f.pr]?.round = active
            $0.prs[f.pr]?.recommendation = nil
        }
        try await f.restart()
        let again = try #require(f.rounds.queue.task(of: f.pr))
        await f.show(.busy)
        try await f.endTurn(result: result)
        await ended(again)
        #expect(f.store.files[f.pr] == saved && f.round == nil)
        expectEqual(f.store.state.prs[f.pr]?.recommendation?.findings, mark.findings)
        await f.end()
    }

    // The session goes on with the IDs it got at the start of its review.
    @Test func anUpdateAfterASecondReviewKnowsTheFirst() async throws {
        let f = try await RoundFixture()
        try await f.reviewed()
        let first = try #require(f.run)
        let second = try await f.reviewAgain()
        let bug = f.again(ReviewData.item("bug", line: 11, body: "Still `<` here."), first, 0)
        try await f.endTurn(result: f.resultV2 { $0["findings"] = [bug] })
        await ended(second)
        let update = try await f.update()
        try await f.answerUpdate(
            [
                bug, f.again(ReviewData.item("nit", line: 12, body: "Another name."), first, 2),
                ReviewData.item("minor", line: 11, body: "The limit has no test."),
            ], verdict: "request-changes")
        await ended(update)
        let run = try #require(f.run)
        expectEqual(run.findings.map(\.state), [.included, .dismissed, .open])
        expectEqual(run.findings.map(\.edited), ["My words.", nil, nil])
        await f.end()
    }

    // Full re-review reads everything, and still knows what was found before. The queue and the
    // round say so in the file too, for a restart before it has begun.
    @Test func aFullReviewReadsEverythingAgain() async throws {
        let f = try await RoundFixture()
        try await f.reviewed()
        let first = try #require(f.run)
        _ = try await f.reviewAgain(isFull: true)
        let file = URL(filePath: f.input + "/input.json")
        let given = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)).object
        expectEqual(given?["review"]?.object?["kind"], "full")
        expectEqual(given?["review"]?.object?["note"], "asked")
        expectEqual(
            given?["earlier"]?.object?["findings"]?.array?.map { $0.object?["id"]?.string },
            first.findings.map(\.id))
        var dropped = DroppedFields()
        let round = try #require(f.round)
        expectEqual(ActiveRound(stored: round.stored, dropped: &dropped)?.isFull, true)
        let entry = QueueEntry(pr: f.pr, kind: .review, at: round.at, isFull: true)
        expectEqual(QueueEntry(stored: entry.stored, dropped: &dropped), entry)
        await f.end()
    }

    // Bifrost quits before the message went (true), or while the agent works on it. After a restart
    // the findings are all there as you had them, and you can ask again.
    @Test(arguments: [true, false])
    func aQuitDuringAnUpdateLosesNothing(_ isEarly: Bool) async throws {
        let f = try await RoundFixture()
        try await f.reviewed()
        let before = try #require(f.run)
        _ = try await f.update()
        if isEarly { await f.store.update { $0.prs[f.pr]?.round?.phase = .preparing } }
        try await f.restart()
        if !isEarly {
            // The session never answers.
            let round = try #require(f.rounds.queue.task(of: f.pr))
            let due = f.deps.clock.now.offset + RoundEnd.noStart
            let limit = f.deps.clock.now.offset + ReviewRounds.limit
            await waitUntil { f.deps.clock.nextDeadline?.offset == due }
            f.deps.clock.advance(by: RoundEnd.noStart)
            // The round has seen that the session never started once it only waits for its time
            // limit, and a session list that starts after that ends it.
            await waitUntil { f.deps.clock.nextDeadline?.offset == limit }
            await f.deps.poll()
            await ended(round)
        }
        #expect(f.round == nil && f.store.state.prs[f.pr]?.lastError == nil)
        expectEqual(f.run, before)
        let after = try #require(f.rounds.findingsUpdate(of: f.pr))
        #expect(after.canStart && after.hasFailed)
        let again = try await f.update()
        try await f.answerUpdate([])
        await ended(again)
        expectEqual(f.run?.findings.count, 2)
        #expect(f.round == nil && f.rounds.findingsUpdate(of: f.pr)?.hasFailed != true)
        await f.end()
    }

    // The message doesn't reach the session. The review is still the one it was, on the row too.
    @Test func anUpdateThatFailsLeavesTheReview() async throws {
        let f = try await RoundFixture()
        try await f.reviewed()
        let before = f.run
        f.prompts.refusals = [.notReady]
        let round = try await f.update()
        await ended(round)
        #expect(f.run == before && f.round == nil)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        let after = try #require(f.rounds.findingsUpdate(of: f.pr))
        #expect(after.hasFailed && after.why != nil)
        expectEqual(f.events.values.last?.hasPrefix("Updating the findings of \(f.pr.text)"), true)
        await f.end()
    }

    // You stop an update, or it takes too long. Only its turn ends, as you couldn't ask a session
    // that has stopped for the findings again.
    @Test(arguments: ["stopped", "too long"])
    func anUpdateThatIsCutShortKeepsItsSession(_ how: String) async throws {
        let f = try await RoundFixture()
        try await f.reviewed()
        let before = f.run
        let round = try await f.update()
        await f.show(.busy)
        let limit = f.deps.clock.now.offset + ReviewRounds.limit
        await waitUntil {
            f.round?.phase == .running && f.deps.clock.nextDeadline?.offset == limit
        }
        if how == "stopped" { await f.rounds.stopSession(f.pr) } else {
            f.deps.clock.advance(by: ReviewRounds.limit)
        }
        await ended(round)
        expectEqual(f.prompts.interrupts, [RoundFixture.id])
        #expect(!f.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
        #expect(f.run == before && f.round == nil)
        await f.show(.idle)
        let again = try await f.update()
        try await f.answerUpdate([])
        await ended(again)
        #expect(f.run != before && f.round == nil)
        await f.end()
    }
}
