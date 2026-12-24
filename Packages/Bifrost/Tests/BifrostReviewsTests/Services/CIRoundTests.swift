// The CI rounds (docs/behaviour/reviews.md, "My PRs"), end to end: the real git on a local bare
// source that plays GitHub, where the branch feat (the head of PR 7, also at refs/pull/7/head)
// changes line 11 of the test file tests/a.test.ts (src/app.ts is the app code), a Reviews store
// and a trusted clone in a temporary folder, the
// in-process FakeGitHub for the poll, the fresh head reads, the job logs and the re-run writes,
// and the real registry on scripted session lists with a fake claude (FakeActionDeps). The test
// plays the session: it shows its rows, edits the worktree and writes the result file. A later
// round types its prompt through a fake text input. No test reaches GitHub, runs claude or reads
// the real ~/.claude or ~/.claude.json, and each test removes its folder at its end.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

// The runner of git of the CI tests: it runs a one-time action after the first git status that
// follows its arm (the record of the changes at the end of the turn). The action plays a person.
private final class CIHookRunner: CommandRunner {
    private let real = ProcessRunner()
    private let waiting = Mutex<(left: Int, action: @Sendable () -> Void)?>(nil)

    func afterStatus(_ count: Int, _ action: @escaping @Sendable () -> Void) {
        waiting.withLock { $0 = (count, action) }
    }

    func run(_ command: Command) async -> ExecResult {
        let result = await real.run(command)
        if command.arguments.contains("status") {
            let action = waiting.withLock { edit -> (@Sendable () -> Void)? in
                edit?.left -= 1
                return edit?.left == 0 ? edit.take()?.action : nil
            }
            action?()
        }
        return result
    }
}

// The runner of git of the CI tests that fails one git command for as long as it's told to, as a
// git that's stopped or out of memory does.
private final class CIBrokenGit: CommandRunner {
    private let real = ProcessRunner()
    private let broken = Mutex<String?>(nil)

    func fail(_ word: String?) { broken.withLock { $0 = word } }

    func run(_ command: Command) async -> ExecResult {
        if let word = broken.withLock({ $0 }), command.arguments.contains(word) {
            return ExecResult(.exited(128), stderr: "fatal: unable to read the repository")
        }
        return await real.run(command)
    }
}

// A failed job of GitHub Actions on the head: its job ID, the ID of its workflow run and its
// name.
private struct CIJob: Sendable {
    var id: Int
    var run: Int
    var name: String
}

@MainActor
private final class CIFixture {
    static let id = "33333333-4444-5555-6666-777777777777"
    static let name = "bifrost-test-Repo-A-7-request"
    static let shortID = ShortID("abcdef12")
    // The failed job of the head, unless the test gives other jobs.
    static let test = CIJob(id: 101, run: 9001, name: "test")
    // The test file that the head changes and a fix edits, so a fix goes out at once, and a file
    // of app code, whose fix waits for the user (CIFixRule).
    static let file = "tests/a.test.ts"
    static let app = "src/app.ts"

    let repos: RepoFixture
    let deps = FakeActionDeps()
    let store: ReviewsStore
    let github: FakeGitHub
    let setup: RepoSetup
    private(set) var rounds: ReviewRounds
    let skills: URL
    let home: URL
    let config: ReviewsConfig
    let polls = Recorder<Bool>()
    let events = Recorder<String>()
    let notices = Recorder<ReviewsNotice>()
    let clock = GapClock()
    let prompts = RecordingPromptInput()
    let pr: PRKey
    // The head of feat and the tip of main at the start of the test.
    let head: CommitID
    let base: CommitID
    // The failed jobs that GitHub shows now.
    private(set) var jobs: [CIJob]
    // The last good poll of the rounds.
    var poll: PollAnswer

    // consent: the user confirmed the CI rounds. file: the bytes of state.json before the open of
    // the store.
    init(
        config: ReviewsConfig = ReviewsConfig(fixCI: true), consent: Bool = true,
        jobs: [CIJob] = [CIFixture.test], runner: any CommandRunner = ProcessRunner(),
        file: String? = nil
    ) async throws {
        self.config = config
        self.jobs = jobs
        repos = try RepoFixture(runner: runner)
        let repo = try #require(RepoName("Owner-A/Repo-A"))
        pr = try #require(PRKey(repo: repo, number: 7))
        let made = try await repos.shared("ci") { repos in
            let base = try await repos.source(
                repo, files: [Self.file: Self.lines(), Self.app: "export const limit = 10\n"])
            let work = repos.root + "/work/" + repo.key
            try await repos.setup(["checkout", "-q", "-b", "feat"], in: work)
            let head = try await Self.commit(
                repos, work, [11: "line eleven feat"],
                refs: ["refs/pull/7/head", "refs/heads/feat"])
            try await repos.setup(["checkout", "-q", "main"], in: work)
            return (base: base, head: head)
        }
        base = made.base
        head = made.head
        if let file {
            try FileManager.default.createDirectory(
                at: repos.layout.folder, withIntermediateDirectories: true)
            try file.write(to: repos.layout.stateFile, atomically: false, encoding: .utf8)
        }
        store = try await ReviewsStore.open(
            layout: repos.layout, log: Recorder<StoreEvent>(), steps: .unflushed)
        // Claude Code trusts the clone (the .claude.json of the temporary home).
        let clone = String(repos.clone(repo).dropLast())
        try "{\"projects\": {\"\(clone)\": {\"hasTrustDialogAccepted\": true}}}".write(
            toFile: repos.root + "/.claude.json", atomically: false, encoding: .utf8)
        let skillsPath = repos.root + "/skills"
        skills = URL(filePath: skillsPath, directoryHint: .isDirectory)
        let file = skillsPath + "/" + CIRound.modeFile
        try FileManager.default.createDirectory(
            atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "The CI mode.\n".write(toFile: file, atomically: false, encoding: .utf8)
        home = URL(filePath: repos.root, directoryHint: .isDirectory)
        github = FakeGitHub(answers: [
            HeadQueries.name: .success(Self.headRead(head: head, base: base, jobs: jobs)),
            FakeGitHub.rerunKey: .success(Data()),
        ])
        for job in jobs { github.answers["job-log \(job.id)"] = .success(Self.log(job)) }
        poll = try Self.answer(head: head, base: base, jobs: jobs)
        setup = RepoSetup(
            repos: repos.store, store: store, ptys: nil, home: home, notify: { _ in },
            now: { Rows.now })
        rounds = ReviewRounds(
            store: store, github: GitHubClient(access: github), repos: repos.store, setup: setup,
            sessions: PRSessions(
                store: store, registry: deps.registry, actions: deps.makeActions(),
                claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now },
                testPrefix: true, input: { [prompts] in prompts }),
            skills: skills, userHome: home, config: config, now: { Rows.now }, clock: clock)
        wire()
        deps.calls.answerClaude { args in
            args.first == "--bg"
                ? ExecResult(.exited(0), stdout: "backgrounded \u{B7} abcdef12 \u{B7} name\n")
                : ExecResult(.exited(0))
        }
        await store.update { state in
            state.turnedOnAt = Rows.at(-2 * 24 * 60)
            state.fixFrom = Rows.at(-24 * 60)
            if consent { state.consentToCIFix() }
        }
        await deps.start()
        rounds.start()
    }

    private func wire() {
        rounds.answer = { [weak self] in self?.poll }
        rounds.ended = { [polls] in polls.record(true) }
        rounds.eventLine = { [events] in events.record($0) }
        rounds.log = .joining(events)
        rounds.notify = { [notices] in notices.record($0) }
    }

