// The request rounds (docs/behaviour/reviews.md, "Request rounds"), end to end: the real git on a
// local bare source with a PR head at refs/pull/7/head and at its branch feat, a Reviews store
// and a trusted clone in a temporary folder, the in-process FakeGitHub for the full read and the
// writes, and the real registry on scripted session lists with a fake claude (FakeActionDeps).
// The test plays the session: it shows its rows and writes its result file. A later round of
// the PR types its prompt into the same session through a fake text input. No test reaches
// GitHub, runs claude or reads the real ~/.claude or ~/.claude.json.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

// The wall time of the rounds: a test moves it with RequestFixture.pass.
@MainActor
private final class WallTime {
    var date = Rows.now
}

// A runner of the real git that holds each command that the test chooses at a gate. atTheEnd: git
// has done its work by then, and Bifrost hasn't heard yet that it ended.
private final class GateRunner: CommandRunner {
    let gate = TestGate()
    private let atTheEnd: Bool
    private let holds: @Sendable ([String]) -> Bool
    private let inner = ProcessRunner()

    init(atTheEnd: Bool = false, holds: @escaping @Sendable ([String]) -> Bool) {
        self.atTheEnd = atTheEnd
        self.holds = holds
    }

    func run(_ command: Command) async -> ExecResult {
        guard holds(command.arguments) else { return await inner.run(command) }
        if !atTheEnd { await gate.pass() }
        let result = await inner.run(command)
        if atTheEnd { await gate.pass() }
        return result
    }
}

@MainActor
private final class RequestFixture {
    static let id = "22222222-3333-4444-5555-666666666666"
    static let name = "bifrost-test-Repo-A-7-request"
    static let shortID = ShortID("abcdef12")
    // The time of the threads of the PR: after the start of new work of the default state.
    static let threadTime = Rows.at(-120)
    static let member = Rows.person("user-b")

    let repos: RepoFixture
    let deps = FakeActionDeps()
    private(set) var store: ReviewsStore
    let github: FakeGitHub
    private(set) var setup: RepoSetup
    private(set) var rounds: ReviewRounds
    let skills: URL
    // The home of the user for the sandbox of the sessions.
    let home: URL
    let config: ReviewsConfig
    // The last good poll of the rounds: PR 7 of the user with the threads.
    let answer: PollAnswer
    let notices = Recorder<ReviewsNotice>()
    let polls = Recorder<Bool>()
    // The lines of the Event log.
    let events = Recorder<String>()
    // The clock of the rounds: a sleep on it moves the time of the rounds at once.
    let clock = GapClock()
    // The wall time of the rounds (the saved times).
    let wall = WallTime()
    // The text input of the sessions: it records each prompt that a round types.
    let prompts = RecordingPromptInput()
    let pr: PRKey
    let head: CommitID

