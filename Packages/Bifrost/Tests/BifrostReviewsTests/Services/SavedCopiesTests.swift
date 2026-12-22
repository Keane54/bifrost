import BifrostFoundation
import BifrostTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

// The end of a finished copy, with the real git and the real disk. Each test has a Reviews folder
// of its own.
@MainActor
@Suite("a finished copy", .testTimeLimit)
struct SavedCopiesTests {
    @MainActor @Suite("what keeps it", .testTimeLimit) struct Reasons {}
    @MainActor @Suite("while it goes", .testTimeLimit) struct Clearing {}
    @MainActor @Suite("after a stop", .testTimeLimit) struct Stops {}
    @MainActor @Suite("Remove all clones", .testTimeLimit) struct Clones {}
    @MainActor @Suite("a folder that can't be read", .testTimeLimit) struct Unread {}
    @MainActor @Suite("while a round uses it", .testTimeLimit) struct Rounds {}
}

// Runs a closure at each change of the disk.
private final class DiskHook: Sendable {
    private let step = Mutex<(@Sendable () -> Void)?>(nil)
    func onChange(_ step: (@Sendable () -> Void)?) { self.step.withLock { $0 = step } }
    func run() { step.withLock { $0 }?() }
}

// Makes the reads of some folders fail, or say that the folder changed (nil).
private final class ReadHook: Sendable {
    private let step = Mutex<(@Sendable (String) -> Result<[String]?, FileError>?)?>(nil)
    func onRead(_ step: @escaping @Sendable (String) -> Result<[String]?, FileError>?) {
        self.step.withLock { $0 = step }
    }
    func read(_ path: String) throws(FileError) -> [String]? {
        if let answer = step.withLock({ $0 })?(path) { return try answer.get() }
        return try RepoFolders.read(path)
    }
}

extension OpenFiles {
    // The sandbox of the tests refuses the folders of the real Claude Code and the real Bifrost, so
    // macOS doesn't say where a program is that works in there. None of them is a test's own, so
    // here, and only here, such a program is somewhere else.
    static let inTests = OpenFiles(
        folder: { elsewhere(readFolder($0)) }, file: { elsewhere(readFile($0, $1)) })

    private static func elsewhere(_ answer: Answer) -> Answer {
        if case .failed(EPERM) = answer { .path("") } else { answer }
    }
}

// A copy of PR 7 at its head.
@MainActor private struct Copy {
    let f: RepoFixture
    let runner = StepRunner()
    let hook = DiskHook()
    let reads = ReadHook()
    let pr: PRKey
    let head: CommitID
    var path: String { GitPlace.worktree(pr, f.layout) }
    var record: String { GitPlace.adminFolder(pr, f.layout) }
    var clone: String { f.clone(pr.repo) }
    var input: String { f.layout.inputFolder(pr.repo, number: 7).plainPath }
    var root: String { f.layout.savedRoot.plainPath }
    var saved: SavedCopies { f.store.saved }

    init(files: [String: String] = [:]) async throws {
        f = try RepoFixture(
            runner: runner, diskChanged: { [hook] in hook.run() },
            list: { [reads] path throws(FileError) in try reads.read(path) })
        let name = try #require(RepoName("owner-a/repo-a"))
        let base = ["a.txt": "one\n", "dir/b.txt": "two\n", ".gitignore": ".env\n.build/\n"]
        head = try await f.source(name, files: base.merging(files) { $1 })
        try await f.store.ensureClone(name)
        pr = try #require(PRKey(repo: name, number: 7))
        try await f.setup(["update-ref", "refs/bifrost/pr/7", head.hex], in: f.clone(name))
        _ = try await f.store.prepareWorktree(pr, head: head)
    }

