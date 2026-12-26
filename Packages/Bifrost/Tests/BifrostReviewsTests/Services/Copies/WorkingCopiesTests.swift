// The working copies of Reviews (docs/behaviour/reviews.md, "Clones and trust") with the real git.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private func repo(_ text: String) throws -> RepoName { try #require(RepoName(text)) }

// The tests run real git, a second or two of process starts each, so they sit in lanes: a
// lane runs its tests one at a time and the lanes run side by side. Each test makes its own
// fixture in its own folder and none of them uses the shared set-up, so the lanes share nothing.
@MainActor
@Suite("the working copies of Reviews", .testTimeLimit, .tags(.realProcess))
struct WorkingCopiesTests {
    @MainActor @Suite("a worktree and the changes in it", .serialized)
    struct Worktrees {}
    @MainActor @Suite("the input and round folders of a PR", .serialized)
    struct Folders {}
    @MainActor @Suite("a worktree that stays for the next round", .serialized)
    struct Places {}
    @MainActor @Suite("the checks before a copy is kept or dropped", .serialized)
    struct Checks {}
}

extension WorkingCopiesTests.Worktrees {
    // The worktree of a PR is detached at the head, in <clone>/.bifrost-worktrees/<number>, with
    // mode 0700, and its admin folder is the folder that RepoGit pins.
    @Test func theWorktreeIsDetachedAtTheHead() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.copies.prepareWorktree(pr, head: head)
        let path = worktree.path(percentEncoded: false)
        #expect(path.hasSuffix("/repos/owner-a/repo-a/.bifrost-worktrees/7/"))
        try expectEqual(
            String(contentsOfFile: path + "a.txt", encoding: .utf8), "one\n")
        await expectEqual(f.gitOutput(["rev-parse", "HEAD"], in: path), head.hex)
        #expect(await f.gitOutput(["symbolic-ref", "-q", "HEAD"], in: path).isEmpty)
        #expect(f.exists(GitPlace.adminFolder(pr, f.layout) + "/gitdir"))
        expectEqual(f.mode(path) & 0o077, 0)
        // A second prepare makes the worktree again, with the same admin folder.
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        let again = try await f.store.copies.prepareWorktree(pr, head: head)
        expectEqual(again, worktree)
        try expectEqual(
            String(contentsOfFile: path + "a.txt", encoding: .utf8), "one\n")
        let status = await f.git.run(.status, in: .worktree(pr))
        #expect(status.succeeded)
    }

    // Discard changes counts each file the question named, then puts them back: a changed
    // file, a new one and a deleted one. A changed .git file goes back too, and a file that git
    // ignores stays.
    @Test func aDiscardCountsAndPutsBackEachChange() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(
            name, files: ["a.txt": "one\n", "b.txt": "two\n", ".gitignore": "*.log\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        let gitFile = try String(contentsOfFile: path + ".git", encoding: .utf8)
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        try "log\n".write(toFile: path + "d.log", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "b.txt")
        try "gitdir: /tmp/elsewhere\n".write(
            toFile: path + ".git", atomically: false, encoding: .utf8)
        #expect(await f.store.copies.discardAll(pr, to: head))
        let entries = try FileManager.default.contentsOfDirectory(atPath: path).sorted()
        expectEqual(entries, [".git", ".gitignore", "a.txt", "b.txt", "d.log"])
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "one\n")
        try expectEqual(String(contentsOfFile: path + ".git", encoding: .utf8), gitFile)
        #expect(await f.store.copies.discardAll(pr, to: head))
        expectEqual(f.log.values, [.worktreeReset(pr, changes: 3), .worktreeReset(pr, changes: 0)])
    }

    // The changes of a request session for the check of its result: each changed, new (also in a
    // new folder) and deleted file by its full path in the worktree, and no ignored file.
    @Test func theChangedPathsAreEachChangeOfTheSession() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(
            name, files: ["a.txt": "one\n", "b.txt": "two\n", ".gitignore": "*.log\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        await expectEqual(f.store.copies.changedPaths(pr), [])
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try FileManager.default.createDirectory(
            atPath: path + "src/new", withIntermediateDirectories: true)
        try "new\n".write(toFile: path + "src/new/c.txt", atomically: false, encoding: .utf8)
        try "log\n".write(toFile: path + "d.log", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "b.txt")
        await expectEqual(f.store.copies.changedPaths(pr), ["a.txt", "b.txt", "src/new/c.txt"])
        // A path that starts with a combining mark keeps the mark.
        let marked = "\u{301}e.txt"
        try "mark\n".write(toFile: path + marked, atomically: false, encoding: .utf8)
        let changed = try #require(await f.store.copies.changedPaths(pr))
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
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        await expectEqual(f.store.copies.unknownChanges(pr), [])
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        await expectEqual(f.store.copies.unknownChanges(pr), [])
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "b.txt")
        await expectEqual(f.store.copies.unknownChanges(pr), ["a.txt", "b.txt"])
        // The turn of a round ends: its changes are known.
        await f.store.copies.markLeftovers(pr, only: ["a.txt", "b.txt"])
        await expectEqual(f.store.copies.unknownChanges(pr), [])
        // A person changes the file again, and adds a file.
        try "person, later\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        await expectEqual(f.store.copies.unknownChanges(pr), ["a.txt", "c.txt"])
        // A reset makes the worktree as Bifrost knows it.
        #expect(await f.store.copies.discardAll(pr, to: head))
        await expectEqual(f.store.copies.unknownChanges(pr), [])
    }

    // A turn owns only the files its result lists, so a file that somebody saved while it ran
    // counts as theirs. A listed file that didn't change adds nothing.
    @Test func aTurnOwnsOnlyTheFilesItLists() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n", "b.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "person\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        await f.store.copies.markTurn(pr, listed: ["a.txt", "b.txt"])
        #expect(f.store.copies.hasRecord(pr))
        await expectEqual(f.store.copies.unknownChanges(pr), ["c.txt"])
        await expectEqual(f.store.copies.resetIfKnown(pr), false)
        #expect(f.exists(path + "c.txt"))
        try FileManager.default.removeItem(atPath: path + "c.txt")
        #expect(await f.store.copies.resetIfKnown(pr))
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "one\n")
    }

    // A file that git ignores is never among the changes, and nothing after a round takes it.
    @Test func aFileThatGitIgnoresIsNoChange() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n", ".gitignore": ".env\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        try "KEY=1\n".write(toFile: path + ".env", atomically: false, encoding: .utf8)
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        await expectEqual(f.store.copies.changedPaths(pr), ["a.txt"])
        await f.store.copies.markTurn(pr, listed: ["a.txt", ".env"])
        await expectEqual(f.store.copies.unknownChanges(pr), [])
        #expect(await f.store.copies.resetIfKnown(pr))
        await expectEqual(f.store.copies.changedPaths(pr), [])
        try expectEqual(String(contentsOfFile: path + ".env", encoding: .utf8), "KEY=1\n")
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
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        func text(_ file: String) -> String? {
            try? String(contentsOfFile: path + file, encoding: .utf8)
        }
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        await expectEqual(f.store.copies.putBack(pr, paths: ["a.txt"], to: head), [])
        expectEqual(text("a.txt"), "round\n")
        try FileManager.default.removeItem(atPath: path + "b.txt")
        try "round\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "d.txt", atomically: false, encoding: .utf8)
        try FileManager.default.createDirectory(
            atPath: path + "locked", withIntermediateDirectories: true)
        try "new\n".write(toFile: path + "locked/n.txt", atomically: false, encoding: .utf8)
        await f.store.copies.markLeftovers(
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
        await expectEqual(f.store.copies.putBack(pr, paths: ["a.txt"], to: other), [])
        expectEqual(text("a.txt"), "round\n")
        let failed = await f.store.copies.putBack(
            pr, paths: ["a.txt", "b.txt", "c.txt", "d.txt", "locked/n.txt"], to: head)
        expectEqual(failed, ["locked/n.txt"])
        #expect(text("a.txt") == "one\n" && text("b.txt") == "two\n")
        #expect(text("c.txt") == "person\n" && text("d.txt") == nil)
        await expectEqual(f.store.copies.changedPaths(pr), ["c.txt", "locked/n.txt"])
        expectEqual(
            ProposalTexts.putBackFailedEvent(pr, failed),
            "Reviews: Bifrost couldn't undo a proposed fix in its copy of owner-a/repo-a#7, "
                + "so these files are still changed there: locked/n.txt.")
    }

    // A reset after a round runs only when the worktree has no change that no round made: a
    // change of a person keeps the whole worktree, and with only known changes the reset runs.
    @Test func resetIfKnownKeepsTheChangesOfAPerson() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        try "round\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        await f.store.copies.markLeftovers(pr, only: ["a.txt"])
        try "person\n".write(toFile: path + "b.txt", atomically: false, encoding: .utf8)
        await expectEqual(f.store.copies.resetIfKnown(pr), false)
        await expectEqual(f.store.copies.changedPaths(pr), ["a.txt", "b.txt"])
        try FileManager.default.removeItem(atPath: path + "b.txt")
        #expect(await f.store.copies.resetIfKnown(pr))
        await expectEqual(f.store.copies.changedPaths(pr), [])
    }

    // A commit that did not reach GitHub goes back to changes: HEAD and the index go to the
    // head, and the files of the commit stay. A worktree at the head stays as it is.
    @Test func uncommitKeepsTheFilesOfTheCommit() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        try "own\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "c.txt", atomically: false, encoding: .utf8)
        #expect(await f.git.run(.add(["a.txt", "c.txt"]), in: .worktree(pr)).succeeded)
        #expect(await f.git.run(.commit(message: "own: change"), in: .worktree(pr)).succeeded)
        let made = try #require(await f.store.copies.worktreeHead(pr))
        #expect(made != head)
        await expectEqual(f.store.copies.changedPaths(pr), [])
        await f.store.copies.uncommit(pr, to: head)
        await expectEqual(f.store.copies.worktreeHead(pr), head)
        await expectEqual(f.store.copies.changedPaths(pr), ["a.txt", "c.txt"])
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "own\n")
        await f.store.copies.uncommit(pr, to: head)
        await expectEqual(f.store.copies.worktreeHead(pr), head)
        await expectEqual(f.store.copies.changedPaths(pr), ["a.txt", "c.txt"])
    }
}

