import BifrostFoundation
import BifrostReviewsTestSupport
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
    @MainActor @Suite("Remove all copies", .testTimeLimit) struct Clones {}
    @MainActor @Suite("a folder that can't be read", .testTimeLimit) struct Unread {}
    @MainActor @Suite("while a round uses it", .testTimeLimit) struct Rounds {}
    @MainActor @Suite("caches", .testTimeLimit) struct Caches {}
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
    // The tests also start programs all the time, side by side. Until such a child runs its own
    // program it's a copy of the test process, with whatever file that had open, so it can hold the
    // note of a copy for a moment. In the app the copy then waits for the next poll.
    // A program that was there before the tests can't be in a folder one of them made, so it counts
    // as ended and nobody reads its files. There are hundreds of those, with thousands of files.
    static let inTests = OpenFiles(
        folder: { pid in
            if isOlder(pid) { return .failed(ESRCH) }
            return isStarting(pid) ? .path("") : elsewhere(readFolder(pid))
        },
        file: { isStarting($0) ? .path("") : elsewhere(readFile($0, $1)) })

    private static let ownStart = start(getpid())
    private static let ownProgram = program(getpid())

    private static func isOlder(_ pid: pid_t) -> Bool {
        guard let ownStart, let start = start(pid) else { return false }
        return start < ownStart
    }

    // When the program started, in microseconds, or nil when macOS doesn't say.
    private static func start(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func isStarting(_ pid: pid_t) -> Bool {
        pid != getpid() && program(pid) == ownProgram
    }

    private static func program(_ pid: pid_t) -> String {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        return length > 0 ? String(decoding: path.prefix(Int(length)), as: UTF8.self) : ""
    }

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
        try await f.store.clones.ensureClone(name)
        pr = try #require(PRKey(repo: name, number: 7))
        try await f.setup(["update-ref", "refs/bifrost/pr/7", head.hex], in: f.clone(name))
        _ = try await f.store.copies.prepareWorktree(pr, head: head)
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
        _ = try await f.store.copies.prepareWorktree(pr, head: try #require(CommitID(new)))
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
        await expectEqual(saved.setAside(pr, withInput: true), .free)
        await saved.idle()
        return await saved.list()
    }

    // Finish with a copy that nobody would miss anything of. When it's still there, the message
    // says whether it waits for a program or was kept, and why.
    func finishesClean(sourceLocation: SourceLocation = #_sourceLocation) async {
        let left = await finish()
        expectEqual(left, [], sourceLocation: sourceLocation)
    }

    // Runs the step once, with the copy's new path, when everything is ready for the delete and
    // nothing has gone yet.
    func beforeTheDelete(_ step: @escaping @Sendable (String) -> Void) {
        let root = root
        let ran = Mutex(false)
        hook.onChange {
            guard let id = try? FileManager.default.contentsOfDirectory(atPath: root).first,
                let note = try? String(contentsOfFile: root + "/\(id)/saved.json", encoding: .utf8),
                note.contains("\"removing\""), ran.withLock({ defer { $0 = true }; return !$0 })
            else { return }
            step(root + "/" + id + "/repo-a-7")
        }
    }

    // The same at the second look, right before its git status. A new copy that's made meanwhile
    // has one of its own, which could run the step in the middle of the look.
    func atTheSecondLook(_ step: @escaping @Sendable (String) -> Void) {
        let root = root
        let ran = Mutex(false)
        runner.onCommand { arguments, ended in
            guard arguments.contains("status"), !ended,
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first,
                arguments.contains("--work-tree=\(root)/\(id)/repo-a-7"),
                ran.withLock({ defer { $0 = true }; return !$0 })
            else { return }
            step(root + "/" + id + "/repo-a-7")
        }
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
        try c.write("input-0f8a2c1e5b7d.json", in: c.input)
        await c.finishesClean()
        #expect(await c.isGone())
        #expect(!c.f.exists(c.input) && c.f.events.values.isEmpty)
        _ = try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
        #expect(await c.f.store.copies.hasWorktree(c.pr))
    }

    // Somebody looked at the copy in the Finder, which leaves a file of its own wherever it goes,
    // and a tool left some empty folders. Nobody would miss any of it.
    @Test(arguments: [false, true])
    func whatTheFinderLeavesIsNoWork(_ isIgnored: Bool) async throws {
        let c = try await Copy(files: isIgnored ? [".gitignore": ".DS_Store\n"] : [:])
        defer { c.f.folder.remove() }
        for folder in [c.path, c.path + "/dir", c.path + "/alone", c.input] {
            try c.write(".DS_Store", in: folder)
        }
        try FileManager.default.createDirectory(
            atPath: c.path + "/empty/deeper", withIntermediateDirectories: true)
        c.beforeTheDelete { folder in
            _ = FileManager.default.createFile(atPath: folder + "/dir/.DS_Store", contents: nil)
        }
        await c.finishesClean()
        #expect(await c.isGone() && !c.f.exists(c.input) && c.f.events.values.isEmpty)
    }

    // Somebody ran git status in the copy with core.fsmonitor in their own settings. What git's
    // helper leaves in the record is nobody's work, and the next round can use the copy. Claude
    // Code leaves an empty folder of its own in .claude, which isn't a setting either.
    @Test func whatTheProgramsOfARoundLeaveIsNoWork() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("fsmonitor--daemon/cookies/1", in: c.record)
        try c.write("fsmonitor--daemon.ipc", in: c.record)
        try FileManager.default.createDirectory(
            atPath: c.path + "/.claude/.cc-writes", withIntermediateDirectories: true)
        #expect(try await c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        await c.finishesClean()
        #expect(await c.isGone())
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
        await c.finishesClean()
        #expect(await c.isGone() && c.f.events.values.isEmpty)
        guard kind == "lfs" else { return }
        // A changed LFS file is a change like any other.
        _ = try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
        try c.write("x.bin", "new")
        await expectEqual(c.finish().first?.reasons, [CopyReason(.files, ["x.bin"])])
    }

    // With git-lfs set up, an LFS file goes through a filter, which can hide an edit from git
    // status when the size stays the same. As long as the file has the very bytes of the
    // repository, git can give it again. The filter here is a stand-in that always gives the
    // pointer.
    @Test(arguments: [false, true])
    func aFileWithAFilterGoesOnlyAsItIsInTheRepository(_ isEdited: Bool) async throws {
        let c = try await Copy(
            files: [".gitattributes": "*.bin filter=lfs -text\n", "x.bin": "text\n"])
        defer { c.f.folder.remove() }
        try await c.git("config", "filter.lfs.clean", "echo text", in: c.clone)
        if isEdited { try c.write("x.bin") }
        #expect(await c.f.gitOutput(["status", "-s"], in: c.path).isEmpty)
        let saved = await c.finish()
        expectEqual(saved.map(\.reasons), (isEdited ? [[CopyReason(.filter, ["x.bin"])]] : []))
        guard isEdited else {
            #expect(await c.isGone())
            return
        }
        expectEqual(c.text((saved.first?.folder?.plainPath ?? "") + "/x.bin"), "mine\n")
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
            #expect(await c.f.store.copies.discardAll(c.pr, to: c.head))
            // The held ref names it, so it needs no row yet.
            #expect(await c.saved.list().isEmpty)
        }
        let saved = await c.finish()
        expectEqual(
            saved.map { $0.reasons.map(\.kind) }, [[isAtMerge ? .commits : .earlierCommits]])
        expectEqual(saved.first?.reasons.first?.names, [merge])
        expectEqual((saved.first?.folder != nil), isAtMerge)
        try await c.git("update-ref", "-d", held, in: c.clone)
        #expect(try await c.survives(merge))
    }

    enum Work: String, CaseIterable, Sendable {
        case newFile, changed, deleted, staged, ignored, buildFolder, assumeUnchanged, skipWorktree
        case nested, ownNestedRepository, link, commit, filter, rebase, bisect, ownRepository
        case input, linkedBuild
        case submoduleFile, submoduleCommit, submoduleStore
        case noGitFile, noIndex, brokenHead, noRecord, foreign, closedFolder, ownRequest

        var kind: CopyReason.Kind {
            switch self {
            case .newFile, .changed, .deleted, .staged, .nested, .ownNestedRepository, .link: .files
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
            files: work == .filter
                ? [".gitattributes": "*.bin filter=other\n", "x.bin": "text\n"] : [:])
        var whole = PathStamp(c.path + "/dir/b.txt")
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
        case .filter:
            // It gives git the old text whatever is in the file, so git status sees no change as
            // long as the size is the same.
            try await c.git("config", "filter.other.clean", "echo text", in: c.clone)
            try mine("x.bin")
        case .ownNestedRepository:
            try await c.git("init", "-q", in: c.path + "/dir")
            try await c.git("commit", "-q", "--allow-empty", "-m", "mine", in: c.path + "/dir")
            (file, text) = ("dir/b.txt", "two\n")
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
            expectEqual(chmod(c.path + "/closed", 0), 0)
        }
        // A submodule needs a new copy.
        if work.kind == .submodule { whole = PathStamp(c.path + "/dir/b.txt") }
        let saved = await c.finish()
        #expect(saved.count == 1 && saved.first?.pr == c.pr && saved.first?.isWaiting == false)
        expectEqual(
            saved.first?.reasons.contains { $0.kind == work.kind }, true,
            "\(String(describing: saved.first?.reasons))")
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(folder.hasPrefix(c.root + "/7-") && folder.hasSuffix("/repo-a-7"))
        expectEqual(c.text(folder + "/" + file), text)
        #expect(!c.f.exists(c.path) && c.f.events.values.count == 1)
        // The copy is the same one, and nothing of it was ever deleted and put back.
        if ![.deleted, .foreign].contains(work) {
            expectEqual(PathStamp(folder + "/dir/b.txt").inode, whole.inode)
        }
        if work == .closedFolder {
            chmod(folder + "/closed", 0o700)
            expectEqual(c.text(folder + "/closed/x.txt"), "mine\n")
        }
        if work == .linkedBuild { #expect(c.f.exists(c.f.root + "/work/owner-a/repo-a/a.txt")) }
        // git still works in a copy it could read before, and you can write in it.
        if work.kind != .unreadable {
            await expectEqual(c.f.gitOutput(["rev-parse", "--show-toplevel"], in: folder), folder)
        }
        expectEqual(access(folder + "/" + file, W_OK), 0)
        // Neither the next copy nor a new start of Bifrost touches it, however old it is.
        _ = try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
        let later = await c.restart()
        #expect(await later.saved.list() == saved && c.text(folder + "/" + file) == text)
        // Only Delete does.
        #expect(await later.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(await later.saved.list().isEmpty && !c.f.exists(folder))
        #expect(await c.savedRefs().isEmpty)
        #expect(await c.f.store.copies.hasWorktree(c.pr))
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
        expectEqual(saved.map(\.reasons), [[CopyReason(.unreadable)]])
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(RepoFolders.isAbsent(c.path))
        expectEqual(c.text(isLink ? folder + "/theirs.txt" : folder), "mine\n")
        #expect(await c.saved.delete(try #require(saved.first?.id)) == nil)
        expectEqual(c.text(outside + "/theirs.txt"), "mine\n")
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
        expectEqual(saved.first?.reasons.map(\.kind), [.earlierCommits])
        expectEqual(Set(saved.first?.reasons.first?.names ?? []), [first, second])
        expectEqual(saved.first?.why.contains(first.prefix(8)), true)
        // Show in Finder leads to the clone, where git finds them by that ID.
        expectEqual(saved.first?.shown.map { $0.plainPath + "/" }, c.clone)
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
        _ = try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
        #expect(await c.f.store.copies.hasWorktree(c.pr))
        await expectEqual(c.saved.list().first?.reasons.first?.names, [mine])
        #expect(try await c.survives(mine))
    }

    // The list of those commits can't be read, so git's record of the copy stays until it can:
    // it's the only one. You deleted the folder before the clean-up, or the saved copy later.
    @Test(arguments: [false, true])
    func aListOfCommitsThatCannotBeReadStays(_ isSavedFirst: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        try await c.git("reset", "-q", "--hard", c.head.hex)
        chmod(c.record + "/logs/HEAD", 0)
        if !isSavedFirst { try FileManager.default.removeItem(atPath: c.path) }
        var saved = await c.finish()
        expectEqual(saved.first?.reasons.first?.kind, .unreadable)
        expectEqual((saved.first?.folder != nil), isSavedFirst)
        let id = try #require(saved.first?.id)
        if let folder = saved.first?.folder {
            try FileManager.default.removeItem(at: folder)
            saved = await c.restart().saved.list()
            #expect(saved.map(\.id) == [id] && saved.first?.folder == nil)
        }
        let log = c.clone + ".git/worktrees/\(id)/logs/HEAD"
        #expect(c.f.exists(log) && chmod(log, 0o600) == 0)
        saved = await c.restart().saved.list()
        expectEqual(saved.map(\.reasons), [[CopyReason(.earlierCommits, [mine])]])
        #expect(!c.f.exists(log))
        #expect(try await c.survives(mine))
    }

    // A rebase put your changes aside when it started, and only git's record of the copy names
    // them. The folder is gone, so the record stays.
    @Test func changesThatARebasePutAsideStay() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("a.txt")
        let mine = await c.f.gitOutput(["stash", "create"], in: c.path)
        try c.write("rebase-merge/autostash", mine + "\n", in: c.record)
        try FileManager.default.removeItem(atPath: c.path)
        let saved = await c.finish()
        expectEqual(saved.map(\.reasons), [[CopyReason(.unfinished, ["rebase-merge"])]])
        let id = try #require(saved.first?.id)
        let kept = c.clone + ".git/worktrees/\(id)/rebase-merge/autostash"
        expectEqual(c.text(kept), mine + "\n")
        #expect(await c.restart().saved.list() == saved && c.text(kept) == mine + "\n")
        #expect(await c.saved.delete(id) == nil)
        #expect(await c.isGone())
    }

    // Your own git worktree lock says to leave the copy alone, so it stays where it is and no new
    // one takes its place. The lock that git leaves in a worktree it didn't finish isn't yours.
    @Test func aLockedCopyStaysInItsPlace() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try await c.git("worktree", "lock", "--reason", "mine", c.path)
        await expectEqual(
            c.saved.setAside(c.pr, withInput: true),
            .stays("because it's locked with git worktree lock"))
        #expect(await c.f.store.copies.hasWorktree(c.pr))
        await #expect(throws: RepoError.self) {
            try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
        }
        try c.write("locked", "initializing", in: c.record)
        try c.write("mine.txt")
        await expectEqual(c.finish().count, 1)
        #expect(!c.f.exists(c.path))
    }

    // A link to a file and a file with a second name elsewhere: the copy goes, and what's outside
    // keeps its text and its mode.
    @Test func nothingOutsideTheCopyChanges() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let outside = c.f.root + "/outside.txt"
        try FileManager.default.linkItem(atPath: c.path + "/a.txt", toPath: outside)
        await c.finishesClean()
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
        await expectEqual(c.saved.list(), waiting)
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
        expectEqual(saved.map(\.isWaiting), [false])
        expectEqual(saved.first?.reasons.first?.names, [kind == "file" ? "a.txt" : "dir/late.txt"])
        #expect(kind == "folder" || c.text(folder + "/a.txt") == "late")
    }

    // A program opens a file just after the first look for open files went past it, while it can
    // still write in it. Only the last look before the delete can see that, and what the program
    // writes afterwards is kept.
    @Test func aFileOpenedRightBeforeTheDeleteIsKept() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let root = c.root
        let opened = Mutex<Int32?>(nil)
        // The first question about this process comes from the first look, which hears that it has
        // ended. Every one after that gets the truth.
        c.saved.openFiles = OpenFiles(
            folder: { pid in
                guard pid == getpid(), opened.withLock({ $0 }) == nil else {
                    return OpenFiles.inTests.folder(pid)
                }
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first
                let file = Darwin.open("\(root)/\(id ?? "")/repo-a-7/a.txt", O_RDWR)
                opened.withLock { $0 = file }
                return .failed(ESRCH)
            }, file: OpenFiles.inTests.file)
        let waiting = await c.finish()
        let file = try #require(opened.withLock { $0 })
        try #require(file >= 0)
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        expectEqual(waiting.map(\.isWaiting), [true])
        let folder = try #require(waiting.first?.folder?.plainPath)
        try handle.write(contentsOf: Data("late".utf8))
        try handle.close()
        c.saved.lookAgain()
        await c.saved.idle()
        let saved = await c.saved.list()
        expectEqual(saved.map(\.reasons), [[CopyReason(.files, ["a.txt"])]])
        #expect(c.text(folder + "/a.txt") == "late" && c.text(folder + "/dir/b.txt") == "two\n")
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
        await expectEqual(c.finish().map(\.isWaiting), [true])
        try input.fileHandleForWriting.close()
        program.waitUntilExit()
        c.saved.lookAgain()
        await c.saved.idle()
        #expect(await c.isGone())
    }

    // macOS doesn't say where a program stands, or what one of its files is: nobody knows whether
    // that's the copy, so it holds the delete until somebody can tell. Only a program that ended is
    // out of the way, and a file that was closed or isn't there any more.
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
        let isOut = code == ESRCH || [EBADF, ENOENT].contains(code) && !isFolder
        await expectEqual(c.finish().map(\.isWaiting), (isOut ? [] : [true]))
        #expect(!OpenFiles.isSystemService(pid))
        c.saved.openFiles = .inTests
        c.saved.lookAgain()
        await c.saved.idle()
        #expect(await c.isGone())
    }

    // A server you forgot goes on after its terminal has closed. macOS has taken the terminal away
    // from it by then and says nothing about it any more, but that's no file of the copy. One that
    // it has open as well still counts.
    @Test(arguments: [false, true])
    func aProgramFromAClosedTerminalKeepsOnlyWhatItUses(_ usesTheCopy: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let note = c.f.folder.realPath + "/pid"
        // The shell of the terminal starts it and ends.
        let terminal = Process()
        terminal.executableURL = URL(filePath: "/usr/bin/script")
        terminal.arguments = [
            "-q", "/dev/null", "/bin/sh", "-c",
            "trap '' HUP; exec 3<\"$1\"; /bin/sleep 600 & echo $! >\"$2\"", "sh",
            usesTheCopy ? c.path + "/a.txt" : "/dev/null", note,
        ]
        terminal.currentDirectoryURL = URL(filePath: "/")
        terminal.standardInput = FileHandle.nullDevice
        terminal.standardOutput = FileHandle.nullDevice
        try terminal.run()
        terminal.waitUntilExit()
        let text = try String(contentsOfFile: note, encoding: .utf8)
        let pid = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(pid, SIGKILL) }
        let isLost = (Int32(0)...2).contains { number in
            if case .failed(ENOENT) = OpenFiles.readFile(pid, number) { true } else { false }
        }
        #expect(isLost)
        await expectEqual(c.finish().map(\.isWaiting), usesTheCopy ? [true] : [])
        expectEqual(kill(pid, 0), 0)
        kill(pid, SIGKILL)
        await waitUntil { kill(pid, 0) != 0 }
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
        await c.finishesClean()
        #expect(await c.isGone() && program.isRunning)
    }

    enum Late: String, CaseIterable, Sendable {
        case new, inFolder, ignored, replaced, submodule
        var path: String {
            switch self {
            case .new: "late.txt"
            case .inFolder: "dir/late.txt"
            case .ignored: ".env"
            case .replaced: "a.txt"
            case .submodule: "module/late.txt"
            }
        }
    }

    // Work that lands in the copy after the first look: at the second one, and right before the
    // delete. Most editors save with a new file and a rename, which works on a file that's
    // read-only too. git's own delete took all of these with it. An edit in place fails by then.
    @Test(arguments: Late.allCases, [false, true])
    func lateWorkIsKept(_ late: Late, _ isAtTheDelete: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        if late == .submodule { try await c.addSubmodule() }
        let inPlace = Mutex<Bool?>(nil)
        let step: @Sendable (String) -> Void = { folder in
            let edit = Darwin.open(folder + "/dir/b.txt", O_WRONLY)
            if edit >= 0 { close(edit) }
            inPlace.withLock { $0 = edit >= 0 }
            _ = FileManager.default.createFile(
                atPath: folder + "/dir/new.tmp", contents: Data("late\n".utf8))
            rename(folder + "/dir/new.tmp", folder + "/" + late.path)
        }
        if isAtTheDelete { c.beforeTheDelete(step) } else { c.atTheSecondLook(step) }
        let saved = await c.finish()
        expectEqual(inPlace.withLock { $0 }, false)
        expectEqual(saved.map(\.isWaiting), [false])
        let reason = try #require(saved.first?.reasons.first)
        let folder = try #require(saved.first?.folder?.plainPath)
        // The submodule's folder was looked at before the file came, so the first try to delete it
        // finds the file, and the look after that names it.
        expectEqual(
            reason.kind, (late == .submodule ? .submodule : late == .ignored ? .ignored : .files))
        #expect(late == .submodule || reason.names == [late.path])
        expectEqual(c.text(folder + "/" + late.path), "late\n")
        // The rest is all there, as a checkout that works.
        expectEqual(c.text(folder + "/dir/b.txt"), "two\n")
        #expect(c.f.mode(folder + "/dir/b.txt") & 0o200 != 0)
        await expectEqual(c.f.gitOutput(["rev-parse", "--show-toplevel"], in: folder), folder)
        #expect(!c.f.exists(folder + "/dir/new.tmp"))
    }

    // The next round needs a new copy, and a file lands in the old one while Bifrost makes it. The
    // round gets its clean copy, and the old one is saved with the file.
    @Test(arguments: ["late.txt", ".env"], [false, true])
    func lateWorkWhileARoundIsPreparedIsKept(_ late: String, _ isAtTheDelete: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let step: @Sendable (String) -> Void = { folder in
            _ = FileManager.default.createFile(
                atPath: folder + "/" + late, contents: Data("late\n".utf8))
        }
        if isAtTheDelete { c.beforeTheDelete(step) } else { c.atTheSecondLook(step) }
        _ = try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
        await c.saved.idle()
        let saved = await c.saved.list()
        expectEqual(
            saved.map(\.reasons), [[CopyReason(late == ".env" ? .ignored : .files, [late])]])
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(c.text(folder + "/" + late) == "late\n" && c.text(folder + "/a.txt") == "one\n")
        #expect(!c.f.exists(c.path + "/" + late) && c.text(c.path + "/a.txt") == "one\n")
        #expect(await c.f.gitOutput(["status", "-s", "--ignored"], in: c.path).isEmpty)
    }

    // A file that only got a new date, or was written with the same text, isn't the one that the
    // look saw. Bifrost can't tell what somebody is doing there, so it stays.
    @Test func aFileThatOnlyLooksChangedIsLeftAlone() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        c.beforeTheDelete { folder in utimes(folder + "/a.txt", nil) }
        let saved = await c.finish()
        expectEqual(saved.map { $0.reasons.map(\.kind) }, [[.unreadable]])
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(c.text(folder + "/a.txt") == "one\n" && c.text(folder + "/dir/b.txt") == "two\n")
    }

    // A folder of the copy that somebody moves out and links back right before the delete. Its
    // files are the ones the look saw, and they're somewhere else now.
    @Test func aFolderThatWasLinkedBackKeepsItsFiles() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let outside = c.f.root + "/outside"
        c.beforeTheDelete { copy in
            try? FileManager.default.moveItem(atPath: copy + "/dir", toPath: outside)
            try? FileManager.default.createSymbolicLink(
                atPath: copy + "/dir", withDestinationPath: outside)
        }
        await expectEqual(c.finish().count, 1)
        expectEqual(c.text(outside + "/b.txt"), "two\n")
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
        expectEqual(saved.first?.reasons.map(\.kind), [.commits])
        #expect(try await c.survives(try #require(mine.withLock { $0 })))
    }

    // Two clean-ups at once, and a third with a new copy being made: one of them moves it. They
    // start as tasks of the main actor, so they queue in this order. With async let the second
    // could come after the third, and it then met the new copy while git was still making it.
    @Test func twoCleanUpsAtOnceSaveItOnce() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        let first = Task { await c.saved.setAside(c.pr, withInput: true) }
        let second = Task { await c.saved.setAside(c.pr, withInput: true) }
        let third = Task { try await c.f.store.copies.prepareWorktree(c.pr, head: c.head) }
        await expectEqual([first.value, second.value], [.free, .free])
        _ = try? await third.value
        c.saved.carryOn()
        c.saved.carryOn()
        await c.saved.idle()
        let saved = await c.saved.list()
        #expect(saved.count == 1 && c.f.events.values.count == 1)
        let folder = try #require(saved.first?.folder?.plainPath)
        expectEqual(c.text(folder + "/mine.txt"), "mine\n")
    }

    // A second clean-up, and a look at everything unfinished, both come when the first has its note
    // and the copy hasn't moved yet. They wait for the first, so neither takes the copy or drops
    // the note under it. The first stands still long enough for them to get there if they could.
    @Test func aSecondCleanUpWaitsForTheFirst() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        let (root, pr, copies) = (c.root, c.pr, c.saved)
        let second = Mutex<Task<SavedCopies.Aside, Never>?>(nil)
        c.hook.onChange {
            guard second.withLock({ $0 }) == nil,
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first,
                let note = try? String(contentsOfFile: root + "/\(id)/saved.json", encoding: .utf8),
                note.contains("\"moving\"")
            else { return }
            let through = DispatchSemaphore(value: 0)
            let task = Task { @MainActor in
                copies.carryOn()
                let aside = await copies.setAside(pr, withInput: true)
                through.signal()
                return aside
            }
            second.withLock { $0 = task }
            _ = through.wait(timeout: .now() + 0.5)
        }
        await expectEqual(c.saved.setAside(c.pr, withInput: true), .free)
        let other = try #require(second.withLock { $0 })
        await expectEqual(other.value, .free)
        await c.saved.idle()
        let saved = await c.saved.list()
        #expect(saved.count == 1 && c.f.events.values.count == 1)
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(c.text(folder + "/mine.txt") == "mine\n" && c.text(folder + "/a.txt") == "one\n")
        expectEqual(c.text(folder + "/dir/b.txt"), "two\n")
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
        #expect(await c.f.store.copies.hasWorktree(c.pr))
        expectEqual(c.f.exists(c.path + "/mine.txt"), hasWork)
        try FileManager.default.removeItem(atPath: c.root)
        await expectEqual(c.finish().count, (hasWork ? 1 : 0))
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
        expectEqual(c.text(item + "/repo-a-7/a.txt"), "one\n")
        expectEqual(c.text(item + "/repo-a-7/mine.txt"), (hasWork ? "mine\n" : nil))
        chmod(item, 0o700)
        let store = await c.restart()
        await expectEqual(store.saved.list().count, (hasWork ? 1 : 0))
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
        try await expectEqual(store.removeAllClones().repos, [c.pr.repo])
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
            _ = try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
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
            if stayed { #expect(await store.copies.hasWorktree(c.pr), "step \(step)") }
            let later = stayed && kind != "replace" ? await c.finish(store) : saved
            switch kind {
            case "file":
                let folder = later.first?.folder?.plainPath ?? ""
                expectEqual(later.count, 1, "step \(step)")
                expectEqual(c.text(folder + "/mine.txt"), "mine\n", "step \(step)")
                await expectEqual(c.f.gitOutput(["status", "-s"], in: folder), "?? mine.txt")
            case "input":
                expectEqual(later.count, 1, "step \(step)")
                let folder = later.first?.folder?.deletingLastPathComponent().plainPath ?? ""
                let texts = [folder + "/input/notes.md", c.input + "/notes.md"].compactMap(c.text)
                expectEqual(texts, ["mine\n"], "step \(step)")
            case "earlier":
                #expect(later.count == 1 && later.first?.folder == nil, "step \(step)")
                #expect(try await c.survives(try #require(mine)), "step \(step)")
            default:
                #expect(later.isEmpty, "step \(step)")
                if kind == "clean" { #expect(await c.isGone(), "step \(step)") }
            }
        }
    }

    // Bifrost was deleting the copy when it stopped: some files are gone, with the .git file, and
    // somebody saved a file since. What went comes back from git's index, so only that file counts,
    // and the copy is a whole checkout again. Without such a file the rest goes.
    @Test(arguments: [nil, "late.txt", "a.txt", ".env"])
    func aStopHalfwayThroughTheDelete(_ late: String?) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let (root, reviews, stop) = (c.root, c.f.root + "/reviews", c.f.root + "/stop")
        c.hook.onChange {
            guard !FileManager.default.fileExists(atPath: stop),
                let id = try? FileManager.default.contentsOfDirectory(atPath: root).first,
                FileManager.default.fileExists(atPath: root + "/\(id)/repo-a-7/dir/b.txt"),
                !FileManager.default.fileExists(atPath: root + "/\(id)/repo-a-7/a.txt")
            else { return }
            try? FileManager.default.copyItem(atPath: reviews, toPath: stop)
        }
        await c.finishesClean()
        c.hook.onChange(nil)
        try FileManager.default.removeItem(atPath: reviews)
        try FileManager.default.moveItem(atPath: stop, toPath: reviews)
        let id = try #require(try FileManager.default.contentsOfDirectory(atPath: root).first)
        let folder = root + "/\(id)/repo-a-7"
        #expect(!c.f.exists(folder + "/.git") && !c.f.exists(folder + "/a.txt"))
        if let late { try c.write(late, "late\n", in: folder) }
        let saved = await c.restart().saved.list()
        guard let late else {
            #expect(await c.isGone())
            return
        }
        expectEqual(saved.first?.reasons, [CopyReason(late == ".env" ? .ignored : .files, [late])])
        #expect(c.text(folder + "/" + late) == "late\n" && c.text(folder + "/dir/b.txt") == "two\n")
    }

    // Reviews turns off before the delete, and the next start goes on.
    @Test func aTurnOffPutsTheDeleteOff() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        await c.saved.stop()
        await expectEqual(c.saved.setAside(c.pr, withInput: true), .free)
        await c.saved.idle()
        try expectEqual(FileManager.default.contentsOfDirectory(atPath: c.root).count, 1)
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
        try await c.f.store.clones.ensureClone(other)
        try c.write("mine.txt")
        try await expectEqual(c.f.store.removeAllClones().repos, [c.pr.repo])
        #expect(!(await c.f.store.clones.hasClone(other)))
        #expect(await c.f.store.clones.hasClone(c.pr.repo))
        let saved = await c.saved.list()
        let folder = try #require(saved.first?.folder?.plainPath)
        expectEqual(c.text(folder + "/mine.txt"), "mine\n")
        await expectEqual(c.f.gitOutput(["status", "-s"], in: folder), "?? mine.txt")
        expectEqual(CopyTexts.kept([c.pr.repo])?.contains("owner-a/repo-a"), true)
        #expect(CopyTexts.kept([]) == nil)
        #expect(await c.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(try await c.f.store.removeAllClones().repos.isEmpty)
        #expect(!(await c.f.store.clones.hasClone(c.pr.repo)))
    }

    // A finished merge or a change on a card is only a commit under a held ref, so it keeps the
    // clone until GitHub has it.
    @Test func aCloneWithAHeldChangeStays() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let held = await c.f.gitOutput(
            [
                "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit-tree",
                "HEAD^{tree}", "-p", c.head.hex, "-m", "held",
            ], in: c.path)
        let ref = HeldRef(number: 7, commit: try #require(CommitID(held)))
        try await c.git("update-ref", ref.name, held, in: c.clone)
        try await expectEqual(c.f.store.removeAllClones().repos, [c.pr.repo])
        await expectEqual(c.f.gitOutput(["rev-parse", ref.name], in: c.clone), held)
        try await c.git("update-ref", "refs/bifrost/pr/7", held, in: c.clone)
        #expect(try await c.f.store.removeAllClones().repos.isEmpty)
        #expect(!(await c.f.store.clones.hasClone(c.pr.repo)))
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
        try await expectEqual(c.f.store.removeAllClones(busy: busy).repos, [c.pr.repo])
        #expect(c.f.exists(c.clone + ".git/HEAD"))
        if kind == "busy" { #expect(await c.f.store.copies.hasWorktree(c.pr)) }
        guard kind == "aside" else { return }
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        expectEqual(c.text(folder + "/mine.txt"), "mine\n")
    }

    // Each clone goes right after its own look, not once all of them had one.
    @Test func eachCloneGoesBeforeTheNextLook() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let other = try #require(RepoName("owner-b/repo-b"))
        try await c.f.source(other)
        try await c.f.store.clones.ensureClone(other)
        let first = c.clone + ".git/HEAD"
        let there = Mutex<[Bool]>([])
        c.runner.onCommand { arguments, ended in
            guard !ended, arguments.contains("refs/stash"),
                arguments.contains(where: { $0.contains("repo-b") })
            else { return }
            there.withLock { $0.append(FileManager.default.fileExists(atPath: first)) }
        }
        #expect(try await c.f.store.removeAllClones().repos.isEmpty)
        expectEqual(there.withLock { $0 }, [false])
    }

    // A file lands in the clone after its look, while it's on its way out. The clone goes back to
    // its place with the file in it.
    @Test func whatLandsInACloneOnItsWayOutKeepsIt() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let gone = c.clone.dropLast() + "~deleting"
        c.hook.onChange {
            guard FileManager.default.fileExists(atPath: gone + "/.git/HEAD") else { return }
            _ = FileManager.default.createFile(
                atPath: gone + "/mine.txt", contents: Data("mine\n".utf8))
        }
        try await expectEqual(c.f.store.removeAllClones().repos, [c.pr.repo])
        #expect(await c.f.store.clones.hasClone(c.pr.repo) && !c.f.exists(String(gone)))
        expectEqual(c.text(c.clone + "mine.txt"), "mine\n")
    }

    // git can't read a clone that nothing is saved from, as after a full disk. It stays, and what
    // you read names its folder and not the saved copies.
    @Test func aDamagedCloneSaysWhereItIs() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        await c.finishesClean()
        try FileManager.default.removeItem(atPath: c.clone + ".git/objects")
        let kept = try await c.f.store.removeAllClones()
        expectEqual(kept, KeptClones(unreadable: [c.pr.repo]))
        #expect(c.f.exists(c.clone + ".git/HEAD"))
        let text = try #require(kept.text(c.f.layout))
        #expect(text.contains(String(c.clone.dropLast())) && !text.contains("Saved copies"))
    }

    // A clone that can't be deleted stops neither the next one nor the leftovers, and you hear why.
    // Here somebody has locked a file of it in the Finder.
    @Test func aRemovalThatFailsGoesOnWithTheRest() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        await c.finishesClean()
        let other = try #require(RepoName("owner-b/repo-b"))
        try await c.f.source(other)
        try await c.f.store.clones.ensureClone(other)
        let left = c.f.clone(other).dropLast() + "~cloning-0123abcd"
        try c.write("part", in: String(left))
        let locked = c.clone + ".git/description"
        try c.write("description", in: c.clone + ".git")
        chflags(locked, UInt32(UF_IMMUTABLE))
        let gone = c.clone.dropLast() + "~deleting/.git/description"
        defer { chflags(String(gone), 0) }
        let kept = try await c.f.store.removeAllClones()
        #expect(kept.failure != nil && kept.text(c.f.layout)?.contains("~deleting") == true)
        #expect(!(await c.f.store.clones.hasClone(other)) && !c.f.exists(String(left)))
    }

    // An earlier removal stopped halfway. What it left goes, unless there's something in it.
    @Test(arguments: [false, true])
    func aRemovalThatStoppedIsFinished(_ hasWork: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let left = c.clone.dropLast() + "~deleting"
        try c.write("HEAD", in: left + "/.git")
        if hasWork { try c.write("mine.txt", in: left + "/.bifrost-worktrees/9") }
        try await expectEqual(c.f.store.removeAllClones().repos, (hasWork ? [c.pr.repo] : []))
        expectEqual(c.f.exists(String(left)), hasWork)
        await expectEqual(c.f.store.clones.hasClone(c.pr.repo), hasWork)
    }

    // The .git folder of a clone is gone. Its copies go to the saved ones before a new clone takes
    // the place, and a file that Bifrost can't place keeps the old folder.
    @Test func aDamagedCloneIsClearedFirst() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        try FileManager.default.removeItem(atPath: c.clone + ".git")
        try c.write("odd.txt", in: c.clone)
        await #expect(throws: RepoError.self) { try await c.f.store.clones.ensureClone(c.pr.repo) }
        expectEqual(c.text(c.clone + "odd.txt"), "mine\n")
        try FileManager.default.removeItem(atPath: c.clone + "odd.txt")
        try await c.f.store.clones.ensureClone(c.pr.repo)
        #expect(await c.f.store.clones.hasClone(c.pr.repo))
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        expectEqual(c.text(folder + "/mine.txt"), "mine\n")
    }
}

