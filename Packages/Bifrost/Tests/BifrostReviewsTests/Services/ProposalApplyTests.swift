// Apply and resolve (docs/behaviour/reviews.md, "The push and the writes"): the real rounds apply
// the held changes and held replies of PR 7, with the real git on a local repository that stands
// in for GitHub and the fake GitHub for the reads and the writes. No round starts by itself and
// no session runs, apart from the one posting round a test resumes.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

// The git of the Apply tests: the real git, with a record of the arguments of each run, a switch
// that makes git's merge fail as it does for a held commit that git can't read any more, and steps
// that run right before a given fetch, such as someone pushing to the branch just then.
private final class ApplyGit: CommandRunner {
    private struct Fetches {
        var count = 0
        var steps: [Int: @Sendable () async -> Void] = [:]
    }

    private let runs = Mutex<[[String]]>([])
    private let mergeFails = Mutex(false)
    private let fetchSteps = Mutex(Fetches())

    func breakMerge() { mergeFails.withLock { $0 = true } }

    // Run the step right before the fetch that comes number fetches from now.
    func beforeFetch(_ number: Int, _ step: @escaping @Sendable () async -> Void) {
        fetchSteps.withLock { fetches in
            let at = fetches.count + number
            fetches.steps[at] = step
        }
    }

    var all: [[String]] { runs.withLock { $0 } }
    var pushes: [[String]] { all.filter(RecordingGit.isPush) }
    var fetches: [[String]] { all.filter { $0.contains("fetch") } }
    var merges: Int { all.count { $0.contains("merge-tree") } }

    func run(_ command: Command) async -> ExecResult {
        runs.withLock { $0.append(command.arguments) }
        if command.arguments.contains("fetch") {
            let step = fetchSteps.withLock { fetches in
                fetches.count += 1
                return fetches.steps.removeValue(forKey: fetches.count)
            }
            await step?()
        }
        if command.arguments.contains("merge-tree"), mergeFails.withLock({ $0 }) {
            return ExecResult(.exited(128), stderr: "fatal: bad object")
        }
        return await ProcessRunner().run(command)
    }
}

// The rounds of PR 7 on a PushTestRepo whose b.txt has nine numbered lines, a Reviews store in its
// folder and the fake GitHub with the given threads. The last good poll lists PR 7 as the user's.
@MainActor
private final class ApplyFixture {
    static let lines = (1...9).map { "line \($0)\n" }.joined()
    static let lineFive = lines.replacingOccurrences(of: "line 5\n", with: "line five\n")
    static let lineOne = lines.replacingOccurrences(of: "line 1\n", with: "line one\n")
    static let lineNine = lines.replacingOccurrences(of: "line 9\n", with: "line nine\n")
    // A function with that first line, long enough for its last line to have it as the heading.
    static func function(_ name: String, last: String = "return user") -> String {
        """
        func \(name) {
          let key = id
          let url = base + key
          log(url)
          let data = load(url)
          let user = decode(data)
          \(last)
        }

        """
    }
    static let workflow = ".github/workflows/ci.yml"
    // A ticket edit to the criteria of the PR's ticket, with the texts the card showed.
    static let current = "Given a PR\n- it runs the checks"
    static let new = "Given a PR (except Dependabot PRs)\n- it runs the checks"
    static let ticket = TicketEdit(
        key: "PTF-0808", field: .criteria, change: "leave Dependabot PRs out of the rule",
        reply: "I've left Dependabot PRs out of the rule on PTF-0808.",
        texts: TicketTexts(current: current, new: new))
    static let ticketApply = FakeTicketBoard.Call.apply(
        key: "PTF-0808", field: .criteria, expected: current, new: new)

    let repo: PushTestRepo
    let git = ApplyGit()
    let repoGit: RepoGit
    let store: ReviewsStore
    let github: FakeGitHub
    let repos: RepoStore
    let setup: RepoSetup
    let deps = FakeActionDeps()
    let answer: PollAnswer
    let pr: PRKey
    private(set) var rounds: ReviewRounds
    private let config: ReviewsConfig

    init(
        config: ReviewsConfig = ReviewsConfig(), clock: any Clock<Duration> = GapClock(),
        threads: [String] = ["PRRT_1"], comments: [WritesData.Comment] = [],
        decisions: [WritesData.Decision] = [], text: String = ApplyFixture.lines
    ) async throws {
        self.config = config
        repo = try await PushTestRepo.make(files: ["b.txt": text])
        let layout = repo.repo.layout
        repoGit = RepoGit(
            path: testGit, environment: repo.repo.env, layout: layout,
            identity: GitTestRepo.identity, localRemotesForTestHome: true, runner: git)
        pr = repo.pr
        store = try await ReviewsStore.open(
            layout: layout, log: Recorder<StoreEvent>(), steps: .unflushed)
        let address = repo.address
        repos = RepoStore(
            layout: layout, git: repoGit, cloneAddress: { _ in address }, clock: ManualClock(),
            log: Recorder<ReviewsLogEvent>())
        github = WritesData.github(
            head: repo.head, threads: threads.map { WritesData.thread($0) }, comments: comments,
            decisions: decisions)
        setup = RepoSetup(
            repos: repos, store: store, ptys: nil,
            home: URL(filePath: repo.repo.root, directoryHint: .isDirectory), notify: { _ in },
            now: { Rows.now })
        answer = Rows.answer(mine: [try Rows.pull("Owner-A/Repo-A#7", author: Rows.viewer)])
        rounds = Self.rounds(
            store: store, github: github, repos: repos, setup: setup, deps: deps,
            root: repo.repo.root, config: config, answer: answer, clock: clock)
    }

    private static func rounds(
        store: ReviewsStore, github: FakeGitHub, repos: RepoStore, setup: RepoSetup,
        deps: FakeActionDeps, root: String, config: ReviewsConfig, answer: PollAnswer,
        clock: any Clock<Duration>
    ) -> ReviewRounds {
        let sessions = PRSessions(
            store: store, registry: deps.registry, actions: deps.makeActions(),
            claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now }, testPrefix: true)
        let rounds = ReviewRounds(
            store: store, github: GitHubClient(access: github), repos: repos, setup: setup,
            sessions: sessions,
            skills: URL(filePath: root + "/skills", directoryHint: .isDirectory),
            userHome: URL(filePath: root, directoryHint: .isDirectory), config: config,
            now: { Rows.now }, clock: clock)
        rounds.answer = { answer }
        return rounds
    }

    // A quit and a new start of Bifrost on the same state and the same clone.
    func restart() async {
        rounds.stop()
        await rounds.waitForEnd()
        rounds = Self.rounds(
            store: store, github: github, repos: repos, setup: setup, deps: deps,
            root: repo.repo.root, config: config, answer: answer, clock: GapClock())
    }

    func end() async {
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
        repo.remove()
    }

    // A held change of the files, written in the worktree, made the way a round makes it.
    func held(_ owner: String, _ files: [String: String], message: String = "fix: line five")
        async throws -> HeldChange
    {
        for (path, text) in files { try repo.repo.write(path, text, in: repo.repo.worktree) }
        let plan = HeldPlan(
            owner: try ReviewData.node(owner), message: message, paths: files.keys.sorted())
        let made = await HeldChanges(git: repoGit).snapshot([plan], head: repo.head, pr: pr)
        return try #require(made[plan.owner]).get()
    }

    // The question of the item, asked the given minutes ago about comments read two hours ago.
    func ask(_ id: String, _ ask: Ask, minutes: Double = -30) async throws {
        let question = Question(
            text: "Make the job read-only.", ask: ask, line: "It's accurate.",
            place: "src/a.swift line 12", at: Rows.at(minutes), seenUntil: Rows.at(-120))
        let (pr, item) = (pr, try ReviewData.node(id))
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.questions[item] = question
            state.prs[pr] = prState
        }
    }

    // A fake board for the ticket edits, which the rounds use from now on.
    func board() -> FakeTicketBoard {
        let board = FakeTicketBoard()
        rounds.board = board
        return board
    }

    func apply(_ ids: [String], asking: [String]? = nil) async throws -> [NodeID: ApplyEnd] {
        await rounds.applyProposals(pr, items: try ids.map(ReviewData.node), asking: asking)
    }

    // One for each place that shows the proposals, as the app joins them to the rounds.
    func flow() -> ProposalsFlow {
        let (rounds, pr) = (rounds, pr)
        return ProposalsFlow(
            pr: pr, store: store,
            links: ProposalsLinks(
                apply: { await rounds.applyProposals(pr, items: $0, asking: $1) },
                rework: { await rounds.rework(pr, item: $0, notes: $1) },
                redoTicket: { await rounds.redoTicket(pr, item: $0) },
                answer: { await rounds.answerQuestions(pr, $0) }, answerCI: { _ in false },
                ciQuestion: { nil }, applying: { rounds.applying(pr) },
                lacksWorkflowScope: { false }, board: { .none }, patch: { _ in .missing }))
    }

    // The latest decisions on GitHub from now on, by login.
    func decide(_ decisions: KeyValuePairs<String, String>) {
        github.answers[RequestQueries.contextName] = .success(
            WritesData.context(
                head: repo.head, decisions: decisions.map { .init(login: $0.key, state: $0.value) }
            ))
    }

    // The people of each request for another review that went to GitHub.
    var asked: [[String]] {
        written.compactMap { write in
            guard case .requestReviews(_, let users) = write else { return nil }
            return users.map(\.text)
        }
    }

    // The conversation is resolved on GitHub once the Apply has resolved it.
    func resolvesOnGitHub(then: @escaping @MainActor () -> Void = {}) {
        github.onWrite = { [unowned self] write in
            guard case .resolveThread = write else { return }
            conversations(["PRRT_1": true])
            then()
        }
    }

    var state: PRState? { store.state.prs[pr] }

    func question(_ id: String) throws -> Question? {
        state?.questions[try ReviewData.node(id)]
    }

    var written: [GitHubWrite] {
        github.calls.compactMap { if case .write(let write) = $0 { write } else { nil } }
    }

    // The head of feat on GitHub (the source).
    func branch() async throws -> CommitID { try await repo.branch() }

    // The commit of the clone is on feat, as a push that a quit cut off can leave it.
    func arrive(_ commit: CommitID) async throws {
        try await repo.repo.setup(
            ["push", "-q", repo.repo.source, "\(commit.hex):refs/heads/feat"], in: clone)
    }

    // Someone else's commit on feat. The result is the new head.
    func move(_ files: [String: String?]) async throws -> CommitID {
        try await repo.commit(on: "feat", files)
    }

    // Someone else's commit of the file on feat right before the fetch that comes number fetches
    // from now. heads gets the new head.
    func move(atFetch number: Int, _ path: String, _ text: String, heads: Recorder<CommitID>) {
        let (source, env) = (repo.repo.source, repo.repo.env)
        git.beforeFetch(number) {
            if let head = try? await PushTestRepo.moveBranch(path, text, source: source, env: env) {
                heads.record(head)
            }
        }
    }

    // An applying outbox of the held change for the item, kept with its push still to go, as an
    // Apply that stopped before its push leaves it. push: another state of the push.
    func keep(
        _ held: HeldChange, for id: String, stopped: Bool, push: OutboxPost = Posts.push()
    ) async throws {
        let item = try ReviewData.node(id)
        let outbox = Outbox(
            headSHA: held.base, mergeBase: held.base, startedAt: Rows.at(-5),
            seen: [item: Rows.at(-120)],
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .done,
                    write: .commit(paths: held.paths, message: held.message, commit: held.commit)),
                push, try Posts.reply(id, nil), try Posts.resolve(id), Posts.rerequest(),
            ], applying: true, stopped: stopped)
        let pr = pr
        await store.update { state in
            state.prs[pr]?.outbox = outbox
            if stopped { state.prs[pr]?.lastError = "GitHub stopped after 0 of 3 updates." }
        }
    }

    // The patch of the change as the card reads it.
    func patch(_ change: HeldChange) async throws -> String {
        guard case .text(let text) = await HeldChanges(git: repoGit).patch(change, pr: pr) else {
            throw PatchMissing()
        }
        return text
    }

    // The patch of the paths from base to commit, as a card would show that change.
    func patch(of change: HeldChange, from base: CommitID, to commit: CommitID) async throws
        -> String
    {
        var pushed = change
        (pushed.base, pushed.commit) = (base, commit)
        return try await patch(pushed)
    }

    func parent(_ commit: CommitID) async throws -> CommitID {
        try #require(CommitID(try await repo.output(["rev-parse", "\(commit.hex)^"], in: clone)))
    }

    // The message of a commit of the clone, with no white space at its ends.
    func message(_ commit: CommitID) async throws -> String {
        try await repo.output(["log", "-1", "--format=%B", commit.hex], in: clone)
    }

    // Every held ref of the clone, by name.
    func refs() async throws -> [String] {
        let listed = try await repo.output(
            ["for-each-ref", "--format=%(refname)", "refs/bifrost/held/"], in: clone)
        return listed.split(separator: "\n").map(String.init).sorted()
    }

    var clone: String { repo.repo.clone }

    // Two held changes of b.txt, line five and the given text, as a draft has them.
    func twoFixes(_ second: String) async throws -> [DraftFix] {
        let first = try await held("PRRT_1", ["b.txt": Self.lineFive])
        let other = try await held("PRRT_2", ["b.txt": second], message: "fix: another line")
        try await ask("PRRT_1", .change(first))
        try await ask("PRRT_2", .change(other), minutes: -20)
        return [first, other].map { DraftFix(id: $0.owner, commit: $0.commit) }
    }

    // GitHub gives each conversation as resolved or not.
    func conversations(_ resolved: [String: Bool]) {
        github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads(
                resolved.sorted { $0.key < $1.key }
                    .map { WritesData.thread($0.key, resolved: $0.value) }))
    }

    // GitHub gives the PR as open, for the read right before a push.
    func opens() {
        github.answers[HeadQueries.name] = .success(
            ReviewData.json([
                "data": [
                    "repository": [
                        "pullRequest": [
                            "state": "OPEN", "author": ["login": .string(Rows.viewer)],
                            "repository": ["defaultBranchRef": ["name": "main"]],
                            "mergeable": "MERGEABLE", "baseRefOid": .string(repo.head.hex),
                            "baseRefName": "main", "headRefName": "feat",
                            "headRefOid": .string(repo.head.hex), "isCrossRepository": false,
                            "commits": ["nodes": []],
                        ]
                    ]
                ]
            ]))
    }

    // What the window's own read of the PR brings into the clone.
    func fetch() async throws {
        _ = try await repo.repo.setup(["fetch", "-q", repo.repo.source, "feat"], in: clone)
    }

    func refusal(of push: SentPush, checked: Set<NodeID> = []) async -> String? {
        await rounds.refusal(of: push, on: pr, checked: checked, shown: [:])
    }

    struct PatchMissing: Error {}
}

