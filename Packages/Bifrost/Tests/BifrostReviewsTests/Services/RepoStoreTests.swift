// The repo store of Reviews (docs/behaviour/reviews.md, "Clones and trust") with the real git.
// The source of each clone is a local bare repository in a temporary folder, through the clone
// address that the test gives. The app gives only GitHub addresses. HOME is the temporary folder,
// and git reads no config of the user and no config of the system.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Synchronization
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
    // after each change of a copy's folders, and list reads a folder.
    init(
        runner: any CommandRunner = ProcessRunner(), holding: Bool = false,
        diskChanged: @escaping @Sendable () -> Void = {},
        list: FolderRead? = nil
    ) throws {
        folder = try TemporaryFolder()
        self.holding = holding ? try HoldingGit(in: folder) : nil
        let gitClock = holding ? ManualClock() : nil
        self.gitClock = gitClock
        let runner = gitClock.map { ProcessRunner(clock: $0) } ?? runner
        root = folder.realPath
        env = [
            "PATH": "/usr/bin:/bin", "HOME": root, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": testGitConfig,
        ]
        layout = ReviewsLayout(
            folder: URL(filePath: root + "/reviews", directoryHint: .isDirectory))
        git = RepoGit(
            path: self.holding?.path ?? testGit, environment: env, layout: layout,
            identity: GitTestRepo.identity, localRemotesForTestHome: true, runner: runner)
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
        let stopping = Task { await store.cancelClones() }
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

private func repo(_ text: String) throws -> RepoName { try #require(RepoName(text)) }

// A mark that a task sets when it ends.
@MainActor
private final class Done {
    var value = false
}

// A runner of the real git that counts its runs.
private final class RunCounter: CommandRunner {
    private let count = Mutex(0)
    private let inner = ProcessRunner()

    var runs: Int { count.withLock { $0 } }

    func run(_ command: Command) async -> ExecResult {
        count.withLock { $0 += 1 }
        return await inner.run(command)
    }
}

// Real git, except that the first clones drop halfway and leave a file behind.
private final class DroppingGit: CommandRunner {
    private let state: Mutex<(clones: Int, drops: Int)>
    private let inner = ProcessRunner()

    init(_ drops: Int) { state = Mutex((0, drops)) }

    var clones: Int { state.withLock { $0.clones } }

    func run(_ command: Command) async -> ExecResult {
        guard command.arguments.contains("clone") else { return await inner.run(command) }
        let isDropped = state.withLock {
            $0.clones += 1
            return $0.clones <= $0.drops
        }
        guard isDropped, let folder = command.directory else { return await inner.run(command) }
        FileManager.default.createFile(atPath: folder + "/half", contents: nil)
        return ExecResult(
            .exited(128),
            stderr: "Cloning into '.'...\nReceiving objects:  9% (1/11)\r"
                + "error: RPC failed; curl 56\nfatal: early EOF\n")
    }
}

// The tests run real git, a second or two of process starts each, so they sit in lanes: a
// lane runs its tests one at a time and the lanes run side by side. Each test makes its own
// fixture in its own folder and none of them uses the shared set-up, so the lanes share nothing.
@MainActor
@Suite("the repo store of Reviews", .testTimeLimit, .tags(.realProcess))
struct RepoStoreTests {
    @MainActor @Suite("a clone, its worktree and the changes in it", .serialized)
    struct Worktrees {}
    @MainActor @Suite("the input and round folders of a PR", .serialized)
    struct Folders {}
    @MainActor @Suite("a worktree that stays for the next round", .serialized)
    struct Places {}
    @MainActor @Suite("the checks before a copy is kept or dropped", .serialized)
    struct Checks {}
    @MainActor @Suite("a failed, stopped or removed clone, and the hooks", .serialized)
    struct Clones {}
}

extension RepoStoreTests.Worktrees {
    // The clone is in lower case below the repos folder, with no checkout (no file of the
    // repository in the folder) and no blobs (a partial clone with the blob filter).
    @Test func aCloneHasNoCheckoutAndNoBlobs() async throws {
        let counter = RunCounter()
        let f = try RepoFixture(runner: counter)
        defer { f.folder.remove() }
        let name = try repo("Owner-A/Repo-A")
        try await f.source(name, files: ["a.txt": "one\n", "dir/b.txt": "two\n"])
        try await f.store.ensureClone(name)
        let clone = f.clone(name)
        #expect(clone.hasSuffix("/reviews/repos/owner-a/repo-a/"))
        #expect(f.exists(clone + ".git/HEAD"))
        let entries = try FileManager.default.contentsOfDirectory(atPath: clone)
        #expect(entries == [".git"])
        #expect(
            await f.gitOutput(["config", "--get", "remote.origin.partialclonefilter"], in: clone)
                == "blob:none")
        // No blob is in the clone: each object is a commit or a tree.
        let kinds = await f.gitOutput(
            ["cat-file", "--batch-all-objects", "--batch-check=%(objecttype)"], in: clone)
        #expect(Set(kinds.split(separator: "\n")) == ["commit", "tree"])
        #expect(f.mode(clone) & 0o077 == 0)
        #expect(f.temporaryFolders(name).isEmpty)
        #expect(await f.store.hasClone(name))
        // A second call finds the clone and runs no git.
        let runs = counter.runs
        try await f.store.ensureClone(name)
        #expect(counter.runs == runs)
    }

    // The worktree of a PR is detached at the head, in <clone>/.bifrost-worktrees/<number>, with
    // mode 0700, and its admin folder is the folder that RepoGit pins.
    @Test func theWorktreeIsDetachedAtTheHead() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.prepareWorktree(pr, head: head)
        let path = worktree.path(percentEncoded: false)
        #expect(path.hasSuffix("/repos/owner-a/repo-a/.bifrost-worktrees/7/"))
        #expect(
            try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "one\n")
        #expect(await f.gitOutput(["rev-parse", "HEAD"], in: path) == head.hex)
        #expect(await f.gitOutput(["symbolic-ref", "-q", "HEAD"], in: path).isEmpty)
        #expect(f.exists(GitPlace.adminFolder(pr, f.layout) + "/gitdir"))
        #expect(f.mode(path) & 0o077 == 0)
        // A second prepare makes the worktree again, with the same admin folder.
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        let again = try await f.store.prepareWorktree(pr, head: head)
        #expect(again == worktree)
        #expect(
            try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "one\n")
        let status = await f.git.run(.status, in: .worktree(pr))
        #expect(status.succeeded)
    }

    // Discard these changes counts each file the question named, then puts them back: a changed
    // file, a new one and a deleted one. A changed .git file goes back too, and a file that git
    // ignores stays.
    @Test func aDiscardCountsAndPutsBackEachChange() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(
            name, files: ["a.txt": "one\n", "b.txt": "two\n", ".gitignore": "*.log\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        let gitFile = try String(contentsOfFile: path + ".git", encoding: .utf8)
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        try "log\n".write(toFile: path + "d.log", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "b.txt")
        try "gitdir: /tmp/elsewhere\n".write(
            toFile: path + ".git", atomically: false, encoding: .utf8)
        #expect(await f.store.discardAll(pr, to: head))
        let entries = try FileManager.default.contentsOfDirectory(atPath: path).sorted()
        #expect(entries == [".git", ".gitignore", "a.txt", "b.txt", "d.log"])
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "one\n")
        #expect(try String(contentsOfFile: path + ".git", encoding: .utf8) == gitFile)
        #expect(await f.store.discardAll(pr, to: head))
        #expect(f.log.values == [.worktreeReset(pr, changes: 3), .worktreeReset(pr, changes: 0)])
    }

    // The changes of a request session for the check of its result: each changed, new (also in a
    // new folder) and deleted file by its full path in the worktree, and no ignored file.
    @Test func theChangedPathsAreEachChangeOfTheSession() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(
            name, files: ["a.txt": "one\n", "b.txt": "two\n", ".gitignore": "*.log\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        #expect(await f.store.changedPaths(pr) == [])
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try FileManager.default.createDirectory(
            atPath: path + "src/new", withIntermediateDirectories: true)
        try "new\n".write(toFile: path + "src/new/c.txt", atomically: false, encoding: .utf8)
        try "log\n".write(toFile: path + "d.log", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "b.txt")
        #expect(await f.store.changedPaths(pr) == ["a.txt", "b.txt", "src/new/c.txt"])
        // A path that starts with a combining mark keeps the mark.
        let marked = "\u{301}e.txt"
        try "mark\n".write(toFile: path + marked, atomically: false, encoding: .utf8)
        let changed = try #require(await f.store.changedPaths(pr))
        #expect(changed.contains(marked) && !changed.contains("e.txt") && changed.count == 4)
    }

    // The safety net of the worktree: a change counts as a change of a person until Bifrost
    // knows it, from the end of the turn of a round (markLeftovers) or a reset. A later write to
    // a known file, and a new file, count again. With no worktree in its place there is none.
    @Test func unknownChangesAreTheChangesThatNoRoundMade() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n", "b.txt": "two\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        #expect(await f.store.unknownChanges(pr) == [])
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        #expect(await f.store.unknownChanges(pr) == [])
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "b.txt")
        #expect(await f.store.unknownChanges(pr) == ["a.txt", "b.txt"])
        // The turn of a round ends: its changes are known.
        await f.store.markLeftovers(pr, only: ["a.txt", "b.txt"])
        #expect(await f.store.unknownChanges(pr) == [])
        // A person changes the file again, and adds a file.
        try "person, later\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        #expect(await f.store.unknownChanges(pr) == ["a.txt", "c.txt"])
        // A reset makes the worktree as Bifrost knows it.
        #expect(await f.store.discardAll(pr, to: head))
        #expect(await f.store.unknownChanges(pr) == [])
    }

    // A turn owns only the files its result lists, so a file that somebody saved while it ran
    // counts as theirs. A listed file that didn't change adds nothing.
    @Test func aTurnOwnsOnlyTheFilesItLists() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n", "b.txt": "two\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "person\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        await f.store.markTurn(pr, listed: ["a.txt", "b.txt"])
        #expect(f.store.hasRecord(pr))
        #expect(await f.store.unknownChanges(pr) == ["c.txt"])
        #expect(await f.store.resetIfKnown(pr) == false)
        #expect(f.exists(path + "c.txt"))
        try FileManager.default.removeItem(atPath: path + "c.txt")
        #expect(await f.store.resetIfKnown(pr))
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "one\n")
    }

    // A file that git ignores is never among the changes, and nothing after a round takes it.
    @Test func aFileThatGitIgnoresIsNoChange() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n", ".gitignore": ".env\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        try "KEY=1\n".write(toFile: path + ".env", atomically: false, encoding: .utf8)
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        #expect(await f.store.changedPaths(pr) == ["a.txt"])
        await f.store.markTurn(pr, listed: ["a.txt", ".env"])
        #expect(await f.store.unknownChanges(pr) == [])
        #expect(await f.store.resetIfKnown(pr))
        #expect(await f.store.changedPaths(pr) == [])
        #expect(try String(contentsOfFile: path + ".env", encoding: .utf8) == "KEY=1\n")
    }

    // putBack puts a round's held files back to the head: a changed file comes back, a deleted one
    // returns and a new one goes, while a file a person edited since the turn's record stays. One
    // path that fails doesn't stop the rest and comes back for the Event log, and with no record,
    // or a worktree off the head, nothing changes.
    @Test func putBackRestoresOnlyTheRoundsHeldFiles() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(
            name, files: ["a.txt": "one\n", "b.txt": "two\n", "c.txt": "three\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        func text(_ file: String) -> String? {
            try? String(contentsOfFile: path + file, encoding: .utf8)
        }
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        #expect(await f.store.putBack(pr, paths: ["a.txt"], to: head) == [])
        #expect(text("a.txt") == "round\n")
        try FileManager.default.removeItem(atPath: path + "b.txt")
        try "round\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "d.txt", atomically: false, encoding: .utf8)
        try FileManager.default.createDirectory(
            atPath: path + "locked", withIntermediateDirectories: true)
        try "new\n".write(toFile: path + "locked/n.txt", atomically: false, encoding: .utf8)
        await f.store.markLeftovers(
            pr, only: ["a.txt", "b.txt", "c.txt", "d.txt", "locked/n.txt"])
        // A person edits c.txt after the turn, and locked's folder can't lose its file.
        try "person\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: path + "locked")
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: path + "locked")
        }
        let other = try #require(CommitID(String(repeating: "e", count: 40)))
        #expect(await f.store.putBack(pr, paths: ["a.txt"], to: other) == [])
        #expect(text("a.txt") == "round\n")
        let failed = await f.store.putBack(
            pr, paths: ["a.txt", "b.txt", "c.txt", "d.txt", "locked/n.txt"], to: head)
        #expect(failed == ["locked/n.txt"])
        #expect(text("a.txt") == "one\n" && text("b.txt") == "two\n")
        #expect(text("c.txt") == "person\n" && text("d.txt") == nil)
        #expect(await f.store.changedPaths(pr) == ["c.txt", "locked/n.txt"])
        #expect(
            ProposalTexts.putBackFailedEvent(pr, failed)
                == "Reviews: Bifrost couldn't undo a proposed fix in its copy of owner-a/repo-a#7, "
                + "so these files are still changed there: locked/n.txt.")
    }

    // A reset after a round runs only when the worktree has no change that no round made: a
    // change of a person keeps the whole worktree, and with only known changes the reset runs.
    @Test func resetIfKnownKeepsTheChangesOfAPerson() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        await f.store.markLeftovers(pr, only: ["a.txt"])
        try "person\n".write(toFile: path + "b.txt", atomically: false, encoding: .utf8)
        #expect(await f.store.resetIfKnown(pr) == false)
        #expect(await f.store.changedPaths(pr) == ["a.txt", "b.txt"])
        try FileManager.default.removeItem(atPath: path + "b.txt")
        #expect(await f.store.resetIfKnown(pr))
        #expect(await f.store.changedPaths(pr) == [])
    }

    // A commit that did not reach GitHub goes back to changes: HEAD and the index go to the
    // head, and the files of the commit stay. A worktree at the head stays as it is.
    @Test func uncommitKeepsTheFilesOfTheCommit() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        try "own\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        #expect(await f.git.run(.add(["a.txt", "c.txt"]), in: .worktree(pr)).succeeded)
        #expect(await f.git.run(.commit(message: "own: change"), in: .worktree(pr)).succeeded)
        let made = try #require(await f.store.worktreeHead(pr))
        #expect(made != head)
        #expect(await f.store.changedPaths(pr) == [])
        await f.store.uncommit(pr, to: head)
        #expect(await f.store.worktreeHead(pr) == head)
        #expect(await f.store.changedPaths(pr) == ["a.txt", "c.txt"])
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "own\n")
        await f.store.uncommit(pr, to: head)
        #expect(await f.store.worktreeHead(pr) == head)
        #expect(await f.store.changedPaths(pr) == ["a.txt", "c.txt"])
    }
}