    func write(_ file: String, _ text: String = "mine\n", in folder: String? = nil) throws {
        let path = (folder ?? path) + "/" + file
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    // A new copy at a commit with a submodule, which GitHub has.
    func addSubmodule() async throws {
        try await git("update-index", "--add", "--cacheinfo", "160000,\(head.hex),module")
        try await git("commit", "-q", "-m", "module")
        try FileManager.default.createDirectory(
            atPath: path + "/module", withIntermediateDirectories: false)
        let new = await f.gitOutput(["rev-parse", "HEAD"], in: path)
        try await git("update-ref", "refs/bifrost/pr/7", new, in: clone)
        _ = try await f.store.prepareWorktree(pr, head: try #require(CommitID(new)))
        await saved.idle()
        #expect(await saved.list().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path + "/module").isEmpty)
    }

    func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    func git(_ args: String..., in folder: String? = nil) async throws {
        try await f.setup(args, in: folder ?? path)
    }

    @discardableResult
    func commit(_ file: String) async throws -> String {
        try write(file)
        try await git("add", file)
        try await git("commit", "-q", "-m", file)
        return await f.gitOutput(["rev-parse", "HEAD"], in: path)
    }

    // Finish with the copy, and give what's saved once everything has settled.
    func finish(_ store: RepoStore? = nil) async -> [SavedCopy] {
        let saved = (store ?? f.store).saved
        #expect(await saved.setAside(pr, withInput: true) == .free)
        await saved.idle()
        return await saved.list()
    }

    // A new start of Bifrost on the same folders.
    func restart() async -> RepoStore {
        let store = RepoStore(
            layout: f.layout, git: f.git, cloneAddress: f.address, clock: ManualClock(),
            log: Recorder<ReviewsLogEvent>())
        store.saved.openFiles = .inTests
        store.saved.carryOn()
        await store.saved.idle()
        return store
    }

    // True when git has the commit after it cleaned up everything it can.
    func survives(_ commit: String) async throws -> Bool {
        try await git("reflog", "expire", "--expire=now", "--all", in: clone)
        try await git("gc", "-q", "--prune=now", in: clone)
        return await f.gitOutput(["cat-file", "-t", commit], in: clone) == "commit"
    }

    func savedRefs() async -> [String] {
        await f.gitOutput(["for-each-ref", "refs/bifrost/saved/"], in: clone)
            .split(separator: "\n").map(String.init)
    }

    // Nothing of the copy is left anywhere.
    func isGone() async -> Bool {
        let items = try? FileManager.default.contentsOfDirectory(atPath: root)
        let refs = await savedRefs()
        let records = try? FileManager.default.contentsOfDirectory(atPath: clone + ".git/worktrees")
        return !f.exists(path) && (items ?? []).isEmpty && refs.isEmpty
            && (records ?? []).isEmpty
    }
}

extension SavedCopiesTests.Reasons {
    // A copy with only what GitHub has goes, with Bifrost's own input and build folders, and
    // nothing tells you. The place is free for a new one.
    @Test func aCleanCopyIsDeleted() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("build/debug/app.o", in: c.input)
        try c.write("input-abc123.json", in: c.input)
        #expect(await c.finish().isEmpty)
        #expect(await c.isGone())
        #expect(!c.f.exists(c.input) && c.f.events.values.isEmpty)
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        #expect(await c.f.store.hasWorktree(c.pr))
    }

    // Every copy of some repositories has a submodule that nobody checked out, or LFS files. With
    // nothing else in it, such a copy goes like any other. This Mac needs no git-lfs for it: git
    // sees the pointers either way.
    @Test(arguments: ["submodule", "lfs"])
    func aCleanCopyWithASubmoduleOrLFSIsDeleted(_ kind: String) async throws {
        let pointer = """
            version https://git-lfs.github.com/spec/v1
            oid sha256:24770ca8aaaf40e244a954416ed736a0b7966435d9c140437663fe8984697065
            size 7

            """
        let c = try await Copy(
            files: kind == "lfs"
                ? [".gitattributes": "*.bin filter=lfs -text\n", "x.bin": pointer] : [:])
        defer { c.f.folder.remove() }
        if kind == "submodule" { try await c.addSubmodule() }
        #expect(await c.finish().isEmpty)
        #expect(await c.isGone() && c.f.events.values.isEmpty)
        guard kind == "lfs" else { return }
        // A changed LFS file is a change like any other.
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        try c.write("x.bin", "new")
        #expect(await c.finish().first?.reasons == [CopyReason(.files, ["x.bin"])])
    }

    // With git-lfs set up, an LFS file goes through a filter. Nobody has tried that with the real
    // one, so such a copy stays. The filter here is a stand-in.
    @Test(arguments: ["clean", "process"])
    func aCopyWithLFSSetUpStays(_ kind: String) async throws {
        let c = try await Copy(
            files: [".gitattributes": "*.bin filter=lfs -text\n", "x.bin": "pointer\n"])
        defer { c.f.folder.remove() }
        // An empty process is no process, but it says that somebody set LFS up.
        try await c.git("config", "filter.lfs.\(kind)", kind == "clean" ? "cat" : "", in: c.clone)
        let saved = await c.finish()
        #expect(saved.first?.reasons.map(\.kind) == [.filter])
        #expect(saved.first?.why.contains("LFS") == true)
    }

    // A conflict round made its merge, and Bifrost stopped before the push. The merge has a held
    // ref, and the PR closes. It's in no branch on GitHub, so it isn't one of Bifrost's that can
    // go: the copy stays whole, and the merge outlives the held ref. Without the copy at it, the
    // merge alone is saved.
    @Test(arguments: [true, false])
    func aMergeThatNeverReachedGitHubIsKept(_ isAtMerge: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try await c.git("checkout", "-q", "--detach")
        let other = try await c.commit("theirs.txt")
        try await c.git("update-ref", "refs/bifrost/base/7", other, in: c.clone)
        try await c.git("reset", "-q", "--hard", c.head.hex)
        try await c.git("merge", "-q", "--no-ff", "-m", "merge", other)
        let merge = await c.f.gitOutput(["rev-parse", "HEAD"], in: c.path)
        let held = "refs/bifrost/held/7/\(merge)"
        try await c.git("update-ref", held, merge, in: c.clone)
        if !isAtMerge {
            await c.f.store.resetWorktree(c.pr, to: c.head)
            // The held ref names it, so it needs no row yet.
            #expect(await c.saved.list().isEmpty)
        }
        let saved = await c.finish()
        #expect(saved.map { $0.reasons.map(\.kind) } == [[isAtMerge ? .commits : .earlierCommits]])
        #expect(saved.first?.reasons.first?.names == [merge])
        #expect((saved.first?.folder != nil) == isAtMerge)
        try await c.git("update-ref", "-d", held, in: c.clone)
        #expect(try await c.survives(merge))
    }

    enum Work: String, CaseIterable, Sendable {
        case newFile, changed, deleted, staged, ignored, buildFolder, assumeUnchanged, skipWorktree
        case nested, link, commit, filter, rebase, bisect, ownRepository, input, linkedBuild
        case submoduleFile, submoduleCommit, submoduleStore
        case noGitFile, noIndex, brokenHead, noRecord, foreign, closedFolder, ownRequest

        var kind: CopyReason.Kind {
            switch self {
            case .newFile, .changed, .deleted, .staged, .nested, .link: .files
            case .ignored, .buildFolder: .ignored
            case .assumeUnchanged, .skipWorktree: .hidden
            case .commit: .commits
            case .submoduleFile, .submoduleCommit, .submoduleStore: .submodule
            case .filter: .filter
            case .rebase, .bisect: .unfinished
            case .input, .linkedBuild: .input
            case .ownRequest: .ownRequest
            case .ownRepository, .noGitFile, .noIndex, .brokenHead, .noRecord, .foreign,
                .closedFolder:
                .unreadable
            }
        }
    }

    // Each kind of work, and each doubt, keeps the copy whole, with its reason. A file in it says
    // that it's the same copy.
    @Test(arguments: Work.allCases)
    func workKeepsTheCopy(_ work: Work) async throws {
        let c = try await Copy(
            files: work == .filter ? [".gitattributes": "*.bin filter=other\n", "x.bin": "x"] : [:])
        defer { c.f.folder.remove() }
        let fm = FileManager.default
        var file = "a.txt"
        var text = "one\n"
        func mine(_ name: String) throws { (file, text) = (name, "mine\n"); try c.write(name) }
        switch work {
        case .newFile: try mine("new.txt")
        case .changed: try mine("a.txt")
        case .deleted: try fm.removeItem(atPath: c.path + "/dir/b.txt")
        case .staged:
            try mine("new.txt")
            try await c.git("add", "new.txt")
        case .ignored: try mine(".env")
        case .buildFolder: try mine(".build/debug/notes.txt")
        case .assumeUnchanged:
            try await c.git("update-index", "--assume-unchanged", "a.txt")
            try mine("a.txt")
        case .skipWorktree:
            try await c.git("update-index", "--skip-worktree", "a.txt")
            try mine("a.txt")
        case .nested:
            try mine("nest/x.txt")
            try await c.git("init", "-q", in: c.path + "/nest")
        case .link:
            try fm.createSymbolicLink(atPath: c.path + "/link", withDestinationPath: "/tmp")
        case .commit:
            try await c.commit("new.txt")
            (file, text) = ("new.txt", "mine\n")
        case .submoduleFile:
            try await c.addSubmodule()
            try mine("module/x.txt")
        case .submoduleCommit:
            try await c.addSubmodule()
            let other = String(repeating: "a", count: 40)
            try await c.git("update-index", "--cacheinfo", "160000,\(other),module")
        case .submoduleStore:
            try await c.addSubmodule()
            try c.write("modules/module/HEAD", in: c.record)
        case .filter: (file, text) = ("x.bin", "x")
        case .rebase: try c.write("rebase-merge/done", in: c.record)
        case .bisect: try c.write("refs/bisect/bad", c.head.hex, in: c.record)
        case .ownRepository:
            try fm.removeItem(atPath: c.path + "/.git")
            try await c.git("init", "-q")
        case .input: try c.write("notes.md", in: c.input)
        case .linkedBuild:
            try fm.createDirectory(atPath: c.input, withIntermediateDirectories: true)
            try fm.createSymbolicLink(
                atPath: c.input + "/build", withDestinationPath: c.f.root + "/work")
        case .ownRequest: try c.write(OwnRequestFile.name, in: c.input)
        case .noGitFile: try fm.removeItem(atPath: c.path + "/.git")
        case .noIndex: try c.write("index", "broken", in: c.record)
        case .brokenHead: try c.write("HEAD", "broken", in: c.record)
        case .noRecord: try fm.removeItem(atPath: c.record)
        case .foreign:
            try fm.removeItem(atPath: c.path)
            try mine("theirs.txt")
        case .closedFolder:
            try c.write("closed/x.txt")
            #expect(chmod(c.path + "/closed", 0) == 0)
        }
        let saved = await c.finish()
        #expect(saved.count == 1 && saved.first?.pr == c.pr && saved.first?.isWaiting == false)
        #expect(
            saved.first?.reasons.contains { $0.kind == work.kind } == true,
            "\(String(describing: saved.first?.reasons))")
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(folder.hasPrefix(c.root + "/7-") && folder.hasSuffix("/repo-a-7"))
        #expect(c.text(folder + "/" + file) == text)
        #expect(!c.f.exists(c.path) && c.f.events.values.count == 1)
        if work == .closedFolder { chmod(folder + "/closed", 0o700) }
        if work == .linkedBuild { #expect(c.f.exists(c.f.root + "/work/owner-a/repo-a/a.txt")) }
        // git still works in a copy it could read before, and you can write in it.
        if work.kind != .unreadable {
            #expect(await c.f.gitOutput(["rev-parse", "--show-toplevel"], in: folder) == folder)
        }
        #expect(access(folder + "/" + file, W_OK) == 0)
        // Neither the next copy nor a new start of Bifrost touches it, however old it is.
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        let later = await c.restart()
        #expect(await later.saved.list() == saved && c.text(folder + "/" + file) == text)
        // Only Delete does.
        #expect(await later.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(await later.saved.list().isEmpty && !c.f.exists(folder))
        #expect(await c.savedRefs().isEmpty)
        #expect(await c.f.store.hasWorktree(c.pr))
    }

    // A link or a file in place of the copy moves as it is, and what the link names stays.
    @Test(arguments: [false, true])
    func somethingElseInThePlaceIsKept(_ isLink: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try FileManager.default.removeItem(atPath: c.path)
        let outside = c.f.root + "/outside"
        try c.write("theirs.txt", in: outside)
        if isLink {
            try FileManager.default.createSymbolicLink(
                atPath: c.path, withDestinationPath: outside)
        } else {
            try "mine\n".write(toFile: c.path, atomically: false, encoding: .utf8)
        }
        let saved = await c.finish()
        #expect(saved.map(\.reasons) == [[CopyReason(.unreadable)]])
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(RepoFolders.isAbsent(c.path))
        #expect(c.text(isLink ? folder + "/theirs.txt" : folder) == "mine\n")
        #expect(await c.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(c.text(outside + "/theirs.txt") == "mine\n")
    }

    // You amended a commit, and reset another away. The copy itself is clean, so it goes, but both
    // commits have a ref that no clean-up of git takes, and a row in Settings.
    @Test func amendedAndResetAwayCommitsAreKept() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let first = try await c.commit("mine.txt")
        try await c.git("commit", "-q", "--amend", "-m", "again")
        let second = await c.f.gitOutput(["rev-parse", "HEAD"], in: c.path)
        try await c.git("reset", "-q", "--hard", c.head.hex)
        let saved = await c.finish()
        #expect(saved.count == 1 && saved.first?.folder == nil)
        #expect(saved.first?.reasons.map(\.kind) == [.earlierCommits])
        #expect(Set(saved.first?.reasons.first?.names ?? []) == [first, second])
        #expect(saved.first?.why.contains(first.prefix(8)) == true)
        #expect(try await c.survives(first))
        #expect(try await c.survives(second))
        #expect(c.f.events.values.isEmpty)
        #expect(await c.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(await c.isGone())
        #expect(try await !c.survives(first))
    }