extension WorkingCopiesTests.Folders {
    // The input folder of a PR is empty with mode 0700 at each call. When the request goes, the
    // worktree and the input folder go, and git forgets the worktree. The clone stays.
    @Test func aGoneRequestRemovesItsWorktreeAndInputFolder() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name)
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        let input = try await f.store.copies.roundFolder(pr).path(percentEncoded: false)
        #expect(input.hasSuffix("/repos/owner-a/repo-a/.bifrost-io/7/"))
        expectEqual(f.mode(input), 0o700)
        try "{}".write(toFile: input + "result.json", atomically: false, encoding: .utf8)
        try await expectEqual(f.store.copies.roundFolder(pr).path(percentEncoded: false), input)
        #expect(try FileManager.default.contentsOfDirectory(atPath: input).isEmpty)
        try "{}".write(toFile: input + "input.json", atomically: false, encoding: .utf8)
        // The fetch of a PR leaves this ref, and a copy counts as clean only with it.
        try await f.setup(["update-ref", "refs/bifrost/pr/7", head.hex], in: f.clone(name))
        await expectEqual(f.store.saved.setAside(pr, withInput: true), .free)
        await f.store.saved.idle()
        #expect(!f.exists(worktree))
        #expect(!f.exists(input))
        #expect(!f.exists(GitPlace.adminFolder(pr, f.layout)))
        #expect(f.exists(f.clone(name) + ".git/HEAD"))
        // A second time finds nothing.
        await expectEqual(f.store.saved.setAside(pr, withInput: true), .free)
        #expect(await f.store.saved.list().isEmpty)
    }

    // The round folder of a PR has mode 0700 and is empty at the start of each round. Bifrost's own
    // files go, with the build folder, and anything else in there is saved, as it can be a file
    // that you asked the session for.
    @Test func theRoundFolderLosesTheFilesOfTheLastRoundAndSavesYours() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let folder = try await f.store.copies.roundFolder(pr)
        let path = folder.path(percentEncoded: false)
        #expect(path.hasSuffix("/repos/owner-a/repo-a/.bifrost-io/7/"))
        expectEqual(f.mode(path), 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        let last = RoundFiles(folder: folder, token: "0f8a2c1e-5b7d-4c3a-9e21-6d4b8f0a1c2e")
        try "{}".write(to: last.result, atomically: false, encoding: .utf8)
        try FileManager.default.createDirectory(
            atPath: path + "build/debug", withIntermediateDirectories: true)
        try "x".write(toFile: path + "build/debug/a.o", atomically: false, encoding: .utf8)
        await expectEqual(
            f.store.copies.readResult(at: last.result, limit: 10), .data(Data("{}".utf8)))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        try await expectEqual(f.store.copies.roundFolder(pr), folder)
        #expect(await f.store.saved.list().isEmpty)
        expectEqual(f.mode(path), 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        await expectEqual(f.store.copies.readResult(at: last.result, limit: 10), .missing)
        try "{}".write(to: last.result, atomically: false, encoding: .utf8)
        try "mine".write(toFile: path + "notes.md", atomically: false, encoding: .utf8)
        try await expectEqual(f.store.copies.roundFolder(pr), folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        expectEqual(f.mode(path), 0o700)
        let saved = await f.store.saved.list()
        expectEqual(saved.map(\.reasons), [[CopyReason(.input, ["notes.md"])]])
        let kept = try #require(saved.first?.folder?.plainPath)
        try expectEqual(String(contentsOfFile: kept + "/notes.md", encoding: .utf8), "mine")
        try expectEqual(FileManager.default.contentsOfDirectory(atPath: kept), ["notes.md"])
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
        let path = try await f.store.copies.roundFolder(pr).path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(
            atPath: path + "result-0f8a2c1e5b7d.json", withDestinationPath: outside + "/keep.txt")
        try FileManager.default.createSymbolicLink(
            atPath: path + "dir", withDestinationPath: outside)
        _ = try await f.store.copies.roundFolder(pr)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path).isEmpty)
        #expect(f.exists(outside + "/keep.txt"))
        await expectEqual(f.store.saved.list().map(\.reasons), [[CopyReason(.input, ["dir"])]])
        // A link at the place of the round folder.
        let plain = String(path.dropLast())
        try FileManager.default.removeItem(atPath: plain)
        try FileManager.default.createSymbolicLink(atPath: plain, withDestinationPath: outside)
        _ = try await f.store.copies.roundFolder(pr)
        #expect(f.isFolder(plain))
        expectEqual(f.mode(plain), 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: plain).isEmpty)
        #expect(f.exists(outside + "/keep.txt"))
        expectEqual(f.mode(outside), outsideMode)
        await expectEqual(f.store.saved.list().count, 2)
    }
}

