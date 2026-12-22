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
    @Suite("what keeps it", .testTimeLimit) struct Reasons {}
    @Suite("while it goes", .testTimeLimit) struct Clearing {}
    @Suite("after a stop", .testTimeLimit) struct Stops {}
    @Suite("Remove all clones", .testTimeLimit) struct Clones {}
}

// Runs a closure at each change of the disk.
private final class DiskHook: Sendable {
    private let step = Mutex<(@Sendable () -> Void)?>(nil)
    func onChange(_ step: (@Sendable () -> Void)?) { self.step.withLock { $0 = step } }
    func run() { step.withLock { $0 }?() }
}

// A copy of PR 7 at its head.
@MainActor private struct Copy {
    let f: RepoFixture
    let runner = StepRunner()
    let hook = DiskHook()
    let pr: PRKey
    let head: CommitID
    var path: String { GitPlace.worktree(pr, f.layout) }
    var record: String { GitPlace.adminFolder(pr, f.layout) }
    var clone: String { f.clone(pr.repo) }
    var input: String { f.layout.inputFolder(pr.repo, number: 7).plainPath }
    var root: String { f.layout.savedRoot.plainPath }
    var saved: SavedCopies { f.store.saved }

    init(files: [String: String] = [:]) async throws {
        f = try RepoFixture(runner: runner, diskChanged: { [hook] in hook.run() })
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
        c.hook.onChange {
            let step = count.withLock { $0 += 1; return $0 }
            try? FileManager.default.copyItem(atPath: reviews, toPath: "\(stops)/\(step)")
        }
        if kind == "replace" {
            _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
            await c.saved.idle()
        } else {
            _ = await c.finish()
        }
        c.hook.onChange(nil)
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
