// One round after another on a real git, for the tests of what only the whole thing shows
// (CIRoundJourneyTests, CIRoundCutTests, and with RequestWorld the rounds of the review comments).
// GitHub is a bare repository and a Hub that says what CI does, the agent is a few lines that edit
// the copy and write a result, and Bifrost can quit at any step (Steps) and start again on the same
// folder. A world begins as a copy of a folder that an earlier part of the story left on disk, so
// nobody clones or starts a session twice, and what it begins with is always something Bifrost
// wrote itself.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

// Every place where Bifrost changes something outside itself or uses the network, in the order it
// gets there: git, a save of the state, a read or a write of GitHub. They name themselves as they
// happen, so a new step gets its quit and its lost answers in CIRoundCutTests with no new test.
final class Steps: Sendable {
    enum Kind { case changes, reads, sends }
    enum Cut: Equatable {
        // Bifrost ends just before the step, and nothing after it reaches the disk or GitHub. An
        // end just after a step leaves the same behind as one just before the next change.
        case quit
        // Or just after it, for a part of a story that begins there.
        case quitAfter
        // You quit Bifrost right after the step, so the round hears of it and can still save.
        case stop
        // The line drops: Bifrost hears nothing, and GitHub did it all the same or never got it.
        case lost(landed: Bool)
        // The same, and it stays down until isDown says otherwise, so the look for it fails too.
        case down(landed: Bool)
    }
    struct Plan {
        enum Step { case number(Int), first(String) }
        var step: Step
        var cut: Cut
    }

    private struct State {
        var seen: [(name: String, kind: Kind)] = []
        var plan: Plan?
        var isDead = false
        var isStopped = false
        var isDown = false
    }
    private let state: Mutex<State>
    // Stops the rounds, as a quit does.
    let stops = Mutex<(@MainActor @Sendable () -> Void)?>(nil)
    // Told of each step that changes something, just before it goes.
    let before = Mutex<(@Sendable (Int) -> Void)?>(nil)
    init(_ plan: Plan? = nil) { state = Mutex(State(plan: plan)) }

    var isDead: Bool { state.withLock { $0.isDead } }
    var isStopped: Bool { state.withLock { $0.isStopped } }
    var isDown: Bool {
        get { state.withLock { $0.isDown } }
        set { state.withLock { $0.isDown = newValue } }
    }
    var names: [String] { state.withLock { $0.seen.map(\.name) } }

    // Each way to cut the steps so far, or only those after the first one with a name, and up to
    // the first one with another. down: a line that drops in a write can stay down as well.
    func cuts(
        after name: String? = nil, until last: String? = nil, down: Bool = false
    ) -> [(name: String, plan: Plan)] {
        let first = name.flatMap(names.firstIndex).map { $0 + 1 } ?? 0
        let end = last.flatMap(names.firstIndex).map { $0 + 1 } ?? names.count
        let steps = state.withLock { $0.seen }.enumerated()
        return steps.prefix(end).dropFirst(first).flatMap { index, step in
            let cuts: [Cut] =
                switch step.kind {
                // A save isn't a place to wait for the rounds, and git or GitHub comes after each.
                case .changes: step.name.hasPrefix("git ") ? [.quit, .stop] : [.quit]
                case .reads: [.lost(landed: false), .stop]
                case .sends:
                    [.quit, .lost(landed: false), .lost(landed: true), .stop]
                        + (down ? [.down(landed: false), .down(landed: true)] : [])
                }
            return cuts.map {
                ("\($0) at step \(index), \(step.name)", Plan(step: .number(index), cut: $0))
            }
        }
    }

    func quit() { state.withLock { $0.isDead = true } }

    // After each step that isn't a save: the quit that was planned for just after it.
    func over() async {
        guard isStopped, let stop = stops.withLock({ $0 }) else { return }
        stops.withLock { $0 = nil }
        await stop()
    }

    // Runs the step unless it's cut. heard: Bifrost gets its answer.
    func take(_ name: String, _ kind: Kind) -> (goes: Bool, heard: Bool) {
        if kind != .reads, !isDead, let tell = before.withLock({ $0 }) { tell(names.count) }
        return state.withLock { s in
            if s.isDead { return (false, false) }
            s.seen.append((name, kind))
            let usesLine = kind != .changes || ["git fetch", "git ls-remote"].contains(name)
            if s.isDown, usesLine { return (false, false) }
            guard let plan = s.plan else { return (true, true) }
            switch plan.step {
            case .number(s.seen.count - 1), .first(name): break
            default: return (true, true)
            }
            s.plan = nil
            if plan.cut == .stop {
                s.isStopped = true
                return (true, true)
            }
            s.isDead = [.quit, .quitAfter].contains(plan.cut)
            if case .down = plan.cut { s.isDown = true }
            let landed: [Cut] = [.quitAfter, .lost(landed: true), .down(landed: true)]
            return (landed.contains(plan.cut), false)
        }
    }

    var saves: WriteSteps {
        WriteSteps(
            sync: { _ in },
            rename: { [self] from, to in
                guard take("save \((to as NSString).lastPathComponent)", .changes).goes else {
                    throw POSIXError(.EIO)
                }
                try WriteSteps.system.rename(from, to)
            }, syncFolder: { _ in })
    }
}