    // threads: the IDs of the threads of a member on the PR. saved: the state that the store
    // holds before the start of the rounds; by default the user confirmed the automatic rounds
    // and new work starts one day before now.
    init(
        config: ReviewsConfig = .init(), threads: [String] = ["PRRT_1"],
        runner: any CommandRunner = ProcessRunner(),
        saved: (inout ReviewsState) -> Void = { _ in }
    ) async throws {
        self.config = config
        repos = try RepoFixture(runner: runner)
        let repo = try #require(RepoName("Owner-A/Repo-A"))
        pr = try #require(PRKey(repo: repo, number: 7))
        head = try await repos.shared("request") { try await Self.source($0, repo) }
        store = try await ReviewsStore.open(
            layout: repos.layout, log: Recorder<StoreEvent>(), steps: .unflushed)
        // Claude Code trusts the clone (the .claude.json of the temporary home).
        let clone = String(repos.clone(repo).dropLast())
        try "{\"projects\": {\"\(clone)\": {\"hasTrustDialogAccepted\": true}}}".write(
            toFile: repos.root + "/.claude.json", atomically: false, encoding: .utf8)
        let skillsPath = repos.root + "/skills"
        skills = URL(filePath: skillsPath, directoryHint: .isDirectory)
        for (path, text) in [
            "skills/bifrost-resolve-comments/bifrost-mode.md": "The mode.\n",
            "skills/bifrost-humanise/rules.md": "The rules.\n",
        ] {
            let file = skillsPath + "/" + path
            try FileManager.default.createDirectory(
                atPath: (file as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try text.write(toFile: file, atomically: false, encoding: .utf8)
        }
        home = URL(filePath: repos.root, directoryHint: .isDirectory)
        github = FakeGitHub(answers: [
            RequestQueries.contextName: .success(Self.context(head: head)),
            RequestQueries.threadsName: .success(Self.threads(threads)),
            RequestQueries.commentsName: .success(Self.comments()),
            HeadQueries.name: .success(WritesData.headRead(head: head)),
            "addPullRequestReviewThreadReply": .success(WritesData.replied("PRRC_R1")),
            "resolveReviewThread": .success(WritesData.resolved("PRRT_1")),
        ])
        WritesData.follow(github)
        answer = Rows.answer(mine: [
            try Rows.pull(
                "Owner-A/Repo-A#7", author: Rows.viewer,
                threads: try threads.map {
                    try Rows.thread($0, by: Self.member, at: Self.threadTime)
                })
        ])
        let notices = notices
        setup = RepoSetup(
            repos: repos.store, store: store, ptys: nil,
            home: URL(filePath: repos.root, directoryHint: .isDirectory),
            notify: { notices.record($0) }, now: { Rows.now })
        rounds = Self.rounds(
            store: store, deps: deps, github: github, repos: repos, setup: setup, skills: skills,
            home: home, config: config, answer: answer, notices: notices,
            polls: polls, events: events, prompts: prompts, clock: clock, wall: wall)
        deps.calls.answerClaude { args in
            args.first == "--bg"
                ? ExecResult(.exited(0), stdout: "backgrounded \u{B7} abcdef12 \u{B7} name\n")
                : ExecResult(.exited(0))
        }
        await store.update { state in
            state.turnedOnAt = Rows.at(-2 * 24 * 60)
            state.fixFrom = Rows.at(-24 * 60)
            state.autoFixConsent = true
            saved(&state)
        }
        await deps.start()
        rounds.start()
    }

    // The source of the repository: a first commit of src/a.swift, and the head of the PR, a
    // second commit at refs/pull/7/head and at the branch feat. The result is the head.
    private static func source(_ repos: RepoFixture, _ repo: RepoName) async throws -> CommitID {
        let lines = (1...20).map { "line \($0)" }
        try await repos.source(repo, files: ["src/a.swift": lines.joined(separator: "\n") + "\n"])
        let work = repos.root + "/work/" + repo.key
        var changed = lines
        changed[10] = "line eleven"
        try (changed.joined(separator: "\n") + "\n").write(
            toFile: work + "/src/a.swift", atomically: false, encoding: .utf8)
        try await repos.setup(["commit", "-q", "-am", "two"], in: work)
        try await repos.setup(
            [
                "push", "-q", repos.root + "/sources/" + repo.key + ".git",
                "HEAD:refs/pull/7/head", "HEAD:refs/heads/feat",
            ],
            in: work)
        let parsed = await ProcessRunner().run(
            Command(
                testGit, ["-C", work, "rev-parse", "HEAD"], environment: repos.env,
                timeout: .seconds(30)))
        return try #require(CommitID(parsed.stdout.trimmed()))
    }

    private static func rounds(
        store: ReviewsStore, deps: FakeActionDeps, github: FakeGitHub, repos: RepoFixture,
        setup: RepoSetup, skills: URL, home: URL, config: ReviewsConfig, answer: PollAnswer,
        notices: Recorder<ReviewsNotice>, polls: Recorder<Bool>, events: Recorder<String>,
        prompts: RecordingPromptInput, clock: GapClock, wall: WallTime,
        repoStore: RepoStore? = nil
    ) -> ReviewRounds {
        let sessions = PRSessions(
            store: store, registry: deps.registry, actions: deps.makeActions(),
            claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now }, testPrefix: true,
            input: { prompts })
        let rounds = ReviewRounds(
            store: store, github: GitHubClient(access: github), repos: repoStore ?? repos.store,
            setup: setup, sessions: sessions, skills: skills, userHome: home, config: config,
            now: { wall.date }, clock: clock)
        rounds.answer = { answer }
        rounds.notify = { notices.record($0) }
        rounds.ended = { polls.record(true) }
        rounds.eventLine = { events.record($0) }
        rounds.log = .joining(events)
        return rounds
    }

    // A quit and a new start of Bifrost on the same state.
    // freshRepoStore: the new start has a new RepoStore, so it has no record of the worktree.
    // beforeFirstPoll: the start comes before the first poll, as in the app, so no job is ready
    // until the poll's answer arrives right after it.
    func restart(freshRepoStore: Bool = false, beforeFirstPoll: Bool = false) async throws {
        rounds.stop()
        await rounds.waitForEnd()
        let fresh = freshRepoStore ? restartedRepoStore() : nil
        rounds = Self.rounds(
            store: store, deps: deps, github: github, repos: repos, setup: setup, skills: skills,
            home: home, config: config, answer: answer, notices: notices,
            polls: polls, events: events, prompts: prompts, clock: clock, wall: wall,
            repoStore: fresh)
        if beforeFirstPoll { rounds.answer = { nil } }
        rounds.start()
        guard beforeFirstPoll else { return }
        let answer = answer
        rounds.answer = { answer }
        rounds.queue.wake()
    }

    // A quit and a new start of Bifrost that reads the state from its file again. No poll has come
    // yet after it.
    func restartFromFile() async throws {
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
        store = try await ReviewsStore.open(
            layout: repos.layout, log: Recorder<StoreEvent>(), steps: .unflushed)
        let notices = notices
        setup = RepoSetup(
            repos: repos.store, store: store, ptys: nil, home: home,
            notify: { notices.record($0) }, now: { Rows.now })
        rounds = Self.rounds(
            store: store, deps: deps, github: github, repos: repos, setup: setup, skills: skills,
            home: home, config: config, answer: answer, notices: notices,
            polls: polls, events: events, prompts: prompts, clock: clock, wall: wall)
        rounds.answer = { nil }
        rounds.start()
    }

    // The watcher on the store and the GitHub of the test, joined to the rounds as the shell joins
    // them. Its first poll has ended.
    func watch() async -> ReviewsWatcher {
        let watcher = ReviewsWatcher(
            github: GitHubClient(access: github), store: .success(store),
            notifier: FakeNotifier(), health: HealthReporter.make().0,
            log: Recorder<ReviewsLogEvent>(), clock: ManualClock(), now: { Rows.now },
            clicked: { _ in })
        let rounds = rounds
        rounds.answer = { [weak watcher] in watcher?.answer }
        watcher.answered = { [weak rounds] in rounds?.afterPoll($0) }
        watcher.apply(ReviewsConfig(watch: true))
        while let task = watcher.pollTask { await ended(task) }
        return watcher
    }

    // One more poll of the watcher, to its end.
    func poll(_ watcher: ReviewsWatcher) async {
        watcher.refresh()
        while let task = watcher.pollTask { await ended(task) }
    }

    // Let the time pass: the wall time and the clock of the rounds move together.
    func pass(_ span: Duration) async throws {
        wall.date = wall.date.addingTimeInterval(Double(span.components.seconds))
        try await clock.sleep(for: span)
    }

    func end() async {
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
        repos.folder.remove()
    }

    // The first page of the full read: the open PR of the author (the user) at the head.
    static func context(
        head: CommitID, state: String = "OPEN", author: String = Rows.viewer, fork: Bool = false,
        title: String = "Add the cache"
    ) -> Data {
        ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "id": "PR_kwDOrepo7", "url": "https://github.com/Owner-A/Repo-A/pull/7",
                        "title": .string(title), "body": "The body.", "state": .string(state),
                        "author": ["login": .string(author)], "isCrossRepository": .bool(fork),
                        "baseRefName": "main", "headRefName": "feat",
                        "headRefOid": .string(head.hex), "updatedAt": "2026-11-10T11:30:00Z",
                        "repository": ["defaultBranchRef": ["name": "main"]],
                        "latestOpinionatedReviews": [
                            "nodes": [], "pageInfo": ["hasNextPage": false],
                        ],
                        "reviewRequests": ["nodes": [], "pageInfo": ["hasNextPage": false]],
                        "pending": ["nodes": []],
                        "reviews": [
                            "nodes": [], "pageInfo": ["hasNextPage": false, "endCursor": .null],
                        ],
                    ]
                ]
            ]
        ])
    }

    // The threads of a member on line 12 of src/a.swift. cut: GitHub has more threads, but gives
    // no cursor for them.
    // replyAt: each thread also has a later reply of the member at that time.
    static func threads(_ ids: [String], cut: Bool = false, replyAt: Date? = nil) -> Data {
        func comment(_ id: String, _ anchor: String, _ body: String, _ at: Date) -> JSONValue {
            [
                "id": .string(id), "databaseId": 1,
                "author": ["login": "user-b", "__typename": "User"],
                "authorAssociation": "MEMBER", "body": .string(body),
                "createdAt": .string(at.formatted(.iso8601)), "diffHunk": "@@ -10,3 +10,3 @@",
                "url": .string("https://github.com/Owner-A/Repo-A/pull/7#\(anchor)"),
            ]
        }
        let nodes: [JSONValue] = ids.map { id in
            var comments = [comment(id + "c", id, "Fix this.", Self.threadTime)]
            if let replyAt {
                comments.append(comment(id + "r", id + "r", "Still not right.", replyAt))
            }
            return [
                "id": .string(id), "isResolved": false, "isOutdated": false,
                "path": "src/a.swift", "line": 12, "viewerCanReply": true,
                "comments": [
                    "nodes": .array(comments),
                    "pageInfo": ["hasNextPage": false, "endCursor": .null],
                ],
            ]
        }
        return ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "reviewThreads": [
                            "nodes": .array(nodes),
                            "pageInfo": ["hasNextPage": .bool(cut), "endCursor": .null],
                        ]
                    ]
                ]
            ]
        ])
    }

    static func comments() -> Data {
        ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "comments": [
                            "nodes": [], "pageInfo": ["hasNextPage": false, "endCursor": .null],
                        ]
                    ]
                ]
            ]
        ])
    }

    var input: String { repos.layout.inputFolder(pr.repo, number: 7).plainPath }
    var worktree: String { GitPlace.worktree(pr, repos.layout) }

    // A good poll, and the task of the round that it queued.
    func poll() async throws -> Task<Void, Never> {
        rounds.afterPoll(answer)
        return try #require(rounds.queue.task(of: pr))
    }

    // The head of the branch feat of the source: the branch on GitHub.
    func branch() async throws -> CommitID {
        let bare = repos.root + "/sources/" + pr.repo.key + ".git"
        let parsed = await ProcessRunner().run(
            Command(
                testGit, ["-C", bare, "rev-parse", "refs/heads/feat"],
                environment: repos.env, timeout: .seconds(30)))
        return try #require(CommitID(parsed.stdout.trimmed()))
    }

    // The session starts: claude --bg ran, and its row works.
    func sessionWorks() async {
        await waitUntil {
            self.deps.calls.claudeRuns.contains { $0.first == "--bg" }
        }
        await show(.busy)
        await waitUntil {
            self.store.state.prs[self.pr]?.round?.phase == .running
        }
        await turnWaitSawWork()
    }

    // The wait for the end of the turn saw the working row: its timer is at the time limit of
    // the turn (RoundEnd rule 4), not at a time after an idle row. The clock did not move since
    // the start of the turn.
    func turnWaitSawWork() async {
        let limit = deps.clock.now.offset + ReviewRounds.limit
        await waitUntil { self.deps.clock.nextDeadline?.offset == limit }
    }

    // The row of the session in the list of the fake, as the registry shows it after a poll.
    func entry(_ status: AgentStatus) -> AgentEntry {
        AgentEntry(
            sessionId: Self.id, cwd: worktree, isBackground: true, startedAt: 1, name: Self.name,
            status: status, pid: 4242, id: Self.shortID, waitingFor: nil)
    }

    func show(_ status: AgentStatus, waitingFor: String? = nil) async {
        let entry = AgentEntry(
            sessionId: Self.id, cwd: worktree, isBackground: true, startedAt: 1, name: Self.name,
            status: status, pid: 4242, id: Self.shortID, waitingFor: waitingFor)
        await deps.show([entry]) { rows in
            rows.contains {
                $0.sessionId == Self.id && ($0.state == .working) == (status == .busy)
                    && $0.alert.blocksPrompt == (waitingFor != nil)
            }
        }
    }

    // The files of the round that runs, from the token of the round in the state.
    func files() throws -> RoundFiles {
        let token = try #require(store.state.prs[pr]?.round?.token)
        return RoundFiles(folder: URL(filePath: input, directoryHint: .isDirectory), token: token)
    }

    // The saved copies, once each finished copy is settled.
    func saved() async -> [SavedCopy] {
        await repos.store.saved.idle()
        return await repos.store.saved.list()
    }

    // The line of the Event log for a saved copy of the PR.
    func savedLine(_ why: String) -> String {
        "Reviews: Bifrost saved its old copy of \(pr.text). It has \(why). You'll find it in "
            + "Settings > Pull requests, under Saved copies."
    }

    // The names of the files in the round folder.
    var inputNames: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: input)) ?? [])
    }

    // The input file of the round.
    func inputFile() throws -> [String: JSONValue] {
        let data = try Data(contentsOf: try files().input)
        return try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
    }

    // The file that says what the round can't use.
    func accessFile() throws -> [String: JSONValue] {
        let data = try Data(contentsOf: try files().file("access", "json"))
        return try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
    }

    // A result file of the round with the items, the commit and the checks. The token of the
    // round comes from its input file, as the session reads it. head: the head of the round, by
    // default the head of the PR at the start of the test.
    func result(
        _ items: [JSONValue], commit: JSONValue = .null, checks: String = "none",
        head: CommitID? = nil
    ) throws -> Data {
        ReviewData.json([
            "version": 1, "pr": "Owner-A/Repo-A#7", "headSha": .string((head ?? self.head).hex),
            "round": try inputFile()["round"] ?? .null, "items": .array(items),
            "commit": commit, "checks": .string(checks),
        ])
    }

    // The turn ends: the good result file of the round lands and the row is idle.
    func endTurn(result: Data) async throws {
        try result.write(to: try files().result)
        await show(.idle)
    }

    // A later round of the PR types its prompt into the session: the send count reaches sends,
    // the round runs, and the row works.
    func typedTurnWorks(sends: Int) async {
        await waitUntil { self.prompts.sends.count == sends }
        await waitUntil { self.store.state.prs[self.pr]?.round?.phase == .running }
        await show(.busy)
        await turnWaitSawWork()
    }

    // The poll of the PR of the user with the threads of a member.
    func answer(threads: [String]) throws -> PollAnswer {
        Rows.answer(mine: [
            try Rows.pull(
                "Owner-A/Repo-A#7", author: Rows.viewer,
                threads: try threads.map {
                    try Rows.thread($0, by: Self.member, at: Self.threadTime)
                })
        ])
    }

    // A reviewer adds a thread: the full read and the poll show the threads, and the poll
    // queues an automatic round. The result is the task of the round.
    // The round starts at once, or, while an own request of the person runs, right after it.
    func newThreads(_ threads: [String]) async throws -> Task<Void, Never> {
        github.answers[RequestQueries.threadsName] = .success(Self.threads(threads))
        rounds.afterPoll(try answer(threads: threads))
        await waitUntil { self.rounds.queue.task(of: self.pr) != nil }
        return try #require(rounds.queue.task(of: pr))
    }

    // The claude --bg runs, in order.
    var bgRuns: [[String]] { deps.calls.claudeRuns.filter { $0.first == "--bg" } }

    // The names of the files of the round, with the full diff.
    func names(of files: RoundFiles) -> Set<String> {
        let id = files.id
        return [
            "input-\(id).json", "full-\(id).diff", "mode-\(id).md", "rules-\(id).md",
            "access-\(id).json",
        ]
    }

    // A person works in the session: a change of a file that git tracks, and a new file.
    func personWorks() throws {
        try "person\n".write(toFile: worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try "work\n".write(toFile: worktree + "/notes.txt", atomically: false, encoding: .utf8)
    }

    // True when both changes of personWorks are in the worktree.
    var workOfThePersonStays: Bool {
        (try? String(contentsOfFile: worktree + "/src/a.swift", encoding: .utf8)) == "person\n"
            && FileManager.default.fileExists(atPath: worktree + "/notes.txt")
    }

    // A round of the PR ends with no action on PRRT_1, and its session stays idle.
    func firstRound() async throws -> RoundFiles {
        let first = try await poll()
        await sessionWorks()
        let made = try files()
        try await endTurn(result: result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(first)
        return made
    }

    // A later round waits for the session: the timer of busyWait sleeps.
    func roundWaits() async {
        let deadline = deps.clock.now.offset + PRSessions.busyWait
        await waitUntil { self.deps.clock.nextDeadline?.offset == deadline }
    }

    var writes: [GitHubWrite] {
        github.calls.compactMap { if case .write(let write) = $0 { write } else { nil } }
    }

    // The count of the first pages of the full read: one for each round that read.
    var reads: Int {
        github.calls.count { $0 == .read(RequestQueries.contextName) }
    }

    // The arguments and the folder of the start of the session.
    var start: (args: [String], directory: String?)? {
        for call in deps.calls.all {
            if case .claude(let args, let directory, _, _, _) = call, args.first == "--bg" {
                return (args, directory)
            }
        }
        return nil
    }

    func node(_ text: String) throws -> NodeID { try #require(NodeID(text)) }

    // MARK: - The own requests

    // The own request file of the PR, in its input folder.
    var ownRequestFile: String { input + "/" + OwnRequestFile.name }

    // The session writes the own request file: the paths and the message of the commit, on the
    // head (by default the head of the PR at the start of the test). extra adds fields.
    func writeOwnRequest(
        paths: [String], message: String = "refactor: rename the helper", head: CommitID? = nil,
        extra: [String: JSONValue] = [:]
    ) throws {
        var fields: [String: JSONValue] = [
            "version": 1, "pr": "Owner-A/Repo-A#7", "headSha": .string((head ?? self.head).hex),
            "commit": ["message": .string(message), "paths": .array(paths.map(JSONValue.string))],
        ]
        fields.merge(extra) { _, new in new }
        try ReviewData.json(.object(fields)).write(to: URL(filePath: ownRequestFile))
    }

    // A turn of the person in the session: the row works, the session changes the files (work),
    // and the row is idle again.
    func personTurn(_ work: () throws -> Void) async throws {
        await show(.busy)
        try work()
        try await personDone()
    }

    // The person is done, so the row is idle again. Bifrost takes the idle row as the end of a
    // turn and checks for an own request, so this also waits until the follow of the rows has
    // seen the idle row and that check has ended. A click or a poll straight after would race the
    // check otherwise.
    func personDone() async throws {
        await show(.idle)
        let row = try #require(deps.row(Self.id))
        await waitUntil { self.rounds.sessions.sawFree(row) }
        await waitUntil { self.rounds.ownRuns[self.pr] == nil }
    }

    // The own request that a turn of the person started ended: its line is in the Event log, and
    // its task ended. A file from the turn of a round has its own line.
    func ownEnded() async {
        await waitUntil {
            self.events.values.contains {
                $0.contains("the change you asked for") || $0.contains("while it worked on")
            } && self.rounds.ownRuns[self.pr] == nil
        }
    }

    // The own request is committed in the worktree, and its push waits until the user has looked.
    // error: what the round before it left on the PR. The row shows the wait and not that.
    func ownWaits(_ hit: OutgoingCheck.Hit? = nil, error: String? = nil) async throws {
        let state = try #require(store.state.prs[pr])
        #expect(state.waitsForYou == OwnRequestStop.waits(hit))
        #expect(state.lastError == error)
        #expect(state.outbox?.posts.map(\.state) == [.done, .todo])
        #expect(try await branch() == head)
        #expect(await worktreeHead() != head)
        #expect(Rows.mine(answer, store.state).first?.unsentUpdates == true)
    }

    // The commit that the worktree is at.
    func worktreeHead() async -> CommitID? { await repos.store.worktreeHead(pr) }

    // The line of the Event log for an own request of PR 7 that did not go.
    static func ownStopLine(_ reason: String) -> String {
        "Bifrost didn't push the change you asked for on Owner-A/Repo-A#7. \(reason)"
    }

    // The writes of a new start of Bifrost: a new RepoStore has no record of the worktree.
    func restartedRepoStore() -> RepoStore {
        let store = RepoStore(
            layout: repos.layout, git: repos.git, cloneAddress: repos.address,
            clock: ManualClock(), log: Recorder<ReviewsLogEvent>())
        store.saved.openFiles = .inTests
        return store
    }

    func restartedWrites() -> RoundWrites { writes(on: restartedRepoStore()) }

    func writes(on repos: RepoStore) -> RoundWrites {
        RoundWrites(
            store: store, github: GitHubClient(access: github), repos: repos, clock: GapClock(),
            now: { Rows.now }, viewer: { Rows.viewer }, eventLine: { _ in })
    }

    // The text of src/a.swift in the worktree.
    var fileA: String? {
        try? String(contentsOfFile: worktree + "/src/a.swift", encoding: .utf8)
    }

    // The text of src/a.swift with line 11 set to the text.
    static func lineEleven(_ text: String) -> String {
        var lines = (1...20).map { "line \($0)" }
        lines[10] = text
        return lines.joined(separator: "\n") + "\n"
    }

    // The output of plain git in the bare source, with no white space at its ends.
    func sourceGit(_ args: [String]) async -> String {
        let bare = repos.root + "/sources/" + pr.repo.key + ".git"
        let result = await ProcessRunner().run(
            Command(
                testGit, ["-C", bare] + args, environment: repos.env,
                timeout: .seconds(30)))
        return result.stdout.trimmed()
    }

    // Another person pushes a commit to the branch feat that sets line 11 of src/a.swift to the
    // text. The result is the new head of the branch.
    func otherPush(lineEleven text: String) async throws -> CommitID {
        let work = repos.root + "/work/" + pr.repo.key
        try Self.lineEleven(text).write(
            toFile: work + "/src/a.swift", atomically: false, encoding: .utf8)
        try await repos.setup(["commit", "-q", "-am", "theirs"], in: work)
        try await repos.setup(
            ["push", "-q", repos.root + "/sources/" + pr.repo.key + ".git", "HEAD:refs/heads/feat"],
            in: work)
        return try await branch()
    }

    // The PR gets a submodule entry, which stops every commit of Bifrost in the repository. The
    // result is the new head.
    func addSubmodule() async throws -> CommitID {
        let work = repos.root + "/work/" + pr.repo.key
        let commit = String(repeating: "1", count: 40)
        try await repos.setup(
            ["update-index", "--add", "--cacheinfo", "160000,\(commit),sub"], in: work)
        try await repos.setup(["commit", "-q", "-m", "sub"], in: work)
        try await repos.setup(
            ["push", "-q", repos.root + "/sources/" + pr.repo.key + ".git", "HEAD:refs/heads/feat"],
            in: work)
        try await followBranch()
        return try await branch()
    }

    // GitHub refuses each push to the source until the result is removed, as for a protected
    // branch.
    func refusePushes() throws -> String {
        let hook = repos.root + "/sources/" + pr.repo.key + ".git/hooks/pre-receive"
        try FileManager.default.createDirectory(
            atPath: (hook as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'protected branch' >&2\nexit 1\n".write(
            toFile: hook, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        return hook
    }

    // GitHub moves refs/pull/7/head with the branch feat, and the full read gives its head.
    func followBranch() async throws {
        try await repos.setup(
            ["update-ref", "refs/pull/7/head", "refs/heads/feat"],
            in: repos.root + "/sources/" + pr.repo.key + ".git")
        github.answers[RequestQueries.contextName] = .success(
            Self.context(head: try await branch()))
    }

    // MARK: - Proposals

    static let summary = "The reviewer wants the CI jobs to be read-only."
    static let line = "It's accurate, the jobs never write."
    static let workflow = ".github/workflows/ci.yml"

    // A needs-you item with a proposal of the kind.
    static func proposal(_ id: String, _ kind: String, _ value: JSONValue) -> JSONValue {
        [
            "id": .string(id), "outcome": "needs-you", "summary": .string(summary),
            "proposal": .string(line), kind: value,
        ]
    }

    // A held change of the paths.
    static func change(_ paths: [String]) -> JSONValue {
        ["message": "ci: read-only jobs", "paths": .array(paths.map(JSONValue.string))]
    }

    // The session writes the file at the path of the worktree, with its folders.
    func write(_ path: String, _ text: String) throws {
        let file = worktree + "/" + path
        try FileManager.default.createDirectory(
            atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: file, atomically: false, encoding: .utf8)
    }

    // The output of plain git in the clone, with no white space at its ends.
    func cloneGit(_ args: [String]) async -> String {
        let clone = repos.layout.clone(pr.repo).plainPath
        let result = await ProcessRunner().run(
            Command(
                testGit, ["-C", clone] + args, environment: repos.env, timeout: .seconds(30)))
        return result.stdout.trimmed()
    }

    // The held refs of PR 7 in the clone, by name.
    func heldRefs() async -> [String] {
        let listed = await cloneGit(
            ["for-each-ref", "--format=%(refname)", HeldRef.prefix(pr.number)])
        return listed.split(separator: "\n").map(String.init)
    }

    // The held change of the item's question, or nil.
    func held(_ item: String) throws -> HeldChange? {
        guard case .change(let held)? = store.state.prs[pr]?.questions[try node(item)]?.ask
        else { return nil }
        return held
    }

    // A first round leaves a held workflow change on PRRT_1 and ends with no push. The result is
    // the held change.
    func heldRound() async throws -> HeldChange {
        let round = try await poll()
        await sessionWorks()
        try write(Self.workflow, "permissions: read-all\n")
        try await endTurn(
            result: result([Self.proposal("PRRT_1", "change", Self.change([Self.workflow]))]))
        await ended(round)
        return try #require(try held("PRRT_1"))
    }

    // A first round leaves one held workflow change that covers PRRT_1 and PRRT_2 (the second
    // with sameAs), so the fixture needs both threads. The result is the held change.
    func sharedRound(_ text: String = "permissions: read-all\n") async throws -> HeldChange {
        let round = try await poll()
        await sessionWorks()
        try write(Self.workflow, text)
        try await endTurn(
            result: result([
                Self.proposal("PRRT_1", "change", Self.change([Self.workflow])),
                Self.proposal("PRRT_2", "change", ["sameAs": "PRRT_1"]),
            ]))
        await ended(round)
        return try #require(try held("PRRT_1"))
    }

    // Claude Code's record of the session, with the lines.
    func writeRecord(_ lines: [JSONValue]) throws {
        let folder = home.plainPath + "/.claude/projects/a-project"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try lines.map { String(decoding: ReviewData.json($0), as: UTF8.self) + "\n" }.joined()
            .write(toFile: folder + "/\(Self.id).jsonl", atomically: false, encoding: .utf8)
    }

    // The items of the input file of the round that runs.
    func inputItems() throws -> [[String: JSONValue]] {
        try #require(try inputFile()["items"]?.array?.compactMap { $0.object })
    }

    // The turn ends with a result file that the round's check refuses, and so does its one
    // correction.
    func endTurnRefusedTwice(result: Data) async throws {
        let limit = deps.clock.nextDeadline?.offset
        let sent = prompts.sends.count
        try await endTurnRefused(result: result)
        await waitUntil { self.prompts.sends.count == sent + 1 }
        await show(.busy)
        await waitUntil { self.deps.clock.nextDeadline?.offset == limit }
        try await endTurnRefused(result: result)
    }

    // The turn ends with a result file that the round's check refuses. A bad file is no end, so
    // the turn only ends, with no result, once the row has been idle for the settle time.
    func endTurnRefused(result: Data) async throws {
        try result.write(to: try files().result)
        let limit = deps.clock.nextDeadline?.offset
        await show(.idle)
        let due = deps.clock.now.offset + RoundEnd.settle
        await waitUntil { self.deps.clock.nextDeadline?.offset == due }
        deps.clock.advance(by: RoundEnd.settle)
        await waitUntil { self.deps.clock.nextDeadline?.offset == limit }
        await deps.poll()
    }

    // The stop of the session ran, and its wait for the park sleeps on the clock, so a move of the
    // clock by the park wait ends it.
    func parkWaitStarted() async {
        await waitUntil { self.deps.calls.claudeRuns.contains(["stop", "abcdef12"]) }
        await waitUntil {
            self.deps.clock.nextDeadline?.offset
                == self.deps.clock.now.offset + SessionActions.parkWait
        }
    }
}

// The tests run real git, a second or two of process starts each, so they sit in lanes: a
// lane runs its tests one at a time and the lanes run side by side. That keeps the suite
// quick without starting the git of every test at once, which overloads a small machine.
@MainActor
@Suite("the request rounds", .timeLimit(.minutes(3)), .tags(.realProcess))
struct RequestRoundTests {
    @MainActor @Suite("a round from start to end", .serialized)
    struct Rounds {}
    @MainActor @Suite("the reads and the writes of a round", .serialized)
    struct Reads {}
    @MainActor @Suite("the one session of the PR", .serialized)
    struct Session {}
    @MainActor @Suite("the own requests of the user", .serialized)
    struct OwnRequests {}
    @MainActor @Suite("the discard of the changes", .serialized)
    struct Discards {}
    @MainActor @Suite("the push of an own request", .serialized)
    struct OwnPushes {}
    @MainActor @Suite("a PR that the search leaves out", .serialized)
    struct Drops: DropTests {}
    @MainActor @Suite("the details of a drop", .serialized)
    struct DropDetails: DropTests {}
    @MainActor @Suite("a PR that closed, merged or can't be found", .serialized)
    struct Gone: DropTests {}
    @MainActor @Suite("the look at the copy of a PR that went", .serialized)
    struct Looks: DropTests {}
    @MainActor @Suite("edits of a person and the fix commit", .serialized)
    struct Edits {}
    @MainActor @Suite("proposals from a round", .serialized)
    struct Proposals: DropTests {}
    @MainActor @Suite("the AI credit in commits and replies", .serialized)
    struct Credit {}
}

extension RequestRoundTests.Rounds {
    // A poll with new work starts a round: the session runs in the worktree of the PR with the
    // request flags and the sandbox of the clone, and reads the round folder with the input file
    // (the token and the items), the full diff, the mode and the rules, each with the round ID of
    // the token in its name. A fix ends with the commit of
    // the listed file on the branch, the "Fixed by" reply and the resolve; the item is handled,
    // and the next poll starts no round on it again by itself.
    @Test func aRoundStartsTheSessionWithTheSandboxInTheWorktree() async throws {
        let f = try await RequestFixture()
        let worked = Recorder<LogTask>()
        f.rounds.log = .joining(f.events, worked: worked)
        let round = try await f.poll()
        await f.sessionWorks()
        let start = try #require(f.start)
        #expect(start.directory == f.worktree + "/")
        let clone = f.repos.layout.clone(f.pr.repo).plainPath
        let files = try f.files()
        let inputFile = files.input
        let paths = SessionPaths(
            clone: clone, worktree: f.worktree, inputFolder: f.input,
            reviews: f.repos.layout.folder.plainPath, home: f.home.plainPath)
        let settings = try #require(RequestSandbox.settings(paths))
        #expect(
            start.args
                == PRSessionArgs.request(
                    name: RequestFixture.name, model: .standard,
                    inputFolder: URL(filePath: f.input, directoryHint: .isDirectory),
                    skills: f.skills, settings: settings,
                    prompt: PRSessionArgs.requestPrompt(inputFile)))
        #expect(start.args.contains("Bash") && start.args.contains("--restricted"))
        let id = files.id
        let prompt = "/bifrost-resolve-comments bifrost-input=\(f.input)/input-\(id).json"
        #expect(start.args.last == prompt)
        #expect(
            f.inputNames
                == [
                    "input-\(id).json", "full-\(id).diff", "mode-\(id).md", "rules-\(id).md",
                    "access-\(id).json",
                ])
        #expect(try String(contentsOf: files.file("mode", "md"), encoding: .utf8) == "The mode.\n")
        let input = try f.inputFile()
        let round1 = try #require(f.store.state.prs[f.pr]?.round)
        #expect(round1.kind == .request && round1.headSHA == f.head)
        #expect(input["round"] == .text(round1.token))
        #expect(round1.items == [try f.node("PRRT_1"): RequestFixture.threadTime])
        let items = try #require(input["items"]?.array?.compactMap { $0.object })
        #expect(items.map { $0["id"] } == ["PRRT_1"])
        #expect(items.first?["comments"]?.array?.first?.object?["trusted"] == true)
        #expect(f.store.state.prs[f.pr]?.requestSession?.name == RequestFixture.name)
        // The session fixes the file and lists it.
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]],
                commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                checks: "passed"))
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil && state.outbox == nil)
        #expect(worked.values == [.sendingFix(f.pr), .round(.request, f.pr)])
        let fix = try await f.branch()
        let item = try f.node("PRRT_1")
        #expect(fix != f.head)
        #expect(
            f.writes == [
                .replyToThread(thread: item, body: "Fixed by \(fix.short)"), .resolveThread(item),
            ])
        #expect(state.handled[item] != nil && state.held.isEmpty)
        let fixed = try String(contentsOfFile: f.worktree + "/src/a.swift", encoding: .utf8)
        #expect(fixed == "fixed\n")
        #expect(f.notices.values.isEmpty && f.polls.values.count == 1)
        f.rounds.afterPoll(f.answer)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }

    // A check that a closed folder stopped never stops a good fix, but the row says so, with the
    // folder that Claude Code's own record of the session shows. The next round of the PR hears of
    // that folder before it runs anything, and a round with nothing to say clears the row.
    @Test func aCheckThatCouldNotRunGoesOnTheRow() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let files = try f.files()
        #expect(try f.accessFile()["refusedBefore"] == [])
        let refused = "cat: \(f.home.plainPath)/.foo/a: Operation not permitted"
        try f.writeRecord([
            ["type": "user", "message": ["content": .string("input-\(files.id).json")]],
            [
                "type": "user",
                "message": ["content": [["type": "tool_result", "content": .string(refused)]]],
            ],
        ])
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        var fields = try #require(
            try JSONDecoder().decode(
                JSONValue.self,
                from: f.result(
                    [["id": "PRRT_1", "outcome": "fixed"]],
                    commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                    checks: "blocked")
            ).object)
        fields["couldNotRun"] = [
            ["check": "make test", "path": .string(f.home.plainPath + "/.foo/a")]
        ]
        try await f.endTurn(result: ReviewData.json(.object(fields)))
        await ended(round)
        #expect(try await f.branch() != f.head)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        let note = try #require(f.store.state.prs[f.pr]?.checksNote)
        #expect(note.refused == [RefusedPlace(f.home.plainPath + "/.foo", .closed)])
        #expect(
            note.tip == "\"make test\" couldn't run, as ~/.foo is closed to the agent. You can "
                + "open a folder in Settings > Pull requests.")
        let row = try #require(Rows.mine(f.answer, f.store.state).first)
        #expect(row.checks == RowLabel(text: "Checks incomplete", tone: .amber, tip: note.tip))
        try await f.followBranch()
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        #expect(try f.accessFile()["refusedBefore"] == ["~/.foo"])
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_2", "outcome": "no-action"]], head: try await f.branch()))
        await ended(second)
        // The row says nothing now, and the round after this one still hears of the folder.
        #expect(
            f.store.state.prs[f.pr]?.checksNote == ChecksNote(tip: nil, refused: note.refused))
        #expect(try #require(Rows.mine(f.answer, f.store.state).first).checks == nil)
        // A folder that the user adds counts from the next turn on.
        f.rounds.apply(ReviewsConfig(folders: ["~/.foo"]))
        #expect(f.rounds.sessions.addedFolders == ["~/.foo"])
        // Other settings give the PR a new session, and the list starts again with it, also for a
        // place that's still closed: only a folder inside it is open now.
        try FileManager.default.createDirectory(
            atPath: f.home.plainPath + "/.foo/bin", withIntermediateDirectories: true)
        f.rounds.apply(ReviewsConfig(folders: ["~/.foo/bin"]))
        _ = try await f.newThreads(["PRRT_1", "PRRT_2", "PRRT_3"])
        #expect(f.store.state.prs[f.pr]?.checksNote?.refused == note.refused)
        await waitUntil { f.bgRuns.count == 2 }
        #expect(f.store.state.prs[f.pr]?.checksNote == nil)
        await f.end()
    }

    // A held fix keeps what the agent reported of its checks, as reported. It waits the same way
    // whatever that is.
    @Test(arguments: ["passed", "failed", "blocked", "none"])
    func aHeldFixKeepsWhatTheAgentReported(checks: String) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write(RequestFixture.workflow, "on: push\n")
        try await f.endTurn(
            result: f.result(
                [
                    RequestFixture.proposal(
                        "PRRT_1", "change", RequestFixture.change([RequestFixture.workflow]))
                ], checks: checks))
        await ended(round)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        let question = try #require(f.store.state.prs[f.pr]?.questions[try f.node("PRRT_1")])
        #expect(question.checks == ChecksState(rawValue: checks) && question.checks != nil)
        if case .change = question.ask {} else { Issue.record("The fix isn't held.") }
        await f.end()
    }

    // A reply that may hold a token waits for the user as a held reply, and nothing is posted.
    @Test func aReplyThatMayHoldATokenWaits() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let reply = "It's set to ghp_" + String(repeating: "a", count: 36) + "."
        try await f.endTurn(
            result: f.result([["id": "PRRT_1", "outcome": "no-fix", "reply": .string(reply)]]))
        await ended(round)
        #expect(f.writes.isEmpty)
        let question = try #require(f.store.state.prs[f.pr]?.questions[try f.node("PRRT_1")])
        #expect(question.ask == .reply(reply))
        #expect(question.line == "Check this before it's posted, as it may contain a token.")
        #expect(question.mayHold == .token && question.checks == nil)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(ProposalRules.applicable(state) { _ in true }.isEmpty)
        await f.end()
    }

    // A fix that adds a line with a token, or a path of the home, waits as a held change that both
    // of its comments share: nothing reaches the branch, and the reply that's fine still goes.
    @Test(arguments: [false, true])
    func aFixThatMayHoldATokenWaits(inMessage: Bool) async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2", "PRRT_3"])
        let round = try await f.poll()
        await f.sessionWorks()
        let secret = "ghp_" + String(repeating: "a", count: 36)
        try (inMessage ? "fixed\n" : "let a = \"\(secret)\"\n").write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let message = "fix: use the new name" + (inMessage ? "\n\nIt was \(secret)." : "")
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"], ["id": "PRRT_2", "outcome": "fixed"],
                    ["id": "PRRT_3", "outcome": "no-fix", "reply": "It's fine as it is."],
                ],
                commit: ["message": .string(message), "paths": ["src/a.swift"]], checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == f.head)
        let state = try #require(f.store.state.prs[f.pr])
        guard case .change(let change)? = state.questions[try f.node("PRRT_1")]?.ask,
            case .change(let shared)? = state.questions[try f.node("PRRT_2")]?.ask
        else {
            Issue.record("The fix isn't held.")
            return await f.end()
        }
        #expect(change.commit == shared.commit && change.paths == ["src/a.swift"])
        for item in ["PRRT_1", "PRRT_2"] {
            let question = state.questions[try f.node(item)]
            #expect(question?.mayHold == .token && question?.checks == .passed)
        }
        #expect(ProposalRules.applicable(state) { _ in true }.isEmpty)
        #expect(state.heldCommits == [change.commit])
        let reply = GitHubWrite.replyToThread(
            thread: try f.node("PRRT_3"), body: "It's fine as it is.")
        let fixed = try f.node("PRRT_1")
        #expect(f.writes.first == reply && !f.writes.contains(.resolveThread(fixed)))
        await f.end()
    }

    // A fix whose lines Bifrost can't read isn't sent, as nobody can say what's in it.
    @Test func aFixThatCannotBeReadIsNotPushed() async throws {
        let runner = LongDiffRunner()
        let f = try await RequestFixture(runner: runner)
        let round = try await f.poll()
        await f.sessionWorks()
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        runner.arm()
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]],
                commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == ProposalTexts.heldNotKept(ProposalTexts.eventLogDetails))
        #expect(state.held.contains(try f.node("PRRT_1")))
        await f.end()
    }

    // Two questions of one round give one notification. Each question has the place of its item
    // and the quote of the request, and the row needs the user. A later poll notifies nothing
    // more and starts no round while the questions wait.
    @Test func needsYouNotifiesOncePerRound() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let round = try await f.poll()
        await f.sessionWorks()
        try await f.endTurn(
            result: f.result([
                ["id": "PRRT_1", "outcome": "needs-you", "question": "Rename it or keep it?"],
                ["id": "PRRT_2", "outcome": "needs-you", "question": "Is the limit 10?"],
            ]))
        await ended(round)
        #expect(f.notices.values == [.needsYou(f.pr, questions: 2)])
        let question = try #require(f.store.state.prs[f.pr]?.questions[try f.node("PRRT_1")])
        #expect(question.text == "Rename it or keep it?" && question.place == "src/a.swift line 12")
        #expect(question.author == "user-b" && question.body == "Fix this.")
        #expect(question.kind == .thread)
        #expect(question.url?.absoluteString == "https://github.com/Owner-A/Repo-A/pull/7#PRRT_1")
        #expect(question.seenUntil == RequestFixture.threadTime && question.answer == nil)
        let rows = Rows.mine(f.answer, f.store.state)
        #expect(rows.first?.mineState?.claude == .proposals(proposals: 0, questions: 2))
        f.rounds.afterPoll(f.answer)
        #expect(f.store.state.queue.isEmpty)
        #expect(f.notices.values.count == 1)
        // The session stays, so the user can read its chat.
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        await f.end()
    }

    // The round checks the bytes of the result that ended the turn. A session that writes
    // another text into its result file after the end (here at the count of the changes of the
    // worktree) changes nothing: the question of the good result is saved.
    @Test func aResultWrittenAfterTheTurnEndChangesNothing() async throws {
        let runner = RewritingRunner()
        let f = try await RequestFixture(runner: runner)
        let round = try await f.poll()
        await f.sessionWorks()
        let resultFile = try f.files().result.path(percentEncoded: false)
        runner.arm(file: resultFile, text: "{ not json")
        try await f.endTurn(
            result: f.result([
                ["id": "PRRT_1", "outcome": "needs-you", "question": "Rename it or keep it?"]
            ]))
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        #expect(state.questions[try f.node("PRRT_1")]?.text == "Rename it or keep it?")
        let rewritten = try String(contentsOfFile: resultFile, encoding: .utf8)
        #expect(rewritten == "{ not json")
        await f.end()
    }

    // A session that works past 30 minutes gets a stop; the round posts nothing, holds its item
    // and sends no notification. The next poll starts no round on the held item.
    @Test func aRoundStopsAfter30MinutesAndPostsNothing() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let limit = f.deps.clock.now.offset + ReviewRounds.limit
        await waitUntil { f.deps.clock.nextDeadline?.offset == limit }
        f.deps.clock.advance(by: ReviewRounds.limit)
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == RoundFailure.timeout.message(for: .request))
        let item = try f.node("PRRT_1")
        #expect(state.round == nil && state.held == [item])
        #expect(f.writes.isEmpty && f.notices.values.isEmpty)
        f.rounds.afterPoll(f.answer)
        #expect(f.store.state.queue.isEmpty)
        await f.end()
    }

    // The file doesn't say who queued an entry, but the state does: a review and a Resolve now are
    // clicks, so they still go before an older round that Bifrost queued by itself.
    @Test func whatYouAskedForStillGoesFirstAfterARestart() async throws {
        let f = try await RequestFixture()
        let prs = try [21, 22, 23].map { try ReviewData.pr("Owner-A/Repo-A#\($0)") }
        await f.store.update { state in
            for pr in prs { state.prs[pr] = PRState() }
            state.prs[prs[1]]?.resolveNow = true
            state.queue = [
                QueueEntry(pr: prs[0], kind: .conflict, at: Rows.at(-30)),
                QueueEntry(pr: prs[1], kind: .conflict, at: Rows.at(-20)),
                QueueEntry(pr: prs[2], kind: .review, at: Rows.at(-10)),
            ]
        }
        try await f.restartFromFile()
        #expect(f.rounds.queue.waiting == [prs[1], prs[2], prs[0]])
        await f.end()
    }

    // A session that didn't start, and one that went away in its turn, each say what happened: the
    // user stopped neither. The Event log has one line for each.
    @Test func aFailedStartAndAVanishedSessionSayWhy() async throws {
        let f = try await RequestFixture()
        f.deps.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "No such model.") }
        await ended(try await f.poll())
        let why = StepReason(.claudeReported("No such model."))
        #expect(
            f.store.state.prs[f.pr]?.lastError
                == RoundFailure.startFailed(why).message(for: .request))
        let line = "The agent's work on the comments of \(f.pr.text) failed. \(why.log)"
        #expect(f.events.values == [line])
        await f.end()

        let g = try await RequestFixture()
        let round = try await g.poll()
        await g.sessionWorks()
        await g.deps.sessionGoes(RequestFixture.id)
        await ended(round)
        #expect(
            g.store.state.prs[g.pr]?.lastError
                == RoundFailure.sessionEnded.message(for: .request))
        #expect(
            g.events.values == [
                "The agent's work on the comments of \(g.pr.text) failed. The session went "
                    + "away before it finished."
            ])
        await g.end()
    }

    // The PR merges or closes while its round runs: the round stops, its session, worktree and
    // request fields go, and nothing is posted. A PR that is closed at the read starts no session.
    @Test func aClosedPRStopsTheRound() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        f.deps.stopEmptiesTheList()
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("MERGED"))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await ended(round)
        #expect(f.deps.calls.claudeRuns.contains(["stop", "abcdef12"]))
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil && state.requestSession == nil)
        #expect(state.held.isEmpty && state.questions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.writes.isEmpty && f.notices.values.isEmpty)
        await f.end()

        let g = try await RequestFixture()
        g.github.answers[RequestQueries.contextName] = .success(
            RequestFixture.context(head: g.head, state: "MERGED"))
        await ended(try g.poll())
        #expect(g.start == nil)
        #expect(g.store.state.prs[g.pr]?.round == nil && g.store.state.prs[g.pr]?.lastError == nil)
        await g.end()
    }

    // With "Address comments on my PRs automatically" off, a poll with new work starts no round;
    // Address now still starts one, and its start spends the click.
    @Test func theSettingOffStartsNoRoundButHandleNowDoes() async throws {
        var config = ReviewsConfig()
        config.autoFix = false
        let f = try await RequestFixture(config: config)
        f.rounds.afterPoll(f.answer)
        #expect(f.store.state.queue.isEmpty)
        await f.rounds.handle(f.pr, copilot: false)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        #expect(try f.inputFile()["items"]?.array?.first?.object?["id"] == "PRRT_1")
        #expect(f.store.state.prs[f.pr]?.handleOlder == false)
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.handled[try f.node("PRRT_1")] != nil)
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // The take-over of an Electron state with the setting on: the consent waits for the confirm
    // in this app, so a trusted comment after the Electron start of new work starts no round.
    // After the confirm, a trusted reply from before it starts no round on the item that the
    // take-over held (PRRT_1) or on the item that the Electron app handled (PRRT_2). Address now
    // still starts one.
    @Test func theTakeOverStartsNoAutomaticRound() async throws {
        let (pr, held, handled) = (
            try ReviewData.pr(), try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2")
        )
        // The Electron round read the PR, and replied to PRRT_2, one hour ago.
        let read = Rows.at(-60)
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"]) { state in
            state.autoFixConsent = nil
            var prState = PRState()
            prState.round = ActiveRound(
                phase: .running, startedAt: read, at: read, kind: .request,
                items: [held: RequestFixture.threadTime])
            prState.checkedAt = read
            prState.handled[handled] = Handled(at: read, lastReplyAt: read)
            state.prs[pr] = prState
            state.takeOver(now: Rows.at(-10))
        }
        #expect(f.config.autoFix && f.store.state.autoFixConsent == false)
        #expect(RequestFixture.threadTime > Rows.at(-24 * 60))
        #expect(f.store.state.prs[f.pr]?.held == [held])
        f.rounds.afterPoll(f.answer)
        #expect(f.store.state.queue.isEmpty)
        // A member replied on both threads after the Electron read and before the take-over.
        let member = RequestFixture.member
        let replied = Rows.answer(mine: [
            try Rows.pull(
                "Owner-A/Repo-A#7", author: Rows.viewer,
                threads: try ["PRRT_1", "PRRT_2"].map {
                    let reply = try Rows.comment($0 + "r", by: member, at: Rows.at(-30))
                    return try Rows.thread(
                        $0, by: member, at: RequestFixture.threadTime, replies: [reply])
                })
        ])
        await f.store.update { $0.consentToAutoFix(now: Rows.at(-5)) }
        #expect(f.store.state.allowsAutoFix(f.config.autoFix))
        f.rounds.afterPoll(replied)
        #expect(f.store.state.queue.isEmpty)
        #expect(f.start == nil)
        // Address now takes the held item. The full read shows no newer comment on PRRT_2, so it
        // stays handled.
        await f.rounds.handle(f.pr, copilot: false)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        let items = try f.inputFile()["items"]?.array?.compactMap { $0.object?["id"] }
        #expect(items == ["PRRT_1"])
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // The take-over of a PR with no round and no queue entry, where the Electron app kept a
    // Address now and a Address Copilot comments click (after a failed read), a held item (PRRT_1),
    // an answered question (PRRT_2) and an old item (PRRT_3). The clicks go and the answered
    // question is held, so after the confirm a poll starts no round. A click after the confirm
    // still takes them all, with the answer.
    @Test func anImportedClickOrAnswerStartsNoRoundAfterTheConfirm() async throws {
        let (pr, held, asked) = (
            try ReviewData.pr(), try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2")
        )
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2", "PRRT_3"]) { state in
            state.autoFixConsent = nil
            var prState = PRState()
            prState.handleOlder = true
            prState.handleCopilot = true
            prState.held = [held]
            prState.checkedAt = Rows.at(-60)
            prState.questions[asked] = Question(
                text: "Rename it?", place: "src/a.swift line 12", at: Rows.at(-60),
                answer: "Rename it.", seenUntil: RequestFixture.threadTime)
            state.prs[pr] = prState
            state.takeOver(now: Rows.at(-10))
        }
        let taken = try #require(f.store.state.prs[f.pr])
        #expect(!taken.handleOlder && !taken.handleCopilot && taken.held == [held, asked])
        await f.store.update { $0.consentToAutoFix(now: Rows.at(-5)) }
        #expect(f.store.state.allowsAutoFix(f.config.autoFix))
        f.rounds.afterPoll(f.answer)
        #expect(f.store.state.queue.isEmpty)
        #expect(f.start == nil)
        await f.rounds.handle(f.pr, copilot: false)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        let items = try #require(try f.inputFile()["items"]?.array?.compactMap { $0.object })
        #expect(items.map { $0["id"] } == ["PRRT_1", "PRRT_2", "PRRT_3"])
        #expect(items[1]["answer"] == "Rename it.")
        try await f.endTurn(
            result: f.result(
                ["PRRT_1", "PRRT_2", "PRRT_3"].map { id -> JSONValue in
                    ["id": .string(id), "outcome": "no-action"]
                }))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.held.isEmpty == true && f.writes.isEmpty)
        await f.end()
    }

    // An answer starts one round also with the automatic rounds off: the input has the question
    // and the answer. An item that the user handles is handled with no round, and a bad answer
    // changes nothing.
    @Test func anAnswerStartsOneRound() async throws {
        var config = ReviewsConfig()
        config.autoFix = false
        let (pr, first, second) = (
            try ReviewData.pr(), try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2")
        )
        let f = try await RequestFixture(config: config, threads: ["PRRT_1", "PRRT_2"]) { state in
            var prState = PRState()
            for item in [first, second] {
                prState.questions[item] = Question(
                    text: "Rename it?", place: "src/a.swift line 12", at: Rows.at(-60),
                    seenUntil: RequestFixture.threadTime)
            }
            state.prs[pr] = prState
        }
        #expect(await f.rounds.answerQuestions(f.pr, [first: .text("  ")]) == false)
        let unknown = try f.node("PRRT_9")
        #expect(await f.rounds.answerQuestions(f.pr, [unknown: .handleMyself]) == false)
        #expect(f.store.state.queue.isEmpty)
        let answered = await f.rounds.answerQuestions(
            f.pr, [first: .text(" Rename it. "), second: .handleMyself])
        #expect(answered)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        let items = try #require(try f.inputFile()["items"]?.array?.compactMap { $0.object })
        #expect(items.map { $0["id"] } == ["PRRT_1"])
        #expect(items.first?["question"] == "Rename it?" && items.first?["answer"] == "Rename it.")
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.handled[second]?.lastReplyAt == RequestFixture.threadTime)
        #expect(state.questions[second] == nil)
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty == true)
        #expect(f.notices.values.isEmpty)
        await f.end()
    }
}

