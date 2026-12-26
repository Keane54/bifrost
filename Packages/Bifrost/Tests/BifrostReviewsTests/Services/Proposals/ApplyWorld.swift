// Bifrost with PR 7 on a real git, for ProposalWorld. It begins as a copy of a folder that Bifrost
// left on disk (Seed), it can quit at any step (Steps) and start again on the same folder, and its
// git remembers what it has said (KnownGit). It's CIWorld without what an Apply has no use for: the
// agent, its sessions and the jobs.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

// The git of Bifrost, step by step, as CIWorld takes it.
private final class SteppedGit: CommandRunner {
    private static let reads: Set<String> = [
        "status", "cat-file", "rev-parse", "rev-list", "log", "for-each-ref", "merge-base",
        "ls-files", "ls-tree", "check-attr", "diff", "diff-tree", "grep", "hash-object", "remote",
    ]
    private let steps: Steps
    private let git: KnownGit
    // Told before a push goes.
    private let sends: @Sendable () -> Void
    // The command that git can't do, from when it has run another one or from now on.
    let broken = Mutex<(word: String?, after: String?)>((nil, nil))

    init(_ steps: Steps, _ git: KnownGit, sends: @escaping @Sendable () -> Void) {
        (self.steps, self.git, self.sends) = (steps, git, sends)
    }

    func run(_ command: Command) async -> ExecResult {
        var rest = command.arguments[...]
        while let first = rest.first, first.hasPrefix("-") {
            rest = rest.dropFirst(["-c", "-C"].contains(first) ? 2 : 1)
        }
        let verb = rest.first ?? ""
        let failed = ExecResult(.exited(128), stderr: "fatal: unable to read the repository")
        let cant = broken.withLock { $0.after == nil ? $0.word : nil }
        if steps.isDead || cant.map(command.arguments.contains) == true { return failed }
        defer { broken.withLock { if $0.after == verb { $0.after = nil } } }
        if Self.reads.contains(verb) || command.arguments.contains("--get-all") {
            return await git.run(command)
        }
        if verb == "push" { sends() }
        let step = steps.take("git \(verb)", verb == "push" ? .sends : .changes)
        guard step.goes else { return failed }
        let result = await git.run(command)
        await steps.over()
        return step.heard ? result : failed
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

@MainActor
final class ApplyWorld {
    let folder: TemporaryFolder
    let root: String
    let commits: Seed.Commits
    let pr: PRKey
    let github = FakeGitHub()
    let clock = GapClock()
    let events = Recorder<String>()
    // Each push or write to GitHub that nothing on the disk knew of when it went.
    let unsaved = Recorder<String>()
    // What was cut in this telling of a story, for the text of a failure.
    var told = "nothing was cut"
    // The PR on GitHub, whose CI has passed on every head.
    var hub = Hub.passed
    let config: ReviewsConfig
    private(set) var steps: Steps
    private(set) var store: ReviewsStore
    private(set) var repos: RepoStore
    private(set) var rounds: ReviewRounds
    private var git: SteppedGit
    private let known: KnownGit
    private var deps: FakeActionDeps

    var head: CommitID { commits.head }
    var prState: PRState { store.state.prs[pr] ?? PRState() }

    // before: what happens before Bifrost starts.
    init(
        _ seed: Seed, signed: Bool = false, coAuthor: Bool = false, plan: Steps.Plan? = nil,
        _ before: (ApplyWorld) async throws -> Void = { _ in }
    ) async throws {
        folder = try TemporaryFolder()
        root = folder.realPath
        try seed.write(to: root)
        commits = seed.commits
        pr = try #require(PRKey(text: "Owner-A/Repo-A#7"))
        config = ReviewsConfig(
            autoFix: false, fixCI: false, signedCommits: signed, aiCoAuthor: coAuthor)
        steps = Steps(plan)
        let layout = CIWorld.layout(root)
        known = KnownGit(
            root: root, skipping: Set(Self.own(layout, pr)), apart: layout.savedRoot.plainPath)
        (deps, store, repos, rounds, git) = try await Self.life(
            root, config, steps, github, known, clock, unsaved)
        try await before(self)
        await start()
    }

    // MARK: - The lives of Bifrost

    private typealias Life = (FakeActionDeps, ReviewsStore, RepoStore, ReviewRounds, SteppedGit)

    private static func life(
        _ root: String, _ config: ReviewsConfig, _ steps: Steps, _ github: FakeGitHub,
        _ known: KnownGit, _ clock: GapClock, _ unsaved: Recorder<String>
    ) async throws -> Life {
        let layout = CIWorld.layout(root), file = layout.stateFile
        // A write that a quit cuts off must be in the state first, or the next start repeats it.
        let sends: @Sendable () -> Void = {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if !text.contains("\"sending\"") { unsaved.record(text) }
        }
        let git = SteppedGit(steps, known, sends: sends)
        let store = try await ReviewsStore.open(
            layout: layout, log: Recorder<StoreEvent>(), steps: steps.saves)
        let repos = RepoStore(
            layout: layout,
            git: RepoGit(
                path: testGit, environment: CIWorld.environment(root), layout: layout,
                identity: GitTestRepo.identity, localRemotesForTestHome: true, runner: git),
            cloneAddress: {
                URL(filePath: "\(root)/sources/\($0.key).git", directoryHint: .isDirectory)
            }, clock: ManualClock(), log: Recorder<ReviewsLogEvent>(),
            diskChanged: { known.touched() }, diskChanging: { known.changing($0) })
        repos.saved.openFiles = .inTests
        let home = URL(filePath: root, directoryHint: .isDirectory)
        let deps = FakeActionDeps(store: RegistryStore(prSessions: []), active: [])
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
                testPrefix: true, input: { RecordingPromptInput() }),
            skills: home.appending(path: "skills"), userHome: home, config: config,
            now: { Rows.now }, clock: clock)
        return (deps, store, repos, rounds, git)
    }