// The real git, step by step. Whatever isn't known to only read counts as a change.
private final class SteppedGit: CommandRunner {
    private static let reads: Set<String> = [
        "status", "cat-file", "rev-parse", "rev-list", "log", "for-each-ref", "merge-base",
        "ls-files", "ls-tree", "check-attr", "diff", "diff-tree", "grep", "hash-object", "remote",
    ]
    typealias Hook = (verb: String, left: Int, action: @Sendable () async -> Void)
    private let steps: Steps
    // Told before a push goes.
    private let sends: @Sendable () -> Void
    // What a person does in the middle of a round, after a command has run so many times.
    let hook = Mutex<Hook?>(nil)
    // The command that git can't do for now, or the commit that it can't read, and how often.
    let broken = Mutex<(word: String, left: Int)?>(nil)

    init(_ steps: Steps, sends: @escaping @Sendable () -> Void) {
        (self.steps, self.sends) = (steps, sends)
    }

    static func verb(_ arguments: [String]) -> String {
        var rest = arguments[...]
        while let first = rest.first, first.hasPrefix("-") {
            rest = rest.dropFirst(["-c", "-C"].contains(first) ? 2 : 1)
        }
        return rest.first ?? ""
    }

    func run(_ command: Command) async -> ExecResult {
        let verb = Self.verb(command.arguments)
        let failed = ExecResult(.exited(128), stderr: "fatal: unable to read the repository")
        if steps.isDead || cant(command.arguments) { return failed }
        if Self.reads.contains(verb) || command.arguments.contains("--get-all") {
            return await real(command, verb)
        }
        if verb == "push" { sends() }
        let step = steps.take("git \(verb)", verb == "push" ? .sends : .changes)
        guard step.goes else { return failed }
        let result = await real(command, verb)
        await steps.over()
        return step.heard ? result : failed
    }

    private func cant(_ arguments: [String]) -> Bool {
        broken.withLock { broken in
            guard let now = broken, arguments.contains(now.word) else { return false }
            broken = now.left > 1 ? (now.word, now.left - 1) : nil
            return true
        }
    }

    private func real(_ command: Command, _ verb: String) async -> ExecResult {
        let result = await ProcessRunner().run(command)
        let due = hook.withLock { hook -> (@Sendable () async -> Void)? in
            guard hook?.verb == verb else { return nil }
            hook?.left -= 1
            return hook?.left == 0 ? hook?.action : nil
        }
        await due?()
        return result
    }
}

private struct SteppedGitHub: GitHubAccess {
    let steps: Steps
    let real: FakeGitHub
    let sends: @Sendable () -> Void

    private func take(
        _ name: String, _ kind: Steps.Kind, _ call: () async throws(GitHubError) -> Data
    ) async throws(GitHubError) -> Data {
        let step = steps.take(name, kind)
        guard step.goes else { throw .timedOut }
        let answer = try await call()
        await steps.over()
        guard step.heard else { throw .timedOut }
        return answer
    }
    func read(_ query: GitHubQuery) async throws(GitHubError) -> Data {
        try await take("read \(query.name)", .reads) { () async throws(GitHubError) in
            try await real.read(query)
        }
    }
    func fetch(_ read: GitHubRead) async throws(GitHubError) -> Data {
        try await take("read \(read.name)", .reads) { () async throws(GitHubError) in
            try await real.fetch(read)
        }
    }
    func write(_ write: GitHubWrite) async throws(GitHubError) -> Data {
        sends()
        return try await take("write \(FakeGitHub.key(write))", .sends) {
            () async throws(GitHubError) in try await real.write(write)
        }
    }
}

// What GitHub says about PR 7, for the poll and for each fresh read alike.
struct Hub {
    struct Job { var id: Int, run: Int, name = "test", conclusion: String? = "FAILURE" }

    var state = "OPEN", author = Rows.viewer, isFork = false, mergeable = "MERGEABLE"
    var jobs = [Job(id: 101, run: 9001), Job(id: 102, run: 9002, name: "lint")]
    // GitHub's combined result, or nil for the one the jobs give.
    var rollup: String?
    // GitHub doesn't answer.
    var isDown = false
    // The head that it still shows after the branch moved.
    var head: CommitID?

    static let passed = Hub(jobs: [Job(id: 201, run: 9001, conclusion: "SUCCESS")])
    static let running = Hub(jobs: [Job(id: 201, run: 9001, conclusion: nil)])

    func answer(_ branch: CommitID, base: CommitID) -> Data {
        let nodes = jobs.map { job -> JSONValue in
            [
                "__typename": "CheckRun", "name": .string(job.name),
                "status": job.conclusion == nil ? "IN_PROGRESS" : "COMPLETED",
                "conclusion": job.conclusion.map(JSONValue.string) ?? .null,
                "databaseId": .int(job.id), "detailsUrl": .string(
                    "https://github.com/Owner-A/Repo-A/actions/runs/\(job.run)/job/\(job.id)"),
                "checkSuite": [
                    "app": ["slug": "github-actions"],
                    "workflowRun": ["databaseId": .int(job.run)],
                ],
            ]
        }
        let all = Set(jobs.map(\.conclusion))
        let rollup = rollup
            ?? (all.contains(nil) ? "PENDING" : all.contains("FAILURE") ? "FAILURE" : "SUCCESS")
        let head = JSONValue.string((head ?? branch).hex)
        let commit: JSONValue = [
            "commit": [
                "oid": head,
                "statusCheckRollup": [
                    "state": .string(rollup),
                    "contexts": ["pageInfo": ["hasNextPage": false], "nodes": .array(nodes)],
                ],
            ]
        ]
        return ReviewData.json([
            "data": [
                "repository": [
                    "pullRequest": [
                        "state": .string(state), "author": ["login": .string(author)],
                        "repository": ["defaultBranchRef": ["name": "main"]],
                        "mergeable": .string(mergeable), "baseRefOid": .string(base.hex),
                        "headRefName": "feat", "headRefOid": head, "baseRefName": "main",
                        "isCrossRepository": .bool(isFork), "commits": ["nodes": [commit]],
                    ]
                ]
            ]
        ])
    }
}