    // A quit and a new start of Bifrost on the same state.
    func restart() async {
        rounds.stop()
        await rounds.waitForEnd()
        rounds = ReviewRounds(
            store: store, github: GitHubClient(access: github), repos: repos.store, setup: setup,
            sessions: PRSessions(
                store: store, registry: deps.registry, actions: deps.makeActions(),
                claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now },
                testPrefix: true, input: { [prompts] in prompts }),
            skills: skills, userHome: home, config: config, now: { Rows.now }, clock: clock)
        wire()
        rounds.start()
    }

    func end() async {
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
        repos.folder.remove()
    }

    // MARK: - The data

    // The 20 lines of the test file, with the changed lines by number.
    static func lines(_ changed: [Int: String] = [:]) -> String {
        (1...20).map { changed[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    // A commit of the test file with the lines in the work repository, pushed to the refs of the
    // bare source. The result is the commit.
    static func commit(
        _ repos: RepoFixture, _ work: String, _ changed: [Int: String], refs: [String]
    ) async throws -> CommitID {
        try lines(changed).write(toFile: work + "/" + file, atomically: false, encoding: .utf8)
        try await repos.setup(["commit", "-q", "-am", "change"], in: work)
        let bare = repos.root + "/sources/Owner-A/Repo-A.git"
        try await repos.setup(["push", "-q", "-f", bare] + refs.map { "HEAD:" + $0 }, in: work)
        let parsed = await ProcessRunner().run(
            Command(
                testGit, ["-C", work, "rev-parse", "HEAD"], environment: repos.env,
                timeout: .seconds(30)))
        return try #require(CommitID(parsed.stdout.trimmed()))
    }

    // The check of a failed job as the poll and the head read give it.
    static func check(_ job: CIJob) throws -> HeadCheck {
        HeadCheck(
            name: job.name, outcome: .failed("FAILURE"),
            source: .actions(job: try #require(JobID(job.id)), run: try #require(RunID(job.run))))
    }

    // The log of a failed job.
    static func log(_ job: CIJob) -> Data {
        Data("Run swift test --filter \(job.name)\nerror: line eleven is wrong\n".utf8)
    }

    // The job as a check run of GitHub Actions: done with the conclusion, or in progress for nil.
    static func node(_ job: CIJob, conclusion: String?) -> JSONValue {
        [
            "__typename": "CheckRun", "name": .string(job.name),
            "status": conclusion == nil ? "IN_PROGRESS" : "COMPLETED",
            "conclusion": conclusion.map(JSONValue.string) ?? .null, "databaseId": .int(job.id),
            "detailsUrl": .string(
                "https://github.com/Owner-A/Repo-A/actions/runs/\(job.run)/job/\(job.id)"),
            "checkSuite": [
                "app": ["slug": "github-actions"], "workflowRun": ["databaseId": .int(job.run)],
            ],
        ]
    }

    // The fresh read of the head of PR 7 as GitHub gives it, with a check run of GitHub Actions
    // for each job: failed when the checks are done, else in progress. others: more check nodes.
    // rollup: GitHub's combined result, by default the one those jobs give. checked: false gives a
    // commit with no checks at all.
    static func headRead(
        head: CommitID, base: CommitID, jobs: [CIJob], state: String = "OPEN",
        mergeable: String = "MERGEABLE", done: Bool = true, others: [JSONValue] = [],
        rollup: String? = nil, checked: Bool = true
    ) -> Data {
        let nodes = jobs.map { node($0, conclusion: done ? "FAILURE" : nil) }
        let rollup = rollup ?? (jobs.isEmpty ? "SUCCESS" : done ? "FAILURE" : "PENDING")
        let commit: JSONValue = [
            "commit": [
                "oid": .string(head.hex),
                "statusCheckRollup": checked
                    ? [
                        "state": .string(rollup),
                        "contexts": [
                            "pageInfo": ["hasNextPage": false], "nodes": .array(nodes + others),
                        ],
                    ] : .null,
            ]
        ]
        return ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "state": .string(state), "author": ["login": .string(Rows.viewer)],
                        "repository": ["defaultBranchRef": ["name": "main"]],
                        "mergeable": .string(mergeable), "baseRefOid": .string(base.hex),
                        "headRefName": "feat", "headRefOid": .string(head.hex),
                        "baseRefName": "main", "isCrossRepository": false,
                        "commits": ["nodes": [commit]],
                    ]
                ]
            ]
        ])
    }

    // The poll with PR 7 of the user at the head, with the failed jobs.
    static func answer(head: CommitID, base: CommitID, jobs: [CIJob]) throws -> PollAnswer {
        var pull = try Rows.pull(
            "Owner-A/Repo-A#7", author: Rows.viewer, ci: jobs.isEmpty ? .passed : .failing,
            failedChecks: jobs.count, mergeable: .mergeable, base: base.hex,
            checks: HeadChecks(
                rollup: jobs.isEmpty ? .passed : .failing, checks: try jobs.map(check),
                onHead: true))
        pull.headSHA = head.hex
        pull.headRef = "feat"
        return Rows.answer(mine: [pull])
    }

    // GitHub shows the PR at the head with the failed jobs: the poll, the fresh read and a log
    // for each job.
    func github(head: CommitID, jobs: [CIJob]? = nil) throws {
        if let jobs { self.jobs = jobs }
        poll = try Self.answer(head: head, base: base, jobs: self.jobs)
        github.answers[HeadQueries.name] = .success(
            Self.headRead(head: head, base: base, jobs: self.jobs))
        for job in self.jobs where github.answers["job-log \(job.id)"] == nil {
            github.answers["job-log \(job.id)"] = .success(Self.log(job))
        }
    }

    // Somebody re-ran the failed job and its new attempt (201) passed on the same commit, while
    // GitHub still lists the old failure: the fresh read, and the poll too when polled.
    func passes(polled: Bool = false) throws {
        let again = CIJob(id: 201, run: 9001, name: "test")
        github.answers[HeadQueries.name] = .success(
            Self.headRead(
                head: head, base: base, jobs: jobs,
                others: [Self.node(again, conclusion: "SUCCESS")], rollup: "SUCCESS"))
        guard polled else { return }
        poll.mine[0].checks.rollup = .passed
        poll.mine[0].checks.checks.append(
            HeadCheck(
                name: again.name, outcome: .passed,
                source: .actions(
                    job: try #require(JobID(again.id)), run: try #require(RunID(again.run)))))
        poll.mine[0].ci = .passed
    }

    // GitHub makes the signed commit on feat of the source, as createCommitOnBranch does: it
    // refuses a branch that is not at the expected head, else it commits the changes of the write
    // on that head.
    func playSignedCommits() {
        let (repos, work, bare) = (repos, work, bare)
        github.onWrite = { [weak self] write in
            guard case .createSignedCommit(let commit) = write, let self else { return }
            guard (try? await self.branch()) == commit.expectedHead else {
                self.github.answers["createCommitOnBranch"] = .failure(
                    .refused("Expected branch to point to \(commit.expectedHead.hex)"))
                return
            }
            try? await repos.setup(["checkout", "-q", "feat"], in: work)
            for change in commit.changes {
                let file = URL(filePath: work + "/" + change.path)
                if let contents = change.contents {
                    try? contents.write(to: file)
                } else {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            try? await repos.setup(["add", "-A"], in: work)
            // GitHub signs these commits as itself. Using its identity here also keeps the hash
            // apart from Bifrost's local fix commit, which has the same tree, parent and message
            // and could land in the same second.
            try? await repos.setup(
                [
                    "-c", "user.name=GitHub", "-c", "user.email=noreply@github.com", "commit", "-q",
                    "-m", commit.headline,
                ], in: work)
            try? await repos.setup(["push", "-q", "-f", bare, "HEAD:refs/heads/feat"], in: work)
            try? await repos.setup(["checkout", "-q", "main"], in: work)
            guard let made = try? await self.branch() else { return }
            self.github.answers["createCommitOnBranch"] = .success(WritesData.signed(made))
        }
    }

    // The user turns the setting off at the first change of the state of the PR that meets the
    // rule, for example right after a save of the round.
    func closeGate(when rule: @escaping @MainActor (PRState) -> Bool) {
        let (store, pr) = (store, pr)
        let closed = Mutex(false)
        rounds.changed = { [weak rounds] in
            guard !closed.withLock({ $0 }), let state = store.state.prs[pr], rule(state) else {
                return
            }
            closed.withLock { $0 = true }
            rounds?.apply(ReviewsConfig(fixCI: false))
        }
    }

    // MARK: - The git of the source

    var bare: String { repos.root + "/sources/" + pr.repo.key + ".git" }
    var work: String { repos.root + "/work/" + pr.repo.key }
    var input: String { repos.layout.inputFolder(pr.repo, number: 7).plainPath }
    var worktree: String { GitPlace.worktree(pr, repos.layout) }
    var ownFile: String { input + "/" + OwnRequestFile.name }

    // The output of plain git in the bare source, with no white space at its ends.
    func sourceGit(_ args: [String]) async -> String {
        let result = await ProcessRunner().run(
            Command(
                testGit, ["-C", bare] + args, environment: repos.env,
                timeout: .seconds(30)))
        return result.stdout.trimmed()
    }

    // The head of the branch feat of the source: the branch on GitHub.
    func branch() async throws -> CommitID {
        try #require(CommitID(await sourceGit(["rev-parse", "refs/heads/feat"])))
    }

    // The raw form of a commit of the source.
    func object(_ commit: CommitID) async throws -> CommitObject {
        try #require(CommitObject(await sourceGit(["cat-file", "commit", commit.hex]) + "\n"))
    }

    // GitHub moves refs/pull/7/head with the branch feat.
    func followBranch() async throws {
        try await repos.setup(["update-ref", "refs/pull/7/head", "refs/heads/feat"], in: bare)
    }

    // The user (or another person) pushes a commit to feat that changes line 2. The result is
    // the new head.
    func userPush() async throws -> CommitID {
        try await repos.setup(["checkout", "-q", "feat"], in: work)
        let pushed = try await Self.commit(
            repos, work, [2: "line two", 11: "line eleven feat"],
            refs: ["refs/heads/feat", "refs/pull/7/head"])
        try await repos.setup(["checkout", "-q", "main"], in: work)
        return pushed
    }

    // Bifrost's copy has the worktree of an earlier round at the head.
    func placeCopy() async throws {
        let store = repos.store
        try await store.ensureClone(pr.repo)
        _ = try await store.fetchPR(pr, base: try #require(BranchName("main")))
        _ = try await store.roundFolder(pr)
        _ = try await store.placeWorktree(pr, head: head)
    }

    // MARK: - The session

    // A good poll, and the task of the round that it queued.
    func pollNow() throws -> Task<Void, Never> {
        rounds.afterPoll(poll)
        return try #require(rounds.queue.task(of: pr))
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

    // The round starts the session (a claude --bg run), its row works, and the round runs.
    func sessionWorks() async {
        await waitUntil { self.deps.calls.claudeRuns.contains { $0.first == "--bg" } }
        await show(.busy)
        await waitUntil { self.store.state.prs[self.pr]?.round?.phase == .running }
        await turnWaitSawWork()
    }

    // A later round types its prompt into the session: the send count reaches sends, the round
    // runs, and the row works.
    func typedTurnWorks(sends: Int) async {
        await waitUntil { self.prompts.sends.count == sends }
        await waitUntil { self.store.state.prs[self.pr]?.round?.phase == .running }
        await show(.busy)
        await turnWaitSawWork()
    }

    // The wait for the end of the turn saw the working row: its timer is at the time limit.
    func turnWaitSawWork() async {
        let limit = deps.clock.now.offset + ReviewRounds.limit
        await waitUntil { self.deps.clock.nextDeadline?.offset == limit }
    }

    // A turn finds the session busy: once its wait for a free row sleeps on the clock, the
    // clock moves on by PRSessions.busyWait, so the turn gives up on the session. The real git
    // of the round can take any time before that, so the test waits for the timer and doesn't
    // guess how long to keep the clock moving.
    func busyWaitPasses() async {
        let deadline = deps.clock.now.offset + PRSessions.busyWait
        await waitUntil { self.deps.clock.nextDeadline?.offset == deadline }
        deps.clock.advance(by: PRSessions.busyWait)
    }

    // The files of the round that runs, from the token of the round in the state.
    func files() throws -> RoundFiles {
        let token = try #require(store.state.prs[pr]?.round?.token)
        return RoundFiles(folder: URL(filePath: input, directoryHint: .isDirectory), token: token)
    }

    // The fields of the input file of the round that runs.
    func inputFile() throws -> [String: JSONValue] {
        let data = try Data(contentsOf: try files().input)
        return try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
    }

    // The session fixes line 11 in the worktree, as Claude does.
    func fix(_ text: String = "line eleven fixed") throws {
        try Self.lines([11: text]).write(
            toFile: worktree + "/" + Self.file, atomically: false, encoding: .utf8)
    }

    // A result file of the round: fix with the paths (the test file by default) and the session's
    // flag (left out for nil), retry, or needs-you with the question. The token and the head come
    // from the input file, as the session reads them.
    func result(
        _ outcome: String = "fix", question: String = "Is the network down?",
        paths: [String] = [CIFixture.file], changesBehaviour: Bool? = false
    ) throws -> Data {
        let input = try inputFile()
        var fields: [String: JSONValue] = [
            "version": 1, "pr": "Owner-A/Repo-A#7",
            "headSha": input["pr"]?.object?["headSha"] ?? .null, "round": input["round"] ?? .null,
            "outcome": .string(outcome), "reason": "The test expects line eleven.",
        ]
        switch outcome {
        case "fix":
            fields["commit"] = [
                "message": "fix: correct line eleven",
                "paths": .array(paths.map(JSONValue.string)),
            ]
            fields["checks"] = "passed"
            fields["changesBehaviour"] = changesBehaviour.map(JSONValue.bool)
        case "needs-you":
            fields["question"] = .string(question)
        default:
            break
        }
        return ReviewData.json(.object(fields))
    }

    // The turn ends: the result file lands and the row is idle.
    func endTurn(result: Data) async throws {
        try result.write(to: try files().result)
        await show(.idle)
    }

    // The person is done with the session, so its row goes idle. Bifrost takes that as the end of
    // a turn and checks for an own request, and a poll starts no round while that check runs, so
    // this waits until the follow of the rows has seen the idle row and the check has ended.
    func personDone() async throws {
        await show(.idle)
        let row = try #require(deps.row(Self.id))
        await waitUntil { self.rounds.sessions.sawFree(row) }
        await waitUntil { self.rounds.ownRuns[self.pr] == nil }
    }

    // A round of a new failure that fixes line 11 and pushes the fix. The result is the head of
    // feat after the round.
    func fixedRound(typed sends: Int? = nil) async throws -> CommitID {
        let round = try pollNow()
        if let sends { await typedTurnWorks(sends: sends) } else { await sessionWorks() }
        try fix()
        try await endTurn(result: result())
        await ended(round)
        return try await branch()
    }

    // The state of a round that was posting its fix when Bifrost quit: the fix is committed in the
    // worktree, and the round keeps it. pushed: the fix is on GitHub already. The result is the
    // fix. text: what the fix writes.
    func postingFix(pushed: Bool, text: String = "line eleven fixed") async throws -> CommitID {
        let store = repos.store
        try await placeCopy()
        try fix(text)
        let fix = try await FixCommit.make(
            paths: [Self.file], message: "fix: correct line eleven", head: head, pr: pr,
            git: store.git)
        if pushed {
            try await repos.setup(
                ["push", "-q", bare, "\(fix.hex):refs/heads/feat"], in: repos.clone(pr.repo))
        }
        let (pr, head) = (pr, head)
        let key = [try #require(JobID(101))]
        await self.store.update { state in
            var prState = PRState()
            prState.round = ActiveRound(
                phase: .posting, startedAt: Rows.now, at: Rows.now, headSHA: head, baseSHA: head,
                kind: .ci, fixSHA: fix, token: "t1")
            prState.ci = CIMark(chain: [head], fixes: 1, handledHead: head, handled: key)
            state.prs[pr] = prState
        }
        return fix
    }

    // GitHub's own commit of the fix on the branch, with the same files on the same parent, as a
    // signed push that landed leaves it. The result is that commit.
    func landSigned() async throws -> CommitID {
        try await repos.setup(["checkout", "-q", "feat"], in: work)
        try Self.lines([11: "line eleven fixed"]).write(
            toFile: work + "/" + Self.file, atomically: false, encoding: .utf8)
        try await repos.setup(["add", "-A"], in: work)
        try await repos.setup(
            [
                "-c", "user.name=GitHub", "-c", "user.email=noreply@github.com", "commit", "-q",
                "-m", "fix: correct line eleven",
            ], in: work)
        try await repos.setup(["push", "-q", bare, "HEAD:refs/heads/feat"], in: work)
        try await repos.setup(["checkout", "-q", "main"], in: work)
        return try await branch()
    }

    // Somebody adds commits to feat, on top of what's there. The result is the new head.
    func pushOnTop(_ count: Int = 1) async throws -> CommitID {
        try await repos.setup(["fetch", "-q", bare, "refs/heads/feat"], in: work)
        try await repos.setup(["checkout", "-q", "-B", "feat", "FETCH_HEAD"], in: work)
        for number in 1...count {
            try await repos.setup(
                [
                    "-c", "user.name=Person", "-c", "user.email=person@example.com", "commit", "-q",
                    "--allow-empty", "-m", "more \(number)",
                ], in: work)
        }
        try await repos.setup(["push", "-q", bare, "HEAD:refs/heads/feat"], in: work)
        try await repos.setup(["checkout", "-q", "main"], in: work)
        return try await branch()
    }

    // The held refs of the PR in the clone.
    func heldRefs() async throws -> Int {
        let result = await ProcessRunner().run(
            Command(
                testGit, ["-C", repos.clone(pr.repo), "for-each-ref", "refs/bifrost/held"],
                environment: repos.env, timeout: .seconds(30)))
        try #require(result.succeeded)
        return result.stdout.split(separator: "\n").count
    }

    // A round of the failure of the poll in which Claude asks "Is the network down?".
    func askedRound() async throws {
        let round = try pollNow()
        await sessionWorks()
        try await endTurn(result: result("needs-you"))
        await ended(round)
    }

    // A poll starts a round that types its prompt into the session of the PR, and the input of
    // the round holds the question and the answer of the user. Claude then asks again.
    func roundReadsTheAnswer(_ answer: String) async throws {
        let round = try pollNow()
        await typedTurnWorks(sends: 1)
        #expect(
            try inputFile()["answer"]
                == ["question": "Is the network down?", "answer": .string(answer)])
        try await endTurn(result: result("needs-you", question: "Is the runner down?"))
        await ended(round)
    }

    // The own request file of the PR, with the commit of the worktree as its head.
    func writeOwnRequest(head: CommitID) throws {
        try ReviewData.json([
            "version": 1, "pr": "Owner-A/Repo-A#7", "headSha": .string(head.hex),
            "commit": ["message": "refactor: rename the helper", "paths": [.string(Self.file)]],
        ]).write(to: URL(filePath: ownFile))
    }

    // The own request is committed in the copy, and its push waits until the user has looked.
    func ownWaits() async throws {
        let (pr, own) = (pr, ownFile)
        await waitUntil {
            !FileManager.default.fileExists(atPath: own) && self.rounds.ownRuns[pr] == nil
                && self.store.state.prs[pr]?.waiting != nil
        }
        let state = try #require(store.state.prs[pr])
        #expect(state.waitsForYou == OwnRequestStop.waits(nil))
        #expect(state.outbox?.posts.map(\.state) == [.done, .todo])
        #expect(try await branch() == head)
    }

    var bgRuns: [[String]] { deps.calls.claudeRuns.filter { $0.first == "--bg" } }

    // The runs of the re-run writes, in their order.
    var reruns: [RunID] {
        github.calls.compactMap { call in
            if case .write(.rerunFailedJobs(_, let run, _)) = call { run } else { nil }
        }
    }

    var signedWrites: Int {
        github.calls.count { call in
            if case .write(.createSignedCommit) = call { true } else { false }
        }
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

    var mark: CIMark? { store.state.prs[pr]?.ci }

    // The session changes the app code too, so its fix waits for the user.
    func changeApp() throws {
        try "export const limit = 20\n".write(
            toFile: worktree + "/" + Self.app, atomically: false, encoding: .utf8)
    }

    // The CI fix that Bifrost holds for the user, and its change.
    var held: Question? { store.state.prs[pr]?.questions[CIHold.item] }
    var heldChange: HeldChange? {
        if case .change(let change)? = held?.ask { change } else { nil }
    }

    // A round of the failure of the poll whose fix changes the app code, so it waits.
    func heldRound() async throws {
        let round = try pollNow()
        await sessionWorks()
        try fix()
        try changeApp()
        try await endTurn(result: result(paths: [Self.app, Self.file]))
        await ended(round)
    }

    // What the card says of the fix of heldRound.
    static let heldLine = "Pending review - changes src/app.ts and 1 more file"

    // One poll, and the end of the Apply it lets go on.
    func pollEnds() async {
        rounds.afterPoll(poll)
        _ = await rounds.applies[pr]?.value
    }

    // The state of an Apply of the held fix that a quit cut off, in its push or, with pushing
    // false, before it. landed: the push reached GitHub first. stopped: its writes stopped with a
    // reason instead.
    func keepApply(
        _ change: HeldChange, landed: Bool, pushing: Bool = true, stopped: Bool = false
    ) async throws {
        if landed {
            try await repos.setup(
                ["push", "-q", bare, "\(change.commit.hex):refs/heads/feat"],
                in: repos.clone(pr.repo))
        }
        let outbox = Outbox(
            headSHA: change.base, mergeBase: change.base, startedAt: Rows.now,
            seen: [CIHold.item: Rows.now],
            posts: [
                OutboxPost(
                    id: "commit", state: .done,
                    write: .commit(
                        paths: change.paths, message: change.message, commit: change.commit)),
                OutboxPost(
                    id: "push", state: pushing ? .sending : .todo,
                    write: .push(commit: nil, signed: false)),
            ], applying: true, stopped: stopped)
        let pr = pr
        await store.update { $0.prs[pr]?.outbox = outbox }
    }

    // GitHub gives the full read of PR 7 on the head with no threads or comments, for an Apply.
    func givesFullRead(head: CommitID) {
        github.answers[RequestQueries.contextName] = .success(WritesData.context(head: head))
        github.answers[RequestQueries.threadsName] = .success(WritesData.threads([]))
        github.answers[RequestQueries.commentsName] = .success(WritesData.comments([]))
        github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle())
    }

    // The text of the test file in the worktree.
    var fileA: String? { try? String(contentsOfFile: worktree + "/" + Self.file, encoding: .utf8) }

    // The commit that the worktree is at.
    func worktreeHead() async -> CommitID? { await repos.store.worktreeHead(pr) }

    // The Claude state of the row of the PR.
    var claude: ClaudeState? {
        Rows.mine(poll, store.state, config).first?.mineState?.claude
    }
}

private func job(_ id: Int) throws -> JobID {
    try #require(JobID(id))
}

private func run(_ id: Int) throws -> RunID {
    try #require(RunID(id))
}

// An answer to the head read that doesn't say whether a finished fix is still needed.
enum CIUnclearCase: CaseIterable {
    case running, noChecks, newWord, listMissing, anotherJob, newAttempt, timedOut

    @MainActor
    func answer(head: CommitID, base: CommitID) -> Result<Data, GitHubError> {
        func read(
            _ jobs: [CIJob], others: [JSONValue] = [], rollup: String? = nil, checked: Bool = true
        ) -> Result<Data, GitHubError> {
            .success(
                CIFixture.headRead(
                    head: head, base: base, jobs: jobs, others: others, rollup: rollup,
                    checked: checked))
        }
        let again = CIJob(id: 201, run: 9001, name: "test")
        return switch self {
        case .running:
            read(
                [CIFixture.test], others: [CIFixture.node(again, conclusion: nil)],
                rollup: "PENDING")
        case .noChecks: read([], checked: false)
        case .newWord: read([CIFixture.test], rollup: "NEWWORD")
        case .listMissing: read([], others: [.null], rollup: "FAILURE")
        case .anotherJob: read([CIJob(id: 103, run: 9003, name: "e2e")])
        case .newAttempt: read([again])
        case .timedOut: .failure(.timedOut)
        }
    }

    var why: String {
        switch self {
        case .running: "CI is running again"
        case .anotherJob: "a different check is failing now"
        case .newAttempt: "the checks ran again while this was being made"
        case .noChecks, .newWord, .listMissing, .timedOut:
            "Bifrost couldn't tell whether this is still needed"
        }
    }

    // The same at an Apply, which only has the IDs of the failed jobs and not their names.
    var whyAtApply: String {
        self == .running ? why : "Bifrost couldn't tell whether this is still needed"
    }

    var applyText: String { whyAtApply + ". Apply again to push it anyway." }
}

// The tests run real git, a second or two of process starts each, so they sit in lanes: a
// lane runs its tests one at a time and the lanes run side by side. That keeps the suite
// quick without starting the git of every test at once, which overloads a small machine.
@MainActor
@Suite("the CI rounds", .timeLimit(.minutes(3)), .tags(.realProcess))
struct CIRoundTests {
    @MainActor @Suite("one round and its questions", .serialized)
    struct Rounds {}
    @MainActor @Suite("the gate and the checks before the writes", .serialized)
    struct Writes {}
    @MainActor @Suite("the logs, the work of a person and the starts", .serialized)
    struct People {}
    @MainActor @Suite("fixes held for the user", .serialized)
    struct Held {}
}

extension CIRoundTests.Rounds {
    // MARK: - One round

    // A poll that shows a failed Actions job starts one round. The key of the failure is saved
    // before the turn, and the session starts in the worktree at the head with the CI prompt, the
    // input, the mode, the full diff and the log of the job. Claude fixes the file. Bifrost
    // commits the fix on the head (unsigned) and pushes it to feat; the fix joins the chain, the
    // count goes up, nothing goes to lastError, and a poll runs at once. A later failure on the
    // fix types its prompt into the live session.
    @Test func aFailedJobGetsOneRoundThatPushesAFix() async throws {
        let f = try await CIFixture()
        let worked = Recorder<LogTask>()
        f.rounds.log = .joining(f.events, worked: worked)
        let round = try f.pollNow()
        await f.sessionWorks()
        #expect(f.store.state.queue.isEmpty)
        #expect(f.store.state.prs[f.pr]?.round?.kind == .ci)
        let key = [try job(101)]
        #expect(f.mark?.handledHead == f.head && f.mark?.handled == key)
        let files = try f.files()
        let start = try #require(f.bgRuns.first)
        #expect(start.last == PRSessionArgs.ciPrompt(files.input))
        #expect(start.contains("--restricted"))
        #expect(await f.worktreeHead() == f.head)
        let input = try f.inputFile()
        #expect(input["allowed"] == ["fix", "retry"])
        #expect(input["tried"] == ["fixes": 0, "retries": 0] && input["answer"] == .null)
        let failed = try #require(input["failed"]?.array?.first?.object)
        #expect(failed["name"] == "test" && failed["logCut"] == .bool(false))
        let id = files.id
        let names = (try? FileManager.default.contentsOfDirectory(atPath: f.input)) ?? []
        #expect(
            Set(names) == [
                "input-\(id).json", "mode-\(id).md", "full-\(id).diff", "log-101-\(id).txt",
                "access-\(id).json",
            ])
        let log = try String(
            contentsOf: CIInput.Files.log(files, job: try job(101)), encoding: .utf8)
        #expect(log == String(decoding: CIFixture.log(CIFixture.test), as: UTF8.self))
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        let fix = try await f.branch()
        let object = try await f.object(fix)
        #expect(object.parents == [f.head] && !object.signed)
        #expect(object.message.trimmed() == "fix: correct line eleven")
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.ci?.chain == [f.head, fix] && state.ci?.fixes == 1)
        #expect(state.ci?.retries == 0 && state.ci?.question == nil)
        #expect(state.round == nil && state.lastError == nil && state.waiting == nil)
        #expect(f.polls.values.count == 1 && f.events.values.isEmpty)
        #expect(worked.values == [.round(.ci, f.pr)])
        #expect(f.notices.values.isEmpty)
        // The fix fails another job: the round types its prompt into the session.
        try await f.followBranch()
        try f.github(head: fix, jobs: [CIJob(id: 102, run: 9002, name: "lint")])
        let again = try f.pollNow()
        await f.typedTurnWorks(sends: 1)
        let sent = try #require(f.prompts.sends.first)
        #expect(sent.session == CIFixture.id && f.bgRuns.count == 1)
        let typed = PRSessionArgs.ciPrompt(try f.files().input)
        #expect(sent.text == typed)
        #expect(try f.inputFile()["tried"] == ["fixes": 1, "retries": 0])
        try await f.endTurn(result: f.result("needs-you"))
        await ended(again)
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.question?.head == fix)
        await f.end()
    }

    // With Sign commits through GitHub on, the fix goes as one createCommitOnBranch write, and
    // the chain gets the commit that GitHub made.
    @Test func theFixGoesThroughGitHubWithSignCommitsOn() async throws {
        let f = try await CIFixture(config: ReviewsConfig(fixCI: true, signedCommits: true))
        f.playSignedCommits()
        let made = try await f.fixedRound()
        #expect(f.signedWrites == 1)
        #expect(try await f.object(made).parents == [f.head])
        #expect(f.mark?.chain == [f.head, made] && f.mark?.fixes == 1)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.mark?.question == nil)
        await f.end()
    }

    // GitHub makes its own commit of a signed fix, so the copy stays on the one Bifrost made. A
    // merge still deletes that copy, also when an earlier version left it there with no ref.
    @Test(arguments: [true, false])
    func aMergeAfterASignedFixDeletesTheCopy(_ named: Bool) async throws {
        let f = try await CIFixture(config: ReviewsConfig(fixCI: true, signedCommits: true))
        f.playSignedCommits()
        let made = try await f.fixedRound()
        let own = try #require(await f.worktreeHead())
        #expect(own != made)
        if !named {
            try await f.repos.setup(
                ["update-ref", "-d", "refs/bifrost/placed/7/\(own.hex)"],
                in: f.repos.clone(f.pr.repo))
        }
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle("MERGED"))
        f.rounds.afterPoll(Rows.answer(mine: []))
        await waitUntil { f.rounds.drops[f.pr] == nil }
        #expect(!FileManager.default.fileExists(atPath: f.worktree))
        #expect(f.store.state.prs[f.pr]?.requestSession == nil)
        await f.repos.store.saved.idle()
        #expect(await f.repos.store.saved.list().isEmpty && f.events.values.isEmpty)
        await f.end()
    }

    // With "Add an AI co-author line to commits" on, the fix carries one trailer for the model of
    // request sessions after its message (docs/behaviour/reviews.md, "AI credit").
    @Test func theFixNamesTheCoAuthorWithTheSettingOn() async throws {
        let f = try await CIFixture(
            config: ReviewsConfig(fixCI: true, aiCoAuthor: true, requestModel: .haiku))
        let made = try await f.fixedRound()
        #expect(
            try await f.object(made).message.trimmed()
                == "fix: correct line eleven\n\n" + CoAuthor(.haiku).trailer)
        await f.end()
    }

    // Claude asks for a re-run: Bifrost re-runs the failed jobs of each workflow run one time,
    // in the order of the run IDs, with the gap between two writes. The re-run counts, and the
    // row shows Retrying CI.
    @Test func aRetryReRunsOnlyTheFailedRunsOnce() async throws {
        let jobs = [
            CIJob(id: 101, run: 9002, name: "test"), CIJob(id: 102, run: 9001, name: "lint"),
            CIJob(id: 103, run: 9002, name: "build"),
        ]
        let f = try await CIFixture(jobs: jobs)
        let round = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        let runs = [try run(9001), try run(9002)]
        #expect(f.reruns == runs)
        #expect(f.clock.spans == [RoundWrites.postGap])
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.ci?.retries == 1 && state.ci?.retrying == f.head && state.ci?.fixes == 0)
        #expect(state.round == nil && state.ci?.question == nil && state.lastError == nil)
        #expect(f.claude == .retryingCI)
        #expect(try await f.branch() == f.head && f.polls.values.count == 1)
        await f.end()
    }

    // The same head with the same failed jobs never starts a second round. Other failed jobs on
    // the same head are a new failure.
    @Test func theSameFailedJobsNeverStartASecondRound() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        f.rounds.afterPoll(f.poll)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.task(of: f.pr) == nil)
        #expect(f.reruns.count == 1 && f.bgRuns.count == 1)
        // The poll also looked for an own request file of the session: that check ends first.
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        try f.github(head: f.head, jobs: [CIJob(id: 104, run: 9003, name: "test")])
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()
    }

    // Bifrost never commits in a repository with a submodule, so no session starts there. The
    // question says so once, and the same failure starts nothing more.
    @Test func aRepositoryWithASubmoduleGetsTheQuestionWithNoSession() async throws {
        let f = try await CIFixture()
        try await f.repos.setup(["checkout", "-q", "feat"], in: f.work)
        let sub = "160000,\(String(repeating: "1", count: 40)),sub"
        try await f.repos.setup(["update-index", "--add", "--cacheinfo", sub], in: f.work)
        try await f.repos.setup(["commit", "-q", "-m", "sub"], in: f.work)
        try await f.repos.setup(["push", "-q", f.bare, "HEAD:refs/heads/feat"], in: f.work)
        try await f.followBranch()
        let head = try await f.branch()
        try f.github(head: head)
        await ended(try f.pollNow())
        #expect(f.bgRuns.isEmpty && f.prompts.sends.isEmpty)
        let stop = CIStop.session(.commitRefused(.repositoryWithSubmodule))
        #expect(f.mark?.question?.text == stop.question && f.mark?.question?.head == head)
        // Like any CI round that fails, it sends no notification. The row shows Needs you.
        #expect(f.notices.values.isEmpty)
        #expect(f.claude == .proposals(proposals: 0, questions: 1))
        #expect(f.store.state.prs[f.pr]?.round == nil && f.mark?.fixes == 0)
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }

    // A chain with two fixes and one re-run gets the limits question at its next failure, with no
    // session and no send, and one notification.
    @Test func afterTheLimitsTheQuestionComesWithNoSession() async throws {
        let f = try await CIFixture()
        let (pr, head) = (f.pr, f.head)
        await f.store.update { state in
            var prState = PRState()
            prState.ci = CIMark(chain: [head], fixes: 2, retries: 1)
            state.prs[pr] = prState
        }
        await ended(try f.pollNow())
        #expect(f.bgRuns.isEmpty && f.prompts.sends.isEmpty)
        let question = try #require(f.mark?.question)
        #expect(question.text == CIStop.limits.question && !question.byClaude)
        #expect(question.head == f.head && question.jobs == ["test"])
        let key = [try job(101)]
        #expect(f.mark?.handledHead == f.head && f.mark?.handled == key)
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(f.rounds.ciQuestion(of: f.pr)?.question == question)
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }

    // A new commit of the user starts a new chain with a fresh budget.
    @Test func aNewCommitOfTheUserStartsAFreshBudget() async throws {
        let f = try await CIFixture()
        let (pr, head) = (f.pr, f.head)
        let key = [try job(101)]
        await f.store.update { state in
            var prState = PRState()
            prState.ci = CIMark(
                chain: [head], fixes: 2, retries: 1, handledHead: head, handled: key)
            state.prs[pr] = prState
        }
        let next = try await f.userPush()
        try f.github(head: next)
        let round = try f.pollNow()
        await f.sessionWorks()
        #expect(try f.inputFile()["allowed"] == ["fix", "retry"])
        #expect(try f.inputFile()["tried"] == ["fixes": 0, "retries": 0])
        #expect(f.mark?.chain == [next] && f.mark?.fixes == 0 && f.mark?.retries == 0)
        try await f.endTurn(result: f.result("needs-you"))
        await ended(round)
        #expect(f.mark?.question?.head == next)
        await f.end()
    }

    // The poll still shows the failure and the fresh read shows it passed on a re-run, with the old
    // failure still listed: no session starts and nothing is saved.
    @Test func aFreshReadThatPassedEndsTheRoundQuietly() async throws {
        let f = try await CIFixture()
        try f.passes()
        f.rounds.afterPoll(f.poll)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await waitUntil { f.rounds.queue.task(of: f.pr) == nil || !f.bgRuns.isEmpty }
        #expect(f.bgRuns.isEmpty && f.mark == nil && f.store.state.queue.isEmpty)
        #expect(f.notices.values.isEmpty)
        if f.bgRuns.isEmpty { await ended(round) }
        // Nor does a poll that shows the pass itself.
        try f.passes(polled: true)
        try await f.clock.sleep(for: WorkRule.readRetry + .seconds(1))
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.store.state.queue.isEmpty)
        await f.end()
    }

    // The session asks for a re-run while somebody's re-run is already going: the failed job is
    // still listed, and Bifrost sends nothing over it. Nor does it after a pass.
    @Test(arguments: ["PENDING", "SUCCESS"])
    func aRetryIsntSentOverARerun(_ rollup: String) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        let again = CIJob(id: 201, run: 9001, name: "test")
        f.github.answers[HeadQueries.name] = .success(
            CIFixture.headRead(
                head: f.head, base: f.base, jobs: [CIFixture.test],
                others: [CIFixture.node(again, conclusion: rollup == "PENDING" ? nil : rollup)],
                rollup: rollup))
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        #expect(f.reruns.isEmpty && f.mark?.retries == 0 && f.mark?.retrying == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.mark?.question == nil)
        await f.end()
    }

    // A passed poll of the head ends its question and Retrying CI, though GitHub still lists the
    // old failure, and the row can offer Merge again. A later failure there isn't held up by them.
    @Test func aPassEndsTheQuestionAndRetrying() async throws {
        let f = try await CIFixture()
        try await f.askedRound()
        let (pr, head) = (f.pr, f.head)
        await f.store.update { $0.prs[pr]?.ci?.retrying = head }
        #expect(f.claude == .proposals(proposals: 0, questions: 1))
        f.poll.mine[0].mergeStatus = .clean
        f.poll.mine[0].mergeSettings = MergeSettings(allowed: [.squash], viewerDefault: .squash)
        try f.passes(polled: true)
        f.rounds.afterPoll(f.poll)
        #expect(f.mark?.question == nil && f.mark?.retrying == nil)
        #expect(f.rounds.ciQuestion(of: f.pr) == nil && f.rounds.queue.task(of: f.pr) == nil)
        let offer = MergeOffer(head: f.head, base: "main", method: .squash, methods: [.squash])
        #expect(f.claude == .readyToMerge(offer))
        #expect(f.mark?.handledHead == f.head && f.mark?.chain == [f.head])
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        try f.github(head: f.head, jobs: [CIJob(id: 104, run: 9003, name: "test")])
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()
    }

    // MARK: - The questions

    // Claude asks the user: the question goes to the Proposals panel with the head and the names of
    // the failed jobs, the row needs the user and one notification goes out. An edit that Claude
    // left in the copy isn't in its answer, so it stays.
    @Test func needsYouPutsTheQuestionInTheProposalsPanel() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        try await f.endTurn(result: f.result("needs-you", question: "Is the runner down?"))
        await ended(round)
        let open = try #require(f.rounds.ciQuestion(of: f.pr))
        #expect(open.question.text == "Is the runner down?" && open.question.byClaude)
        #expect(open.question.head == f.head && open.question.jobs == ["test"])
        #expect(open.failedJobs == ["test"])
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        #expect(f.claude == .proposals(proposals: 0, questions: 1))
        #expect(Rows.mine(f.poll, f.store.state, f.config).first?.questions == 1)
        #expect(try await f.branch() == f.head && f.polls.values.isEmpty)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == CIFixture.lines([11: "line eleven fixed"]))
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // An answer queues one round into the same session. The input holds the question and the
    // answer, and the answer allows one more fix also at the limits. The answered question goes
    // at the end of the round.
    @Test func anAnswerSendsOneRoundIntoTheSameSession() async throws {
        let f = try await CIFixture()
        let first = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("needs-you"))
        await ended(first)
        let pr = f.pr
        await f.store.update { state in
            state.prs[pr]?.ci?.fixes = 2
            state.prs[pr]?.ci?.retries = 1
            // An old reason to wait: the files of a safety net that the user then undid.
            state.prs[pr]?.waiting = WaitsForYou(
                reason: RoundFailure.changesNotOnGitHub.message(for: .ci), files: ["old.swift"],
                kind: .unpushedCI)
        }
        #expect(await f.rounds.answerCI(f.pr, .text("  No, fix the test.  ")))
        #expect(f.mark?.question?.answer == "No, fix the test.")
        #expect(f.store.state.queue.filter { $0.kind == .ci }.count == 1)
        #expect(f.rounds.ciQuestion(of: f.pr) == nil)
        #expect(await f.rounds.answerCI(f.pr, .text("Again.")) == false)
        let again = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        #expect(f.prompts.sends.first?.session == CIFixture.id && f.bgRuns.count == 1)
        let input = try f.inputFile()
        #expect(
            input["answer"] == ["question": "Is the network down?", "answer": "No, fix the test."])
        #expect(input["allowed"] == ["fix"])
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(again)
        let fix = try await f.branch()
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 3)
        #expect(f.mark?.question == nil)
        // The round proved the copy clean, so the old reason goes.
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        await f.end()
    }

    // A round that Bifrost couldn't start asks for nothing. Try again takes the question away and
    // starts one round, which works as the first would have.
    @Test func tryAgainAfterAFailedStartRunsOneRound() async throws {
        let f = try await CIFixture()
        f.deps.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "No such model.") }
        await ended(try f.pollNow())
        #expect(f.mark?.question?.step == .again && f.mark?.handledHead == f.head)
        #expect(await f.rounds.retryCI(f.pr))
        #expect(f.mark?.question == nil && f.mark?.handledHead == nil)
        #expect(f.store.state.queue.filter { $0.kind == .ci }.count == 1)
        #expect(await f.rounds.retryCI(f.pr) == false)
        await ended(f.rounds.queue.task(of: f.pr))
        // claude still can't start, so the question is back, and no poll tries it by itself.
        #expect(f.mark?.question?.step == .again && f.store.state.queue.isEmpty)
        f.rounds.afterPoll(f.poll)
        #expect(f.store.state.queue.isEmpty)
        await f.end()
    }

    // The round that took your answer fails on Bifrost's side, so the card has Try again and no
    // box. Try again hands the agent what you typed, also with the fixes used up, where a round
    // with no answer could only ask again.
    @Test func tryAgainKeepsTheAnswerYouTyped() async throws {
        let f = try await CIFixture()
        let first = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("needs-you"))
        await ended(first)
        let pr = f.pr
        await f.store.update { state in
            state.prs[pr]?.ci?.fixes = 2
            state.prs[pr]?.ci?.retries = 1
        }
        let good = f.github.answers[HeadQueries.name]
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        #expect(await f.rounds.answerCI(f.pr, .text("No, fix the test.")))
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.mark?.question?.step == .again && f.mark?.question?.answer == nil)
        #expect(f.mark?.question?.answered?.answer == "No, fix the test.")
        // A second failure in a row loses nothing either.
        #expect(await f.rounds.retryCI(f.pr))
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.mark?.question?.answered?.answer == "No, fix the test.")
        f.github.answers[HeadQueries.name] = good
        #expect(await f.rounds.retryCI(f.pr))
        #expect(f.mark?.question?.answer == "No, fix the test.")
        #expect(await f.rounds.retryCI(f.pr) == false)
        let again = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        let input = try f.inputFile()
        #expect(
            input["answer"] == ["question": "Is the network down?", "answer": "No, fix the test."])
        #expect(input["allowed"] == ["fix"])
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(again)
        #expect(f.mark?.question == nil && f.mark?.fixes == 3)
        await f.end()
    }

    // You answer, then stop the round. The card that comes back keeps what you typed for its box.
    @Test func aStoppedRoundKeepsTheAnswerYouTyped() async throws {
        let f = try await CIFixture()
        let first = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("needs-you"))
        await ended(first)
        #expect(await f.rounds.answerCI(f.pr, .text("No, fix the test.")))
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        let stop = Task { await f.rounds.stopSession(f.pr) }
        await ended(round)
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(stop)
        let question = try #require(f.mark?.question)
        #expect(question.text == CIStop.session(.stopped).question && question.answer == nil)
        #expect(question.step == nil && question.answered?.answer == "No, fix the test.")
        await f.end()
    }

    // The agent says that the checks of its fix failed, so nothing asks it to write the file
    // again, where it could change that one word, and nothing is pushed.
    @Test func aCIFixWithFailedChecksGetsNoCorrection() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        var fields = try #require(
            JSONDecoder().decode(JSONValue.self, from: f.result()).object)
        fields["checks"] = "failed"
        try ReviewData.json(.object(fields)).write(to: try f.files().result)
        let limit = f.deps.clock.nextDeadline?.offset
        await f.show(.idle)
        let due = f.deps.clock.now.offset + RoundEnd.settle
        await waitUntil { f.deps.clock.nextDeadline?.offset == due }
        f.deps.clock.advance(by: RoundEnd.settle)
        await waitUntil { f.deps.clock.nextDeadline?.offset == limit }
        await f.deps.poll()
        await ended(round)
        #expect(f.prompts.sends.isEmpty && f.held == nil)
        #expect(try await f.branch() == f.head)
        #expect(f.mark?.question?.text.contains("the checks field of a fix") == true)
        await f.end()
    }

    // The round of an answer meets the safety net: it changes nothing, and the row shows
    // Unpushed changes. The answer cleared the key of the failure, so after Discard changes the
    // next poll starts a round that reads the answer.
    @Test func anAnswerThatMeetsTheSafetyNetGoesAfterDiscard() async throws {
        let f = try await CIFixture()
        try await f.askedRound()
        try "person\n".write(
            toFile: f.worktree + "/" + CIFixture.file, atomically: false, encoding: .utf8)
        #expect(await f.rounds.answerCI(f.pr, .text("Fix the test.")))
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.store.state.prs[f.pr]?.waiting?.kind == .unpushedCI && f.prompts.sends.isEmpty)
        #expect(f.mark?.handledHead == nil && f.mark?.question?.answer == "Fix the test.")
        _ = await f.rounds.changesToDiscard(f.pr)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .discarded)
        try await f.roundReadsTheAnswer("Fix the test.")
        await f.end()
    }

    // The user turns the setting off before the round of an answer starts: the round ends with
    // no text. When the setting is on again, the next poll starts a round that reads the answer.
    @Test func anAnswerGoesWhenTheGateOpensAgain() async throws {
        let f = try await CIFixture()
        try await f.askedRound()
        #expect(await f.rounds.answerCI(f.pr, .text("Fix the test.")))
        f.rounds.apply(ReviewsConfig(fixCI: false))
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.prompts.sends.isEmpty && f.mark?.handledHead == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        f.rounds.apply(f.config)
        try await f.roundReadsTheAnswer("Fix the test.")
        await f.end()
    }

    // The round of an answer finds writes that wait (an outbox): it ends with no text. Once the
    // writes went and the retry time passed, the next poll starts a round that reads the answer.
    @Test func anAnswerGoesAfterTheWritesThatWait() async throws {
        let f = try await CIFixture()
        try await f.askedRound()
        let (pr, head, base) = (f.pr, f.head, f.base)
        let node = try #require(NodeID("PRRT_4"))
        await f.store.update { state in
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: base, startedAt: Rows.now, seen: [:],
                posts: [OutboxPost(id: "1", state: .todo, write: .resolve(item: node))])
        }
        #expect(await f.rounds.answerCI(f.pr, .text("Fix the test.")))
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.prompts.sends.isEmpty && f.mark?.handledHead == nil)
        await f.store.update { $0.prs[pr]?.outbox = nil }
        try await f.clock.sleep(for: WorkRule.readRetry)
        try await f.roundReadsTheAnswer("Fix the test.")
        await f.end()
    }

    // The user answers, but a push moves the head before the round of the answer runs (for
    // example, the request round of the same Send pushes its fix). The question was about the old
    // head: the round reads the new head and ends with no text, and the answer is not used. When
    // CI fails on the new head, the head gets its own round with a fresh budget.
    @Test func anAnswerForAHeadThatMovedIsNotUsedOnTheNewHead() async throws {
        let f = try await CIFixture()
        try await f.askedRound()
        let next = try await f.userPush()
        f.github.answers[HeadQueries.name] = .success(
            CIFixture.headRead(head: next, base: f.base, jobs: [CIFixture.test], done: false))
        #expect(await f.rounds.answerCI(f.pr, .text("Fix the test.")))
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.prompts.sends.isEmpty && f.mark?.question?.head == f.head)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.store.state.queue.isEmpty)
        try f.github(head: next, jobs: [CIJob(id: 105, run: 9005, name: "test")])
        #expect(f.rounds.ciQuestion(of: f.pr) == nil)
        let round = try f.pollNow()
        await f.typedTurnWorks(sends: 1)
        let input = try f.inputFile()
        #expect(input["answer"] == .null && input["allowed"] == ["fix", "retry"])
        #expect(input["tried"] == ["fixes": 0, "retries": 0])
        try await f.endTurn(result: f.result("needs-you", question: "Is the runner down?"))
        await ended(round)
        #expect(f.mark?.chain == [next] && f.mark?.question?.head == next)
        #expect(f.mark?.question?.answer == nil)
        await f.end()
    }

    // A poll while the round of an answer waits in the queue starts no second round: the answer
    // cleared the key of the failure, so the queued entry stops the rule.
    @Test func aPollWhileTheRoundOfAnAnswerWaitsStartsNoSecondRound() async throws {
        let f = try await CIFixture()
        try await f.askedRound()
        f.rounds.queue.isReady = { _ in false }
        #expect(await f.rounds.answerCI(f.pr, .text("Fix the test.")))
        #expect(f.mark?.handledHead == nil)
        let pull = try #require(f.poll.mine.first)
        let state = f.store.state
        #expect(
            !CIRule.startsRound(
                pull, state.prs[f.pr] ?? PRState(), state: state, config: f.config, busy: false))
        f.rounds.afterPoll(f.poll)
        #expect(f.store.state.queue.filter { $0.pr == f.pr && $0.kind == .ci }.count == 1)
        #expect(f.rounds.queue.waiting == [f.pr] && f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }

    // I handle it myself: the head is the user's, the question goes, and no round starts on that
    // head, also for other failed jobs.
    @Test func handleMyselfStopsTheRoundsOnThatHead() async throws {
        let f = try await CIFixture()
        let first = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("needs-you"))
        await ended(first)
        #expect(await f.rounds.answerCI(f.pr, .handleMyself))
        #expect(f.mark?.userHandles == f.head && f.mark?.question == nil)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.task(of: f.pr) == nil)
        #expect(f.rounds.ciQuestion(of: f.pr) == nil)
        try f.github(head: f.head, jobs: [CIJob(id: 104, run: 9003, name: "test")])
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.bgRuns.count == 1)
        await f.end()
    }

    // With the setting off or with no consent, the CI question hides and an answer does nothing.
    // A blank answer and an answer over the limit do nothing either.
    @Test func theCIQuestionHidesWithoutConsent() async throws {
        let f = try await CIFixture()
        let first = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("needs-you"))
        await ended(first)
        #expect(f.rounds.ciQuestion(of: f.pr) != nil)
        f.rounds.apply(ReviewsConfig(fixCI: false))
        #expect(f.rounds.ciQuestion(of: f.pr) == nil)
        #expect(await f.rounds.answerCI(f.pr, .text("Fix it.")) == false)
        #expect(await f.rounds.answerCI(f.pr, .handleMyself) == false)
        f.rounds.apply(ReviewsConfig(fixCI: true))
        await f.store.update { $0.ciConsent = nil }
        #expect(f.rounds.ciQuestion(of: f.pr) == nil)
        #expect(await f.rounds.answerCI(f.pr, .text("Fix it.")) == false)
        await f.store.update { $0.consentToCIFix() }
        #expect(await f.rounds.answerCI(f.pr, .text("   ")) == false)
        let long = String(repeating: "a", count: Question.maxAnswer + 1)
        #expect(await f.rounds.answerCI(f.pr, .text(long)) == false)
        #expect(f.mark?.question?.answer == nil && f.mark?.userHandles == nil)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }
}