    private func start() async {
        rounds.eventLine = { [events] in events.record($0) }
        rounds.log = .joining(events)
        steps.stops.withLock { [weak self] in $0 = { self?.rounds.stop() } }
        await deps.start()
        rounds.start()
    }

    // Bifrost ends as it is, and what it had not saved goes with it, unless you've quit it already.
    func quit() async {
        if !steps.isStopped { steps.quit() }
        rounds.stop()
        await rounds.waitForEnd()
        await repos.saved.stop()
        await ended(store.close())
    }

    // Where Bifrost keeps its state, and the review of the PR.
    private static func own(_ layout: ReviewsLayout, _ pr: PRKey) -> [String] {
        [layout.folder, layout.reviewFile(pr).deletingLastPathComponent()].map(\.plainPath)
    }

    // The test has changed a file on the disk itself, so git doesn't answer from memory for it.
    func touched() { known.touched() }

    // All that's on the disk once Bifrost has quit.
    func left() -> String {
        let fm = FileManager.default, layout = CIWorld.layout(root)
        let saved = layout.savedRoot.plainPath
        let names = Self.own(layout, pr).flatMap { folder in
            ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
        }
        let copies = (fm.subpaths(atPath: saved) ?? []).map { saved + "/" + $0 }
        let own = (names + copies).sorted().map { path in
            "\(path): \(String(decoding: fm.contents(atPath: path) ?? Data(), as: UTF8.self))"
        }
        return ([known.check()] + own).joined(separator: "\n").replacing(root, with: "")
    }

    func restart(_ plan: Steps.Plan? = nil) async throws {
        await quit()
        steps = Steps(plan)
        (deps, store, repos, rounds, git) = try await Self.life(
            root, config, steps, github, known, clock, unsaved)
        await start()
    }

    func end() async {
        await quit()
        _ = known.check()
        expectEqual(known.surprises, [], "\(told): written without git")
        folder.remove()
    }

    // Until no round, no Apply and no look for an own request of the PR runs.
    func rest(sourceLocation: SourceLocation = #_sourceLocation) async {
        let isAtRest = await waitUntil(every: .milliseconds(3), sourceLocation: sourceLocation) {
            rounds.queue.task(of: pr) == nil && !rounds.sideWork.runs(.apply, on: pr)
                && !rounds.sideWork.runs(.ownRequest, on: pr)
        }
        if !isAtRest { Issue.record("\(told): it never ended", sourceLocation: sourceLocation) }
    }