// A folder as a part of a story left it.
struct Seed: Sendable {
    // The head of the PR and the base, GitHub's own signed commit of the fix, and a commit that
    // somebody pushes on the head. The last two wait in the bare repository, so landing one is a
    // write of its ref and no git at all.
    struct Commits: Sendable { var head, base, signed, person: CommitID }
    var root: String
    var image: FolderImage
    var commits: Commits
    // The round that runs in it.
    var token: String?
    // What its session started with. The state keeps a hash of it, and a session that would start
    // with anything else now gets no prompt typed into it.
    var agent: [String] = []

    @MainActor private static var made: [String: Task<Seed, any Error>] = [:]

    @MainActor
    static func shared(_ name: String, _ make: @escaping @MainActor () async throws -> Seed)
        async throws -> Seed
    {
        let task = made[name] ?? Task { try await make() }
        made[name] = task
        return try await task.value
    }

    @MainActor
    init(root: String, commits: Commits, token: String? = nil, agent: [String] = []) throws {
        (self.root, self.commits, self.token, self.agent) = (root, commits, token, agent)
        image = try FolderImage(
            of: root, folders: try FileManager.default.contentsOfDirectory(atPath: root).sorted())
    }
    init(root: String, image: FolderImage, commits: Commits, agent: [String]) {
        (self.root, self.image, self.commits, self.agent) = (root, image, commits, agent)
    }

    // In another folder, with every file that names the old one changed to name the new one.
    func write(to new: String) throws {
        let old = [root, PRSessionArgs.profile(agent)].map { Data($0.utf8) }
        let now = [new, PRSessionArgs.profile(agent(in: new))].map { Data($0.utf8) }
        try image.editing { _, data in
            guard old.contains(where: { data.range(of: $0) != nil }) else { return nil }
            return data.replacing(old[0], with: now[0]).replacing(old[1], with: now[1])
        }.write(to: new)
    }
    func agent(in new: String) -> [String] { agent.map { $0.replacing(root, with: new) } }
}

@MainActor
final class CIWorld {
    nonisolated static let test = "tests/a.test.ts", app = "src/app.ts"
    nonisolated static let message = "fix: correct line eleven"
    // It begins with its short ID, as a real one does: a session with another can't be resumed.
    static let session = "abcdef12-4444-5555-6666-777777777777"

    let folder: TemporaryFolder
    let root: String
    let commits: Seed.Commits
    let pr: PRKey
    let github = FakeGitHub()
    let clock = GapClock()
    let wall = WallTime()
    let notices = Recorder<ReviewsNotice>(), events = Recorder<String>(), polls = Recorder<Bool>()
    let prompts = RecordingPromptInput()
    private var turnsSeen = 0, sendsSeen = 0
    // The arguments of the session that its folder came with.
    private let agent: [String]
    var sessionStart: [String] {
        deps.calls.claudeRuns.first { $0.first == "--bg" } ?? agent
    }
    // What was cut in this telling of a story, for the text of a failure.
    var told = "nothing was cut"
    // Each push or write to GitHub that nothing on the disk knew of when it went.
    let unsaved = Recorder<String>()
    // CI on the head of the PR, and on any commit after it.
    var hub: Hub, later: Hub
    // The conversations on the PR, with what Bifrost wrote in them.
    var threads: [WritesData.Thread] = []
    // Something that happens as a write gets to GitHub.
    var wrote: (GitHubWrite) async -> Void = { _ in }
    var config: ReviewsConfig
    private(set) var steps: Steps
    // The steps of the lives before this one.
    var earlier: [String] = []
    // The conversations and the number of notices, each with the steps that had begun by then.
    private(set) var history: [(steps: Int, threads: [WritesData.Thread])] = []
    let noticed = Recorder<Int>()
    private(set) var deps: FakeActionDeps
    private(set) var store: ReviewsStore
    private(set) var repos: RepoStore
    private(set) var rounds: ReviewRounds
    private var git: SteppedGit

    var head: CommitID { commits.head }

    // MARK: - The lives of Bifrost