extension SavedCopiesTests.Unread {
    // Not there, empty and couldn't be read are three things, and a link or a file is none of them.
    @Test func onlyAMissingOrAnEmptyFolderHasNoNames() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let folders = c.f.store.saved.look.folders
        let place = c.f.root + "/look"
        try expectEqual(folders.names(in: place), [])
        try expectEqual(folders.names(in: place + "/deeper"), [])
        try FileManager.default.createDirectory(
            atPath: place + "/empty", withIntermediateDirectories: true)
        try expectEqual(folders.names(in: place + "/empty"), [])
        try expectEqual(folders.names(in: place), ["empty"])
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

    // The disk gives the first name and then fails, so nobody knows what else there is.
    @Test func aReadThatFailsHalfwayIsNoList() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let given = Mutex(0)
        #expect(throws: FileError.self) {
            try RepoFolders.read(c.path) { folder in
                guard given.withLock({ $0 += 1; return $0 }) < 4 else {
                    errno = EIO
                    return nil
                }
                return readdir(folder)
            }
        }
        expectEqual(given.withLock { $0 }, 4)
        try expectEqual(RepoFolders.read(c.path)?.sorted(), [".git", ".gitignore", "a.txt", "dir"])
    }

    // A folder that changed during the read is read again, and one that never stands still counts
    // as one Bifrost can't tell.
    @Test func aFolderThatChangesIsReadAgain() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let folders = c.f.store.saved.look.folders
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
        try expectEqual(folders.names(in: c.path + "/dir"), ["b.txt"])
        expectEqual(reads.withLock { $0 }, 3)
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
        expectEqual(saved.map { $0.reasons.map(\.kind) }, [[.unreadable]])
        let folder = try #require(saved.first?.folder?.plainPath)
        chmod(folder + "/module", 0o700)
        expectEqual(c.text(folder + "/module/mine.txt"), "mine\n")
    }

    // A line of the log without its two commits. The one it named could be the only trace of it.
    @Test func aDamagedLogKeepsTheCopy() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let log = c.record + "/logs/HEAD"
        try ((c.text(log) ?? "") + "damaged line\n").write(
            toFile: log, atomically: false, encoding: .utf8)
        await expectEqual(c.finish().first?.reasons.map(\.kind), [.unreadable])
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
        expectEqual(saved.first?.reasons.map(\.kind).contains(.unreadable), true)
        expectEqual(c.text((saved.first?.folder?.plainPath ?? "") + "/a.txt"), "one\n")
    }

    // The input folder is closed. Bifrost made it, so it opens it up again and saves your file.
    @Test func aClosedInputFolderIsKept() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("notes.md", in: c.input)
        chmod(c.input, 0)
        let saved = await c.finish()
        expectEqual(saved.first?.reasons.contains { $0.kind == .input }, true)
        let item = try #require(saved.first?.folder?.deletingLastPathComponent().plainPath)
        expectEqual(c.text(item + "/input/notes.md"), "mine\n")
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
            try await expectEqual(c.f.store.removeAllClones().repos, [c.pr.repo])
        } catch {
            #expect(["owner", "repos"].contains(kind), "\(error)")
        }
        #expect(c.f.exists(clone + "/.git/HEAD"))
        c.reads.onRead { _ in nil }
        await c.saved.idle()
        let folder = await c.saved.list().first?.folder?.plainPath ?? c.path
        expectEqual(c.text(folder + "/mine.txt"), "mine\n")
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
        try expectEqual(FileManager.default.contentsOfDirectory(atPath: root).count, 1)
    }

    // The next start finds an item it can't read. A folder with no note in it is a leftover, and
    // this one only looks like that.
    @Test func aNewStartKeepsAnItemItCannotRead() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("mine.txt")
        let saved = await c.finish()
        let item = c.root + "/" + (try #require(saved.first?.id))
        try FileManager.default.moveItem(atPath: item + "/saved.json", toPath: c.f.root + "/note")
        chmod(item, 0)
        _ = await c.restart()
        expectEqual(chmod(item, 0o700), 0)
        expectEqual(c.text(item + "/repo-a-7/mine.txt"), "mine\n")
        try FileManager.default.moveItem(atPath: c.f.root + "/note", toPath: item + "/saved.json")
        await expectEqual(c.restart().saved.list(), saved)
    }
}