extension RequestRoundTests.Reads {
    // A Fixed item that names an earlier commit needs a commit of the PR: after the merge base
    // and in the head of the round. The merge base and a commit that the clone does not have
    // refuse the result: the round holds its item and writes nothing. The head passes: the
    // earlier commit already holds the fix, so the round makes no commit and pushes nothing, and
    // its writes reply "Fixed by" that commit and resolve the thread, so the item is handled.
    @Test(arguments: ["base", "unknown", "head"])
    func aByCommitMustBeInThePR(_ by: String) async throws {
        let refused = RoundFailure.badResult(
            ResultRefusal("a by commit that is not in the pull request")
        ).message(for: .request)
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let base = try #require(f.store.state.prs[f.pr]?.round?.baseSHA)
        let commit = [
            "base": base.hex, "unknown": String(repeating: "e", count: 40), "head": f.head.hex,
        ][by]
        try await f.endTurn(
            result: f.result([["id": "PRRT_1", "outcome": "fixed", "by": .text(commit)]]))
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        let item = try f.node("PRRT_1")
        #expect(state.round == nil && state.outbox == nil && f.notices.values.isEmpty)
        // The branch on GitHub (feat of the local source) stays at the head: nothing is pushed.
        #expect(try await f.branch() == f.head)
        if by == "head" {
            #expect(state.lastError == nil && state.held.isEmpty && state.handled[item] != nil)
            #expect(
                f.writes == [
                    .replyToThread(thread: item, body: "Fixed by \(f.head.short)"),
                    .resolveThread(item),
                ])
        } else {
            #expect(state.lastError == refused)
            #expect(state.held == [item] && state.handled[item] == nil)
            #expect(f.writes.isEmpty)
        }
        await f.end()
    }

    // A cut full read with work fails before the session: the round holds each item that it
    // wants, also past the 30 of one round, and spends the click.
    @Test func aCutReadHoldsEachWantedItem() async throws {
        var config = ReviewsConfig()
        config.autoFix = false
        let ids = (1...31).map { "PRRT_\($0)" }
        let f = try await RequestFixture(config: config, threads: ids)
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(ids, cut: true))
        await f.rounds.handle(f.pr, copilot: false)
        let queued = try #require(f.rounds.queue.task(of: f.pr))
        await ended(queued)
        #expect(f.start == nil && f.writes.isEmpty && f.notices.values.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == RoundFailure.tooManyComments.message(for: .request))
        let wanted = Set(try ids.map(f.node))
        #expect(state.held.count == 31 && Set(state.held) == wanted)
        #expect(!state.handleOlder && state.round == nil && state.checkedAt != nil)
        await f.end()
    }

    // A full read that fails holds no item, so the next poll would queue the round again. The
    // poll waits WorkRule.readRetry instead: a read that keeps failing costs one read in each
    // wait, and a short error gives one good round after the wait.
    @Test func aFailedReadQueuesNoRoundUntilTheWaitEnds() async throws {
        let f = try await RequestFixture()
        f.github.answers[RequestQueries.contextName] = .failure(.unknownOutcome("Bad gateway"))
        await ended(try f.poll())
        let error = RoundFailure.readFailed(.unknownOutcome("Bad gateway"))
        #expect(f.store.state.prs[f.pr]?.lastError == error.message(for: .request))
        // The polls in the wait queue nothing and read nothing.
        f.rounds.afterPoll(f.answer)
        try await f.clock.sleep(for: WorkRule.readRetry - .seconds(1))
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        #expect(f.reads == 1)

        // After the wait, GitHub answers again: the next poll gives one good round.
        f.github.answers[RequestQueries.contextName] = .success(
            RequestFixture.context(head: f.head))
        try await f.clock.sleep(for: .seconds(1))
        _ = try await f.poll()
        await waitUntil { f.store.state.prs[f.pr]?.checkedAt != nil }
        #expect(f.reads == 2)
        await f.end()
    }

    // A failure that the same again can't get past starts no round by itself, however long ago it
    // was. A click still does.
    @Test func aRoundThatCantWorkYetWaitsForAClick() async throws {
        let f = try await RequestFixture()
        f.github.answers[RequestQueries.contextName] = .failure(.notLoggedIn)
        await ended(try f.poll())
        #expect(f.store.state.prs[f.pr]?.next == .afterChange && f.reads == 1)
        try await f.clock.sleep(for: WorkRule.readRetry + .seconds(1))
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.store.state.queue.isEmpty)
        await f.rounds.handle(f.pr, copilot: false)
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.reads == 2)
        await f.end()
    }

    // An early failure only counts until the next round ends, well or not. A later failure that
    // waits for a change would otherwise hold back new comments for it.
    @Test(arguments: [false, true])
    func theNextRoundForgetsAnEarlyFailure(_ endsWell: Bool) async throws {
        let f = try await RequestFixture()
        let good = f.github.answers[RequestQueries.contextName]
        f.github.answers[RequestQueries.contextName] = .failure(.notLoggedIn)
        await ended(try f.poll())
        #expect(f.rounds.earlyFailures[f.pr] != nil)
        f.github.answers[RequestQueries.contextName] = good
        await f.rounds.handle(f.pr, copilot: false)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        if endsWell {
            try await f.endTurn(
                result: f.result([["id": "PRRT_1", "outcome": "no-fix", "reply": "It's needed."]]))
        } else {
            await f.deps.sessionGoes(RequestFixture.id)
        }
        await ended(round)
        #expect((f.store.state.prs[f.pr]?.lastError == nil) == endsWell)
        #expect(f.rounds.earlyFailures[f.pr] == nil)
        await f.end()
    }

    // The agent says that its own checks failed, so nothing asks it to write the file again, where
    // it could change that one word, and nothing goes.
    @Test func aFixWithFailedChecksGetsNoCorrection() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try await f.endTurnRefused(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]],
                commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                checks: "failed"))
        await ended(round)
        #expect(f.prompts.sends.isEmpty && f.writes.isEmpty)
        #expect(try await f.branch() == f.head)
        #expect(f.store.state.prs[f.pr]?.lastError?.contains("a commit with failed checks") == true)
        await f.end()
    }

    // A PR of another author fails at the full read: no session starts, and the round holds no
    // item, because it chose none.
    @Test func aPRThatIsNotYoursFails() async throws {
        let f = try await RequestFixture()
        f.github.answers[RequestQueries.contextName] = .success(
            RequestFixture.context(head: f.head, author: "user-b"))
        await ended(try f.poll())
        #expect(f.start == nil && f.writes.isEmpty && f.notices.values.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == RoundFailure.notYours.message(for: .request))
        #expect(state.held.isEmpty && state.round == nil)
        await f.end()
    }

    // Under --restricted a write to a settings, git or tool configuration file asks a person for
    // approval. The session row shows the prompt, and the round ends at once: the session stops,
    // the round holds its item, posts nothing and gives the reason, with no wait on a timer.
    @Test func anApprovalPromptStopsTheRound() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try "changed\n".write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        await f.show(.waiting, waitingFor: "permission")
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == RoundFailure.blocked.message(for: .request))
        let item = try f.node("PRRT_1")
        #expect(state.round == nil && state.held == [item])
        #expect(f.writes.isEmpty && f.notices.values.isEmpty)
        // With no result, nothing says who changed the file, so it stays.
        let file = try String(contentsOfFile: f.worktree + "/src/a.swift", encoding: .utf8)
        #expect(file == "changed\n")
        await f.end()
    }

    // A round that was posting when Bifrost quit sends the rest of its writes at the next start:
    // only the writes that are not done. Then the round ends, and its item is handled.
    @Test func aPostingRoundSendsTheRestOfItsWritesAtStart() async throws {
        let (pr, item, head) = (
            try ReviewData.pr(), try ReviewData.node("PRRT_1"), try ReviewData.commit()
        )
        let sent = try #require(NodeID("PRRC_SENT"))
        let f = try await RequestFixture { state in
            var prState = PRState()
            prState.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30), headSHA: head,
                baseSHA: head, kind: .request, items: [item: RequestFixture.threadTime])
            prState.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
                seen: [item: RequestFixture.threadTime],
                posts: [
                    OutboxPost(
                        id: "reply:PRRT_1", state: .done,
                        write: .reply(item: item, text: "We keep it.", by: nil, comment: sent)),
                    OutboxPost(id: "resolve:PRRT_1", state: .todo, write: .resolve(item: item)),
                    OutboxPost(id: "rerequest", state: .todo, write: .rerequest(logins: nil)),
                ])
            state.prs[pr] = prState
        }
        await waitUntil { f.store.state.prs[f.pr]?.round == nil }
        #expect(f.writes == [.resolveThread(item)])
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.outbox == nil && state.lastError == nil && state.handled[item] != nil)
        #expect(f.store.state.posted.map(\.id) == [sent])
        #expect(f.start == nil)
        await f.end()
    }

    // The writes of an earlier round that Try again sends first: Stop session, a drop of the PR
    // and Remove all clones do not cancel them. Each write goes, and then the round stops with no
    // session, as the halt asks.
    @Test(arguments: ["stop", "drop", "remove"])
    func aHaltWaitsForTheWritesOfAnEarlierRound(_ halt: String) async throws {
        let (pr, head) = (try ReviewData.pr(), try ReviewData.commit())
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
            seen: [first: RequestFixture.threadTime, second: RequestFixture.threadTime],
            posts: [
                try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1"),
                try Posts.reply("PRRT_2", "No change needed."), try Posts.resolve("PRRT_2"),
            ])
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"]) { state in
            var prState = PRState()
            prState.outbox = outbox
            prState.lastError = "GitHub stopped after 0 of 4 updates."
            state.prs[pr] = prState
        }
        let (rounds, removal) = (f.rounds, Recorder<Task<String?, Never>>())
        f.github.onWrite = { write in
            guard case .replyToThread(first, _) = write else { return }
            switch halt {
            case "stop": await rounds.stopSession(pr)
            case "drop":
                // Only the read of the drop sees the merge; the checks of the writes see it open.
                f.github.queued[RequestQueries.stateName] = [
                    .success(WritesData.lifecycle("MERGED"))
                ]
                rounds.afterPoll(Rows.answer(mine: []))
            default: removal.record(Task { await rounds.removeAll { nil } })
            }
        }
        await f.rounds.tryAgain(f.pr)
        let queued = try #require(f.rounds.queue.task(of: f.pr))
        await ended(queued)
        for task in removal.values { #expect(await ended(task) == nil) }
        #expect(
            f.writes == [
                .replyToThread(thread: first, body: "We keep it."), .resolveThread(first),
                .replyToThread(thread: second, body: "No change needed."), .resolveThread(second),
            ])
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.outbox == nil && f.start == nil)
        // After a Stop session the row says that the earlier updates went and Claude did not
        // start, not that nothing was posted.
        if halt == "stop" {
            #expect(
                state.lastError
                    == "You stopped this after Bifrost sent the rest of the earlier updates, so "
                    + "the agent didn't start. Choose Try again to start over.")
            #expect(state.lastError?.contains("posted nothing") == false)
        }
        f.github.onWrite = nil
        await f.end()
    }

    // Don't send the rest drops a kept outbox with a click: the item whose writes went is
    // handled, the other item waits in held, the reason of the stop clears, and nothing goes to
    // GitHub.
    @Test func dontSendTheRestDropsAKeptOutbox() async throws {
        let (pr, head) = (try ReviewData.pr(), try ReviewData.commit())
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
            seen: [first: RequestFixture.threadTime, second: RequestFixture.threadTime],
            posts: [
                try Posts.reply("PRRT_1", "We keep it.", .done), try Posts.resolve("PRRT_1", .done),
                try Posts.reply("PRRT_2", "No change needed.", .sending),
                try Posts.resolve("PRRT_2"), Posts.rerequest(),
            ])
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"]) { state in
            var prState = PRState()
            prState.outbox = outbox
            prState.lastError = "GitHub stopped after 2 of 5 updates."
            state.prs[pr] = prState
        }
        await f.rounds.dropOutbox(f.pr, click: UserClick())
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.outbox == nil && state.lastError == nil)
        #expect(state.handled[first] != nil && state.held == [second])
        #expect(f.writes.isEmpty && f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }

    // A round whose session ran when Bifrost quit waits for the end of that session after the
    // next start, and checks its result against the saved items and token.
    @Test func aRunningRoundGoesOnAfterARestart() async throws {
        let f = try await RequestFixture()
        _ = try await f.poll()
        await f.sessionWorks()
        try await f.restart()
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.handled[try f.node("PRRT_1")] != nil)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(f.deps.calls.claudeRuns.filter { $0.first == "--bg" }.count == 1)
        await f.end()
    }
}

extension RequestRoundTests.Session {
    // MARK: - The one session of the PR

    // Two rounds of a PR use one session: the first round starts it, and the second round types
    // its prompt into it, with no claude run. The second round reads its own files, with its own
    // round ID in their names, and the files of the first round are gone.
    @Test func twoRoundsUseOneSession() async throws {
        let f = try await RequestFixture()
        let first = try await f.poll()
        await f.sessionWorks()
        let one = try f.files()
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(first)
        #expect(f.store.state.prs[f.pr]?.handled[try f.node("PRRT_1")] != nil)
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        let two = try f.files()
        #expect(two.id != one.id)
        let prompt = PRSessionArgs.requestPrompt(two.input)
        #expect(f.prompts.sends == [.init(session: RequestFixture.id, text: prompt)])
        #expect(f.bgRuns.count == 1)
        let id = two.id
        #expect(
            f.inputNames
                == [
                    "input-\(id).json", "full-\(id).diff", "mode-\(id).md", "rules-\(id).md",
                    "access-\(id).json",
                ])
        #expect(try f.inputFile()["items"]?.array?.compactMap { $0.object?["id"] } == ["PRRT_2"])
        #expect(f.store.state.prs[f.pr]?.requestSession?.rounds == 2)
        try await f.endTurn(result: f.result([["id": "PRRT_2", "outcome": "no-action"]]))
        await ended(second)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.handled[try f.node("PRRT_2")] != nil && state.lastError == nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" || $0.first == "stop" })
        await f.end()
    }

    // A late result of the last round never ends the next round: it lands under the round ID of
    // the last round, so the next round waits for its own file.
    @Test func aResultFileOfTheLastRoundNeverEndsTheNextRound() async throws {
        let f = try await RequestFixture()
        let first = try await f.poll()
        await f.sessionWorks()
        let one = try f.files()
        let late = try f.result([["id": "PRRT_1", "outcome": "no-action"]])
        try await f.endTurn(result: late)
        await ended(first)
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        let two = try f.files()
        // The session writes the result of the last round again, and gets idle.
        try late.write(to: one.result)
        await f.show(.idle)
        // With no good result of its own, the turn waits for the settle time after work.
        let settle = f.deps.clock.now.offset + RoundEnd.settle
        await waitUntil { f.deps.clock.nextDeadline?.offset == settle }
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        try f.result([["id": "PRRT_2", "outcome": "no-action"]]).write(to: two.result)
        await ended(second)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.handled[try f.node("PRRT_2")] != nil && state.lastError == nil)
        await f.end()
    }

    // An answer in the Proposals panel goes into the session that asked: the next round types its
    // prompt into the same session, and its input holds the question and the answer.
    @Test func anAnswerGoesIntoTheSessionThatAsked() async throws {
        let f = try await RequestFixture()
        let first = try await f.poll()
        await f.sessionWorks()
        try await f.endTurn(
            result: f.result([
                ["id": "PRRT_1", "outcome": "needs-you", "question": "Rename it or keep it?"]
            ]))
        await ended(first)
        let item = try f.node("PRRT_1")
        #expect(await f.rounds.answerQuestions(f.pr, [item: .text("Rename it.")]))
        let second = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        #expect(
            f.prompts.sends
                == [
                    .init(
                        session: RequestFixture.id,
                        text: PRSessionArgs.requestPrompt(try f.files().input))
                ])
        #expect(f.bgRuns.count == 1)
        let items = try #require(try f.inputFile()["items"]?.array?.compactMap { $0.object })
        #expect(items.map { $0["id"] } == ["PRRT_1"])
        #expect(items.first?["question"] == "Rename it or keep it?")
        #expect(items.first?["answer"] == "Rename it.")
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(second)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.questions.isEmpty && state.handled[item] != nil)
        #expect(state.requestSession?.sessionID.text == RequestFixture.id)
        await f.end()
    }

    // A later round whose session stops to ask for approval ends at once as blocked, and the
    // round stops the session, as the reason says. The session stays the session of the PR, so
    // the next round can resume it with its history.
    @Test func aBlockedLaterTurnStopsTheSessionAndKeepsIt() async throws {
        let f = try await RequestFixture()
        let first = try await f.poll()
        await f.sessionWorks()
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(first)
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        await f.show(.waiting, waitingFor: "permission")
        await waitUntil {
            f.deps.calls.claudeRuns.contains(["stop", "abcdef12"])
                || f.store.state.prs[f.pr]?.round == nil
        }
        try #require(f.deps.calls.claudeRuns.contains(["stop", "abcdef12"]))
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(second)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == RoundFailure.blocked.message(for: .request))
        let item = try f.node("PRRT_2")
        #expect(state.round == nil && state.held == [item])
        #expect(state.requestSession?.sessionID.text == RequestFixture.id)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        await f.end()
    }

    // A later round waits while a person works in the session, and fails as busy after
    // busyWait: nothing is typed, the item waits in held, and the session stays. The worktree
    // keeps the work of the person from before the round, and the round folder gets no file of
    // the round.
    @Test func aBusySessionFailsTheRoundAndKeepsTheWorktree() async throws {
        let f = try await RequestFixture()
        let one = try await f.firstRound()
        await f.show(.busy)
        try f.personWorks()
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.roundWaits()
        f.deps.clock.advance(by: PRSessions.busyWait)
        await ended(second)
        let state = try #require(f.store.state.prs[f.pr])
        let item = try f.node("PRRT_2")
        #expect(state.lastError == RoundFailure.sessionBusy.message(for: .request))
        #expect(state.round == nil && state.held == [item])
        #expect(f.prompts.sends.isEmpty && f.bgRuns.count == 1)
        #expect(state.requestSession?.sessionID.text == RequestFixture.id)
        #expect(f.workOfThePersonStays)
        #expect(!f.inputNames.isEmpty && f.inputNames.allSatisfy { $0.contains(one.id) })
        await f.end()
    }

    // A later round waits while a person uses the session (it works, or it shows a box that the
    // person answers). Until the session is free, the round changes no file: the work of the
    // person stays, and the round folder gets no file of the round. When the row is idle with
    // no box, the safety net finds the changes that no round made (here with no own request
    // file): they stay, the round types nothing and holds its item, and the row needs the user
    // with the reason. Once the person undoes the changes, Address now starts the round, and
    // the round resets the worktree, writes its files and types its prompt.
    @Test(arguments: ["working", "box"])
    func theSafetyNetKeepsTheWorkOfThePersonAndStartsNoRound(_ use: String) async throws {
        let f = try await RequestFixture()
        let one = try await f.firstRound()
        if use == "box" {
            await f.show(.waiting, waitingFor: "permission")
        } else {
            await f.show(.busy)
        }
        try f.personWorks()
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.roundWaits()
        #expect(f.workOfThePersonStays)
        #expect(!f.inputNames.isEmpty && f.inputNames.allSatisfy { $0.contains(one.id) })
        #expect(f.prompts.sends.isEmpty)
        // The person is done: a box goes when the session works again, then the row is idle.
        if use == "box" { await f.show(.busy) }
        await f.show(.idle)
        // A cancel of the test (its time limit) stops the round too, so a round that wrongly
        // starts its turn cannot hold the test.
        await ended(second)
        let reason = RoundFailure.changesNotOnGitHub.message(for: .request)
        let state = try #require(f.store.state.prs[f.pr])
        let item = try f.node("PRRT_2")
        #expect(state.waitsForYou == reason && state.lastError == nil)
        #expect(state.waiting?.kind == .unpushedRequest)
        #expect(state.round == nil && state.held == [item])
        #expect(f.prompts.sends.isEmpty && f.writes.isEmpty)
        #expect(f.workOfThePersonStays)
        #expect(f.inputNames.allSatisfy { $0.contains(one.id) })
        let answer = try f.answer(threads: ["PRRT_1", "PRRT_2"])
        #expect(
            Rows.mine(answer, f.store.state).first?.mineState?.claude == .unpushedComments)
        // The reason keeps the files, so the row offers Discard these changes for them.
        #expect(state.waiting?.files == ["notes.txt", "src/a.swift"])
        #expect(Rows.mine(answer, f.store.state).first?.unsavedFiles == 2)
        // The person undoes the changes. Address now starts the round again.
        try RequestFixture.lineEleven("line eleven").write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: f.worktree + "/notes.txt")
        await f.rounds.handle(f.pr, copilot: false)
        let third = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        #expect(f.store.state.prs[f.pr]?.waitsForYou == nil)
        let two = try f.files()
        #expect(f.inputNames == f.names(of: two))
        try await f.endTurn(result: f.result([["id": "PRRT_2", "outcome": "no-action"]]))
        await ended(third)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A file that was saved while the round ran, and that its result doesn't list: the fix goes
    // without it, the file stays, and the next round stops and names it. After Discard changes the
    // round runs.
    @Test func aFileSavedDuringTheTurnStays() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let leftover = f.worktree + "/leftover.txt"
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try "left\n".write(toFile: leftover, atomically: false, encoding: .utf8)
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]],
                commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                checks: "passed"))
        await ended(round)
        let fix = try await f.branch()
        #expect(await f.sourceGit(["diff", "--name-only", f.head.hex, fix.hex]) == "src/a.swift")
        #expect(FileManager.default.fileExists(atPath: leftover))
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        await ended(try await f.newThreads(["PRRT_1", "PRRT_2"]))
        #expect(f.store.state.prs[f.pr]?.waiting?.files == ["leftover.txt"])
        #expect(f.prompts.sends.isEmpty && FileManager.default.fileExists(atPath: leftover))
        _ = await f.rounds.changesToDiscard(f.pr)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .discarded)
        #expect(!FileManager.default.fileExists(atPath: leftover))
        await f.rounds.handle(f.pr, copilot: false)
        let again = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        try await f.endTurn(result: f.result([["id": "PRRT_2", "outcome": "no-action"]]))
        await ended(again)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // Files that git ignores (here by the clone's own exclude file), saved while a round works: one
    // on its own, one in a folder that's ignored whole, and what the agent left there. They all
    // stay for the next round, in the same copy, and nothing asks about them.
    @Test func ignoredFilesOutliveTheRounds() async throws {
        let f = try await RequestFixture()
        let info = f.repos.clone(f.pr.repo) + ".git/info"
        let round = try await f.poll()
        await f.sessionWorks()
        try FileManager.default.createDirectory(atPath: info, withIntermediateDirectories: true)
        try ".env\nlocal/\nnode_modules/\n".write(
            toFile: info + "/exclude", atomically: false, encoding: .utf8)
        let files = [".env", "local/keys", "node_modules/a/index.js"]
        for file in files {
            let folder = ((f.worktree + "/" + file) as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(
                atPath: folder, withIntermediateDirectories: true)
            try f.write(file, "kept\n")
        }
        try f.write("src/a.swift", "fixed\n")
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]],
                commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                checks: "passed"))
        await ended(round)
        #expect(try await f.branch() != f.head)
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        try await f.endTurn(result: f.result([["id": "PRRT_2", "outcome": "no-action"]]))
        await ended(second)
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        for file in files {
            #expect(
                try String(contentsOfFile: f.worktree + "/" + file, encoding: .utf8) == "kept\n")
        }
        #expect(await f.repos.store.saved.list().isEmpty)
        await f.end()
    }

    // An Interrupt of the person at the send stops the round, and leaves the session and its
    // worktree as the person left it: the round holds its item, and it stops and resets nothing.
    @Test func anInterruptAtTheSendKeepsTheWorktree() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        f.prompts.refusals = [.cancelled]
        f.prompts.onSend = { try? f.personWorks() }
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await ended(second)
        let state = try #require(f.store.state.prs[f.pr])
        let item = try f.node("PRRT_2")
        #expect(state.lastError == RoundFailure.stopped.message(for: .request))
        #expect(state.round == nil && state.held == [item])
        #expect(f.prompts.sends.count == 1)
        #expect(f.workOfThePersonStays)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "stop" || $0.first == "rm" })
        #expect(state.requestSession?.sessionID.text == RequestFixture.id)
        await f.end()
    }

    // Stop session on a round that still waits for a busy session: the round stops with nothing
    // posted and holds its item. Its turn never started, so it resets nothing.
    @Test func stopSessionWhileTheRoundWaitsKeepsTheWorktree() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        await f.show(.busy)
        try f.personWorks()
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.roundWaits()
        let stop = Task { await f.rounds.stopSession(f.pr) }
        await ended(second)
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(stop)
        let state = try #require(f.store.state.prs[f.pr])
        let item = try f.node("PRRT_2")
        #expect(state.lastError == RoundFailure.stopped.message(for: .request))
        #expect(state.round == nil && state.held == [item])
        #expect(f.prompts.sends.isEmpty && f.writes.isEmpty)
        #expect(f.workOfThePersonStays)
        await f.end()
    }

    // A person can use the session after its turn. While the row works, the round does not reset
    // the worktree after the turn, also not after the fix commit, so the work of the person
    // stays. The next round resets the worktree after its wait.
    @Test(arguments: [false, true])
    func aSessionInUseAfterItsTurnKeepsTheWorktree(_ fix: Bool) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        // The person types into the session while Bifrost reads the PR after the turn.
        let notes = f.worktree + "/notes.txt"
        f.github.onRead = { _ in
            f.github.onRead = nil
            await f.show(.busy)
            try? "work\n".write(toFile: notes, atomically: false, encoding: .utf8)
        }
        if fix {
            try "fixed\n".write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try await f.endTurn(
                result: f.result(
                    [["id": "PRRT_1", "outcome": "fixed"]],
                    commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                    checks: "passed"))
        } else {
            try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        }
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil)
        #expect(state.handled[try f.node("PRRT_1")] != nil)
        #expect(FileManager.default.fileExists(atPath: notes))
        if fix { #expect(try await f.branch() != f.head) }
        await f.end()
    }
}

extension RequestRoundTests.OwnRequests {
    // MARK: - The own requests of the user

    // Between rounds, the person asks Claude in the session for a change. At the end of that turn
    // (the row worked and is idle again), Bifrost commits the listed path with the message of the
    // own request file, as one commit on the head, and pushes it once. The file goes, the row
    // needs nothing, the Event log says that the change went, and no reply goes to GitHub. A
    // later poll finds no file and pushes nothing more.
    @Test func aValidOwnRequestCommitsTheListedPathAndPushesOnce() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let notes = f.worktree + "/notes.txt"
        let callsBefore = f.github.calls.count
        try await f.personTurn {
            try RequestFixture.lineEleven("line eleven, renamed").write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try "not listed\n".write(toFile: notes, atomically: false, encoding: .utf8)
            try f.writeOwnRequest(paths: ["src/a.swift"], message: "refactor: rename line 11")
        }
        await f.ownEnded()
        // An own outbox reads the small head of the PR one time, and no page of threads.
        let reads = f.github.calls.dropFirst(callsBefore).compactMap { call -> String? in
            if case .read(let name) = call { name } else { nil }
        }
        #expect(reads == [HeadQueries.name])
        let pushed = try await f.branch()
        #expect(pushed != f.head)
        #expect(
            await f.sourceGit(["log", "-1", "--format=%P %s", pushed.hex])
                == "\(f.head.hex) refactor: rename line 11")
        #expect(
            await f.sourceGit(["diff", "--name-only", f.head.hex, pushed.hex]) == "src/a.swift")
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.outbox == nil && state.waitsForYou == nil && state.lastError == nil)
        #expect(!FileManager.default.fileExists(atPath: f.ownRequestFile))
        #expect(await f.worktreeHead() == pushed)
        // It's one of Bifrost's own from now on, so a rebase that takes it off the branch doesn't
        // make it look like work of yours.
        let placed = "refs/bifrost/placed/7/" + pushed.hex
        #expect(await f.cloneGit(["rev-parse", "--verify", "--quiet", placed]) == pushed.hex)
        #expect(f.writes.isEmpty && f.notices.values.isEmpty)
        #expect(
            f.events.values
                == [
                    "Reviews: Bifrost committed and pushed the change you asked for on "
                        + "Owner-A/Repo-A#7."
                ])
        f.rounds.afterPoll(f.answer)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        #expect(try await f.branch() == pushed)
        #expect(f.events.values.count == 1)
        // The change that the file does not list stays, so the next round asks the person.
        try #require(FileManager.default.fileExists(atPath: notes))
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await ended(second)
        #expect(
            f.store.state.prs[f.pr]?.waitsForYou
                == RoundFailure.changesNotOnGitHub.message(for: .request))
        #expect(FileManager.default.fileExists(atPath: notes) && f.prompts.sends.isEmpty)
        await f.end()
    }

    // An own request file that breaks one rule is refused whole: Bifrost makes no commit and
    // pushes nothing, the change stays in the worktree, the file goes, and the row needs the
    // user with the reason. Each case breaks one rule: a message that skips CI, a message with a
    // control character, a path that did not change, a path in the .git folder, a path two
    // times, a field that an own request does not have, and the head of another commit.
    @Test(arguments: ["skip", "control", "unchanged", "git", "twice", "field", "head"])
    func anOwnRequestThatBreaksARuleIsRefusedWhole(_ broken: String) async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        var (message, paths) = ("refactor: rename line 11", ["src/a.swift"])
        var (head, extra): (CommitID?, [String: JSONValue]) = (nil, [:])
        let refusal: String
        switch broken {
        case "skip":
            message = "refactor: rename line 11 [skip ci]"
            refusal = "the commit message asks to skip CI"
        case "control":
            message = "refactor: rename line 11\u{7}"
            refusal = "the commit message has a control character"
        case "unchanged":
            paths = ["src/a.swift", "src/b.swift"]
            refusal = "path 2 of the commit did not change"
        case "git":
            paths = [".git/config"]
            refusal = "path 1 of the commit is in a .git folder"
        case "twice":
            paths = ["src/a.swift", "src/a.swift"]
            refusal = "path 2 of the commit shows more than one time"
        case "field":
            extra = ["items": .array([])]
            refusal = "an unknown field"
        default:
            let other = try #require(CommitID(String(repeating: "e", count: 40)))
            head = other
            refusal = "the headSha field is not the commit of the pull request's copy"
        }
        let changed = RequestFixture.lineEleven("line eleven, renamed")
        try await f.personTurn {
            try changed.write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try f.writeOwnRequest(paths: paths, message: message, head: head, extra: extra)
        }
        await f.ownEnded()
        let reason = OwnRequestStop.badFile(ResultRefusal(refusal)).message
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.waitsForYou == reason && state.outbox == nil)
        #expect(try await f.branch() == f.head)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == changed)
        #expect(!FileManager.default.fileExists(atPath: f.ownRequestFile))
        #expect(f.events.values == [RequestFixture.ownStopLine(reason)])
        #expect(Rows.mine(f.answer, f.store.state).first?.mineState?.claude == .waitsForYou(reason))
        await f.end()
    }

    // Bifrost acts on an own request only when nobody uses the session: while the row works or
    // shows a box, a poll and the turns change nothing, and the file waits.
    @Test(arguments: ["working", "box"])
    func nothingHappensWhileTheSessionIsInUse(_ use: String) async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        if use == "box" {
            await f.show(.waiting, waitingFor: "permission")
        } else {
            await f.show(.busy)
        }
        try "changed\n".write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"])
        f.rounds.afterPoll(f.answer)
        f.rounds.checkOwnRequest(f.pr)
        #expect(f.rounds.ownRuns[f.pr] == nil)
        #expect(FileManager.default.fileExists(atPath: f.ownRequestFile))
        f.rounds.afterPoll(f.answer)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        #expect(try await f.branch() == f.head)
        #expect(f.store.state.prs[f.pr]?.outbox == nil)
        #expect(f.store.state.prs[f.pr]?.waitsForYou == nil)
        #expect(!f.events.values.contains { $0.contains("the change you asked for") })
        await f.end()
    }

    // A message that the person types while a round runs, here handled in the turn of the round
    // with its own request file: no poll acts on it while the round holds the session. At the end
    // of the turn nothing counts as a change of the round, so no reset removes the change. Bifrost
    // can't tell whether a person asked for it, so right after the round it commits the change and
    // waits. Address now leaves it there, and Try again pushes it.
    @Test func anOwnRequestFromTheTurnOfARoundWaitsForTheUser() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let changed = RequestFixture.lineEleven("line eleven, renamed")
        try changed.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"], message: "refactor: rename line 11")
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.ownRuns[f.pr] == nil)
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        await f.ownEnded()
        #expect(f.store.state.prs[f.pr]?.handled[try f.node("PRRT_1")] != nil)
        try await f.ownWaits()
        #expect(f.fileA == changed)
        // Bifrost can't tell whether a person asked for it, so the Event log says what it knows.
        let line =
            "Bifrost didn't push a change that the agent made while it worked on "
            + "Owner-A/Repo-A#7. \(OwnRequestStop.waits(nil))"
        #expect(f.events.values.count { $0 == line } == 1)
        await f.rounds.handle(f.pr, copilot: false)
        await ended(try #require(f.rounds.queue.task(of: f.pr)))
        try await f.ownWaits()
        await f.rounds.tryAgain(f.pr)
        await ended(try #require(f.rounds.queue.task(of: f.pr)))
        let pushed = try await f.branch()
        #expect(
            await f.sourceGit(["log", "-1", "--format=%P %s", pushed.hex])
                == "\(f.head.hex) refactor: rename line 11")
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.waitsForYou == nil && state.outbox == nil && state.lastError == nil)
        await f.end()
    }

    // Bifrost quits before it acts on a file that a turn left. The new start can't tell whose it
    // is, so the change waits, and it still waits after one more start.
    @Test func anOwnRequestFromBeforeARestartWaitsForTheUser() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try RequestFixture.lineEleven("line eleven, renamed").write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"])
        try await f.restart()
        f.rounds.afterPoll(f.answer)
        await f.ownEnded()
        try await f.ownWaits()
        try await f.restartFromFile()
        let answer = f.answer
        f.rounds.answer = { answer }
        f.rounds.afterPoll(answer)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        try await f.ownWaits()
        await f.rounds.tryAgain(f.pr)
        await ended(try #require(f.rounds.queue.task(of: f.pr)))
        #expect(try await f.branch() != f.head)
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.store.state.prs[f.pr]?.waiting == nil)
        await f.end()
    }

    // A token in the change or in its message stops the push, also when the user asked for the
    // change. The row and the Event log say what it may hold and never the token. Try again pushes
    // it as it is, and Don't send the rest puts the change back in the worktree.
    @Test(arguments: ["lines", "message"])
    func anOwnRequestThatMayHoldATokenWaits(_ place: String) async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let token = "ghp_" + String(repeating: "a", count: 36)
        let changed = RequestFixture.lineEleven(place == "lines" ? token : "line eleven, renamed")
        let message = "refactor: rename line 11" + (place == "message" ? "\n\n" + token : "")
        try await f.personTurn {
            try changed.write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try f.writeOwnRequest(paths: ["src/a.swift"], message: message)
        }
        await f.ownEnded()
        try await f.ownWaits(.token)
        #expect(f.events.values == [RequestFixture.ownStopLine(OwnRequestStop.waits(.token))])
        if place == "lines" {
            await f.rounds.dropOutbox(f.pr, click: UserClick())
            #expect(try await f.branch() == f.head)
            #expect(await f.worktreeHead() == f.head)
            #expect(await f.repos.store.changedPaths(f.pr) == ["src/a.swift"])
        } else {
            await f.rounds.tryAgain(f.pr)
            await ended(try #require(f.rounds.queue.task(of: f.pr)))
            #expect(try await f.branch() != f.head)
        }
        #expect(f.fileA == changed)
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.store.state.prs[f.pr]?.waiting == nil)
        await f.end()
    }

    // Stop session in the turn of a round: with no result, nothing says whose the changes are, so
    // they stay and don't go. With an own request file (a person may have asked for a change in the
    // turn), the change waits for the user after the round.
    @Test(arguments: [false, true])
    func stopSessionInATurnKeepsAChangeThatAPersonAskedFor(_ file: Bool) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let changed = RequestFixture.lineEleven("line eleven, renamed")
        try changed.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        if file { try f.writeOwnRequest(paths: ["src/a.swift"]) }
        let stop = Task { await f.rounds.stopSession(f.pr) }
        await ended(round)
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(stop)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == RoundFailure.stopped.message(for: .request))
        // The session no longer works.
        await f.show(.idle)
        if file {
            await f.ownEnded()
            try await f.ownWaits(error: RoundFailure.stopped.message(for: .request))
        }
        #expect(f.fileA == changed)
        #expect(try await f.branch() == f.head)
        await f.end()
    }
}