extension CIRoundTests.Writes {
    // MARK: - The gate

    // A failed status of another CI service, or a failed check run of another app, is status
    // only: no round starts, and nothing reads GitHub.
    @Test func otherCIServicesAreStatusOnly() async throws {
        let f = try await CIFixture(jobs: [])
        f.poll.mine[0].checks = HeadChecks(
            rollup: .failing,
            checks: [
                HeadCheck(name: "ci/legacy", outcome: .failed("FAILURE"), source: .status),
                HeadCheck(name: "deploy", outcome: .failed("FAILURE"), source: .app("other-app")),
            ], onHead: true)
        f.poll.mine[0].failedChecks = 2
        f.poll.mine[0].ci = .failing
        f.rounds.afterPoll(f.poll)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.task(of: f.pr) == nil)
        #expect(f.github.calls.isEmpty && f.bgRuns.isEmpty)
        let row = try #require(Rows.mine(f.poll, f.store.state, f.config).first)
        #expect(row.mineState?.claude == .waiting && row.tag != nil)
        // A failed Actions job next to them starts a round.
        f.poll.mine[0].checks.checks.append(try CIFixture.check(CIFixture.test))
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()
    }

    // A PR with conflicts gets no CI round: with the conflict setting off nothing starts, and with
    // it on the conflict round goes first.
    @Test func aConflictingPRWaitsForTheConflictRound() async throws {
        let f = try await CIFixture()
        f.poll.mine[0].mergeable = .conflicting
        f.rounds.afterPoll(f.poll)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.task(of: f.pr) == nil)
        // With no conflicts, the same failure starts a round.
        f.poll.mine[0].mergeable = .mergeable
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()

        let g = try await CIFixture(config: ReviewsConfig(resolveConflicts: true, fixCI: true))
        await g.store.update { $0.consentToConflictFix() }
        g.poll.mine[0].mergeable = .conflicting
        g.rounds.afterPoll(g.poll)
        #expect(g.store.state.queue.map(\.kind) == [.conflict])
        // The fresh read sees no conflicts, so the conflict round ends with no text, and the CI
        // rule still waits for the poll to show no conflicts.
        await ended(g.rounds.queue.task(of: g.pr))
        g.rounds.afterPoll(g.poll)
        #expect(g.rounds.queue.task(of: g.pr) == nil && g.mark == nil)
        await g.end()
    }

    // MARK: - The checks before the writes

    // Another person pushes to feat during the turn: the push finds new commits and pushes
    // nothing (BranchMoved.stop), with no question, and the copy goes back to the head. The
    // push had begun, so the kept fix joins the chain.
    @Test func aBranchThatMovesDuringTheRoundGetsNoFix() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        let moved = try await f.userPush()
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == moved)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.ci?.question == nil && state.round == nil && state.lastError == nil)
        let fix = try #require(f.heldChange?.commit)
        #expect(state.ci?.chain == [f.head, fix])
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // The user turns the setting off during the turn: the round checks the gate again before the
    // re-run and before the push, so nothing goes to GitHub, with no text.
    @Test func turningTheSettingOffStopsTheRerunAndThePush() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        f.rounds.apply(ReviewsConfig(fixCI: false))
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        #expect(f.reruns.isEmpty && f.mark?.retries == 0 && f.mark?.retrying == nil)
        #expect(f.mark?.question == nil && f.store.state.prs[f.pr]?.round == nil)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()

        let g = try await CIFixture()
        let fix = try g.pollNow()
        await g.sessionWorks()
        try g.fix()
        g.rounds.apply(ReviewsConfig(fixCI: false))
        try await g.endTurn(result: g.result())
        await ended(fix)
        #expect(try await g.branch() == g.head)
        #expect(g.mark?.fixes == 0 && g.mark?.question == nil)
        #expect(g.store.state.prs[g.pr]?.round == nil)
        #expect(await g.worktreeHead() == g.head)
        await g.end()
    }

    // The user turns the setting off while the first re-run write runs: the gate is checked again
    // just before the next write, after the gap, so only the first run is re-run. The round ends
    // as a re-run.
    @Test func theGateIsCheckedAgainBeforeEachRerun() async throws {
        let jobs = [
            CIJob(id: 101, run: 9001, name: "test"), CIJob(id: 102, run: 9002, name: "lint"),
        ]
        let f = try await CIFixture(jobs: jobs)
        let round = try f.pollNow()
        await f.sessionWorks()
        let rounds = f.rounds
        f.github.onWrite = { write in
            if case .rerunFailedJobs = write { rounds.apply(ReviewsConfig(fixCI: false)) }
        }
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        #expect(f.reruns == [try run(9001)])
        #expect(f.clock.spans == [RoundWrites.postGap])
        #expect(f.mark?.retries == 1 && f.mark?.retrying == f.head)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.mark?.question == nil)
        #expect(f.polls.values.count == 1)
        await f.end()
    }

    // The user turns the setting off right after the save of the re-run: no write goes, the
    // round ends with no text, and the row doesn't show Retrying CI. The re-run stays spent.
    @Test func aGateThatClosesAfterTheRerunSaveSendsNothing() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        f.closeGate { $0.round?.phase == .posting }
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        #expect(f.reruns.isEmpty && f.mark?.retries == 1 && f.mark?.retrying == nil)
        #expect(f.mark?.question == nil && f.store.state.prs[f.pr]?.round == nil)
        #expect(f.claude != .retryingCI && f.polls.values.isEmpty)
        await f.end()
    }

    // The user turns the setting off right after the save of the fix: the gate is checked again
    // just before the push, so nothing goes to GitHub, and the copy goes back to the head. The
    // fix stays spent.
    @Test func aGateThatClosesAfterTheFixSavePushesNothing() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        f.closeGate { $0.round?.fixSHA != nil }
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(f.mark?.fixes == 1 && f.mark?.chain == [f.head] && f.mark?.question == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.polls.values.isEmpty)
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // GitHub refuses the fix because the gh login has no workflow scope: nothing is pushed, the
    // question says what to run, and the Event log keeps the line of GitHub.
    @Test func aPushThatLacksTheWorkflowScopeNamesTheCommand() async throws {
        let f = try await CIFixture(config: ReviewsConfig(fixCI: true, signedCommits: true))
        let line =
            "refusing to allow an OAuth App to create or update workflow without workflow scope"
        f.github.answers["createCommitOnBranch"] = .failure(.refused(line))
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == f.head && f.signedWrites == 1)
        let question = try #require(f.mark?.question)
        #expect(
            question.text
                == "GitHub refused the agent's fix because it changes a workflow file and your "
                + "GitHub login can't push workflow changes, so run gh auth refresh -h github.com "
                + "-s workflow in a terminal. Tell the agent what to try next, or fix it yourself.")
        #expect(question.head == f.head && !question.byClaude)
        #expect(f.events.values.contains { $0.contains(line) })
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A re-run write that times out may have reached GitHub: the question sends the user to
    // GitHub, and Bifrost never sends it again: not after a restart in posting (the same question
    // comes again), not at the next poll, and not for an answer (the round of the answer may not
    // give a re-run).
    @Test func aRerunThatMayHaveGoneIsNeverSentAgain() async throws {
        let f = try await CIFixture()
        f.github.answers[FakeGitHub.rerunKey] = .failure(.timedOut)
        let round = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        #expect(f.reruns.count == 1)
        #expect(f.mark?.question?.text == CIStop.rerun(.timedOut).question)
        #expect(f.mark?.question?.byClaude == false)
        #expect(f.mark?.retries == 1 && f.mark?.retrying == f.head)
        #expect(f.polls.values.count == 1 && f.events.values.count == 1)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        let (pr, head) = (f.pr, f.head)
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .posting, startedAt: Rows.now, at: Rows.now, headSHA: head, kind: .ci)
        }
        await f.restart()
        #expect(f.store.state.prs[f.pr]?.round == nil && f.rounds.queue.task(of: f.pr) == nil)
        #expect(f.mark?.retrying == nil)
        #expect(f.mark?.question?.text == CIStop.unknownRerun.question)
        f.rounds.afterPoll(f.poll)
        // The poll also looked for an own request file of the session, and a round waits for that.
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.reruns.count == 1)
        #expect(await f.rounds.answerCI(f.pr, .text("Try it again.")))
        let again = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        #expect(try f.inputFile()["allowed"] == ["fix"])
        try await f.endTurn(result: f.result("needs-you", question: "Is the runner down?"))
        await ended(again)
        #expect(f.reruns.count == 1 && f.mark?.retries == 1)
        #expect(f.mark?.question?.text == "Is the runner down?")
        await f.end()
    }

    // A fix that reached GitHub before the quit goes no second time: the start finds it on the
    // branch and the round ends as pushed.
    @Test func aPostingFixThatLandedGoesNoSecondTime() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: true)
        await f.restart()
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await ended(round)
        #expect(try await f.branch() == fix)
        #expect(try await f.object(fix).parents == [f.head])
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.mark?.question == nil)
        #expect(f.bgRuns.isEmpty && f.polls.values.count == 1)
        await f.end()
    }

    // The fix was posting when Bifrost quit, and it isn't on the branch: the push never got there,
    // or it did and somebody put the branch back. Nothing tells those apart, so although the same
    // failure stands, nothing goes by itself. The card says so and one click sends it.
    @Test func aPostingFixThatIsntOnTheBranchWaitsForAClick() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == f.head)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.heldChange?.commit == fix && f.held?.outOfDate == false)
        #expect(
            f.held?.line
                == "Pending review - this isn't on the branch now, and Bifrost can't tell whether "
                + "it was removed or never got there")
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1 && f.mark?.question == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values == [.ciFixHeld(f.pr)])
        f.givesFullRead(head: f.head)
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(ends == [CIHold.item: .done(pushed: fix)])
        #expect(try await f.branch() == fix && f.held == nil)
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        await f.end()
    }

    // git can't read the finished fix at the start, so no card can hold it yet. The CI question
    // keeps it and says so, each poll tries again without asking or logging twice, and once git
    // answers the fix is on its card.
    @Test func aPostingFixGitCantReadIsTriedAgainAtThePolls() async throws {
        let git = CIBrokenGit()
        let f = try await CIFixture(runner: git)
        let fix = try await f.postingFix(pushed: false)
        git.fail("cat-file")
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        let asked = f.mark?.question
        #expect(
            asked?.text
                == "There's a finished fix for this, but git couldn't read it just now. Bifrost "
                + "will keep trying, or you can tell it what to try next.")
        #expect(asked?.fix == fix && f.held == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.polls.values.isEmpty)
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        // One line for the question, and one because the copy left a commit git can't vouch for.
        let lines = f.events.values
        #expect(lines.count == 2 && lines.contains(CopyTexts.leftBehind(f.pr, fix)))
        await ended(try f.pollNow())
        #expect(f.mark?.question == asked && f.held == nil && f.events.values == lines)
        git.fail(nil)
        await ended(try f.pollNow())
        #expect(f.heldChange?.commit == fix && f.held?.outOfDate == false)
        #expect(f.mark?.question == nil && f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        #expect(try await f.branch() == f.head && f.bgRuns.isEmpty)
        await f.end()
    }

    // The commit of the fix is damaged, so no poll will ever read it. After a few tries Bifrost
    // stops and says so once, and the question stays. The next head then gets its round.
    @Test func aFixGitCanNeverReadDoesntHoldUpThePR() async throws {
        let git = CIBrokenGit()
        let f = try await CIFixture(runner: git)
        let fix = try await f.postingFix(pushed: false)
        git.fail("cat-file")
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        for _ in 1...3 { await ended(try f.pollNow()) }
        #expect(
            f.mark?.question?.text
                == "There's a finished fix for this, but git can't read it, so Bifrost has stopped "
                + "trying. Say what to try next to start another one, or fix it yourself.")
        #expect(f.mark?.question?.fix == fix && f.held == nil)
        #expect(
            f.events.values.last
                == "Reviews: git still can't read the finished CI fix for Owner-A/Repo-A#7, so "
                + "Bifrost has stopped trying.")
        #expect(f.events.values.count == 3)
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.store.state.queue.isEmpty)
        #expect(Rows.mine(f.poll, f.store.state, f.config).first?.questions == 1)
        git.fail(fix.hex)
        let moved = try await f.userPush()
        try f.github(head: moved, jobs: [CIJob(id: 202, run: 9002, name: "test")])
        _ = try f.pollNow()
        await f.sessionWorks()
        #expect(f.mark?.chain == [moved] && f.bgRuns.count == 1)
        await f.end()
    }

    // While git couldn't read the fix, its head passed: the fix is kept as unused, as any finished
    // fix is, and the question goes only then.
    @Test func aFixGitCouldntReadIsKeptAfterAPass() async throws {
        let git = CIBrokenGit()
        let f = try await CIFixture(runner: git)
        let fix = try await f.postingFix(pushed: false)
        git.fail("cat-file")
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        try f.passes(polled: true)
        await ended(try f.pollNow())
        #expect(f.mark?.question?.fix == fix && f.held == nil)
        git.fail(nil)
        await ended(try f.pollNow())
        #expect(f.heldChange?.commit == fix && f.held?.outOfDate == true)
        #expect(f.mark?.question == nil)
        #expect(try await f.branch() == f.head && f.bgRuns.isEmpty)
        await f.end()
    }

    // An answer to that question goes to a new round like any other, and the fix goes with it.
    // While a poll has the fix in hand, the answer isn't taken, so its text stays in the box.
    @Test func anAnswerTakesOverFromAFixGitCantRead() async throws {
        let git = CIBrokenGit()
        let f = try await CIFixture(runner: git)
        _ = try await f.postingFix(pushed: false)
        git.fail("cat-file")
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        let again = try f.pollNow()
        #expect(await !f.rounds.answerCI(f.pr, .text("Pin the version.")))
        await ended(again)
        git.fail(nil)
        #expect(await f.rounds.answerCI(f.pr, .text("Pin the version.")))
        #expect(f.mark?.question?.answer == "Pin the version.")
        await f.sessionWorks()
        #expect(f.held == nil)
        await f.end()
    }

    // The commit is gone from the clone, so no later try could find it: the round ends with the
    // question it always had, and no poll tries again. It may have been on the branch, so a pass
    // that ends the question frees no later failure for a round either.
    @Test func aPostingFixThatsGoneFromTheCloneIsntTriedAgain() async throws {
        let f = try await CIFixture()
        _ = try await f.postingFix(pushed: false)
        let (pr, gone) = (f.pr, try #require(CommitID(String(repeating: "f", count: 40))))
        await f.store.update { $0.prs[pr]?.round?.fixSHA = gone }
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.mark?.question?.text.hasPrefix("Bifrost couldn't push the agent's fix") == true)
        #expect(f.mark?.question?.fix == nil && f.held == nil)
        #expect(f.mark?.chain == [f.head, gone])
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        try f.passes(polled: true)
        f.rounds.afterPoll(f.poll)
        try #require(f.mark?.question == nil)
        try f.github(head: f.head, jobs: [CIJob(id: 202, run: 9001, name: "test")])
        await ended(try f.pollNow())
        #expect(f.mark?.question?.text == ProposalTexts.ciFixTakenOff && f.bgRuns.isEmpty)
        await f.end()
    }

    // The same with Sign commits through GitHub on: nothing goes by itself, and the click goes as
    // one createCommitOnBranch write with the paths of the fix, whose commit joins the chain.
    @Test func aSignedPostingFixWaitsForAClickToo() async throws {
        let f = try await CIFixture(config: ReviewsConfig(fixCI: true, signedCommits: true))
        f.playSignedCommits()
        let fix = try await f.postingFix(pushed: false)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == f.head && f.signedWrites == 0)
        f.givesFullRead(head: f.head)
        _ = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        let paths = f.github.calls.compactMap { call -> [String]? in
            if case .write(.createSignedCommit(let commit)) = call {
                commit.changes.map(\.path)
            } else {
                nil
            }
        }
        #expect(paths == [[CIFixture.file]])
        let made = try await f.branch()
        #expect(made != fix && made != f.head)
        #expect(try await f.object(made).parents == [f.head])
        #expect(f.mark?.chain == [f.head, fix, made] && f.mark?.fixes == 1)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.mark?.question == nil)
        await f.end()
    }

    // A posting fix whose fresh read fails after the next start pushes nothing: the copy goes
    // back to the head, and the CI question says why.
    @Test func aPostingFixWhoseReadFailsGoesBackToTheHead() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        #expect(await f.worktreeHead() == fix)
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(await f.worktreeHead() == f.head)
        #expect(try await f.branch() == f.head)
        #expect(f.mark?.question?.text == CIStop.session(.readFailed(.timedOut)).question)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        await f.end()
    }

    // CI passed while Bifrost was shut, and the fix never reached the branch: it's kept as out of
    // date rather than pushed. The save before the push counted it, so it still counts once, and it
    // joins the chain, as it may have been there and been taken off.
    @Test func aPostingFixAfterAPassIsSetAside() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        try f.passes()
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == f.head)
        #expect(f.heldChange?.commit == fix && f.held?.outOfDate == true)
        #expect(f.mark?.fixes == 1 && f.mark?.chain == [f.head, fix] && f.mark?.question == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values.isEmpty)
        #expect(f.events.values == [CIUnused.passed.eventLine(for: f.pr)])
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // CI runs again at the next start, so the fix that isn't on the branch waits on a current card
    // that says both. It counts once.
    @Test func aPostingFixWaitsWhileCIRunsAgain() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        let running = CIUnclearCase.running.answer(head: f.head, base: f.base)
        f.github.answers[HeadQueries.name] = running
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == f.head)
        #expect(f.heldChange?.commit == fix && f.held?.outOfDate == false)
        #expect(
            f.held?.line
                == "Pending review - this isn't on the branch now, and Bifrost can't tell whether "
                + "it was removed or never got there, and CI is running again")
        #expect(f.mark?.fixes == 1 && f.mark?.chain == [f.head, fix] && f.mark?.question == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values == [.ciFixHeld(f.pr)])
        await f.end()
    }

    // A fix that reached the branch before the quit is recorded as pushed, whatever CI, the
    // setting or the PR say now: nothing goes again and nothing is asked or held.
    @Test(arguments: ["passed", "closed", "off"])
    func aPostingFixThatLandedIsRecordedWhateverGitHubSays(_ now: String) async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: true)
        switch now {
        case "passed": try f.passes()
        case "closed":
            f.github.answers[HeadQueries.name] = .success(
                CIFixture.headRead(
                    head: f.head, base: f.base, jobs: [CIFixture.test], state: "MERGED"))
        default: await f.store.update { $0.ciConsent = nil }
        }
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == fix)
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        #expect(f.mark?.question == nil && f.held == nil && f.events.values.isEmpty)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        await f.end()
    }

    // A session that didn't start, and one that went away in its turn, each say what happened: the
    // user stopped neither. The Event log has one line for each.
    @Test func aFailedStartAndAVanishedSessionSayWhy() async throws {
        let f = try await CIFixture()
        f.deps.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "No such model.") }
        await ended(try f.pollNow())
        let why = StepReason(.claudeReported("No such model."))
        #expect(f.mark?.question?.text == CIStop.session(.startFailed(why)).question)
        let line = "Bifrost couldn't fix the failed checks of \(f.pr.text). \(why.log)"
        #expect(f.events.values == [line])
        await f.end()

        let g = try await CIFixture()
        let round = try g.pollNow()
        await g.sessionWorks()
        await g.deps.sessionGoes(CIFixture.id)
        await ended(round)
        #expect(g.mark?.question?.text == CIStop.session(.sessionEnded).question)
        #expect(g.mark?.question?.step == .again)
        #expect(
            g.events.values == [
                "Bifrost couldn't fix the failed checks of \(g.pr.text). The session went "
                    + "away before it finished."
            ])
        await g.end()
    }

    // Bifrost can't read the PR, or can't fetch the branch, so it can't tell whether the fix went:
    // nothing goes, the fix waits on a card that says so, and it joins the chain, so a failure on
    // it keeps the budget. The card's Apply looks on the branch first, and sends nothing for a fix
    // that's there.
    @Test(arguments: [false, true])
    func aPostingFixBifrostCantLookForIsHeldAndInTheChain(_ canRead: Bool) async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: true)
        let away = f.bare + ".away"
        if canRead {
            try FileManager.default.moveItem(atPath: f.bare, toPath: away)
        } else {
            f.github.answers[HeadQueries.name] = .failure(.timedOut)
        }
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        if canRead { try FileManager.default.moveItem(atPath: away, toPath: f.bare) }
        #expect(try await f.branch() == fix)
        #expect(f.heldChange?.commit == fix && f.held?.outOfDate == false)
        #expect(
            f.held?.line
                == "Pending review - Bifrost couldn't tell whether this reached GitHub")
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values == [.ciFixHeld(f.pr)])
        #expect(await f.worktreeHead() == f.head)
        try f.github(head: f.head)
        f.givesFullRead(head: f.head)
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(ends == [CIHold.item: .done(pushed: fix)])
        #expect(try await f.branch() == fix && f.held == nil)
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        await f.end()
    }

    // A quit after the fix got its held ref and before the save that ends the round: the next
    // start finds the same commit, so there's one card and one ref, and the fix counts once. A
    // start after that changes nothing.
    @Test func aSecondRestartHoldsOnceAndCountsOnce() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        try f.passes()
        let git = f.repos.store.git
        let plan = HeldPlan(
            owner: CIHold.item, message: "fix: correct line eleven", paths: [CIFixture.file])
        _ = try await HeldChanges(git: git).hold(fix, plan, head: f.head, pr: f.pr)
        for _ in 1...2 {
            await f.restart()
            await ended(f.rounds.queue.task(of: f.pr))
            let state = try #require(f.store.state.prs[f.pr])
            #expect(state.round == nil && state.ci?.fixes == 1 && state.heldCommits == [fix])
            #expect(f.held?.outOfDate == true)
            #expect(try await f.heldRefs() == 1)
            #expect(try await f.branch() == f.head)
        }
        #expect(f.events.values.count == 1)
        await f.end()
    }

    // GitHub signed the fix before the quit, and "Sign commits through GitHub" is off now: its
    // commit is found all the same and joins the chain, and nothing goes.
    @Test func aSignedFixThatLandedIsFoundWithSigningOff() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        let made = try await f.landSigned()
        try #require(made != fix)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == made && f.signedWrites == 0)
        #expect(f.mark?.chain == [f.head, made] && f.mark?.fixes == 1)
        #expect(f.mark?.question == nil && f.held == nil && f.events.values.isEmpty)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        await f.end()
    }

    // The held fix goes in a submission by the same rules as in an Apply: not once its checks pass,
    // and with the failure still there it's pushed, joins the chain and its card goes.
    @Test(arguments: [false, true]) func aHeldFixInASubmission(_ passes: Bool) async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        f.givesFullRead(head: f.head)
        let made = try await f.rounds.putTogether(
            [DraftFix(id: CIHold.item, commit: fix)], on: f.head, of: f.pr
        ).get()
        #expect(made.push.to == fix)
        if passes { try f.passes() }
        let why = await f.rounds.refusal(of: made.push, on: f.pr, checked: [], shown: [:])
        if passes {
            #expect(why == ProposalTexts.fixesChanged && f.held?.outOfDate == true)
            #expect(
                await f.rounds.putTogether(made.draft, on: f.head, of: f.pr)
                    == .failure(.gone(CIHold.item)))
        } else {
            #expect(why == nil)
            #expect(try await f.rounds.push(made.push, on: f.pr, sends: true) == fix)
            await f.rounds.landed(made.push, on: f.pr)
            #expect(try await f.branch() == fix && f.held == nil)
            #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        }
        await f.end()
    }

    // The PR closed and the fix never reached its branch: the fix is kept as out of date, as the PR
    // can open again, and the failure is free for a round then. After a merge the fix is dropped,
    // and its commit is saved. A branch that's gone from GitHub by then ends it
    // the same way.
    @Test(arguments: [false, true], ["CLOSED", "MERGED"])
    func aPostingFixOfAClosedPRIsKept(_ branchGone: Bool, _ now: String) async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        f.github.answers[HeadQueries.name] = .success(
            CIFixture.headRead(
                head: f.head, base: f.base, jobs: [CIFixture.test], state: now))
        if branchGone {
            try await f.repos.setup(["update-ref", "-d", "refs/heads/feat"], in: f.bare)
        }
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        if now == "CLOSED" {
            #expect(
                f.events.values
                    == ["Reviews: Owner-A/Repo-A#7 was closed, so Bifrost kept its CI fix."])
            #expect(f.heldChange?.commit == fix && f.held?.outOfDate == true)
            #expect(try await f.heldRefs() == 1)
        } else {
            let why: CIDropped = branchGone ? .branchGone : .merged
            // The fix is off GitHub for good, so it's among the saved commits.
            #expect(f.events.values.first == why.eventLine(for: f.pr) && f.held == nil)
            #expect(f.events.values.count == 2)
        }
        #expect(f.mark?.fixes == 1 && f.mark?.question == nil && f.mark?.handled == [])
        let kept = await f.repos.store.saved.list().map { $0.reasons.map(\.kind) }
        #expect(kept == (now == "CLOSED" ? [] : [[.earlierCommits]]))
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values.isEmpty)
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // The commit is saved before the look at what goes out, so a quit in between leaves a fix that
    // nobody looked through. The start does it for the card, which Apply all then leaves out.
    @Test func aFixFoundAtAStartIsLookedThroughForItsCard() async throws {
        let f = try await CIFixture()
        let token = "ghp_" + String(repeating: "a", count: 36)
        let fix = try await f.postingFix(pushed: false, text: token)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == f.head)
        #expect(f.heldChange?.commit == fix && f.held?.mayHold == .token)
        #expect(f.held?.checks == nil)
        await f.end()
    }

    // A re-run that was posting when Bifrost quit can be on GitHub: the next start sends nothing,
    // and the question of its head sends the user to GitHub. The row needs the user and doesn't
    // show Retrying CI, and no round starts on the head.
    @Test func aPostingRerunAtAStartAsksAndSendsNothing() async throws {
        let f = try await CIFixture()
        let (pr, head) = (f.pr, f.head)
        let key = [try job(101)]
        await f.store.update { state in
            var prState = PRState()
            prState.round = ActiveRound(
                phase: .posting, startedAt: Rows.now, at: Rows.now, headSHA: head, kind: .ci)
            prState.ci = CIMark(
                chain: [head], retries: 1, handledHead: head, handled: key, retrying: head)
            state.prs[pr] = prState
        }
        await f.restart()
        let question = try #require(f.mark?.question)
        #expect(
            question.text
                == "Bifrost can't tell whether GitHub re-ran the failed jobs, so check the pull "
                + "request there.")
        #expect(question.head == f.head && !question.byClaude && question.answer == nil)
        #expect(f.mark?.retrying == nil && f.mark?.retries == 1)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.store.state.queue.isEmpty)
        #expect(f.reruns.isEmpty && f.claude == .proposals(proposals: 0, questions: 1))
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }

    // A fix that was posting when Bifrost quit meets a closed gate at the next start: nothing is
    // pushed and the copy goes back to the head. Its push may have begun, so when the gate opens
    // again and the same failure still stands, Bifrost asks and starts no round.
    @Test func aPostingFixThatMeetsAClosedGateAsksWhenItOpens() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        await f.store.update { $0.ciConsent = nil }
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == f.head)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1 && f.mark?.question == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        await f.store.update { $0.consentToCIFix() }
        await ended(try f.pollNow())
        #expect(try await f.branch() == f.head && f.bgRuns.isEmpty && f.prompts.sends.isEmpty)
        #expect(f.mark?.question?.text == ProposalTexts.ciFixTakenOff)
        #expect(f.mark?.question?.head == f.head && f.mark?.fixes == 1)
        await f.end()
    }

    // The gate closed before the push of the fix began, so nothing can be on GitHub: when it opens
    // again, the next poll starts a round, and the fix stays counted.
    @Test func aFixWhosePushNeverBeganStartsAgainWhenTheGateOpens() async throws {
        let f = try await CIFixture()
        let first = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        f.closeGate { $0.round?.phase == .posting }
        try await f.endTurn(result: f.result())
        await ended(first)
        #expect(try await f.branch() == f.head)
        #expect(f.mark?.chain == [f.head] && f.mark?.fixes == 1 && f.mark?.question == nil)
        f.rounds.apply(f.config)
        let round = try f.pollNow()
        await f.typedTurnWorks(sends: 1)
        try await f.endTurn(result: f.result("needs-you"))
        await ended(round)
        #expect(f.mark?.question?.byClaude == true)
        #expect(f.mark?.chain == [f.head] && f.mark?.fixes == 1)
        await f.end()
    }
}

