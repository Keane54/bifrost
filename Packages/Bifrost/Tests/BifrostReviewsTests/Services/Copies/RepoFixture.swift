// What the tests of the clones and the copies share: a repo store with the real git.
// The source of each clone is a local bare repository in a temporary folder, through the clone
// address that the test gives. The app gives only GitHub addresses. HOME is the temporary folder,
// and git reads no config of the user and no config of the system.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A Reviews folder in a temporary folder, a bare source repository for each repository name, the
// git runner and the store.
@MainActor
struct RepoFixture {
    let folder: TemporaryFolder
    let root: String
    let layout: ReviewsLayout
    let env: [String: String]
    let git: RepoGit
    let clock = ManualClock()
    let log = Recorder<ReviewsLogEvent>()
    // The Event log's records of the same events.
    let records = TestLog()
    // The lines of the store for the Event log.
    let events = Recorder<String>()
    let store: RepoStore
    // The git that holds each clone, for a test of a stop during a clone, or nil. Its runner
    // runs the grace of a stop on gitClock.
    let holding: HoldingGit?
    let gitClock: ManualClock?
    let address: @Sendable (RepoName) -> URL

    // runner: the runner of git, for a test that counts the runs. holding: git holds each clone
    // until the SIGKILL of a stop (HoldingGit), with a runner on a manual clock. diskChanged runs
    // after each change of a copy's folders, and list reads a folder. userConfig: more of the
    // user's git config. identity: nil for a user who never set one.
    init(
        runner: any CommandRunner = ProcessRunner(), holding: Bool = false,
        diskChanged: @escaping @Sendable () -> Void = {},
        list: FolderRead? = nil, userConfig: String? = nil,
        identity: CommitIdentity? = GitTestRepo.identity
    ) throws {
        folder = try TemporaryFolder()
        self.holding = holding ? try HoldingGit(in: folder) : nil
        let gitClock = holding ? ManualClock() : nil
        self.gitClock = gitClock
        let runner = gitClock.map { ProcessRunner(clock: $0) } ?? runner
        root = folder.realPath
        env = [
            "PATH": "/usr/bin:/bin", "HOME": root, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": userConfig == nil ? testGitConfig : root + "/gitconfig",
        ]
        if let userConfig {
            try "[include]\n    path = \(testGitConfig)\n\(userConfig)".write(
                toFile: root + "/gitconfig", atomically: false, encoding: .utf8)
        }
        layout = ReviewsLayout(
            folder: URL(filePath: root + "/reviews", directoryHint: .isDirectory))
        git = RepoGit(
            path: self.holding?.path ?? testGit, environment: env, layout: layout,
            identity: identity, localRemotesForTestHome: true, runner: runner)
        let sources = root + "/sources"
        address = { URL(filePath: "\(sources)/\($0.key).git", directoryHint: .isDirectory) }
        store = RepoStore(
            layout: layout, git: git, cloneAddress: address, clock: clock,
            log: RecordingReviewsLog(log, log: records.writer),
            diskChanged: diskChanged, list: list)
        store.saved.openFiles = .inTests
        store.saved.eventLine = { [events] in events.record($0) }
    }

    // The work and sources folders of a set-up that many tests share, made once per test process.
    // The first test to ask for a key runs make on a fixture of its own and keeps an image of
    // those two folders and make's result, and every test then gets a fresh copy of the image in
    // its own root, along with that result. The set-up's ten or so git runs cost about a second
    // a test in the sandbox, so this way only the first test pays for them. The config of a bare
    // source names the work repository it was cloned from, so the copy names its own instead.
    // The waits on the set-up are plain awaits, not ended(): every test that asks for the key
    // waits on the same task, so passing one test's cancel on would fail all the others.
    func shared<Value: Sendable>(
        _ key: String, make: @escaping @MainActor (RepoFixture) async throws -> Value
    ) async throws -> Value {
        let made: SharedSetup
        if let task = sharedSetups[key] {
            made = try await task.value
        } else {
            let task = Task { @MainActor () throws -> SharedSetup in
                let template = try RepoFixture()
                defer { template.folder.remove() }
                let value = try await make(template)
                let image = try FolderImage(of: template.root, folders: ["work", "sources"])
                return SharedSetup(root: template.root, image: image, value: value)
            }
            sharedSetups[key] = task
            do {
                made = try await task.value
            } catch {
                sharedSetups[key] = nil
                throw error
            }
        }
        let (old, new) = (Data(made.root.utf8), Data(root.utf8))
        try made.image.editing { path, data in
            path.hasSuffix(".git/config") ? data.replacing(old, with: new) : nil
        }.write(to: root)
        return try #require(made.value as? Value)
    }

    // A new start of Bifrost on the same folders. The runner is the real one, unless a test has its
    // own.
    func restart(runner: any CommandRunner = ProcessRunner()) -> RepoStore {
        let git = RepoGit(
            path: testGit, environment: env, layout: layout, identity: GitTestRepo.identity,
            localRemotesForTestHome: true, runner: runner)
        let store = RepoStore(
            layout: layout, git: git, cloneAddress: address, clock: clock,
            log: RecordingReviewsLog(log, log: records.writer))
        store.saved.openFiles = .inTests
        return store
    }