extension RequestRoundTests.Discards {
    // The person undoes the changes in the session after the safety net stopped the round, so
    // the files that the reason keeps are gone. A pick of Discard these changes then finds
    // nothing to discard: it says so, and the reason clears.
    @Test func aDiscardAfterTheChangesWentFindsNothing() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try await f.personTurn { try f.personWorks() }
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await ended(second)
        #expect(f.store.state.prs[f.pr]?.waiting?.files.count == 2)
        try await f.personTurn {
            try RequestFixture.lineEleven("line eleven").write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try FileManager.default.removeItem(atPath: f.worktree + "/notes.txt")
        }
        #expect(await f.rounds.changesToDiscard(f.pr) == .nothing)
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .notNow)
        await f.end()
    }

    // A file that git lists as changed right after it wrote it, here through a filter and in some
    // repositories by its old line endings. The discard put it back, so the reason goes.
    @Test func aFileThatGitListsAgainDoesntKeepTheReason() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let clone = f.repos.clone(f.pr.repo)
        try await f.repos.setup(["config", "filter.other.clean", "echo other"], in: clone)
        try FileManager.default.createDirectory(
            atPath: clone + ".git/info", withIntermediateDirectories: true)
        try "src/a.swift filter=other\n".write(
            toFile: clone + ".git/info/attributes", atomically: false, encoding: .utf8)
        try await f.personTurn { try f.personWorks() }
        await ended(try await f.newThreads(["PRRT_1", "PRRT_2"]))
        #expect(f.store.state.prs[f.pr]?.waiting?.files == ["notes.txt", "src/a.swift"])
        _ = await f.rounds.changesToDiscard(f.pr)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .discarded)
        #expect(!f.workOfThePersonStays && f.fileA != "person\n")
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        await f.end()
    }

    // The person commits and pushes the changes in a terminal after the safety net stopped the
    // round. The reason stays while the commit isn't the head GitHub has, and goes at the poll that
    // shows it.
    @Test func changesPushedByHandEndTheReason() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try await f.personTurn { try f.personWorks() }
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await ended(second)
        #expect(f.store.state.prs[f.pr]?.waiting?.files.count == 2)
        func poll(head: CommitID) async throws -> WaitsForYou? {
            var answer = f.answer
            answer.mine[0].headSHA = head.hex
            f.rounds.checkOwnRequests(answer)
            await ended(try #require(f.rounds.ownRuns[f.pr]))
            return f.store.state.prs[f.pr]?.waiting
        }
        #expect(try await poll(head: f.head) != nil)
        try await f.repos.setup(["add", "-A"], in: f.worktree)
        try await f.repos.setup(["commit", "-q", "-m", "by hand"], in: f.worktree)
        #expect(try await poll(head: f.head) != nil)
        let mine = try #require(await f.worktreeHead())
        #expect(try await poll(head: mine) == nil)
        await f.end()
    }

    // Discard these changes on a row that the safety net stopped: the files of the change go,
    // the reason clears, the Event log says so, and Address now starts the round. Before the
    // reason shows, and while a round runs, the discard does nothing.
    @Test func discardTheseChangesResetsTheCopyAndClearsTheReason() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try await f.personTurn { try f.personWorks() }
        #expect(await f.rounds.changesToDiscard(f.pr) == .notNow)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .notNow)
        #expect(f.workOfThePersonStays)
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await ended(second)
        #expect(f.store.state.prs[f.pr]?.waitsForYou != nil)
        #expect(await f.rounds.changesToDiscard(f.pr) == .files(["notes.txt", "src/a.swift"]))
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .discarded)
        #expect(f.fileA == RequestFixture.lineEleven("line eleven"))
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/notes.txt"))
        #expect(f.store.state.prs[f.pr]?.waitsForYou == nil)
        #expect(
            f.events.values.last
                == "Reviews: Bifrost discarded the changes in its copy of Owner-A/Repo-A#7.")
        await f.rounds.handle(f.pr, copilot: false)
        let third = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        try await f.endTurn(result: f.result([["id": "PRRT_2", "outcome": "no-action"]]))
        await ended(third)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A discard whose reset fails (a lock file in the admin folder) keeps the files of the
    // person and the reason of the row, and says so in the Event log. With the lock gone, the
    // same discard works.
    @Test func aFailedDiscardKeepsTheFilesAndTheReason() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try await f.personTurn { try f.personWorks() }
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await ended(second)
        let lock = GitPlace.adminFolder(f.pr, f.repos.layout) + "/index.lock"
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        _ = await f.rounds.changesToDiscard(f.pr)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .failed)
        #expect(f.workOfThePersonStays)
        #expect(f.store.state.prs[f.pr]?.waiting?.files == ["notes.txt", "src/a.swift"])
        #expect(
            f.events.values.last
                == "Reviews: Bifrost couldn't discard the changes in its copy of "
                + "Owner-A/Repo-A#7. git didn't reset it.")
        try FileManager.default.removeItem(atPath: lock)
        _ = await f.rounds.changesToDiscard(f.pr)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .discarded)
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/notes.txt"))
        await f.end()
    }

    // The safety net of a big change (a new folder of many files) keeps the count and five names
    // in the state, and Discard these changes still lists each real file of the copy.
    @Test func aBigChangeKeepsFiveNamesAndDiscardListsEachFile() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try await f.personTurn {
            try f.personWorks()
            try FileManager.default.createDirectory(
                atPath: f.worktree + "/big", withIntermediateDirectories: true)
            for index in 0..<40 {
                try "x\n".write(
                    toFile: f.worktree + "/big/f\(index).txt", atomically: false, encoding: .utf8)
            }
        }
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await ended(second)
        let waiting = try #require(f.store.state.prs[f.pr]?.waiting)
        #expect(waiting.files.count == 5 && waiting.fileCount == 42)
        let answer = try f.answer(threads: ["PRRT_1", "PRRT_2"])
        #expect(Rows.mine(answer, f.store.state).first?.unsavedFiles == 42)
        guard case .files(let listed) = await f.rounds.changesToDiscard(f.pr) else {
            Issue.record("Discard listed no files.")
            return
        }
        #expect(listed.count == 42 && listed.contains("big/f39.txt"))
        await f.end()
    }

    // A prompt box refuses the send of the round, and a person works in the session through the
    // box. When the session is free again, the round checks the worktree again before it types:
    // the changes of the person stay, nothing more is typed, and the row needs the user.
    @Test func aPromptAtTheSendChecksTheWorktreeAgain() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        f.prompts.refusals = [.prompt]
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await waitUntil { f.prompts.sends.count == 1 }
        await f.show(.busy)
        try f.personWorks()
        await f.show(.idle)
        await waitUntil {
            f.store.state.prs[f.pr]?.round == nil || f.prompts.sends.count == 2
        }
        try #require(f.prompts.sends.count == 1)
        await ended(second)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.waitsForYou == RoundFailure.changesNotOnGitHub.message(for: .request))
        #expect(state.held == [try f.node("PRRT_2")] && state.lastError == nil)
        #expect(f.workOfThePersonStays)
        await f.end()
    }

    // Don't send the rest while an own request runs changes nothing: the row offers no item for
    // those writes, and a click that comes anyway keeps the outbox. The change goes to GitHub.
    @Test func dontSendTheRestDuringAnOwnRequestChangesNothing() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let offered = Recorder<Bool>()
        f.github.onRead = { name in
            guard name == HeadQueries.name, f.store.state.prs[f.pr]?.outbox != nil
            else { return }
            f.github.onRead = nil
            offered.record(Rows.mine(f.answer, f.store.state).first?.unsentUpdates == true)
            await f.rounds.dropOutbox(f.pr, click: UserClick())
        }
        try await f.personTurn {
            try RequestFixture.lineEleven("line eleven, renamed").write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try f.writeOwnRequest(paths: ["src/a.swift"])
        }
        await f.ownEnded()
        #expect(offered.values == [false])
        let pushed = try await f.branch()
        #expect(pushed != f.head)
        #expect(await f.worktreeHead() == pushed)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.outbox == nil && state.waitsForYou == nil)
        await f.end()
    }
}

extension RequestRoundTests.OwnPushes {
    // Bifrost quit during the push of an own request, and the change isn't on the branch. The next
    // poll pushes nothing and the row asks the user, whose Try again sends it.
    @Test func aCutOffOwnPushWaitsForTryAgain() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let mine = RequestFixture.lineEleven("line eleven, mine")
        try mine.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let (pr, head) = (f.pr, f.head)
        await f.store.update { state in
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                posts: [Posts.commit(["src/a.swift"]), Posts.push(.sending)], own: true)
        }
        f.rounds.afterPoll(f.answer)
        await f.ownEnded()
        #expect(try await f.branch() == head)
        let state = try #require(f.store.state.prs[pr])
        #expect(state.waitsForYou == OwnRequestStop.wrote(.pushFailed(.unknown(""))).message)
        #expect(state.outbox?.posts.map(\.state) == [.done, .sending])
        await f.rounds.tryAgain(pr)
        await ended(try #require(f.rounds.queue.task(of: pr)))
        #expect(try await f.branch() != head)
        #expect(f.store.state.prs[pr]?.outbox == nil && f.store.state.prs[pr]?.waiting == nil)
        await f.end()
    }

    // Bifrost quit during a push of a round, of Try again's own round while it still prepared, or
    // of an own request, and the change isn't on the branch. A round that's still to come sends an
    // earlier outbox first, but nobody clicked since the start, so it pushes nothing. Address
    // Copilot comments is about other conversations, so it doesn't either. Try again does.
    @Test(arguments: ["posting", "preparing", "own"])
    func aQueuedRoundDoesntRepeatACutOffPush(_ how: String) async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let (pr, head) = (f.pr, f.head)
        let (one, two) = (try f.node("PRRT_1"), try f.node("PRRT_2"))
        try RequestFixture.lineEleven("line eleven, fixed").write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let (paths, message) = (["src/a.swift"], "fix: line eleven")
        let fix = try await FixCommit.make(
            paths: paths, message: message, head: head, pr: pr, git: f.repos.git)
        let seen: [NodeID: Date] = how == "own" ? [:] : [one: RequestFixture.threadTime]
        let replies = [try Posts.reply("PRRT_1", nil), try Posts.resolve("PRRT_1")]
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: seen,
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .done,
                    write: .commit(paths: paths, message: message, commit: fix)),
                Posts.push(.sending),
            ] + (how == "own" ? [] : replies), own: how == "own")
        let question = Question(
            text: "Keep the old name?", place: "src/a.swift line 12", kind: .thread,
            at: Rows.at(-30), answer: "Yes.", seenUntil: RequestFixture.threadTime)
        await f.store.update { state in
            state.prs[pr]?.outbox = outbox
            state.prs[pr]?.questions[two] = question
            switch how {
            case "posting":
                state.prs[pr]?.round = ActiveRound(
                    phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-25), headSHA: head,
                    baseSHA: head, kind: .request, items: seen)
            case "preparing":
                state.prs[pr]?.handleOlder = true
                state.prs[pr]?.round = ActiveRound(
                    phase: .preparing, startedAt: Rows.at(-6), at: Rows.at(-6), kind: .request)
            default: break
            }
            if how != "preparing" {
                state.queue = [QueueEntry(pr: pr, kind: .request, at: Rows.at(-5))]
            }
        }
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1", "PRRT_2"]))
        try await f.restartFromFile()
        let both = try f.answer(threads: ["PRRT_1", "PRRT_2"])
        f.rounds.answer = { both }
        f.rounds.afterPoll(both)
        let rounds = f.rounds
        await waitUntil {
            f.store.state.queue.isEmpty && rounds.queue.running.isEmpty
                && rounds.ownRuns[pr] == nil
        }
        await rounds.handle(pr, copilot: true)
        await ended(try #require(rounds.queue.task(of: pr)))
        #expect(try await f.branch() == head && f.writes.isEmpty)
        var state = try #require(f.store.state.prs[pr])
        #expect(state.outbox?.posts.prefix(2).map(\.state) == [.done, .sending])
        #expect(state.round == nil && state.questions[two]?.answer == "Yes.")
        if how == "own" {
            #expect(state.waitsForYou != nil)
        } else {
            #expect(
                state.lastError == RoundFailure.pushFailed(.unknown("")).message(for: .request))
        }

        await rounds.tryAgain(pr)
        await waitUntil { f.store.state.prs[pr]?.outbox == nil }
        #expect(try await f.branch() == fix)
        state = try #require(f.store.state.prs[pr])
        #expect(
            f.writes
                == (how == "own"
                    ? []
                    : [
                        .replyToThread(thread: one, body: "Fixed by \(fix.short)"),
                        .resolveThread(one),
                    ]))
        await f.end()
    }

    // The same with an Apply that was cut off, and the round of an answer on another card: queued
    // before the quit, or asked for now while the Apply waits for a click. The card says that its
    // change isn't on the branch, the round goes on without it, and a click on the card pushes it.
    @Test(arguments: [false, true])
    func anAnswerElsewhereDoesntRepeatACutOffApply(_ stopped: Bool) async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        let (pr, head) = (f.pr, f.head)
        let (one, two) = (try f.node("PRRT_1"), try f.node("PRRT_2"))
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
            seen: [one: RequestFixture.threadTime],
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .done,
                    write: .commit(paths: held.paths, message: held.message, commit: held.commit)),
                Posts.push(.sending), try Posts.reply("PRRT_1", nil), try Posts.resolve("PRRT_1"),
            ], applying: true, stopped: stopped)
        let question = Question(
            text: "Keep the old name?", place: "src/a.swift line 12", kind: .thread,
            at: Rows.at(-30), answer: stopped ? nil : "Yes.", seenUntil: RequestFixture.threadTime)
        await f.store.update { state in
            state.prs[pr]?.outbox = outbox
            state.prs[pr]?.questions[two] = question
            if !stopped { state.queue = [QueueEntry(pr: pr, kind: .request, at: Rows.at(-5))] }
        }
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1", "PRRT_2"]))
        try await f.restartFromFile()
        let both = try f.answer(threads: ["PRRT_1", "PRRT_2"])
        f.rounds.answer = { both }
        f.rounds.afterPoll(both)
        #expect((f.rounds.applies[pr] != nil) == !stopped && f.rounds.queue.running.isEmpty)
        if stopped { #expect(await f.rounds.answerQuestions(pr, [two: .text("Yes.")])) }
        await f.typedTurnWorks(sends: 1)
        #expect(try f.inputItems().map { $0["id"] } == ["PRRT_2"])
        #expect(try await f.branch() == head && f.writes.isEmpty)
        let state = try #require(f.store.state.prs[pr])
        #expect(state.outbox == nil && state.questions[one]?.ask == .change(held))
        #expect(state.questions[one]?.line?.hasPrefix(ProposalTexts.notOnBranch) == true)
        #expect(
            f.events.values.contains(
                "Bifrost didn't go on with what you applied on Owner-A/Repo-A#7. "
                    + ProposalTexts.notOnBranch))
        let round = try #require(f.rounds.queue.task(of: pr))
        try await f.endTurn(result: f.result([["id": "PRRT_2", "outcome": "no-action"]]))
        await ended(round)
        #expect(
            await f.rounds.applyProposals(pr, items: [one]) == [one: .done(pushed: held.commit)])
        #expect(try await f.branch() == held.commit)
        await f.end()
    }

    // Address now waits in the queue while an Apply stops in its push. That click came before the
    // push, so it doesn't send it again: the round puts the change back on its card and goes on.
    @Test func aClickBeforeAnApplyStoppedDoesntRepeatItsPush() async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        let (pr, one) = (f.pr, try f.node("PRRT_1"))
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1", "PRRT_2"]))
        let both = try f.answer(threads: ["PRRT_1", "PRRT_2"])
        f.rounds.answer = { both }
        let isReady = f.rounds.queue.isReady
        f.rounds.queue.isReady = { _ in false }
        await f.rounds.handle(pr, copilot: false)
        // The branch is there when the Apply starts and out of reach when its push looks at it.
        let source = f.repos.root + "/sources/" + pr.repo.key + ".git"
        f.github.onRead = { _ in
            guard f.store.state.prs[pr]?.outbox != nil else { return }
            f.github.onRead = nil
            #expect(throws: Never.self) {
                try FileManager.default.moveItem(atPath: source, toPath: source + "-away")
            }
        }
        _ = await f.rounds.applyProposals(pr, items: [one])
        try FileManager.default.moveItem(atPath: source + "-away", toPath: source)
        #expect(
            f.store.state.prs[pr]?.outbox?.posts.prefix(2).map(\.state) == [.done, .sending])
        f.rounds.queue.isReady = isReady
        f.rounds.queue.wake()
        let round = try #require(f.rounds.queue.task(of: pr))
        await f.typedTurnWorks(sends: 1)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        #expect(f.store.state.prs[pr]?.outbox == nil)
        let question = try #require(f.store.state.prs[pr]?.questions[one])
        #expect(question.ask == .change(held))
        #expect(question.line?.hasPrefix(ProposalTexts.notOnBranch) == true)
        let items = try f.inputItems().compactMap { $0["id"] }
        try await f.endTurn(
            result: f.result(items.map { ["id": $0, "outcome": "no-action"] }))
        await ended(round)
        #expect(try await f.branch() == f.head)
        await f.end()
    }

    // Try again on a kept own outbox sends it through the own request: a push that goes clears
    // the reason and writes the line of the own request in the Event log; a conflict shows Needs
    // you with the text of the own request, not an error of a round, and keeps the change.
    @Test(arguments: [false, true])
    func tryAgainSendsAKeptOwnOutboxAsAnOwnRequest(_ conflict: Bool) async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let theirs = conflict ? try await f.otherPush(lineEleven: "line eleven, theirs") : nil
        let mine = RequestFixture.lineEleven("line eleven, mine")
        try mine.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let (pr, head) = (f.pr, f.head)
        await f.store.update { state in
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                posts: [
                    OutboxPost(
                        id: OutboxRules.commitID, state: .todo,
                        write: .commit(paths: ["src/a.swift"], message: "fix: mine", commit: nil)),
                    OutboxPost(
                        id: OutboxRules.pushID, state: .todo,
                        write: .push(commit: nil, signed: false)),
                ],
                own: true)
            state.prs[pr]?.waiting = WaitsForYou(reason: "Bifrost couldn't push your change.")
        }
        #expect(Rows.mine(f.answer, f.store.state).first?.unsentUpdates == true)
        await f.rounds.tryAgain(f.pr)
        let queued = try #require(f.rounds.queue.task(of: f.pr))
        await ended(queued)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == nil && state.outbox == nil && state.round == nil)
        if let theirs {
            let reason = OwnRequestStop.wrote(.pushFailed(.conflict)).message
            #expect(state.waitsForYou == reason)
            #expect(f.events.values.last == RequestFixture.ownStopLine(reason))
            #expect(try await f.branch() == theirs)
            #expect(await f.worktreeHead() == f.head && f.fileA == mine)
        } else {
            #expect(state.waitsForYou == nil)
            #expect(
                f.events.values.last
                    == "Reviews: Bifrost committed and pushed the change you asked for on "
                    + "Owner-A/Repo-A#7.")
            #expect(try await f.branch() != f.head)
        }
        await f.end()
    }

    // An own request that waits when a round gets the session goes first: the round changes
    // nothing, Bifrost commits and pushes the change, and the round starts again on the new head
    // of the PR, in the same session.
    @Test func aWaitingOwnRequestGoesBeforeTheRound() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        await f.show(.busy)
        try RequestFixture.lineEleven("line eleven, renamed").write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"])
        // GitHub moves the head of the PR with its branch.
        f.github.onRead = { name in
            guard name == RequestQueries.contextName else { return }
            try? await f.followBranch()
        }
        let second = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.roundWaits()
        #expect(FileManager.default.fileExists(atPath: f.ownRequestFile))
        await f.show(.idle)
        await f.typedTurnWorks(sends: 1)
        let pushed = try await f.branch()
        #expect(pushed != f.head)
        #expect(
            await f.sourceGit(["log", "-1", "--format=%P %s", pushed.hex])
                == "\(f.head.hex) refactor: rename the helper")
        #expect(!FileManager.default.fileExists(atPath: f.ownRequestFile))
        #expect(try f.inputFile()["pr"]?.object?["headSha"] == .string(pushed.hex))
        #expect(f.bgRuns.count == 1)
        try await f.endTurn(
            result: f.result([["id": "PRRT_2", "outcome": "no-action"]], head: pushed))
        await ended(second)
        f.github.onRead = nil
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.handled[try f.node("PRRT_2")] != nil)
        #expect(state.lastError == nil && state.waitsForYou == nil && state.outbox == nil)
        await f.end()
    }

    // Someone pushed a change to the same line: the merge of the own change conflicts, so Bifrost
    // pushes nothing. The row needs the user with the reason, the Event log has it, and the change
    // stays in the worktree as changes on the head: its commit goes back to changes.
    @Test func aPushConflictKeepsTheChangeAndNeedsTheUser() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let theirs = try await f.otherPush(lineEleven: "line eleven, theirs")
        let mine = RequestFixture.lineEleven("line eleven, mine")
        try await f.personTurn {
            try mine.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try f.writeOwnRequest(paths: ["src/a.swift"])
        }
        await f.ownEnded()
        #expect(try await f.branch() == theirs)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == mine)
        #expect(await f.repos.store.changedPaths(f.pr) == ["src/a.swift"])
        let reason = OwnRequestStop.wrote(.pushFailed(.conflict)).message
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.waitsForYou == reason && state.outbox == nil && state.lastError == nil)
        #expect(f.events.values.last == RequestFixture.ownStopLine(reason))
        await f.end()
    }

    // A PR from a fork never gets a push. With a poll that says fork, Bifrost does not act on
    // the own request. When the fresh read of GitHub says fork, the writes stop before the
    // commit: no commit, no push, and the change stays.
    @Test func aForkPRNeverPushes() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let fork = Rows.answer(mine: [
            try Rows.pull("Owner-A/Repo-A#7", author: Rows.viewer, fork: true)
        ])
        // The last good poll says fork too.
        f.rounds.answer = { fork }
        let changed = RequestFixture.lineEleven("line eleven, renamed")
        try changed.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"])
        f.rounds.afterPoll(fork)
        f.rounds.checkOwnRequest(f.pr, in: fork)
        #expect(f.rounds.ownRuns[f.pr] == nil)
        #expect(FileManager.default.fileExists(atPath: f.ownRequestFile))
        f.github.answers[HeadQueries.name] = .success(
            WritesData.headRead(head: f.head, fork: true))
        let answer = f.answer
        f.rounds.answer = { answer }
        f.rounds.checkOwnRequest(f.pr)
        await f.ownEnded()
        let reason = OwnRequestStop.wrote(.fork).message
        #expect(f.store.state.prs[f.pr]?.waitsForYou == reason)
        #expect(try await f.branch() == f.head)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == changed)
        await f.end()
    }

    // The head read of an own request checks the state and the author too: a closed PR, or a PR
    // that is not the user's, never gets a commit or a push, and the change stays.
    @Test(arguments: [("CLOSED", Rows.viewer, RoundFailure.prClosed),
        ("OPEN", "someone-else", RoundFailure.notYours)])
    func aClosedOrForeignPRGetsNoOwnPush(
        state: String, author: String, failure: RoundFailure
    ) async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let changed = RequestFixture.lineEleven("line eleven, renamed")
        try changed.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"])
        f.github.answers[HeadQueries.name] = .success(
            WritesData.headRead(head: f.head, author: author, state: state))
        let answer = f.answer
        f.rounds.answer = { answer }
        f.rounds.checkOwnRequest(f.pr)
        await f.ownEnded()
        #expect(try await f.branch() == f.head)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == changed)
        #expect(f.store.state.prs[f.pr]?.waitsForYou == OwnRequestStop.wrote(failure).message)
        await f.end()
    }

    // The session stays after the rounds of the PR, and goes when the PR merges or closes, with
    // the worktree and the round folder.
    @Test func aClosedPRDeletesItsSession() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try await f.endTurn(
            result: f.result([
                ["id": "PRRT_1", "outcome": "needs-you", "question": "Rename it or keep it?"]
            ]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("MERGED"))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { f.store.state.prs[f.pr]?.questions.isEmpty == true }
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(!FileManager.default.fileExists(atPath: f.input))
        await f.end()
    }
}

// The helpers of the two lanes of a PR that the search leaves out.
@MainActor
private protocol DropTests {}

