// The Git set-ups that a clone or a copy can trip over (docs/behaviour/reviews.md, "Clones and
// trust"), each in a throwaway repository that's set up that way, with the real git.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the Git set-ups of a clone", .testTimeLimit, .tags(.realProcess))
struct GitSetupTests {
    @MainActor @Suite("your git and its config", .serialized)
    struct Config {}
    @MainActor @Suite("files that git always lists", .serialized)
    struct Listed {}
    @MainActor @Suite("a copy that's half made", .serialized)
    struct HalfMade {}
    @MainActor @Suite("locks and refs", .serialized)
    struct Locks {}
}

private let name = RepoName("owner-a/repo-a")!
private let pr = PRKey(repo: name, number: 7)!

@MainActor
extension RepoFixture {
    fileprivate var copy: String { GitPlace.worktree(pr, layout) }
    fileprivate var record: String { GitPlace.adminFolder(pr, layout) }

    fileprivate func text(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    fileprivate func write(_ path: String, _ text: String) throws {
        try text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    // A commit in the source whose files have just these bytes, whatever git would make of them,
    // as the head of PR 7.
    fileprivate func rawHead(_ files: [(path: String, text: String)]) async throws -> CommitID {
        let work = root + "/work/" + name.key
        for (path, text) in files {
            try write(work + "/raw", text)
            let id = await gitOutput(["hash-object", "-w", "--no-filters", "raw"], in: work)
            try FileManager.default.removeItem(atPath: work + "/raw")
            try await setup(
                [
                    "-c", "core.ignorecase=false", "update-index", "--add", "--cacheinfo",
                    "100644,\(id),\(path)",
                ], in: work)
        }
        try await setup(["commit", "-q", "-m", "raw"], in: work)
        try await setup(
            ["push", "-q", root + "/sources/" + name.key + ".git", "HEAD:refs/pull/7/head"],
            in: work)
        let head = try #require(CommitID(await gitOutput(["rev-parse", "HEAD"], in: work)))
        try await store.clones.ensureClone(name)
        _ = try await store.git.fetchPR(pr, base: try #require(BranchName("main")))
        return head
    }

    // Finish with the copy, and give what's saved.
    fileprivate func finish(_ store: RepoStore) async -> [SavedCopy] {
        await expectEqual(store.saved.setAside(pr, withInput: true), .free)
        await store.saved.idle()
        return await store.saved.list()
    }
}

extension GitSetupTests.Config {
    // A rule that sends every address of GitHub to ssh, or in a test every folder to one that isn't
    // there. The clone, a fetch, the files that a checkout downloads and the address of a push all
    // stay what they are.
    @Test func anInsteadOfRuleMovesNoAddress() async throws {
        let f = try RepoFixture(
            userConfig: """
                [url "file:///nowhere/"]
                    insteadOf = file:///
                    pushInsteadOf = file:///
                """)
        defer { f.folder.remove() }
        try await f.source(name)
        let head = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let fetched = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        expectEqual(fetched.head, head)
        _ = try await f.store.copies.prepareWorktree(pr, head: head)
        expectEqual(f.text(f.copy + "/a.txt"), "two\n")
        for push in [false, true] {
            let urls = await f.store.git.run(.remoteURLs(push: push), in: .clone(name))
            expectEqual(urls.stdout.trimmed(), f.address(name).absoluteString)
        }
    }

    // A round says before it starts that git has nobody to commit as. git would else make up an
    // address of the names of the user and the Mac.
    @Test func aRoundNeedsAnIdentity() async throws {
        let f = try RepoFixture(identity: nil)
        defer { f.folder.remove() }
        let head = try await f.source(name)
        try await f.store.clones.ensureClone(name)
        await expectEqual(f.store.clones.identities(), [name: ""])
        await #expect(
            throws: RepoError.git(
                RepoError.prepareFailed + "git has no name or email for commits, so set user.name "
                    + "and user.email first.")
        ) { try await f.store.copies.placeWorktree(pr, head: head) }
        #expect(!f.exists(f.copy))
        try f.write(f.clone(name) + ".git/config", (f.text(f.clone(name) + ".git/config") ?? "")
            + "[user]\n    name = Test\n    email = test@example.invalid\n")
        _ = try await f.store.copies.placeWorktree(pr, head: head)
        #expect(f.exists(f.copy + "/a.txt"))
    }

    // Settings shows who git commits as. An includeIf can give one clone another address than your
    // home folder has, so each clone is asked, and one that's damaged says nothing.
    @Test func eachCloneSaysWhoItCommitsAs() async throws {
        let f = try RepoFixture(
            userConfig: """
                [user]
                    name = Test
                    email = test@example.invalid
                [includeIf "hasconfig:remote.*.url:**/owner-b/**"]
                    path = gitconfig-work
                """, identity: nil)
        defer { f.folder.remove() }
        try f.write(f.root + "/gitconfig-work", "[user]\n    email = work@example.invalid\n")
        await expectEqual(f.store.clones.identities(), [:])
        let other = RepoName("owner-b/repo-b")!
        for repo in [name, other] {
            try await f.source(repo)
            try await f.store.clones.ensureClone(repo)
        }
        await expectEqual(
            f.store.clones.identities(),
            [name: "Test <test@example.invalid>", other: "Test <work@example.invalid>"])
        try FileManager.default.removeItem(atPath: f.clone(name) + ".git")
        await expectEqual(
            f.store.clones.identities(), [other: "Test <work@example.invalid>"])
    }

    @Test(arguments: [
        ("git version 2.39.5 (Apple Git-154)\n", "2.39.5"), ("git version 2.40.0\n", nil),
        ("git version 3.0.1\n", nil), ("something else\n", nil),
    ])
    func aRoundNeedsAGitThatIsNewEnough(_ said: String, _ old: String?) async throws {
        let f = try RepoFixture(runner: FakeRunner(ExecResult(.exited(0), stdout: said)))
        defer { f.folder.remove() }
        await expectEqual(
            f.git.commitRefusal(in: name),
            old.map { "Bifrost needs git 2.40 or newer, and this Mac has \($0)." })
    }

    // More paths than macOS takes in one command, as a build folder that git doesn't ignore has.
    @Test func anyNumberOfPathsCanBeAskedFor() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let head = try await f.source(name)
        try await f.store.clones.ensureClone(name)
        let folder = "build/" + String(repeating: "x", count: 100)
        let paths = (0..<12_000).map { "\(folder)/\($0).o" } + ["a.txt"]
        let entries = try await f.store.git.entries(of: head, at: paths, in: name)
        expectEqual(Set(entries.keys), ["a.txt"])
    }
}

extension GitSetupTests.Listed {
    // The commit has old line ends and .gitattributes asks for others, so git lists the file as
    // changed from the moment its time changes. Nobody changed it, so no round stops for it after a
    // restart, and the finished copy isn't saved. An edit, a new mode and a staged change count.
    @Test func oldLineEndsAreNoChange() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        try await f.source(name, files: [".gitattributes": "*.txt text\n", "b.md": "b\n"])
        let head = try await f.rawHead([("a.txt", "one\r\ntwo\r\n")])
        _ = try await f.store.copies.prepareWorktree(pr, head: head)
        let file = f.copy + "/a.txt"
        func touch() throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file)
        }
        try touch()
        let store = f.restart()
        await expectEqual(store.git.run(.status, in: .worktree(pr)).stdout, " M a.txt\0")
        await expectEqual(store.copies.unknownChanges(pr), [])
        guard case .kept = try await store.copies.placeWorktree(pr, head: head) else {
            Issue.record("the copy was made again")
            return
        }
        chmod(file, 0o755)
        await expectEqual(store.copies.unknownChanges(pr), ["a.txt"])
        chmod(file, 0o644)
        try f.write(file, "one\r\nmine\r\n")
        await expectEqual(store.copies.unknownChanges(pr), ["a.txt"])
        try await f.setup(["add", "a.txt"], in: f.copy)
        try f.write(file, "one\r\ntwo\r\n")
        await expectEqual(store.copies.unknownChanges(pr), ["a.txt"])
        try await f.setup(["reset", "-q"], in: f.copy)
        try touch()
        await expectEqual(f.finish(f.restart()), [])
        #expect(!f.exists(f.copy))
    }

    // Two names that differ only in case are one file on the disk, with the bytes of either.
    @Test func namesThatDifferOnlyInCaseAreNoChange() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        try await f.source(name, files: ["b.md": "b\n"])
        let head = try await f.rawHead([("Read.txt", "upper\n"), ("read.txt", "lower case\n")])
        _ = try await f.store.copies.prepareWorktree(pr, head: head)
        let store = f.restart()
        await expectEqual(
            GitStatus.edited(store.git.run(.status, in: .worktree(pr)).stdout).count, 1)
        await expectEqual(store.copies.unknownChanges(pr), [])
        try f.write(f.copy + "/read.txt", "mine\n")
        #expect(await store.copies.unknownChanges(pr)?.isEmpty == false)
        let saved = try #require(await f.finish(store).first?.folder?.plainPath)
        expectEqual(f.text(saved + "/read.txt"), "mine\n")
    }
}