extension RepoStoreTests.Folders {
    // The input folder of a PR is empty with mode 0700 at each call. When the request goes, the
    // worktree and the input folder go, and git forgets the worktree. The clone stays.
    @Test func aGoneRequestRemovesItsWorktreeAndInputFolder() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name)
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        let input = try await f.store.roundFolder(pr).path(percentEncoded: false)
        #expect(input.hasSuffix("/repos/owner-a/repo-a/.bifrost-io/7/"))
        #expect(f.mode(input) == 0o700)
        try "{}".write(toFile: input + "result.json", atomically: false, encoding: .utf8)
        #expect(try await f.store.roundFolder(pr).path(percentEncoded: false) == input)
        #expect(try FileManager.default.contentsOfDirectory(atPath: input).isEmpty)
        try "{}".write(toFile: input + "input.json", atomically: false, encoding: .utf8)
        // The fetch of a PR leaves this ref, and a copy counts as clean only with it.
        try await f.setup(["update-ref", "refs/bifrost/pr/7", head.hex], in: f.clone(name))
        #expect(await f.store.saved.setAside(pr, withInput: true) == .free)
        await f.store.saved.idle()
        #expect(!f.exists(worktree))
        #expect(!f.exists(input))
        #expect(!f.exists(GitPlace.adminFolder(pr, f.layout)))
        #expect(f.exists(f.clone(name) + ".git/HEAD"))
        // A second time finds nothing.
        #expect(await f.store.saved.setAside(pr, withInput: true) == .free)
        #expect(await f.store.saved.list().isEmpty)
    }

    // The round folder of a PR has mode 0700 and is empty at the start of each round. Bifrost's own
    // files go, with the build folder, and anything else in there is saved, as it can be a file
    // that you asked the session for.
    @Test func theRoundFolderLosesTheFilesOfTheLastRoundAndSavesYours() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let folder = try await f.store.roundFolder(pr)
        let path = folder.path(percentEncoded: false)
        #expect(path.hasSuffix("/repos/owner-a/repo-a/.bifrost-io/7/"))
        #expect(f.mode(path) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        let last = RoundFiles(folder: folder, token: "0f8a2c1e-5b7d-4c3a-9e21-6d4b8f0a1c2e")
        try "{}".write(to: last.result, atomically: false, encoding: .utf8)
        try FileManager.default.createDirectory(
            atPath: path + "build/debug", withIntermediateDirectories: true)
        try "x".write(toFile: path + "build/debug/a.o", atomically: false, encoding: .utf8)
        #expect(await f.store.readResult(at: last.result, limit: 10) == .data(Data("{}".utf8)))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        #expect(try await f.store.roundFolder(pr) == folder)
        #expect(await f.store.saved.list().isEmpty)
        #expect(f.mode(path) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        #expect(await f.store.readResult(at: last.result, limit: 10) == .missing)
        try "{}".write(to: last.result, atomically: false, encoding: .utf8)
        try "mine".write(toFile: path + "notes.md", atomically: false, encoding: .utf8)
        #expect(try await f.store.roundFolder(pr) == folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        #expect(f.mode(path) == 0o700)
        let saved = await f.store.saved.list()
        #expect(saved.map(\.reasons) == [[CopyReason(.input, ["notes.md"])]])
        let kept = try #require(saved.first?.folder?.plainPath)
        #expect(try String(contentsOfFile: kept + "/notes.md", encoding: .utf8) == "mine")
        #expect(try FileManager.default.contentsOfDirectory(atPath: kept) == ["notes.md"])
    }

    // A link in the round folder goes or is saved as a link, and so does one at the place of the
    // round folder. What it names stays as it is, and a new folder takes the place.
    @Test func aLinkInTheRoundFolderGoesAsALink() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let outside = f.root + "/outside"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try "keep".write(toFile: outside + "/keep.txt", atomically: false, encoding: .utf8)
        let outsideMode = f.mode(outside)
        let path = try await f.store.roundFolder(pr).path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(
            atPath: path + "result-0f8a2c1e5b7d.json", withDestinationPath: outside + "/keep.txt")
        try FileManager.default.createSymbolicLink(
            atPath: path + "dir", withDestinationPath: outside)
        _ = try await f.store.roundFolder(pr)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        #expect(f.exists(outside + "/keep.txt"))
        #expect(await f.store.saved.list().map(\.reasons) == [[CopyReason(.input, ["dir"])]])
        // A link at the place of the round folder.
        let plain = String(path.dropLast())
        try FileManager.default.removeItem(atPath: plain)
        try FileManager.default.createSymbolicLink(atPath: plain, withDestinationPath: outside)
        _ = try await f.store.roundFolder(pr)
        #expect(f.isFolder(plain))
        #expect(f.mode(plain) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: plain).isEmpty)
        #expect(f.exists(outside + "/keep.txt"))
        #expect(f.mode(outside) == outsideMode)
        #expect(await f.store.saved.list().count == 2)
    }
}