extension DropTests {
    // A PR of the user with a session that waits for an answer, and a change of no round in its
    // worktree when withChange is true.
    func fixtureWithSession(
        withChange: Bool = false, runner: any CommandRunner = ProcessRunner()
    ) async throws -> RequestFixture {
        let f = try await RequestFixture(runner: runner)
        let round = try await f.poll()
        await f.sessionWorks()
        try await f.endTurn(
            result: f.result([
                ["id": "PRRT_1", "outcome": "needs-you", "question": "Rename it or keep it?"]
            ]))
        await ended(round)
        if withChange {
            try "mine\n".write(
                toFile: f.worktree + "/mine.txt", atomically: false, encoding: .utf8)
        }
        return f
    }

    func stateReads(_ f: RequestFixture) -> Int {
        f.github.calls.filter { $0 == .read(RequestQueries.stateName) }.count
    }

    func leaveOut(_ f: RequestFixture) async {
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { f.rounds.drops[f.pr] == nil }
    }

    static func keptLine(_ pr: PRKey) -> String {
        "Reviews: GitHub's search hasn't listed \(pr.text) for a day. Bifrost kept its copy where "
            + "it is, because it has changes that aren't on GitHub."
    }
}

extension RequestRoundTests.Drops {
    // A search that leaves out an open PR (an index gap) must not delete its session and its copy.
    // The poll reads the state of the PR, and an open PR stays.
    @Test func anOpenPRThatTheSearchLeavesOutKeepsItsWork() async throws {
        let f = try await fixtureWithSession(withChange: true)
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(stateReads(f) == 1)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty == false)
        #expect(FileManager.default.fileExists(atPath: f.worktree + "/mine.txt"))
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A merged PR loses its session and its copy at once. A closed or a not found one can come
    // back, so its clean copy goes a day later.
    @Test(arguments: ["MERGED", "CLOSED", "NOT_FOUND", "NO_REPOSITORY"])
    func aPRThatReallyClosedIsDropped(_ kind: String) async throws {
        let f = try await fixtureWithSession()
        switch kind {
        case "NOT_FOUND":
            f.github.answers[RequestQueries.stateName] = .success(
                ReviewData.json([
                    "data": ["repository": ["pullRequest": .null]],
                    "errors": [["type": "NOT_FOUND", "message": "Could not resolve to a PR."]],
                ]))
        case "NO_REPOSITORY":
            f.github.answers[RequestQueries.stateName] = .success(
                ReviewData.json([
                    "data": ["repository": .null],
                    "errors": [["type": "NOT_FOUND", "message": "Could not resolve."]],
                ]))
        default:
            f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(kind))
        }
        await leaveOut(f)
        if kind != "MERGED" {
            #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
            #expect(f.store.state.prs[f.pr]?.requestSession != nil)
            #expect(f.store.state.prs[f.pr]?.questions.isEmpty == false)
            #expect(FileManager.default.fileExists(atPath: f.worktree))
            #expect(f.events.values.isEmpty)
            try await f.pass(.seconds(24 * 3600))
            await leaveOut(f)
        }
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(await f.saved().isEmpty && f.events.values.isEmpty)
        await f.end()
    }

    // A failed read keeps the PR, and the next poll reads again.
    @Test func aFailedStateReadKeepsThePRAndTheNextPollReadsAgain() async throws {
        let f = try await fixtureWithSession()
        f.github.answers[RequestQueries.stateName] = .failure(.unknownOutcome("Bad gateway"))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(stateReads(f) == 1)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("MERGED"))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(stateReads(f) == 2)
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        await f.end()
    }

    // A poll that leaves the PR out, and the end of the drop task that it starts.
    // An open PR that the search leaves out for good costs one state read in each
    // WorkRule.readRetry, not one in each poll.
    @Test func anOpenPRThatTheSearchLeavesOutIsReadAtMostEachFifteenMinutes() async throws {
        let f = try await fixtureWithSession(withChange: true)
        for _ in 0...15 {
            await leaveOut(f)
            try await f.pass(.seconds(120))
        }
        #expect(stateReads(f) == 2)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        await f.end()
    }

    // The copy of an open PR that the search left out for a day goes, when it is clean.
    @Test func aCleanOpenPRThatTheSearchLeavesOutForADayIsDropped() async throws {
        let f = try await fixtureWithSession()
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.leftOutSince == f.wall.date)
        try await f.pass(.seconds(24 * 3600 - 16 * 60))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        try await f.pass(.seconds(16 * 60))
        await leaveOut(f)
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(f.store.state.prs[f.pr]?.leftOutSince == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A copy with a change that no round made, with an outbox, or with a git read that fails
    // stays with its session. One line of the Event log says so, one time for each time that the
    // search leaves the PR out.
    @Test(arguments: ["change", "outbox", "git"])
    func anOpenPRWithChangesThatAreNotOnGitHubKeepsItsCopy(_ kind: String) async throws {
        let f = try await fixtureWithSession(withChange: kind == "change")
        if kind == "outbox" {
            let head = f.head
            await f.store.update { state in
                state.prs[f.pr]?.outbox = Outbox(
                    headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                    posts: [Posts.push()], own: false)
            }
        }
        if kind == "git" {
            let link = try String(contentsOfFile: f.worktree + "/.git", encoding: .utf8)
            let admin = link.replacingOccurrences(of: "gitdir:", with: "").trimmed()
            try "broken".write(toFile: admin + "/index", atomically: false, encoding: .utf8)
        }
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.events.values == [Self.keptLine(f.pr)])
        for _ in 0..<3 {
            try await f.pass(WorkRule.readRetry)
            await leaveOut(f)
        }
        #expect(f.events.values == [Self.keptLine(f.pr)])
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        // The search lists the PR again: the time and the mark of the line go, so the line shows
        // again when the search leaves the PR out later.
        #expect(f.store.state.prs[f.pr]?.leftOutNoted == true)
        f.rounds.afterPoll(f.answer)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        #expect(f.store.state.prs[f.pr]?.leftOutSince == nil)
        #expect(f.store.state.prs[f.pr]?.leftOutNoted == false)
        await f.end()
    }

    // A round that runs while the search leaves the PR out for a day is not stopped, and its copy
    // stays, with a change or with an outbox. After the round ends, a clean copy goes at the next
    // read, and the polls in between read nothing.
    @Test(arguments: ["change", "outbox", "clean"])
    func aRunningRoundOnlyDefersTheDropOfAnOpenPR(_ kind: String) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        await leaveOut(f)
        if kind == "change" {
            try "mine\n".write(
                toFile: f.worktree + "/mine.txt", atomically: false, encoding: .utf8)
        }
        if kind == "outbox" {
            let head = f.head
            await f.store.update { state in
                state.prs[f.pr]?.outbox = Outbox(
                    headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                    posts: [Posts.push()], own: false)
            }
        }
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.rounds.queue.halt(of: f.pr) == nil)
        #expect(f.rounds.queue.runningJob(of: f.pr) != nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        // The next poll waits for the read time: the running round costs no read in each poll.
        let reads = stateReads(f)
        try await f.pass(.seconds(120))
        await leaveOut(f)
        #expect(stateReads(f) == reads)
        guard kind == "clean" else {
            await f.end()
            return
        }
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        try await f.pass(WorkRule.readRetry)
        await leaveOut(f)
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A session that a person uses keeps its copy, also when the copy is clean. When the session
    // is free again, the next read drops the copy.
    @Test func aSessionInUseKeepsTheCopyOfAnOpenPRThatTheSearchLeavesOut() async throws {
        let f = try await fixtureWithSession()
        await leaveOut(f)
        await f.show(.busy)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.rounds.sessions.requestInUse(f.pr))
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.events.values.isEmpty)
        try await f.personDone()
        try await f.pass(WorkRule.readRetry)
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A job that runs while its session is idle (the prepare step) is the only guard against the
    // drop: the round of an open PR that the search leaves out for a day is not stopped.
    @Test func aRunningJobWithAnIdleSessionDefersTheDropOfAnOpenPR() async throws {
        let runner = GateRunner { $0.contains("worktree") && $0.contains("add") }
        let f = try await RequestFixture(runner: runner)
        _ = try await f.poll()
        await runner.gate.waitUntilHolding()
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.rounds.queue.halt(of: f.pr) == nil)
        #expect(f.rounds.queue.runningJob(of: f.pr) != nil)
        #expect(f.store.state.prs[f.pr]?.round != nil)
        #expect(f.store.state.prs[f.pr]?.leftOutSince != nil)
        runner.gate.openAll()
        await f.end()
    }

    // The PR merges while git makes the copy for a round. The clean-up waits for git and for the
    // end of the round, so it never takes a copy that's half made: the copy is still there while
    // git works, and afterwards it goes with nothing saved.
    @Test func aMergeWaitsForTheCopyThatGitIsMaking() async throws {
        let runner = GateRunner(atTheEnd: true) { $0.contains("worktree") && $0.contains("add") }
        let f = try await RequestFixture(runner: runner)
        let round = try await f.poll()
        await runner.gate.waitUntilHolding()
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("MERGED"))
        await leaveOut(f)
        #expect(f.rounds.queue.halt(of: f.pr) == .requestGone)
        #expect(FileManager.default.fileExists(atPath: f.worktree + "/src/a.swift"))
        #expect(!FileManager.default.fileExists(atPath: f.repos.layout.savedRoot.plainPath))
        runner.gate.openAll()
        await ended(round)
        await leaveOut(f)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(await f.saved().isEmpty && f.events.values.isEmpty)
        await f.end()
    }

    // A person starts a turn while the drop reads git: the fresh poll before the drop sees it,
    // and the copy stays.
    @Test func aTurnThatStartsDuringTheGitReadsKeepsTheCopy() async throws {
        let runner = GateRunner { $0.contains("rev-list") && $0.contains("--not") }
        let f = try await fixtureWithSession(runner: runner)
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await runner.gate.waitUntilHolding()
        // The list of claude has the turn, and the registry has not polled it yet.
        f.deps.lists.active = [f.entry(.busy)]
        #expect(!f.rounds.sessions.requestInUse(f.pr))
        runner.gate.openAll()
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // The fresh poll before the drop fails: Bifrost can't tell whether a person just started a
    // turn, so the failure counts as in use and the clean copy stays. The next read, with a poll
    // that works, drops it.
    @Test func aFailedPollBeforeTheDropKeepsTheCopy() async throws {
        let runner = GateRunner { $0.contains("rev-list") && $0.contains("--not") }
        let f = try await fixtureWithSession(runner: runner)
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await runner.gate.waitUntilHolding()
        // The session is idle in the rows, and the list of claude fails from now on.
        #expect(!f.rounds.sessions.requestInUse(f.pr))
        let polls = f.deps.lists.activeCalls
        f.deps.lists.activeFailure = .emptyOutput
        runner.gate.openAll()
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(f.deps.lists.activeCalls > polls)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.events.values.isEmpty)
        f.deps.lists.activeFailure = nil
        try await f.pass(WorkRule.readRetry)
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A commit in the worktree that GitHub lacks is a change that is not on GitHub, also when the
    // tree is clean.
    @Test func anOpenPRWithACommitThatIsNotOnGitHubKeepsItsCopy() async throws {
        let f = try await fixtureWithSession()
        await leaveOut(f)
        try "local\n".write(
            toFile: f.worktree + "/local.txt", atomically: false, encoding: .utf8)
        try await f.repos.setup(["add", "local.txt"], in: f.worktree)
        try await f.repos.setup(["commit", "-q", "-m", "local"], in: f.worktree)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.events.values == [Self.keptLine(f.pr)])
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        await f.end()
    }
}

extension RequestRoundTests.DropDetails {
    // A PR with no worktree leaves no line about a copy after a day. Its questions, held items and
    // marks stay for their 30 days (RequestRoundTests.Gone).
    @Test func aPRWithNoWorktreeIsDroppedWithNoLine() async throws {
        let f = try await fixtureWithSession()
        await leaveOut(f)
        try FileManager.default.removeItem(atPath: f.worktree)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(f.store.state.prs[f.pr]?.leftOutSince == nil)
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A PR that the search lists again starts its time again: the first 24 hours do not count.
    @Test func anOpenPRThatComesBackKeepsItsWork() async throws {
        let f = try await fixtureWithSession()
        await leaveOut(f)
        try await f.pass(.seconds(23 * 3600))
        f.rounds.afterPoll(f.answer)
        #expect(f.store.state.prs[f.pr]?.leftOutSince == nil)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        try await f.pass(.seconds(3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(f.store.state.prs[f.pr]?.leftOutSince == f.wall.date)
        try await f.pass(.seconds(23 * 3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(f.events.values.isEmpty)
        try await f.pass(.seconds(3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        await f.end()
    }

    // The time is in the file, so a new start of the app does not start the 24 hours again.
    @Test func theLeftOutTimeSurvivesARestart() async throws {
        let f = try await fixtureWithSession()
        await leaveOut(f)
        let since = try #require(f.store.state.prs[f.pr]?.leftOutSince)
        var lost = DroppedFields()
        let stored = try #require(f.store.state.prs[f.pr]).stored
        #expect(PRState(stored: stored, dropped: &lost).leftOutSince == since)
        #expect(lost.names.isEmpty)
        try await f.restart()
        try await f.pass(.seconds(24 * 3600))
        // The start of the new rounds checks for an own request at a time that no signal marks,
        // and a poll that comes during that check waits. So the poll repeats until the drop ran,
        // within the wait limit.
        await waitUntil {
            f.rounds.afterPoll(Rows.answer(mine: []))
            return f.store.state.prs[f.pr]?.requestSession == nil
        }
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // The copy of a merged PR with a change that no round made is saved, as the change is nowhere
    // else, and one line in the Event log says so.
    @Test func aMergedCopyWithUnknownChangesIsSaved() async throws {
        let f = try await fixtureWithSession(withChange: true)
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("MERGED"))
        for _ in 0..<2 {
            await leaveOut(f)
            try await f.pass(WorkRule.readRetry)
        }
        let saved = try #require(await f.saved().first)
        let folder = try #require(saved.folder?.plainPath)
        #expect(FileManager.default.fileExists(atPath: folder + "/mine.txt"))
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(
            f.events.values == [f.savedLine("1 file that isn't on GitHub (mine.txt)")])
        await f.end()
    }

    // A hold for the read of a state: the read waits until the test opens the gate.
    @MainActor private final class ReadGate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func open() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    // An answer that comes while the drop reads the state starts no round. The round waits, and it
    // starts after the drop ends.
    @Test func anAnswerDuringTheReadOfADropStartsNoRound() async throws {
        let f = try await fixtureWithSession()
        let item = try f.node("PRRT_1")
        let (rounds, pr) = (f.rounds, f.pr)
        let seen = Recorder<Bool>()
        f.github.onRead = { name in
            guard name == RequestQueries.stateName else { return }
            #expect(await rounds.answerQuestions(pr, [item: .text("Rename it.")]))
            seen.record(rounds.queue.runningJob(of: pr) == nil && rounds.queue.waiting == [pr])
        }
        rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { rounds.drops[pr] == nil }
        #expect(seen.values == [true])
        await waitUntil { rounds.queue.runningJob(of: pr) != nil }
        await f.end()
    }

    // Remove all clones waits for a drop that reads the state: the folders go after the drop.
    @Test func removeAllClonesWaitsForARunningDrop() async throws {
        let f = try await fixtureWithSession()
        let (rounds, pr) = (f.rounds, f.pr)
        let gate = ReadGate()
        f.github.onRead = { name in
            if name == RequestQueries.stateName { await gate.wait() }
        }
        rounds.afterPoll(Rows.answer(mine: []))
        let dropRuns = Recorder<Bool>()
        let removal = Task {
            await rounds.removeAll {
                dropRuns.record(rounds.drops[pr] == nil)
                return nil
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        gate.open()
        #expect(await ended(removal) == nil)
        #expect(dropRuns.values == [true])
        await f.end()
    }

    // The copy of a merged PR is saved with every file that isn't on GitHub, also the ones that the
    // row and an own request name, and the line names them all.
    @Test func aSavedCopyHasAndNamesEachFile() async throws {
        let f = try await fixtureWithSession(withChange: true)
        let head = f.head
        for file in ["row.txt", "own.txt"] { try f.write(file, "mine\n") }
        await f.store.update { state in
            state.prs[f.pr]?.waiting = WaitsForYou(reason: "Kept.", files: ["row.txt"])
            state.prs[f.pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                posts: [Posts.commit(["own.txt"]), Posts.push()], own: true)
        }
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("MERGED"))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { f.rounds.drops[f.pr] == nil }
        let folder = try #require(await f.saved().first?.folder?.plainPath)
        for file in ["mine.txt", "own.txt", "row.txt"] {
            #expect(FileManager.default.fileExists(atPath: folder + "/" + file))
        }
        let why = "3 files that aren't on GitHub (mine.txt, own.txt, row.txt)"
        #expect(f.events.values == [f.savedLine(why)])
        await f.end()
    }

    // A PR that the search lists again needs no read, and its work stays.
    @Test func aPRThatTheSearchListsNeedsNoStateRead() async throws {
        let f = try await fixtureWithSession()
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.drops[f.pr] == nil)
        #expect(stateReads(f) == 0)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        await f.end()
    }

    // Remove all clones deletes the session that stays after the rounds of the PR.
    @Test func removeAllClonesDeletesTheSession() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(await f.rounds.removeAll { nil } == nil)
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        await f.end()
    }
}

extension RequestRoundTests.Gone {
    private func goes(_ f: RequestFixture, _ state: String) {
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(state))
    }

    private static let notFound = ReviewData.json([
        "data": ["repository": ["pullRequest": .null]],
        "errors": [["type": "NOT_FOUND", "message": "Could not resolve to a PR."]],
    ])

    // A PR that closes and opens again a few days later has the same card with the same held
    // change, although its copy went in between. No round starts for it, and Apply still pushes
    // the change.
    @Test func aCardSurvivesACloseAndReopen() async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        let item = try f.node("PRRT_1")
        let question = try #require(f.store.state.prs[f.pr]?.questions[item])
        goes(f, "CLOSED")
        await leaveOut(f)
        try await f.pass(.seconds(3 * 24 * 3600))
        await leaveOut(f)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        WritesData.follow(f.github)
        f.rounds.afterPoll(f.answer)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.questions == [item: question])
        #expect(state.stored.object?["keptSince"] == nil)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.runningJob(of: f.pr) == nil)
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: held.commit).name])
        let ends = await f.rounds.applyProposals(f.pr, items: [item])
        #expect(ends == [item: .done(pushed: held.commit)])
        #expect(try await f.branch() == held.commit)
        await f.end()
    }

    // Bifrost asks GitHub about a card that outlived its copy once a day, also over a restart,
    // and a merge ends it as soon as Bifrost sees it.
    @Test func aMergeEndsAKeptCard() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        goes(f, "CLOSED")
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        let reads = stateReads(f)
        try await f.pass(.seconds(12 * 3600))
        await leaveOut(f)
        #expect(stateReads(f) == reads)
        let stored = try #require(f.store.state.prs[f.pr]).stored
        var lost = DroppedFields()
        #expect(PRState(stored: stored, dropped: &lost).stored == stored && lost.names.isEmpty)
        #expect(stored.object?["keptSince"] != nil && stored.object?["leftOutSince"] == nil)
        goes(f, "MERGED")
        try await f.pass(.seconds(12 * 3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty == true)
        #expect(await f.heldRefs().isEmpty)
        #expect(
            f.events.values.last
                == "Reviews: \(f.pr.text) was merged, so Bifrost deleted 1 proposal.")
        await f.end()
    }

    // A merge ends the cards and their held changes at once, and the line says how many.
    @Test func aMergedPRLosesItsCardsAtOnce() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        _ = try await f.sharedRound()
        goes(f, "MERGED")
        await leaveOut(f)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.questions.isEmpty && state.requestSession == nil)
        #expect(await f.heldRefs().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(
            f.events.values == [
                "Reviews: \(f.pr.text) was merged, so Bifrost deleted 2 proposals."
            ])
        await f.end()
    }

    // A copy with a commit that GitHub lacks, or one that git can't read, is saved after a merge.
    // The cards still go, and the Event log says both once.
    @Test(arguments: ["commit", "git"])
    func aMergeSavesACopyThatMayHoldWork(_ kind: String) async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        if kind == "commit" {
            try f.write("local.txt", "local\n")
            try await f.repos.setup(["add", "local.txt"], in: f.worktree)
            try await f.repos.setup(["commit", "-q", "-m", "local"], in: f.worktree)
        } else {
            let link = try String(contentsOfFile: f.worktree + "/.git", encoding: .utf8)
            let admin = link.replacingOccurrences(of: "gitdir:", with: "").trimmed()
            try "broken".write(toFile: admin + "/index", atomically: false, encoding: .utf8)
        }
        goes(f, "MERGED")
        for _ in 0..<2 {
            await leaveOut(f)
            try await f.pass(WorkRule.readRetry)
        }
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty != false)
        #expect(await f.heldRefs().isEmpty)
        #expect(await f.saved().count == 1)
        #expect(
            f.events.values == [
                f.savedLine(
                    kind == "commit"
                        ? "1 commit that isn't on GitHub"
                        : "something that Bifrost couldn't check"),
                "Reviews: \(f.pr.text) was merged, so Bifrost deleted 1 proposal.",
            ])
        await f.end()
    }

    // Bifrost goes by the copy itself, so files that the row still names don't keep a clean one,
    // and it looks even when nothing else of the PR is left.
    @Test func aMergedCopyGoesWhateverTheRowNames() async throws {
        let f = try await fixtureWithSession()
        await f.store.update { state in
            state.prs[f.pr]?.waiting = WaitsForYou(reason: "Kept.", files: ["mine.txt"])
            state.prs[f.pr]?.requestSession = nil
        }
        goes(f, "MERGED")
        await leaveOut(f)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        #expect(await f.saved().isEmpty)
        let reads = stateReads(f)
        try await f.pass(WorkRule.readRetry)
        await leaveOut(f)
        #expect(stateReads(f) == reads)
        await f.end()
    }

    // A session that a person uses puts off every drop, whatever GitHub says about the PR.
    @Test(arguments: ["CLOSED", "MERGED", "NOT_FOUND"])
    func aSessionInUseLosesNothing(_ kind: String) async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        if kind == "NOT_FOUND" {
            f.github.answers[RequestQueries.stateName] = .success(Self.notFound)
        } else {
            goes(f, kind)
        }
        await f.show(.busy)
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(try f.held("PRRT_1") == held)
        #expect(await f.heldRefs().count == 1)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A session that's open in a terminal keeps its copy after a merge, also when a round was
    // running, which ends. Both go once the terminal is closed.
    @Test(arguments: [false, true])
    func aSessionInATerminalOutlivesAMerge(whileARoundRuns: Bool) async throws {
        let f = try await RequestFixture()
        if whileARoundRuns {
            let round = try await f.poll()
            await f.sessionWorks()
            await f.deps.openInTerminal(RequestFixture.shortID)
            goes(f, "MERGED")
            await leaveOut(f)
            await ended(round)
            // A poll during the check for an own request leaves the drop to the next poll.
            try await f.personDone()
        } else {
            _ = try await f.heldRound()
            await f.deps.openInTerminal(RequestFixture.shortID)
            goes(f, "MERGED")
        }
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(f.events.values.contains(Self.usersLine(f.pr)))
        #expect(!f.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        await f.deps.openInTerminal(nil)
        try await f.pass(WorkRule.readRetry)
        await leaveOut(f)
        #expect(f.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        await f.end()
    }

    private static func usersLine(_ pr: PRKey) -> String {
        "Reviews: \(pr.text) was merged. Bifrost kept its copy where it is, because you have a "
            + "session in it."
    }

    // A session that the user renamed keeps the copy after a merge, and the Event log says so once.
    // The copy goes at a later look, once the session is deleted.
    @Test func aRenamedSessionKeepsItsCopyAfterAMerge() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        #expect(f.deps.registry.setAlias(RequestFixture.id, "bifrost-test-mine"))
        goes(f, "MERGED")
        for _ in 0..<2 {
            await leaveOut(f)
            try await f.pass(WorkRule.readRetry)
        }
        #expect(!f.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.events.values.filter { $0 == Self.usersLine(f.pr) }.count == 1)
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty == true)
        f.deps.registry.forget(RequestFixture.id)
        await f.deps.show([]) { $0.isEmpty }
        await leaveOut(f)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        await f.end()
    }

    // A copy with a change of a person is saved a day after the PR closed. The cards and the held
    // changes stay for their 30 days, and the saved copy stays after that.
    @Test func aClosedPRWithChangesHasASavedCopy() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        try f.write("mine.txt", "mine\n")
        goes(f, "CLOSED")
        await leaveOut(f)
        for _ in 0..<2 {
            try await f.pass(.seconds(24 * 3600))
            await leaveOut(f)
        }
        let kept = f.savedLine("1 file that isn't on GitHub (mine.txt)")
        #expect(f.events.values == [kept])
        #expect(await f.heldRefs().count == 1)
        try await f.pass(.seconds(28 * 24 * 3600))
        await leaveOut(f)
        #expect(
            f.events.values == [
                kept,
                "Reviews: \(f.pr.text) has been closed for 30 days, so Bifrost deleted 1 proposal.",
            ])
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty == true)
        #expect(await f.heldRefs().isEmpty)
        let folder = try #require(await f.saved().first?.folder?.plainPath)
        #expect(FileManager.default.fileExists(atPath: folder + "/mine.txt"))
        await f.end()
    }

    // The cards of an open PR that the search leaves out outlive its copy too.
    @Test func anOpenPRThatTheSearchLeavesOutKeepsItsCards() async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        await leaveOut(f)
        for days in [1, 28] {
            try await f.pass(.seconds(days * 24 * 3600))
            await leaveOut(f)
            #expect(!FileManager.default.fileExists(atPath: f.worktree))
            #expect(try f.held("PRRT_1") == held)
            #expect(await f.heldRefs().count == 1)
        }
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(await f.heldRefs().isEmpty)
        #expect(
            f.events.values == [
                "Reviews: GitHub's search hasn't listed \(f.pr.text) for 30 days, so Bifrost "
                    + "deleted 1 proposal."
            ])
        await f.end()
    }

    // A close stops the round that runs, and nothing else goes: the card of an earlier round, the
    // session and the copy stay, with what the turn left in it, since no result says whose it is.
    // After a reopen the round's comment is work again.
    @Test func aCloseStopsTheRoundAndKeepsTheCards() async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        let round = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        try f.write("half.txt", "half\n")
        goes(f, "CLOSED")
        await leaveOut(f)
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.lastError == nil && state.held.isEmpty)
        #expect(state.requestSession != nil)
        #expect(try f.held("PRRT_1") == held)
        #expect(await f.heldRefs().count == 1)
        #expect(FileManager.default.fileExists(atPath: f.worktree))
        #expect(FileManager.default.fileExists(atPath: f.worktree + "/half.txt"))
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        #expect(f.writes.isEmpty && f.store.state.queue.isEmpty)
        goes(f, "OPEN")
        f.rounds.afterPoll(try f.answer(threads: ["PRRT_1", "PRRT_2"]))
        #expect(f.store.state.queue.map(\.kind) == [.request])
        await f.end()
    }

    // A commit that a person made in the copy while a round ran stays when the close or the merge
    // stops that round, and the round doesn't stay in the state.
    @Test(arguments: ["CLOSED", "MERGED"])
    func aStoppedRoundKeepsAHandMadeCommit(_ kind: String) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("local.txt", "local\n")
        try await f.repos.setup(["add", "local.txt"], in: f.worktree)
        try await f.repos.setup(["commit", "-q", "-m", "local"], in: f.worktree)
        let local = await f.worktreeHead()
        #expect(local != f.head)
        goes(f, kind)
        await leaveOut(f)
        await ended(round)
        #expect(await f.worktreeHead() == local)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.store.state.queue.isEmpty)
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
        await f.end()
    }

    // A "closed" that comes in after a poll listed the PR again doesn't stop the round of the PR,
    // which is open again.
    @Test func anOldStateReadStopsNothing() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        goes(f, "CLOSED")
        f.rounds.afterPoll(Rows.answer(mine: []))
        f.rounds.afterPoll(f.answer)
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(stateReads(f) == 1)
        #expect(f.rounds.queue.halt(of: f.pr) == nil)
        #expect(f.store.state.prs[f.pr]?.leftOutSince == nil)
        await f.end()
        await ended(round)
    }

    // GitHub not finding the PR proves nothing, so the round that runs goes on.
    @Test func aMissingPRDoesNotStopTheRound() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        f.github.answers[RequestQueries.stateName] = .success(Self.notFound)
        for _ in 0..<2 {
            await leaveOut(f)
            try await f.pass(.seconds(24 * 3600))
        }
        // A stopped round would never take its result, so the test ends here if there is one.
        try #require(f.rounds.queue.halt(of: f.pr) == nil)
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.handled[try f.node("PRRT_1")] != nil)
        await f.end()
    }
}

extension RequestRoundTests.Edits {
    // MARK: - Edits of a person never ride in a fix commit

    private static let fixCommit: JSONValue = [
        "message": "fix: use the new name", "paths": ["src/a.swift"],
    ]