extension WorkingCopiesTests.Places {
    // The rounds of one repository fetch at the same time, and most of them the same base branch.
    // So a fetch moves only the refs of its own PR, and never the clone's own copy of the branch,
    // which git lets one fetch at a time move.
    @Test func aFetchMovesOnlyTheRefsOfItsPR() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let first = try await f.source(name)
        try await f.store.clones.ensureClone(name)
        let next = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.setup(
            ["push", "-q", f.root + "/sources/" + name.key + ".git", "HEAD:refs/heads/main"],
            in: f.root + "/work/" + name.key)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let fetched = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        expectEqual(fetched.base, next)
        let kept = await f.store.git.run(
            .revParse("refs/remotes/origin/main^{commit}"), in: .clone(name))
        expectEqual(CommitID(kept.stdout.trimmed()), first)
    }

    // A worktree of the PR that is in its place stays for the next round: the same folder moves
    // to the new head, a file that the last round added goes, and its .git file is written again.
    @Test func placeWorktreeKeepsTheFolderAndMovesItToTheNewHead() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let first = try await f.source(name, files: ["a.txt": "one\n"])
        let second = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let fetched = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        expectEqual(fetched.head, second)
        // With no worktree, the place makes it.
        let made = try await f.store.copies.placeWorktree(pr, head: first)
        #expect(made == .made(f.layout.worktree(name, number: 7)) && !made.isKept)
        let path = made.url.path(percentEncoded: false)
        let gitFile = try String(contentsOfFile: path + ".git", encoding: .utf8)
        let inode = f.inode(path)
        try "new\n".write(toFile: path + "new.txt", atomically: false, encoding: .utf8)
        await f.store.copies.markTurn(pr, listed: ["new.txt"])
        try "gitdir: /tmp/elsewhere\n".write(
            toFile: path + ".git", atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let kept = try await f.store.copies.placeWorktree(pr, head: second)
        #expect(kept == .kept(made.url) && kept.isKept && kept.url == made.url)
        expectEqual(f.inode(path), inode)
        await expectEqual(f.gitOutput(["rev-parse", "HEAD"], in: path), second.hex)
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "two\n")
        #expect(!f.exists(path + "new.txt"))
        try expectEqual(String(contentsOfFile: path + ".git", encoding: .utf8), gitFile)
        expectEqual(f.mode(path), 0o700)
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
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let fetched = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        #expect(fetched.head.hex == head && fetched.base.hex == base)
        expectEqual(Set(fetched.mergeBases.map(\.hex)), [left, right])
        expectEqual(fetched.mergeBase, fetched.mergeBases.first)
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
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        _ = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        let worktree = try await f.store.copies.placeWorktree(pr, head: first).url
        let path = worktree.path(percentEncoded: false)
        let lock = GitPlace.adminFolder(pr, f.layout) + "/index.lock"
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        try await expectEqual(f.store.copies.placeWorktree(pr, head: first), .made(worktree))
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "one\n")
        #expect(!f.exists(lock))
        expectEqual(f.log.values.filter { $0 == .worktreeMadeAgain(pr) }.count, 1)
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        try await expectEqual(f.store.copies.placeWorktree(pr, head: second), .made(worktree))
        await expectEqual(f.gitOutput(["rev-parse", "HEAD"], in: path), second.hex)
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "two\n")
        expectEqual(f.log.values.filter { $0 == .worktreeMadeAgain(pr) }.count, 2)
    }

    // A round that stops while its copy is checked or moved leaves the copy where it is, with the
    // file in it that git ignores.
    @Test(arguments: ["checkout", "status"])
    func aStopDuringThePlaceKeepsTheCopy(_ command: String) async throws {
        let runner = StepRunner()
        let f = try RepoFixture(runner: runner)
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let first = try await f.source(name, files: ["a.txt": "one\n", ".gitignore": ".env\n"])
        let second = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        _ = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        let made = try await f.store.copies.placeWorktree(pr, head: first)
        let path = made.url.path(percentEncoded: false)
        try "mine\n".write(toFile: path + ".env", atomically: false, encoding: .utf8)
        let inode = f.inode(path)
        runner.onCommand { arguments, ended in
            guard !ended, arguments.contains(command) else { return }
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let round = Task { try await f.store.copies.placeWorktree(pr, head: second) }
        await #expect(throws: RepoError.self) { try await round.value }
        runner.onCommand { _, _ in }
        await f.store.saved.idle()
        #expect(f.inode(path) == inode && f.exists(path + ".env"))
        #expect(await f.store.saved.list().isEmpty)
        #expect(try await f.store.copies.placeWorktree(pr, head: second).isKept)
    }

    // A discard that git can't do (a lock file in the admin folder) takes nothing, and the files
    // still count as the person's. With the lock gone it takes the changed and the new file, and
    // the ignored one stays.
    @Test func aFailedDiscardTakesNothing() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n", ".gitignore": "*.log\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        try "changed\n".write(toFile: path + "a.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "new.txt", atomically: false, encoding: .utf8)
        try "log\n".write(toFile: path + "d.log", atomically: false, encoding: .utf8)
        let lock = GitPlace.adminFolder(pr, f.layout) + "/index.lock"
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        await expectEqual(f.store.copies.discardAll(pr, to: head), false)
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "changed\n")
        #expect(f.exists(path + "new.txt") && f.exists(path + "d.log"))
        await expectEqual(f.store.copies.unknownChanges(pr), ["a.txt", "new.txt"])
        try FileManager.default.removeItem(atPath: lock)
        #expect(await f.store.copies.discardAll(pr, to: head))
        #expect(!f.exists(path + "new.txt") && f.exists(path + "d.log"))
        try expectEqual(String(contentsOfFile: path + "a.txt", encoding: .utf8), "one\n")
    }

    // A worktree whose admin folder is damaged is never deleted: it moves to the saved copies with
    // its files, and the worktree is made again at the head.
    @Test func aFolderThatIsNotTheClonesMovesAsideWithItsFiles() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.copies.prepareWorktree(pr, head: head)
        let path = worktree.path(percentEncoded: false)
        try "work\n".write(toFile: path + "mine.txt", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: GitPlace.adminFolder(pr, f.layout) + "/gitdir")
        #expect(!f.git.belongsToClone(pr))
        try await expectEqual(f.store.copies.placeWorktree(pr, head: head), .made(worktree))
        #expect(!f.exists(path + "mine.txt") && f.git.belongsToClone(pr))
        let kept = try #require(await f.store.saved.list().first?.folder?.plainPath)
        try expectEqual(String(contentsOfFile: kept + "/mine.txt", encoding: .utf8), "work\n")
    }
}