extension SavedCopiesTests.Rounds {
    // You made a commit in the copy by hand, and the next round needs another one. The commit gets
    // a ref and a row before the copy moves on, and the Event log names it. When the copy goes
    // later, it isn't there twice.
    @Test func aCommitOfYoursGetsItsRefFirst() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        #expect(try await c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        #expect(!c.f.exists(c.path + "/mine.txt"))
        let saved = await c.saved.list()
        expectEqual(saved.map { $0.reasons.map(\.kind) }, [[.earlierCommits]])
        #expect(saved.first?.reasons.first?.names == [mine] && saved.first?.folder == nil)
        expectEqual(c.f.events.values, [CopyTexts.leftBehind(c.pr, try #require(CommitID(mine)))])
        await expectEqual(c.finish(), saved)
        #expect(try await c.survives(mine))
        #expect(await c.saved.delete(try #require(saved.first?.id)) == nil)
        #expect(await c.isGone())
    }

    // The ref can't be made, so the copy doesn't move. The next round gets a copy of its own,
    // and yours is saved whole, or stays where it is when the disk takes nothing at all.
    @Test(arguments: [false, true])
    func withoutARefTheCopyStaysAtYourCommit(_ isDiskFull: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        let blocked = isDiskFull ? c.root : c.clone + ".git/refs/bifrost/saved"
        try "".write(toFile: blocked, atomically: false, encoding: .utf8)
        await expectEqual(c.f.store.copies.discardAll(c.pr, to: c.head), false)
        await expectEqual(c.f.gitOutput(["rev-parse", "HEAD"], in: c.path), mine)
        #expect(c.f.exists(c.path + "/mine.txt") && c.f.events.values.isEmpty)
        await #expect(throws: RepoError.self) {
            _ = try await c.f.store.copies.placeWorktree(c.pr, head: c.head)
        }
        await expectEqual(c.f.gitOutput(["rev-parse", "HEAD"], in: c.path), mine)
        try FileManager.default.removeItem(atPath: blocked)
        #expect(try await c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        await expectEqual(c.saved.list().first?.reasons.first?.names, [mine])
    }

    // An own request that didn't go turns its commit back into changes. The files stay, and git
    // keeps the commit until the copy goes, when it gets its ref.
    @Test func anUncommittedCommitIsStillThere() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit("mine.txt")
        #expect(await c.f.store.copies.uncommit(c.pr, to: c.head))
        expectEqual(c.text(c.path + "/mine.txt"), "mine\n")
        try await c.git("gc", "-q", "--prune=now", in: c.clone)
        await expectEqual(c.f.gitOutput(["cat-file", "-t", mine], in: c.clone), "commit")
        await expectEqual(c.finish().first?.reasons.map(\.kind), [.files, .earlierCommits])
        #expect(try await c.survives(mine))
    }