extension CIRoundTests.People {
    // MARK: - The logs

    // A log over the limit goes in cut: its file starts with the cut note, and the input says so.
    // A job whose log GitHub does not give has no file, and the input names the reason.
    @Test func aLogOverTheLimitGoesInCut() async throws {
        let jobs = [CIFixture.test, CIJob(id: 102, run: 9001, name: "lint")]
        let f = try await CIFixture(jobs: jobs)
        let line = String(repeating: "x", count: 99) + "\n"
        f.github.answers["job-log 101"] = .success(Data(String(repeating: line, count: 2_100).utf8))
        f.github.answers["job-log 102"] = nil
        let round = try f.pollNow()
        await f.sessionWorks()
        let files = try f.files()
        let file = CIInput.Files.log(files, job: try job(101))
        let log = try String(contentsOf: file, encoding: .utf8)
        #expect(log.hasPrefix(CILog.cutNote))
        #expect(log.utf8.count <= CILog.keptBytes + CILog.cutNote.utf8.count)
        let failed = try #require(f.inputFile()["failed"]?.array)
        #expect(failed.first?.object?["logCut"] == .bool(true))
        #expect(failed.first?.object?["log"]?.string == file.path(percentEncoded: false))
        #expect(failed.last?.object?["logMissing"] == "gone")
        #expect(failed.last?.object?["log"] == .null)
        let other = CIInput.Files.log(files, job: try job(102))
        #expect(!FileManager.default.fileExists(atPath: other.path(percentEncoded: false)))
        try await f.endTurn(result: f.result("needs-you"))
        await ended(round)
        await f.end()
    }