    // You deleted the folder of the copy yourself. Its commits are still in git's record of it.
    @Test func theRecordOfADeletedFolderKeepsItsCommits() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        try FileManager.default.removeItem(atPath: c.path)
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        #expect(await c.f.store.hasWorktree(c.pr))
        #expect(await c.saved.list().first?.reasons.first?.names == [mine])
        #expect(try await c.survives(mine))
    }

    // Your own git worktree lock says to leave the copy alone, so it stays where it is and no new
    // one takes its place. The lock that git leaves in a worktree it didn't finish isn't yours.
    @Test func aLockedCopyStaysInItsPlace() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try await c.git("worktree", "lock", "--reason", "mine", c.path)
        #expect(
            await c.saved.setAside(c.pr, withInput: true)
                == .stays("because it's locked with git worktree lock"))
        #expect(await c.f.store.hasWorktree(c.pr))
        await #expect(throws: RepoError.self) {
            try await c.f.store.prepareWorktree(c.pr, head: c.head)
        }
        try c.write("locked", "initializing", in: c.record)
        #expect(await c.finish().count == 1)
        #expect(!c.f.exists(c.path))
    }

    // A link to a file and a file with a second name elsewhere: the copy goes, and what's outside
    // keeps its text and its mode.
    @Test func nothingOutsideTheCopyChanges() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let outside = c.f.root + "/outside.txt"
        try FileManager.default.linkItem(atPath: c.path + "/a.txt", toPath: outside)
        #expect(await c.finish().isEmpty)
        #expect(await c.isGone())
        #expect(c.text(outside) == "one\n" && c.f.mode(outside) & 0o200 != 0)
    }
}