    // A file that git ignores and that somebody saves in the copy while a round uses it: alone, or
    // in a folder that's ignored whole. Nothing after the turn or before the next one takes it, and
    // the copy with the build in it is used again.
    @Test(arguments: [".env", ".build/mine.txt"])
    func anIgnoredFileOutlivesTheRounds(_ file: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write(".build/debug/app.o", "made\n")
        try c.write("a.txt", "round\n")
        try c.write(file)
        await c.f.store.copies.markTurn(c.pr, listed: ["a.txt"])
        #expect(await c.f.store.copies.resetIfKnown(c.pr))
        #expect(c.text(c.path + "/" + file) == "mine\n" && c.text(c.path + "/a.txt") == "one\n")
        #expect(try await c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        expectEqual(c.text(c.path + "/" + file), "mine\n")
        expectEqual(c.text(c.path + "/.build/debug/app.o"), "made\n")
        #expect(await c.saved.list().isEmpty)
        // At the end it's saved like any other work.
        await expectEqual(c.finish().first?.reasons.map(\.kind), [.ignored])
    }

    // Bifrost stopped while git moved the copy to another commit, so one file is the new commit's
    // and the copy is still at the old one. Nobody knows that file any more: the next round asks,
    // and a copy that has to go is saved whole, with what git ignores.
    @Test func aMoveThatWasCutOffLosesNothing() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write(".env")
        try c.write("a.txt", "the new commit\n")
        try c.write("dir/b.txt", "somebody's\n")
        let store = await c.restart()
        await expectEqual(store.copies.unknownChanges(c.pr), ["a.txt", "dir/b.txt"])
        await expectEqual(store.copies.resetIfKnown(c.pr, to: c.head), false)
        #expect(try await !store.copies.placeWorktree(c.pr, head: c.head).isKept)
        let saved = await store.saved.list()
        let folder = try #require(saved.first?.folder?.plainPath)
        #expect(saved.count == 1 && c.text(folder + "/.env") == "mine\n")
        expectEqual(c.text(folder + "/dir/b.txt"), "somebody's\n")
        expectEqual(c.text(c.path + "/a.txt"), "one\n")
    }

    enum Unknown: CaseIterable { case edit, otherEdit, new, ignoredInTheWay, hidden }

    // The copy moves to a commit that changes a.txt and adds late.txt, and somebody's file is in
    // it: git refuses to write over it, or takes it along without a word. Either way the copy goes
    // aside whole, and the round gets a new one.
    @Test(arguments: Unknown.allCases)
    func aFileNobodyKnowsSendsTheCopyAside(_ kind: Unknown) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("a.txt", "two\n")
        try await c.git("add", "a.txt")
        let next = try await c.commit("late.txt")
        try await c.git("update-ref", "refs/bifrost/pr/7", next, in: c.clone)
        try await c.git("checkout", "-q", "--detach", c.head.hex)
        let file: String
        switch kind {
        case .edit: file = "a.txt"
        case .otherEdit, .hidden: file = "dir/b.txt"
        case .new, .ignoredInTheWay: file = "late.txt"
        }
        if kind == .ignoredInTheWay { try exclude("late.txt", c) }
        try c.write(file, "somebody's\n")
        if kind == .hidden { try await c.git("update-index", "--assume-unchanged", file) }
        let commit = try #require(CommitID(next))
        #expect(try await !c.f.store.copies.placeWorktree(c.pr, head: commit).isKept)
        await c.saved.idle()
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        expectEqual(c.text(folder + "/" + file), "somebody's\n")
        #expect(c.text(c.path + "/a.txt") == "two\n" && c.text(c.path + "/late.txt") == "mine\n")
    }

    // Settings that a program outside the sandbox could read, which a round left where git ignores
    // them. No other round gets that copy.
    @Test(arguments: [
        ".claude/settings.local.json", ".mcp.json", "dir/.envrc", ".IDEA/x.xml", "mise.toml",
    ])
    func settingsNeverStayForTheNextRound(_ file: String) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try exclude("*.json\n.envrc\n.IDEA\nmise.toml", c)
        try c.write(file)
        await expectEqual(c.f.store.copies.unknownChanges(c.pr), [])
        #expect(try await !c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        #expect(!c.f.exists(c.path + "/" + file))
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        expectEqual(c.text(folder + "/" + file), "mine\n")
    }

    // Files that git ignores in the clone, without a word in the PR.
    private func exclude(_ names: String, _ c: Copy) throws {
        try c.write("exclude", names + "\n", in: c.clone + ".git/info")
    }

    // Discard changes takes only what the question named. A file that changed or came after
    // it stays, and so does one that git ignores.
    @Test func aDiscardTakesOnlyWhatItNamed() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("a.txt", "asked\n")
        try c.write("asked.txt")
        try c.write("dir/b.txt", "asked\n")
        try c.write(".env")
        let asked = try #require(await c.f.store.copies.stamps(c.pr))
        try c.write("dir/b.txt", "written later\n")
        try c.write("later.txt")
        #expect(await c.f.store.copies.discard(c.pr, asked, to: c.head))
        #expect(c.text(c.path + "/a.txt") == "one\n" && !c.f.exists(c.path + "/asked.txt"))
        await expectEqual(c.f.store.copies.unknownChanges(c.pr), ["dir/b.txt", "later.txt"])
        expectEqual(c.text(c.path + "/dir/b.txt"), "written later\n")
        expectEqual(c.text(c.path + "/.env"), "mine\n")
    }

    // A folder in the copy that nobody can open. git status only warns about it, so the look has to
    // find it: the round gets a new copy, and the old one is saved.
    @Test func aFolderThatCannotBeReadGoesToNoRound() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write("closed/mine.txt")
        expectEqual(chmod(c.path + "/closed", 0), 0)
        #expect(try await !c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        #expect(!c.f.exists(c.path + "/closed"))
        let saved = await c.saved.list()
        expectEqual(saved.map(\.reasons), [[CopyReason(.unreadable)]])
        let folder = try #require(saved.first?.folder?.plainPath)
        chmod(folder + "/closed", 0o700)
        expectEqual(c.text(folder + "/closed/mine.txt"), "mine\n")
    }

    // Somebody made a repository of their own in the copy. A reset used to write its .git file over
    // it, commits and all.
    @Test func aRepositoryOfYourOwnInTheCopyIsKept() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try FileManager.default.removeItem(atPath: c.path + "/.git")
        try await c.git("init", "-q")
        let mine = try await c.commit("mine.txt")
        await expectEqual(c.f.store.copies.discardAll(c.pr, to: c.head), false)
        await expectEqual(c.f.gitOutput(["rev-parse", "HEAD"], in: c.path), mine)
        #expect(try await !c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        let folder = try #require(await c.saved.list().first?.folder?.plainPath)
        await expectEqual(c.f.gitOutput(["rev-parse", "HEAD"], in: folder), mine)
    }

    // git lists a repository in a folder of the copy as one file. A discard leaves it alone, with
    // its commit and what it ignores, and takes nothing else either.
    @Test func aDiscardLeavesARepositoryInAFolder() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let demo = c.path + "/demo"
        try c.write("mine.txt", in: demo)
        try c.write(".gitignore", ".env\n", in: demo)
        try c.write(".env", in: demo)
        try await c.git("init", "-q", in: demo)
        try await c.git("add", ".", in: demo)
        try await c.git("commit", "-q", "-m", "mine", in: demo)
        let mine = await c.f.gitOutput(["rev-parse", "HEAD"], in: demo)
        try c.write("a.txt")
        await expectEqual(c.f.store.copies.unknownChanges(c.pr), ["a.txt", "demo/"])
        await expectEqual(c.f.store.copies.discardAll(c.pr, to: c.head), false)
        await expectEqual(c.f.gitOutput(["rev-parse", "HEAD"], in: demo), mine)
        #expect(c.text(demo + "/.env") == "mine\n" && c.text(c.path + "/a.txt") == "mine\n")
        await expectEqual(c.f.store.copies.unknownChanges(c.pr), ["a.txt", "demo/"])
    }

    // git never forgets by itself what only a copy knows, also when you deleted its folder.
    @Test func theCloneForgetsNothingByItself() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        for expiry in GitExpiry.allCases {
            await expectEqual(c.f.gitOutput(["config", expiry.rawValue], in: c.clone), "never")
        }
    }
}