extension RepoStoreTests.Places {
    // A worktree of the PR that is in its place stays for the next round: the same folder moves
    // to the new head, a file that the last round added goes, and its .git file is written again.
    @Test func placeWorktreeKeepsTheFolderAndMovesItToTheNewHead() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let first = try await f.source(name, files: ["a.txt": "one\n"])
        let second = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let fetched = try await f.store.fetchPR(pr, base: try #require(BranchName("main")))
        #expect(fetched.head == second)
        // With no worktree, the place makes it.
        let made = try await f.store.placeWorktree(pr, head: first)
        #expect(made == .made(f.layout.worktree(name, number: 7)) && !made.isKept)
        let path = made.url.path(percentEncoded: false)
        let gitFile = try String(contentsOfFile: path + ".git", encoding: .utf8)
        let inode = f.inode(path)
        try "new\n".write(toFile: path + "new.txt", atomically: false, encoding: .utf8)
        await f.store.markTurn(pr, listed: ["new.txt"])
        try "gitdir: /tmp/elsewhere\n".write(
            toFile: path + ".git", atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let kept = try await f.store.placeWorktree(pr, head: second)
        #expect(kept == .kept(made.url) && kept.isKept && kept.url == made.url)
        #expect(f.inode(path) == inode)
        #expect(await f.gitOutput(["rev-parse", "HEAD"], in: path) == second.hex)
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "two\n")
        #expect(!f.exists(path + "new.txt"))
        #expect(try String(contentsOfFile: path + ".git", encoding: .utf8) == gitFile)
        #expect(f.mode(path) == 0o700)
        // Only a worktree that was there and that placeWorktree made again gets a log line.
        #expect(!f.log.values.contains(.worktreeMadeAgain(pr)))
    }