extension WorkingCopiesTests.Checks {
    // The commit of a PR that reached the clone only through refs/bifrost/pr/<number> (a pull
    // head, no branch) is on GitHub. A commit of the copy is not, also after a reset left it
    // behind.
    @Test func theCopyHoldsACommitThatGitHubLacksOnlyWithALocalCommit() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.clones.ensureClone(name)
        let head = try await f.pullHead(name, number: 7, files: ["a.txt": "two\n"])
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        // The fetch of the PR gives refs/bifrost/pr/7, and no remote branch holds the head.
        let fetched = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        expectEqual(fetched.head, head)
        let path = try await f.store.copies.prepareWorktree(pr, head: head)
            .path(percentEncoded: false)
        #expect(await f.store.saved.reasons(pr).isEmpty)
        try "local\n".write(toFile: path + "b.txt", atomically: false, encoding: .utf8)
        try await f.setup(["add", "-A"], in: path)
        try await f.setup(["commit", "-q", "-m", "local"], in: path)
        await expectEqual(f.store.saved.reasons(pr).map(\.kind), [.commits])
        try await f.setup(["reset", "-q", "--hard", head.hex], in: path)
        await expectEqual(f.store.saved.reasons(pr).map(\.kind), [.earlierCommits])
    }

    // A worktree that is not the clone's is made again at the head: one whose admin folder names
    // another folder, and a link at the place of the worktree, also when the link names the
    // worktree of the clone. The link goes, not the folder that it names.
    @Test func placeWorktreeMakesTheWorktreeAgainWhenItIsNotTheClones() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name, files: ["a.txt": "one\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let worktree = try await f.store.copies.prepareWorktree(pr, head: head)
        let path = worktree.path(percentEncoded: false)
        try "new\n".write(toFile: path + "new.txt", atomically: false, encoding: .utf8)
        try "\(f.root)/elsewhere/.git\n".write(
            toFile: GitPlace.adminFolder(pr, f.layout) + "/gitdir", atomically: false,
            encoding: .utf8)
        try await expectEqual(f.store.copies.placeWorktree(pr, head: head), .made(worktree))
        #expect(!f.exists(path + "new.txt"))
        await expectEqual(f.gitOutput(["rev-parse", "HEAD"], in: path), head.hex)
        #expect(f.git.belongsToClone(pr))
        // The worktree moves out, and a link at its place names it. git still finds the
        // worktree through the link, but placeWorktree does not keep a link.
        let plain = String(path.dropLast())
        let outside = f.root + "/outside"
        try FileManager.default.moveItem(atPath: plain, toPath: outside)
        try FileManager.default.createSymbolicLink(atPath: plain, withDestinationPath: outside)
        #expect(f.git.belongsToClone(pr))
        try await expectEqual(f.store.copies.placeWorktree(pr, head: head), .made(worktree))
        #expect(f.isFolder(plain))
        #expect(f.exists(outside + "/a.txt"))
        await expectEqual(f.gitOutput(["rev-parse", "HEAD"], in: path), head.hex)
    }
}