// The folders that a tool can make again, as each tool leaves them.
enum CopyCache: String, CaseIterable, Sendable {
    case swift, python, npm, pnpm, yarn

    var folder: String {
        switch self {
        case .swift: "app/.build"
        case .python: "app/__pycache__"
        case .npm, .pnpm, .yarn: "app/node_modules"
        }
    }
    // One that the tool made, and the last one it wrote.
    var file: String {
        switch self {
        case .swift: folder + "/debug/app.o"
        case .python: folder + "/m.pyc"
        case .npm, .yarn: folder + "/one/i.js"
        case .pnpm: folder + "/.pnpm/one/i.js"
        }
    }
    var mark: String? {
        switch self {
        case .swift: folder + "/CACHEDIR.TAG"
        case .python: nil
        case .npm: folder + "/.package-lock.json"
        case .pnpm: folder + "/.pnpm-workspace-state-v1.json"
        case .yarn: folder + "/.yarn-integrity"
        }
    }

    static let tag = "Signature: 8a477f597d28d172789f06886806bc55\n# Made by a tool\n"
}

extension Copy {
    // A copy of a repository with a project for each tool, and the caches in it.
    init(with caches: [CopyCache], files: [String: String] = [:]) async throws {
        let base = [
            ".gitignore": ".env\n.build/\n__pycache__/\nnode_modules/\n",
            "app/m.py": "x = 1\n", "app/package.json": "{}\n", "app/Package.swift": "// tiny\n",
        ]
        try await self.init(files: base.merging(files) { $1 })
        for cache in caches { try make(cache) }
    }