    // Two branches that merged each other have two merge bases. The fetch gives both, and the diff
    // starts at the first, as it did when git was asked for one.
    @Test func aFetchGivesEveryMergeBase() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let first = try await f.source(name, files: ["a.txt": "one\n"]).hex
        let work = f.root + "/work/" + name.key
        func commit(_ name: String, _ parents: String...) async -> String {
            await f.gitOutput(
                [
                    "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                    "commit-tree", "HEAD^{tree}", "-m", name,
                ] + parents.flatMap { ["-p", $0] }, in: work)
        }
        let (left, right) = (await commit("left", first), await commit("right", first))
        let base = await commit("base", left, right)
        let head = await commit("head", right, left)
        try await f.setup(
            [
                "push", "-q", f.root + "/sources/" + name.key + ".git",
                "\(base):refs/heads/main", "\(head):refs/pull/7/head",
            ], in: work)
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let fetched = try await f.store.fetchPR(pr, base: try #require(BranchName("main")))
        #expect(fetched.head.hex == head && fetched.base.hex == base)
        #expect(Set(fetched.mergeBases.map(\.hex)) == [left, right])
        #expect(fetched.mergeBase == fetched.mergeBases.first)
    }

    // A kept worktree needs a reset that worked. With a lock file in its admin folder, git can't
    // reset it: at the same head the change of the last round would stay, and at a new head
    // HEAD would not move. Each time, placeWorktree makes the worktree again and logs it.
    @Test func placeWorktreeMakesTheWorktreeAgainWhenTheResetFails() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let first = try await f.source(name, files: ["a.txt": "one\n"])
        let second = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        _ = try await f.store.fetchPR(pr, base: try #require(BranchName("main")))
        let worktree = try await f.store.placeWorktree(pr, head: first).url
        let path = worktree.path(percentEncoded: false)
        let lock = GitPlace.adminFolder(pr, f.layout) + "/index.lock"
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        #expect(try await f.store.placeWorktree(pr, head: first) == .made(worktree))
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "one\n")
        #expect(!f.exists(lock))
        #expect(f.log.values.filter { $0 == .worktreeMadeAgain(pr) }.count == 1)
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        #expect(try await f.store.placeWorktree(pr, head: second) == .made(worktree))
        #expect(await f.gitOutput(["rev-parse", "HEAD"], in: path) == second.hex)
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "two\n")
        #expect(f.log.values.filter { $0 == .worktreeMadeAgain(pr) }.count == 2)
    }

    // A discard that git can't do (a lock file in the admin folder) takes nothing, and the files
    // still count as the person's. With the lock gone it takes the changed and the new file, and
    // the ignored one stays.
    @Test func aFailedDiscardTakesNothing() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n", ".gitignore": "*.log\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "new.txt", atomically: false, encoding: .utf8)
        try "log\n".write(toFile: path + "d.log", atomically: false, encoding: .utf8)
        let lock = GitPlace.adminFolder(pr, f.layout) + "/index.lock"
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        #expect(await f.store.discardAll(pr, to: head) == false)
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "changed\n")
        #expect(f.exists(path + "new.txt") && f.exists(path + "d.log"))
        #expect(await f.store.unknownChanges(pr) == ["a.txt", "new.txt"])
        try FileManager.default.removeItem(atPath: lock)
        #expect(await f.store.discardAll(pr, to: head))
        #expect(!f.exists(path + "new.txt") && f.exists(path + "d.log"))
        #expect(try String(contentsOfFile: path + "a.txt", encoding: .utf8) == "one\n")
    }

    // A worktree whose admin folder is damaged is never deleted: it moves to the saved copies with
    // its files, and the worktree is made again at the head.
    @Test func aFolderThatIsNotTheClonesMovesAsideWithItsFiles() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.prepareWorktree(pr, head: head)
        let path = worktree.path(percentEncoded: false)
        try "work\n".write(toFile: path + "mine.txt", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: GitPlace.adminFolder(pr, f.layout) + "/gitdir")
        #expect(!f.git.belongsToClone(pr))
        #expect(try await f.store.placeWorktree(pr, head: head) == .made(worktree))
        #expect(!f.exists(path + "mine.txt") && f.git.belongsToClone(pr))
        let kept = try #require(await f.store.saved.list().first?.folder?.plainPath)
        #expect(try String(contentsOfFile: kept + "/mine.txt", encoding: .utf8) == "work\n")
    }
}