    // MARK: - The work of a person

    // The safety net: changes in the copy that no round made stop the round before it moves the
    // copy. They stay, no session starts, and the row shows Unpushed changes with the files. The
    // key of the failure goes back, so after Discard changes the next poll starts the round.
    @Test func theSafetyNetKeepsTheWorkOfThePersonAndStartsNoRound() async throws {
        let f = try await CIFixture()
        try await f.placeCopy()
        try "person\n".write(
            toFile: f.worktree + "/" + CIFixture.file, atomically: false, encoding: .utf8)
        await ended(try f.pollNow())
        #expect(f.bgRuns.isEmpty && f.prompts.sends.isEmpty)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.waiting?.reason == RoundFailure.changesNotOnGitHub.message(for: .ci))
        #expect(state.waiting?.kind == .unpushedCI && state.waiting?.files == [CIFixture.file])
        #expect(state.round == nil && state.lastError == nil && state.ci?.question == nil)
        #expect(state.ci?.handledHead == nil && state.ci?.handled == [])
        #expect(f.fileA == "person\n")
        #expect(f.claude == .unpushedCI)
        #expect(Rows.mine(f.poll, f.store.state, f.config).first?.unsavedFiles == 1)
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        _ = await f.rounds.changesToDiscard(f.pr)
        #expect(await f.rounds.discardChanges(f.pr, click: UserClick()) == .discarded)
        #expect(f.store.state.prs[f.pr]?.waiting == nil)
        let again = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("needs-you"))
        await ended(again)
        #expect(f.mark?.question?.head == f.head)
        await f.end()
    }

    // A file that somebody saved in the copy while the round ran, and that the fix doesn't have:
    // the fix goes without it, the file stays, and the next round stops and names it.
    @Test func aFileSavedDuringTheTurnStaysAndTheFixGoes() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        let file = f.worktree + "/person.txt"
        try "mine\n".write(toFile: file, atomically: false, encoding: .utf8)
        try await f.endTurn(result: f.result())
        await ended(round)
        let fix = try await f.branch()
        #expect(
            await f.sourceGit(["diff", "--name-only", f.head.hex, fix.hex]) == CIFixture.file)
        #expect(f.mark?.chain == [f.head, fix] && f.store.state.prs[f.pr]?.waiting == nil)
        #expect(FileManager.default.fileExists(atPath: file))
        try await f.followBranch()
        try f.github(head: fix, jobs: [CIJob(id: 102, run: 9002, name: "lint")])
        await ended(try f.pollNow())
        #expect(f.store.state.prs[f.pr]?.waiting?.files == ["person.txt"])
        #expect(f.prompts.sends.isEmpty && FileManager.default.fileExists(atPath: file))
        await f.end()
    }

    // A fix that waits on a card leaves the copy even when a file saved during the turn keeps the
    // copy from its reset. So an own request never commits on top of it and pushes it with no
    // click.
    @Test func aHeldFixLeavesACopyThatStays() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        try f.changeApp()
        try "mine\n".write(
            toFile: f.worktree + "/person.txt", atomically: false, encoding: .utf8)
        try await f.endTurn(result: f.result(paths: [CIFixture.app, CIFixture.file]))
        await ended(round)
        #expect(f.heldChange?.paths == [CIFixture.app, CIFixture.file])
        #expect(try await f.branch() == f.head)
        #expect(await f.worktreeHead() == f.head)
        #expect(await f.repos.store.changedPaths(f.pr) == ["person.txt"])
        await f.end()
    }

    // A person edits the fixed file after the end of the turn and before its commit: nothing is
    // pushed, the edit stays, and the row shows Unpushed changes with the file. The end of the turn
    // reads git status once, so the edit comes after the second.
    @Test func anEditOfTheFixAfterTheTurnNeedsYou() async throws {
        let runner = CIHookRunner()
        let f = try await CIFixture(runner: runner)
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        let file = f.worktree + "/" + CIFixture.file
        runner.afterStatus(2) {
            try? "mine\n".write(toFile: file, atomically: false, encoding: .utf8)
        }
        try await f.endTurn(result: f.result())
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.waiting?.kind == .unpushedCI && state.waiting?.files == [CIFixture.file])
        #expect(state.round == nil && state.lastError == nil && state.ci?.question == nil)
        #expect(state.ci?.fixes == 0 && state.ci?.handledHead == nil)
        #expect(try await f.branch() == f.head)
        #expect(f.fileA == "mine\n")
        await f.end()
    }

    // The user asks Claude for a change while the round runs (an own request file at the end of
    // the turn): the CI fix does not go, the own request waits for the user at the end of the job,
    // as the agent can write the file by itself, and the key of the failure goes back. Try again
    // pushes the change.
    @Test func anOwnRequestInTheTurnWaitsForTheUserAndSoDoesTheFailure() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix("line eleven renamed")
        try f.writeOwnRequest(head: f.head)
        try await f.endTurn(result: f.result())
        await ended(round)
        try await f.ownWaits()
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.ci?.fixes == 0 && state.ci?.handledHead == nil)
        #expect(state.ci?.question == nil && state.round == nil && state.lastError == nil)
        await f.rounds.tryAgain(f.pr)
        let pr = f.pr
        await waitUntil { f.store.state.prs[pr]?.outbox == nil }
        let pushed = try await f.branch()
        #expect(
            await f.sourceGit(["log", "-1", "--format=%P %s", pushed.hex])
                == "\(f.head.hex) refactor: rename the helper")
        await f.end()
    }

    // The user's own request waits when a CI round gets the session: the round changes nothing,
    // the own request goes first and pushes alone on the head, and then the round starts again
    // and takes the failure.
    @Test func anOwnRequestThatWaitsGoesFirstThenTheRoundStarts() async throws {
        let f = try await CIFixture()
        try await f.placeCopy()
        f.rounds.own.isAtRest(f.pr)
        try f.fix("line eleven renamed")
        try f.writeOwnRequest(head: f.head)
        let round = try f.pollNow()
        await f.sessionWorks()
        let pushed = try await f.branch()
        #expect(
            await f.sourceGit(["log", "-1", "--format=%P %s", pushed.hex])
                == "\(f.head.hex) refactor: rename the helper")
        #expect(!FileManager.default.fileExists(atPath: f.ownFile))
        let key = [try job(101)]
        #expect(f.mark?.handledHead == f.head && f.mark?.handled == key && f.bgRuns.count == 1)
        try await f.endTurn(result: f.result("needs-you"))
        await ended(round)
        #expect(f.mark?.question?.byClaude == true && f.mark?.question?.head == f.head)
        await f.end()
    }

    // The user asks Claude for a change while the round runs, and Claude asks for a re-run: the
    // re-run still goes, the reset before it keeps the change of the user, and the own request
    // then waits for them at the end of the job.
    @Test func anOwnRequestInTheTurnLetsARetryGoAndKeepsItsChange() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix("line eleven renamed")
        try f.writeOwnRequest(head: f.head)
        try await f.endTurn(result: f.result("retry"))
        await ended(round)
        #expect(f.reruns == [try run(9001)] && f.mark?.retries == 1)
        try await f.ownWaits()
        #expect(f.fileA == CIFixture.lines([11: "line eleven renamed"]))
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.ci?.question == nil && state.round == nil && state.lastError == nil)
        await f.end()
    }

    // A person uses the session when an automatic round reaches its turn: the failure is not
    // tried. The round ends with no text and no question, the key goes back, and the next free
    // poll starts the round.
    @Test func aBusySessionLeavesTheFailureUntried() async throws {
        let f = try await CIFixture()
        let first = try f.pollNow()
        await f.sessionWorks()
        try await f.endTurn(result: f.result("needs-you"))
        await ended(first)
        await f.show(.busy)
        let next = try await f.userPush()
        try f.github(head: next)
        let job = QueuedJob(pr: f.pr, kind: .ci, since: Rows.now)
        let run = Task { await f.rounds.runCI(job, saved: nil) }
        await f.busyWaitPasses()
        await ended(run)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.waiting == nil && state.lastError == nil)
        #expect(state.ci?.chain == [next] && state.ci?.question == nil)
        #expect(state.ci?.handledHead == nil && state.ci?.handled == [])
        try await f.personDone()
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()
    }

    // The session touches a protected file all the same, so its row asks a person. The round ends
    // at once with that reason, and nothing is pushed.
    @Test func anApprovalPromptEndsTheRoundWithItsReason() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        #expect(try f.inputFile()["protectedPaths"]?.array?.contains(".npmrc") == true)
        await f.show(.waiting, waitingFor: "permission")
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(round)
        #expect(f.mark?.question?.text == CIStop.session(.blocked).question)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.mark?.fixes == 0)
        #expect(try await f.branch() == f.head)
        await f.end()
    }

    // Stop session in a turn: nothing is pushed, the copy keeps what the turn changed, and the CI
    // question gets the text of the stop. Nothing goes to lastError, and no automatic round
    // starts on the head.
    @Test func stopSessionAsksWithTheStopText() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        let stop = Task { await f.rounds.stopSession(f.pr) }
        await ended(round)
        await f.parkWaitStarted()
        f.deps.clock.advance(by: SessionActions.parkWait)
        await ended(stop)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.ci?.question?.text == CIStop.session(.stopped).question)
        #expect(state.ci?.question?.byClaude == false && state.ci?.question?.head == f.head)
        #expect(state.round == nil && state.lastError == nil)
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == CIFixture.lines([11: "line eleven fixed"]))
        #expect(try await f.branch() == f.head)
        f.rounds.afterPoll(f.poll)
        #expect(f.store.state.queue.isEmpty)
        await f.end()
    }

    // MARK: - The start and the end of the rounds

    // A start of Bifrost takes over the CI rounds of the state: a preparing round goes back to the
    // queue, and the key of its head clears, so the queued round takes the failure again; a running
    // round waits for its session; a posting fix that isn't on the branch waits on a card; a
    // posting re-run sends nothing again and asks; and a stopped round gets the stop question,
    // never lastError.
    @Test func aStartTakesOverTheCIRoundsOfTheState() async throws {
        let f = try await CIFixture()
        let (pr, head) = (f.pr, f.head)
        let key = [try job(101)]
        func round(_ phase: RoundPhase, stopped: Bool = false, at head: CommitID?) -> ActiveRound {
            ActiveRound(
                phase: phase, startedAt: Rows.now, at: Rows.now, headSHA: head,
                stoppedByUser: stopped, kind: .ci)
        }
        // The fresh read shows the checks passed now, so the queued round ends with no text.
        f.github.answers[HeadQueries.name] = .success(
            CIFixture.headRead(head: head, base: f.base, jobs: []))
        await f.store.update { state in
            var prState = PRState()
            prState.round = round(.preparing, at: head)
            prState.ci = CIMark(chain: [head], handledHead: head, handled: key)
            state.prs[pr] = prState
        }
        await f.restart()
        var state = try #require(f.store.state.prs[pr])
        #expect(state.round == nil && f.store.state.queue.map(\.kind) == [.ci])
        #expect(state.ci?.handledHead == nil && state.ci?.handled == [])
        await ended(f.rounds.queue.task(of: pr))
        // A re-run that was posting goes, nothing is sent again, and its head asks.
        await f.store.update { state in
            var prState = PRState()
            prState.round = round(.posting, at: head)
            prState.ci = CIMark(
                chain: [head], retries: 1, handledHead: head, handled: key, retrying: head)
            state.prs[pr] = prState
        }
        await f.restart()
        state = try #require(f.store.state.prs[pr])
        #expect(state.round == nil && f.store.state.queue.isEmpty && f.reruns.isEmpty)
        #expect(state.ci?.retrying == nil)
        #expect(state.ci?.question?.text == CIStop.unknownRerun.question)
        // A stopped round gets the stop question on its head; with no head, no question.
        for phase in [RoundPhase.preparing, .running] {
            await f.store.update { state in
                var prState = PRState()
                prState.round = round(phase, stopped: true, at: head)
                state.prs[pr] = prState
            }
            await f.restart()
            state = try #require(f.store.state.prs[pr])
            #expect(state.round == nil && state.lastError == nil && f.store.state.queue.isEmpty)
            #expect(state.ci?.question?.text == CIStop.session(.stopped).question)
            #expect(state.ci?.question?.head == head)
        }
        await f.store.update { state in
            var prState = PRState()
            prState.round = round(.preparing, stopped: true, at: nil)
            state.prs[pr] = prState
        }
        await f.restart()
        state = try #require(f.store.state.prs[pr])
        #expect(state.round == nil && state.ci == nil && state.lastError == nil)
        await f.end()

        // A running round waits for the end of its session.
        let g = try await CIFixture()
        _ = try g.pollNow()
        await g.sessionWorks()
        await g.restart()
        #expect(g.store.state.prs[g.pr]?.round?.phase == .running)
        let resumed = try #require(g.rounds.queue.task(of: g.pr))
        try await g.endTurn(result: g.result("needs-you", question: "Is the runner down?"))
        await ended(resumed)
        #expect(g.mark?.question?.text == "Is the runner down?" && g.bgRuns.count == 1)
        await g.end()

        // A posting fix that isn't on the branch waits on a card.
        let h = try await CIFixture()
        let fix = try await h.postingFix(pushed: false)
        await h.restart()
        await ended(h.rounds.queue.task(of: h.pr))
        #expect(try await h.branch() == h.head && h.mark?.chain == [h.head, fix])
        #expect(h.heldChange?.commit == fix && h.held?.outOfDate == false)
        await h.end()
    }

    // A record of the PR that did not read in full ("ci": null in the file) spends the CI budget
    // of the head that the first poll lists: the failure gets the limits question, not a round.
    @Test func aRecordInDoubtSpendsTheCIBudgetOfTheHead() async throws {
        let f = try await CIFixture(
            file: "{\"version\": 1, \"prs\": {\"Owner-A/Repo-A#7\": {\"ci\": null}}}")
        #expect(f.store.state.prs[f.pr]?.markInDoubt == true)
        _ = try f.pollNow()
        // The wait ends at the question, so a round that starts a session by mistake fails here
        // and does not wait for the end of its turn. The end of the fixture stops the round.
        await waitUntil { f.mark?.question != nil }
        #expect(f.bgRuns.isEmpty && f.prompts.sends.isEmpty)
        #expect(f.mark?.question?.text == CIStop.limits.question)
        #expect(f.mark?.chain == [f.head])
        #expect(f.mark?.fixes == CIRule.maxFixes && f.mark?.retries == CIRule.maxRetries)
        #expect(f.store.state.prs[f.pr]?.markInDoubt == false)
        await f.end()
    }

    // The poll shows a failed job and the fresh read does not (the checks still run): the round
    // ends with no text. The next polls on the same head and jobs queue nothing until
    // WorkRule.readRetry has passed.
    @Test func aQuietEndWaitsForTheRetryTime() async throws {
        let f = try await CIFixture()
        f.github.answers[HeadQueries.name] = .success(
            CIFixture.headRead(head: f.head, base: f.base, jobs: [CIFixture.test], done: false))
        await ended(try f.pollNow())
        #expect(f.mark == nil && f.store.state.queue.isEmpty && f.bgRuns.isEmpty)
        #expect(f.store.state.prs[f.pr]?.round == nil)
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        try await f.clock.sleep(for: WorkRule.readRetry - .seconds(1))
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        try await f.clock.sleep(for: .seconds(2))
        f.rounds.afterPoll(f.poll)
        let again = try #require(f.rounds.queue.task(of: f.pr))
        await ended(again)
        await f.end()
    }

    // Remove all clones while a CI round runs: the round goes, the key of the failure goes back,
    // nothing is pushed, and the next poll starts the round again. The same holds for a round
    // that goes on after a restart.
    @Test(arguments: [false, true])
    func removeAllClonesLeavesTheFailureUntried(_ afterRestart: Bool) async throws {
        let f = try await CIFixture()
        var round = try f.pollNow()
        await f.sessionWorks()
        #expect(f.mark?.handledHead == f.head)
        if afterRestart {
            await f.restart()
            round = try #require(f.rounds.queue.task(of: f.pr))
            await f.turnWaitSawWork()
        }
        #expect(await f.rounds.removeAll(then: { nil }) == nil)
        await ended(round)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.ci?.question == nil && state.lastError == nil)
        #expect(state.ci?.handledHead == nil && state.ci?.handled == [])
        #expect(f.store.state.queue.isEmpty)
        #expect(try await f.branch() == f.head)
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()
    }
}