    func make(_ cache: CopyCache) throws {
        try write(cache.file, "made\n")
        try age(cache.file, by: 7200)
        switch cache {
        case .swift: try link(cache.folder + "/latest", to: "debug")
        case .pnpm: try link(cache.folder + "/one", to: ".pnpm/one")
        case .python, .npm, .yarn: break
        }
        guard let mark = cache.mark else { return }
        try write(mark, cache == .swift ? CopyCache.tag : "{}\n")
        try age(mark, by: 3600)
    }

    func link(_ file: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: path + "/" + file, withDestinationPath: target)
        try age(file, by: 7200)
    }

    // Make a file older, as a finished copy is seldom a second old.
    func age(_ file: String, by seconds: Int) throws {
        var info = stat()
        expectEqual(lstat(path + "/" + file, &info), 0)
        info.st_mtimespec.tv_sec -= seconds
        let times = [info.st_mtimespec, info.st_mtimespec]
        expectEqual(utimensat(AT_FDCWD, path + "/" + file, times, AT_SYMLINK_NOFOLLOW), 0)
    }
}

extension SavedCopiesTests.Caches {
    // A finished copy with nothing but caches goes, and a round before that leaves them alone.
    @Test(arguments: CopyCache.allCases)
    func aCacheKeepsNoFinishedCopy(_ cache: CopyCache) async throws {
        let c = try await Copy(with: [cache])
        defer { c.f.folder.remove() }
        if cache == .npm {
            // What a test run leaves there after the install.
            try c.write(cache.folder + "/.vite/results.json")
            try c.age(cache.folder + "/.vite/results.json", by: 60)
            try c.write(cache.folder + "/one/.DS_Store")
        }
        let whole = PathStamp(c.path + "/" + cache.file)
        #expect(await c.f.store.copies.resetIfKnown(c.pr))
        #expect(try await c.f.store.copies.placeWorktree(c.pr, head: c.head).isKept)
        expectEqual(PathStamp(c.path + "/" + cache.file), whole)
        // The copy of an open PR that Bifrost doesn't see for a while stays for it.
        #expect(await c.f.store.copies.hasWork(c.pr))
        await c.finishesClean()
        #expect(await c.isGone())
    }