extension RepoStoreTests.Checks {
    // The commit of a PR that reached the clone only through refs/bifrost/pr/<number> (a pull
    // head, no branch) is on GitHub. A commit of the copy is not, also after a reset left it
    // behind.
    @Test func theCopyHoldsACommitThatGitHubLacksOnlyWithALocalCommit() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.ensureClone(name)
        let head = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        // The fetch of the PR gives refs/bifrost/pr/7, and no remote branch holds the head.
        let fetched = try await f.store.fetchPR(pr, base: try #require(BranchName("main")))
        #expect(fetched.head == head)
        let path = try await f.store.prepareWorktree(pr, head: head).path(percentEncoded: false)
        #expect(await f.store.saved.reasons(pr).isEmpty)
        try "local\n".write(toFile: path + "b.txt", atomically: false, encoding: .utf8)
        try await f.setup(["add", "-A"], in: path)
        try await f.setup(["commit", "-q", "-m", "local"], in: path)
        #expect(await f.store.saved.reasons(pr).map(\.kind) == [.commits])
        try await f.setup(["reset", "-q", "--hard", head.hex], in: path)
        #expect(await f.store.saved.reasons(pr).map(\.kind) == [.earlierCommits])
    }

    // A worktree that is not the clone's is made again at the head: one whose admin folder names
    // another folder, and a link at the place of the worktree, also when the link names the
    // worktree of the clone. The link goes, not the folder that it names.
    @Test func placeWorktreeMakesTheWorktreeAgainWhenItIsNotTheClones() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.prepareWorktree(pr, head: head)
        let path = worktree.path(percentEncoded: false)
        try "new\n".write(toFile: path + "new.txt", atomically: false, encoding: .utf8)
        try "\(f.root)/elsewhere/.git\n".write(
            toFile: GitPlace.adminFolder(pr, f.layout) + "/gitdir", atomically: false,
            encoding: .utf8)
        #expect(try await f.store.placeWorktree(pr, head: head) == .made(worktree))
        #expect(!f.exists(path + "new.txt"))
        #expect(await f.gitOutput(["rev-parse", "HEAD"], in: path) == head.hex)
        #expect(f.git.belongsToClone(pr))
        // The worktree moves out, and a link at its place names it. git still finds the
        // worktree through the link, but placeWorktree does not keep a link.
        let plain = String(path.dropLast())
        let outside = f.root + "/outside"
        try FileManager.default.moveItem(atPath: plain, toPath: outside)
        try FileManager.default.createSymbolicLink(atPath: plain, withDestinationPath: outside)
        #expect(f.git.belongsToClone(pr))
        #expect(try await f.store.placeWorktree(pr, head: head) == .made(worktree))
        #expect(f.isFolder(plain))
        #expect(f.exists(outside + "/a.txt"))
        #expect(await f.gitOutput(["rev-parse", "HEAD"], in: path) == head.hex)
    }
}