extension SavedCopiesTests.Clearing {
    private func open(_ path: String, _ flags: Int32) throws -> FileHandle {
        let descriptor = Darwin.open(path, flags)
        try #require(descriptor >= 0)
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    // A program has a file or a folder of the copy open, so Bifrost waits with it. What the program
    // writes in the meantime is found, and a copy that stayed clean goes at a later look.
    @Test(arguments: ["file", "folder"], [false, true])
    func anOpenCopyWaits(_ kind: String, _ writes: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let handle =
            kind == "file"
            ? try open(c.path + "/a.txt", O_RDWR) : try open(c.path + "/dir", O_RDONLY)
        let waiting = await c.finish()
        #expect(waiting.map(\.isWaiting) == [true] && c.f.events.values.isEmpty)
        let folder = try #require(waiting.first?.folder?.plainPath)
        #expect(c.f.mode(folder + "/a.txt") & 0o200 != 0)
        c.saved.lookAgain()
        await c.saved.idle()
        #expect(await c.saved.list() == waiting)
        if writes, kind == "file" {
            try handle.write(contentsOf: Data("late".utf8))
        } else if writes {
            let new = openat(handle.fileDescriptor, "late.txt", O_WRONLY | O_CREAT, 0o600)
            #expect(new >= 0 && close(new) == 0)
        }
        try handle.close()
        c.saved.lookAgain()
        await c.saved.idle()
        let saved = await c.saved.list()
        guard writes else {
            #expect(await c.isGone())
            return
        }
        #expect(saved.map(\.isWaiting) == [false])
        #expect(saved.first?.reasons.first?.names == [kind == "file" ? "a.txt" : "dir/late.txt"])
        #expect(kind == "folder" || c.text(folder + "/a.txt") == "late")
    }

    // A terminal stands in a folder of the copy.
    @Test func aProgramThatStandsInTheCopyKeepsIt() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let program = Process()
        program.executableURL = URL(filePath: "/bin/cat")
        program.currentDirectoryURL = URL(filePath: c.path + "/dir")
        let input = Pipe()
        program.standardInput = input
        try program.run()
        #expect(await c.finish().map(\.isWaiting) == [true])
        try input.fileHandleForWriting.close()
        program.waitUntilExit()
        c.saved.lookAgain()
        await c.saved.idle()
        #expect(await c.isGone())
    }

    // macOS doesn't say where a program stands, or what one of its files is: nobody knows whether
    // that's the copy, so it holds the delete until somebody can tell. Only a program that ended
    // and a file that was closed are out of the way.
    @Test(arguments: [EPERM, EIO, ENOENT, ESRCH, EBADF], [true, false])
    func aProgramThatCannotBeReadHoldsTheDelete(_ code: Int32, _ isFolder: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let program = Process()
        program.executableURL = URL(filePath: "/bin/cat")
        program.currentDirectoryURL = URL(filePath: "/")
        let input = Pipe()
        program.standardInput = input
        program.standardOutput = FileHandle.nullDevice
        try program.run()
        defer { program.terminate() }
        let pid = program.processIdentifier
        c.saved.openFiles = OpenFiles(
            folder: { $0 == pid && isFolder ? .failed(code) : .path("/") },
            file: { id, _ in id == pid && !isFolder ? .failed(code) : .path("/") })
        let isOut = code == ESRCH || code == EBADF && !isFolder
        #expect(await c.finish().map(\.isWaiting) == (isOut ? [] : [true]))
        #expect(!OpenFiles.isSystemService(pid))
        c.saved.openFiles = .inTests
        c.saved.lookAgain()
        await c.saved.idle()
        #expect(await c.isGone())
    }

    // Only the services of macOS may have a file open that nobody can see.
    @Test func onlyMacOSItselfMayHideAFile() {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        #expect(pids.prefix(Int(count)).contains(where: OpenFiles.isSystemService))
        #expect(!OpenFiles.isSystemService(getpid()) && !OpenFiles.isSystemService(-1))
    }