    // The .build that SwiftPM of this Mac makes counts, also after a build that failed.
    @Test(arguments: ["print(1)\n", "let x: Int = 1.5\n"])
    func aRealSwiftBuildKeepsNoFinishedCopy(_ main: String) async throws {
        let manifest = """
            // swift-tools-version: 5.9
            import PackageDescription
            let package = Package(name: "tiny", targets: [.executableTarget(name: "tiny")])

            """
        let c = try await Copy(
            with: [], files: ["app/Package.swift": manifest, "app/Sources/tiny/main.swift": main])
        defer { c.f.folder.remove() }
        // The tests run in a sandbox, and macOS refuses SwiftPM's own inside it.
        let home = c.f.root + "/home"
        let options = ["cache", "config", "security"].flatMap { ["--\($0)-path", home + "/" + $0] }
        let result = await ProcessRunner().run(
            Command(
                "/usr/bin/swift", ["build", "--disable-sandbox"] + options,
                directory: c.path + "/app",
                environment: ["PATH": "/usr/bin:/bin", "HOME": home], timeout: .seconds(120)))
        expectEqual(result.succeeded, main.hasPrefix("print"), "\(result.stdout)\(result.stderr)")
        let made = try #require(FileManager.default.enumerator(atPath: c.path + "/app/.build"))
            .compactMap { $0 as? String }
        #expect(made.contains("CACHEDIR.TAG") && made.count > 5)
        for name in made { try c.age("app/.build/" + name, by: 3600) }
        await c.finishesClean()
        #expect(await c.isGone())
    }

    // A reason names the first 20 files, and what comes after those counts as well.
    @Test(arguments: [false, true])
    func manyCachesHideNoFile(_ hasFile: Bool) async throws {
        let folders = (10..<35).map { "p\($0)" }
        let c = try await Copy(
            with: [], files: Dictionary(uniqueKeysWithValues: folders.map { ($0 + "/m.py", "") }))
        defer { c.f.folder.remove() }
        for folder in folders {
            try c.write(folder + "/__pycache__/m.pyc")
            try c.age(folder + "/__pycache__/m.pyc", by: 3600)
        }
        if hasFile { try c.write("z/.env") }
        let saved = await c.finish()
        expectEqual(saved.map(\.reasons), (hasFile ? [[CopyReason(.ignored, ["z/"])]] : []))
        await expectEqual(c.isGone(), !hasFile)
    }

    enum Doubt: String, CaseIterable, Sendable {
        case env, noTag, wrongTag, linkedTag, noManifest, noRecord
        case edit, source, tracked, checkout, linkOut, absoluteLink, secondName, closed
    }