    // A request that the person types in the turn of a round edits a file that the fix lists, and
    // Claude writes the own request file. No fix commit carries the edit: the fix stops with
    // Needs you, the reply "Fixed by" does not go, the item waits in held, and the own request
    // then waits for the user, alone on the head of the round.
    @Test func aRequestTypedInTheTurnNeverRidesInTheFixCommit() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let changed = RequestFixture.lineEleven("line eleven, renamed")
        try changed.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"], message: "refactor: rename line 11")
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        await f.ownEnded()
        try await f.ownWaits()
        let own = try #require(await f.worktreeHead())
        let log = await f.cloneGit(["log", "--format=%P|%s", "\(f.head.hex)..\(own.hex)"])
        #expect(log == "\(f.head.hex)|refactor: rename line 11")
        #expect(f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.held.contains(try f.node("PRRT_1")) && state.handled.isEmpty)
        #expect(state.round == nil)
        #expect(f.fileA == changed)
        await f.end()
    }

    // A person edits a listed file in the seconds between the result and the commit: no fix
    // commit goes, the row shows Needs you with the file, and the edit stays in the worktree.
    @Test func anEditBetweenTheResultAndTheCommitStopsTheFix() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let round = try await f.poll()
        await f.sessionWorks()
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let edited = Recorder<Bool>()
        f.github.onRead = { _ in
            guard edited.values.isEmpty, f.store.state.prs[f.pr]?.round?.phase == .posting
            else { return }
            edited.record(true)
            try? "person\n".write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        }
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    ["id": "PRRT_2", "outcome": "no-fix", "reply": "We keep it."],
                ], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(edited.values == [true])
        #expect(try await f.branch() == f.head)
        // The reply that needs no fix goes, and no "Fixed by" reply does.
        let other = try f.node("PRRT_2")
        #expect(f.writes.first == .replyToThread(thread: other, body: "We keep it."))
        let fixedBy = f.writes.contains {
            if case .replyToThread(_, let body) = $0 { body.hasPrefix("Fixed by") } else { false }
        }
        #expect(!fixedBy)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.waiting?.files == ["src/a.swift"])
        #expect(state.waitsForYou == RoundFailure.fixHadEdits.message(for: .request))
        #expect(state.held.contains(try f.node("PRRT_1")) && state.round == nil)
        #expect(state.waiting?.kind == .other)
        #expect(
            f.events.values == [
                "Bifrost didn't commit the agent's fix on \(f.pr.text). A file of it changed "
                    + "before Bifrost could commit it. src/a.swift"
            ])
        #expect(f.fileA == "person\n" && state.outbox == nil)
        await f.end()
    }

    // A person edits the listed file after the last check, right before git adds it: the commit
    // that git made goes back to changes, so the edit never goes to GitHub inside the fix.
    @Test func anEditWhileGitMakesTheFixCommitGoesBackToChanges() async throws {
        let runner = EditBeforeAddRunner()
        let f = try await RequestFixture(runner: runner)
        let round = try await f.poll()
        await f.sessionWorks()
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        runner.arm(file: f.worktree + "/src/a.swift", text: "person\n", before: 2)
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        #expect(await f.worktreeHead() == f.head && f.fileA == "person\n")
        #expect(f.store.state.prs[f.pr]?.waiting?.files == ["src/a.swift"])
        await f.end()
    }

    // A listed file of an own request changes after the read of its file (or while git makes the
    // commit): the commit goes back to changes, nothing is pushed, the outbox stays, and the run
    // at the next turn end commits the file as it is then.
    @Test(arguments: ["read", "add"])
    func anOwnRequestWhoseFileChangesGoesBackToChanges(_ when: String) async throws {
        let runner = EditBeforeAddRunner()
        let f = try await RequestFixture(runner: runner)
        _ = try await f.firstRound()
        let file = f.worktree + "/src/a.swift"
        if when == "add" {
            runner.arm(file: file, text: "person\n")
        } else {
            let edited = Recorder<Bool>()
            f.github.onRead = { _ in
                guard edited.values.isEmpty else { return }
                edited.record(true)
                try? "person\n".write(toFile: file, atomically: false, encoding: .utf8)
            }
        }
        try await f.personTurn {
            try "mine\n".write(toFile: file, atomically: false, encoding: .utf8)
            try f.writeOwnRequest(paths: ["src/a.swift"], message: "refactor: mine")
        }
        await waitUntil {
            f.store.state.prs[f.pr]?.outbox != nil && f.rounds.ownRuns[f.pr] == nil
        }
        #expect(try await f.branch() == f.head)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == "person\n" && f.store.state.prs[f.pr]?.waitsForYou == nil)
        #expect(f.store.state.prs[f.pr]?.outbox?.own == true)
        f.rounds.checkOwnRequest(f.pr)
        await f.ownEnded()
        let pushed = try await f.branch()
        #expect(
            await f.sourceGit(["log", "-1", "--format=%P %s", pushed.hex])
                == "\(f.head.hex) refactor: mine")
        #expect(await f.sourceGit(["show", "feat:src/a.swift"]) == "person")
        await f.end()
    }

    // A round that was posting when Bifrost quit still commits and pushes its fix after the
    // restart: the files of the worktree are changes of the round (marked at the start), not
    // edits of a person.
    @Test func aPostingRoundAfterARestartStillCommitsItsFix() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let (pr, head, item) = (f.pr, f.head, try f.node("PRRT_1"))
        let posts = [
            Posts.commit(["src/a.swift"]), Posts.push(), try Posts.reply("PRRT_1", nil),
            try Posts.resolve("PRRT_1"),
        ]
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30), headSHA: head,
                baseSHA: head, kind: .request, items: [item: RequestFixture.threadTime])
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
                seen: [item: RequestFixture.threadTime],
                posts: posts)
        }
        let restarted = f.restartedWrites()
        await restarted.resume(f.pr)
        let fix = try await f.branch()
        #expect(fix != f.head)
        #expect(f.writes.first == .replyToThread(thread: item, body: "Fixed by \(fix.short)"))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.outbox == nil && state.handled[item] != nil)
        await f.end()
    }

    // A round outbox that stays for Try again after a restart (a new RepoStore has no record of
    // the worktree): the stamps that the outbox keeps tell Claude's fix from a later edit of a
    // person. A clean fix commits and pushes again. An edit after the result stops it, and the
    // row shows Needs you with the file.
    @Test(arguments: [false, true])
    func aKeptOutboxAfterARestartTellsTheFixFromAnEdit(_ edit: Bool) async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let file = f.worktree + "/src/a.swift"
        try "fixed\n".write(toFile: file, atomically: false, encoding: .utf8)
        let (pr, head, item) = (f.pr, f.head, try f.node("PRRT_1"))
        let stamps = await f.repos.store.pathStamps(pr, ["src/a.swift"])
        if edit { try "person\n".write(toFile: file, atomically: false, encoding: .utf8) }
        let posts = [
            Posts.commit(["src/a.swift"]), Posts.push(), try Posts.reply("PRRT_1", nil),
            try Posts.resolve("PRRT_1"),
        ]
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30), headSHA: head,
                baseSHA: head, kind: .request, items: [item: RequestFixture.threadTime])
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
                seen: [item: RequestFixture.threadTime], posts: posts, stamps: stamps)
        }
        await f.restartedWrites().resume(f.pr)
        let state = try #require(f.store.state.prs[f.pr])
        if edit {
            #expect(try await f.branch() == f.head && f.writes.isEmpty)
            #expect(state.waiting?.files == ["src/a.swift"] && state.round == nil)
            #expect(f.fileA == "person\n")
        } else {
            let fix = try await f.branch()
            #expect(fix != f.head)
            #expect(f.writes.first == .replyToThread(thread: item, body: "Fixed by \(fix.short)"))
            #expect(state.outbox == nil && state.handled[item] != nil)
        }
        await f.end()
    }

    // An outbox of a version that saved no stamps, after a restart: only the files it lists count
    // as the round's, so a file of yours outlives the end of the round.
    @Test func anOldOutboxLeavesYourFiles() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        try f.write("src/a.swift", "fixed\n")
        try f.write("notes.txt", "work\n")
        let (pr, head, item) = (f.pr, f.head, try f.node("PRRT_1"))
        let posts = [
            Posts.commit(["src/a.swift"]), Posts.push(), try Posts.reply("PRRT_1", nil),
            try Posts.resolve("PRRT_1"),
        ]
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30), headSHA: head,
                baseSHA: head, kind: .request, items: [item: RequestFixture.threadTime])
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
                seen: [item: RequestFixture.threadTime], posts: posts, stamps: nil)
        }
        await f.restartedWrites().resume(f.pr)
        #expect(try await f.branch() != f.head)
        #expect(await f.repos.store.changedPaths(f.pr) == ["notes.txt"])
        await f.end()
    }

    // A fix with no stamps (a CI round's, or one of that old version), and somebody edited its file
    // after the agent's turn. Nothing is committed, so the edit never goes to GitHub in the fix.
    @Test func anEditAfterTheTurnStopsAFixWithNoStamps() async throws {
        let f = try await RequestFixture()
        _ = try await f.firstRound()
        let repos = f.repos.store
        try f.write("src/a.swift", "fixed\n")
        await repos.markTurn(f.pr, listed: ["src/a.swift"])
        try f.write("src/a.swift", "person\n")
        let result = try await f.writes(on: repos).commit(
            ["src/a.swift"], message: "fix: the file", head: f.head, pr: f.pr, own: false,
            stamps: nil)
        guard case .edited(["src/a.swift"]) = result else {
            Issue.record("The edit is in a commit: \(result)")
            return await f.end()
        }
        #expect(await f.worktreeHead() == f.head && f.fileA == "person\n")
        await f.end()
    }

    // Bifrost quit right after git made the fix's commit, somebody edited the file since, and git
    // can't take the commit back. Nothing goes to GitHub, the commit and the edit both stay, and
    // the row says the commit failed, not that the fix is back in the copy as changes.
    @Test func aCommitThatCantBeTakenBackAfterAQuitStays() async throws {
        let runner = EditBeforeAddRunner()
        let f = try await RequestFixture(runner: runner)
        _ = try await f.firstRound()
        let (pr, head, item, sent) = (f.pr, f.head, try f.node("PRRT_1"), f.writes)
        try f.write("src/a.swift", "fixed\n")
        let stamps = await f.repos.store.pathStamps(pr, ["src/a.swift"])
        try await f.repos.setup(["commit", "-q", "-am", "fix: the file"], in: f.worktree)
        let made = try #require(await f.worktreeHead())
        try f.write("src/a.swift", "person\n")
        var commit = Posts.commit(["src/a.swift"])
        commit.state = .sending
        let posts = [
            commit, Posts.push(), try Posts.reply("PRRT_1", nil), try Posts.resolve("PRRT_1"),
        ]
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30), headSHA: head,
                baseSHA: head, kind: .request, items: [item: RequestFixture.threadTime])
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
                seen: [item: RequestFixture.threadTime], posts: posts, stamps: stamps)
        }
        runner.failMixedReset(fromNow: true)
        await f.restartedWrites().resume(pr)
        #expect(try await f.branch() == head && f.writes == sent)
        #expect(await f.worktreeHead() == made && f.fileA == "person\n")
        let state = try #require(f.store.state.prs[pr])
        #expect(state.outbox == nil && state.held.contains(item) && state.waiting == nil)
        #expect(state.lastError == RoundFailure.commitFailed.message(for: .request))
        await f.end()
    }

    // Bifrost restarts in the turn of a round in which the user typed a request: the new start
    // has no record of the worktree, and Claude lists the file that the request edited. The
    // fix never takes that edit: no fix commit goes, the item waits in held, and the own request
    // waits for the user, alone on the head of the round.
    @Test func aRestartInTheTurnNeverLetsATypedRequestRideInTheFix() async throws {
        let f = try await RequestFixture()
        _ = try await f.poll()
        await f.sessionWorks()
        try await f.restart(freshRepoStore: true)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        let changed = RequestFixture.lineEleven("line eleven, renamed")
        try changed.write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try f.writeOwnRequest(paths: ["src/a.swift"], message: "refactor: rename line 11")
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        await f.ownEnded()
        try await f.ownWaits()
        let own = try #require(await f.worktreeHead())
        let log = await f.cloneGit(["log", "--format=%P|%s", "\(f.head.hex)..\(own.hex)"])
        #expect(log == "\(f.head.hex)|refactor: rename line 11")
        #expect(f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.held.contains(try f.node("PRRT_1")) && state.handled.isEmpty)
        await f.end()
    }

    // A fix that can't go, in a copy that keeps a file saved during the turn: the fix still leaves
    // the copy, so an own request never commits on top of it and takes it along.
    @Test func aFixThatDidntGoLeavesACopyThatStays() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("src/a.swift", RequestFixture.lineEleven("line eleven fixed"))
        try f.write("notes.txt", "work\n")
        let theirs = try await f.otherPush(lineEleven: "line eleven, theirs")
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == theirs)
        #expect(f.store.state.prs[f.pr]?.outbox == nil)
        #expect(await f.worktreeHead() == f.head)
        #expect(await f.repos.store.changedPaths(f.pr) == ["notes.txt"])
        await f.end()
    }

    // The stamps of an outbox are part of the stored file.
    @Test func theStampsOfAnOutboxSurviveTheStoredForm() async throws {
        let (head, item) = (try ReviewData.commit(), try ReviewData.node("PRRT_1"))
        let stamps = ["a.txt": PathStamp("/etc/hosts")]
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [item: Rows.at(-20)],
            posts: [Posts.commit(["a.txt"])], stamps: stamps)
        var dropped = DroppedFields()
        #expect(Outbox(stored: outbox.stored, dropped: &dropped) == outbox)
    }

    // A fix that did not go (a push conflict) leaves no local fix commit as the HEAD of the
    // worktree: it goes back to the head of the round, so the next own request pushes.
    @Test func aPushConflictMovesTheCopyBackToTheHeadOfTheRound() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try RequestFixture.lineEleven("line eleven, mine").write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let theirs = Recorder<CommitID>()
        f.github.onRead = { _ in
            guard theirs.values.isEmpty, f.store.state.prs[f.pr]?.round?.phase == .posting
            else { return }
            if let pushed = try? await f.otherPush(lineEleven: "line eleven, theirs") {
                theirs.record(pushed)
            }
        }
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == theirs.values.first)
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // Somebody resolved or deleted the conversation while the agent worked on it. The fix isn't
    // pushed and no reply goes: it's kept on a quiet card, with no notification, no failure and a
    // clean worktree. When GitHub doesn't say how the conversation is, or the user answered it, the
    // card waits for the user instead.
    @Test(arguments: ["resolved", "deleted", "answered", "unsaid"])
    func aFixForAConversationFinishedMeanwhileIsKept(_ how: String) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        let hit: OutgoingCheck.Hit? = how == "resolved" ? .token : nil
        try (hit == nil ? "fixed\n" : "ghp_" + String(repeating: "a", count: 36)).write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let mine = WritesData.Comment(
            id: "PRRC_M", login: WritesData.viewer, body: "Leave it.", at: Rows.at(-1))
        let resolved: Bool? = how == "unsaid" ? nil : how == "resolved"
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads(
                how == "deleted"
                    ? []
                    : [
                        WritesData.thread(
                            "PRRT_1", replies: how == "answered" ? [mine] : [], resolved: resolved)
                    ]))
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        let question = try #require(state.questions[try f.node("PRRT_1")])
        guard case .change(let held) = question.ask else {
            Issue.record("The fix isn't held.")
            return await f.end()
        }
        #expect(held.paths == ["src/a.swift"] && question.text == "fix: use the new name")
        #expect(question.checks == .passed && question.mayHold == hit)
        let isQuiet = how == "resolved" || how == "deleted"
        #expect(question.isQuiet == isQuiet && f.notices.values.isEmpty == isQuiet)
        #expect(
            question.line
                == (how == "unsaid"
                    ? ProposalTexts.uncheckedMeanwhile : ProposalTexts.finishedMeanwhile))
        #expect(state.lastError == nil && state.held.isEmpty && state.outbox == nil)
        #expect(await f.heldRefs().count == 1)
        #expect(await f.repos.store.changedPaths(f.pr) == [])
        await f.end()
    }

    // Such a fix leaves the copy too when a file saved during the turn keeps it from its reset, so
    // an own request never takes it along.
    @Test func aFixKeptForAFinishedConversationLeavesACopyThatStays() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("src/a.swift", "fixed\n")
        try f.write("notes.txt", "work\n")
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [], resolved: true)]))
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(await f.heldRefs().count == 1)
        #expect(await f.worktreeHead() == f.head)
        #expect(await f.repos.store.changedPaths(f.pr) == ["notes.txt"])
        await f.end()
    }

    // GitHub refuses the fix. The reply that has nothing to do with it still goes, and the fix
    // waits on a card with the reason, in the one notification of the round. Once GitHub takes it,
    // one click sends it, with no new session and no new turn. A file saved during the turn keeps
    // the copy from its reset, and the fix leaves it all the same, so an own request can't take it
    // along.
    @Test(arguments: [false, true])
    func aFixThatGitHubRefusesGoesLaterWithOneClick(copyStays: Bool) async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("src/a.swift", "fixed\n")
        if copyStays { try f.write("notes.txt", "work\n") }
        let hook = try f.refusePushes()
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    ["id": "PRRT_2", "outcome": "no-fix", "reply": "It's needed."],
                ], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        let (one, two) = (try f.node("PRRT_1"), try f.node("PRRT_2"))
        #expect(try await f.branch() == f.head)
        #expect(
            f.writes == [.replyToThread(thread: two, body: "It's needed."), .resolveThread(two)])
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.outbox == nil && state.held.isEmpty && state.lastError == nil)
        #expect(state.handled[two] != nil && state.waiting == nil)
        #expect(state.questions[one]?.line == ProposalTexts.notPushed(.refused("")))
        #expect(state.questions[one]?.checks == .passed)
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        #expect(f.events.values.contains { $0.contains("protected branch") })
        #expect(await f.worktreeHead() == f.head)
        #expect(await f.repos.store.changedPaths(f.pr) == (copyStays ? ["notes.txt"] : []))
        let held = try #require(try f.held("PRRT_1"))

        try FileManager.default.removeItem(atPath: hook)
        #expect(
            await f.rounds.applyProposals(f.pr, items: [one]) == [one: .done(pushed: held.commit)])
        #expect(try await f.branch() == held.commit)
        #expect(
            f.writes.suffix(2) == [
                .replyToThread(thread: one, body: "Fixed by \(held.commit.short)"),
                .resolveThread(one),
            ])
        #expect(f.bgRuns.count == 1 && f.prompts.sends.isEmpty)
        await f.end()
    }

    // The session lists a workflow in the round's own fix. Bifrost never pushes one by itself, so
    // the fix waits on a card instead of failing the round.
    @Test func aFixThatChangesAWorkflowWaitsOnACard() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write(RequestFixture.workflow, "permissions: read-all\n")
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]],
                commit: ["message": "ci: read-only", "paths": [.string(RequestFixture.workflow)]],
                checks: "none"))
        await ended(round)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(try f.held("PRRT_1")?.paths == [RequestFixture.workflow])
        #expect(state.questions[try f.node("PRRT_1")]?.line == ProposalTexts.workflowFix)
        #expect(state.lastError == nil && state.held.isEmpty)
        await f.end()
    }

    // Bifrost can't commit in a repository with a submodule, so the input says so before the agent
    // starts. When it changes a file all the same, the reply that needs no fix goes, nothing says
    // "Fixed by", and the file stays in the copy: the row names it, no later round or restart takes
    // it, and only Discard does.
    @Test func aRepositoryWithASubmoduleGetsItsRepliesAndKeepsTheFiles() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let head = try await f.addSubmodule()
        let round = try await f.poll()
        await f.sessionWorks()
        #expect(try f.inputFile()["canCommit"] == false)
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    ["id": "PRRT_2", "outcome": "no-fix", "reply": "It's needed."],
                ], commit: Self.fixCommit, checks: "passed", head: head))
        await ended(round)
        let (one, two) = (try f.node("PRRT_1"), try f.node("PRRT_2"))
        #expect(
            f.writes == [.replyToThread(thread: two, body: "It's needed."), .resolveThread(two)])
        #expect(try await f.branch() == head)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.held == [one] && state.handled[two] != nil && state.outbox == nil)
        let failure = RoundFailure.fixNotCommitted(.repositoryWithSubmodule)
        #expect(state.waitsForYou == failure.message(for: .request) && state.lastError == nil)
        #expect(state.waiting?.files == ["src/a.swift"] && state.waiting?.kind == .other)

        await ended(try await f.newThreads(["PRRT_1", "PRRT_2", "PRRT_3"]))
        try await f.restart(freshRepoStore: true)
        // The new start looks for an own request once, and Discard waits for that.
        try await f.personDone()
        #expect(f.fileA == "fixed\n")
        #expect(f.store.state.prs[f.pr]?.waitsForYou == failure.message(for: .request))
        #expect(await f.rounds.changesToDiscard(f.pr) == .files(["src/a.swift"]))
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .discarded)
        #expect(f.fileA == RequestFixture.lineEleven("line eleven"))
        await f.end()
    }

    // The user had the last word before they chose Address now, so the round's reply goes. Only a
    // reply they add while the round runs stops it, and then the conversation waits for them.
    @Test(arguments: [false, true])
    func handleNowRepliesWhereTheUserHadTheLastWord(answersMeanwhile: Bool) async throws {
        let f = try await RequestFixture()
        func mine(_ id: String, _ minutes: Double) -> WritesData.Comment {
            WritesData.Comment(
                id: id, login: WritesData.viewer, body: "Let me think.", at: Rows.at(minutes))
        }
        func show(_ replies: [WritesData.Comment]) {
            f.github.answers[RequestQueries.threadsName] = .success(
                WritesData.threads([WritesData.thread("PRRT_1", replies: replies)]))
        }
        show([mine("PRRC_M", -60)])
        await f.rounds.handle(f.pr, copilot: false)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.sessionWorks()
        if answersMeanwhile { show([mine("PRRC_M", -60), mine("PRRC_N", 5)]) }
        try await f.endTurn(
            result: f.result([["id": "PRRT_1", "outcome": "no-fix", "reply": "It's needed."]]))
        await ended(round)
        #expect(f.writes.isEmpty == answersMeanwhile)
        #expect(f.store.state.prs[f.pr]?.outbox == nil)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // Somebody pushed to a file of the fix while the agent worked: nobody knows that the fix still
    // fits, so it waits on a card for the user instead of going by itself.
    @Test func aFixToAFileSomebodyPushedToWaitsOnACard() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try RequestFixture.lineEleven("line eleven, mine").write(
            toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        let theirs = try await f.otherPush(lineEleven: "line eleven, theirs")
        try await f.followBranch()
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == theirs && f.writes.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        let question = try #require(state.questions[try f.node("PRRT_1")])
        #expect(question.thread == nil && question.line == ProposalTexts.pushedMeanwhile)
        #expect(state.lastError == nil && state.held.isEmpty)
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        await f.end()
    }

    // The writes stop before the commit (the PR closed in the seconds after the result): the fix
    // of Claude stays in the worktree, so a later round or the user can use it.
    @Test func aDropBeforeTheCommitKeepsTheFixInTheWorktree() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        f.github.onRead = { name in
            guard name == RequestQueries.contextName,
                f.store.state.prs[f.pr]?.round?.phase == .posting
            else { return }
            f.github.answers[RequestQueries.contextName] = .success(
                RequestFixture.context(head: f.head, state: "MERGED"))
        }
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        #expect(f.store.state.prs[f.pr]?.lastError == RoundFailure.prClosed.message(for: .request))
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == "fixed\n")
        await f.end()
    }

    // A fix commit with an edit of a person that git cannot move back stays as it is: no reset
    // removes the edit from the worktree, and nothing is pushed.
    @Test func aFailedMoveBackOfTheFixCommitRunsNoReset() async throws {
        let runner = EditBeforeAddRunner()
        let f = try await RequestFixture(runner: runner)
        let round = try await f.poll()
        await f.sessionWorks()
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        runner.arm(file: f.worktree + "/src/a.swift", text: "person\n", before: 2)
        runner.failMixedReset()
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        let at = try #require(await f.worktreeHead())
        #expect(at != f.head)
        #expect(
            await f.repos.gitOutput(["show", "\(at.hex):src/a.swift"], in: f.worktree) == "person")
        #expect(f.fileA == "person\n")
        await f.end()
    }

    // A restart in the turn of a round with no own request file: the clean fix of Claude still
    // commits and pushes on the new repo store, as the record of the end of the turn gives its
    // stamps.
    @Test func aRestartInTheTurnStillCommitsACleanFix() async throws {
        let f = try await RequestFixture()
        _ = try await f.poll()
        await f.sessionWorks()
        try await f.restart(freshRepoStore: true)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        try "fixed\n".write(toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]], commit: Self.fixCommit, checks: "passed"))
        await ended(round)
        let fix = try await f.branch()
        #expect(fix != f.head)
        #expect(f.writes.first == .replyToThread(
            thread: try f.node("PRRT_1"), body: "Fixed by \(fix.short)"))
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        await f.end()
    }
}

extension RequestRoundTests.Proposals {
    // A rework click goes wherever the other clicks go: with a round that a restart finds stopped
    // by the user, with Remove all clones while the round still waits in the queue, and at the
    // end of a round that was posting when Bifrost quit.
    @Test func aReworkClickGoesWithTheOtherClicks() async throws {
        let pr = try Rows.key("Owner-A/Repo-A#7")
        let f = try await RequestFixture { state in
            var prState = PRState()
            prState.reworkOnly = true
            prState.round = ActiveRound(
                phase: .preparing, startedAt: Rows.at(-5), at: Rows.at(-10), stoppedByUser: true,
                kind: .request)
            state.prs[pr] = prState
        }
        #expect(f.store.state.prs[pr]?.round == nil)
        #expect(f.store.state.prs[pr]?.reworkOnly == false)
        await f.store.update { state in
            state.prs[pr]?.reworkOnly = true
            state.queue.append(QueueEntry(pr: pr, kind: .request, at: Rows.now))
        }
        #expect(await f.rounds.removeAll { nil } == nil)
        #expect(f.store.state.queue.isEmpty && f.store.state.prs[pr]?.reworkOnly == false)
        await f.end()

        let item = try Rows.node("PRRT_1")
        let outbox = Outbox(
            headSHA: try ReviewData.commit(), mergeBase: try ReviewData.commit(),
            startedAt: Rows.at(-10), seen: [item: RequestFixture.threadTime],
            posts: [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")])
        let g = try await RequestFixture { state in
            var prState = PRState()
            prState.reworkOnly = true
            prState.outbox = outbox
            prState.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-5), at: Rows.at(-10),
                headSHA: outbox.headSHA, baseSHA: outbox.mergeBase, kind: .request,
                items: [item: RequestFixture.threadTime])
            state.prs[pr] = prState
        }
        await ended(g.rounds.queue.task(of: pr))
        #expect(g.store.state.prs[pr]?.round == nil && g.store.state.prs[pr]?.outbox == nil)
        #expect(g.store.state.prs[pr]?.reworkOnly == false)
        await g.end()
    }

    // The writes of a thread that the round's fix fixed: the "Fixed by" reply and the resolve.
    private static func fixed(_ item: NodeID, by fix: CommitID) -> [GitHubWrite] {
        [.replyToThread(thread: item, body: "Fixed by \(fix.short)"), .resolveThread(item)]
    }