@MainActor
@Suite("apply and resolve", .serialized, .testTimeLimit, .tags(.realProcess))
struct ProposalApplyTests {
    // The pushed commit is the held commit itself, so its patch is the one the card showed. The
    // thread gets "Fixed by" and the resolve, the question goes, the item is handled, and the
    // held ref goes with it.
    @Test func thePushedCommitIsTheHeldChange() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let seen = try await f.patch(held)
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: held.commit)])
        let remote = try await f.branch()
        #expect(remote == held.commit)
        #expect(HeldPatch.same(seen, try await f.patch(of: held, from: held.base, to: remote)))
        #expect(
            f.written == [
                .replyToThread(thread: item, body: "Fixed by \(held.commit.short)"),
                .resolveThread(item),
            ])
        let state = try #require(f.state)
        #expect(state.questions.isEmpty && state.outbox == nil && state.held.isEmpty)
        #expect(state.handled[item] == Handled(at: Rows.now, lastReplyAt: Rows.at(-120)))
        #expect(try await f.refs().isEmpty)
        #expect(f.rounds.applying(f.pr).isEmpty && f.rounds.applies.isEmpty)
        await f.end()
    }

    // Someone else's commit changes c.txt first: the change is rebuilt on it, the patch is still
    // the one the card showed, and "Fixed by" names the rebuilt commit.
    @Test func aMovedHeadRebuildsAndPushesTheSamePatch() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let seen = try await f.patch(held)
        let moved = try await f.move(["c.txt": "three\n"])
        let item = try ReviewData.node("PRRT_1")
        let ends = try await f.apply(["PRRT_1"])
        let pushed = try await f.branch()
        #expect(ends == [item: .done(pushed: pushed)])
        #expect(pushed != held.commit && pushed != moved)
        #expect(try await f.parent(pushed) == moved)
        #expect(HeldPatch.same(seen, try await f.patch(of: held, from: moved, to: pushed)))
        #expect(f.written.first == .replyToThread(thread: item, body: "Fixed by \(pushed.short)"))
        #expect(f.git.pushes.count == 1)
        #expect(try await f.refs().isEmpty)
        await f.end()
    }

    // Someone else's commit adds a space to a context line of the hunk: it merges cleanly, but
    // the user never saw that context, so the change goes out of date and nothing goes.
    @Test func aDifferentPatchGoesOutOfDateAndPushesNothing() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let context = ApplyFixture.lines.replacingOccurrences(of: "line 2\n", with: "line 2 \n")
        let moved = try await f.move(["b.txt": context])
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .outOfDate])
        #expect(try await f.branch() == moved)
        #expect(f.written.isEmpty && f.git.pushes.isEmpty)
        #expect(try f.question("PRRT_1")?.outOfDate == true)
        #expect(f.state?.outbox == nil && f.state?.held.isEmpty == true)
        await f.end()
    }

    // A workflow change with no workflow scope on the login: Apply reads the scopes once more,
    // and when they still lack it, it stops before any read or git. The card keeps its change,
    // and the row's tip says what to run.
    @Test func applyStaysOffWithoutTheWorkflowScope() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held(
            "PRRT_1", [ApplyFixture.workflow: "on: push\n"], message: "ci: run on push")
        try await f.ask("PRRT_1", .change(held))
        let reads = Recorder<Bool>()
        f.rounds.lacksWorkflowScope = { true }
        f.rounds.readScopes = { reads.record(true) }
        let runs = f.git.all.count
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .noWorkflowScope])
        #expect(reads.values.count == 1)
        #expect(f.git.all.count == runs && f.github.calls.isEmpty)
        #expect(try await f.branch() == f.repo.head)
        #expect(try f.question("PRRT_1") != nil && f.question("PRRT_1")?.outOfDate == false)
        #expect(f.store.state.prs[f.pr]?.lastError == ProposalTexts.noWorkflowScope)
        await f.end()
    }

    // A push that GitHub refuses for the workflow scope (a hook that says so, as GitHub does) ends
    // the Apply the same way: nothing is posted, the card keeps its change and the row's tip says
    // what to run.
    @Test func aPushRefusedForTheWorkflowScopeEndsTheApply() async throws {
        let f = try await ApplyFixture()
        let hook = f.repo.repo.source + "/.git/hooks/pre-receive"
        try FileManager.default.createDirectory(
            atPath: (hook as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'without workflow scope' >&2\nexit 1\n".write(
            toFile: hook, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        let held = try await f.held(
            "PRRT_1", [ApplyFixture.workflow: "on: push\n"], message: "ci: run on push")
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .noWorkflowScope])
        #expect(f.store.state.prs[f.pr]?.lastError == ProposalTexts.noWorkflowScope)
        #expect(try f.question("PRRT_1")?.ask == .change(held))
        #expect(f.written.isEmpty)
        #expect(try await f.branch() == f.repo.head)
        await f.end()
    }

    // The scopes the card went by can be old: when the read Apply makes finds the workflow scope,
    // the change goes, and the row's scope reason clears.
    @Test func aWorkflowChangeGoesWhenTheScopesReadAgainHaveIt() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held(
            "PRRT_1", [ApplyFixture.workflow: "on: push\n"], message: "ci: run on push")
        try await f.ask("PRRT_1", .change(held))
        let pr = f.pr
        await f.store.update { $0.prs[pr]?.lastError = ProposalTexts.noWorkflowScope }
        let reads = Recorder<Bool>()
        f.rounds.lacksWorkflowScope = { reads.values.isEmpty }
        f.rounds.readScopes = { reads.record(true) }
        let ends = try await f.apply(["PRRT_1"])
        let pushed = try await f.branch()
        #expect(ends == [try ReviewData.node("PRRT_1"): .done(pushed: pushed)])
        #expect(reads.values.count == 1 && pushed != f.repo.head)
        #expect(f.store.state.prs[pr]?.lastError == nil)
        await f.end()
    }

    // A held workflow change meets a branch that moved: it's rebuilt with the held rule and goes
    // as a fast-forward, never through the merge of a fix, whose check would refuse the workflow.
    @Test func aWorkflowChangeOnAMovedHeadIsPushedAsAHeldCommit() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held(
            "PRRT_1", [ApplyFixture.workflow: "on: push\n"], message: "ci: run on push")
        try await f.ask("PRRT_1", .change(held))
        let moved = try await f.move(["c.txt": "three\n"])
        let ends = try await f.apply(["PRRT_1"])
        let pushed = try await f.branch()
        #expect(ends == [try ReviewData.node("PRRT_1"): .done(pushed: pushed)])
        #expect(try await f.parent(pushed) == moved)
        let changed = try await f.repo.output(
            ["diff", "--name-only", moved.hex, pushed.hex], in: f.clone)
        #expect(changed == ApplyFixture.workflow)
        await f.end()
    }

    // With signed commits, the held change goes through one signed commit that expects the base
    // and holds only the held paths, not another file of the worktree, and "Fixed by" names the
    // commit GitHub made.
    @Test func aSignedApplyGoesThroughOneSignedCommit() async throws {
        let f = try await ApplyFixture(config: ReviewsConfig(signedCommits: true))
        SignedPusherTests.playGitHub(f.github, f.repo)
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try f.repo.repo.write("a.txt", "not held\n", in: f.repo.repo.worktree)
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        let ends = try await f.apply(["PRRT_1"])
        let made = try await f.branch()
        #expect(ends == [item: .done(pushed: made)])
        #expect(made != held.commit && f.git.pushes.isEmpty)
        let signed = f.written.compactMap { write -> SignedCommit? in
            if case .createSignedCommit(let commit) = write { commit } else { nil }
        }
        #expect(signed.count == 1)
        #expect(signed.first?.expectedHead == held.base)
        #expect(
            signed.first?.changes
                == [FileChange(path: "b.txt", contents: Data(ApplyFixture.lineFive.utf8))])
        let reply = GitHubWrite.replyToThread(thread: item, body: "Fixed by \(made.short)")
        #expect(f.written.dropFirst().first == reply)
        await f.end()
    }

    // A held reply posts the session's text with each mention broken, then resolves, and nothing
    // is pushed.
    @Test func aHeldReplyPostsTheSessionsReplyAndResolves() async throws {
        let f = try await ApplyFixture()
        try await f.ask("PRRT_1", .reply("Thanks @user-b, it's on purpose."))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(
            f.written == [
                .replyToThread(thread: item, body: "Thanks @\u{200B}user-b, it's on purpose."),
                .resolveThread(item),
            ])
        #expect(f.git.pushes.isEmpty)
        #expect(f.state?.questions.isEmpty == true && f.state?.handled[item] != nil)
        await f.end()
    }

    // A held change stored before Bifrost took AI credit out of what a session writes goes
    // without it: the pushed commit is the same change on the same base with the message Bifrost
    // commits now, which with "Add an AI co-author line to commits" on carries Bifrost's own
    // trailer instead (docs/behaviour/reviews.md, "AI credit").
    @Test(arguments: [false, true])
    func aStoredChangeWithAICreditGoesWithoutIt(_ on: Bool) async throws {
        let f = try await ApplyFixture(config: ReviewsConfig(aiCoAuthor: on))
        let credit =
            "\n\n\u{1F916} Generated with Claude Code"
            + "\n\nCo-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>"
        let held = try await f.held(
            "PRRT_1", ["b.txt": ApplyFixture.lineFive], message: "fix: line five" + credit)
        try await f.ask("PRRT_1", .change(held))
        let seen = try await f.patch(held)
        let item = try ReviewData.node("PRRT_1")
        let ends = try await f.apply(["PRRT_1"])
        let remote = try await f.branch()
        #expect(remote != held.commit && ends == [item: .done(pushed: remote)])
        #expect(try await f.parent(remote) == held.base)
        #expect(HeldPatch.same(seen, try await f.patch(of: held, from: held.base, to: remote)))
        let trailer = on ? "\n\n" + CoAuthor(.standard).trailer : ""
        #expect(try await f.message(remote) == "fix: line five" + trailer)
        #expect(f.written.first == .replyToThread(thread: item, body: "Fixed by \(remote.short)"))
        await f.end()
    }

    // A held reply and a ticket edit stored with AI credit post and write without it.
    @Test func aStoredReplyAndTicketWithAICreditGoWithoutIt() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let board = f.board()
        let generated = "\n\n\u{1F916} Generated with [Claude Code](https://claude.com/claude-code)"
        try await f.ask("PRRT_1", .reply("It's on purpose." + generated))
        var ticket = ApplyFixture.ticket
        ticket.reply += generated
        ticket.texts?.new += generated
        try await f.ask("PRRT_2", .ticket(ticket))
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let ends = try await f.apply(["PRRT_1", "PRRT_2"])
        #expect(ends == [one: .done(pushed: nil), two: .done(pushed: nil)])
        #expect(board.calls == [ApplyFixture.ticketApply])
        #expect(
            f.written == [
                .replyToThread(thread: one, body: "It's on purpose."), .resolveThread(one),
                .replyToThread(thread: two, body: ApplyFixture.ticket.reply),
                .resolveThread(two),
            ])
        await f.end()
    }

    // A held reply to a top-level comment goes as a PR comment that quotes the request first.
    @Test func aTopLevelCommentGetsAPRCommentWithTheQuote() async throws {
        let request = WritesData.Comment(
            id: "IC_1", login: "user-b", body: "Please @user-c check this.\nAnd that.",
            at: Rows.at(-120))
        let f = try await ApplyFixture(threads: [], comments: [request])
        try await f.ask("IC_1", .reply("It stays as it is."))
        let item = try ReviewData.node("IC_1")
        #expect(try await f.apply(["IC_1"]) == [item: .done(pushed: nil)])
        let node = try #require(NodeID(WritesData.prNode))
        #expect(
            f.written == [
                .addPRComment(
                    pr: node,
                    body: "> Please @\u{200B}user-c check this.\n> And that.\n\nIt stays as it is.")
            ])
        #expect(f.state?.questions.isEmpty == true && f.state?.handled[item] != nil)
        await f.end()
    }

    // Two items share one held change: one Apply pushes it once and replies to and resolves both.
    @Test func aSharedChangeResolvesBothItems() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        f.github.queued["addPullRequestReviewThreadReply"] = [
            .success(WritesData.replied("PRRC_A")), .success(WritesData.replied("PRRC_B")),
        ]
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held), minutes: -30)
        try await f.ask("PRRT_2", .change(held), minutes: -20)
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let ends = try await f.apply(["PRRT_1"])
        #expect(ends == [one: .done(pushed: held.commit), two: .done(pushed: held.commit)])
        let body = "Fixed by \(held.commit.short)"
        #expect(
            f.written == [
                .replyToThread(thread: one, body: body), .resolveThread(one),
                .replyToThread(thread: two, body: body), .resolveThread(two),
            ])
        #expect(f.git.pushes.count == 1)
        let state = try #require(f.state)
        #expect(state.questions.isEmpty && state.handled[one] != nil && state.handled[two] != nil)
        await f.end()
    }

    // Another session resolved the conversation after the last poll. Nothing is pushed or sent for
    // a change, a reply or a ticket edit, the board isn't asked, and the card is kept, quiet.
    @Test func aConversationResolvedSinceThePollGetsNothing() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2", "PRRT_3"])
        let board = f.board()
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads(
                ["PRRT_1", "PRRT_2", "PRRT_3"].map { WritesData.thread($0, resolved: true) }))
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.ask("PRRT_2", .reply("It stays."))
        try await f.ask("PRRT_3", .ticket(ApplyFixture.ticket))
        for id in ["PRRT_1", "PRRT_2", "PRRT_3"] {
            let end = try await f.apply([id])[try ReviewData.node(id)]
            #expect(end == .failed("This conversation is already resolved, so nothing was sent."))
            #expect(try f.question(id)?.thread == .resolved)
        }
        #expect(f.written.isEmpty && f.git.pushes.isEmpty && board.calls.isEmpty)
        #expect(try await f.branch() == f.repo.head)
        #expect(f.state?.outbox == nil && f.state?.handled.isEmpty == true)
        await f.end()
    }

    // The comment was deleted on GitHub, so there's nothing to answer and nothing goes.
    @Test func aCommentThatIsGoneGetsNothing() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_9"])
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let end = try await f.apply(["PRRT_1"])[try ReviewData.node("PRRT_1")]
        #expect(end == .failed("This comment isn't on GitHub any more, so nothing was sent."))
        #expect(f.written.isEmpty && f.git.pushes.isEmpty)
        #expect(try f.question("PRRT_1")?.thread == nil && f.question("PRRT_1") != nil)
        await f.end()
    }

    // One of the two conversations of a shared change is resolved, or its comment was deleted: the
    // change goes, only the open one gets its reply, and both proposals are done.
    @Test(arguments: [false, true])
    func aSharedChangeAnswersOnlyTheOpenConversation(_ deleted: Bool) async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads(
                (deleted ? [] : [WritesData.thread("PRRT_1", resolved: true)])
                    + [WritesData.thread("PRRT_2")]))
        f.github.answers["resolveReviewThread"] = .success(WritesData.resolved("PRRT_2"))
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held), minutes: -30)
        try await f.ask("PRRT_2", .change(held), minutes: -20)
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let end = ApplyEnd.done(pushed: held.commit, unanswered: [one])
        #expect(try await f.apply(["PRRT_2"]) == [one: end, two: end])
        #expect(
            f.written == [
                .replyToThread(thread: two, body: "Fixed by \(held.commit.short)"),
                .resolveThread(two),
            ])
        #expect(try await f.branch() == held.commit)
        let state = try #require(f.state)
        #expect(state.questions.isEmpty && state.handled[two] != nil)
        #expect(deleted || state.handled[one] != nil)
        await f.end()
    }

    // Somebody resolves the conversation while the push runs: the change is there, and no reply
    // goes into a finished conversation.
    @Test func aConversationResolvedDuringThePushGetsNoReply() async throws {
        let f = try await ApplyFixture()
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(resolved: true))
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        #expect(
            try await f.apply(["PRRT_1"])
                == [item: .done(pushed: held.commit, unanswered: [item])])
        #expect(f.written.isEmpty && f.state?.questions.isEmpty == true)
        #expect(try await f.branch() == held.commit)
        await f.end()
    }

    // A quit cut the Apply off right after its push, and somebody resolved the conversation before
    // the next start. The push is recorded and not repeated, and no reply goes.
    @Test func aCutOffApplyDoesNotReplyOnceTheConversationIsResolved() async throws {
        let manual = ManualClock()
        let f = try await ApplyFixture(clock: manual)
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        let run = Task { await f.rounds.applyProposals(f.pr, items: [item]) }
        await waitUntil { manual.sleeperCount == 1 }
        f.rounds.stop()
        _ = await ended(run)
        await f.rounds.waitForEnd()
        #expect(try await f.branch() == held.commit && f.written.isEmpty)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", resolved: true)]))
        await f.restart()
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        #expect(f.written.isEmpty && f.git.pushes.count == 1)
        let state = try #require(f.state)
        #expect(state.outbox == nil && state.questions.isEmpty && state.handled[item] != nil)
        await f.end()
    }

    // The same with the push still to go, or cut off before it got there. Nothing goes, whether
    // Bifrost goes on by itself, by Try again or by the card, and the card is kept, quiet.
    @Test(arguments: ["poll", "try again", "card"], [PostState.todo, .sending])
    func aCutOffApplyDoesNotPushOnceTheConversationIsResolved(
        _ how: String, _ push: PostState
    ) async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(
            held, for: "PRRT_1", stopped: how != "poll", push: Posts.push(push))
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", resolved: true)]))
        switch how {
        case "poll": f.rounds.afterPoll(f.answer)
        case "try again": await f.rounds.tryAgain(f.pr)
        default:
            let end = try await f.apply(["PRRT_1"])[try ReviewData.node("PRRT_1")]
            #expect(end == .failed(RoundFailure.alreadyResolved.message(for: .request)))
        }
        if how != "card" { _ = await ended(try #require(f.rounds.applies[f.pr])) }
        #expect(f.written.isEmpty && f.git.pushes.isEmpty && f.state?.outbox == nil)
        #expect(try await f.branch() == f.repo.head)
        #expect(try f.question("PRRT_1")?.isQuiet == true && f.state?.lastError == nil)
        #expect(try await f.refs().count == 1)
        await f.end()
    }

    // Clear on a quiet card also ends its Apply that stopped or was cut off, before its push or in
    // it. Try again, a poll and a restart send nothing afterwards, also when the conversation opens
    // again. The other card of the change keeps its proposal, and a click there is a new Apply.
    @Test(arguments: [PostState.todo, .sending])
    func clearEndsTheCardsApplyForGood(_ push: PostState) async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.ask("PRRT_2", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: true, push: Posts.push(push))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        await f.store.update { $0.prs[pr]?.questions[item]?.thread = .resolved }
        #expect(await f.rounds.answerQuestions(pr, [item: .handleMyself]))
        #expect(try f.question("PRRT_1") == nil && f.question("PRRT_2") != nil)
        #expect(f.state?.outbox == nil && f.state?.lastError == nil)
        #expect(!f.rounds.tryApplyAgain(pr))
        await f.restart()
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.applies[pr] == nil)
        #expect(f.git.pushes.isEmpty && f.written.isEmpty)
        #expect(try await f.branch() == f.repo.head)
        #expect(try await f.refs().count == 1)

        let other = try ReviewData.node("PRRT_2")
        #expect(try await f.apply(["PRRT_2"]) == [other: .done(pushed: held.commit)])
        #expect(
            f.written == [
                .replyToThread(thread: other, body: "Fixed by \(held.commit.short)"),
                .resolveThread(other),
            ])
        await f.end()
    }

    // GitHub's answer doesn't say whether the conversation is resolved, leaves a part out, or
    // doesn't come. A click on what may be old isn't enough: nothing is pushed or sent and the card
    // keeps what it had. Once a whole answer comes, the next click goes.
    @Test(arguments: ["unsaid", "failed"] + WritesData.Lacking.allCases.map(\.rawValue))
    func aConversationThatCantBeCheckedHoldsTheApply(_ how: String) async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let before = try f.question("PRRT_1")
        let item = try ReviewData.node("PRRT_1")
        let lacking = WritesData.Lacking(rawValue: how)
        f.github.answers[RequestQueries.threadsName] =
            how == "failed"
            ? .failure(.timedOut)
            : .success(
                WritesData.threads(
                    [WritesData.thread("PRRT_1", resolved: lacking == nil ? nil : false)],
                    lacking: lacking))
        let end = try #require(try await f.apply(["PRRT_1"])[item])
        let failure: RoundFailure =
            switch how {
            case "unsaid": .notChecked
            case "failed": .readFailed(.timedOut)
            default: .readFailed(.badAnswer)
            }
        #expect(end == .failed(failure.message(for: .request)))
        #expect(f.written.isEmpty && f.git.pushes.isEmpty && f.state?.outbox == nil)
        #expect(try f.question("PRRT_1") == before)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1")]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: held.commit)])
        #expect(f.written.count == 2)
        await f.end()
    }

    // The change is on GitHub, and then the small read before the reply doesn't say how the
    // conversation is. The reply and the resolve wait for a click, also over a restart, and then
    // each goes once.
    @Test(arguments: [false, true])
    func aReplyWaitsWhileItsConversationCantBeChecked(_ restarts: Bool) async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        let reason = RoundFailure.notChecked.message(for: .request)
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(resolved: nil))
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(reason)])
        #expect(try await f.branch() == held.commit && f.written.isEmpty)
        #expect(f.state?.outbox?.stopped == true && f.state?.lastError == reason)
        #expect(try f.question("PRRT_1") != nil)
        f.github.answers[RequestQueries.stateName] = nil
        if restarts { await f.restart() }
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.applies[f.pr] == nil && f.written.isEmpty)
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: held.commit)])
        #expect(
            f.written == [
                .replyToThread(thread: item, body: "Fixed by \(held.commit.short)"),
                .resolveThread(item),
            ])
        #expect(f.git.pushes.count == 1 && f.state?.outbox == nil)
        await f.end()
    }

    // The conversation can't be checked between the reply and the resolve: it stays open until a
    // click, and the reply isn't sent twice.
    @Test func aResolveWaitsWhileItsConversationCantBeChecked() async throws {
        let f = try await ApplyFixture()
        try await f.ask("PRRT_1", .reply("It stays."))
        let item = try ReviewData.node("PRRT_1")
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(resolved: nil))
        let reason = RoundFailure.notChecked.message(for: .request)
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(reason)])
        let reply = GitHubWrite.replyToThread(thread: item, body: "It stays.")
        #expect(f.written == [reply] && f.state?.outbox?.stopped == true)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", resolved: nil)]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(reason)])
        #expect(f.written == [reply] && f.state?.outbox?.stopped == true)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1")]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(f.written == [reply, .resolveThread(item)])
        await f.end()
    }

    private static let question = WritesData.Comment(
        id: "PRRC_Q", login: "user-b", body: "\nWhat about the old rows?\nThey matter.",
        at: Rows.at(-10))
    private static let newComment =
        "user-b has commented here since this was written: “What about the old rows?” Check it "
        + "still fits, then try again."

    // Somebody asked something after the round read the conversation. The first Apply shows it and
    // sends nothing, whether the first read has it or only the one right before the writes. The
    // next one is a choice by somebody who saw it, so both go.
    @Test(arguments: [false, true])
    func aNewCommentShowsBeforeTheReplyGoes(_ late: Bool) async throws {
        let f = try await ApplyFixture()
        try await f.ask("PRRT_1", .reply("It stays."))
        let item = try ReviewData.node("PRRT_1")
        if late {
            f.github.queued[RequestQueries.threadsName] = [
                .success(WritesData.threads([WritesData.thread("PRRT_1")]))
            ]
        }
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [Self.question])]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(Self.newComment)])
        #expect(f.written.isEmpty && f.state?.outbox == nil && f.state?.lastError == nil)
        #expect(try f.question("PRRT_1")?.ask == .reply("It stays."))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(
            f.written == [.replyToThread(thread: item, body: "It stays."), .resolveThread(item)])
        #expect(f.state?.questions.isEmpty == true && f.state?.held.isEmpty == true)
        await f.end()
    }

    // The question comes between the reply and the resolve, before or after Bifrost's own reply in
    // the conversation. It isn't resolved under it. Bifrost's reply alone isn't new.
    @Test(arguments: ["before", "after", "none"])
    func aNewCommentKeepsTheConversationOpen(_ place: String) async throws {
        let f = try await ApplyFixture()
        try await f.ask("PRRT_1", .reply("It stays."))
        let item = try ReviewData.node("PRRT_1")
        let newest =
            switch place {
            case "before": ["PRRC_Q", "PRRC_R1"]
            case "after": ["PRRC_R1", "PRRC_Q"]
            default: ["PRRT_1c", "PRRC_R1"]
            }
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(newest: newest))
        let isOpen = place != "none"
        #expect(
            try await f.apply(["PRRT_1"])
                == [item: .done(pushed: nil, leftOpen: isOpen ? [item] : [])])
        let reply = GitHubWrite.replyToThread(thread: item, body: "It stays.")
        #expect(f.written == (isOpen ? [reply] : [reply, .resolveThread(item)]))
        #expect(f.state?.held == (isOpen ? [item] : []))
        await f.end()
    }

    // A quit cut the Apply off before its push, and somebody asked something before the next start.
    // It doesn't go on by itself: the card comes back, the Event log says why without a word of the
    // question or who asked, and the first click shows it.
    @Test func aCutOffApplyWaitsWhenSomebodyAskedSomething() async throws {
        let f = try await ApplyFixture()
        let (lines, log) = (Recorder<String>(), TestLog())
        f.rounds.eventLine = { lines.record($0) }
        f.rounds.log = log.writer
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: false)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [Self.question])]))
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        #expect(f.written.isEmpty && f.git.pushes.isEmpty && f.state?.outbox == nil)
        let record = try #require(log.records.first)
        #expect(record.text == "Bifrost didn't go on with what you applied on \(f.pr.text).")
        #expect(record.why == "Somebody has written in the conversation since.")
        #expect(log.records.count == 1 && lines.values.isEmpty)
        var kept = log.log
        let saved = String(decoding: try JSONEncoder().encode(kept.saved(at: 1)), as: UTF8.self)
        #expect(saved.contains("Somebody has written"))
        #expect(!saved.contains("user-b") && !saved.contains("old rows"))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(Self.newComment)])
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: held.commit)])
        #expect(try await f.branch() == held.commit && f.written.count == 2)
        await f.end()
    }

    // Another session resolved the conversation and somebody opened it again. The card says so, and
    // a click on it goes the whole way.
    @Test func aReopenedConversationTakesAnApplyAgain() async throws {
        let f = try await ApplyFixture()
        try await f.ask("PRRT_1", .reply("It stays."))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", resolved: true)]))
        _ = try await f.apply(["PRRT_1"])
        #expect(try f.question("PRRT_1")?.isQuiet == true && f.written.isEmpty)
        let open = try await RequestQueries.full(
            pr, client: GitHubClient(access: WritesData.github(
                head: f.repo.head, threads: [WritesData.thread("PRRT_1")]))
        ).prThreads
        await f.store.update { $0.prs[pr]?.hear(open) }
        #expect(try f.question("PRRT_1")?.thread == .reopened)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1")]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(f.written.count == 2 && f.state?.questions.isEmpty == true)
        await f.end()
    }

    // The user answered on GitHub after the round read the conversation. The first Apply says so
    // and sends nothing, and the next one is their choice, so it goes.
    @Test func anAnswerOfTheUsersOwnStopsTheFirstApplyOnly() async throws {
        let f = try await ApplyFixture()
        let mine = WritesData.Comment(
            id: "PRRC_M", login: WritesData.viewer, body: "Leave it.", at: Rows.at(-60))
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [mine])]))
        try await f.ask("PRRT_1", .reply("It stays."))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(ProposalTexts.youReplied)])
        #expect(f.written.isEmpty && f.state?.outbox == nil)
        #expect(try f.question("PRRT_1")?.thread == nil)
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(f.written.count == 2)
        await f.end()
    }

    // The card has said "You've replied here", and the branch moves under the push of the next
    // click. The user knows by then, so the change is rebuilt and goes with that one click.
    @Test func aCardThatSaidYouRepliedDoesntSayItTwice() async throws {
        let f = try await ApplyFixture()
        let mine = WritesData.Comment(
            id: "PRRC_M", login: WritesData.viewer, body: "Leave it.", at: Rows.at(-60))
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [mine])]))
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(ProposalTexts.youReplied)])
        let heads = Recorder<CommitID>()
        f.move(atFetch: 2, "c.txt", "three\n", heads: heads)
        let end = try await f.apply(["PRRT_1"])
        let pushed = try await f.branch()
        #expect(end == [item: .done(pushed: pushed)] && pushed != heads.values.first)
        #expect(heads.values.count == 1 && f.written.count == 2)
        await f.end()
    }

    // A quit cut a reply off before it went, and the user answered on GitHub themselves. It
    // doesn't go by itself after the next start: the card says they've replied, and then it's
    // their choice.
    @Test func aCutOffReplyDoesntGoUnderTheUsersOwnAnswer() async throws {
        let f = try await ApplyFixture()
        try await f.ask("PRRT_1", .reply("It stays."))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let outbox = Outbox(
            headSHA: f.repo.head, mergeBase: f.repo.head, startedAt: Rows.at(-5),
            seen: [item: Rows.at(-120)],
            posts: [try Posts.reply("PRRT_1", "It stays."), try Posts.resolve("PRRT_1")],
            applying: true)
        await f.store.update { $0.prs[pr]?.outbox = outbox }
        let mine = WritesData.Comment(
            id: "PRRC_M", login: WritesData.viewer, body: "Leave it.", at: Rows.at(-3))
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [mine])]))
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        #expect(f.written.isEmpty && f.state?.outbox == nil)
        #expect(try await f.apply(["PRRT_1"]) == [item: .failed(ProposalTexts.youReplied)])
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(f.written.count == 2)
        await f.end()
    }

    // Somebody opens the conversation again just as Bifrost resolves it, so GitHub's answer says
    // it's open. Bifrost leaves it like that and doesn't resolve it a second time.
    @Test func aConversationReopenedDuringTheResolveStaysOpen() async throws {
        let f = try await ApplyFixture()
        f.github.answers["resolveReviewThread"] = .success(
            WritesData.resolved("PRRT_1", isResolved: false))
        try await f.ask("PRRT_1", .reply("It stays."))
        let item = try ReviewData.node("PRRT_1")
        guard case .failed? = try await f.apply(["PRRT_1"])[item] else {
            Issue.record("The first Apply didn't stop.")
            return await f.end()
        }
        let writes: [GitHubWrite] = [
            .replyToThread(thread: item, body: "It stays."), .resolveThread(item),
        ]
        #expect(f.written == writes && f.state?.outbox?.stopped == true)
        let ours = WritesData.Comment(
            id: "PRRC_R1", login: WritesData.viewer, body: "It stays.", at: Rows.now)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [ours])]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil, leftOpen: [item])])
        #expect(f.written == writes && f.state?.outbox == nil)
        await f.end()
    }

    // A reviewer changes their comment, or a comment on the PR itself, after the card was written.
    // The first Apply shows what it says now and sends nothing, and so does the next one if it
    // changed again. After that the click goes.
    @Test(arguments: [false, true])
    func aChangedCommentShowsBeforeTheApplyGoes(_ isOnThePR: Bool) async throws {
        let f = try await ApplyFixture()
        let id = isOnThePR ? "IC_1" : "PRRT_1"
        func show(_ body: String, edited: Double) {
            let comment = WritesData.Comment(
                id: isOnThePR ? id : "PRRT_1c", login: "user-b", body: body, at: Rows.at(-120),
                edited: Rows.at(edited))
            if isOnThePR {
                f.github.answers[RequestQueries.commentsName] = .success(
                    WritesData.comments([comment]))
            } else {
                f.github.answers[RequestQueries.threadsName] = .success(
                    WritesData.threads([WritesData.Thread(id: id, comments: [comment])]))
            }
        }
        try await f.ask(id, .reply("It stays."))
        let item = try ReviewData.node(id)
        for (body, edited) in [("Fix this, please.", -10.0), ("Fix this now.", -5)] {
            show(body, edited: edited)
            let said =
                "user-b has changed their comment here since this was written: “\(body)” Check it "
                + "still fits, then try again."
            #expect(try await f.apply([id]) == [item: .failed(said)])
            #expect(f.written.isEmpty && f.state?.outbox == nil)
        }
        #expect(try await f.apply([id]) == [item: .done(pushed: nil)])
        #expect(f.written.count == (isOnThePR ? 1 : 2))
        await f.end()
    }

    // The comment of a kept change was deleted, and the user brought the card back. The change
    // goes, with nothing to reply to. A reply has nowhere to go, so it stays on its card.
    @Test func aChangeBroughtBackGoesWithoutItsComment() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_9"])
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.ask("PRRT_2", .reply("It stays."))
        let (pr, one, two) = (
            f.pr, try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2")
        )
        await f.store.update { state in
            for item in [one, two] { state.prs[pr]?.questions[item]?.thread = .broughtBack }
        }
        #expect(
            try await f.apply(["PRRT_2"])
                == [two: .failed(RoundFailure.commentGone.message(for: .request))])
        #expect(try f.question("PRRT_2") != nil)
        #expect(
            try await f.apply(["PRRT_1"])
                == [one: .done(pushed: held.commit, unanswered: [one])])
        #expect(try await f.branch() == held.commit && f.written.isEmpty)
        await f.end()
    }

    // A proposal the user brought back goes although its conversation is resolved. It's only
    // resolved on GitHub already, so that isn't sent again.
    @Test func aProposalBroughtBackIsSentIntoAResolvedConversation() async throws {
        let f = try await ApplyFixture()
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", resolved: true)]))
        try await f.ask("PRRT_1", .reply("It stays."))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        await f.store.update { $0.prs[pr]?.questions[item]?.thread = .broughtBack }
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(f.written == [.replyToThread(thread: item, body: "It stays.")])
        await f.end()
    }

    // GitHub may have made the reply: the outbox stays with the reply sending and the reason on
    // the row, and the next poll doesn't send it by itself. The next Apply finds the reply on
    // GitHub, posts nothing again, and resolves.
    @Test func aReplyThatMayHaveGoneIsNeverSentAgain() async throws {
        let f = try await ApplyFixture()
        f.github.answers["addPullRequestReviewThreadReply"] = .failure(
            .unknownOutcome("connection reset"))
        try await f.ask("PRRT_1", .reply("We keep it."))
        let item = try ReviewData.node("PRRT_1")
        guard case .failed? = try await f.apply(["PRRT_1"])[item] else {
            Issue.record("The first Apply didn't stop.")
            return await f.end()
        }
        #expect(f.state?.outbox?.posts.map(\.state) == [.sending, .todo, .todo])
        #expect(f.state?.outbox?.applying == true && f.state?.outbox?.stopped == true)
        #expect(f.state?.lastError != nil)
        #expect(try f.question("PRRT_1") != nil)
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.applies[f.pr] == nil && f.written.count == 1)

        let sent = WritesData.Comment(
            id: "PRRC_S", login: WritesData.viewer, body: "We keep it.", at: Rows.now)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [sent])]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(
            f.written == [.replyToThread(thread: item, body: "We keep it."), .resolveThread(item)])
        let state = try #require(f.state)
        #expect(state.outbox == nil && state.lastError == nil && state.questions.isEmpty)
        #expect(f.store.state.posted.map(\.id) == [try ReviewData.node("PRRC_S")])
        await f.end()
    }

    // The Merge button sends nothing while Bifrost works on the PR (isBusy): an Apply or an own
    // request that runs, a round or a queued round, and writes that wait in an outbox, an Apply's
    // or an own request's. A round's job after its round cleared counts too
    // (applyWaitsWhileARoundRuns).
    @Test func theMergeButtonWaitsForBifrostsOwnWork() async throws {
        let f = try await ApplyFixture()
        let pr = f.pr
        #expect(!f.rounds.isBusy(pr))
        f.rounds.ownRuns[pr] = Task {}
        #expect(f.rounds.isBusy(pr))
        f.rounds.ownRuns[pr] = nil
        f.rounds.applies[pr] = Task { [:] }
        #expect(f.rounds.isBusy(pr))
        f.rounds.applies[pr] = nil
        #expect(!f.rounds.isBusy(pr))
        let head = f.repo.head
        await f.store.update { state in
            state.queue = [QueueEntry(pr: pr, kind: .conflict, at: Rows.now)]
        }
        #expect(f.rounds.isBusy(pr))
        await f.store.update { state in
            state.queue = []
            state.prs[pr, default: PRState()].outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:],
                posts: [Posts.rerequest()], applying: true)
        }
        #expect(f.rounds.isBusy(pr))
        await f.store.update { state in state.prs[pr]?.outbox = nil }
        #expect(!f.rounds.isBusy(pr))
        await f.end()
    }

    // A second Apply, or Apply all, while one runs on the PR sends nothing, and no round of the PR
    // can start until the first one ends.
    @Test func aSecondApplyWhileOneRunsSendsNothing() async throws {
        let f = try await ApplyFixture()
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onRead = { name in
            if name == RequestQueries.contextName { await gate.pass() }
        }
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        let first = Task { await f.rounds.applyProposals(f.pr, items: [item]) }
        try #require(await gate.waitUntilHolding(1))
        #expect(f.rounds.applying(f.pr) == [item])
        #expect(
            await f.rounds.applyProposals(f.pr, items: [item]) == [item: .notNow(.otherRuns)])
        let job = QueuedJob(pr: f.pr, kind: .request, since: Rows.now)
        #expect(!f.rounds.queue.isReady(job))
        gate.openAll()
        #expect(await ended(first) == [item: .done(pushed: held.commit)])
        #expect(f.git.pushes.count == 1)
        #expect(
            f.written == [
                .replyToThread(thread: item, body: "Fixed by \(held.commit.short)"),
                .resolveThread(item),
            ])
        #expect(f.rounds.applying(f.pr).isEmpty && f.rounds.queue.isReady(job))
        await f.end()
    }

    // The Proposals panel and the PR Workspace each have a flow. Whichever way two clicks on the
    // same reply come, it's posted once.
    @Test(arguments: [true, false])
    func aReplyIsPostedOnceFromTwoPlaces(_ together: Bool) async throws {
        let f = try await ApplyFixture()
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onRead = { name in
            if name == RequestQueries.contextName { await gate.pass() }
        }
        try await f.ask("PRRT_1", .reply("It's on purpose."))
        let item = try ReviewData.node("PRRT_1")
        let (panel, workspace) = (f.flow(), f.flow())
        let seen = try #require(workspace.card(.item(item)))
        let first = Task { await panel.apply(.item(item)) }
        try #require(await gate.waitUntilHolding(1))
        if together {
            #expect(workspace.card(.item(item))?.phase == .applying)
            // Also from a card that was drawn before the other click.
            await workspace.apply(.item(item), shown: seen)
            #expect(await f.rounds.applyProposals(f.pr, items: [item]) != [:])
        }
        gate.openAll()
        await first.value
        await workspace.apply(.item(item), shown: seen)
        #expect(panel.card(.item(item))?.phase == .done(ProposalTexts.replied))
        #expect(workspace.card(.item(item))?.phase == .gone)
        #expect(
            f.written == [
                .replyToThread(thread: item, body: "It's on purpose."), .resolveThread(item),
            ])
        await f.end()
    }

    // The names you saw beside the button are the only ones that are asked, and who's named is
    // who the rules would ask.
    @Test func aReplyAsksWhoYouSaw() async throws {
        for asking in [nil, [], ["user-b"]] as [[String]?] {
            let f = try await ApplyFixture(decisions: [.init(login: "user-b")])
            try await f.ask("PRRT_1", .reply("It's on purpose."))
            let item = try ReviewData.node("PRRT_1")
            let full = try await RequestQueries.full(
                f.pr, client: GitHubClient(access: f.github))
            let named = f.flow().asksAgain(afterReplyTo: item, full, viewer: Rows.viewer)
            #expect(named == ["user-b"])
            f.resolvesOnGitHub()
            #expect(try await f.apply(["PRRT_1"], asking: asking) == [item: .done(pushed: nil)])
            #expect(f.asked.count == (asking == [] ? 0 : 1))
            await f.end()
        }
    }

    // While a round of the PR runs, Apply sends nothing. Its job also covers the round's last
    // steps after the round clears, where it moves and prunes its held changes, so Apply still
    // waits there. Once the job ends, Apply goes.
    @Test func applyWaitsWhileARoundRuns() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onRead = { name in
            if name == RequestQueries.contextName { await gate.pass() }
        }
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let (item, other) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let pr = f.pr
        let roundOutbox = Outbox(
            headSHA: f.repo.head, mergeBase: f.repo.head, startedAt: Rows.at(-10),
            seen: [other: Rows.at(-120)],
            posts: [
                try Posts.reply("PRRT_2", "No change needed."), try Posts.resolve("PRRT_2"),
                Posts.rerequest(),
            ])
        await f.store.update { state in
            state.prs[pr]?.outbox = roundOutbox
            state.prs[pr]?.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30),
                headSHA: roundOutbox.headSHA, baseSHA: roundOutbox.mergeBase, kind: .request,
                items: [other: Rows.at(-120)])
        }
        // At the end of the round's job, after its round cleared: the gate says no.
        let window = Recorder<[Bool]>()
        let (rounds, store) = (f.rounds, f.store)
        rounds.ended = { [weak rounds] in
            window.record([
                store.state.prs[pr]?.round == nil, rounds?.queue.runningJob(of: pr) != nil,
                rounds?.mayApply(pr, items: [item]) == true, rounds?.isBusy(pr) == true,
            ])
        }
        rounds.start()
        try #require(await gate.waitUntilHolding(1))
        let job = try #require(rounds.queue.task(of: pr))
        #expect(await rounds.applyProposals(pr, items: [item]) == [item: .notNow(.roundRuns)])
        #expect(f.written.isEmpty)
        gate.openAll()
        await ended(job)
        // The Merge button waits there too.
        #expect(window.values == [[true, true, false, true]])
        #expect(f.written.first == .replyToThread(thread: other, body: "No change needed."))
        let writes = f.written.count
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: held.commit)])
        #expect(
            f.written.dropFirst(writes).first
                == .replyToThread(thread: item, body: "Fixed by \(held.commit.short)"))
        await f.end()
    }

    // The held commit is gone from the clone (its ref went, and a gc took the commit): Apply
    // reads nothing and the card goes out of date. A held commit git fails on in the rebuild
    // goes out of date the same way, with nothing pushed or posted.
    @Test func aHeldCommitThatIsGoneGoesOutOfDate() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.repo.output(
            ["update-ref", "-d", HeldRef(number: 7, commit: held.commit).name], in: f.clone)
        try await f.repo.output(["gc", "-q", "--prune=now"], in: f.clone)
        #expect(await HeldChanges(git: f.repoGit).patch(held, pr: f.pr) == .missing)
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .outOfDate])
        #expect(f.github.calls.isEmpty)
        #expect(try f.question("PRRT_1")?.outOfDate == true)

        let other = try await f.held("PRRT_2", ["c.txt": "three\n"], message: "fix: c")
        try await f.ask("PRRT_2", .change(other))
        let moved = try await f.move(["d.txt": "four\n"])
        f.git.breakMerge()
        #expect(try await f.apply(["PRRT_2"]) == [try ReviewData.node("PRRT_2"): .outOfDate])
        #expect(f.written.isEmpty && f.git.pushes.isEmpty)
        #expect(try await f.branch() == moved)
        #expect(try f.question("PRRT_2")?.outOfDate == true)
        await f.end()
    }

    // Bifrost quit during the push, and the change isn't on the branch: it never got there, or
    // somebody took it off again. Nothing tells those apart, so nothing goes by itself, signed or
    // not. The card says so, and one click sends it.
    @Test(arguments: [false, true])
    func aCutOffPushThatIsntOnTheBranchWaitsForAClick(_ signed: Bool) async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(
            held, for: "PRRT_1", stopped: false, push: Posts.push(signed: signed, .sending))
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        #expect(f.git.pushes.isEmpty && f.written.isEmpty)
        #expect(f.state?.outbox == nil && f.state?.lastError == nil)
        let question = try #require(try f.question("PRRT_1"))
        #expect(question.ask == .change(held) && !question.outOfDate)
        #expect(
            question.line
                == "This isn't on the branch now, and Bifrost can't tell whether it was removed or "
                + "never got there. It's accurate.")
        #expect(ProposalTexts.notOnBranch(question.line) == question.line)
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.applies[f.pr] == nil)

        #expect(
            try await f.apply(["PRRT_1"])
                == [try ReviewData.node("PRRT_1"): .done(pushed: held.commit)])
        #expect(try await f.branch() == held.commit && f.git.pushes.count == 1)
        #expect(f.written.count == 2 && f.state?.questions.isEmpty == true)
        await f.end()
    }

    // The same quit, but the push did arrive: the start finds the change on the branch, so the
    // replies go and nothing is pushed twice.
    @Test func aCutOffPushThatArrivedOnlySendsTheReplies() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(
            held, for: "PRRT_1", stopped: false, push: Posts.push(.sending))
        try await f.arrive(held.commit)
        let before = f.git.pushes.count
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        #expect(f.git.pushes.count == before && f.written.count == 2)
        #expect(f.state?.outbox == nil && f.state?.questions.isEmpty == true)
        await f.end()
    }

    // Watch GitHub off in the gap after the push: the push is done and the reply isn't. After the
    // next start's poll, the Apply goes on with only the reply and the resolve.
    @Test func aStopMidApplyGoesOnAfterTheNextPoll() async throws {
        let manual = ManualClock()
        let f = try await ApplyFixture(clock: manual)
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        let run = Task { await f.rounds.applyProposals(f.pr, items: [item]) }
        await waitUntil { manual.sleeperCount == 1 }
        f.rounds.stop()
        #expect(await ended(run) == [item: .notNow(.notReady)])
        await f.rounds.waitForEnd()
        let kept = try #require(f.state?.outbox)
        #expect(kept.applying && f.state?.lastError == nil)
        #expect(kept.posts.map(\.state) == [.done, .done, .todo, .todo, .todo])
        #expect(try await f.branch() == held.commit)
        #expect(f.written.isEmpty)
        // An earlier round's reason on the row doesn't hold the Apply back: only a stop of its
        // own writes marks the outbox.
        let reason = RoundFailure.commitFailed.message(for: .request)
        let pr = f.pr
        await f.store.update { $0.prs[pr]?.lastError = reason }

        await f.restart()
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.applying(f.pr) == [item])
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        #expect(
            f.written == [
                .replyToThread(thread: item, body: "Fixed by \(held.commit.short)"),
                .resolveThread(item),
            ])
        #expect(f.git.pushes.count == 1)
        let state = try #require(f.state)
        #expect(state.outbox == nil && state.questions.isEmpty && state.handled[item] != nil)
        #expect(state.lastError == reason)
        await f.end()
    }

    // Apply all takes the cards in order: two changes on separate files and a held reply. The
    // second change meets the branch that the first one moved, so it goes rebuilt on it.
    @Test func applyAllTakesChangesAndRepliesInOrder() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2", "PRRT_3"])
        f.github.queued["addPullRequestReviewThreadReply"] = [
            .success(WritesData.replied("PRRC_A")), .success(WritesData.replied("PRRC_B")),
            .success(WritesData.replied("PRRC_C")),
        ]
        let first = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        let second = try await f.held("PRRT_2", ["c.txt": "three\n"], message: "fix: c")
        try await f.ask("PRRT_1", .change(first), minutes: -30)
        try await f.ask("PRRT_2", .change(second), minutes: -20)
        try await f.ask("PRRT_3", .reply("It stays."), minutes: -10)
        let ids = try ["PRRT_1", "PRRT_2", "PRRT_3"].map(ReviewData.node)
        let items = ProposalRules.applicable(try #require(f.state)) { _ in false }
        #expect(items == ids)
        let ends = await f.rounds.applyProposals(f.pr, items: items)
        let rebuilt = try await f.branch()
        #expect(
            ends == [
                ids[0]: .done(pushed: first.commit), ids[1]: .done(pushed: rebuilt),
                ids[2]: .done(pushed: nil),
            ])
        #expect(rebuilt != second.commit)
        #expect(try await f.parent(rebuilt) == first.commit)
        #expect(
            f.written == [
                .replyToThread(thread: ids[0], body: "Fixed by \(first.commit.short)"),
                .resolveThread(ids[0]),
                .replyToThread(thread: ids[1], body: "Fixed by \(rebuilt.short)"),
                .resolveThread(ids[1]),
                .replyToThread(thread: ids[2], body: "It stays."), .resolveThread(ids[2]),
            ])
        #expect(f.state?.questions.isEmpty == true)
        #expect(try await f.refs().isEmpty)
        await f.end()
    }

    // Apply needs Reviews on, but not the automatic rounds: with "Address comments on my PRs
    // automatically" off it pushes. With Reviews off, nothing runs.
    @Test func applyNeedsReviewsOnButNotTheAutomaticRounds() async throws {
        let f = try await ApplyFixture(
            config: ReviewsConfig(autoFix: false), threads: ["PRRT_1", "PRRT_2"])
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        #expect(f.store.state.allowsAutoFix(false) == false)
        #expect(
            try await f.apply(["PRRT_1"])
                == [try ReviewData.node("PRRT_1"): .done(pushed: held.commit)])
        #expect(try await f.branch() == held.commit)

        try await f.ask("PRRT_2", .reply("It stays."))
        f.rounds.stop()
        let (calls, runs) = (f.github.calls.count, f.git.all.count)
        #expect(
            try await f.apply(["PRRT_2"]) == [try ReviewData.node("PRRT_2"): .notNow(.notReady)])
        #expect(f.github.calls.count == calls && f.git.all.count == runs)
        #expect(try f.question("PRRT_2") != nil)
        await f.end()
    }

    // A ticket edit goes to the board first, after the fresh read and with exactly the texts the
    // card showed, and only then do the session's reply and the resolve go. Nothing is pushed.
    @Test func aTicketApplyWritesThenRepliesAndResolves() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        let gate = TestGate()
        defer { gate.openAll() }
        board.gate = gate
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        let run = Task { await f.rounds.applyProposals(f.pr, items: [item]) }
        try #require(await gate.waitUntilHolding(1))
        #expect(f.github.calls.contains(.read(RequestQueries.contextName)))
        #expect(f.written.isEmpty)
        gate.openAll()
        #expect(await ended(run) == [item: .done(pushed: nil)])
        #expect(board.calls == [ApplyFixture.ticketApply])
        #expect(
            f.written == [
                .replyToThread(thread: item, body: ApplyFixture.ticket.reply),
                .resolveThread(item),
            ])
        #expect(f.git.pushes.isEmpty)
        let state = try #require(f.state)
        #expect(state.questions.isEmpty && state.outbox == nil && state.handled[item] != nil)
        await f.end()
    }

    // Someone changed the field since the card read it: the job writes nothing, the card goes
    // out of date with Redo it, nothing is posted, and a second Apply doesn't ask the board.
    @Test func aChangedTicketGoesOutOfDateAndPostsNothing() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        board.write = .changed
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .outOfDate])
        #expect(board.calls == [ApplyFixture.ticketApply])
        #expect(f.written.isEmpty && f.state?.outbox == nil)
        #expect(try f.question("PRRT_1")?.outOfDate == true)
        #expect(try await f.apply(["PRRT_1"]) == [item: .outOfDate])
        #expect(board.calls.count == 1 && f.written.isEmpty)
        await f.end()
    }

    // A job that fails posts nothing and leaves the card as it was, and the next Apply asks the
    // board again with the same texts.
    @Test func aFailedTicketJobPostsNothingAndTheNextApplyAsksTheBoardAgain() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        board.write = nil
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .ticketFailed])
        #expect(f.written.isEmpty && f.state?.outbox == nil)
        let kept = try #require(try f.question("PRRT_1"))
        #expect(kept.ask == .ticket(ApplyFixture.ticket) && !kept.outOfDate)
        board.write = .written
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(board.calls == [ApplyFixture.ticketApply, ApplyFixture.ticketApply])
        #expect(
            f.written == [
                .replyToThread(thread: item, body: ApplyFixture.ticket.reply),
                .resolveThread(item),
            ])
        #expect(f.state?.questions.isEmpty == true)
        await f.end()
    }

    // The job wrote the field, then failed before it answered, as one that ran out of time or was
    // stopped after its write does. Nothing is posted, and the next Apply finds the new text on
    // the board already, which counts as written with no second write, so the reply goes.
    @Test func aRetryAfterAMaybeWrittenJobFinishesTheReply() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        board.fieldTexts["PTF-0808"] = ApplyFixture.current
        board.write = nil
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .ticketFailed])
        #expect(board.writes == [ApplyFixture.new] && f.written.isEmpty)
        #expect(try f.question("PRRT_1")?.outOfDate == false)
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(board.calls == [ApplyFixture.ticketApply, ApplyFixture.ticketApply])
        #expect(board.writes == [ApplyFixture.new])
        #expect(
            f.written == [
                .replyToThread(thread: item, body: ApplyFixture.ticket.reply),
                .resolveThread(item),
            ])
        #expect(f.state?.questions.isEmpty == true && f.state?.handled[item] != nil)
        await f.end()
    }

    // Something may have gone to the board that Bifrost couldn't confirm. Nothing is posted, the
    // conversation stays open and the edit keeps that, also after a restart and a poll. Nothing
    // writes it again, not even a click: that only sends the reply.
    @Test func aDoubtfulWritePostsNothingAndNeverGoesAgain() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        board.write = .doubtful
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .ticketDoubtful])
        #expect(f.written.isEmpty && f.state?.outbox == nil)
        var edit = ApplyFixture.ticket
        edit.doubtful = true
        #expect(try f.question("PRRT_1")?.ask == .ticket(edit))
        let state = try #require(f.state)
        #expect(ProposalRules.applicable(state, canEdit: { _ in true }).isEmpty)
        await f.restart()
        f.rounds.board = board
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.applies.isEmpty && f.written.isEmpty)
        #expect(try f.question("PRRT_1")?.ask == .ticket(edit))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(board.calls == [ApplyFixture.ticketApply])
        #expect(
            f.written == [
                .replyToThread(thread: item, body: ApplyFixture.ticket.reply),
                .resolveThread(item),
            ])
        #expect(f.state?.questions.isEmpty == true)
        await f.end()
    }

    // Two edits to one field were both read before either went. Apply all writes the first, and the
    // second goes back to reading rather than out of date, so its card shows its change on top of
    // the first one. It only goes with a click on that. An edit to another field keeps its texts.
    @Test func anAppliedEditRefreshesTheOthersOnThatField() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2", "PRRT_3"])
        let board = f.board()
        board.fieldTexts["PTF-0808"] = ApplyFixture.current
        var second = ApplyFixture.ticket
        second.change = "add that it runs on forks too"
        second.texts = TicketTexts(
            current: ApplyFixture.current, new: ApplyFixture.current + "\n- on forks too")
        var other = ApplyFixture.ticket
        other.field = .description
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket), minutes: -30)
        try await f.ask("PRRT_2", .ticket(second), minutes: -20)
        try await f.ask("PRRT_3", .ticket(other), minutes: -10)
        let onTop = TicketTexts(
            current: ApplyFixture.new, new: ApplyFixture.new + "\n- on forks too")
        board.texts["PTF-0808"] = onTop
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        #expect(
            try await f.apply(["PRRT_1", "PRRT_2"]) == [one: .done(pushed: nil), two: .outOfDate])
        #expect(board.writes == [ApplyFixture.new])
        await ended(f.rounds.ticketPreps[f.pr])
        second.texts = onTop
        let question = try #require(try f.question("PRRT_2"))
        #expect(question.ask == .ticket(second) && !question.outOfDate)
        #expect(try f.question("PRRT_3")?.ask == .ticket(other))
        #expect(
            board.calls == [
                ApplyFixture.ticketApply,
                .prepare(key: "PTF-0808", field: .criteria, change: second.change),
            ])
        #expect(try await f.apply(["PRRT_2"]) == [two: .done(pushed: nil)])
        #expect(board.writes == [ApplyFixture.new, onTop.new])
        await f.end()
    }

    // A field that isn't set up for edits, an edit with no texts yet and no board at all are
    // never applied: nothing is read, written or asked of the board, and the card stays.
    @Test func aTicketWithAFieldThatIsntSetUpIsNotApplied() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        board.fields = [.description]
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.changed)])
        board.fields = Set(TicketField.allCases)
        var waiting = ApplyFixture.ticket
        waiting.texts = nil
        try await f.ask("PRRT_1", .ticket(waiting))
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.changed)])
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        f.rounds.board = nil
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.changed)])
        #expect(board.calls.isEmpty && f.github.calls.isEmpty)
        #expect(try f.question("PRRT_1") != nil)
        await f.end()
    }

    // A ticket that's written can't be taken back, so the checks the writes make run before the
    // job: a draft review of the user, or a PR that isn't the user's, stops it before the board
    // is asked.
    @Test func thePRChecksRunBeforeTheTicketJob() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        f.github.answers[RequestQueries.contextName] = .success(
            WritesData.context(head: f.repo.head, pending: true))
        #expect(
            try await f.apply(["PRRT_1"])
                == [item: .failed(RoundFailure.ownPending.message(for: .request))])
        f.github.answers[RequestQueries.contextName] = .success(
            WritesData.context(head: f.repo.head, author: "user-b"))
        #expect(
            try await f.apply(["PRRT_1"])
                == [item: .failed(RoundFailure.notYours.message(for: .request))])
        #expect(board.calls.isEmpty && f.written.isEmpty)
        #expect(try f.question("PRRT_1")?.outOfDate == false)
        await f.end()
    }

    // GitHub may have made the reply, and the user drops the rest of the outbox. The card stays
    // with the start of that Apply, so the next Apply looks on GitHub first: it finds the reply,
    // posts nothing again and resolves.
    @Test func aReplyThatMayHaveGoneIsFoundAfterADrop() async throws {
        let f = try await ApplyFixture()
        f.github.answers["addPullRequestReviewThreadReply"] = .failure(
            .unknownOutcome("connection reset"))
        try await f.ask("PRRT_1", .reply("We keep it."))
        let item = try ReviewData.node("PRRT_1")
        _ = try await f.apply(["PRRT_1"])
        #expect(f.state?.outbox?.posts.first?.state == .sending)
        await f.rounds.dropOutbox(f.pr, click: UserClick())
        #expect(f.state?.outbox == nil && f.state?.held.isEmpty == true)
        #expect(try f.question("PRRT_1")?.sentFrom == Rows.now)
        let sent = WritesData.Comment(
            id: "PRRC_S", login: WritesData.viewer, body: "We keep it.", at: Rows.now)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [sent])]))
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        #expect(
            f.written == [.replyToThread(thread: item, body: "We keep it."), .resolveThread(item)])
        #expect(f.state?.questions.isEmpty == true)
        await f.end()
    }

    // The same drop, but GitHub never made the reply: the next Apply looks, finds nothing and
    // posts it once.
    @Test func aReplyThatNeverWentIsPostedOnceAfterADrop() async throws {
        let f = try await ApplyFixture()
        f.github.queued["addPullRequestReviewThreadReply"] = [
            .failure(.unknownOutcome("connection reset"))
        ]
        try await f.ask("PRRT_1", .reply("We keep it."))
        let item = try ReviewData.node("PRRT_1")
        _ = try await f.apply(["PRRT_1"])
        await f.rounds.dropOutbox(f.pr, click: UserClick())
        #expect(try f.question("PRRT_1")?.sentFrom != nil)
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: nil)])
        let reply = GitHubWrite.replyToThread(thread: item, body: "We keep it.")
        #expect(f.written == [reply, reply, .resolveThread(item)])
        #expect(f.state?.questions.isEmpty == true && f.state?.handled[item] != nil)
        await f.end()
    }

    // A shared change whose first reply may have gone: the kept outbox covers both items, so the
    // other card's Apply goes on with it, finds the first reply on GitHub and posts the second.
    @Test func aKeptSharedChangeGoesOnFromEitherCard() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        f.github.queued["addPullRequestReviewThreadReply"] = [
            .failure(.unknownOutcome("connection reset"))
        ]
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held), minutes: -30)
        try await f.ask("PRRT_2", .change(held), minutes: -20)
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let first = try await f.apply(["PRRT_1"])
        guard case .failed? = first[one] else {
            Issue.record("The first Apply gave \(first).")
            return await f.end()
        }
        let body = "Fixed by \(held.commit.short)"
        let sent = WritesData.Comment(
            id: "PRRC_S", login: WritesData.viewer, body: body, at: Rows.now)
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([
                WritesData.thread("PRRT_1", replies: [sent]), WritesData.thread("PRRT_2"),
            ]))
        #expect(
            try await f.apply(["PRRT_2"])
                == [one: .done(pushed: held.commit), two: .done(pushed: held.commit)])
        #expect(
            f.written == [
                .replyToThread(thread: one, body: body), .resolveThread(one),
                .replyToThread(thread: two, body: body), .resolveThread(two),
            ])
        #expect(f.git.pushes.count == 1)
        #expect(f.state?.questions.isEmpty == true && f.state?.outbox == nil)
        await f.end()
    }

    // Someone pushes between Apply's fetch and its push: the push stops instead of merging, the
    // change is rebuilt once on the new head and goes as a fast-forward, and nothing of the first
    // try reaches GitHub.
    @Test func aBranchThatMovesBeforeThePushIsRebuiltOnce() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let seen = try await f.patch(held)
        let heads = Recorder<CommitID>()
        f.move(atFetch: 2, "c.txt", "three\n", heads: heads)
        let ends = try await f.apply(["PRRT_1"])
        let pushed = try await f.branch()
        let moved = try #require(heads.values.first)
        #expect(ends == [try ReviewData.node("PRRT_1"): .done(pushed: pushed)])
        #expect(try await f.parent(pushed) == moved)
        #expect(HeldPatch.same(seen, try await f.patch(of: held, from: moved, to: pushed)))
        #expect(f.git.merges == 1 && f.git.pushes.count == 1)
        #expect(
            f.written.first
                == .replyToThread(
                    thread: try ReviewData.node("PRRT_1"), body: "Fixed by \(pushed.short)"))
        #expect(f.written.count == 2)
        await f.end()
    }

    // The question before a push names who it asks for another review, and those are the people the
    // Apply asks: not somebody with a conversation or a comment that's still open, and no bot.
    @Test func theQuestionNamesWhoTheApplyAsks() async throws {
        let f = try await ApplyFixture(
            comments: [
                .init(id: "IC_1", login: "user-e", body: "And the docs?", at: Rows.at(-100))
            ],
            decisions: [
                .init(login: "user-b"), .init(login: "user-c"), .init(login: "user-d"),
                .init(login: "user-e"), .init(login: "user-f", state: "APPROVED"),
                .init(login: "ci-bot", typename: "Bot"),
            ])
        let item = try ReviewData.node("PRRT_1")
        let github = f.github
        func conversations(_ isResolved: Bool) {
            var open = WritesData.thread("PRRT_2")
            open.comments[0].login = "user-c"
            github.answers[RequestQueries.threadsName] = .success(
                WritesData.threads([WritesData.thread("PRRT_1", resolved: isResolved), open]))
        }
        conversations(false)
        github.onWrite = { if $0 == .resolveThread(item) { conversations(true) } }
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))

        let full = try await RequestQueries.full(f.pr, client: GitHubClient(access: github))
        let named = OutboxRules.reviewersToAsk(
            after: held, full, of: f.pr, viewer: Rows.viewer, in: f.store.state)
        #expect(named.map(\.login) == ["user-b", "user-d"])
        // The push makes a new commit, so having been asked for this one doesn't count.
        var before = f.store.state
        before.prs[f.pr]?.askedReviewers = ["user-b": full.headSHA]
        #expect(
            OutboxRules.reviewersToAsk(
                after: held, full, of: f.pr, viewer: Rows.viewer, in: before) == named)

        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: held.commit)])
        let asked = f.written.compactMap { write -> [NodeID]? in
            if case .requestReviews(_, let users) = write { users } else { nil }
        }
        #expect(asked == [named.compactMap(\.userID)])
        await f.end()
    }

    // Between the yes and the request somebody else asks for changes, and one of the people on the
    // sheet approves. Only who was named and still needs asking is asked. With nobody left nothing
    // goes, and the Event log says so. A click that showed no names goes by the rules.
    @Test(
        arguments: [
            (["user-b", "user-d"], [["U_user-b"]]), (["user-d"], []), ([], []),
            (nil, [["U_user-b", "U_user-c"]]),
        ] as [([String]?, [[String]])])
    func anApplyAsksNobodyWhoWasNotNamed(_ named: [String]?, _ asked: [[String]]) async throws {
        let f = try await ApplyFixture(decisions: [.init(login: "user-b"), .init(login: "user-d")])
        let lines = Recorder<String>()
        f.rounds.eventLine = { lines.record($0) }
        f.resolvesOnGitHub {
            f.decide([
                "user-b": "CHANGES_REQUESTED", "user-c": "CHANGES_REQUESTED", "user-d": "APPROVED",
            ])
        }
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        #expect(try await f.apply(["PRRT_1"], asking: named) == [item: .done(pushed: held.commit)])
        #expect(f.asked == asked && f.state?.outbox == nil)
        let isEmptied = named == ["user-d"]
        #expect(lines.values == (isEmptied ? [ProposalTexts.nobodyToAskEvent(f.pr)] : []))
        await f.end()
    }

    // GitHub never answered the request, Bifrost quit, and by the next start somebody else has
    // asked for changes. Try again only asks who was named. An Apply that an earlier version saved
    // doesn't say whether names were confirmed, so it asks nobody.
    @Test(arguments: [false, true])
    func theNamesHoldThroughARestart(_ isOld: Bool) async throws {
        let f = try await ApplyFixture(decisions: [.init(login: "user-b")])
        f.resolvesOnGitHub()
        f.github.queued["requestReviews"] = [.failure(.timedOut)]
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        _ = try await f.apply(["PRRT_1"], asking: ["user-b"])
        #expect(f.asked == [["U_user-b"]] && f.state?.outbox?.stopped == true)

        var file = try #require(f.state?.outbox?.stored.object)
        if isOld {
            let posts = try #require(file["posts"]?.array)
            file["posts"] = .array(
                posts.map { post in
                    var fields = post.object ?? [:]
                    fields["confirmed"] = nil
                    return .object(fields)
                })
        }
        var dropped = DroppedFields()
        let read = try #require(Outbox(stored: .object(file), dropped: &dropped))
        let pr = f.pr
        await f.store.update { $0.prs[pr]?.outbox = read }
        await f.restart()
        f.decide(["user-b": "CHANGES_REQUESTED", "user-c": "CHANGES_REQUESTED"])
        await f.rounds.tryAgain(pr)
        _ = await ended(try #require(f.rounds.applies[pr]))
        #expect(f.asked == (isOld ? [["U_user-b"]] : [["U_user-b"], ["U_user-b"]]))
        #expect(f.state?.outbox == nil)
        await f.end()
    }

    // The branch moved, so the change is rebuilt and all of the writes are planned again, in the
    // same Apply or at Try again on one that stopped. The names stay the ones of the click.
    @Test(arguments: [false, true])
    func aRebuiltApplyKeepsTheNames(_ isKept: Bool) async throws {
        let f = try await ApplyFixture(decisions: [.init(login: "user-b"), .init(login: "user-c")])
        f.resolvesOnGitHub()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        if isKept {
            try await f.keep(held, for: "PRRT_1", stopped: true)
            let pr = f.pr
            await f.store.update { $0.prs[pr]?.outbox?.confirmed = ["user-b"] }
            _ = try await f.move(["c.txt": "three\n"])
            await f.rounds.tryAgain(f.pr)
            _ = await ended(try #require(f.rounds.applies[f.pr]))
        } else {
            f.move(atFetch: 2, "c.txt", "three\n", heads: Recorder<CommitID>())
            _ = try await f.apply(["PRRT_1"], asking: ["user-b"])
        }
        #expect(f.git.merges == 1 && f.asked == [["U_user-b"]])
        await f.end()
    }

    // An Apply that stopped goes on with the names it was clicked with, until a new click shows
    // other ones.
    @Test(arguments: [(nil, "U_user-b"), (["user-c"], "U_user-c")] as [([String]?, String)])
    func onlyANewYesChangesTheNames(_ named: [String]?, _ asked: String) async throws {
        let f = try await ApplyFixture(decisions: [.init(login: "user-b"), .init(login: "user-c")])
        f.resolvesOnGitHub()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: true)
        let pr = f.pr
        await f.store.update { $0.prs[pr]?.outbox?.confirmed = ["user-b"] }
        _ = try await f.apply(["PRRT_1"], asking: named)
        #expect(f.asked == [[asked]] && f.state?.outbox == nil)
        await f.end()
    }

    // The branch moves before the push twice: after the one rebuild, the change goes out of date
    // and nothing is pushed or posted, not even the review requests.
    @Test func aBranchThatKeepsMovingGoesOutOfDate() async throws {
        // A reviewer the review requests would ask, so a try that went on to its other writes
        // after the push stopped would show as a write.
        let f = try await ApplyFixture(decisions: [.init(login: "user-c")])
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let heads = Recorder<CommitID>()
        f.move(atFetch: 2, "c.txt", "three\n", heads: heads)
        f.move(atFetch: 4, "d.txt", "four\n", heads: heads)
        #expect(try await f.apply(["PRRT_1"]) == [try ReviewData.node("PRRT_1"): .outOfDate])
        #expect(heads.values.count == 2)
        #expect(try await f.branch() == heads.values.last)
        #expect(f.git.merges == 1 && f.git.pushes.isEmpty && f.written.isEmpty)
        #expect(try f.question("PRRT_1")?.outOfDate == true)
        #expect(f.state?.outbox == nil)
        await f.end()
    }

    // An Apply that a quit cut off goes on after the next poll, but a branch that moved by then
    // sends the change out of date with no rebuild, since only a click plans an Apply again.
    @Test func aResumeOnAMovedBranchGoesOutOfDateWithoutARebuild() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: false)
        let moved = try await f.move(["c.txt": "three\n"])
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        #expect(try f.question("PRRT_1")?.outOfDate == true)
        #expect(f.git.merges == 0 && f.git.pushes.isEmpty && f.written.isEmpty)
        #expect(try await f.branch() == moved)
        #expect(f.state?.outbox == nil)
        await f.end()
    }

    // Try again on an Apply that stopped goes through Apply, not a round: it clears the reason,
    // and when the branch moved it rebuilds the change once and pushes it.
    @Test func tryAgainOnAStoppedApplyRebuildsOnAMovedBranch() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: true)
        let moved = try await f.move(["c.txt": "three\n"])
        f.rounds.afterPoll(f.answer)
        #expect(f.rounds.applies[f.pr] == nil)
        await f.rounds.tryAgain(f.pr)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.waiting.isEmpty)
        _ = await ended(try #require(f.rounds.applies[f.pr]))
        let pushed = try await f.branch()
        #expect(try await f.parent(pushed) == moved)
        #expect(f.git.merges == 1)
        let item = try ReviewData.node("PRRT_1")
        let reply = GitHubWrite.replyToThread(thread: item, body: "Fixed by \(pushed.short)")
        #expect(f.written.first == reply)
        let state = try #require(f.state)
        #expect(state.outbox == nil && state.lastError == nil && state.questions.isEmpty)
        await f.end()
    }

    // A signed push landed, then GitHub refused the reply for good, so the outbox dropped. The next
    // Apply finds GitHub's commit on the branch, sends no second commit and only replies.
    @Test func aSignedPushThatLandedBeforeADropOnlyRepliesNextTime() async throws {
        let f = try await ApplyFixture(config: ReviewsConfig(signedCommits: true))
        SignedPusherTests.playGitHub(f.github, f.repo)
        f.github.queued["addPullRequestReviewThreadReply"] = [
            .failure(.refused("Thread is locked"))
        ]
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let item = try ReviewData.node("PRRT_1")
        guard case .failed? = try await f.apply(["PRRT_1"])[item] else {
            Issue.record("The first Apply didn't stop.")
            return await f.end()
        }
        let made = try await f.branch()
        #expect(made != held.base && f.state?.outbox == nil)
        #expect(try f.question("PRRT_1") != nil)
        #expect(try await f.apply(["PRRT_1"]) == [item: .done(pushed: made)])
        let signed = f.written.filter { if case .createSignedCommit = $0 { true } else { false } }
        #expect(signed.count == 1 && f.git.merges == 0)
        #expect(
            Array(f.written.suffix(2)) == [
                .replyToThread(thread: item, body: "Fixed by \(made.short)"), .resolveThread(item),
            ])
        #expect(try await f.branch() == made)
        #expect(f.state?.questions.isEmpty == true)
        await f.end()
    }

    // Someone else pushed exactly the held change. An unsigned push can never find their commit,
    // so Apply rebuilds once, finds nothing left to change and goes out of date, with one fetch
    // and no planned push.
    @Test func anUnsignedApplyDoesntTakeAnotherCommitForItsOwn() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        _ = try await f.move(["b.txt": ApplyFixture.lineFive])
        #expect(try await f.apply(["PRRT_1"]) == [try ReviewData.node("PRRT_1"): .outOfDate])
        #expect(f.git.merges == 1 && f.git.fetches.count == 1)
        #expect(f.written.isEmpty && f.git.pushes.isEmpty && f.state?.outbox == nil)
        await f.end()
    }

    // Try again while the Apply can't start (an own request runs here) takes the usual path: a
    // round is queued, which sends the rest first once it can, so the click isn't lost.
    @Test func tryAgainThatCantApplyNowQueuesTheRound() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: true)
        f.rounds.ownRuns[f.pr] = Task {}
        await f.rounds.tryAgain(f.pr)
        #expect(f.rounds.applies[f.pr] == nil)
        #expect(f.store.state.queue.map(\.pr) == [f.pr])
        #expect(f.rounds.queue.waiting == [f.pr])
        f.rounds.ownRuns[f.pr] = nil
        await f.end()
    }

    // Try again on a stopped Apply when a failed round also left items in held: the Apply goes,
    // and the round for the held items is queued too, to run after it.
    @Test func tryAgainWithHeldItemsAlsoQueuesTheRound() async throws {
        let f = try await ApplyFixture()
        f.rounds.queue.isReady = { _ in false }
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: true)
        let (pr, older) = (f.pr, try ReviewData.node("PRRT_9"))
        await f.store.update { $0.prs[pr]?.held = [older] }
        await f.rounds.tryAgain(pr)
        let apply = try #require(f.rounds.applies[pr])
        #expect(f.store.state.queue.map(\.pr) == [pr] && f.state?.handleOlder == true)
        #expect(await ended(apply) == [:])
        #expect(try await f.branch() == held.commit && f.state?.outbox == nil)
        #expect(f.rounds.queue.waiting == [pr])
        await f.end()
    }

    // A round that sends a stopped Apply first (Address now, an answer) clears its mark before any
    // write, so a quit in the middle leaves the rest for the next poll.
    @Test func aRoundThatSendsAStoppedApplyClearsItsMark() async throws {
        let manual = ManualClock()
        let f = try await ApplyFixture(clock: manual)
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: true)
        let outbox = try #require(f.state?.outbox)
        let (writes, pr) = (f.rounds.writes, f.pr)
        let run = Task { _ = try? await writes.run(outbox, for: pr) }
        await waitUntil { manual.sleeperCount == 1 }
        run.cancel()
        await ended(run)
        let kept = try #require(f.state?.outbox)
        #expect(!kept.stopped && kept.posts.map(\.state) == [.done, .done, .todo, .todo, .todo])
        await f.restart()
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[pr]))
        let item = try ReviewData.node("PRRT_1")
        #expect(
            f.written == [
                .replyToThread(thread: item, body: "Fixed by \(held.commit.short)"),
                .resolveThread(item),
            ])
        #expect(f.state?.outbox == nil && f.state?.questions.isEmpty == true)
        await f.end()
    }

    // Apply on a card whose kept outbox meets a branch that moved under its push: the outbox
    // drops with nothing sent, and the change is rebuilt once and goes as a fast-forward.
    @Test func applyOnAKeptOutboxWhoseBranchMovedRebuildsOnce() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.keep(held, for: "PRRT_1", stopped: true)
        let moved = try await f.move(["c.txt": "three\n"])
        let ends = try await f.apply(["PRRT_1"])
        let pushed = try await f.branch()
        let item = try ReviewData.node("PRRT_1")
        #expect(ends == [item: .done(pushed: pushed)])
        #expect(try await f.parent(pushed) == moved)
        #expect(f.git.merges == 1 && f.git.pushes.count == 1)
        let reply = GitHubWrite.replyToThread(thread: item, body: "Fixed by \(pushed.short)")
        #expect(f.written == [reply, .resolveThread(item)])
        #expect(f.state?.lastError == nil && f.state?.outbox == nil)
        await f.end()
    }

    // A ticket Apply stops before the board on a closed PR, a fork and a read GitHub cut short,
    // as it does for a draft review or a PR that isn't the user's.
    @Test func aClosedForkedOrCutPRStopsATicketApplyBeforeTheBoard() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let item = try ReviewData.node("PRRT_1")
        let head = f.repo.head
        f.github.answers[RequestQueries.contextName] = .success(
            WritesData.context(head: head, state: "MERGED"))
        #expect(
            try await f.apply(["PRRT_1"])
                == [item: .failed(RoundFailure.prClosed.message(for: .request))])
        f.github.answers[RequestQueries.contextName] = .success(
            WritesData.context(head: head, fork: true))
        #expect(
            try await f.apply(["PRRT_1"])
                == [item: .failed(RoundFailure.fork.message(for: .request))])
        f.github.answers[RequestQueries.contextName] = .success(WritesData.context(head: head))
        f.github.answers[RequestQueries.commentsName] = .success(
            ReviewData.json([
                "data": [
                    "repository": [
                        "pullRequest": [
                            "comments": [
                                "nodes": [], "pageInfo": ["hasNextPage": true, "endCursor": .null],
                            ]
                        ]
                    ]
                ]
            ]))
        #expect(
            try await f.apply(["PRRT_1"])
                == [item: .failed(RoundFailure.tooManyComments.message(for: .request))])
        #expect(board.calls.isEmpty && f.written.isEmpty)
        #expect(try f.question("PRRT_1")?.outOfDate == false)
        await f.end()
    }

    // The card changes while the read runs (here the user answers it): the re-check after the
    // read finds it, so the board is never asked and nothing is posted.
    @Test func aTicketCardThatChangesDuringTheReadIsNotApplied() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onRead = { name in
            if name == RequestQueries.contextName { await gate.pass() }
        }
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let run = Task { await f.rounds.applyProposals(pr, items: [item]) }
        try #require(await gate.waitUntilHolding(1))
        await f.store.update { $0.prs[pr]?.questions[item]?.answer = "Make it shorter." }
        gate.openAll()
        #expect(await ended(run) == [item: .notNow(.changed)])
        #expect(board.calls.isEmpty && f.written.isEmpty && f.state?.outbox == nil)
        await f.end()
    }

    // I'll handle it while the board writes the ticket: the ticket is written, so the reply still
    // goes, with the times the card had at the re-check, and the thread is resolved.
    @Test func illHandleItDuringTheTicketJobStillRepliesAndResolves() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        let gate = TestGate()
        defer { gate.openAll() }
        board.gate = gate
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let run = Task { await f.rounds.applyProposals(pr, items: [item]) }
        try #require(await gate.waitUntilHolding(1))
        #expect(await f.rounds.answerQuestions(pr, [item: .handleMyself]))
        gate.openAll()
        #expect(await ended(run) == [item: .done(pushed: nil)])
        #expect(
            f.written == [
                .replyToThread(thread: item, body: ApplyFixture.ticket.reply),
                .resolveThread(item),
            ])
        #expect(f.state?.handled[item] == Handled(at: Rows.now, lastReplyAt: Rows.at(-120)))
        await f.end()
    }

    // Watch GitHub off while the board's job runs, and the job doesn't finish: the Apply ends as
    // not now, with no Event log line, nothing posted and the card as it was.
    @Test func aStopDuringTheTicketJobPostsNothing() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        board.write = nil
        let gate = TestGate()
        defer { gate.openAll() }
        board.gate = gate
        let lines = Recorder<String>()
        f.rounds.eventLine = { lines.record($0) }
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let run = Task { await f.rounds.applyProposals(pr, items: [item]) }
        try #require(await gate.waitUntilHolding(1))
        f.rounds.stop()
        gate.openAll()
        #expect(await ended(run) == [item: .notNow(.notReady)])
        #expect(lines.values.isEmpty && f.written.isEmpty && f.state?.outbox == nil)
        #expect(try f.question("PRRT_1")?.ask == .ticket(ApplyFixture.ticket))
        #expect(try f.question("PRRT_1")?.outOfDate == false)
        await f.end()
    }

    // The board wrote the ticket, then Watch GitHub went off before the reply: the reply's outbox
    // stays, and after the next start's poll it goes on with the reply and the resolve, with no
    // second job.
    @Test func aWrittenTicketThenAStopRepliesAfterTheNextPoll() async throws {
        let f = try await ApplyFixture()
        let board = f.board()
        let gate = TestGate()
        defer { gate.openAll() }
        board.gate = gate
        try await f.ask("PRRT_1", .ticket(ApplyFixture.ticket))
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let run = Task { await f.rounds.applyProposals(pr, items: [item]) }
        try #require(await gate.waitUntilHolding(1))
        f.rounds.stop()
        gate.openAll()
        #expect(await ended(run) == [item: .notNow(.notReady)])
        let kept = try #require(f.state?.outbox)
        #expect(kept.applying && !kept.stopped && f.written.isEmpty)
        await f.restart()
        f.rounds.afterPoll(f.answer)
        _ = await ended(try #require(f.rounds.applies[pr]))
        #expect(
            f.written == [
                .replyToThread(thread: item, body: ApplyFixture.ticket.reply),
                .resolveThread(item),
            ])
        #expect(board.calls == [ApplyFixture.ticketApply])
        #expect(f.state?.outbox == nil && f.state?.questions.isEmpty == true)
        await f.end()
    }
}