    // A background program with every file closed uses nothing, so the copy goes.
    @Test func aProgramWithNothingOpenKeepsNothing() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let program = Process()
        program.executableURL = URL(filePath: "/bin/sh")
        program.arguments = ["-c", "exec 0<&- 2>&- 1>&-; exec /bin/sleep 60"]
        program.currentDirectoryURL = URL(filePath: "/")
        let output = Pipe()
        program.standardOutput = output
        try program.run()
        defer { program.terminate() }
        // The end of its output says that it closed the last one.
        _ = try output.fileHandleForReading.readToEnd()
        #expect(await c.finish().isEmpty)
        #expect(await c.isGone() && program.isRunning)
    }

    // Work that lands in the copy after the first look: at the second one, and right
    // before git deletes. An edit of a file of the PR fails by then, as the file is read-only.
    @Test(arguments: ["status", "worktree"])
    func aLateFileIsKept(_ command: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let (root, name) = (c.root, "/repo-a-7/")
        let late = Mutex<[Bool]>([])
        c.runner.onCommand { arguments, ended in
            guard arguments.contains(command), !ended,
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first,
                late.withLock({ $0.isEmpty })
            else { return }
            let folder = root + "/" + id + name
            let edits = Darwin.open(folder + "a.txt", O_WRONLY)
            if edits >= 0 { close(edits) }
            let made = FileManager.default.createFile(
                atPath: folder + "late.txt", contents: Data("late\n".utf8))
            late.withLock { $0 = [edits >= 0, made] }
        }
        let saved = await c.finish()
        #expect(late.withLock { $0 } == [false, true])
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(c.text(folder + "/late.txt") == "late\n" && c.text(folder + "/a.txt") == "one\n")
        #expect(c.f.mode(folder + "/a.txt") & 0o200 != 0)
    }

    // Nobody checked the submodule out, so its folder is empty, and git would delete a file in it
    // without a word. By the second look, and right up to git's delete, nothing can be put in
    // there, so the program that tries sees that it failed.
    @Test(arguments: ["status", "worktree"])
    func aLateFileInASubmoduleFails(_ command: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try await c.addSubmodule()
        let root = c.root
        let late = Mutex<[Bool]>([])
        c.runner.onCommand { arguments, ended in
            guard arguments.contains(command), !ended,
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first
            else { return }
            let file = root + "/" + id + "/repo-a-7/module/late.txt"
            let made = FileManager.default.createFile(atPath: file, contents: Data("late\n".utf8))
            late.withLock { $0.append(made) }
        }
        #expect(await c.finish().isEmpty)
        let tries = late.withLock { $0 }
        #expect(!tries.isEmpty && !tries.contains(true))
        #expect(await c.isGone())
    }

    // A commit that you make in the copy after the first look.
    @Test func aLateCommitIsKept() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let root = c.root
        let mine = Mutex<String?>(nil)
        c.runner.onCommand { arguments, ended in
            guard arguments.contains("status"), !ended, mine.withLock({ $0 }) == nil,
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first
            else { return }
            let folder = root + "/" + id + "/repo-a-7"
            try? await c.write("late.txt", in: folder)
            try? await c.git("add", "late.txt", in: folder)
            try? await c.git("commit", "-q", "-m", "late", in: folder)
            let head = await c.f.gitOutput(["rev-parse", "HEAD"], in: folder)
            mine.withLock { $0 = head }
        }
        let saved = await c.finish()
        #expect(saved.first?.reasons.map(\.kind) == [.commits])
        #expect(try await c.survives(try #require(mine.withLock { $0 })))
    }

    // Two clean-ups at once, and a third with a new copy being made: one of them moves it.
    @Test func twoCleanUpsAtOnceSaveItOnce() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        async let first = c.saved.setAside(c.pr, withInput: true)
        async let second = c.saved.setAside(c.pr, withInput: true)
        async let third = c.f.store.prepareWorktree(c.pr, head: c.head)
        #expect(await [first, second] == [.free, .free])
        _ = try? await third
        c.saved.carryOn()
        c.saved.carryOn()
        await c.saved.idle()
        let saved = await c.saved.list()
        #expect(saved.count == 1 && c.f.events.values.count == 1)
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(c.text(folder + "/mine.txt") == "mine\n")
    }

    // The storage of the saved copies takes no note, as on a full disk: the copy never leaves its
    // place, and nothing of the try is left.
    @Test(arguments: [false, true])
    func withNoNoteTheCopyStays(_ hasWork: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        if hasWork { try c.write("mine.txt") }
        try "".write(toFile: c.root, atomically: false, encoding: .utf8)
        guard case .stays = await c.saved.setAside(c.pr, withInput: true) else {
            Issue.record("The copy left its place.")
            return
        }
        #expect(await c.f.store.hasWorktree(c.pr))
        #expect(c.f.exists(c.path + "/mine.txt") == hasWork)
        try FileManager.default.removeItem(atPath: c.root)
        #expect(await c.finish().count == (hasWork ? 1 : 0))
    }

    // The note can't be written any more once the copy moved. The next look goes on from the last
    // one that could.
    @Test(arguments: [false, true])
    func aNoteThatFailsLaterLosesNothing(_ hasWork: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        if hasWork { try c.write("mine.txt") }
        let root = c.root
        let closed = Mutex<String?>(nil)
        c.hook.onChange {
            guard closed.withLock({ $0 }) == nil,
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first,
                FileManager.default.fileExists(atPath: root + "/\(id)/repo-a-7")
            else { return }
            closed.withLock { $0 = root + "/" + id }
            chmod(root + "/" + id, 0o500)
        }
        _ = await c.saved.setAside(c.pr, withInput: true)
        await c.saved.idle()
        let item = try #require(closed.withLock { $0 })
        #expect(c.text(item + "/repo-a-7/a.txt") == "one\n")
        #expect(c.text(item + "/repo-a-7/mine.txt") == (hasWork ? "mine\n" : nil))
        chmod(item, 0o700)
        let store = await c.restart()
        #expect(await store.saved.list().count == (hasWork ? 1 : 0))
        if !hasWork { #expect(await c.isGone()) }
    }

    // saved.json is damaged. Bifrost can't tell what the folder is, so it lists it and keeps it,
    // and only Delete removes it.
    @Test func aDamagedNoteKeepsTheFolder() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        let id = try #require(await c.finish().first?.id)
        try "{".write(toFile: c.root + "/\(id)/saved.json", atomically: false, encoding: .utf8)
        let store = await c.restart()
        let saved = await store.saved.list()
        #expect(saved.map(\.id) == [id] && saved.first?.pr == nil)
        #expect(c.f.exists(c.root + "/\(id)/repo-a-7/mine.txt"))
        #expect(try await store.removeAllClones() == [c.pr.repo])
        #expect(await store.saved.delete(id) == nil)
        #expect(await store.saved.list().isEmpty && !c.f.exists(c.root + "/" + id))
    }
}