extension CIRoundTests.Held {
    // MARK: - Fixes that wait for the user

    // A test fix that would go by itself waits when a line it adds may hold a token.
    @Test func aFixThatMayHoldATokenWaits() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix("ghp_" + String(repeating: "a", count: 36))
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(f.held?.line == "Pending review - may contain a token")
        #expect(f.held?.mayHold == .token && f.held?.checks == .passed)
        #expect(f.heldChange?.paths == [CIFixture.file])
        await f.end()
    }

    // A fix that waits for another reason keeps that reason, and still needs its own Apply when it
    // may hold a token.
    @Test func aHeldFixForAppCodeSaysThatItMayHoldAToken() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix("ghp_" + String(repeating: "a", count: 36))
        try f.changeApp()
        try await f.endTurn(result: f.result(paths: [CIFixture.app, CIFixture.file]))
        await ended(round)
        #expect(f.held?.line == "Pending review - changes src/app.ts and 1 more file")
        #expect(f.held?.mayHold == .token)
        await f.end()
    }

    // A fix that changes app code waits as a held change on the head: nothing reaches the branch,
    // the commit sits under its held ref, the question names the first file that isn't a test,
    // the fix counts in the chain, the row says a proposal waits and the worktree is back at the
    // head. A second failure on the head starts no round while it waits. Apply then pushes the
    // held commit itself, with no review request, and it joins the chain.
    @Test func anAppCodeFixWaitsAndApplyPushesItsPatch() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        try f.changeApp()
        try await f.endTurn(result: f.result(paths: [CIFixture.app, CIFixture.file]))
        await ended(round)
        #expect(try await f.branch() == f.head)
        let question = try #require(f.held)
        let change = try #require(f.heldChange)
        #expect(change.base == f.head && change.owner == CIHold.item)
        #expect(change.paths == [CIFixture.app, CIFixture.file])
        #expect(change.message == "fix: correct line eleven")
        #expect(question.text == "The test expects line eleven." && !question.outOfDate)
        #expect(
            question.line
                == "Pending review - changes src/app.ts and 1 more file")
        #expect(question.place == ProposalTexts.ciPlace(f.head))
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.ci?.fixes == 1 && state.ci?.chain == [f.head] && state.ci?.question == nil)
        #expect(state.round == nil && state.lastError == nil && state.waiting == nil)
        #expect(f.notices.values == [.ciFixHeld(f.pr)])
        #expect(f.claude == .proposals(proposals: 1, questions: 0))
        #expect(await f.worktreeHead() == f.head)
        #expect(f.fileA == CIFixture.lines([11: "line eleven feat"]))
        // Another failure on the same head waits for the user too.
        try f.github(head: f.head, jobs: [CIJob(id: 104, run: 9003, name: "test")])
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.bgRuns.count == 1)
        #expect(f.held?.outOfDate == false)
        // The poll also looked for an own request file of the session: that check ends first.
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        // Apply. Its first click says that the failure isn't the one the fix was made for.
        f.givesFullRead(head: f.head)
        let said = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(said == [CIHold.item: .failed(CIUnclearCase.anotherJob.applyText)])
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(ends == [CIHold.item: .done(pushed: change.commit)])
        let pushed = try await f.branch()
        #expect(pushed == change.commit)
        #expect(try await f.object(pushed).parents == [f.head])
        #expect(f.held == nil && f.mark?.chain == [f.head, pushed] && f.mark?.fixes == 1)
        #expect(!f.github.calls.contains { call in
            if case .write(.requestReviews) = call { true } else { false }
        })
        await f.end()
    }

    // A test-only fix that takes a test line out weakens the tests, so it waits and says where.
    @Test func aFixThatWeakensATestWaits() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        let lines = CIFixture.lines([11: "line eleven feat"]).split(separator: "\n")
        try (lines.filter { $0 != "line 12" }.joined(separator: "\n") + "\n").write(
            toFile: f.worktree + "/" + CIFixture.file, atomically: false, encoding: .utf8)
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(
            f.held?.line == "Pending review - removes or skips tests in tests/a.test.ts")
        #expect(f.mark?.fixes == 1)
        await f.end()
    }

    // The session can make the rule stricter: its flag holds a fix of the test file alone, and a
    // result that leaves the flag out holds it too rather than losing the fix.
    @Test(arguments: [true, nil] as [Bool?])
    func theSessionsFlagHoldsATestOnlyFix(_ flag: Bool?) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        try await f.endTurn(result: f.result(changesBehaviour: flag))
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(
            f.held?.line
                == "Pending review - marked as a behaviour change")
        #expect(f.heldChange?.paths == [CIFixture.file])
        await f.end()
    }

    // A held fix spends one of the chain's two fixes: after one pushed fix, the held one is the
    // last, and once Apply sends it, a failure on it gets a round with only a re-run left.
    @Test func aHeldFixUsesTheChainsBudget() async throws {
        let f = try await CIFixture()
        let first = try await f.fixedRound()
        try await f.followBranch()
        try f.github(head: first, jobs: [CIJob(id: 102, run: 9002, name: "lint")])
        let round = try f.pollNow()
        await f.typedTurnWorks(sends: 1)
        #expect(try f.inputFile()["allowed"] == ["fix", "retry"])
        try f.changeApp()
        try await f.endTurn(result: f.result(paths: [CIFixture.app]))
        await ended(round)
        let change = try #require(f.heldChange)
        #expect(change.base == first && f.mark?.fixes == 2)
        #expect(f.mark?.chain == [f.head, first])
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        f.givesFullRead(head: first)
        #expect(
            await f.rounds.applyProposals(f.pr, items: [CIHold.item])
                == [CIHold.item: .done(pushed: change.commit)])
        #expect(f.mark?.chain == [f.head, first, change.commit])
        try await f.followBranch()
        try f.github(head: change.commit, jobs: [CIJob(id: 103, run: 9003, name: "test")])
        let last = try f.pollNow()
        await f.typedTurnWorks(sends: 2)
        #expect(try f.inputFile()["allowed"] == ["retry"])
        #expect(try f.inputFile()["tried"] == ["fixes": 2, "retries": 0])
        try await f.endTurn(result: f.result("needs-you"))
        await ended(last)
        await f.end()
    }

    // A poll sends a held fix out of date once every check of its head passes. Its card then only
    // offers I'll handle it, and nothing sends it back, since there's nothing left to redo. It
    // no longer blocks its head either, so a new failure there gets a round, and the fix that
    // round holds takes its place, ref and all, in the same chain.
    @Test func aHeldFixGoesOutOfDateWhenCIPasses() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let old = try #require(f.heldChange)
        try f.github(head: f.head, jobs: [])
        f.rounds.afterPoll(f.poll)
        #expect(f.held?.outOfDate == true)
        let card = ProposalCards.card(
            CIHold.item, try #require(f.held), board: .none, lacksWorkflowScope: false)
        #expect(card.phase == .outOfDate(ProposalTexts.ciOutOfDate))
        #expect(card.actions == [.handleMyself])
        #expect(!(await f.rounds.rework(f.pr, item: CIHold.item, notes: "Fix only the test.")))
        #expect(!(await f.rounds.rework(f.pr, item: CIHold.item, notes: nil)))
        #expect(f.held?.outOfDate == true && f.mark?.question == nil)
        // The row doesn't count it any more, and says it's there.
        #expect(f.claude == .waiting)
        #expect(Rows.mine(f.poll, f.store.state, f.config).first?.notes == ["1 unused fix"])
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        try f.github(head: f.head, jobs: [CIJob(id: 104, run: 9003, name: "test")])
        let round = try f.pollNow()
        await f.typedTurnWorks(sends: 1)
        try f.fix("line eleven fixed again")
        try f.changeApp()
        try await f.endTurn(result: f.result(paths: [CIFixture.app, CIFixture.file]))
        await ended(round)
        let change = try #require(f.heldChange)
        #expect(change.commit != old.commit && f.held?.outOfDate == false)
        #expect(
            f.held?.line
                == "Pending review - changes src/app.ts and 1 more file. It replaces an earlier "
                + "fix that wasn't used.")
        #expect(f.mark?.fixes == 2 && f.mark?.chain == [f.head])
        #expect(await HeldChanges(git: f.repos.store.git).find(old.commit, pr: f.pr) == .gone)
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        await f.end()
    }

    // A poll sends a held fix out of date once the head moves, and the new head gets a round of
    // its own, in a fresh chain.
    @Test func aHeldFixGoesOutOfDateWhenTheHeadMoves() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let next = try await f.userPush()
        try f.github(head: next, jobs: [CIJob(id: 105, run: 9005, name: "test")])
        let round = try f.pollNow()
        #expect(f.held?.outOfDate == true)
        await f.typedTurnWorks(sends: 1)
        try await f.endTurn(result: f.result("needs-you"))
        await ended(round)
        #expect(f.mark?.chain == [next] && f.mark?.question?.head == next)
        await f.end()
    }

    // CI passes on somebody's re-run while the session works, with the old failure still listed:
    // the branch stays as it is, and the fix is kept as out of date, whether it's a test's or the
    // app's. It counts once, and there's one line in the Event log and no notification.
    @Test(arguments: [false, true])
    func aPassWhileTheAgentWorksPushesNothing(_ app: Bool) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.passes()
        try f.fix()
        if app { try f.changeApp() }
        let paths = app ? [CIFixture.app, CIFixture.file] : [CIFixture.file]
        try await f.endTurn(result: f.result(paths: paths))
        await ended(round)
        #expect(try await f.branch() == f.head)
        let change = try #require(f.heldChange)
        #expect(change.base == f.head && change.paths == paths && f.held?.outOfDate == true)
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        #expect(f.mark?.fixes == 1 && f.mark?.chain == [f.head] && f.mark?.question == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values.isEmpty)
        #expect(f.events.values == [CIUnused.passed.eventLine(for: f.pr)])
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // Whatever else GitHub says about the head, the fix waits on a current card that says why, and
    // nothing is pushed or asked. A read that fails is one of them, and it never loses the fix.
    @Test(arguments: CIUnclearCase.allCases)
    func aFixWaitsWhenItCantTell(_ unclear: CIUnclearCase) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        f.github.answers[HeadQueries.name] = unclear.answer(head: f.head, base: f.base)
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == f.head)
        let question = try #require(f.held)
        #expect(!question.outOfDate && question.line == "Pending review - " + unclear.why)
        #expect(f.mark?.fixes == 1 && f.mark?.question == nil)
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values == [.ciFixHeld(f.pr)])
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // The job the round took still fails, by itself, with another one or while another one runs:
    // the fix goes, once.
    @Test(arguments: ["", "FAILURE", "RUNNING"])
    func theSameFailureStillGetsItsFix(_ other: String) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        if !other.isEmpty {
            let job = CIJob(id: 103, run: 9003, name: "e2e")
            f.github.answers[HeadQueries.name] = .success(
                CIFixture.headRead(
                    head: f.head, base: f.base, jobs: [CIFixture.test],
                    others: [CIFixture.node(job, conclusion: other == "RUNNING" ? nil : other)]))
        }
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        let pushed = try await f.branch()
        #expect(try await f.object(pushed).parents == [f.head])
        #expect(f.mark?.chain == [f.head, pushed] && f.mark?.fixes == 1 && f.held == nil)
        await f.end()
    }

    // The head moved while the session worked, whether the fresh read shows it or only the push
    // finds it: the fix is kept as out of date and counted once, and the new commit stays the
    // newest on the branch.
    @Test(arguments: [false, true])
    func aFixForAnOldHeadIsKept(_ readShowsIt: Bool) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        let moved = try await f.userPush()
        if readShowsIt { try f.github(head: moved) }
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == moved)
        let change = try #require(f.heldChange)
        #expect(change.base == f.head && f.held?.outOfDate == true)
        #expect(change.message == "fix: correct line eleven")
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        #expect(f.mark?.fixes == 1 && f.mark?.question == nil && f.notices.values.isEmpty)
        #expect(f.events.values == [CIUnused.moved.eventLine(for: f.pr)])
        #expect(f.store.state.prs[f.pr]?.round == nil)
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // GitHub shows the PR merged or closed while Bifrost reads it for the finished fix, and a poll
    // that no longer lists it comes in the same moment. The round isn't cut off, so its commit
    // never stays in the copy as if a person had made it. A merge takes the copy at the next poll,
    // and a closed PR keeps the fix as out of date. When it opens again with that failure, it gets
    // a round.
    @Test(arguments: ["MERGED", "CLOSED"])
    func aPollInTheLastReadDoesntCutTheRoundOff(_ now: String) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        f.github.answers[HeadQueries.name] = .success(
            CIFixture.headRead(
                head: f.head, base: f.base, jobs: [CIFixture.test], state: now))
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(now))
        var polled = false
        f.github.onRead = { name in
            guard name == HeadQueries.name, !polled else { return }
            polled = true
            f.rounds.afterPoll(Rows.answer(mine: []))
            await f.rounds.drops[f.pr]?.value
        }
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        f.github.onRead = nil
        try #require(polled)
        #expect(try await f.branch() == f.head && f.store.state.prs[f.pr]?.round == nil)
        #expect(await f.worktreeHead() == f.head)
        f.rounds.afterPoll(Rows.answer(mine: []))
        await f.rounds.drops[f.pr]?.value
        if now == "MERGED" {
            #expect(!FileManager.default.fileExists(atPath: f.worktree))
            #expect(f.held == nil && f.mark == nil)
        } else {
            #expect(f.held?.outOfDate == true && f.mark?.fixes == 1)
            #expect(FileManager.default.fileExists(atPath: f.worktree))
            try f.github(head: f.head)
            _ = try f.pollNow()
        }
        #expect(!f.events.values.contains { $0.contains("aren't on GitHub") })
        await f.end()
    }

    // A PR that merged, or a setting you turned off, drops the fix as it always has, and a line in
    // the Event log says so. Its commit is saved.
    @Test(arguments: [CIDropped.merged, .turnedOff])
    func aDroppedFixLeavesALine(_ why: CIDropped) async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        if why == .merged {
            f.github.answers[HeadQueries.name] = .success(
                CIFixture.headRead(
                    head: f.head, base: f.base, jobs: [CIFixture.test], state: "MERGED"))
        } else {
            f.rounds.apply(ReviewsConfig(fixCI: false))
        }
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(f.held == nil && f.mark?.fixes == 0 && f.mark?.question == nil)
        // The fix is off GitHub for good, so it's among the saved commits.
        #expect(f.events.values.first == why.eventLine(for: f.pr) && f.events.values.count == 2)
        let kept = await f.repos.store.saved.list()
        #expect(kept.map { $0.reasons.map(\.kind) } == [[.earlierCommits]])
        #expect(f.store.state.prs[f.pr]?.round == nil && f.notices.values.isEmpty)
        await f.end()
    }

    // A fix that moves a test file out of its runner's pattern waits, even with no line changed:
    // git shows the rename, and the card names the new path.
    @Test func aRenamedTestWaits() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        let moved = CIFixture.file + ".skip"
        try FileManager.default.moveItem(
            atPath: f.worktree + "/" + CIFixture.file, toPath: f.worktree + "/" + moved)
        try await f.endTurn(result: f.result(paths: [CIFixture.file, moved]))
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(
            f.held?.line == "Pending review - removes or skips tests in tests/a.test.ts.skip")
        #expect(f.heldChange?.paths == [CIFixture.file, moved] && f.mark?.fixes == 1)
        await f.end()
    }

    // A fix that adds a file git calls binary waits, even in a test folder, since no line check
    // can see what it changes.
    @Test func aBinaryTestFileWaits() async throws {
        let f = try await CIFixture()
        let round = try f.pollNow()
        await f.sessionWorks()
        try f.fix()
        let data = "tests/fixtures/data.bin"
        try FileManager.default.createDirectory(
            atPath: f.worktree + "/tests/fixtures", withIntermediateDirectories: true)
        try Data([0x00, 0x01, 0x02, 0xFF]).write(to: URL(filePath: f.worktree + "/" + data))
        try await f.endTurn(result: f.result(paths: [CIFixture.file, data]))
        await ended(round)
        #expect(try await f.branch() == f.head)
        #expect(
            f.held?.line == "Pending review - changes tests/fixtures/data.bin and 1 more file")
        await f.end()
    }

    // A quit between the held ref and the save that adds its question leaves the round running,
    // with the fix commit in the worktree and under its ref. After the restart the round finds
    // that commit again and holds it once: one question, one fix in the chain and one ref.
    @Test func aFixHeldJustBeforeAQuitIsHeldOnceAfterTheRestart() async throws {
        let f = try await CIFixture()
        _ = try f.pollNow()
        await f.sessionWorks()
        await f.restart()
        #expect(f.store.state.prs[f.pr]?.round?.phase == .running)
        let resumed = try #require(f.rounds.queue.task(of: f.pr))
        // What the round did before the quit: the fix commit on the head, and its held ref.
        try f.fix()
        try f.changeApp()
        let paths = [CIFixture.app, CIFixture.file]
        let git = f.repos.store.git
        let fix = try await FixCommit.make(
            paths: paths, message: "fix: correct line eleven", head: f.head, pr: f.pr, git: git)
        let plan = HeldPlan(owner: CIHold.item, message: "fix: correct line eleven", paths: paths)
        _ = try await HeldChanges(git: git).hold(fix, plan, head: f.head, pr: f.pr)
        try await f.endTurn(result: f.result(paths: paths))
        await ended(resumed)
        let change = try #require(f.heldChange)
        #expect(change.commit == fix && change.base == f.head)
        let state = try #require(f.store.state.prs[f.pr])
        #expect(state.round == nil && state.ci?.fixes == 1 && state.heldCommits == [fix])
        #expect(await HeldChanges(git: git).find(change.commit, pr: f.pr) == .here)
        #expect(try await f.branch() == f.head && f.notices.values == [.ciFixHeld(f.pr)])
        #expect(await f.worktreeHead() == f.head)
        await f.end()
    }

    // Ask for changes sends the held fix back as the answer to a CI question about its head: the
    // fix and its ref go, one round reads the notes with one more fix allowed, and its new fix
    // goes through the rule again, here a test-only fix that's pushed.
    @Test func askForChangesSendsTheFixBackToACIRound() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        #expect(await f.rounds.rework(f.pr, item: CIHold.item, notes: "Fix only the test."))
        #expect(f.held == nil && f.mark?.question?.answer == "Fix only the test.")
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .gone)
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        let answer = try #require(f.inputFile()["answer"]?.object)
        #expect(answer["answer"] == "Fix only the test.")
        #expect(answer["question"]?.string?.hasSuffix("The test expects line eleven.") == true)
        #expect(try f.inputFile()["allowed"] == ["fix", "retry"])
        try f.fix()
        try await f.endTurn(result: f.result())
        await ended(round)
        let pushed = try await f.branch()
        #expect(pushed != f.head && f.held == nil)
        #expect(f.mark?.chain == [f.head, pushed] && f.mark?.fixes == 2)
        #expect(f.mark?.question == nil)
        await f.end()
    }

    // The poll still shows the failure, and the fresh read shows the head passed: Apply sends
    // nothing, and the fix is kept as out of date with no outbox left.
    @Test func applyOnAPassedHeadSendsNothing() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try f.passes()
        f.givesFullRead(head: f.head)
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(ends == [CIHold.item: .outOfDate])
        #expect(try await f.branch() == f.head)
        #expect(f.held?.outOfDate == true && f.store.state.prs[f.pr]?.outbox == nil)
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        #expect(f.mark?.chain == [f.head] && f.mark?.fixes == 1)
        await f.end()
    }

    // CI runs again, fails some other way or can't be read, and the card doesn't say so yet. The
    // first click says it on the card and sends nothing, and the next one goes.
    @Test(arguments: [CIUnclearCase.running, .noChecks, .anotherJob, .timedOut])
    func anUnclearApplySaysSoBeforeItGoes(_ unclear: CIUnclearCase) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        f.github.answers[HeadQueries.name] = unclear.answer(head: f.head, base: f.base)
        f.givesFullRead(head: f.head)
        let first = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(first == [CIHold.item: .failed(unclear.applyText)])
        #expect(try await f.branch() == f.head)
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.held?.outOfDate == false)
        #expect(f.held?.line == CIFixture.heldLine + ", and " + unclear.whyAtApply)
        let second = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(second == [CIHold.item: .done(pushed: change.commit)])
        #expect(try await f.branch() == change.commit && f.held == nil)
        await f.end()
    }

    // MARK: - An Apply that goes on by itself

    // You clicked Apply, Bifrost quit before the push, and CI has moved on since. After the start
    // the CI read says nothing clear while every other read works: the old click doesn't cover
    // that, so nothing is pushed. The fix goes back to its card with the reason, or waits for the
    // next poll when nothing could be read.
    @Test(arguments: CIUnclearCase.allCases)
    func aResumedApplyNeverGoesOnUnclearCI(_ unclear: CIUnclearCase) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: false, pushing: false)
        f.github.answers[HeadQueries.name] = unclear.answer(head: f.head, base: f.base)
        f.givesFullRead(head: f.head)
        await f.restart()
        await f.pollEnds()
        #expect(try await f.branch() == f.head)
        #expect(f.heldChange == change && f.held?.outOfDate == false)
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        #expect(f.mark?.chain == [f.head] && f.mark?.fixes == 1)
        if unclear == .timedOut {
            #expect(f.store.state.prs[f.pr]?.outbox?.stopped == false)
            #expect(f.held?.line == CIFixture.heldLine && f.events.values.isEmpty)
        } else {
            #expect(f.store.state.prs[f.pr]?.outbox == nil && f.events.values.count == 1)
            #expect(f.held?.line == CIFixture.heldLine + ", and " + unclear.whyAtApply)
        }
        await f.end()
    }

    // The same failure still stands after the start, so the Apply goes on by itself. The read of
    // the head that says so is the last one before the push, and nothing reads the PR again.
    @Test func aResumedApplyGoesOnForTheSameFailure() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: false, pushing: false)
        f.givesFullRead(head: f.head)
        await f.restart()
        let before = f.github.calls.count
        await f.pollEnds()
        #expect(try await f.branch() == change.commit && f.held == nil)
        #expect(f.mark?.chain == [f.head, change.commit] && f.mark?.fixes == 1)
        let reads = f.github.calls.dropFirst(before)
        #expect(reads.count { $0 == .read(HeadQueries.name) } == 1)
        #expect(!reads.contains(.read(RequestQueries.contextName)))
        await f.end()
    }

    // Nothing could be read at the start. The next poll looks again: a pass retires the fix, the
    // same failure sends it, and one that had reached GitHub is recorded with no second push.
    @Test(arguments: ["passed", "failing", "landed"])
    func anUnreadableApplyIsLookedAtAgain(_ next: String) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: next == "landed", pushing: next == "landed")
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        f.givesFullRead(head: f.head)
        await f.restart()
        await f.pollEnds()
        #expect(try await f.branch() == (next == "landed" ? change.commit : f.head))
        #expect(f.store.state.prs[f.pr]?.outbox != nil && f.held?.outOfDate == false)
        switch next {
        case "passed": try f.passes()
        case "failing": try f.github(head: f.head)
        default:
            f.github.answers[HeadQueries.name] = .success(
                CIFixture.headRead(
                    head: change.commit, base: f.base, jobs: [CIFixture.test], done: false))
        }
        await f.pollEnds()
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.mark?.fixes == 1)
        #expect(try await f.branch() == (next == "passed" ? f.head : change.commit))
        #expect(f.held?.outOfDate == (next == "passed" ? true : nil))
        #expect(
            f.mark?.chain == (next == "passed" ? [f.head] : [f.head, change.commit]))
        await f.end()
    }

    // An Apply that can't be checked doesn't hold up the PR for ever or log at each poll: after a
    // few polls it goes back to its card, with one line. When its push had begun it may be on
    // GitHub, so the card says that and it joins the chain.
    @Test(arguments: [false, true])
    func anApplyThatStaysUnreadableGoesBackToItsCard(_ pushing: Bool) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: false, pushing: pushing)
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        f.givesFullRead(head: f.head)
        await f.restart()
        for _ in 1..<5 { await f.pollEnds() }
        #expect(f.store.state.prs[f.pr]?.outbox != nil && f.events.values.isEmpty)
        for _ in 0..<2 { await f.pollEnds() }
        #expect(try await f.branch() == f.head)
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.events.values.count == 1)
        let why = pushing ? "reached GitHub" : "is still needed"
        #expect(
            f.held?.line == CIFixture.heldLine + ", and Bifrost couldn't tell whether this " + why)
        #expect(f.held?.outOfDate == false)
        #expect(f.mark?.chain == (pushing ? [f.head, change.commit] : [f.head]))
        await f.end()
    }

    // Try again is a click too: it says what CI does on the row first, and the next one goes.
    @Test func tryAgainOnUnclearCISaysSoFirst() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: false, stopped: true)
        f.github.answers[HeadQueries.name] = CIUnclearCase.running.answer(
            head: f.head, base: f.base)
        f.givesFullRead(head: f.head)
        await f.rounds.tryAgain(f.pr)
        _ = await f.rounds.applies[f.pr]?.value
        #expect(try await f.branch() == f.head)
        #expect(f.store.state.prs[f.pr]?.lastError == CIUnclearCase.running.applyText)
        #expect(f.held?.line == CIFixture.heldLine + ", and CI is running again")
        await f.rounds.tryAgain(f.pr)
        _ = await f.rounds.applies[f.pr]?.value
        #expect(try await f.branch() == change.commit && f.held == nil)
        #expect(f.store.state.prs[f.pr]?.lastError == nil)
        await f.end()
    }

    // A round for the PR's comments sends the writes of an earlier one first, but never a kept
    // Apply of the CI fix: nobody clicked for that now, so the fix goes back to its card.
    @Test func aRequestRoundNeverSendsAKeptCIFix() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        try await f.keepApply(change, landed: false, pushing: false, stopped: true)
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        f.givesFullRead(head: f.head)
        await f.rounds.handle(f.pr, copilot: false)
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(try await f.branch() == f.head)
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.heldChange == change)
        #expect(
            f.held?.line
                == CIFixture.heldLine + ", and Bifrost couldn't tell whether this is still needed")
        #expect(
            f.events.values.contains(
                "Reviews: Bifrost didn't go on with the CI fix you applied on Owner-A/Repo-A#7 "
                    + "because Bifrost couldn't tell whether this is still needed. The fix is "
                    + "pending your review."))
        await f.end()
    }

    // A commit lands before the poll shows it. The fix was made for the old one, so Apply never
    // makes it again on the new one, whether the fresh read shows the move or only the branch does.
    @Test(arguments: [false, true])
    func applyOfACIFixNeverMovesToANewHead(_ readShowsIt: Bool) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        let next = try await f.userPush()
        if readShowsIt {
            f.github.answers[HeadQueries.name] = .success(
                CIFixture.headRead(head: next, base: f.base, jobs: [CIFixture.test]))
        }
        f.givesFullRead(head: readShowsIt ? next : f.head)
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(ends == [CIHold.item: .outOfDate])
        #expect(try await f.branch() == next)
        #expect(f.heldChange == change && f.held?.outOfDate == true)
        #expect(f.store.state.prs[f.pr]?.outbox == nil)
        await f.end()
    }

    // Bifrost quit during an Apply of the fix, before its push or after it, and CI passed since.
    // The branch comes first: a fix that's there is finished with no second push, and one that
    // isn't goes no further, and its card goes out of date.
    @Test(arguments: [false, true])
    func aKeptApplyChecksTheBranchBeforeCI(_ landed: Bool) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: landed)
        try f.passes(polled: true)
        f.givesFullRead(head: f.head)
        await f.restart()
        f.rounds.afterPoll(f.poll)
        _ = await f.rounds.applies[f.pr]?.value
        #expect(try await f.branch() == (landed ? change.commit : f.head))
        #expect(f.store.state.prs[f.pr]?.outbox == nil)
        #expect(f.held?.outOfDate == (landed ? nil : true))
        #expect(f.mark?.chain == (landed ? [f.head, change.commit] : [f.head]))
        #expect(f.mark?.fixes == 1)
        await f.end()
    }

    // GitHub's signed commit of the fix is on the branch, and "Sign commits through GitHub" is off
    // by the time you click Apply: the commit is found, nothing goes and it joins the chain.
    @Test func applyFindsASignedCopyWithSigningOff() async throws {
        let f = try await CIFixture()
        _ = try await f.postingFix(pushed: false)
        let made = try await f.landSigned()
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        try #require(f.held?.outOfDate == false)
        f.github.answers[HeadQueries.name] = .success(
            CIFixture.headRead(head: made, base: f.base, jobs: [CIFixture.test], done: false))
        f.givesFullRead(head: made)
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(ends == [CIHold.item: .done(pushed: made)])
        #expect(try await f.branch() == made && f.signedWrites == 0 && f.held == nil)
        #expect(f.mark?.chain.contains(made) == true && f.mark?.fixes == 1)
        await f.end()
    }

    // Ask for changes reads CI and the head first: after a pass or a push there's nothing left to
    // redo, so the fix stays, out of date, and no round starts.
    @Test(arguments: [false, true])
    func askingForChangesAfterAPassKeepsTheFix(_ moved: Bool) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        if moved {
            let next = try await f.userPush()
            f.github.answers[HeadQueries.name] = .success(
                CIFixture.headRead(head: next, base: f.base, jobs: [CIFixture.test]))
        } else {
            try f.passes()
        }
        #expect(!(await f.rounds.rework(f.pr, item: CIHold.item, notes: "Fix only the test.")))
        #expect(f.heldChange == change && f.held?.outOfDate == true && f.held?.answer == nil)
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        #expect(f.mark?.question == nil && f.store.state.queue.isEmpty)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        await f.end()
    }

    // git can't list the held refs, or can't look at the branch, for a moment. Nobody knows that
    // the fix is gone or unused, so the click says so, sends nothing and leaves the card as it was,
    // and it works once git does.
    @Test(arguments: [false, true])
    func aBadMomentOfGitLeavesTheFixAlone(_ moved: Bool) async throws {
        let git = CIBrokenGit()
        let f = try await CIFixture(runner: git)
        try await f.heldRound()
        let change = try #require(f.heldChange)
        if moved { _ = try await f.userPush() }
        f.givesFullRead(head: f.head)
        let (card, before) = (f.held, try await f.branch())
        git.fail(moved ? "merge-base" : "for-each-ref")
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(
            ends == [
                CIHold.item: .failed(
                    "Bifrost couldn't read this change from its copy of the repository just now, "
                        + "so nothing was pushed. Try again in a moment.")
            ])
        #expect(f.held == card && f.store.state.prs[f.pr]?.outbox == nil)
        #expect(try await f.branch() == before)
        git.fail(nil)
        let again = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(again == [CIHold.item: moved ? .outOfDate : .done(pushed: change.commit)])
        await f.end()
    }

    // The held commit is gone from the clone, or the whole clone is (Remove all clones), while CI
    // still fails: the card goes, saying so, and the failure is free again, so the next poll
    // starts a round for it. It's the same for an Apply that goes on by itself.
    @Test(arguments: [false, true], [false, true])
    func aFixThatsGoneFromTheCloneGetsAnotherRound(_ clone: Bool, _ kept: Bool) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        if kept { try await f.keepApply(change, landed: false, pushing: false) }
        let folder = f.repos.clone(f.pr.repo)
        if clone {
            try FileManager.default.removeItem(atPath: folder)
        } else {
            let ref = HeldRef(number: 7, commit: change.commit).name
            try await f.repos.setup(["update-ref", "-d", ref], in: folder)
        }
        f.givesFullRead(head: f.head)
        if kept {
            await f.restart()
            await f.pollEnds()
        } else {
            let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
            #expect(ends == [CIHold.item: .lost(.madeAgain)])
        }
        #expect(f.held == nil && f.store.state.prs[f.pr]?.outbox == nil)
        #expect(f.mark?.handledHead == nil && f.mark?.fixes == 1)
        #expect(
            f.events.values == [
                "Reviews: the CI fix for Owner-A/Repo-A#7 isn't in Bifrost's copy of the "
                    + "repository any more, so it'll make another one if the checks still fail."
            ])
        _ = try f.pollNow()
        await f.end()
    }

    // A fix that may have been on the branch and taken off again isn't made a second time when its
    // commit goes from the clone, not even once somebody has run the failed job again. The failure
    // is the user's from then on, and the Event log says so.
    @Test(arguments: [false, true])
    func aLostFixThatMayHaveBeenTakenOffIsLeftToTheUser(_ kept: Bool) async throws {
        let f = try await CIFixture()
        if kept {
            try await f.heldRound()
            try await f.keepApply(try #require(f.heldChange), landed: false)
        } else {
            _ = try await f.postingFix(pushed: false)
            await f.restart()
            await ended(f.rounds.queue.task(of: f.pr))
            try #require(f.held?.outOfDate == false)
        }
        try FileManager.default.removeItem(atPath: f.repos.clone(f.pr.repo))
        f.givesFullRead(head: f.head)
        if kept {
            await f.restart()
            await f.pollEnds()
        } else {
            let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
            #expect(ends == [CIHold.item: .lost(.leftToUser)])
        }
        #expect(f.held == nil && f.store.state.prs[f.pr]?.outbox == nil)
        #expect(f.mark?.handledHead == f.head && f.mark?.userHandles == f.head)
        #expect(
            f.events.values.last
                == "Reviews: the CI fix for Owner-A/Repo-A#7 isn't in Bifrost's copy of the "
                + "repository any more. It may have been taken off the branch on purpose, so "
                + "Bifrost won't make another one by itself.")
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil)
        try f.github(head: f.head, jobs: [CIJob(id: 202, run: 9001, name: "test")])
        f.rounds.afterPoll(f.poll)
        // The poll also looked for an own request file of the session, and a round waits for that.
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.store.state.queue.isEmpty)
        #expect(try await f.branch() == f.head)
        let row = Rows.mine(f.poll, f.store.state, f.config).first
        #expect(row?.questions == 1)
        #expect(
            f.rounds.ciQuestion(of: f.pr)?.question.text
                == "Bifrost made a fix for this, but it isn't in its copy of the repository any "
                + "more. It may have been taken off the branch on purpose, so Bifrost won't make "
                + "another one by itself. Say what to try next to start one, or fix it yourself.")
        #expect(await f.rounds.answerCI(f.pr, .text("Try it again.")))
        #expect(f.mark?.userHandles == nil && f.mark?.question?.answer == "Try it again.")
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()
    }

    // Bifrost pushed a fix, and somebody put the branch back to the commit before it. A failure
    // there, even of a new run, starts nothing by itself: the PR gets a question, once, and only an
    // answer starts a round.
    @Test func aFixTakenOffTheBranchIsntMadeAgain() async throws {
        let f = try await CIFixture()
        let fix = try await f.fixedRound()
        try #require(fix != f.head && f.mark?.chain == [f.head, fix])
        try await f.repos.setup(["update-ref", "refs/heads/feat", f.head.hex], in: f.bare)
        try f.github(head: f.head, jobs: [CIJob(id: 202, run: 9001, name: "test")])
        await ended(try f.pollNow())
        #expect(try await f.branch() == f.head)
        #expect(f.bgRuns.count == 1 && f.prompts.sends.isEmpty)
        #expect(f.mark?.question?.text == Self.takenOff && f.mark?.question?.head == f.head)
        #expect(f.mark?.fixes == 1 && f.store.state.prs[f.pr]?.round == nil)
        #expect(f.notices.values == [.needsYou(f.pr, questions: 1)])
        f.rounds.afterPoll(f.poll)
        // The poll also looked for an own request file of the session, and a round waits for that.
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.store.state.queue.isEmpty)
        #expect(await f.rounds.answerCI(f.pr, .text("Try it again.")))
        let round = try #require(f.rounds.queue.task(of: f.pr))
        await f.typedTurnWorks(sends: 1)
        try f.fix("line eleven fixed again")
        try await f.endTurn(result: f.result())
        await ended(round)
        let again = try await f.branch()
        #expect(again != f.head && f.mark?.chain == [f.head, fix, again])
        #expect(f.mark?.question == nil)
        await f.end()
    }

    // The same for a fix that may have been pushed when Bifrost quit. Its head passed, so its card
    // went out of date and holds nothing up any more, and then the head fails again.
    @Test func aFixThatMayHaveGoneIsntMadeAgainAfterAPass() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        try #require(f.mark?.chain == [f.head, fix] && f.held?.outOfDate == false)
        try f.passes(polled: true)
        f.rounds.afterPoll(f.poll)
        try #require(f.held?.outOfDate == true)
        try f.github(head: f.head, jobs: [CIJob(id: 202, run: 9001, name: "test")])
        await ended(try f.pollNow())
        #expect(try await f.branch() == f.head && f.bgRuns.isEmpty)
        #expect(f.mark?.question?.text == Self.takenOff && f.heldChange?.commit == fix)
        await f.end()
    }

    // The same when the start already finds that the head passed or the PR closed, so the fix goes
    // straight to an unused card. The head fails again later, or the PR opens again and fails.
    @Test(arguments: ["passed", "closed"])
    func anUnusedFixThatMayHaveGoneIsntMadeAgain(_ now: String) async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        if now == "passed" {
            try f.passes()
        } else {
            f.github.answers[HeadQueries.name] = .success(
                CIFixture.headRead(
                    head: f.head, base: f.base, jobs: [CIFixture.test], state: "CLOSED"))
        }
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        try #require(f.heldChange?.commit == fix && f.held?.outOfDate == true)
        try f.github(head: f.head, jobs: [CIJob(id: 202, run: 9001, name: "test")])
        await ended(try f.pollNow())
        #expect(try await f.branch() == f.head && f.bgRuns.isEmpty && f.prompts.sends.isEmpty)
        #expect(f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        #expect(f.mark?.question?.text == Self.takenOff && f.heldChange?.commit == fix)
        await f.end()
    }

    static let takenOff =
        "Bifrost already made a commit to go on top of this one, but it isn't on the branch now. "
        + "It may have been taken off on purpose, so Bifrost won't make another one by itself. Say "
        + "what to try next to start one, or fix it yourself."

    // GitHub couldn't be read at the start, so Bifrost held the fix and asked about its head. Once
    // the fix is on the branch, that question goes with the card, whether a poll finds it there or
    // Apply sends it. Ask for changes on the next held fix would do nothing while it stayed.
    @Test(arguments: [false, true])
    func aFixThatLandsTakesTheQuestionAboutItsHead(_ applied: Bool) async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: !applied)
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        let held = try #require(f.heldChange)
        try #require(f.mark?.question?.head == f.head && f.mark?.question?.answer == nil)
        if applied {
            try f.github(head: f.head)
            f.givesFullRead(head: f.head)
            let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
            #expect(ends == [CIHold.item: .done(pushed: fix)])
        }
        try f.github(head: fix, jobs: [])
        await f.pollEnds()
        #expect(f.held == nil && f.mark?.question == nil)
        #expect(f.mark?.chain == [f.head, fix])
        try f.github(head: fix, jobs: [CIJob(id: 202, run: 9002, name: "test")])
        let next = HeldChange(
            owner: CIHold.item, commit: try #require(CommitID(String(repeating: "e", count: 40))),
            base: fix, message: held.message, paths: held.paths, stat: held.stat)
        let pr = f.pr
        await f.store.update {
            $0.prs[pr]?.questions[CIHold.item] = CIHold.question(
                next, why: .changesBehaviour, summary: "The limit is 20.", at: Rows.now)
        }
        #expect(await f.rounds.rework(f.pr, item: CIHold.item, notes: "Fix only the test."))
        #expect(f.mark?.question?.answer == "Fix only the test.")
        await f.end()
    }

    // A kept Apply whose card is missing from the state can't go once its commit is gone, and
    // nothing else would end it, so it ends there and the PR's other work goes on.
    @Test(arguments: [false, true])
    func aKeptApplyWithNoCardAndNoCommitEnds(_ pushing: Bool) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: false, pushing: pushing)
        let pr = f.pr
        await f.store.update { $0.prs[pr]?.questions[CIHold.item] = nil }
        let ref = HeldRef(number: 7, commit: change.commit).name
        try await f.repos.setup(["update-ref", "-d", ref], in: f.repos.clone(f.pr.repo))
        await f.restart()
        await f.pollEnds()
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.events.values.count == 1)
        #expect(f.mark?.userHandles == (pushing ? f.head : nil))
        f.rounds.afterPoll(f.poll)
        #expect((f.rounds.queue.task(of: f.pr) == nil) == pushing)
        #expect(try await f.branch() == f.head)
        await f.end()
    }

    // "Bifrost couldn't tell whether this reached GitHub" is about the push and says nothing of
    // CI. When CI fails some other way by the time you click, the first click says so.
    @Test func aCardAboutThePushStillHasToSayWhatCIDoes() async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: false)
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        try #require(f.held?.outOfDate == false)
        let unclear = CIUnclearCase.anotherJob
        f.github.answers[HeadQueries.name] = unclear.answer(head: f.head, base: f.base)
        f.givesFullRead(head: f.head)
        let first = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(first == [CIHold.item: .failed(unclear.applyText)])
        #expect(try await f.branch() == f.head)
        #expect(
            f.held?.line
                == "Pending review - Bifrost couldn't tell whether this reached GitHub, and "
                + unclear.whyAtApply)
        let second = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(second == [CIHold.item: .done(pushed: fix)])
        await f.end()
    }

    // Ask for changes needs a failure to work on. While CI runs again, or can't be read, the fix
    // and its card stay and the line says why, and the notes go once CI has failed.
    @Test(arguments: [CIUnclearCase.running, .noChecks, .timedOut])
    func askingForChangesWaitsForCI(_ unclear: CIUnclearCase) async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        f.github.answers[HeadQueries.name] = unclear.answer(head: f.head, base: f.base)
        #expect(!(await f.rounds.rework(f.pr, item: CIHold.item, notes: "Fix only the test.")))
        #expect(f.heldChange == change && f.held?.outOfDate == false)
        #expect(f.held?.line == CIFixture.heldLine + ", and " + unclear.whyAtApply)
        #expect(
            await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .here)
        #expect(f.mark?.question == nil && f.store.state.queue.isEmpty)
        try f.github(head: f.head, jobs: [CIJob(id: 202, run: 9001, name: "test")])
        #expect(await f.rounds.rework(f.pr, item: CIHold.item, notes: "Fix only the test."))
        #expect(f.held == nil && f.mark?.question?.answer == "Fix only the test.")
        await f.end()
    }

    // The round of an answer found CI running again, so the answer waits for the next failure. A
    // pass means there won't be one, so it goes, and no card says it's working on it for ever.
    @Test func aPassEndsAnAnswerThatNoRoundWaitsFor() async throws {
        let f = try await CIFixture()
        try await f.askedRound()
        f.github.answers[HeadQueries.name] = CIUnclearCase.running.answer(
            head: f.head, base: f.base)
        #expect(await f.rounds.answerCI(f.pr, .text("Fix the test.")))
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.mark?.question?.answer == "Fix the test.")
        try f.passes(polled: true)
        f.rounds.afterPoll(f.poll)
        #expect(f.mark?.question == nil && f.mark?.chain == [f.head])
        await f.end()
    }

    // MARK: - A fix that reached GitHub after all

    // The push landed, and Bifrost couldn't look: GitHub or the branch couldn't be read at the
    // start, or a request round took the Apply back first. The next poll shows the fix as the
    // head, so it's recorded, and never called unused.
    @Test(arguments: ["read", "fetch", "takenBack"])
    func aPollThatShowsTheFixRecordsIt(_ how: String) async throws {
        let f = try await CIFixture()
        let fix: CommitID
        if how == "takenBack" {
            try await f.heldRound()
            let change = try #require(f.heldChange)
            fix = change.commit
            await waitUntil { f.rounds.ownRuns[f.pr] == nil }
            try await f.keepApply(change, landed: true)
            f.givesFullRead(head: fix)
            await f.rounds.handle(f.pr, copilot: false)
        } else {
            fix = try await f.postingFix(pushed: true)
            let away = f.bare + ".away"
            if how == "fetch" {
                try FileManager.default.moveItem(atPath: f.bare, toPath: away)
            } else {
                f.github.answers[HeadQueries.name] = .failure(.timedOut)
            }
            await f.restart()
            await ended(f.rounds.queue.task(of: f.pr))
            if how == "fetch" { try FileManager.default.moveItem(atPath: away, toPath: f.bare) }
        }
        await ended(f.rounds.queue.task(of: f.pr))
        try #require(f.held?.outOfDate == false)
        try f.github(head: fix, jobs: [])
        await f.pollEnds()
        #expect(f.held == nil && f.mark?.chain == [f.head, fix] && f.mark?.fixes == 1)
        #expect(try await f.branch() == fix)
        await f.end()
    }

    // The head moved, but not to the fix itself: GitHub signed it, somebody pushed on top of it,
    // or it isn't there at all. The card's commit is in the chain, as nobody could say whether it
    // went, so the branch is looked at before the card goes. While it can't be, the card stays.
    @Test(arguments: ["signed", "onTop", "never"])
    func aFixThatMayHaveLandedIsLookedForBeforeItsUnused(_ how: String) async throws {
        let f = try await CIFixture()
        let fix = try await f.postingFix(pushed: how == "onTop")
        let now =
            switch how {
            case "signed": try await f.landSigned()
            case "onTop": try await f.pushOnTop()
            default: try await f.userPush()
            }
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        try #require(f.held?.outOfDate == false)
        try f.github(head: now, jobs: [])
        let away = f.bare + ".away"
        try FileManager.default.moveItem(atPath: f.bare, toPath: away)
        await f.pollEnds()
        #expect(f.held?.outOfDate == false)
        try FileManager.default.moveItem(atPath: away, toPath: f.bare)
        await f.pollEnds()
        #expect(f.held?.outOfDate == (how == "never" ? true : nil))
        #expect(f.mark?.chain.contains(how == "signed" ? now : fix) == true)
        #expect(try await f.branch() == now && f.mark?.fixes == 1)
        await f.end()
    }

    // GitHub's signed commit is found however many commits came after it.
    @Test func aSignedFixUnderManyCommitsIsFound() async throws {
        let f = try await CIFixture()
        _ = try await f.postingFix(pushed: false)
        let made = try await f.landSigned()
        let now = try await f.pushOnTop(25)
        try f.github(head: now, jobs: [])
        await f.restart()
        await ended(f.rounds.queue.task(of: f.pr))
        #expect(f.mark?.chain == [f.head, made] && f.held == nil && f.events.values.isEmpty)
        #expect(try await f.branch() == now)
        await f.end()
    }

    // Bifrost quit during the push, and the fix isn't on the branch now: it never got there, or
    // somebody took it off again. A push that may have gone never goes a second time by itself, so
    // the fix goes back to its card although the same failure stands, and a click sends it.
    @Test func anApplyWhosePushHadBegunWaitsForAClick() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        try await f.keepApply(change, landed: false)
        f.givesFullRead(head: f.head)
        await f.restart()
        await f.pollEnds()
        #expect(try await f.branch() == f.head)
        #expect(f.store.state.prs[f.pr]?.outbox == nil && f.held?.outOfDate == false)
        #expect(
            f.held?.line
                == CIFixture.heldLine + ", and this isn't on the branch now, and Bifrost can't "
                + "tell whether it was removed or never got there")
        #expect(f.mark?.chain == [f.head, change.commit] && f.events.values.count == 1)
        let ends = await f.rounds.applyProposals(f.pr, items: [CIHold.item])
        #expect(ends == [CIHold.item: .done(pushed: change.commit)])
        #expect(try await f.branch() == change.commit && f.held == nil)
        await f.end()
    }

    // I'll handle it on a fix that isn't needed any more only clears it: a new failure on the same
    // head still gets a round. What counts is the fix as it is at the click, so it's the same when
    // the poll that sent it out of date came after the card was drawn.
    @Test func clearingAnUnusedFixKeepsTheRoundsOnThatHead() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        let drawn = ProposalCards.card(
            CIHold.item, try #require(f.held), board: .none, lacksWorkflowScope: false)
        #expect(drawn.phase == .ready && drawn.actions.contains(.handleMyself))
        try f.passes(polled: true)
        f.rounds.afterPoll(f.poll)
        #expect(await f.rounds.answerQuestions(f.pr, [CIHold.item: .handleMyself]))
        #expect(f.held == nil && f.mark?.userHandles == nil)
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .gone)
        await waitUntil { f.rounds.ownRuns[f.pr] == nil }
        try f.github(head: f.head, jobs: [CIJob(id: 104, run: 9003, name: "test")])
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) != nil)
        await f.end()
    }

    // I'll handle it on a held fix drops it and its ref, and marks the head as the user's, so no
    // round starts on it, even for other failed jobs. A text answer can't go to it.
    @Test func handleMyselfOnAHeldFixStopsTheRoundsOnThatHead() async throws {
        let f = try await CIFixture()
        try await f.heldRound()
        let change = try #require(f.heldChange)
        #expect(await f.rounds.answerQuestions(f.pr, [CIHold.item: .text("Push it.")]) == false)
        #expect(await f.rounds.answerQuestions(f.pr, [CIHold.item: .handleMyself]))
        #expect(f.held == nil && f.mark?.userHandles == f.head)
        #expect(f.store.state.prs[f.pr]?.handled[CIHold.item] == nil)
        #expect(await HeldChanges(git: f.repos.store.git).find(change.commit, pr: f.pr) == .gone)
        try f.github(head: f.head, jobs: [CIJob(id: 104, run: 9003, name: "test")])
        f.rounds.afterPoll(f.poll)
        #expect(f.rounds.queue.task(of: f.pr) == nil && f.bgRuns.count == 1)
        await f.end()
    }
}