    // A bare source repository for the repository, with one commit of the files. The result is
    // the commit.
    @discardableResult
    func source(_ repo: RepoName, files: [String: String] = ["a.txt": "one\n"]) async throws
        -> CommitID
    {
        let work = root + "/work/" + repo.key
        let bare = root + "/sources/" + repo.key + ".git"
        let fm = FileManager.default
        try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        try await setup(["init", "-q"], in: work)
        for (path, text) in files {
            let file = work + "/" + path
            try fm.createDirectory(
                atPath: (file as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try text.write(toFile: file, atomically: false, encoding: .utf8)
        }
        try await setup(["add", "-A"], in: work)
        try await setup(["commit", "-q", "-m", "one"], in: work)
        try fm.createDirectory(
            atPath: (bare as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try await setup(["clone", "-q", "--bare", work, bare], in: root)
        // A local source serves a partial clone, and the objects that a later command asks for,
        // as GitHub does.
        try await setup(["config", "uploadpack.allowFilter", "true"], in: bare)
        try await setup(["config", "uploadpack.allowAnySHA1InWant", "true"], in: bare)
        let head = await ProcessRunner().run(
            Command(testGit, ["-C", work, "rev-parse", "HEAD"], environment: env,
                timeout: .seconds(30)))
        return try #require(CommitID(head.stdout.trimmed()))
    }

    // A new commit of the files on the last commit of the source of the repository, at
    // refs/pull/<number>/head of the source. The result is the commit.
    func pullHead(_ repo: RepoName, number: Int, files: [String: String]) async throws
        -> CommitID
    {
        let work = root + "/work/" + repo.key
        for (path, text) in files {
            try text.write(toFile: work + "/" + path, atomically: false, encoding: .utf8)
        }
        try await setup(["add", "-A"], in: work)
        try await setup(["commit", "-q", "-m", "next"], in: work)
        try await setup(
            [
                "push", "-q", root + "/sources/" + repo.key + ".git",
                "HEAD:refs/pull/\(number)/head",
            ],
            in: work)
        let head = await gitOutput(["rev-parse", "HEAD"], in: work)
        return try #require(CommitID(head))
    }

    // A git command of the set-up, with plain git, as the user would run it.
    func setup(_ args: [String], in dir: String) async throws {
        // A commit leaves git's own maintenance running in the folder for a moment, and a copy that
        // a program stands in isn't deleted (OpenFiles).
        let identity = [
            "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c",
            "init.defaultBranch=main", "-c", "maintenance.auto=false",
        ]
        let result = await ProcessRunner().run(
            Command(
                testGit, identity + ["-C", dir] + args, environment: env,
                timeout: .seconds(30)))
        try #require(result.succeeded, "git \(args.joined(separator: " ")): \(result.stderr)")
    }

    func clone(_ repo: RepoName) -> String { layout.clone(repo).path(percentEncoded: false) }

    // The temporary folders of the clones of the repository (<clone>~cloning-<hex>), and the
    // folder <clone>~cloning of an earlier version.
    func temporaryFolders(_ repo: RepoName) -> [String] {
        let path = String(clone(repo).dropLast())
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
        return entries.filter { $0.hasPrefix(name + "~cloning") }
    }

    // True when the clock of git sleeps to the end of the grace of a stop: the SIGTERM went, and
    // git, which ignores it, still runs.
    func graceSleeps() -> Bool {
        guard let gitClock else { return false }
        return gitClock.nextDeadline == gitClock.now.advanced(by: RepoGit.stopGrace)
    }

    // Stop the clones of the store: wait for the grace of the SIGTERM, end it (SIGKILL), and wait
    // for the end of the stop.
    func stop(_ store: RepoStore) async {
        let stopping = Task { await store.clones.cancelClones() }
        if let gitClock {
            await waitUntil { graceSleeps() }
            gitClock.advance(by: RepoGit.stopGrace)
        }
        await ended(stopping)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    // The mode bits of the item at the path.
    func mode(_ path: String) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.posixPermissions] as? Int) ?? -1
    }

    // The output of a plain git command in the folder.
    func gitOutput(_ args: [String], in dir: String) async -> String {
        await ProcessRunner().run(
            Command(testGit, ["-C", dir] + args, environment: env, timeout: .seconds(30))
        ).stdout.trimmed()
    }

    // The inode number of the item at the path (not of the item that a link names).
    func inode(_ path: String) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.systemFileNumber] as? Int) ?? -1
    }

    // True when a folder (not a link) is at the path.
    func isFolder(_ path: String) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }
}

// A set-up of RepoFixture.shared: the root it was made in, the image of its work and sources
// folders and the result of its make.
private struct SharedSetup: Sendable {
    var root: String
    var image: FolderImage
    var value: any Sendable
}

// The set-ups that the tests of this process share, by key. A set-up that fails is dropped, so
// the next test makes it again.
@MainActor private var sharedSetups: [String: Task<SharedSetup, any Error>] = [:]