    // Neither a name nor a tag nor a manifest outweighs what's inside, or next to it.
    @Test(arguments: Doubt.allCases)
    func aDoubtAboutACacheKeepsTheCopy(_ doubt: Doubt) async throws {
        let cache: CopyCache =
            switch doubt {
            case .noTag, .wrongTag, .linkedTag, .checkout, .closed: .swift
            case .source: .python
            default: .npm
            }
        let c = try await Copy(with: [cache])
        defer { c.f.folder.remove() }
        let (fm, mark) = (FileManager.default, cache.mark ?? "")
        var file = cache.file
        var names = [cache.folder + "/"]
        func mine(_ name: String, by seconds: Int = 7200) throws {
            file = name
            try c.write(name)
            try c.age(name, by: seconds)
        }
        // What's staged is on GitHub as well.
        func published() async throws {
            try await c.git("commit", "-q", "-m", "theirs")
            try await c.git("update-ref", "refs/bifrost/pr/7", "HEAD")
        }
        switch doubt {
        case .env:
            try mine(".env")
            names = [".env"]
        case .noTag, .noRecord: try fm.removeItem(atPath: c.path + "/" + mark)
        case .wrongTag: try mine(mark)
        case .linkedTag:
            try fm.moveItem(atPath: c.path + "/" + mark, toPath: c.path + "/app/.build/tag")
            try c.link(mark, to: "tag")
        case .noManifest:
            try await c.git("rm", "-q", "app/package.json")
            try await published()
        case .edit: try mine(cache.file, by: 60)
        case .source: try mine(cache.folder + "/notes.py")
        case .tracked:
            try mine(cache.folder + "/two/i.js")
            try await c.git("add", "-f", file)
            try await published()
            names = [mark, cache.folder + "/one/"]
        case .checkout:
            try mine("app/.build/checkouts/dep/a.swift")
            try await c.git("init", "-q", in: c.path + "/app/.build/checkouts/dep")
        case .linkOut: try c.link("app/node_modules/dep", to: "../../../dep")
        case .absoluteLink: try c.link("app/node_modules/dep", to: c.f.root + "/dep")
        case .secondName:
            expectEqual(Darwin.link(c.path + "/" + file, c.f.root + "/second"), 0)
        case .closed: expectEqual(chmod(c.path + "/app/.build/debug", 0), 0)
        }
        let text = c.text(c.path + "/" + file)
        let whole = PathStamp(c.path + "/app/m.py").inode
        let saved = await c.finish()
        if doubt == .closed {
            // git can't look in there either.
            expectEqual(saved.count, 1)
        } else {
            expectEqual(saved.map(\.reasons), [[CopyReason(.ignored, names)]])
        }
        let folder = try #require(saved.first?.folder?.plainPath)
        chmod(folder + "/app/.build/debug", 0o700)
        // Nothing of it was deleted and put back.
        expectEqual(PathStamp(folder + "/app/m.py").inode, whole)
        #expect(c.f.exists(folder + "/" + file) && (doubt == .closed || text != nil))
        #expect(doubt == .closed || c.text(folder + "/" + file) == text)
    }

    enum Late: String, CaseIterable, Sendable { case new, replaced }

    // A save in a cache while the copy goes: at the second look and right before the delete, when
    // the PR is done and when the next round needs a new copy.
    @Test(arguments: [CopyCache.swift, .python, .npm], [false, true])
    func lateWorkInACacheIsKept(_ cache: CopyCache, _ isAtTheDelete: Bool) async throws {
        for late in Late.allCases {
            for isRound in [false, true] {
                let c = try await Copy(with: [cache])
                defer { c.f.folder.remove() }
                let file = late == .new ? cache.folder + "/late.pyc" : cache.file
                // It's written outside the copy, or git could see it there before the rename.
                let new = c.f.root + "/new.tmp"
                let step: @Sendable (String) -> Void = { folder in
                    _ = FileManager.default.createFile(atPath: new, contents: Data("late\n".utf8))
                    rename(new, folder + "/" + file)
                }
                if isAtTheDelete { c.beforeTheDelete(step) } else { c.atTheSecondLook(step) }
                if isRound {
                    _ = try await c.f.store.copies.prepareWorktree(c.pr, head: c.head)
                    await c.saved.idle()
                } else {
                    _ = await c.finish()
                }
                let saved = await c.saved.list()
                expectEqual(
                    saved.map(\.reasons), [[CopyReason(.ignored, [cache.folder + "/"])]],
                    "\(late) \(isRound)")
                let folder = try #require(saved.first?.folder?.plainPath)
                expectEqual(c.text(folder + "/" + file), "late\n")
                expectEqual(c.text(folder + "/a.txt"), "one\n")
            }
        }
    }

    // Bifrost stopped with half of a cache gone. The rest goes at the next start, unless somebody
    // saved a file in it since.
    @Test(arguments: [CopyCache.swift, .npm], [false, true])
    func aStopHalfwayThroughACache(_ cache: CopyCache, _ isLate: Bool) async throws {
        let c = try await Copy(with: [cache])
        defer { c.f.folder.remove() }
        let (root, reviews, stop) = (c.root, c.f.root + "/reviews", c.f.root + "/stop")
        let mark = try #require(cache.mark)
        c.hook.onChange {
            let fm = FileManager.default
            guard !fm.fileExists(atPath: stop),
                let id = try? fm.contentsOfDirectory(atPath: root).first,
                fm.fileExists(atPath: root + "/\(id)/repo-a-7/" + mark),
                !fm.fileExists(atPath: root + "/\(id)/repo-a-7/" + cache.file)
            else { return }
            try? fm.copyItem(atPath: reviews, toPath: stop)
        }
        await c.finishesClean()
        c.hook.onChange(nil)
        try FileManager.default.removeItem(atPath: reviews)
        try FileManager.default.moveItem(atPath: stop, toPath: reviews)
        let id = try #require(try FileManager.default.contentsOfDirectory(atPath: root).first)
        let folder = root + "/\(id)/repo-a-7"
        #expect(c.f.exists(folder + "/" + mark) && !c.f.exists(folder + "/" + cache.file))
        if isLate { try c.write(cache.folder + "/late.txt", in: folder) }
        let saved = await c.restart().saved.list()
        if isLate {
            expectEqual(saved.map(\.reasons), [[CopyReason(.ignored, [cache.folder + "/"])]])
            expectEqual(c.text(folder + "/" + cache.folder + "/late.txt"), "mine\n")
        } else {
            #expect(await c.isGone())
        }
    }
}

extension SavedCopiesTests.Clearing {
    // A tool made a folder read-only, as Go does with its modules. Delete opens it up, and leaves a
    // folder that only a link in there leads to as it is.
    @Test func aSavedCopyWithAReadOnlyFolderGoes() async throws {
        let c = try await Copy()
        let outside = c.f.root + "/outside"
        defer {
            chmod(outside, 0o755)
            c.f.folder.remove()
        }
        try c.write("mine.txt")
        try c.write("cache/mod/go.mod")
        try c.write("theirs.txt", in: outside)
        try FileManager.default.createSymbolicLink(
            atPath: c.path + "/cache/mod/link", withDestinationPath: outside)
        chmod(outside, 0o555)
        chmod(c.path + "/cache/mod", 0o555)
        chmod(c.path + "/cache", 0o555)
        let id = try #require(await c.finish().first?.id)
        #expect(await c.saved.delete(id) == nil)
        #expect(await c.saved.list().isEmpty && !c.f.exists(c.root + "/" + id))
        expectEqual(c.f.mode(outside), 0o555)
        #expect(c.f.exists(outside + "/theirs.txt"))
    }

    // A CI fix that waited on a card and was dismissed isn't a commit that somebody left behind.
    // The same commit with no card before it is saved.
    @Test(arguments: [false, true])
    func aDismissedFixIsNotSaved(_ wasHeld: Bool) async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let fix = try #require(CommitID(try await c.commit("fix.txt")))
        let held = HeldChanges(git: c.f.store.git)
        if wasHeld {
            let plan = HeldPlan(
                owner: CIHold.item, message: "fix.txt", paths: ["fix.txt"])
            _ = try await held.hold(fix, plan, head: c.head, pr: c.pr)
        }
        try await c.git("reset", "-q", "--hard", c.head.hex)
        await held.drop([fix], of: c.pr)
        await expectEqual(
            c.finish().map { $0.reasons.map(\.kind) }, (wasHeld ? [] : [[.earlierCommits]]))
    }
}