    // MARK: - GitHub

    var branch: CommitID {
        let text = (try? String(contentsOfFile: feat, encoding: .utf8)) ?? ""
        return CommitID(text.trimmed()) ?? commits.base
    }
    private var feat: String { "\(root)/sources/\(pr.repo.key).git/refs/heads/feat" }

    // Somebody else, or GitHub itself, moves the branch to a commit that it has, and the head of
    // the PR along with it.
    func land(_ commit: CommitID) {
        let line = commit.hex + "\n"
        for ref in [feat, feat.replacing("refs/heads/feat", with: "refs/pull/7/head")]
        where (try? String(contentsOfFile: ref, encoding: .utf8)) != line {
            known.touched()
            try? line.write(toFile: ref, atomically: false, encoding: .utf8)
        }
    }

    // GitHub signs a commit only on the head that Bifrost expects, and only with its files.
    func sign(_ commit: SignedCommit) -> Result<Data, GitHubError> {
        let fixed = [
            FileChange(path: CIWorld.test, contents: Data(CIWorld.lines("fixed").utf8))
        ]
        guard branch == commit.expectedHead, commit.changes == fixed else {
            return .failure(.refused("Expected another head"))
        }
        land(commits.signed)
        return .success(WritesData.signed(commits.signed))
    }

    // GitHub moves the head of the PR along with the branch.
    var poll: PollAnswer {
        land(branch)
        guard let read = try? HeadAnswer.decode(hub.answer(branch, base: commits.base)).get().read,
            var pull = try? Rows.pull(
                "Owner-A/Repo-A#7", author: hub.author, fork: read.isFork,
                mergeable: read.mergeable, base: commits.base.hex, checks: read.checks)
        else { return Rows.answer() }
        (pull.headSHA, pull.headRef, pull.ci) = (read.head.hex, "feat", .passed)
        return Rows.answer(mine: [pull])
    }

    // MARK: - Git

    // The command that git can't do for now. verb: from when git has run it, or from now on.
    func breakGit(_ word: String?, after verb: String? = nil) {
        git.broken.withLock { $0 = (word, verb) }
    }

    var worktree: String { GitPlace.worktree(pr, CIWorld.layout(root)) }

    // The output of plain git in the clone, a copy or GitHub's repository.
    func ask(_ arguments: [String], in place: CIWorld.Place = .hub) async -> String {
        let folder =
            switch place {
            case .clone: repos.layout.clone(pr.repo).plainPath
            case .copy: worktree
            case .hub: "\(root)/sources/\(pr.repo.key).git"
            }
        return await known.run(
            Command(
                testGit, ["-C", folder] + arguments, environment: CIWorld.environment(root),
                timeout: .seconds(30))
        ).stdout.trimmed()
    }

    // Bifrost holds the edits of the copy as a change on the head, as a round does.
    func hold(_ fix: Seed.Fix, on head: CommitID) async throws -> HeldChange {
        _ = try await repos.copies.prepareWorktree(pr, head: head)
        try write(fix.files)
        let plan = HeldPlan(
            owner: try Rows.node(fix.id), message: fix.message, paths: fix.files.keys.sorted())
        let made = await HeldChanges(git: repos.git).snapshot([plan], head: head, pr: pr)
        _ = await ask(["checkout", "-q", "."], in: .copy)
        _ = await ask(["clean", "-qfd"], in: .copy)
        return try #require(made[plan.owner]).get()
    }
    func write(_ files: [String: String]) throws {
        touched()
        for (path, text) in files {
            let file = worktree + "/" + path
            try FileManager.default.createDirectory(
                atPath: (file as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try text.write(toFile: file, atomically: false, encoding: .utf8)
        }
    }
}

// A failed check shows the values that it compared, and not all of a world.
extension ApplyWorld: CustomReflectable {
    nonisolated var customMirror: Mirror { Mirror(self, children: KeyValuePairs<String, Any>()) }
}