extension ProposalApplyTests {
    // An Apply that can't go now ends with its reason and writes one Event log line saying why,
    // with nothing read or written: Reviews with no poll answer yet, another job of the PR, a
    // round in the state, a round's unsent writes and a proposal that left the state.
    @Test func eachRefusalEndsWithItsReasonAndOneEventLine() async throws {
        let f = try await ApplyFixture()
        let lines = Recorder<String>()
        f.rounds.eventLine = { lines.record($0) }
        try await f.ask("PRRT_1", .reply("It stays."))
        let (pr, item, answer) = (f.pr, try ReviewData.node("PRRT_1"), f.answer)
        let (calls, runs) = (f.github.calls.count, f.git.all.count)
        f.rounds.answer = { nil }
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.notReady)])
        f.rounds.answer = { answer }
        f.rounds.ownRuns[pr] = Task {}
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.otherRuns)])
        f.rounds.ownRuns[pr] = nil
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .running, startedAt: Rows.now, at: Rows.now, kind: .request,
                items: [item: Rows.at(-120)])
        }
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.roundRuns)])
        let outbox = Outbox(
            headSHA: f.repo.head, mergeBase: f.repo.head, startedAt: Rows.at(-10),
            seen: [item: Rows.at(-120)], posts: [try Posts.reply("PRRT_1", "It stays.")])
        await f.store.update { state in
            state.prs[pr]?.round = nil
            state.prs[pr]?.outbox = outbox
        }
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.unsentWrites)])
        await f.store.update { state in
            state.prs[pr]?.outbox = nil
            state.prs[pr]?.questions[item] = nil
        }
        #expect(try await f.apply(["PRRT_1"]) == [item: .notNow(.changed)])
        #expect(
            lines.values == [
                "Reviews: couldn't apply a proposal on Owner-A/Repo-A#7: Reviews hasn't checked "
                    + "GitHub yet.",
                "Reviews: couldn't apply a proposal on Owner-A/Repo-A#7: something else is "
                    + "running.",
                "Reviews: couldn't apply a proposal on Owner-A/Repo-A#7: Bifrost is working on it.",
                "Reviews: couldn't apply a proposal on Owner-A/Repo-A#7: it has earlier "
                    + "changes that weren't sent.",
                "Reviews: couldn't apply a proposal on Owner-A/Repo-A#7: the proposal is gone.",
            ])
        #expect(f.github.calls.count == calls && f.git.all.count == runs)
        await f.end()
    }

    // Apply all while a round of the PR runs: every card it took says Bifrost is working on the
    // PR and keeps Apply, so it can go once the round is done, and the Event log gets one line
    // for the PR rather than one for each card.
    @Test func applyAllWithARoundRunningShowsTheReasonOnEveryCard() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let lines = Recorder<String>()
        f.rounds.eventLine = { lines.record($0) }
        try await f.ask("PRRT_1", .reply("It stays."), minutes: -30)
        try await f.ask("PRRT_2", .reply("It's on purpose."), minutes: -20)
        let (pr, rounds) = (f.pr, f.rounds)
        let links = ProposalsLinks(
            apply: { await rounds.applyProposals(pr, items: $0, asking: $1) },
            rework: { _, _ in false },
            redoTicket: { _ in false }, answer: { _ in false }, answerCI: { _ in false },
            ciQuestion: { nil }, applying: { rounds.applying(pr) }, lacksWorkflowScope: { false },
            board: { .none }, patch: { _ in .missing })
        let flow = ProposalsFlow(pr: pr, store: f.store, links: links)
        await f.store.update { state in
            state.prs[pr]?.round = ActiveRound(
                phase: .running, startedAt: Rows.now, at: Rows.now, kind: .request, items: [:])
        }
        #expect(flow.showsApplyAll && flow.applyAllCount == 2)
        await flow.applyAll()
        let cards = flow.cards
        #expect(
            cards.map(\.phase) == Array(
                repeating: .blocked("Bifrost is working on this PR, try again when it's done."),
                count: 2))
        #expect(cards.allSatisfy { $0.actions.first == .apply })
        #expect(
            lines.values == [
                "Reviews: couldn't apply a proposal on Owner-A/Repo-A#7: Bifrost is working on it."
            ])
        #expect(f.written.isEmpty)
        await f.end()
    }

    // MARK: - The fixes of a submission

    // Two fixes in one file go as one commit on the head, once: a look finds nothing before the
    // push and the same commit after it. Then their cards go, as after an Apply, and doing that
    // again changes nothing.
    @Test func twoFixesGoAsOneCommit() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let fixes = try await f.twoFixes(ApplyFixture.lineOne)
        let made = try await f.rounds.putTogether(fixes, on: f.repo.head, of: f.pr).get()
        #expect(made.draft == fixes && made.mayHold == nil && made.push.from == f.repo.head)
        #expect(made.push.paths == ["b.txt"])
        #expect(
            made.push.message
                == "fix: line five and 1 more\n\nfix: line five\n\nfix: another line")
        #expect(f.git.pushes.isEmpty && f.github.calls.isEmpty)

        f.opens()
        #expect(await f.refusal(of: made.push) == nil)
        await #expect(throws: PushRefusal.unknown("")) {
            try await f.rounds.push(made.push, on: f.pr, sends: false)
        }
        #expect(f.git.pushes.isEmpty)
        #expect(try await f.rounds.push(made.push, on: f.pr, sends: true) == made.push.to)
        #expect(try await f.rounds.push(made.push, on: f.pr, sends: false) == made.push.to)
        #expect(try await f.branch() == made.push.to && f.git.pushes.count == 1)
        #expect(try await f.parent(made.push.to) == f.repo.head)
        let text = try await f.repo.output(["show", "\(made.push.to.hex):b.txt"], in: f.clone)
        #expect(text.contains("line five") && text.contains("line one"))

        await f.rounds.landed(made.push, on: f.pr)
        let state = f.state
        await f.rounds.landed(made.push, on: f.pr)
        #expect(state?.questions.isEmpty == true && f.state == state)
        #expect(Set(state?.handled.keys.map(\.text) ?? []) == ["PRRT_1", "PRRT_2"])
        #expect(state?.heldCommits.isEmpty == true)
        #expect(f.written.isEmpty)
        await f.end()
    }

    // Both change the same line, so the second one is named and there's nothing to push.
    @Test func fixesThatDontFitTogetherSayWhichOne() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let other = ApplyFixture.lines.replacingOccurrences(of: "line 5\n", with: "line 5b\n")
        let fixes = try await f.twoFixes(other)
        let second = try ReviewData.node("PRRT_2")
        let made = await f.rounds.putTogether(fixes, on: f.repo.head, of: f.pr)
        #expect(made == .failure(.doesNotFit(second, "fix: another line")))
        // Alone it does.
        let alone = try await f.rounds.putTogether([fixes[1]], on: f.repo.head, of: f.pr).get()
        #expect(alone.push.to == fixes[1].commit)
        #expect(f.git.pushes.isEmpty)
        await f.end()
    }

    // Somebody settled the first fix's conversation a moment ago. The second one's is still open,
    // but that doesn't take the first along.
    @Test func eachFixIsCheckedByItself() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let fixes = try await f.twoFixes(ApplyFixture.lineOne)
        let made = try await f.rounds.putTogether(fixes, on: f.repo.head, of: f.pr).get()
        #expect(made.push.fixes.map(\.name) == ["fix: line five", "fix: another line"])
        #expect(made.push.fixes.map(\.paths) == [["b.txt"], ["b.txt"]])
        let settled = RoundFailure.alreadyResolved.message(for: .request)
        f.conversations(["PRRT_1": true, "PRRT_2": false])
        #expect(await f.refusal(of: made.push) == "\u{201c}fix: line five\u{201d}: \(settled)")
        #expect(
            await f.rounds.putTogether(fixes, on: f.repo.head, of: f.pr)
                == .failure(.gone(fixes[0].id)))
        await f.end()
    }

    // The list only ticks the fix's conversation, and somebody resolved it after the list was
    // looked at. While it's open it counts as one that still needs the fix.
    @Test func aTickDoesNotCarryAFixNobodyNeeds() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let fix = DraftFix(id: held.owner, commit: held.commit)
        let made = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
        #expect(await f.refusal(of: made.push, checked: [held.owner]) == nil)
        f.conversations(["PRRT_1": true])
        #expect(
            await f.refusal(of: made.push, checked: [held.owner])
                == RoundFailure.alreadyResolved.message(for: .request))
        await f.end()
    }

    // One fix for two comments goes as long as one of them is open, whether the list looks at that
    // one itself or not. With both resolved nobody needs it.
    @Test func aFixForTwoCommentsNeedsOneOfThem() async throws {
        let f = try await ApplyFixture(threads: ["PRRT_1", "PRRT_2"])
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        try await f.ask("PRRT_2", .change(held))
        let fix = DraftFix(id: held.owner, commit: held.commit)
        let second = try ReviewData.node("PRRT_2")
        f.conversations(["PRRT_1": true, "PRRT_2": false])
        var made = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
        #expect(await f.refusal(of: made.push) == nil)
        #expect(await f.refusal(of: made.push, checked: [second]) == nil)
        // The first one's card is quiet now.
        #expect(f.state?.questions[held.owner]?.isQuiet == true)
        made = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
        f.conversations(["PRRT_1": true, "PRRT_2": true])
        #expect(
            await f.refusal(of: made.push, checked: [second])
                == RoundFailure.alreadyResolved.message(for: .request))
        #expect(
            await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr) == .failure(.gone(fix.id)))
        await f.end()
    }

    // The first fix renames the function and puts one like it below. Git puts the second fix in the
    // new one, and the heading only shows that when the function starts at the margin. So they
    // don't go together, nothing's lost, and each goes by itself.
    @Test(arguments: ["", "class Users {\n", "{\n"])
    func aFixThatWouldLandInACopyFromAnotherFixIsRefused(_ start: String) async throws {
        func file(_ functions: String...) -> String {
            let text = functions.joined(separator: "\n")
            if start.isEmpty { return text }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            return start + lines.map { $0.isEmpty ? "" : "  \($0)" }.joined(separator: "\n") + "}\n"
        }
        let f = try await ApplyFixture(
            threads: ["PRRT_1", "PRRT_2"], text: file(ApplyFixture.function("fetchUser(id)")))
        let copied = file(
            ApplyFixture.function("fetchUserById(id)"),
            ApplyFixture.function("fetchUserByName(id)"))
        let first = try await f.held("PRRT_1", ["b.txt": copied], message: "fix: by name")
        let second = try await f.held(
            "PRRT_2",
            ["b.txt": file(ApplyFixture.function("fetchUser(id)", last: "return cached(user)"))],
            message: "fix: cache")
        try await f.ask("PRRT_1", .change(first))
        try await f.ask("PRRT_2", .change(second), minutes: -20)
        let fixes = [first, second].map { DraftFix(id: $0.owner, commit: $0.commit) }
        let before = f.state
        let refused = FixProblem.doesNotFit(second.owner, "fix: cache")
        let made = await f.rounds.putTogether(fixes, on: f.repo.head, of: f.pr)
        #expect(made == .failure(refused))
        if case .success(let made) = made {
            let text = try await f.repo.output(["show", "\(made.push.to.hex):b.txt"], in: f.clone)
            Issue.record("It went in like this:\n\(text)")
        }
        #expect(f.state == before && f.git.pushes.isEmpty)
        for fix in fixes {
            let alone = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
            #expect(alone.push.to == fix.commit && alone.draft == [fix])
        }
        // With the first one on the branch the second still doesn't go in the copy.
        let moved = try await f.move(["b.txt": copied])
        try await f.fetch()
        #expect(
            await f.rounds.putTogether([fixes[1]], on: moved, of: f.pr) == .failure(refused))
        #expect(f.state == before)
        await f.end()
    }

    // Fixes further apart in one file and one in another file go together, also when the first
    // moves the lines of the next one.
    @Test func fixesInOneFileAndInAnotherGoTogether() async throws {
        let (one, two) = (ApplyFixture.function("one(id)"), ApplyFixture.function("two(id)"))
        let f = try await ApplyFixture(
            threads: ["PRRT_1", "PRRT_2", "PRRT_3"], text: one + "\n" + two)
        let longer = ApplyFixture.function("one(id)", last: "log(user)\n  return user")
        let cached = ApplyFixture.function("two(id)", last: "return cached(user)")
        let held = [
            try await f.held("PRRT_1", ["b.txt": longer + "\n" + two], message: "fix: log"),
            try await f.held("PRRT_2", ["b.txt": one + "\n" + cached], message: "fix: cache"),
            try await f.held("PRRT_3", ["c.txt": "other\n"], message: "fix: other"),
        ]
        for (id, change) in zip(["PRRT_1", "PRRT_2", "PRRT_3"], held) {
            try await f.ask(id, .change(change))
        }
        let fixes = held.map { DraftFix(id: $0.owner, commit: $0.commit) }
        let made = try await f.rounds.putTogether(fixes, on: f.repo.head, of: f.pr).get()
        #expect(made.push.paths == ["b.txt", "c.txt"])
        let text = try await f.repo.output(["show", "\(made.push.to.hex):b.txt"], in: f.clone)
        #expect(text.trimmed() == (longer + "\n" + cached).trimmed())
        await f.end()
    }

    // The first fix changes the first line of a function, which is the heading Git gives the second
    // one's lines further down in it. That can't be told from another function, so they don't go
    // together.
    @Test func aFixUnderAChangedHeadingIsRefused() async throws {
        let f = try await ApplyFixture(
            threads: ["PRRT_1", "PRRT_2"], text: ApplyFixture.function("fetchUser(id)"))
        let first = try await f.held("PRRT_1", ["b.txt": ApplyFixture.function("fetchUser(key)")])
        let second = try await f.held(
            "PRRT_2",
            ["b.txt": ApplyFixture.function("fetchUser(id)", last: "return cached(user)")],
            message: "fix: cache")
        try await f.ask("PRRT_1", .change(first))
        try await f.ask("PRRT_2", .change(second), minutes: -20)
        let fixes = [first, second].map { DraftFix(id: $0.owner, commit: $0.commit) }
        #expect(
            await f.rounds.putTogether(fixes, on: f.repo.head, of: f.pr)
                == .failure(.doesNotFit(second.owner, "fix: cache")))
        await f.end()
    }

    // Somebody renamed the function and put a copy with another name below it. Git puts the fix in
    // the copy, so it's refused, also behind another fix.
    @Test func aFixThatLandsInACopyIsRefused() async throws {
        let f = try await ApplyFixture(
            threads: ["PRRT_1", "PRRT_2"], text: ApplyFixture.function("fetchUser(id)"))
        let first = try await f.held("PRRT_1", ["c.txt": "other\n"], message: "fix: other")
        let second = try await f.held(
            "PRRT_2",
            ["b.txt": ApplyFixture.function("fetchUser(id)", last: "return cached(user)")],
            message: "fix: cache")
        try await f.ask("PRRT_1", .change(first))
        try await f.ask("PRRT_2", .change(second), minutes: -20)
        let moved = try await f.move([
            "b.txt": ApplyFixture.function("fetchUserById(id)") + "\n"
                + ApplyFixture.function("fetchUserByName(id)")
        ])
        try await f.fetch()
        let fixes = [first, second].map { DraftFix(id: $0.owner, commit: $0.commit) }
        for fixes in [fixes, [fixes[1]]] {
            #expect(
                await f.rounds.putTogether(fixes, on: moved, of: f.pr)
                    == .failure(.doesNotFit(second.owner, "fix: cache")))
        }
        await f.end()
    }

    // A fix counts as the one you saw as long as its patch is the same, on another head too. With
    // other contents, or without its card, you have to look again.
    @Test func aFixMadeAgainHasToBeSeenAgain() async throws {
        let f = try await ApplyFixture()
        let item = try ReviewData.node("PRRT_1")
        let seen = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(seen))
        let fix = DraftFix(id: item, commit: seen.commit)
        let moved = try await f.move(["c.txt": "other\n"])
        try await f.fetch()
        let made = try await f.rounds.putTogether([fix], on: moved, of: f.pr).get()
        #expect(made.push.from == moved && made.push.to != seen.commit)

        // A round keeps its rebuilt commit in the card.
        let keeper = HeldChanges(git: f.repoGit)
        guard case .same(let rebuilt) = try await keeper.rebuild(seen, onto: moved, pr: f.pr)
        else { throw ApplyFixture.PatchMissing() }
        try await f.ask("PRRT_1", .change(rebuilt))
        let again = try await f.rounds.putTogether([fix], on: moved, of: f.pr).get()
        #expect(again.push.to == rebuilt.commit)

        let other = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineNine])
        try await f.ask("PRRT_1", .change(other))
        #expect(
            await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr)
                == .failure(.changed(item, "fix: line five")))
        // The list was made with the one from before.
        #expect(await f.refusal(of: again.push) == ProposalTexts.fixesChanged)
        await f.store.update { [pr = f.pr] in $0.prs[pr]?.questions[item]?.answer = "Shorter." }
        #expect(
            await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr) == .failure(.gone(item)))
        await f.end()
    }

    // Someone pushed after the sheet was made, so nothing goes, and a look doesn't find it either.
    @Test(arguments: [false, true]) func aPushBySomeoneElseStopsIt(_ signed: Bool) async throws {
        let f = try await ApplyFixture(config: ReviewsConfig(signedCommits: signed))
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let fix = DraftFix(id: held.owner, commit: held.commit)
        let made = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
        let moved = try await f.move(["c.txt": "other\n"])
        f.opens()
        for sends in [true, false] {
            await #expect(throws: PushRefusal.moved) {
                try await f.rounds.push(made.push, on: f.pr, sends: sends)
            }
        }
        #expect(try await f.branch() == moved && f.git.pushes.isEmpty && f.written.isEmpty)
        await f.end()
    }

    // With signed commits GitHub makes the commit, and a later look finds the same one.
    @Test func aSignedPushGivesTheCommitGitHubMade() async throws {
        let f = try await ApplyFixture(config: ReviewsConfig(signedCommits: true))
        SignedPusherTests.playGitHub(f.github, f.repo)
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let fix = DraftFix(id: held.owner, commit: held.commit)
        let made = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
        f.opens()
        let pushed = try await f.rounds.push(made.push, on: f.pr, sends: true)
        #expect(try await f.branch() == pushed && pushed != made.push.to && f.git.pushes.isEmpty)
        #expect(try await f.rounds.push(made.push, on: f.pr, sends: false) == pushed)
        #expect(f.written.count == 1)
        await f.end()
    }

    // What stands before an Apply stands before this push too: the workflow scope, a new comment in
    // a conversation the submission doesn't look at itself, other work on the PR, and the look for
    // something that shouldn't get out.
    @Test func whatStopsAnApplyStopsThePush() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held(
            "PRRT_1", [ApplyFixture.workflow: "path: \(f.repo.repo.root)/x\n"], message: "ci: path")
        try await f.ask("PRRT_1", .change(held))
        let fix = DraftFix(id: held.owner, commit: held.commit)
        let made = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
        #expect(made.mayHold == .homePath)
        #expect(await f.refusal(of: made.push) == nil)

        f.rounds.lacksWorkflowScope = { true }
        #expect(await f.refusal(of: made.push) == ProposalTexts.noWorkflowScope)
        f.rounds.lacksWorkflowScope = { false }

        let new = WritesData.Comment(id: "new", login: "user-b", body: "Wait.", at: Rows.at(-5))
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1", replies: [new])]))
        #expect(await f.refusal(of: made.push, checked: [held.owner]) == nil)
        #expect(await f.refusal(of: made.push) != nil)
        // You've been told now.
        #expect(await f.refusal(of: made.push) == nil)

        f.rounds.ownRuns[f.pr] = Task {}
        #expect(await f.refusal(of: made.push) == ProposalTexts.notNow(.otherRuns))
        f.rounds.ownRuns[f.pr] = nil
        #expect(f.git.pushes.isEmpty && f.written.isEmpty)
        await f.end()
    }

    // MARK: - The page of a fix

    // What the page shows is the commit that goes: on the head it was made for, and made again on
    // another one. When it doesn't come out the same there, there's nothing to show.
    @Test func thePageHasTheCommitThatGoes() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let reader = OpenPRReader(
            github: GitHubClient(access: f.github), repos: f.repos, files: f.store.files)
        func head(_ commit: CommitID) -> PRHead {
            PRHead(read: HeadRead(author: Rows.viewer, headRef: "feat", head: commit))
        }
        let first = try await reader.fix(held, on: head(f.repo.head), of: f.pr, by: f.rounds).get()
        #expect(first.push.to == held.commit && first.push.from == f.repo.head)
        #expect(first.comparison.files.map(\.path) == ["b.txt"])
        let file = try #require(first.comparison.files.first)
        let diff = try await reader.reader(f.pr).diff(file, in: first.comparison)
        #expect(diff.line(5, .left) == "line 5" && diff.line(5, .right) == "line five")

        let moved = try await f.move(["c.txt": "other\n"])
        try await f.fetch()
        let again = try await reader.fix(held, on: head(moved), of: f.pr, by: f.rounds).get()
        #expect(again.push.from == moved && again.push.to != held.commit)
        #expect(try await f.parent(again.push.to) == moved)
        #expect(again.comparison.files == first.comparison.files)

        let other = ApplyFixture.lines.replacingOccurrences(of: "line 5\n", with: "line 5b\n")
        let taken = try await f.move(["b.txt": other])
        try await f.fetch()
        #expect(
            try await reader.fix(held, on: head(taken), of: f.pr, by: f.rounds)
                == .failure(.doesNotFit(held.owner, "fix: line five")))
        #expect(f.git.pushes.isEmpty && f.written.isEmpty)
        await f.end()
    }

    // Another message gives the same change another commit. The card has it, the draft still takes
    // the fix for the one you've seen, and an Apply pushes it.
    @Test func aNewMessageIsTheOneThatGoes() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let long = String(repeating: "a", count: RequestResult.maxMessage + 1)
        #expect(
            await f.rounds.rewordFix(held.commit, to: long, on: f.pr)
                == ProposalTexts.messageTooLong)
        #expect(try f.question("PRRT_1")?.ask == .change(held))

        let new = "fix: say five in words\n\nAs the reviewer asked."
        #expect(await f.rounds.rewordFix(held.commit, to: new, on: f.pr) == nil)
        guard case .change(let now)? = try f.question("PRRT_1")?.ask else {
            throw ApplyFixture.PatchMissing()
        }
        #expect(now.message == new && now.commit != held.commit && now.base == held.base)
        #expect(try await f.message(now.commit) == new)
        #expect(try await f.patch(now) == f.patch(held))
        // The one from before isn't on a card any more.
        #expect(
            await f.rounds.rewordFix(held.commit, to: "fix: b", on: f.pr)
                == ProposalTexts.notNow(.changed))
        let seen = DraftFix(id: held.owner, commit: held.commit)
        let made = try await f.rounds.putTogether([seen], on: f.repo.head, of: f.pr).get()
        #expect(made.push.to == now.commit && made.push.message == new)
        #expect(f.git.pushes.isEmpty)

        _ = try await f.apply(["PRRT_1"])
        #expect(try await f.branch() == now.commit)
        await f.end()
    }

    // While a submission isn't finished, the card of its fix says so and takes no click, and an
    // Apply sends nothing.
    @Test func aCardSaysItsFixIsInASubmission() async throws {
        let f = try await ApplyFixture()
        let held = try await f.held("PRRT_1", ["b.txt": ApplyFixture.lineFive])
        try await f.ask("PRRT_1", .change(held))
        let fix = DraftFix(id: held.owner, commit: held.commit)
        let made = try await f.rounds.putTogether([fix], on: f.repo.head, of: f.pr).get()
        var draft = ReviewDraft()
        draft.include(fix)
        let list = try Submission.list(
            draft, nil,
            on: PRNow(key: f.pr, head: f.repo.head, target: "main", tip: f.repo.head),
            mergeBases: [f.repo.head], account: Rows.viewer, isOwn: true, known: [], fixes: made,
            at: Rows.now, shows: { _ in true }
        ).get()
        #expect(await f.store.files.save(f.pr) { _ = $0.start(list) })

        let (pr, rounds) = (f.pr, f.rounds)
        let links = ProposalsLinks(
            apply: { await rounds.applyProposals(pr, items: $0, asking: $1) },
            rework: { _, _ in false },
            redoTicket: { _ in false }, answer: { _ in false }, answerCI: { _ in false },
            ciQuestion: { nil }, applying: { rounds.applying(pr) }, lacksWorkflowScope: { false },
            board: { .none }, patch: { _ in .missing })
        let flow = ProposalsFlow(pr: pr, store: f.store, links: links)
        let card = try #require(flow.cards.first)
        #expect(card.phase.text == ProposalTexts.notNow(.inSubmission) && card.actions.isEmpty)
        #expect(try await f.apply(["PRRT_1"]) == [held.owner: .notNow(.inSubmission)])
        #expect(await f.rounds.rework(pr, item: held.owner, notes: "Shorter.") == false)
        #expect(f.git.pushes.isEmpty && f.written.isEmpty)
        // Back in the draft, it's an ordinary card again.
        #expect(await f.store.files.save(pr) { _ = $0.putBack() })
        #expect(flow.cards.first?.actions.contains(.handleMyself) == true)
        await f.end()
    }
}