extension SavedCopiesTests.Stops {
    // Bifrost stops at each change of the disk, one after the other: the Reviews folder is copied
    // there, put back later, and a new start goes on with it. Nothing that you made is ever gone,
    // and a clean copy is either whole in its place or gone.
    @Test(arguments: ["clean", "file", "input", "earlier", "replace"])
    func aStopAtEachStepLosesNothing(_ kind: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        var mine: String?
        switch kind {
        case "file": try c.write("mine.txt")
        case "input": try c.write("notes.md", in: c.input)
        case "earlier":
            mine = try await c.commit("mine.txt")
            try await c.git("reset", "-q", "--hard", c.head.hex)
        default: break
        }
        let (reviews, stops) = (c.f.root + "/reviews", c.f.root + "/stops")
        try FileManager.default.createDirectory(atPath: stops, withIntermediateDirectories: true)
        let count = Mutex(0)
        // git makes the new copy while the old one goes, and a copy of the disk takes a moment. The
        // two wait for each other, or a step would mix two moments that no stop can leave.
        let disk = Mutex((git: 0, copying: false))
        c.runner.onCommand { _, ended in
            if ended { return disk.withLock { $0.git -= 1 } }
            while !disk.withLock({ if !$0.copying { $0.git += 1 }; return !$0.copying }) {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        c.hook.onChange {
            while !disk.withLock({
                guard $0.git == 0, !$0.copying else { return false }
                $0.copying = true
                return true
            }) { usleep(2000) }
            let step = count.withLock { $0 += 1; return $0 }
            try? FileManager.default.copyItem(atPath: reviews, toPath: "\(stops)/\(step)")
            disk.withLock { $0.copying = false }
        }
        if kind == "replace" {
            _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
            await c.saved.idle()
        } else {
            _ = await c.finish()
        }
        c.hook.onChange(nil)
        c.runner.onCommand { _, _ in }
        let steps = count.withLock { $0 }
        #expect(steps > 5)
        for step in 1...steps {
            try FileManager.default.removeItem(atPath: reviews)
            try FileManager.default.moveItem(atPath: "\(stops)/\(step)", toPath: reviews)
            let store = await c.restart()
            let saved = await store.saved.list()
            // A copy that never left its place has no note any more, and goes at the next look.
            let stayed = c.f.exists(c.path)
            if stayed { #expect(await store.hasWorktree(c.pr), "step \(step)") }
            let later = stayed && kind != "replace" ? await c.finish(store) : saved
            switch kind {
            case "file":
                let folder = later.first?.folder?.plainPath ?? ""
                #expect(later.count == 1, "step \(step)")
                #expect(c.text(folder + "/mine.txt") == "mine\n", "step \(step)")
                #expect(await c.f.gitOutput(["status", "-s"], in: folder) == "?? mine.txt")
            case "input":
                #expect(later.count == 1, "step \(step)")
                let folder = later.first?.folder?.deletingLastPathComponent().plainPath ?? ""
                let texts = [folder + "/input/notes.md", c.input + "/notes.md"].compactMap(c.text)
                #expect(texts == ["mine\n"], "step \(step)")
            case "earlier":
                #expect(later.count == 1 && later.first?.folder == nil, "step \(step)")
                #expect(try await c.survives(try #require(mine)), "step \(step)")
            default:
                #expect(later.isEmpty, "step \(step)")
                if kind == "clean" { #expect(await c.isGone(), "step \(step)") }
            }
        }
    }

    // git was deleting the copy when Bifrost stopped: some files are gone, with the .git file, and
    // somebody saved a file since. What git deleted comes back from its index, so only that file
    // counts, and the copy is a whole checkout again. Without such a file the rest goes.
    @Test(arguments: [nil, "late.txt", "a.txt"])
    func aStopWhileGitDeletes(_ late: String?) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let root = c.root
        let store = c.f.store
        // The delete never runs: Bifrost stops right before it.
        c.runner.onCommand { arguments, ended in
            guard arguments.contains("remove"), !ended else { return }
            Task { @MainActor in await store.saved.stop() }
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        }
        _ = await store.saved.setAside(c.pr, withInput: true)
        await store.saved.idle()
        c.runner.onCommand { _, _ in }
        let id = try #require(try FileManager.default.contentsOfDirectory(atPath: root).first)
        let folder = root + "/\(id)/repo-a-7"
        for name in ["a.txt", ".git", "dir"] where c.f.exists(folder + "/" + name) {
            try FileManager.default.removeItem(atPath: folder + "/" + name)
        }
        if let late { try c.write(late, "late\n", in: folder) }
        let again = await c.restart()
        let saved = await again.saved.list()
        guard let late else {
            #expect(await c.isGone())
            return
        }
        #expect(saved.first?.reasons == [CopyReason(.files, [late])])
        #expect(c.text(folder + "/" + late) == "late\n" && c.text(folder + "/dir/b.txt") == "two\n")
    }

    // Reviews turns off while git deletes: git stops, and the next start goes on.
    @Test func aTurnOffStopsTheDelete() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        await c.saved.stop()
        #expect(await c.saved.setAside(c.pr, withInput: true) == .free)
        await c.saved.idle()
        #expect(try FileManager.default.contentsOfDirectory(atPath: c.root).count == 1)
        _ = await c.restart()
        #expect(await c.isGone())
    }

    // Delete stopped halfway. It goes on, as you asked for it.
    @Test func aDeleteGoesOnAfterAStop() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        try await c.commit("more.txt")
        let id = try #require(await c.finish().first?.id)
        let file = c.root + "/\(id)/saved.json"
        let note = try #require(c.text(file)).replacingOccurrences(
            of: "\"state\" : \"saved\"", with: "\"state\" : \"deleting\"")
        try note.write(toFile: file, atomically: false, encoding: .utf8)
        _ = await c.restart()
        #expect(await c.isGone())
    }
}