    // turn: the agent has done its turn just before Bifrost starts, and the round goes on from it.
    // broken: what git can't do at first. before: what else happened before Bifrost starts.
    init(
        _ seed: Seed, turn: Turn? = nil, hub: Hub = Hub(), later: Hub = .running,
        broken: String? = nil, signed: Bool = false, fixesCI: Bool = true, coAuthor: Bool = false,
        config other: ReviewsConfig? = nil, plan: Steps.Plan? = nil,
        _ before: (CIWorld) async throws -> Void = { _ in }
    ) async throws {
        (self.hub, self.later) = (hub, later)
        folder = try TemporaryFolder()
        root = folder.realPath
        try seed.write(to: root)
        (commits, agent) = (seed.commits, seed.agent(in: root))
        pr = try #require(PRKey(text: "Owner-A/Repo-A#7"))
        config =
            other ?? ReviewsConfig(fixCI: fixesCI, signedCommits: signed, aiCoAuthor: coAuthor)
        steps = Steps(plan)
        if let turn {
            try Self.works(turn, token: try #require(seed.token), root, pr, on: seed.commits.head)
        }
        let life = try await Self.life(
            root, pr, config, steps, github, clock, wall, prompts, unsaved)
        (deps, store, repos, rounds, git) = life
        breakGit(broken)
        playGitHub()
        try await before(self)
        history = [(0, threads)]
        await start()
    }

    private typealias Life = (FakeActionDeps, ReviewsStore, RepoStore, ReviewRounds, SteppedGit)

    static func layout(_ root: String) -> ReviewsLayout {
        ReviewsLayout(folder: URL(filePath: root + "/reviews", directoryHint: .isDirectory))
    }
    static func environment(_ root: String) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin", "HOME": root, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": testGitConfig,
        ]
    }

    private static func life(
        _ root: String, _ pr: PRKey, _ config: ReviewsConfig, _ steps: Steps, _ github: FakeGitHub,
        _ clock: GapClock, _ wall: WallTime, _ prompts: RecordingPromptInput,
        _ unsaved: Recorder<String>
    ) async throws -> Life {
        let layout = layout(root)
        let file = layout.stateFile
        // A write that a quit cuts off must be in the state first, or the next start repeats it.
        let sends: @Sendable () -> Void = {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if !text.contains("\"posting\""), !text.contains("\"sending\"") {
                unsaved.record(text)
            }
        }
        let git = SteppedGit(steps, sends: sends)
        let store = try await ReviewsStore.open(
            layout: layout, log: Recorder<StoreEvent>(), steps: steps.saves)
        let repos = RepoStore(
            layout: layout,
            git: RepoGit(
                path: testGit, environment: environment(root), layout: layout,
                identity: GitTestRepo.identity, localRemotesForTestHome: true, runner: git),
            cloneAddress: {
                URL(filePath: "\(root)/sources/\($0.key).git", directoryHint: .isDirectory)
            }, clock: ManualClock(), log: Recorder<ReviewsLogEvent>())
        repos.saved.openFiles = .inTests
        let home = URL(filePath: root, directoryHint: .isDirectory)
        // The session of the PR is still there after a restart, and idle.
        let known = store.state.prs[pr]?.requestSession != nil
        let deps = FakeActionDeps(
            store: RegistryStore(prSessions: known ? [session] : []),
            active: known ? [row(root, pr, .idle)] : [])
        deps.calls.answerClaude { arguments in
            let started = "backgrounded \u{B7} abcdef12 \u{B7} name\n"
            return ExecResult(.exited(0), stdout: arguments.first == "--bg" ? started : "")
        }
        let rounds = ReviewRounds(
            store: store,
            github: GitHubClient(access: SteppedGitHub(steps: steps, real: github, sends: sends)),
            repos: repos,
            setup: RepoSetup(
                repos: repos, store: store, ptys: nil, home: home, notify: { _ in },
                now: { Rows.now }),
            sessions: PRSessions(
                store: store, registry: deps.registry, actions: deps.makeActions(),
                claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now },
                testPrefix: true, input: { prompts }),
            skills: home.appending(path: "skills"), userHome: home, config: config,
            now: { wall.date }, clock: clock)
        return (deps, store, repos, rounds, git)
    }

    private func start() async {
        rounds.answer = { [weak self] in self?.poll }
        rounds.ended = { [polls] in polls.record(true) }
        rounds.eventLine = { [events] in events.record($0) }
        rounds.log = .joining(events)
        rounds.notify = { [notices, noticed, steps] in
            guard !steps.isDead else { return }
            notices.record($0)
            noticed.record(steps.names.count)
        }
        turnsSeen = turns
        steps.stops.withLock { [weak self] in $0 = { self?.rounds.stop() } }
        await deps.start()
        rounds.start()
        await until(#_sourceLocation) { !isLooking }
    }

    // Bifrost looks for a request of yours in a task of its own, once it has seen the session free.
    // Until that's over it refuses an Apply and a poll starts nothing, so a story waits for it.
    private var isLooking: Bool {
        if rounds.sideWork.runs(.ownRequest, on: pr) { return true }
        guard !steps.isDead, !steps.isStopped, let id = prState.requestSession?.sessionID.text,
            let row = deps.row(id), PRSessions.isFree(row)
        else { return false }
        return !rounds.sessions.sawFree(row)
    }

    // Bifrost ends as it is, and what it had not saved goes with it, unless you've quit it already.
    func quit() async {
        if !steps.isStopped { steps.quit() }
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
    }

    func restart(_ plan: Steps.Plan? = nil) async throws {
        await quit()
        earlier += steps.names
        steps = Steps(plan)
        let life = try await Self.life(
            root, pr, config, steps, github, clock, wall, prompts, unsaved)
        (deps, store, repos, rounds, git) = life
        await start()
    }

    func end() async {
        await quit()
        folder.remove()
    }

    // MARK: - GitHub

    nonisolated private var feat: String { "\(root)/sources/\(pr.repo.key).git/refs/heads/feat" }

    var branch: CommitID {
        let text = (try? String(contentsOfFile: feat, encoding: .utf8)) ?? ""
        return CommitID(text.trimmed()) ?? commits.base
    }

    // How often a fix went out to the branch, in every life of Bifrost.
    var pushes: Int {
        (earlier + steps.names).count { ["git push", "write createCommitOnBranch"].contains($0) }
    }

    // GitHub moves the head of the PR along with the branch.
    nonisolated func followBranch() {
        guard let text = try? String(contentsOfFile: feat, encoding: .utf8) else { return }
        CommitID(text.trimmed()).map(land)
    }

    // Somebody else, or GitHub itself, moves the branch to a commit that it has.
    nonisolated func land(_ commit: CommitID) {
        for ref in [feat, feat.replacing("refs/heads/feat", with: "refs/pull/7/head")] {
            try? (commit.hex + "\n").write(toFile: ref, atomically: false, encoding: .utf8)
        }
    }

    var now: Hub { branch == head ? hub : later }

    var poll: PollAnswer {
        let read = try? HeadAnswer.decode(
            now.answer(branch, base: commits.base)
        ).get().read
        guard let read, var pull = try? Rows.pull(
            "Owner-A/Repo-A#7", author: hub.author, threads: threads.map(\.polled),
            fork: read.isFork, mergeable: read.mergeable, base: commits.base.hex,
            checks: read.checks)
        else { return Rows.answer() }
        (pull.headSHA, pull.headRef) = (read.head.hex, "feat")
        pull.ci =
            switch read.checks.rollup {
            case .passed: .passed
            case .running: .running
            default: .failing
            }
        return Rows.answer(mine: [pull])
    }

    private func playGitHub() {
        github.answers = [FakeGitHub.rerunKey: .success(Data())]
        github.onQuery = { [weak self] query in
            guard let self else { return nil }
            if now.isDown { return .failure(.timedOut) }
            return switch query.name {
            case HeadQueries.name: .success(now.answer(branch, base: commits.base))
            case RequestQueries.contextName:
                WritesData.together([
                    .success(
                        WritesData.context(
                            head: now.head ?? branch, state: now.state, author: now.author,
                            fork: now.isFork)),
                    .success(WritesData.threads(threads)), .success(WritesData.comments([])),
                ])
            case RequestQueries.stateName: .success(state(of: query.variables["thread"]))
            default: nil
            }
        }
        for job in [101, 102, 103] {
            github.answers["job \(job)"] = .success(
                ReviewData.json([
                    "head_sha": .string(head.hex),
                    "steps": [["name": "Run the tests", "number": 4, "conclusion": "failure"]],
                ]))
            github.answers["step-log \(job) 4"] = .success(
                Data(
                    "Run it\n FAIL  \(Self.test) > the lines\nError: line eleven is wrong\n".utf8))
            github.answers["job-log \(job)"] = .success(Data("all of the job\n".utf8))
        }
        // GitHub signs a commit only on the head that Bifrost expects, and only with its files.
        github.onWrite = { [weak self] write in
            self?.writeInThread(write)
            await self?.wrote(write)
            guard let self, case .createSignedCommit(let commit) = write else { return }
            let fixed = [FileChange(path: Self.test, contents: Data(Self.lines("fixed").utf8))]
            guard branch == commit.expectedHead, commit.changes == fixed else {
                github.answers["createCommitOnBranch"] = .failure(.refused("Expected another head"))
                return
            }
            land(commits.signed)
            github.answers["createCommitOnBranch"] = .success(WritesData.signed(commits.signed))
        }
    }

    // The PR, and the conversation that a write is about to go into.
    private func state(of thread: GraphQLValue?) -> Data {
        let found = threads.first { .string($0.id) == thread }
        return WritesData.lifecycle(
            now.state, resolved: found.map { $0.resolved ?? false },
            newest: found.map { $0.comments.suffix(2).map(\.id) } ?? [])
    }

    // GitHub keeps a reply and a resolve, and the next read shows them.
    private func writeInThread(_ write: GitHubWrite) {
        func at(_ id: NodeID) -> Int? { threads.firstIndex { $0.id == id.text } }
        switch write {
        case .replyToThread(let id, let body):
            let made = "PRRC_R\(github.calls.count)"
            if let index = at(id) {
                threads[index].comments.append(
                    WritesData.Comment(id: made, login: Rows.viewer, body: body, at: wall.date))
            }
            github.answers[FakeGitHub.key(write)] = .success(WritesData.replied(made))
        case .resolveThread(let id):
            if let index = at(id) { threads[index].resolved = true }
            github.answers[FakeGitHub.key(write)] = .success(WritesData.resolved(id.text))
        default: break
        }
        history.append((steps.names.count, threads))
    }

    var reruns: [Int] {
        github.calls.compactMap {
            if case .write(.rerunFailedJobs(_, let run, _)) = $0 { run.value } else { nil }
        }
    }

    // MARK: - The agent

    nonisolated static func lines(_ eleven: String) -> String {
        (1...20).map { $0 == 11 ? "line eleven \(eleven)" : "line \($0)" }
            .joined(separator: "\n") + "\n"
    }

    // What the agent does in its turn.
    enum Turn {
        // The new contents of each file, or nil for one that goes. changes: what the result says
        // of the app's behaviour, or nil when it says nothing.
        case fixes([String: Data?], changes: Bool? = false)
        case reruns, asks

        static let fixesTest = Turn.fixes([test: Data(lines("fixed").utf8)])
        static let fixesApp = Turn.fixes([app: Data("limit = 20\n".utf8)])
    }

    var worktree: String { GitPlace.worktree(pr, Self.layout(root)) }

    // The edits of the turn and its result file. The row goes idle afterwards.
    private static func works(
        _ turn: Turn, token: String, _ root: String, _ pr: PRKey, on head: CommitID
    ) throws {
        let layout = layout(root)
        var result: [String: JSONValue] = [
            "version": 1, "pr": .string(pr.text), "headSha": .string(head.hex),
            "round": .string(token), "reason": "The test expects line eleven.",
        ]
        switch turn {
        case .asks: result.merge(["outcome": "needs-you", "question": "Is it down?"]) { $1 }
        case .reruns: result["outcome"] = "retry"
        case .fixes(let files, let changes):
            for (path, data) in files {
                let file = URL(filePath: GitPlace.worktree(pr, layout) + "/" + path)
                if let data { try data.write(to: file) } else {
                    try FileManager.default.removeItem(at: file)
                }
            }
            result["outcome"] = "fix"
            result["checks"] = "passed"
            result["changesBehaviour"] = changes.map(JSONValue.bool)
            result["commit"] = [
                "message": .string(message),
                "paths": .array(files.keys.sorted().map(JSONValue.string)),
            ]
        }
        let files = RoundFiles(folder: layout.inputFolder(pr.repo, number: 7), token: token)
        try ReviewData.json(.object(result)).write(to: files.result)
    }
    func works(_ turn: Turn) throws {
        try Self.works(
            turn, token: try #require(prState.round?.token), root, pr,
            on: try #require(prState.round?.headSHA))
    }

    func write(_ text: String, to path: String) throws {
        try text.write(toFile: worktree + "/" + path, atomically: false, encoding: .utf8)
    }
    func read(_ path: String) -> String? {
        try? String(contentsOfFile: worktree + "/" + path, encoding: .utf8)
    }

    // You ask the agent for a change of your own, and it writes that down for Bifrost.
    func asksOwnRequest() throws {
        let folder = Self.layout(root).inputFolder(pr.repo, number: 7)
        try ReviewData.json([
            "version": 1, "pr": .string(pr.text), "headSha": .string(head.hex),
            "commit": ["message": "refactor: rename it", "paths": [.string(Self.test)]],
        ]).write(to: folder.appending(path: OwnRequestFile.name))
    }

    // The files of the round that runs.
    var files: RoundFiles? {
        prState.round?.token.map {
            RoundFiles(folder: Self.layout(root).inputFolder(pr.repo, number: 7), token: $0)
        }
    }

    // What the round told the agent.
    func input() throws -> [String: JSONValue] {
        let data = try Data(contentsOf: try #require(files).input)
        return try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
    }

    static func row(
        _ root: String, _ pr: PRKey, _ status: AgentStatus, waitingFor: String? = nil,
        jobState: AgentJobState? = nil
    ) -> AgentEntry {
        // It just started, as Bifrost stops one that's been idle for long.
        let start = Int(Rows.now.timeIntervalSince1970 * 1000)
        return AgentEntry(
            sessionId: session, cwd: GitPlace.worktree(pr, layout(root)), isBackground: true,
            startedAt: start, name: "bifrost-test-Repo-A-7-request", status: status, pid: 4242,
            id: ShortID("abcdef12"), waitingFor: waitingFor, jobState: jobState)
    }

    // The turn is over, and a command that the agent started goes on.
    func leavesACommand() async {
        await deps.show([Self.row(root, pr, .busy, jobState: .done)]) { rows in
            rows.contains { $0.sessionId == Self.session && SessionSignal($0) == .command }
        }
    }

    // From now on a stop ends the session's process and parks its row, as the --all list still has
    // it, and a resume brings the same session back. Bifrost reads that list once in a test, at
    // the start, so this comes before it.
    func resumesWhatItStops() {
        let row = Self.row(root, pr, .idle)
        deps.lists.all = [
            AgentEntry(
                sessionId: row.sessionId, cwd: row.cwd, isBackground: true,
                startedAt: row.startedAt, name: row.name, id: row.id)
        ]
        let resumed = SessionsFixture.resumed(ShortID("abcdef12"))
        deps.calls.answerClaude { [lists = deps.lists] arguments in
            if arguments.first == "stop" { lists.active = [] }
            return ExecResult(.exited(0), stdout: arguments.first == "--bg" ? resumed : "")
        }
    }

    // Bifrost stopped the session, and the next list doesn't have it any more.
    func isStopped(times: Int = 1) async {
        await waitUntil {
            deps.calls.claudeRuns.count { $0 == ["stop", "abcdef12"] } == times
        }
        await deps.poll()
    }

    func show(_ status: AgentStatus, waitingFor: String? = nil) async {
        await deps.show([Self.row(root, pr, status, waitingFor: waitingFor)]) { rows in
            rows.contains {
                $0.sessionId == Self.session && ($0.state == .working) == (status == .busy)
                    && $0.alert.blocksPrompt == (waitingFor != nil)
            }
        }
    }

    // Bifrost stops the session, and it's gone after the wait for that.
    func sessionParks() async {
        await waitUntil { deps.calls.claudeRuns.contains(["stop", "abcdef12"]) }
        let end = deps.clock.now.offset + SessionActions.parkWait
        await waitUntil { deps.clock.nextDeadline?.offset == end }
        deps.clock.advance(by: SessionActions.parkWait)
    }

    var isAtRest: Bool { rounds.queue.task(of: pr) == nil && !rounds.sideWork.runs(.apply, on: pr) }

    // A poll, and the round that it starts up to where the agent works, or as far as it gets.
    func agentStarts(sourceLocation: SourceLocation = #_sourceLocation) async {
        // A click starts its round by itself, and that can happen during the wait before the poll.
        if isAtRest {
            await until(sourceLocation) { !isAtRest || !isLooking }
            if isAtRest { afterPoll() }
        }
        func reaches(_ rule: () -> Bool) async {
            await until(sourceLocation) { rule() || isAtRest || steps.isDead }
        }
        await reaches { turns > turnsSeen }
        guard !isAtRest, !steps.isDead else { return }
        turnsSeen = turns
        // A new session shows its row first, and a prompt that's typed into one is saved first.
        if prompts.sends.count > sendsSeen {
            sendsSeen = prompts.sends.count
            await reaches { prState.round?.phase == .running }
        }
        await show(.busy)
        let limit = deps.clock.now.offset + ReviewRounds.limit
        await reaches {
            prState.round?.phase == .running && deps.clock.nextDeadline?.offset == limit
        }
    }

    // typed: how many prompts went into a session that was there already, by then.
    func roundRuns(
        typed sends: Int = 0, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Task<Void, Never> {
        await agentStarts(sourceLocation: sourceLocation)
        try #require(prState.round?.phase == .running)
        expectEqual(prompts.sends.count, sends)
        return try #require(rounds.queue.task(of: pr))
    }

    func round(_ turn: Turn, typed sends: Int = 0) async throws {
        let round = try await roundRuns(typed: sends)
        try works(turn)
        await show(.idle)
        await ended(round)
    }

    // MARK: - What the user does and sees

    var prState: PRState { store.state.prs[pr] ?? PRState() }
    var mark: CIMark? { prState.ci }
    var line: String? { held?.question.line }
    // What the next poll starts by itself, or nil when that's nothing.
    func starts() async -> String? {
        await polled()
        return goesOn
    }
    // How often the agent got a turn in this life of Bifrost.
    var turns: Int {
        deps.calls.claudeRuns.count { $0.first == "--bg" } + prompts.sends.count
    }
    var held: (question: Question, change: HeldChange)? { CIHold.waiting(in: prState) }

    // A poll while Bifrost still looks for a request of your own starts no round, so this one
    // comes after that.
    func polled(_ at: SourceLocation = #_sourceLocation) async {
        await rest(sourceLocation: at)
        afterPoll()
    }
    private func afterPoll() {
        followBranch()
        rounds.afterPoll(poll)
    }

    // The next poll, and everything that it starts.
    func pollEnds() async {
        await polled()
        await rest()
    }

    // GitHub's search leaves the PR out, as it's not open any more.
    func pollWithoutThePR(_ poll: PollAnswer = Rows.answer(mine: [])) async {
        await until(#_sourceLocation) { !isLooking }
        rounds.afterPoll(poll)
        await rounds.sideWork.waitForEnd(of: .cleanUp, on: pr)
    }

    // Until no round, no Apply and no look for an own request of the PR runs.
    func rest(sourceLocation: SourceLocation = #_sourceLocation) async {
        await until(sourceLocation) { isAtRest && !isLooking }
    }
    // A wait that says what Bifrost was at when it gave up.
    func until(_ at: SourceLocation, _ rule: () -> Bool) async {
        if await waitUntil(every: .milliseconds(3), sourceLocation: at, rule) { return }
        Issue.record("\(told): \(goesOn ?? "nothing goes on")", sourceLocation: at)
    }
    // What still goes on, or waits for its turn, in words for a failure.
    private var goesOn: String? {
        if let round = prState.round { return "a \(round.kind) round is \(round.phase)" }
        if let job = store.state.queue.first { return "a \(job.kind) round waits" }
        if rounds.sideWork.runs(.apply, on: pr) { return "an Apply goes on" }
        return isAtRest ? nil : "a round ends"
    }

    func apply() async -> ApplyEnd? {
        await rounds.applyProposals(pr, items: [CIHold.item])[CIHold.item]
    }

    // Something that happens right after git has run the command so many times, or right after a
    // save that the rule is true for.
    func whenGit(
        _ verb: String, _ count: Int = 1, _ action: @escaping @Sendable () async -> Void
    ) {
        git.hook.withLock { $0 = (verb, count, action) }
    }
    func whenSaved(_ rule: @escaping (PRState) -> Bool, _ action: @escaping () -> Void) {
        rounds.changed = { [weak self] in
            guard let self, rule(prState) else { return }
            rounds.changed = {}
            action()
        }
    }
    // verb: from when git has run it, or from now on. times: how often it fails, or until the
    // next call.
    func breakGit(_ word: String?, after verb: String? = nil, times: Int = .max) {
        let broken = word.map { (word: $0, left: times) }
        guard let verb else { return git.broken.withLock { $0 = broken } }
        whenGit(verb) { [weak git] in git?.broken.withLock { $0 = broken } }
    }

    // The setting goes off, or on again.
    func fixesCI(_ on: Bool) {
        config.fixCI = on
        rounds.apply(config)
    }

    // The output of plain git in the clone, a copy or GitHub's repository.
    enum Place { case clone, copy, hub }
    func ask(_ arguments: [String], in place: Place = .hub) async -> String {
        let folder =
            switch place {
            case .clone: repos.layout.clone(pr.repo).plainPath
            case .copy: worktree
            case .hub: "\(root)/sources/\(pr.repo.key).git"
            }
        return await ProcessRunner().run(
            Command(
                testGit, ["-C", folder] + arguments, environment: Self.environment(root),
                timeout: .seconds(30))
        ).stdout.trimmed()
    }
}

// A failed check shows the values that it compared, and not all of a world.
extension CIWorld: CustomReflectable {
    nonisolated var customMirror: Mirror { Mirror(self, children: KeyValuePairs<String, Any>()) }
}

// MARK: - The places that a story starts from

extension Seed {
    // PR 7 with a failed test on its head, and Bifrost with the setting on and nothing done yet.
    @MainActor static func fresh() async throws -> Seed {
        try await shared("fresh") {
            let f = try RepoFixture()
            defer { f.folder.remove() }
            let repo = try #require(RepoName("Owner-A/Repo-A"))
            let work = f.root + "/work/" + repo.key, bare = f.root + "/sources/" + repo.key + ".git"
            let file = work + "/" + CIWorld.test
            let base = try await f.source(
                repo, files: [CIWorld.test: CIWorld.lines(""), CIWorld.app: "limit = 10\n"])
            func commit(_ text: String, as name: String, to refs: [String]) async throws
                -> CommitID
            {
                try text.write(toFile: file, atomically: false, encoding: .utf8)
                try await f.setup(
                    ["-c", "user.name=\(name)", "commit", "-q", "-am", CIWorld.message], in: work)
                try await f.setup(["push", "-q", bare] + refs.map { "HEAD:\($0)" }, in: work)
                return try #require(CommitID(await f.gitOutput(["rev-parse", "HEAD"], in: work)))
            }
            let head = try await commit(
                CIWorld.lines("feat"), as: "Person", to: ["refs/pull/7/head", "refs/heads/feat"])
            let signed = try await commit(
                CIWorld.lines("fixed"), as: "GitHub", to: ["refs/made/signed"])
            try await f.setup(["reset", "-q", "--hard", head.hex], in: work)
            let person = try await commit(
                CIWorld.lines("person"), as: "Person", to: ["refs/made/person"])
            // Every world would copy it, and nobody needs it any more.
            try FileManager.default.removeItem(atPath: work)
            let clone = String(f.clone(repo).dropLast())
            try "{\"projects\": {\"\(clone)\": {\"hasTrustDialogAccepted\": true}}}".write(
                toFile: f.root + "/.claude.json", atomically: false, encoding: .utf8)
            let mode = f.root + "/skills/" + CIRound.modeFile
            try FileManager.default.createDirectory(
                atPath: (mode as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try "The CI mode.\n".write(toFile: mode, atomically: false, encoding: .utf8)
            let store = try await ReviewsStore.open(
                layout: f.layout, log: Recorder<StoreEvent>(), steps: .unflushed)
            await store.update { state in
                state.turnedOnAt = Rows.at(-2 * 24 * 60)
                state.fixFrom = Rows.at(-24 * 60)
                state.consentToCIFix()
            }
            await ended(store.close())
            return try Seed(
                root: f.root,
                commits: Commits(head: head, base: base, signed: signed, person: person))
        }
    }

    // The agent works in its first turn, and has changed nothing yet.
    @MainActor static func running() async throws -> Seed {
        try await shared("running") {
            let w = try await CIWorld(try await fresh())
            _ = try await w.roundRuns()
            let seed = try Seed(
                root: w.root, commits: w.commits, token: try #require(w.prState.round?.token),
                agent: w.sessionStart)
            await w.end()
            return seed
        }
    }

    // What a turn left once its round had ended, or where Bifrost quit in it. from: the place to
    // go on from with a click on Apply instead.
    @MainActor private static func after(
        _ name: String, _ turn: CIWorld.Turn?, from: Seed? = nil, quit cut: Steps.Cut? = nil,
        at step: String = "git push"
    ) async throws -> Seed {
        try await shared(name) {
            let plan = cut.map { Steps.Plan(step: .first(step), cut: $0) }
            let start = if let from { from } else { try await running() }
            let w = try await CIWorld(start, turn: turn, plan: plan)
            if turn == nil { _ = await w.apply() }
            await w.rest()
            expectEqual(w.steps.isDead, (cut != nil))
            await w.quit()
            let seed = try Seed(root: w.root, commits: w.commits, agent: w.sessionStart)
            await w.end()
            return seed
        }
    }

    // A fix of app code waits on its card.
    @MainActor static func held() async throws -> Seed {
        try await after("held", .fixesApp)
    }
    // Bifrost quit in an Apply of that fix, in its push or before it.
    @MainActor static func applying(pushBegan: Bool) async throws -> Seed {
        try await after(
            "applying \(pushBegan)", nil, from: try await held(),
            quit: pushBegan ? .quit : .quitAfter, at: pushBegan ? "git push" : "save state.json")
    }
    // The agent asked something.
    @MainActor static func asked() async throws -> Seed { try await after("asked", .asks) }
    // Bifrost quit in the push of a fix, before it got to GitHub or after.
    @MainActor static func posting(landed: Bool) async throws -> Seed {
        try await after("posting \(landed)", .fixesTest, quit: landed ? .quitAfter : .quit)
    }
}