    // A workflow change is held, never pushed: the fix of the other item goes as usual, and the
    // held commit moves onto the pushed fix, so it holds only its own file on top of it. Nothing
    // is written to GitHub for the held item, and its question keeps the change and its stat.
    @Test func aWorkflowChangeIsHeldAndNeverPushed() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("a.txt", "fixed\n")
        try f.write(RequestFixture.workflow, "permissions: read-all\n")
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    RequestFixture.proposal(
                        "PRRT_2", "change", RequestFixture.change([RequestFixture.workflow])),
                ],
                commit: ["message": "fix: add a", "paths": ["a.txt"]], checks: "passed"))
        await ended(round)
        let fix = try await f.branch()
        #expect(fix != f.head)
        #expect(await f.sourceGit(["diff", "--name-only", f.head.hex, fix.hex]) == "a.txt")
        #expect(await f.sourceGit(["for-each-ref", "refs/bifrost"]) == "")
        let held = try #require(try f.held("PRRT_2"))
        let two = try f.node("PRRT_2")
        #expect(held.base == fix && held.owner == two)
        #expect(held.paths == [RequestFixture.workflow])
        #expect(held.stat == DiffStat(files: 1, added: 1, removed: 0))
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: held.commit).name])
        #expect(await f.cloneGit(["rev-parse", held.commit.hex + "^"]) == fix.hex)
        #expect(
            await f.cloneGit(["diff", "--name-only", fix.hex, held.commit.hex])
                == RequestFixture.workflow)
        let question = try #require(f.store.state.prs[f.pr]?.questions[try f.node("PRRT_2")])
        #expect(question.text == RequestFixture.summary && question.line == RequestFixture.line)
        #expect(question.place == "src/a.swift line 12" && !question.outOfDate)
        let one = try f.node("PRRT_1")
        #expect(f.writes == Self.fixed(one, by: fix))
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.lastError == nil && state.held.isEmpty && state.handled[one] != nil)
        await f.end()
    }

    // With no fix there's no push, so the held change stays on the round's head, and the reset
    // after the turn leaves it whole, since it was made first.
    @Test func aHeldChangeWithNoFixStaysOnTheRoundHead() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write(RequestFixture.workflow, "permissions: read-all\n")
        try await f.endTurn(
            result: f.result([
                RequestFixture.proposal(
                    "PRRT_1", "change", RequestFixture.change([RequestFixture.workflow]))
            ]))
        await ended(round)
        let held = try #require(try f.held("PRRT_1"))
        #expect(held.base == f.head && held.paths == [RequestFixture.workflow])
        #expect(await f.cloneGit(["rev-parse", held.commit.hex + "^"]) == f.head.hex)
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: held.commit).name])
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/" + RequestFixture.workflow))
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        await f.end()
    }

    // A ticket edit for a key the PR doesn't name becomes a plain question with the summary as
    // its text, and the rest of the round goes ahead: the fix is pushed, replied to and resolved.
    @Test func aTicketKeyFromTheCommentBecomesAQuestionAndTheRoundGoesOn() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        f.github.answers[RequestQueries.contextName] = .success(
            RequestFixture.context(head: f.head, title: "PTF-0808 Preview the cache"))
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("a.txt", "fixed\n")
        let ticket: JSONValue = [
            "key": "OPS-1", "field": "criteria", "change": "drop the first criterion",
            "reply": "I've dropped it from the ticket.",
        ]
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    RequestFixture.proposal("PRRT_2", "ticket", ticket),
                ],
                commit: ["message": "fix: add a", "paths": ["a.txt"]], checks: "passed"))
        await ended(round)
        let question = try #require(f.store.state.prs[f.pr]?.questions[try f.node("PRRT_2")])
        #expect(question.ask == .question(.unrelatedTicket))
        #expect(question.text == RequestFixture.summary)
        let fix = try await f.branch()
        let one = try f.node("PRRT_1")
        #expect(fix != f.head)
        #expect(f.writes == Self.fixed(one, by: fix))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.handled[one] != nil && state.held.isEmpty && state.lastError == nil)
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        await f.end()
    }

    // One held change can cover two items: both questions hold the same commit, under one ref.
    @Test func aSharedChangeCoversBothItems() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write(RequestFixture.workflow, "permissions: read-all\n")
        try await f.endTurn(
            result: f.result([
                RequestFixture.proposal(
                    "PRRT_1", "change", RequestFixture.change([RequestFixture.workflow])),
                RequestFixture.proposal("PRRT_2", "change", ["sameAs": "PRRT_1"]),
            ]))
        await ended(round)
        let held = try #require(try f.held("PRRT_1"))
        #expect(try f.held("PRRT_2") == held)
        #expect(held.owner == (try f.node("PRRT_1")))
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: held.commit).name])
        #expect(f.notices.values == [.needsYou(f.pr, questions: 2)])
        await f.end()
    }

    // A held change Bifrost can't keep (here a file in a .claude folder) holds its item, and the
    // row says so with the rule the commit broke, not the fix commit's text, since other work
    // went. The file is nowhere else, so it stays in the copy, also after the reset of the fix, and
    // the row can discard it. The round's other items go: the fix and the other held change.
    @Test func aHeldChangeBifrostCantKeepHoldsItsItem() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2", "PRRT_3"])
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("a.txt", "fixed\n")
        try f.write(".claude/settings.json", "{}\n")
        try f.write(RequestFixture.workflow, "permissions: read-all\n")
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    RequestFixture.proposal(
                        "PRRT_2", "change", RequestFixture.change([".claude/settings.json"])),
                    RequestFixture.proposal(
                        "PRRT_3", "change", RequestFixture.change([RequestFixture.workflow])),
                ],
                commit: ["message": "fix: add a", "paths": ["a.txt"]], checks: "passed"))
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        let (one, two) = (try f.node("PRRT_1"), try f.node("PRRT_2"))
        #expect(state.held == [two] && state.questions[two] == nil)
        #expect(
            state.lastError
                == ProposalTexts.heldNotKept("Bifrost won't commit a file in a .claude folder."))
        #expect(state.round == nil && state.handled[one] != nil)
        #expect(state.waiting?.files == [".claude/settings.json"])
        #expect(state.waitsForYou == state.lastError)
        #expect(await f.repos.store.changedPaths(f.pr) == [".claude/settings.json"])
        let fix = try await f.branch()
        #expect(f.writes == Self.fixed(one, by: fix))
        let held = try #require(try f.held("PRRT_3"))
        #expect(held.base == fix)
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: held.commit).name])
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        await f.end()
    }

    // A PR that stays closed keeps its held changes for 30 days, long after its copy went. Then
    // the cards and every held ref go, and the Event log says how many proposals that was.
    @Test func aClosedPRDropsItsHeldRefs() async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        let ref = HeldRef(number: 7, commit: held.commit).name
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("CLOSED"))
        await leaveOut(f)
        for days in [1, 28] {
            try await f.pass(.seconds(days * 24 * 3600))
            await leaveOut(f)
            #expect(try f.held("PRRT_1") == held)
            #expect(await f.heldRefs() == [ref])
            #expect(!FileManager.default.fileExists(atPath: f.worktree))
        }
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty == true)
        #expect(await f.heldRefs().isEmpty)
        #expect(
            f.events.values == [
                "Reviews: \(f.pr.text) has been closed for 30 days, so Bifrost deleted 1 proposal.",
            ])
        await f.end()
    }

    // Ask for changes sends the notes back in a round of just that item, also with the automatic
    // rounds on and a new thread open: the input has the proposal with its held diff, no question
    // and the notes as the answer, and the round types into the session that made it. The click
    // waits in the state until the turn starts, and a second click on the card changes nothing.
    @Test func askForChangesQueuesAOneItemRoundWithTheNotes() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1", "PRRT_2"]))
        let (item, unknown) = (try f.node("PRRT_1"), try f.node("PRRT_9"))
        #expect(await f.rounds.rework(f.pr, item: item, notes: "  ") == false)
        #expect(await f.rounds.rework(f.pr, item: unknown, notes: "Why?") == false)
        let notes = "Keep write access on the release job."
        #expect(await f.rounds.rework(f.pr, item: item, notes: " \(notes) "))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.reworkOnly && state.questions[item]?.answer == notes)
        #expect(ReviewRounds.requestTrigger(state) == .rework)
        #expect(await f.rounds.rework(f.pr, item: item, notes: "Again.") == false)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        #expect(f.store.state.prs[f.pr]?.reworkOnly == false)
        let items = try f.inputItems()
        #expect(items.map { $0["id"] } == ["PRRT_1"])
        #expect(items[0]["question"] == .null && items[0]["answer"] == .string(notes))
        let proposal = try #require(items[0]["proposal"]?.object)
        #expect(proposal["kind"] == "change")
        #expect(proposal["summary"] == .string(RequestFixture.summary))
        let change = try #require(proposal["change"]?.object)
        #expect(change["paths"] == [.string(RequestFixture.workflow)])
        #expect(change["diff"]?.string?.contains("+permissions: read-all") == true)
        let reply = "It only needs read access, so I've left the release job alone."
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))]))
        await ended(round)
        let (after, two) = (try #require(f.store.state.prs[f.pr]), try f.node("PRRT_2"))
        #expect(after.questions[item]?.ask == .reply(reply))
        #expect(after.questions[two] == nil && after.handled[two] == nil && f.writes.isEmpty)
        await f.end()
    }

    // The rework round makes the change again on the head: the new held change replaces the old
    // one on the card, and the old commit's ref goes, so only the new one stays.
    @Test func aReworkReplacesTheHeldChangeAndDropsTheOldRef() async throws {
        let f = try await RequestFixture()
        let old = try await f.heldRound()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        // An earlier Apply's reply may be on GitHub, and the new proposal keeps that mark.
        await f.store.update { $0.prs[pr]?.questions[item]?.sentFrom = Rows.at(-5) }
        #expect(await f.rounds.rework(f.pr, item: item, notes: "Only the plan job, please."))
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/" + RequestFixture.workflow))
        try f.write(RequestFixture.workflow, "jobs:\n  plan:\n    permissions: read-all\n")
        try await f.endTurn(
            result: f.result([
                RequestFixture.proposal(
                    "PRRT_1", "change", RequestFixture.change([RequestFixture.workflow]))
            ]))
        await ended(round)
        let new = try #require(try f.held("PRRT_1"))
        #expect(new.commit != old.commit && new.base == f.head)
        #expect(new.stat == DiffStat(files: 1, added: 3, removed: 0))
        let question = try #require(f.store.state.prs[f.pr]?.questions[item])
        #expect(question.answer == nil && !question.outOfDate)
        #expect(question.sentFrom == Rows.at(-5))
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: new.commit).name])
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        await f.end()
    }

    // Redo it is only for a proposal that's out of date: it clears the mark and sends the redo
    // text as the answer. What comes back must stay a proposal, so a round that drops it to no
    // action is refused and holds the item.
    @Test func redoItAnswersWithTheRedoText() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        #expect(await f.rounds.rework(pr, item: item, notes: nil) == false)
        await f.store.update { $0.prs[pr]?.questions[item]?.outOfDate = true }
        #expect(await f.rounds.rework(pr, item: item, notes: nil))
        let question = try #require(f.store.state.prs[f.pr]?.questions[item])
        #expect(question.answer == ProposalRules.redoAnswer && !question.outOfDate)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        let items = try f.inputItems()
        #expect(items.count == 1 && items.first?["answer"] == .string(ProposalRules.redoAnswer))
        try await f.endTurnRefusedTwice(
            result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        let refusal = ResultRefusal("item 1 answers a proposal, so its outcome is needs-you")
        #expect(f.prompts.sends.last?.text == PRSessionArgs.correction(refusal))
        #expect(state.lastError == RoundFailure.badResult(refusal).message(for: .request))
        #expect(state.held == [item] && state.handled[item] == nil && f.writes.isEmpty)
        await f.end()
    }

    // A pick on a choices card goes back as the answer, with the choices in the input, and the
    // round turns it into a held reply that's ready to apply. Nothing is posted.
    @Test func aPickGoesBackAsTheAnswer() async throws {
        let f = try await RequestFixture()
        let first = try await f.poll()
        await f.sessionWorks()
        let pick = "Reply that it's not worth it for now"
        let choices: JSONValue = [
            ["label": "Add the cache to all six", "suggested": true], ["label": .string(pick)],
        ]
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "choices", choices)]))
        await ended(first)
        let item = try f.node("PRRT_1")
        #expect(await f.rounds.answerQuestions(f.pr, [item: .text(pick)]))
        let second = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        let items = try f.inputItems()
        #expect(items[0]["question"] == .null && items[0]["answer"] == .string(pick))
        let proposal = try #require(items[0]["proposal"]?.object)
        #expect(proposal["kind"] == "choices")
        #expect(
            proposal["choices"]
                == [
                    ["label": "Add the cache to all six", "suggested": true],
                    ["label": .string(pick), "suggested": false],
                ])
        let reply = "Thanks, but it'd only save a minute a run, so I'll leave it for now."
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))]))
        await ended(second)
        let question = try #require(f.store.state.prs[f.pr]?.questions[item])
        #expect(question.ask == .reply(reply) && question.answer == nil)
        #expect(f.writes.isEmpty)
        await f.end()
    }

    // I'll handle it on a held change handles the item and drops the ref of its commit, but a
    // change that another card still holds keeps its ref until that card goes too. No round
    // starts.
    @Test func illHandleItHandlesTheItemAndDropsItsRef() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let held = try await f.sharedRound()
        let (one, two) = (try f.node("PRRT_1"), try f.node("PRRT_2"))
        #expect(await f.rounds.answerQuestions(f.pr, [one: .handleMyself]))
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: held.commit).name])
        #expect(await f.rounds.answerQuestions(f.pr, [two: .handleMyself]))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.questions.isEmpty && state.handled[one] != nil && state.handled[two] != nil)
        #expect(await f.heldRefs().isEmpty)
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.store.state.queue.isEmpty)
        await f.end()
    }

    // Redo it on the second card of a shared change answers both cards and clears both out of
    // date marks, so neither is left to push the change the user sent back. The rework round
    // takes both, and one new held change with sameAs replaces the old one on both cards.
    @Test func aReworkOfASharedChangeAnswersEveryCardThatHoldsIt() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let old = try await f.sharedRound()
        let (pr, one, two) = (f.pr, try f.node("PRRT_1"), try f.node("PRRT_2"))
        await f.store.update { state in
            for id in [one, two] { state.prs[pr]?.questions[id]?.outOfDate = true }
        }
        #expect(await f.rounds.rework(pr, item: two, notes: nil))
        let state = try #require(f.store.state.prs[pr])
        for id in [one, two] {
            #expect(state.questions[id]?.answer == ProposalRules.redoAnswer)
            #expect(state.questions[id]?.outOfDate == false)
        }
        #expect(ProposalRules.sharing(old.commit, in: state).isEmpty)
        #expect(ProposalRules.applicable(state) { _ in true }.isEmpty)
        let round = try #require(f.rounds.queue.task(of: pr))
        await f.typedTurnWorks(sends: 1)
        let items = try f.inputItems()
        #expect(items.map { $0["id"] } == ["PRRT_1", "PRRT_2"])
        #expect(items.allSatisfy { $0["answer"] == .string(ProposalRules.redoAnswer) })
        try f.write(RequestFixture.workflow, "permissions: read-all\nname: ci\n")
        try await f.endTurn(
            result: f.result([
                RequestFixture.proposal(
                    "PRRT_1", "change", RequestFixture.change([RequestFixture.workflow])),
                RequestFixture.proposal("PRRT_2", "change", ["sameAs": "PRRT_1"]),
            ]))
        await ended(round)
        let (new, second) = (try #require(try f.held("PRRT_1")), try f.held("PRRT_2"))
        #expect(new.commit != old.commit && second == new)
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: new.commit).name])
        await f.end()
    }

    // A request job that already waits for an automatic round becomes the rework round, so the
    // notes still get their short round and the new thread waits for one of its own.
    @Test func aReworkTurnsAWaitingAutomaticRoundIntoARework() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let ready = f.rounds.queue.isReady
        f.rounds.queue.isReady = { _ in false }
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1", "PRRT_2"]))
        f.rounds.afterPoll(try f.answer(threads: ["PRRT_1", "PRRT_2"]))
        #expect(f.rounds.queue.waitingTrigger(of: f.pr, kind: .request) == .newWork)
        let item = try f.node("PRRT_1")
        #expect(await f.rounds.rework(f.pr, item: item, notes: "Only the plan job, please."))
        #expect(f.rounds.queue.waitingTrigger(of: f.pr, kind: .request) == .rework)
        #expect(f.store.state.queue.count { $0.pr == f.pr } == 1)
        f.rounds.queue.isReady = ready
        f.rounds.queue.wake()
        await waitUntil { f.rounds.queue.task(of: f.pr) != nil }
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        #expect(try f.inputItems().map { $0["id"] } == ["PRRT_1"])
        let reply = "It only needs read access."
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))]))
        await ended(round)
        let two = try f.node("PRRT_2")
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.questions[item]?.ask == .reply(reply) && state.handled[two] == nil)
        await f.end()
    }

    // A rework that could lose the notes, or push what the user sent back, is refused: a plain
    // question, a card that an Apply covers, a card the running round took, and a card that a
    // kept applying outbox holds, which a round would send first. I'll handle it on that last
    // card keeps the held ref the outbox still needs.
    @Test func aReworkIsRefusedWhereTheNotesWouldBeLost() async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        let (pr, item, plain) = (f.pr, try f.node("PRRT_1"), try f.node("PRRT_q"))
        await f.store.update { state in
            state.prs[pr]?.questions[plain] = Question(
                text: "The comment asks for a token.", ask: .question(.offLimits),
                place: "src/a.swift line 3", at: Rows.at(-30), seenUntil: Rows.at(-60))
        }
        #expect(await f.rounds.rework(pr, item: plain, notes: "Ignore it.") == false)
        // Each state refuses Ask for changes and a typed answer alike, so neither is lost.
        func refused() async -> Bool {
            let rework = await f.rounds.rework(pr, item: item, notes: "Smaller, please.")
            let answer = await f.rounds.answerQuestions(pr, [item: .text("Smaller, please.")])
            return !rework && !answer
        }
        f.rounds.applyItems[pr] = [item]
        #expect(await refused())
        f.rounds.applyItems[pr] = nil
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .running, startedAt: Rows.now, at: Rows.now, kind: .request,
                items: [item: RequestFixture.threadTime])
        }
        #expect(await refused())
        let outbox = Outbox(
            headSHA: held.base, mergeBase: held.base, startedAt: Rows.at(-5),
            seen: [item: RequestFixture.threadTime],
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .done,
                    write: .commit(paths: held.paths, message: held.message, commit: held.commit)),
                Posts.push(), try Posts.reply("PRRT_1", nil), try Posts.resolve("PRRT_1"),
            ], applying: true, stopped: true)
        await f.store.update { state in
            state.prs[pr]?.round = nil
            state.prs[pr]?.outbox = outbox
        }
        #expect(await refused())
        let state = try #require(f.store.state.prs[pr])
        #expect(state.questions[item]?.answer == nil && !state.reworkOnly)
        #expect(f.rounds.queue.task(of: pr) == nil && f.store.state.queue.isEmpty)
        #expect(await f.rounds.answerQuestions(pr, [item: .handleMyself]))
        #expect(await f.heldRefs() == [HeldRef(number: 7, commit: held.commit).name])
        await f.end()
    }

    // A rework round whose session ran when Bifrost quit still knows, after the restart, that the
    // item must stay a proposal: a no action result is no end, and the new proposal is.
    @Test func aReworkRoundAfterARestartStillMustPropose() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let item = try f.node("PRRT_1")
        #expect(await f.rounds.rework(f.pr, item: item, notes: "Only the plan job, please."))
        await f.typedTurnWorks(sends: 1)
        try await f.restart()
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.turnWaitSawWork()
        try f.result([["id": "PRRT_1", "outcome": "no-action"]]).write(to: try f.files().result)
        await f.show(.idle)
        let settle = f.deps.clock.now.offset + RoundEnd.settle
        await waitUntil {
            f.deps.clock.nextDeadline?.offset == settle
                || f.store.state.prs[f.pr]?.round?.phase != .running
        }
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        let reply = "It only needs read access."
        try f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))])
            .write(to: try f.files().result)
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.questions[item]?.ask == .reply(reply) && state.handled[item] == nil)
        await f.end()
    }

    // A round takes its items in the save that reads their questions for its input. A trusted
    // reviewer comments again on a held change's thread, the automatic round reads its input,
    // and Ask for changes or an answer in the window before its turn starts is refused, so
    // neither can be lost to that round's outcome.
    @Test func aClickWhileARoundPreparesItsInputIsRefused() async throws {
        let armed = Recorder<Bool>()
        let runner = GateRunner { args in
            !armed.values.isEmpty && args.contains("--literal-pathspecs") && args.contains("diff")
        }
        let f = try await RequestFixture(runner: runner)
        _ = try await f.heldRound()
        let item = try f.node("PRRT_1")
        armed.record(true)
        let later = Rows.at(-30)
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1"], replyAt: later))
        let reply = try Rows.comment("PRRT_1r", by: RequestFixture.member, at: later)
        f.rounds.afterPoll(
            Rows.answer(mine: [
                try Rows.pull(
                    "Owner-A/Repo-A#7", author: Rows.viewer,
                    threads: [
                        try Rows.thread(
                            "PRRT_1", by: RequestFixture.member, at: RequestFixture.threadTime,
                            replies: [reply])
                    ])
            ]))
        await runner.gate.waitUntilHolding()
        let round = try #require(f.store.state.prs[f.pr]?.round)
        #expect(round.phase == .preparing && round.items[item] != nil)
        #expect(await f.rounds.rework(f.pr, item: item, notes: "Smaller, please.") == false)
        #expect(await f.rounds.answerQuestions(f.pr, [item: .text("Smaller, please.")]) == false)
        #expect(f.store.state.prs[f.pr]?.questions[item]?.answer == nil)
        let task = try #require(f.rounds.queue.task(of: f.pr))
        runner.gate.openAll()
        await f.typedTurnWorks(sends: 1)
        let items = try f.inputItems()
        #expect(items.map { $0["id"] } == ["PRRT_1"] && items.first?["answer"] == .null)
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(task)
        await f.end()
    }

    // A rework asked for while another round runs keeps its click when that round fails, and
    // when Bifrost quits before the first poll, the running round goes on first while the
    // rework's entry waits: once it ends, the rework still runs as one, with only its item.
    @Test func aReworkDuringAnotherRoundSurvivesItsFailureAndARestart() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        _ = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        let (one, two) = (try f.node("PRRT_1"), try f.node("PRRT_2"))
        #expect(f.store.state.prs[f.pr]?.round?.items.keys.map(\.text) == ["PRRT_2"])
        let notes = "Only the plan job, please."
        #expect(await f.rounds.rework(f.pr, item: one, notes: notes))
        try await f.restart(beforeFirstPoll: true)
        #expect(f.store.state.queue.count == 1 && f.store.state.prs[f.pr]?.reworkOnly == true)
        await f.turnWaitSawWork()
        try await f.endTurnRefused(result: f.result([["id": "PRRT_9", "outcome": "no-action"]]))
        await f.typedTurnWorks(sends: 2)
        #expect(f.rounds.queue.runningJob(of: f.pr)?.trigger == .rework)
        #expect(f.store.state.queue.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.held == [two] && state.lastError != nil)
        let items = try f.inputItems()
        #expect(items.map { $0["id"] } == ["PRRT_1"] && items.first?["answer"] == .string(notes))
        let round = try #require(f.rounds.queue.task(of: f.pr))
        let reply = "It only needs read access."
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))]))
        await ended(round)
        #expect(f.store.state.prs[f.pr]?.questions[one]?.ask == .reply(reply))
        await f.end()
    }

    // A rework of a shared change is all or nothing: while one card of it is busy, neither is
    // answered. A card whose thread the last poll shows resolved isn't work for any round, so a
    // rework doesn't answer it and a click on it does nothing, but its question goes in the same
    // save, so it can't push the change the user sent back, and its hold on the commit goes once
    // nothing needs it. Nothing marks it handled, so it's new work again if its thread reopens.
    // Apply never pushes a commit an answered card holds, from any card.
    @Test func aReworkTakesTheWholeGroupOrNothingAndLeavesAResolvedCard() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        _ = try await f.sharedRound()
        let (pr, one, two) = (f.pr, try f.node("PRRT_1"), try f.node("PRRT_2"))
        let notes = "Only the plan job, please."
        f.rounds.applyItems[pr] = [two]
        #expect(await f.rounds.rework(pr, item: one, notes: notes) == false)
        var state = try #require(f.store.state.prs[pr])
        #expect(state.questions.values.allSatisfy { $0.answer == nil } && !state.reworkOnly)
        f.rounds.applyItems[pr] = nil
        // The backstop: with the first card sent back, the second can't push their commit.
        await f.store.update { $0.prs[pr]?.questions[one]?.answer = notes }
        #expect(await f.rounds.proposals.apply(pr, item: two) == .notNow(.changed))
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        await f.store.update { $0.prs[pr]?.questions[one]?.answer = nil }
        let resolved = Rows.answer(mine: [
            try Rows.pull(
                "Owner-A/Repo-A#7", author: Rows.viewer,
                threads: [
                    try Rows.thread("PRRT_1", by: RequestFixture.member),
                    try Rows.thread("PRRT_2", by: RequestFixture.member, resolved: true),
                ])
        ])
        f.rounds.answer = { resolved }
        #expect(await f.rounds.rework(pr, item: two, notes: notes) == false)
        #expect(await f.rounds.answerQuestions(pr, [two: .text(notes)]) == false)
        // An earlier Apply's reply to the second card may be on GitHub.
        await f.store.update { $0.prs[pr]?.questions[two]?.sentFrom = Rows.at(-5) }
        #expect(await f.rounds.rework(pr, item: one, notes: notes))
        state = try #require(f.store.state.prs[pr])
        #expect(state.questions[one]?.answer == notes && state.questions[two] == nil)
        #expect(state.handled[two] == nil && !state.held.contains(two))
        #expect(state.keptSentFrom[two]?.from == Rows.at(-5))
        let round = try #require(f.rounds.queue.task(of: pr))
        await f.typedTurnWorks(sends: 1)
        #expect(try f.inputItems().map { $0["id"] } == ["PRRT_1"])
        let reply = "It only needs read access."
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))]))
        await ended(round)
        #expect(await f.heldRefs().isEmpty)
        #expect(await f.rounds.applyProposals(pr, items: [two]) == [two: .notNow(.changed)])
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        // The thread reopens: with no question, handled mark or hold, it's new work.
        let reopened = try #require(try f.answer(threads: ["PRRT_2"]).mine.first)
        state = try #require(f.store.state.prs[pr])
        let open = OpenItems(
            threads: reopened.threads, reviews: [], comments: [], viewer: Rows.viewer,
            state: state, baseline: [], since: f.store.state.fixFrom)
        #expect(open.work.map(\.id) == [two])
        // Its next question takes the mark back, so its Apply still looks on GitHub first.
        let next = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 2)
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_2", "reply", .string(reply))]))
        await ended(next)
        state = try #require(f.store.state.prs[pr])
        #expect(state.questions[two]?.sentFrom == Rows.at(-5) && state.keptSentFrom.isEmpty)
        await f.end()
    }

    // A round leaves a proposal, the next one fails, and another session then finishes both
    // conversations on GitHub. Bifrost restarts, and GitHub's first answers fail, are cut or don't
    // say whether a conversation is resolved, so everything stays as it was. The first whole answer
    // ends it: nothing is pending, no failure shows and the PR can merge. The proposal is kept, and
    // Bifrost sent nothing and started nothing on the way.
    @Test func workFinishedOnGitHubAfterAFailedRoundLetsThePRMerge() async throws {
        let f = try await RequestFixture()
        let held = try await f.heldRound()
        let failing = try await f.newThreads(["PRRT_1", "PRRT_2"])
        await f.typedTurnWorks(sends: 1)
        await f.show(.waiting, waitingFor: "permission")
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(failing)
        let (pr, one, two) = (f.pr, try f.node("PRRT_1"), try f.node("PRRT_2"))
        let failed = try #require(f.store.state.prs[pr])
        let reason = RoundFailure.blocked.message(for: .request)
        #expect(failed.lastError == reason && failed.held == [two])
        let notices = f.notices.values.count

        try await f.restartFromFile()
        func answer(_ resolved: Bool?, cut: Bool = false) throws -> Data {
            try PollData.mine(
                head: f.head,
                threads: cut
                    ? []
                    : ["PRRT_1", "PRRT_2"].map { PollData.Thread(id: $0, resolved: resolved) },
                cut: cut)
        }
        f.github.queued["poll"] = [
            .failure(.timedOut), .success(try answer(true, cut: true)), .success(try answer(nil)),
        ]
        f.github.answers["poll"] = .success(try answer(true))
        let watcher = await f.watch()
        #expect(watcher.mine.isEmpty && f.store.state.prs[pr] == failed)
        for _ in 1...2 {
            await f.poll(watcher)
            let row = try #require(watcher.mine.first)
            #expect(
                row.mineState?.claude == .proposals(proposals: 1, questions: 0, reason: reason))
            #expect(f.store.state.prs[pr] == failed)
        }

        await f.poll(watcher)
        let row = try #require(watcher.mine.first)
        guard case .readyToMerge(let offer)? = row.mineState?.claude else {
            Issue.record("The row says \(row.status) and offers no Merge.")
            await f.end()
            return
        }
        #expect(offer.head == f.head && !f.rounds.isBusy(pr) && !watcher.attention)
        let state = try #require(f.store.state.prs[pr])
        #expect(ProposalRules.openCounts(state).proposals == 0 && state.lastError == nil)
        #expect(state.questions[one]?.ask == .change(held))
        #expect(await f.heldRefs().count == 1)
        #expect(try await f.branch() == f.head && f.writes.isEmpty)
        #expect(f.bgRuns.count == 1 && f.prompts.sends.count == 1)
        #expect(f.notices.values.count == notices && f.store.state.queue.isEmpty)
        watcher.stop()
        await f.end()
    }

    // A conversation that fell off the poll's newest ones is asked for by its ID, in one small
    // read, and only while something waits on it: not when the poll lists it, not with a whole list
    // and not once it's resolved. A read that fails changes nothing.
    @Test func aConversationThePollLeavesOutIsAskedForByItsID() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        await f.store.update { $0.autoFixConsent = false }
        let other = PollData.Thread(id: "PRRT_9", resolved: true)
        func asked() -> Int { f.github.calls.count { $0 == .read(ThreadQueries.name) } }
        func answer(_ resolved: Bool) -> Data {
            ReviewData.json([
                "data": ["nodes": [["id": "PRRT_1", "isResolved": .bool(resolved)], .null]]
            ])
        }
        let whole = try PollData.mine(head: f.head, threads: [other])
        let listed = try PollData.mine(
            head: f.head, threads: [other, PollData.Thread(id: "PRRT_1", resolved: false)],
            cut: true)
        f.github.queued["poll"] = [.success(whole), .success(listed)]
        f.github.answers["poll"] = .success(
            try PollData.mine(head: f.head, threads: [other], cut: true))
        let watcher = await f.watch()
        await f.poll(watcher)
        #expect(asked() == 0)
        await f.poll(watcher)
        #expect(asked() == 1 && f.store.state.prs[pr]?.questions[item]?.thread == nil)
        f.github.answers[ThreadQueries.name] = .success(answer(false))
        await f.poll(watcher)
        #expect(asked() == 2 && f.store.state.prs[pr]?.questions[item]?.thread == nil)
        f.github.answers[ThreadQueries.name] = .success(answer(true))
        await f.poll(watcher)
        #expect(asked() == 3 && f.store.state.prs[pr]?.questions[item]?.isQuiet == true)
        await f.poll(watcher)
        #expect(asked() == 3 && f.store.state.prs[pr]?.questions[item]?.isQuiet == true)
        // A failed round held a PR comment. Once GitHub says that it's no conversation, nothing
        // asks for it again.
        let comment = try f.node("IC_9")
        await f.store.update { state in
            state.prs[pr]?.lastError = "The session ended."
            state.prs[pr]?.held = [comment]
        }
        // An answer that doesn't find it proves nothing, so it's asked for again.
        for (node, count) in [(.null, 4), ([:], 5), ([:], 5)] as [(JSONValue, Int)] {
            f.github.answers[ThreadQueries.name] = .success(
                ReviewData.json(["data": ["nodes": [node]]]))
            await f.poll(watcher)
            #expect(asked() == count && f.store.state.prs[pr]?.held == [comment])
        }
        watcher.stop()
        await f.end()
    }

    // I'll handle it keeps the question's sentFrom mark aside, so when a trusted reviewer comments
    // again and the round proposes a reply once more, its Apply still looks on GitHub first.
    @Test func illHandleItKeepsTheSentFromForTheItemsNextQuestion() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        await f.store.update { $0.prs[pr]?.questions[item]?.sentFrom = Rows.at(-5) }
        #expect(await f.rounds.answerQuestions(pr, [item: .handleMyself]))
        #expect(f.store.state.prs[pr]?.keptSentFrom[item]?.from == Rows.at(-5))
        let later = Rows.at(-30)
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1"], replyAt: later))
        let comment = try Rows.comment("PRRT_1r", by: RequestFixture.member, at: later)
        f.rounds.afterPoll(
            Rows.answer(mine: [
                try Rows.pull(
                    "Owner-A/Repo-A#7", author: Rows.viewer,
                    threads: [
                        try Rows.thread(
                            "PRRT_1", by: RequestFixture.member, at: RequestFixture.threadTime,
                            replies: [comment])
                    ])
            ]))
        await waitUntil { f.rounds.queue.task(of: pr) != nil }
        let round = try #require(f.rounds.queue.task(of: pr))
        await f.typedTurnWorks(sends: 1)
        let reply = "It only needs read access."
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))]))
        await ended(round)
        let state = try #require(f.store.state.prs[pr])
        #expect(state.questions[item]?.ask == .reply(reply))
        #expect(state.questions[item]?.sentFrom == Rows.at(-5) && state.keptSentFrom.isEmpty)
        await f.end()
    }

    // A round that's posting saved its outcome already, so a rework of one of its new cards is a
    // later click it never took: its failure keeps the click, while a round that runs and took
    // the answered item spends it.
    @Test func aPostingRoundNeverSpendsAReworkItDidntTake() async throws {
        let f = try await RequestFixture()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        func fail(_ phase: RoundPhase) async {
            await f.store.update { state in
                var prState = PRState()
                prState.questions[item] = Question(
                    text: "Keep it?", ask: .reply("Ok."), place: "src/a.swift", at: Rows.at(-30),
                    answer: "Shorter, please.", seenUntil: Rows.at(-60))
                prState.reworkOnly = true
                prState.round = ActiveRound(
                    phase: phase, startedAt: Rows.now, at: Rows.now, kind: .request,
                    items: [item: RequestFixture.threadTime])
                state.prs[pr] = prState
            }
            await f.rounds.failRequest(pr, .prClosed, hold: [])
        }
        await fail(.posting)
        #expect(f.store.state.prs[pr]?.reworkOnly == true)
        await fail(.running)
        #expect(f.store.state.prs[pr]?.reworkOnly == false)
        await f.end()
    }

    // An item whose new held change the round can't keep loses its question, but not the mark of
    // a reply an earlier Apply may have sent: Try again's round gives that back to the item's next
    // question, so its Apply still looks on GitHub first.
    @Test func aHeldItemKeepsItsSentFromForItsNextQuestion() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        await f.store.update { $0.prs[pr]?.questions[item]?.sentFrom = Rows.at(-5) }
        #expect(await f.rounds.rework(pr, item: item, notes: "Only the plan job, please."))
        let rework = try #require(f.rounds.queue.task(of: pr))
        await f.typedTurnWorks(sends: 1)
        try f.write(".claude/settings.json", "{}\n")
        try await f.endTurn(
            result: f.result([
                RequestFixture.proposal(
                    "PRRT_1", "change", RequestFixture.change([".claude/settings.json"]))
            ]))
        await ended(rework)
        var state = try #require(f.store.state.prs[pr])
        #expect(state.questions[item] == nil && state.held == [item])
        #expect(state.keptSentFrom[item]?.from == Rows.at(-5))
        // The file stays in the copy until the user discards it, and only then a round can start.
        #expect(state.waiting?.files == [".claude/settings.json"])
        // With no question asked nothing is named, so nothing goes and nothing says it did.
        let lines = f.events.values
        #expect(await f.rounds.discardChanges(pr, click: UserClick()) == .notNow)
        #expect(f.events.values == lines && f.store.state.prs[pr]?.waiting != nil)
        #expect(await f.rounds.changesToDiscard(pr) == .files([".claude/settings.json"]))
        #expect(await f.rounds.discardChanges(pr, click: UserClick()) == .discarded)
        #expect(f.store.state.prs[pr]?.waiting == nil)
        await f.rounds.tryAgain(pr)
        let again = try #require(f.rounds.queue.task(of: pr))
        await f.typedTurnWorks(sends: 2)
        let reply = "It only needs read access."
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "reply", .string(reply))]))
        await ended(again)
        state = try #require(f.store.state.prs[pr])
        #expect(state.questions[item]?.ask == .reply(reply))
        #expect(state.questions[item]?.sentFrom == Rows.at(-5) && state.keptSentFrom.isEmpty)
        await f.end()
    }

    // A round that commits a fix and holds a change puts the held files back to its head, since
    // the held change sits in a commit of its own: only the fix stays for its commit, so an own
    // request after the round can't push the held change without an Apply, and a restart wouldn't
    // see the files as a person's changes. A person types into the session after the turn, so the
    // reset after the commit waits and only the put-back can clear the held files.
    @Test func aCommittingRoundPutsItsHeldFilesBack() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let round = try await f.poll()
        await f.sessionWorks()
        f.github.onRead = { _ in
            f.github.onRead = nil
            await f.show(.busy)
        }
        try f.write("a.txt", "fixed\n")
        try f.write("src/a.swift", RequestFixture.lineEleven("line eleven, held"))
        try f.write("b.txt", "held\n")
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    RequestFixture.proposal(
                        "PRRT_2", "change", RequestFixture.change(["b.txt", "src/a.swift"])),
                ],
                commit: ["message": "fix: add a", "paths": ["a.txt"]], checks: "passed"))
        await ended(round)
        let fix = try await f.branch()
        #expect(fix != f.head)
        let held = try #require(try f.held("PRRT_2"))
        #expect(held.paths == ["b.txt", "src/a.swift"] && held.base == fix)
        #expect(f.fileA == RequestFixture.lineEleven("line eleven"))
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/b.txt"))
        #expect(await f.repos.store.changedPaths(f.pr) == [])
        // An own request that lists the held files finds nothing changed to commit.
        try await f.personTurn { try f.writeOwnRequest(paths: ["b.txt"], head: fix) }
        await f.ownEnded()
        let refusal = ResultRefusal("path 1 of the commit did not change")
        #expect(f.store.state.prs[f.pr]?.waitsForYou == OwnRequestStop.badFile(refusal).message)
        #expect(try await f.branch() == fix)
        await f.end()
    }

    // A round that settles an item with no action keeps its question's sentFrom mark aside, as I'll
    // handle it does, so a later question of the item still looks on GitHub before it posts.
    @Test func aNoActionKeepsTheSentFromAside() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        await f.store.update { $0.prs[pr]?.questions[item]?.sentFrom = Rows.at(-5) }
        let later = Rows.at(-30)
        f.github.answers[RequestQueries.threadsName] = .success(
            RequestFixture.threads(["PRRT_1"], replyAt: later))
        let comment = try Rows.comment("PRRT_1r", by: RequestFixture.member, at: later)
        f.rounds.afterPoll(
            Rows.answer(mine: [
                try Rows.pull(
                    "Owner-A/Repo-A#7", author: Rows.viewer,
                    threads: [
                        try Rows.thread(
                            "PRRT_1", by: RequestFixture.member, at: RequestFixture.threadTime,
                            replies: [comment])
                    ])
            ]))
        await waitUntil { f.rounds.queue.task(of: pr) != nil }
        let round = try #require(f.rounds.queue.task(of: pr))
        await f.typedTurnWorks(sends: 1)
        try await f.endTurn(result: f.result([["id": "PRRT_1", "outcome": "no-action"]]))
        await ended(round)
        let state = try #require(f.store.state.prs[pr])
        #expect(state.handled[item] != nil && state.questions[item] == nil)
        #expect(state.keptSentFrom[item]?.from == Rows.at(-5))
        await f.end()
    }

    // A round with only proposals puts the files of its kept change back while a person types into
    // the session, when the reset after the turn waits. The file of a change Bifrost couldn't keep
    // is nowhere else, so that one stays.
    @Test func aProposalsOnlyRoundPutsItsHeldFilesBackWhileAPersonTypes() async throws {
        let f = try await RequestFixture(threads: ["PRRT_1", "PRRT_2"])
        let round = try await f.poll()
        await f.sessionWorks()
        f.github.onRead = { _ in
            f.github.onRead = nil
            await f.show(.busy)
        }
        try f.write("b.txt", "held\n")
        try f.write(".claude/settings.json", "{}\n")
        try await f.endTurn(
            result: f.result([
                RequestFixture.proposal("PRRT_1", "change", RequestFixture.change(["b.txt"])),
                RequestFixture.proposal(
                    "PRRT_2", "change", RequestFixture.change([".claude/settings.json"])),
            ]))
        await ended(round)
        let held = try #require(try f.held("PRRT_1"))
        #expect(held.paths == ["b.txt"] && held.base == f.head)
        #expect(f.store.state.prs[f.pr]?.held == [try f.node("PRRT_2")])
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/b.txt"))
        #expect(await f.repos.store.changedPaths(f.pr) == [".claude/settings.json"])
        await f.show(.idle)
        await f.end()
    }

    // The scope reason of a refused Apply goes once no pending card holds a workflow change, so
    // I'll handle it on the last one doesn't leave a red Error with nothing to apply.
    @Test func illHandleItClearsAWorkflowScopeReason() async throws {
        let f = try await RequestFixture()
        _ = try await f.heldRound()
        let (pr, item) = (f.pr, try f.node("PRRT_1"))
        await f.store.update { $0.prs[pr]?.lastError = ProposalTexts.noWorkflowScope }
        #expect(await f.rounds.answerQuestions(pr, [item: .handleMyself]))
        #expect(f.store.state.prs[pr]?.lastError == nil)
        await f.end()
    }
}