extension SavedCopiesTests.Clones {
    // Remove all clones takes a clone with nothing in it, moves work in a copy to the saved ones
    // and keeps that clone. Once you delete what's saved, the clone goes too.
    @Test func aCloneWithSavedWorkStays() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let other = try #require(RepoName("owner-b/repo-b"))
        try await c.f.source(other)
        try await c.f.store.ensureClone(other)
        try c.write("mine.txt")
        #expect(try await c.f.store.removeAllClones() == [c.pr.repo])
        #expect(!(await c.f.store.hasClone(other)))
        #expect(await c.f.store.hasClone(c.pr.repo))
        let saved = await c.saved.list()
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(c.text(folder + "/mine.txt") == "mine\n")
        #expect(await c.f.gitOutput(["status", "-s"], in: folder) == "?? mine.txt")
        #expect(CopyTexts.kept([c.pr.repo])?.contains("owner-a/repo-a") == true)
        #expect(CopyTexts.kept([]) == nil)
        #expect(await c.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(try await c.f.store.removeAllClones().isEmpty)
        #expect(!(await c.f.store.hasClone(c.pr.repo)))
    }

    // Everything else in a clone that may be yours keeps it: a copy that an earlier Bifrost put
    // aside, a branch, a stash, a file beside the copies, a copy whose session may still run, and
    // a clone that git can't read.
    @Test(arguments: ["aside", "branch", "stash", "file", "worktree", "busy", "broken"])
    func aCloneWithSomethingElseStays(_ kind: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let copies = (c.path as NSString).deletingLastPathComponent
        switch kind {
        case "aside": try c.write("mine.txt", in: copies + "/7~kept-20261201-101010-123")
        case "branch":
            try await c.commit("mine.txt")
            try await c.git("branch", "mine")
        case "stash":
            try c.write("a.txt")
            try await c.git("stash", "-q")
        case "file": try c.write("mine.txt", in: c.clone)
        case "worktree":
            try await c.git("worktree", "add", "-q", "--detach", c.f.root + "/theirs", in: c.clone)
        case "broken":
            try FileManager.default.removeItem(atPath: c.clone + ".git/objects")
        default: break
        }
        let busy: Set<PRKey> = kind == "busy" ? [c.pr] : []
        #expect(try await c.f.store.removeAllClones(busy: busy) == [c.pr.repo])
        #expect(c.f.exists(c.clone + ".git/HEAD"))
        if kind == "busy" { #expect(await c.f.store.hasWorktree(c.pr)) }
        guard kind == "aside" else { return }
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        #expect(c.text(folder + "/mine.txt") == "mine\n")
    }

    // The .git folder of a clone is gone. Its copies go to the saved ones before a new clone takes
    // the place, and a file that Bifrost can't place keeps the old folder.
    @Test func aDamagedCloneIsClearedFirst() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        try FileManager.default.removeItem(atPath: c.clone + ".git")
        try c.write("odd.txt", in: c.clone)
        await #expect(throws: RepoError.self) { try await c.f.store.ensureClone(c.pr.repo) }
        #expect(c.text(c.clone + "odd.txt") == "mine\n")
        try FileManager.default.removeItem(atPath: c.clone + "odd.txt")
        try await c.f.store.ensureClone(c.pr.repo)
        #expect(await c.f.store.hasClone(c.pr.repo))
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        #expect(c.text(folder + "/mine.txt") == "mine\n")
    }
}

extension SavedCopiesTests.Unread {
    // Not there, empty and couldn't be read are three things, and a link or a file is none of them.
    @Test func onlyAMissingOrAnEmptyFolderHasNoNames() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let folders = c.f.store.folders
        let place = c.f.root + "/look"
        #expect(try folders.names(in: place) == [])
        #expect(try folders.names(in: place + "/deeper") == [])
        try FileManager.default.createDirectory(
            atPath: place + "/empty", withIntermediateDirectories: true)
        #expect(try folders.names(in: place + "/empty") == [])
        #expect(try folders.names(in: place) == ["empty"])
        try c.write("file.txt", in: place)
        try FileManager.default.createSymbolicLink(
            atPath: place + "/link", withDestinationPath: place + "/empty")
        chmod(place + "/empty", 0)
        defer { chmod(place + "/empty", 0o700) }
        for name in ["empty", "file.txt", "link"] {
            #expect(throws: FileError.self) { try folders.names(in: place + "/" + name) }
        }
        chmod(place, 0)
        #expect(throws: FileError.self) { try folders.names(in: place + "/empty") }
        #expect(folders.exists(place + "/file.txt") && folders.exists(place + "/nothing"))
        chmod(place, 0o700)
        #expect(!folders.exists(place + "/nothing"))
    }

    // A folder that changed during the read is read again, and one that never stands still counts
    // as one Bifrost can't tell.
    @Test func aFolderThatChangesIsReadAgain() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let folders = c.f.store.folders
        let reads = Mutex(0)
        let changes = Mutex(2)
        c.reads.onRead { _ in
            reads.withLock { $0 += 1 }
            let changed = changes.withLock { left -> Bool in
                left -= 1
                return left >= 0
            }
            return changed ? .success(nil) : nil
        }
        #expect(try folders.names(in: c.path + "/dir") == ["b.txt"])
        #expect(reads.withLock { $0 } == 3)
        changes.withLock { $0 = 100 }
        #expect(throws: FileError.self) { try folders.names(in: c.path + "/dir") }
    }

    // The folder of a submodule can't be read: the disk fails, somebody closed it, or it keeps
    // changing. git status says nothing about it, and the file in it is kept with the copy.
    @Test(arguments: ["disk", "closed", "changes"])
    func aSubmoduleThatCannotBeReadKeepsTheCopy(_ kind: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try await c.addSubmodule()
        try c.write("module/mine.txt")
        if kind == "closed" {
            chmod(c.path + "/module", 0)
        } else {
            c.reads.onRead { path in
                guard path.hasSuffix("/module") else { return nil }
                return kind == "disk"
                    ? .failure(.system(.read, path: path, code: EIO)) : .success(nil)
            }
        }
        let saved = await c.finish()
        #expect(saved.map { $0.reasons.map(\.kind) } == [[.unreadable]])
        let folder = try #require(saved.first?.folder?.plainPath)
        chmod(folder + "/module", 0o700)
        #expect(c.text(folder + "/module/mine.txt") == "mine\n")
    }

    // git's record of the copy can't be read, at the first look or only at the second.
    @Test(arguments: [false, true])
    func aRecordThatCannotBeReadKeepsTheCopy(_ isLate: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let record = c.record
        c.reads.onRead { path in
            let isRecord = isLate ? path.contains("/.git/worktrees/7-") : path == record
            return isRecord ? .failure(.system(.read, path: path, code: EIO)) : nil
        }
        let saved = await c.finish()
        #expect(saved.first?.reasons.map(\.kind).contains(.unreadable) == true)
        #expect(c.text((saved.first?.folder?.plainPath ?? "") + "/a.txt") == "one\n")
    }

    // The input folder is closed. Bifrost made it, so it opens it up again and saves your file.
    @Test func aClosedInputFolderIsKept() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("notes.md", in: c.input)
        chmod(c.input, 0)
        let saved = await c.finish()
        #expect(saved.first?.reasons.contains { $0.kind == .input } == true)
        let item = try #require(saved.first?.folder?.deletingLastPathComponent().plainPath)
        #expect(c.text(item + "/input/notes.md") == "mine\n")
    }

    // Remove all clones never takes a folder it couldn't read for an empty one, wherever that is.
    @Test(arguments: ["saved", "records", "copies", "inputs", "clone", "owner", "repos"])
    func removeAllClonesKeepsWhatItCannotRead(_ kind: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        try c.write("notes.md", in: c.input)
        let clone = String(c.clone.dropLast())
        let copies = (c.path as NSString).deletingLastPathComponent
        let failing =
            switch kind {
            case "saved": c.root
            case "records": clone + "/.git/worktrees"
            case "copies": copies
            case "inputs": (c.input as NSString).deletingLastPathComponent
            case "clone": clone
            case "owner": (clone as NSString).deletingLastPathComponent
            default: c.f.layout.reposRoot.plainPath
            }
        c.reads.onRead { path in
            path == failing ? .failure(.system(.read, path: path, code: EIO)) : nil
        }
        do {
            #expect(try await c.f.store.removeAllClones() == [c.pr.repo])
        } catch {
            #expect(["owner", "repos"].contains(kind), "\(error)")
        }
        #expect(c.f.exists(clone + "/.git/HEAD"))
        c.reads.onRead { _ in nil }
        await c.saved.idle()
        let folder = await c.saved.list().first?.folder?.plainPath ?? c.path
        #expect(c.text(folder + "/mine.txt") == "mine\n")
    }

    // An item that can't be read isn't an empty one, so it isn't taken away as a leftover.
    @Test func anItemThatCannotBeReadStays() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let root = c.root
        c.reads.onRead { path in
            path.hasPrefix(root + "/7-") && !path.contains("/repo-a-7")
                ? .failure(.system(.read, path: path, code: EIO)) : nil
        }
        let saved = await c.finish()
        #expect(saved.first?.reasons.map(\.kind) == [.unreadable] || saved.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root).count == 1)
    }
}