extension RepoStoreTests.Clones {
    // A failed clone leaves no folder and logs one line. The repository counts as failed for 1
    // hour on the clock, and a second failure in a row logs nothing more. A clone that works
    // clears the failure.
    @Test func aFailedCloneWaitsOneHour() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/missing")
        #expect(!f.store.failedRecently(name))
        await #expect(throws: RepoError.self) { try await f.store.ensureClone(name) }
        #expect(f.store.failedRecently(name))
        #expect(!f.exists(f.clone(name)))
        #expect(f.temporaryFolders(name).isEmpty)
        f.clock.advance(by: .seconds(3599))
        #expect(f.store.failedRecently(name))
        f.clock.advance(by: .seconds(1))
        #expect(!f.store.failedRecently(name))
        // A click tries at once, and a failure in a row logs no second line.
        await #expect(throws: RepoError.self) { try await f.store.ensureClone(name) }
        #expect(f.store.failedRecently(name))
        #expect(f.log.values.count == 1)
        guard case .cloneFailed(name, let error)? = f.log.values.first else {
            Issue.record("No line of the failed clone: \(f.log.values)")
            return
        }
        #expect(!error.message.isEmpty)
        try await f.source(name)
        #expect(await waitUntil { f.records.problems.count == 1 })
        try await f.store.ensureClone(name)
        #expect(!f.store.failedRecently(name))
        #expect(await waitUntil { f.records.problems.isEmpty })
    }

    // A stop of the clones ends the git of a clone that runs (SIGTERM through the process
    // runner, then SIGKILL at the end of the grace for a git that ignores SIGTERM) and returns
    // only after git ended and its temporary folder went. A stopped clone is no failure: it logs
    // nothing and needs no wait.
    @Test func aStopEndsTheCloneAndRemovesItsFolder() async throws {
        let f = try RepoFixture(holding: true)
        defer { f.folder.remove() }
        let holding = try #require(f.holding)
        let name = try repo("owner-a/repo-a")
        let cloning = Task { () -> RepoError? in
            do throws(RepoError) {
                try await f.store.ensureClone(name)
                return nil
            } catch {
                return error
            }
        }
        try #require(await waitUntil { holding.clones.count == 1 })
        let clone = try #require(holding.clones.first)
        #expect(clone.folder.hasPrefix(String(f.clone(name).dropLast()) + "~cloning-"))
        #expect(kill(clone.pid, 0) == 0)
        let gitClock = try #require(f.gitClock)
        let stopped = Done()
        let stopping = Task {
            await f.store.cancelClones()
            stopped.value = true
        }
        // The SIGTERM went, and git ignores it: the stop waits for the end of the grace.
        try #require(await waitUntil { f.graceSleeps() })
        for _ in 0..<20 { await Task.yield() }
        #expect(!stopped.value)
        #expect(kill(clone.pid, 0) == 0)
        gitClock.advance(by: RepoGit.stopGrace)
        await ended(stopping)
        #expect(kill(clone.pid, 0) != 0)
        #expect(!f.exists(clone.folder))
        #expect(f.temporaryFolders(name).isEmpty)
        #expect(await ended(cloning) == .cancelled)
        #expect(!f.store.failedRecently(name))
        #expect(f.log.values.isEmpty)
        #expect(!(await f.store.hasClone(name)))
    }

    // The window's Cancel ends one clone, for everybody who waits for it, and the next one in line
    // starts. The set-up leaves that repository alone, but asking again makes it.
    @Test func cancelEndsOneCloneAndTheNextStarts() async throws {
        let f = try RepoFixture(holding: true)
        defer { f.folder.remove() }
        let holding = try #require(f.holding)
        let (a, b) = (try repo("owner-a/repo-a"), try repo("owner-b/repo-b"))
        let first = [asking(f, a), asking(f, a)]
        try #require(await waitUntil { holding.clones.count == 1 })
        #expect(f.store.progress[a] == .starting)
        let second = asking(f, b)
        // One that waits for its turn isn't the one that's cancelled.
        f.store.cancelClone(b)
        f.store.cancelClone(a)
        for task in first { #expect(await ended(task) == .cancelled) }
        #expect(f.store.failedRecently(a) && f.log.values.isEmpty)
        try #require(await waitUntil { f.graceSleeps() })
        try #require(f.gitClock).advance(by: RepoGit.stopGrace)
        try #require(await waitUntil { holding.clones.count == 2 })
        #expect(f.temporaryFolders(a).isEmpty && f.temporaryFolders(b).count == 1)
        #expect(f.store.progress[a] == nil && f.store.progress[b] == .starting)
        await f.stop(f.store)
        #expect(await ended(second) == .cancelled)
        #expect(f.store.progress.isEmpty)
    }

    // Somebody goes down the list. A clone that still waits for its turn is dropped when nobody
    // wants it any more, one that somebody else waits for as well stays, and so does the one that
    // runs already.
    @Test func aCloneNobodyWaitsForIsNotMade() async throws {
        let f = try RepoFixture(holding: true)
        defer { f.folder.remove() }
        let holding = try #require(f.holding)
        let names = try ["a", "b", "c"].map { try repo("owner-a/repo-\($0)") }
        let running = asking(f, names[0])
        try #require(await waitUntil { holding.clones.count == 1 })
        let passed = asking(f, names[1])
        let shared = [asking(f, names[2]), asking(f, names[2])]
        for _ in 0..<20 { await Task.yield() }
        for task in [running, passed, shared[0]] { task.cancel() }
        #expect(await ended(passed) == .cancelled)
        #expect(await ended(shared[0]) == .cancelled)
        #expect(holding.clones.allSatisfy { kill($0.pid, 0) == 0 })
        f.store.cancelClone(names[0])
        #expect(await ended(running) == .cancelled)
        try #require(await waitUntil { f.graceSleeps() })
        try #require(f.gitClock).advance(by: RepoGit.stopGrace)
        try #require(await waitUntil { holding.clones.count == 2 })
        #expect(f.temporaryFolders(names[1]).isEmpty && f.temporaryFolders(names[2]).count == 1)
        await f.stop(f.store)
        #expect(await ended(shared[1]) == .cancelled)
        #expect(holding.clones.count == 2)
    }

    // A line that drops halfway gets one more try, in an empty folder, and a second drop is the
    // end. What it says is git's reason and not its progress.
    @Test(arguments: [1, 2]) func aCloneThatDropsIsTriedOnceMore(_ drops: Int) async throws {
        let runner = DroppingGit(drops)
        let f = try RepoFixture(runner: runner)
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        try await f.source(name)
        let error = await asking(f, name).value
        #expect(runner.clones == 2)
        #expect(await f.store.hasClone(name) == (drops == 1))
        #expect(
            error?.message
                == (drops == 1
                    ? nil : "Bifrost couldn't copy owner-a/repo-a: error: RPC failed; curl 56"))
        #expect(f.temporaryFolders(name).isEmpty)
    }

    @Test func aFailedCloneSaysWhatItMeans() throws {
        let name = try repo("owner-a/repo-a")
        func text(_ stderr: String) -> String {
            RepoStore.cloneFailure(name, ExecResult(.exited(128), stderr: stderr))
        }
        #expect(
            text("Cloning into '.'...\nerror: RPC failed; curl 28 Operation too slow.")
                == "GitHub stopped answering while Bifrost copied owner-a/repo-a.")
        #expect(
            text("Cloning into '.'...\nfatal: repository 'https://github.com/o/r.git/' not found")
                == "Bifrost couldn't open owner-a/repo-a with your GitHub account.")
    }

    private func asking(_ f: RepoFixture, _ name: RepoName) -> Task<RepoError?, Never> {
        Task {
            do throws(RepoError) {
                try await f.store.ensureClone(name)
                return nil
            } catch {
                return error
            }
        }
    }

    // A new start (a second store on the same Reviews folder) clones into a new temporary folder
    // of its own, and removes the one that the earlier run left. So it never runs a second git
    // into the folder of a git that still runs.
    @Test func aNewStartNeverClonesIntoTheFolderOfAnotherGit() async throws {
        let f = try RepoFixture(holding: true)
        defer { f.folder.remove() }
        let holding = try #require(f.holding)
        let name = try repo("owner-a/repo-a")
        let first = Task { try? await f.store.ensureClone(name) }
        try #require(await waitUntil { holding.clones.count == 1 })
        let restarted = RepoStore(
            layout: f.layout, git: f.git, cloneAddress: f.address, clock: ManualClock(),
            log: Recorder<ReviewsLogEvent>())
        let second = Task { try? await restarted.ensureClone(name) }
        try #require(await waitUntil { holding.clones.count == 2 })
        let clones = holding.clones
        #expect(clones[0].folder != clones[1].folder)
        #expect(!f.exists(clones[0].folder))
        await f.stop(f.store)
        await f.stop(restarted)
        for clone in clones { #expect(kill(clone.pid, 0) != 0) }
        _ = await ended(first)
        _ = await ended(second)
        #expect(f.temporaryFolders(name).isEmpty)
    }

    // Remove all clones removes each folder below the repos folder, and nothing else of the
    // Reviews folder. The repos folder stays.
    @Test func removeAllClonesRemovesOnlyTheReposFolder() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let names = [try repo("owner-a/repo-a"), try repo("owner-b/repo-b")]
        for name in names {
            try await f.source(name)
            try await f.store.ensureClone(name)
        }
        let reviews = f.layout.folder.path(percentEncoded: false)
        try "{}".write(toFile: reviews + "state.json", atomically: false, encoding: .utf8)
        // A link in the repos folder to a folder outside it: the removal deletes the link only.
        let outside = f.root + "/outside"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try "keep".write(toFile: outside + "/keep.txt", atomically: false, encoding: .utf8)
        let reposRoot = f.layout.reposRoot.path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(
            atPath: reposRoot + "link", withDestinationPath: outside)
        #expect(try await f.store.removeAllClones().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: reposRoot).isEmpty)
        #expect(f.exists(reviews + "state.json"))
        #expect(f.exists(outside + "/keep.txt"))
        for name in names { #expect(!(await f.store.hasClone(name))) }
        // With no repos folder, the removal does nothing.
        try FileManager.default.removeItem(atPath: reposRoot)
        #expect(try await f.store.removeAllClones().isEmpty)
    }

    // A hook of the clone never runs: after the clone, a post-checkout hook in the .git/hooks
    // folder of the clone writes a marker file, and the checkout of the worktree runs no hook.
    @Test func noCommandRunsAHookOfTheRepo() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name)
        try await f.store.ensureClone(name)
        let hooks = f.clone(name) + ".git/hooks"
        let marker = f.root + "/hook-ran"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        for hook in ["post-checkout", "reference-transaction"] {
            let file = hooks + "/" + hook
            try "#!/bin/sh\ntouch '\(marker)'\n".write(
                toFile: file, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: file)
        }
        // A plain git checkout runs the hook, so the hook works.
        let control = f.root + "/control"
        try await f.setup(
            ["worktree", "add", "-q", "--detach", control, head.hex], in: f.clone(name))
        #expect(f.exists(marker))
        try FileManager.default.removeItem(atPath: marker)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        _ = try await f.store.prepareWorktree(pr, head: head)
        _ = await f.store.discardAll(pr, to: head)
        _ = await f.store.saved.setAside(pr, withInput: true)
        await f.store.saved.idle()
        #expect(!f.exists(marker))
    }

    // The device is not in the compare of two stamps: a volume can get another number after a
    // reboot. Another inode, size or time is a change.
    @Test func aStampWithAnotherDeviceIsTheSameStamp() throws {
        func stamp(device: Int = 16_777_234, inode: Int = 5, size: Int = 10) throws -> PathStamp {
            let list: [JSONValue] = [
                .int(1), .int(33_188), .int(device), .int(inode), .int(size), .int(100), .int(2),
                .int(100), .int(3),
            ]
            return try #require(PathStamp(stored: .array(list)))
        }
        #expect(try stamp() == stamp(device: 99))
        #expect(try stamp() != stamp(inode: 6))
        #expect(try stamp() != stamp(size: 11))
    }
}

extension RepoStore {
    // Discard every change that's in the copy now, as a question that named them all would.
    func discardAll(_ pr: PRKey, to head: CommitID) async -> Bool {
        await discard(pr, stamps(pr) ?? [:], to: head)
    }
}