extension WorkingCopies {
    // Discard every change that's in the copy now, as a question that named them all would.
    func discardAll(_ pr: PRKey, to head: CommitID) async -> Bool {
        await discard(pr, stamps(pr) ?? [:], to: head)
    }
}

extension WorkingCopiesTests.Checks {
    // git can't say what a copy has, or where it is. So the copy isn't at the new commit, and a
    // commit in it hasn't gone back to changes.
    @Test func aCopyThatGitCannotReadIsNotMoved() async throws {
        let runner = StepRunner()
        let f = try RepoFixture(runner: runner)
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name)
        let next = try await f.pullHead(name, number: 7, files: ["b.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        #expect(await f.store.copies.uncommit(pr, to: head))
        _ = try await f.store.git.fetchPR(pr, base: try #require(BranchName("main")))
        _ = try await f.store.copies.prepareWorktree(pr, head: head)
        let index = GitPlace.adminFolder(pr, f.layout) + "/index"
        let bytes = try Data(contentsOf: URL(filePath: index))
        try Data("no index".utf8).write(to: URL(filePath: index))
        #expect(await !f.store.copies.discardAll(pr, to: next))
        await expectEqual(
            f.gitOutput(["rev-parse", "HEAD"], in: GitPlace.worktree(pr, f.layout)), head.hex)
        try bytes.write(to: URL(filePath: index))
        let record = GitPlace.adminFolder(pr, f.layout) + "/HEAD"
        try "no commit\n".write(toFile: record, atomically: false, encoding: .utf8)
        #expect(await !f.store.copies.uncommit(pr, to: head))
    }

    // After a restart there's no record of the turn. A fix that's taken back still leaves the copy,
    // file by file, and an edit that somebody made since stays.
    @Test func aFixIsTakenBackWithNoRecordOfItsTurn() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(
            name, files: ["a.txt": "one\n", "b.txt": "two\n", "c.txt": "three\n"])
        try await f.store.clones.ensureClone(name)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let path = try await f.store.copies.prepareWorktree(pr, head: head).plainPath
        try "fixed\n".write(toFile: path + "/a.txt", atomically: false, encoding: .utf8)
        try "fixed\n".write(toFile: path + "/b.txt", atomically: false, encoding: .utf8)
        try "new\n".write(toFile: path + "/new.txt", atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "/c.txt")
        try await f.setup(["add", "-A"], in: path)
        try await f.setup(["commit", "-q", "-m", "fix"], in: path)
        let fix = try #require(CommitID(await f.gitOutput(["rev-parse", "HEAD"], in: path)))
        try "mine\n".write(toFile: path + "/b.txt", atomically: false, encoding: .utf8)
        await f.restart().copies.takeBack(
            pr, fix, paths: ["a.txt", "b.txt", "c.txt", "new.txt"], to: head)
        await expectEqual(f.gitOutput(["status", "--short"], in: path), "M b.txt")
        try expectEqual(String(contentsOfFile: path + "/b.txt", encoding: .utf8), "mine\n")
    }
}