extension GitSetupTests.HalfMade {
    // Bifrost stopped before the first file was there: nothing's left of the copy.
    @Test func aCopyWithNoFilesGoes() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let head = try await f.source(name)
        try await f.store.clones.ensureClone(name)
        try await f.store.git.mustRun(
            .worktreeAdd(f.layout.worktree(name, number: 7), head), name)
        #expect(f.exists(f.record + "/locked"))
        let store = f.restart()
        await expectEqual(store.saved.reasons(pr), [])
        #expect(!f.exists(f.copy) && !f.exists(f.record))
        _ = try await store.copies.placeWorktree(pr, head: head)
        #expect(f.exists(f.copy + "/a.txt") && !f.exists(f.record + "/locked"))
    }

    // Bifrost stopped halfway through the files, so there's a lock and no index, some files are
    // missing and the last one is empty. The rest comes, and only what somebody saved in there
    // counts as a change. It's never written over.
    @Test(arguments: [false, true])
    func aHalfMadeCopyIsFinished(_ hasWork: Bool) async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let head = try await f.source(
            name, files: ["a.txt": "one\n", "b.txt": "two\n", "dir/c.txt": "three\n"])
        try await f.store.clones.ensureClone(name)
        try await f.store.git.mustRun(
            .worktreeAdd(f.layout.worktree(name, number: 7), head), name)
        #expect(await f.store.git.run(.checkout(head), in: .worktree(pr)).succeeded)
        try await f.setup(
            ["update-ref", "refs/bifrost/placed/7/\(head.hex)", head.hex], in: f.clone(name))
        let files = FileManager.default
        try files.moveItem(atPath: f.record + "/index", toPath: f.record + "/index.lock")
        try files.removeItem(atPath: f.copy + "/dir")
        try f.write(f.copy + "/b.txt", "")
        if hasWork {
            try f.write(f.copy + "/a.txt", "mine\n")
            try f.write(f.copy + "/new.txt", "new\n")
        }
        let store = f.restart()
        await expectEqual(store.copies.unknownChanges(pr), (hasWork ? ["a.txt", "new.txt"] : []))
        expectEqual(f.text(f.copy + "/b.txt"), "two\n")
        expectEqual(f.text(f.copy + "/dir/c.txt"), "three\n")
        #expect(!f.exists(f.record + "/locked"))
        let saved = await f.finish(store)
        guard hasWork else {
            expectEqual(saved, [])
            return
        }
        let folder = try #require(saved.first?.folder?.plainPath)
        expectEqual(f.text(folder + "/a.txt"), "mine\n")
        expectEqual(f.text(folder + "/new.txt"), "new\n")
    }
}