// The case of TicketPrepTests that needs a real round, so it lives next to the round fixture.
extension TicketPrepTests {
    // A round leaves a ticket proposal for the PR's own ticket, and right after it the rounds ask
    // the board for the field's text now and after the change, so the card can show both.
    @Test(.tags(.realProcess)) func aTicketProposalGetsItsTextsAfterTheRound() async throws {
        let f = try await RequestFixture()
        let board = FakeTicketBoard()
        board.texts["PTF-0808"] = Self.texts
        f.rounds.board = board
        f.github.answers[RequestQueries.contextName] = .success(
            RequestFixture.context(head: f.head, title: "PTF-0808 Preview the cache"))
        let round = try await f.poll()
        await f.sessionWorks()
        let reply = "I've added the exception to the ticket."
        let ticket: JSONValue = [
            "key": "PTF-0808", "field": "criteria", "change": .string(Self.change),
            "reply": .string(reply),
        ]
        try await f.endTurn(
            result: f.result([RequestFixture.proposal("PRRT_1", "ticket", ticket)]))
        await ended(round)
        await ended(f.rounds.ticketPreps[f.pr])
        let question = try #require(f.store.state.prs[f.pr]?.questions[try f.node("PRRT_1")])
        let edit = TicketEdit(
            key: "PTF-0808", field: .criteria, change: Self.change, reply: reply,
            texts: Self.texts)
        #expect(question.ask == .ticket(edit))
        #expect(board.calls == [.prepare(key: "PTF-0808", field: .criteria, change: Self.change)])
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        await f.end()
    }
}

extension RequestRoundTests.Credit {
    // The AI credit a session writes, in the fix's message, a held change's message and a reply.
    static let credit =
        "\n\n\u{1F916} Generated with [Claude Code](https://claude.com/claude-code)"
        + "\n\nCo-Authored-By: Claude <noreply@anthropic.com>"

    // A session's AI credit reaches neither the branch, the held commit nor GitHub. With "Add an
    // AI co-author line to commits" on, the fix and the held commit each carry exactly one trailer
    // of Bifrost's, for the model of request sessions, and the reply still carries none.
    @Test(arguments: [false, true])
    func theSessionsCreditNeverReachesACommitOrAReply(_ on: Bool) async throws {
        let f = try await RequestFixture(
            config: ReviewsConfig(aiCoAuthor: on, requestModel: .opus),
            threads: ["PRRT_1", "PRRT_2", "PRRT_3"])
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("a.txt", "fixed\n")
        try f.write(RequestFixture.workflow, "permissions: read-all\n")
        let change: JSONValue = [
            "message": .string("ci: read-only jobs" + Self.credit),
            "paths": [.string(RequestFixture.workflow)],
        ]
        let reply: JSONValue = .string("We keep it." + Self.credit)
        try await f.endTurn(
            result: f.result(
                [
                    ["id": "PRRT_1", "outcome": "fixed"],
                    RequestFixture.proposal("PRRT_2", "change", change),
                    ["id": "PRRT_3", "outcome": "no-fix", "reply": reply],
                ],
                commit: ["message": .string("fix: add a" + Self.credit), "paths": ["a.txt"]],
                checks: "passed"))
        await ended(round)
        let trailer = on ? "\n\n" + CoAuthor(.opus).trailer : ""
        let fix = try await f.branch()
        #expect(fix != f.head)
        #expect(await f.sourceGit(["log", "-1", "--format=%B", fix.hex]) == "fix: add a" + trailer)
        let held = try #require(try f.held("PRRT_2"))
        #expect(
            await f.cloneGit(["log", "-1", "--format=%B", held.commit.hex])
                == "ci: read-only jobs" + trailer)
        let one = try f.node("PRRT_1")
        let three = try f.node("PRRT_3")
        #expect(
            f.writes == [
                .replyToThread(thread: one, body: "Fixed by \(fix.short)"), .resolveThread(one),
                .replyToThread(thread: three, body: "We keep it."), .resolveThread(three),
            ])
        await f.end()
    }

    // An own request's commit loses the session's credit too, and with the setting on it names
    // the standard model as just Claude, since Bifrost can't tell which model that is.
    @Test func anOwnRequestNamesTheCoAuthorWithTheSettingOn() async throws {
        let f = try await RequestFixture(config: ReviewsConfig(aiCoAuthor: true))
        _ = try await f.firstRound()
        try await f.personTurn {
            try RequestFixture.lineEleven("line eleven, renamed").write(
                toFile: f.worktree + "/src/a.swift", atomically: false, encoding: .utf8)
            try f.writeOwnRequest(
                paths: ["src/a.swift"], message: "refactor: rename line 11" + Self.credit)
        }
        await f.ownEnded()
        let pushed = try await f.branch()
        #expect(pushed != f.head)
        #expect(
            await f.sourceGit(["log", "-1", "--format=%B", pushed.hex])
                == "refactor: rename line 11\n\n" + CoAuthor(.standard).trailer)
        await f.end()
    }
}

// What Bifrost sees, and what can happen, while it looks at the copy of a PR that merged or closed.
extension RequestRoundTests.Looks {
    private func goes(_ f: RequestFixture, _ state: String) {
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(state))
    }

    // Run the step once: before or after the command number `at` that holds the word.
    private func once(
        _ runner: StepRunner, _ word: String, at: Int = 1, ended: Bool,
        _ step: @escaping @MainActor @Sendable () async -> Void
    ) {
        let seen = Mutex(0)
        runner.onCommand { arguments, done in
            guard arguments.contains(word), done == ended,
                seen.withLock({ $0 += 1; return $0 == at })
            else { return }
            await step()
        }
    }

    private func commit(_ f: RequestFixture, _ path: String) async throws {
        try await f.repos.setup(["add", path], in: f.worktree)
        try await f.repos.setup(["commit", "-q", "-m", "local"], in: f.worktree)
    }

    // The round of the PR ended. A round that doesn't end fails the test here.
    private func stopped(_ f: RequestFixture) async throws {
        await waitUntil { f.store.state.prs[f.pr]?.round == nil }
        try #require(f.store.state.prs[f.pr]?.round == nil)
    }

    private func keepsEverything(_ f: RequestFixture) {
        #expect(FileManager.default.fileExists(atPath: f.worktree + "/src/a.swift"))
        #expect(f.store.state.prs[f.pr]?.requestSession != nil)
        #expect(!f.deps.calls.claudeRuns.contains { $0.first == "rm" })
    }

    // You start a turn in the session of a merged PR while git reads the copy. The rows don't have
    // the turn yet, so only a fresh list shows it.
    @Test func aTurnThatStartsDuringTheLookKeepsAMergedCopy() async throws {
        let runner = StepRunner()
        let f = try await fixtureWithSession(runner: runner)
        goes(f, "MERGED")
        once(runner, "status", ended: true) {
            f.deps.lists.active = [f.entry(.busy)]
        }
        await leaveOut(f)
        keepsEverything(f)
        #expect(f.store.state.prs[f.pr]?.questions.isEmpty == false && f.events.values.isEmpty)
        await f.end()
    }

    // You commit a file of a merged PR's copy while Bifrost looks at it. The first read sees the
    // file and a later one doesn't, and the commit is nowhere else.
    @Test func aCommitMadeDuringTheLookIsKept() async throws {
        let runner = StepRunner()
        let f = try await fixtureWithSession(withChange: true, runner: runner)
        goes(f, "MERGED")
        once(runner, "rev-list", ended: true) { try? await commit(f, "mine.txt") }
        await leaveOut(f)
        let folder = try #require(await f.saved().first?.folder?.plainPath)
        #expect(FileManager.default.fileExists(atPath: folder + "/mine.txt"))
        await f.end()
    }

    // A file that you save, or a commit that you make, after git found the copy clean.
    @Test(arguments: [false, true])
    func workThatArrivesAfterTheFirstLookIsKept(_ commits: Bool) async throws {
        let runner = StepRunner()
        let f = try await fixtureWithSession(runner: runner)
        goes(f, "MERGED")
        once(runner, "rev-list", ended: true) {
            try? f.write("mine.txt", "mine\n")
            if commits { try? await commit(f, "mine.txt") }
        }
        await leaveOut(f)
        let folder = try #require(await f.saved().first?.folder?.plainPath)
        #expect(FileManager.default.fileExists(atPath: folder + "/mine.txt"))
        #expect(f.events.values.count == 1)
        await f.end()
    }

    // Bifrost pushed a fix, you rebased the branch, and Bifrost fetched it, as an Apply does.
    // Nothing on GitHub names the fix any more, but it's Bifrost's own, so the copy goes. One
    // with a commit of yours on top of the fix is saved.
    @Test(arguments: [false, true])
    func aRebaseAfterAFixDoesNotKeepTheCopy(_ ownCommit: Bool) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("src/a.swift", "fixed\n")
        try await f.endTurn(
            result: f.result(
                [["id": "PRRT_1", "outcome": "fixed"]],
                commit: ["message": "fix: use the new name", "paths": ["src/a.swift"]],
                checks: "passed"))
        await ended(round)
        let fix = try await f.branch()
        #expect(await f.worktreeHead() == fix)
        let (work, bare) = (
            f.repos.root + "/work/" + f.pr.repo.key,
            f.repos.root + "/sources/" + f.pr.repo.key + ".git"
        )
        try await f.repos.setup(["commit", "-q", "--amend", "-m", "rebased"], in: work)
        try await f.repos.setup(
            ["push", "-q", "-f", bare, "HEAD:refs/heads/feat", "HEAD:refs/pull/7/head"], in: work)
        _ = await f.cloneGit(
            [
                "fetch", "-q", "origin", "+refs/heads/feat:refs/remotes/origin/feat",
                "+refs/pull/7/head:refs/bifrost/pr/7",
            ])
        if ownCommit {
            try f.write("mine.txt", "mine\n")
            try await commit(f, "mine.txt")
        }
        goes(f, "MERGED")
        await leaveOut(f)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        let kinds = await f.saved().map { $0.reasons.map(\.kind) }
        #expect(kinds == (ownCommit ? [[.commits]] : []))
        await f.end()
    }

    // The PR closes in the middle of a turn, and one more file arrives before the session has
    // stopped. Nobody can tell the agent's files from yours, so both stay. After a reopen the next
    // round doesn't reset them away either: the row asks what to do with them.
    @Test func aCloseKeepsWhatTheStoppedRoundLeft() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        try f.write("half.txt", "half\n")
        let late = f.worktree + "/late.txt"
        f.deps.calls.answerClaude { arguments in
            if arguments.first == "stop" {
                try? "late\n".write(toFile: late, atomically: false, encoding: .utf8)
            }
            return ExecResult(.exited(0))
        }
        goes(f, "CLOSED")
        await leaveOut(f)
        try await stopped(f)
        await ended(round)
        keepsEverything(f)
        #expect(await f.repos.store.unknownChanges(f.pr) == ["half.txt", "late.txt"])
        #expect(f.events.values.isEmpty)
        await f.show(.idle)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        goes(f, "OPEN")
        await ended(try await f.poll())
        #expect(f.store.state.prs[f.pr]?.waiting?.files == ["half.txt", "late.txt"])
        #expect(FileManager.default.fileExists(atPath: late))
        await f.end()
    }

    // A merge stops the round, but the stop fails or the process is still there after it, so the
    // agent may go on writing. The copy stays, clean as it is, and so do the session and the cards.
    @Test(arguments: ["fails", "runs"])
    func aStopWithNoProofKeepsTheCopy(_ kind: String) async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        if kind == "fails" {
            f.deps.calls.answerClaude { arguments in
                ExecResult(.exited(arguments.first == "stop" ? 1 : 0))
            }
        } else {
            f.deps.calls.answerAlive { _ in true }
        }
        goes(f, "MERGED")
        await leaveOut(f)
        if kind == "runs" {
            await waitUntil {
                f.deps.clock.nextDeadline?.offset
                    == f.deps.clock.now.offset + SessionActions.deleteEndWait
            }
            f.deps.clock.advance(by: SessionActions.deleteEndWait)
        }
        try await stopped(f)
        await ended(round)
        keepsEverything(f)
        #expect(f.events.values.isEmpty)
        await f.end()
    }

    // A merge stops a round whose copy has a file that you saved. Bifrost can't tell it from the
    // agent's, so the copy is saved and the line names the file.
    @Test func aMergeKeepsTheFilesOfAStoppedRound() async throws {
        let f = try await RequestFixture()
        let round = try await f.poll()
        await f.sessionWorks()
        f.deps.stopEmptiesTheList()
        try f.write("mine.txt", "mine\n")
        goes(f, "MERGED")
        await leaveOut(f)
        try await stopped(f)
        await ended(round)
        await waitUntil { f.rounds.drops[f.pr] == nil }
        let folder = try #require(await f.saved().first?.folder?.plainPath)
        #expect(FileManager.default.fileExists(atPath: folder + "/mine.txt"))
        #expect(f.store.state.prs[f.pr]?.round == nil && f.store.state.queue.isEmpty)
        #expect(f.events.values == [f.savedLine("1 file that isn't on GitHub (mine.txt)")])
        await f.end()
    }

    // The replies of a round that stopped wait for Try again, and there's no card. They go 30 days
    // after the PR closed, as a card does, and the clean copy goes with them.
    @Test func oldUnsentRepliesDoNotKeepAClosedCopy() async throws {
        let f = try await fixtureWithSession()
        let head = f.head
        let reply = try Posts.reply("PRRT_1", "Done.")
        await f.store.update { state in
            state.prs[f.pr]?.questions = [:]
            state.prs[f.pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                posts: [reply], own: false)
        }
        goes(f, "CLOSED")
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.outbox != nil && f.events.values.isEmpty)
        keepsEverything(f)
        try await f.pass(.seconds(29 * 24 * 3600))
        await leaveOut(f)
        #expect(f.store.state.prs[f.pr]?.outbox == nil)
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        await f.end()
    }

    // The row and an own request still name files that you've pushed by hand since. The copy is
    // clean, and a closed PR has no row to settle them on, so the copy goes after its day.
    @Test func namesOfFilesThatHaveGoneDoNotKeepAClosedCopy() async throws {
        let f = try await fixtureWithSession()
        let head = f.head
        await f.store.update { state in
            state.prs[f.pr]?.waiting = WaitsForYou(reason: "Kept.", files: ["mine.txt"])
            state.prs[f.pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                posts: [Posts.commit(["own.txt"]), Posts.push()], own: true)
        }
        goes(f, "CLOSED")
        await leaveOut(f)
        try await f.pass(.seconds(24 * 3600))
        await leaveOut(f)
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.requestSession == nil && state.waiting == nil && state.outbox == nil)
        #expect(await f.saved().isEmpty && f.events.values.isEmpty)
        await f.end()
    }

    // Three merged PRs in one poll. git reads one copy at a time in its place, and one more that
    // already left it.
    @Test(arguments: [true, false])
    func theCopiesOfAPassAreReadOneAfterTheOther(_ dirty: Bool) async throws {
        let runner = StepRunner()
        let f = try await fixtureWithSession(withChange: dirty, runner: runner)
        let question = try #require(f.store.state.prs[f.pr]?.questions)
        var prs = [f.pr]
        for number in [8, 9] {
            let pr = try #require(PRKey(repo: f.pr.repo, number: number))
            try await f.repos.setup(
                ["update-ref", "refs/bifrost/pr/\(number)", f.head.hex],
                in: f.repos.clone(f.pr.repo))
            let copy = try await f.repos.store.prepareWorktree(pr, head: f.head)
            if dirty {
                try "mine\n".write(
                    to: copy.appending(path: "mine.txt"), atomically: false, encoding: .utf8)
            }
            await f.store.update { $0.prs[pr, default: PRState()].questions = question }
            prs.append(pr)
        }
        let running = Mutex((now: 0, most: 0))
        runner.onCommand { arguments, ended in
            guard arguments.contains("status") else { return }
            running.withLock {
                $0.now += ended ? -1 : 1
                $0.most = max($0.most, $0.now)
            }
            if !ended { try? await Task.sleep(for: .milliseconds(50)) }
        }
        goes(f, "MERGED")
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { prs.allSatisfy { f.rounds.drops[$0] == nil } }
        #expect(await f.saved().count == (dirty ? 3 : 0))
        #expect(running.withLock { $0.most } <= (dirty ? 1 : 2))
        for pr in prs {
            #expect(await !f.repos.store.hasWorktree(pr))
            #expect(f.store.state.prs[pr]?.questions.isEmpty == true)
        }
        await f.end()
    }

    // You asked the session for a file, and it's in the input folder. Bifrost's own files go, also
    // the folder of its builds, and yours is saved with the copy.
    @Test func aFileOfYoursInTheInputFolderIsSaved() async throws {
        let f = try await fixtureWithSession()
        try FileManager.default.createDirectory(
            atPath: f.input + "/build/debug", withIntermediateDirectories: true)
        for name in ["input-0f8a2c1e5b7d.json", "notes.md", "build/debug/app.o"] {
            try "text\n".write(
                toFile: f.input + "/" + name, atomically: false, encoding: .utf8)
        }
        goes(f, "MERGED")
        await leaveOut(f)
        #expect(f.events.values == [f.savedLine("files made for you (notes.md)")])
        let folder = try #require(await f.saved().first?.folder).deletingLastPathComponent()
        let input = try FileManager.default.contentsOfDirectory(
            atPath: folder.plainPath + "/input")
        #expect(input == ["notes.md"] && f.inputNames.isEmpty)
        await f.end()
    }

    // A real Swift build, started by a script of a script with the variables that the round gave
    // its session, goes to Bifrost's folder and goes with the finished copy. Without the variable,
    // as with a SwiftPM that doesn't know it, it goes to .build in the copy, which
    // stays for its new files.
    @Test func aSwiftBuildGoesToTheFolderOfTheRound() async throws {
        let f = try await fixtureWithSession()
        let start = try #require(f.deps.calls.claudeRuns.first { $0.first == "--bg" })
        let flag = try #require(start.firstIndex(of: "--settings"))
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(start[flag + 1].utf8))
        let given = try #require(settings.object?["env"]?.object).compactMapValues(\.string)
        #expect(Array(given.keys) == ["SWIFTPM_BUILD_DIR"])
        let files = [
            "Package.swift": """
            // swift-tools-version: 5.9
            import PackageDescription
            let package = Package(name: "tiny", targets: [.executableTarget(name: "tiny")])
            """,
            "Sources/tiny/main.swift": "print(1)",
            "check.sh": "sh scripts/build.sh",
            // The tests run in a sandbox, and macOS refuses SwiftPM's own inside it.
            "scripts/build.sh": """
            swift build --disable-sandbox --cache-path "$HOME/cache" \\
                --config-path "$HOME/config" --security-path "$HOME/security"
            """,
        ]
        for (name, text) in files {
            let file = URL(filePath: f.worktree + "/" + name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (text + "\n").write(to: file, atomically: false, encoding: .utf8)
        }
        let own = ["PATH": "/usr/bin:/bin", "HOME": f.home.plainPath]
        func build(_ variables: [String: String]) async -> ExecResult {
            await ProcessRunner().run(
                Command(
                    "/bin/sh", ["check.sh"], directory: f.worktree,
                    environment: own.merging(variables) { $1 }, timeout: .seconds(120)))
        }
        func made(in folder: String) -> Bool {
            let names = FileManager.default.enumerator(atPath: folder)?.compactMap { $0 as? String }
            return names?.contains { $0.hasSuffix("/tiny") } == true
        }
        let result = await build(given)
        #expect(result.succeeded, "\(result.stdout)\(result.stderr)")
        #expect(made(in: f.input + "/build"))
        #expect(!FileManager.default.fileExists(atPath: f.worktree + "/.build"))
        #expect(await build([:]).succeeded)
        #expect(made(in: f.worktree + "/.build"))
        goes(f, "MERGED")
        await leaveOut(f)
        #expect(f.inputNames.isEmpty)
        let saved = try #require(await f.saved().first?.folder).plainPath
        #expect(made(in: saved + "/.build"))
        await f.end()
    }
}