extension SavedCopiesTests.Rounds {
    // You made a commit in the copy by hand, and the next round needs another one. The commit gets
    // a ref and a row before the reset, and the Event log names it. When the copy goes later, it
    // isn't there twice.
    @Test func aCommitOfYoursGetsItsRefBeforeAReset() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        #expect(try await c.f.store.placeWorktree(c.pr, head: c.head).isKept)
        #expect(!c.f.exists(c.path + "/mine.txt"))
        let saved = await c.saved.list()
        #expect(saved.map { $0.reasons.map(\.kind) } == [[.earlierCommits]])
        #expect(saved.first?.reasons.first?.names == [mine] && saved.first?.folder == nil)
        #expect(c.f.events.values == [CopyTexts.leftBehind(c.pr, try #require(CommitID(mine)))])
        #expect(await c.finish() == saved)
        #expect(try await c.survives(mine))
        #expect(await c.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(await c.isGone())
    }

    // The ref can't be made, so the reset doesn't happen. The next round gets a copy of its own,
    // and yours is saved whole, or stays where it is when the disk takes nothing at all.
    @Test(arguments: [false, true])
    func withoutARefTheCopyStaysAtYourCommit(_ isDiskFull: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        let blocked = isDiskFull ? c.root : c.clone + ".git/refs/bifrost/saved"
        try "".write(toFile: blocked, atomically: false, encoding: .utf8)
        await c.f.store.resetWorktree(c.pr, to: c.head)
        #expect(await c.f.store.discard(c.pr, to: c.head) == false)
        #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: c.path) == mine)
        #expect(c.f.exists(c.path + "/mine.txt") && c.f.events.values.isEmpty)
        await #expect(throws: RepoError.self) {
            _ = try await c.f.store.placeWorktree(c.pr, head: c.head)
        }
        #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: c.path) == mine)
        try FileManager.default.removeItem(atPath: blocked)
        #expect(try await c.f.store.placeWorktree(c.pr, head: c.head).isKept)
        #expect(await c.saved.list().first?.reasons.first?.names == [mine])
    }

    // An own request that didn't go turns its commit back into changes. The files stay, and git
    // keeps the commit until the copy goes, when it gets its ref.
    @Test func anUncommittedCommitIsStillThere() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        #expect(await c.f.store.uncommit(c.pr, to: c.head))
        #expect(c.text(c.path + "/mine.txt") == "mine\n")
        try await c.git("gc", "-q", "--prune=now", in: c.clone)
        #expect(await c.f.gitOutput(["cat-file", "-t", mine], in: c.clone) == "commit")
        #expect(await c.finish().first?.reasons.map(\.kind) == [.files, .earlierCommits])
        #expect(try await c.survives(mine))
    }

    // A locked file that git ignores: the clean can't delete it and git status doesn't list it, so
    // the next round would have read it. The round gets a new copy, and the old one is saved.
    @Test func aLockedIgnoredFileNeverReachesTheNextRound() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write(".env")
        #expect(chflags(c.path + "/.env", UInt32(UF_IMMUTABLE)) == 0)
        let placed = try await c.f.store.placeWorktree(c.pr, head: c.head)
        #expect(!placed.isKept && !c.f.exists(c.path + "/.env"))
        let saved = await c.saved.list()
        let folder = try #require(saved.first?.folder?.plainPath)
        defer { chflags(folder + "/.env", 0) }
        #expect(saved.first?.reasons == [CopyReason(.ignored, [".env"])])
        #expect(c.text(folder + "/.env") == "mine\n")
    }

    // Somebody made a repository of their own in the copy. A reset used to write its .git file over
    // it, commits and all.
    @Test func aRepositoryOfYourOwnInTheCopyIsKept() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try FileManager.default.removeItem(atPath: c.path + "/.git")
        try await c.git("init", "-q")
        let mine = try await c.commit("mine.txt")
        await c.f.store.resetWorktree(c.pr)
        #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: c.path) == mine)
        #expect(try await !c.f.store.placeWorktree(c.pr, head: c.head).isKept)
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: folder) == mine)
    }

    // git never forgets by itself what only a copy knows, also when you deleted its folder.
    @Test func theCloneForgetsNothingByItself() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        for expiry in GitExpiry.allCases {
            #expect(await c.f.gitOutput(["config", expiry.rawValue], in: c.clone) == "never")
        }
    }
}