extension GitSetupTests.Locks {
    // A git that was killed left its locks. The first command after a start clears them, but not
    // one that's new, as a git of yours can be at work there.
    @Test func onlyOldLocksGo() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        try await f.source(name)
        let head = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let folder = f.clone(name) + ".git/"
        try FileManager.default.createDirectory(
            atPath: folder + "refs/bifrost/pr", withIntermediateDirectories: true)
        let old = ["refs/bifrost/pr/7.lock", "config.lock", "packed-refs.lock"].map { folder + $0 }
        for path in old {
            try f.write(path, "")
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: path)
        }
        let new = folder + "index.lock"
        try f.write(new, "")
        let fetched = try await f.restart().git.fetchPR(
            pr, base: try #require(BranchName("main")))
        expectEqual(fetched.head, head)
        for path in old { #expect(!f.exists(path)) }
        #expect(f.exists(new))
    }

    // The last look before an approval can come while a round of the same PR fetches, so it leaves
    // the refs of the round alone.
    @Test func anApprovalHasItsOwnRefs() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let main = try await f.source(name)
        let first = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let git = f.store.git
        _ = try await git.fetchPR(pr, base: try #require(BranchName("main")))
        let next = try await f.pullHead(name, number: 7, files: ["a.txt": "three\n"])
        let now = PRNow(key: pr, head: next, target: "main", tip: main)
        await expectEqual(git.target(now, since: main)?.isOnTop, true)
        for (ref, commit) in [("pr/7", first), ("base/7", main), ("approval/7/head", next)] {
            await expectEqual(
                f.gitOutput(["rev-parse", "refs/bifrost/" + ref], in: f.clone(name)), commit.hex)
        }
        // git that fails says nothing about the history.
        let gone = try #require(CommitID(String(repeating: "1", count: 40)))
        await expectEqual(git.isAncestor(first, of: main, in: name), false)
        await expectEqual(git.isAncestor(first, of: gone, in: name), nil)
    }
}
