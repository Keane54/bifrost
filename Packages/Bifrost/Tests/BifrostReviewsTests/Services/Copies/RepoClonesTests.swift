// Bifrost's own clone of each repository (docs/behaviour/reviews.md, "Clones and trust") with the
// real git.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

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

// The tests run real git, a second or two of process starts each, so they run one at a time. Each
// makes its own fixture in its own folder.
@MainActor
@Suite("the clones of Reviews", .serialized, .testTimeLimit, .tags(.realProcess))
struct RepoClonesTests {
    // The clone is in lower case below the repos folder, with no checkout (no file of the
    // repository in the folder) and no blobs (a partial clone with the blob filter).
    @Test func aCloneHasNoCheckoutAndNoBlobs() async throws {
        let counter = RunCounter()
        let f = try RepoFixture(runner: counter)
        defer { f.folder.remove() }
        let name = try repo("Owner-A/Repo-A")
        try await f.source(name, files: ["a.txt": "one\n", "dir/b.txt": "two\n"])
        try await f.store.clones.ensureClone(name)
        let clone = f.clone(name)
        #expect(clone.hasSuffix("/reviews/repos/owner-a/repo-a/"))
        #expect(f.exists(clone + ".git/HEAD"))
        let entries = try FileManager.default.contentsOfDirectory(atPath: clone)
        expectEqual(entries, [".git"])
        await expectEqual(
            f.gitOutput(["config", "--get", "remote.origin.partialclonefilter"], in: clone),
            "blob:none")
        // No blob is in the clone: each object is a commit or a tree.
        let kinds = await f.gitOutput(
            ["cat-file", "--batch-all-objects", "--batch-check=%(objecttype)"], in: clone)
        expectEqual(Set(kinds.split(separator: "\n")), ["commit", "tree"])
        expectEqual(f.mode(clone) & 0o077, 0)
        #expect(f.temporaryFolders(name).isEmpty)
        #expect(await f.store.clones.hasClone(name))
        // A second call finds the clone and runs no git.
        let runs = counter.runs
        try await f.store.clones.ensureClone(name)
        expectEqual(counter.runs, runs)
    }

    // A failed clone leaves no folder and logs one line. The repository counts as failed for 1
    // hour on the clock, and a second failure in a row logs nothing more. A clone that works
    // clears the failure.
    @Test func aFailedCloneWaitsOneHour() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/missing")
        #expect(!f.store.clones.failedRecently(name))
        await #expect(throws: RepoError.self) { try await f.store.clones.ensureClone(name) }
        #expect(f.store.clones.failedRecently(name))
        #expect(!f.exists(f.clone(name)))
        #expect(f.temporaryFolders(name).isEmpty)
        f.clock.advance(by: .seconds(3599))
        #expect(f.store.clones.failedRecently(name))
        f.clock.advance(by: .seconds(1))
        #expect(!f.store.clones.failedRecently(name))
        // A click tries at once, and a failure in a row logs no second line.
        await #expect(throws: RepoError.self) { try await f.store.clones.ensureClone(name) }
        #expect(f.store.clones.failedRecently(name))
        expectEqual(f.log.values.count, 1)
        guard case .cloneFailed(name, let error)? = f.log.values.first else {
            Issue.record("No line of the failed clone: \(f.log.values)")
            return
        }
        #expect(!error.message.isEmpty)
        try await f.source(name)
        #expect(await waitUntil { f.records.problems.count == 1 })
        try await f.store.clones.ensureClone(name)
        #expect(!f.store.clones.failedRecently(name))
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
                try await f.store.clones.ensureClone(name)
                return nil
            } catch {
                return error
            }
        }
        try #require(await waitUntil { holding.clones.count == 1 })
        let clone = try #require(holding.clones.first)
        #expect(clone.folder.hasPrefix(String(f.clone(name).dropLast()) + "~cloning-"))
        expectEqual(kill(clone.pid, 0), 0)
        let gitClock = try #require(f.gitClock)
        let stopped = Done()
        let stopping = Task {
            await f.store.clones.cancelClones()
            stopped.value = true
        }
        // The SIGTERM went, and git ignores it: the stop waits for the end of the grace.
        try #require(await waitUntil { f.graceSleeps() })
        for _ in 0..<20 { await Task.yield() }
        #expect(!stopped.value)
        expectEqual(kill(clone.pid, 0), 0)
        gitClock.advance(by: RepoGit.stopGrace)
        await ended(stopping)
        #expect(kill(clone.pid, 0) != 0)
        #expect(!f.exists(clone.folder))
        #expect(f.temporaryFolders(name).isEmpty)
        await expectEqual(ended(cloning), .cancelled)
        #expect(!f.store.clones.failedRecently(name))
        #expect(f.log.values.isEmpty)
        #expect(!(await f.store.clones.hasClone(name)))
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
        expectEqual(f.store.clones.progress[a], .starting)
        let second = asking(f, b)
        // One that waits for its turn isn't the one that's cancelled.
        f.store.clones.cancelClone(b)
        f.store.clones.cancelClone(a)
        for task in first { await expectEqual(ended(task), .cancelled) }
        #expect(f.store.clones.failedRecently(a) && f.log.values.isEmpty)
        expectEqual(f.store.clones.progress, [b: .waiting])
        try #require(await waitUntil { f.graceSleeps() })
        try #require(f.gitClock).advance(by: RepoGit.stopGrace)
        try #require(await waitUntil { holding.clones.count == 2 })
        #expect(f.temporaryFolders(a).isEmpty && f.temporaryFolders(b).count == 1)
        #expect(f.store.clones.progress[a] == nil && f.store.clones.progress[b] == .starting)
        await f.stop(f.store)
        await expectEqual(ended(second), .cancelled)
        #expect(f.store.clones.progress.isEmpty)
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
        await expectEqual(ended(passed), .cancelled)
        await expectEqual(ended(shared[0]), .cancelled)
        #expect(holding.clones.allSatisfy { kill($0.pid, 0) == 0 })
        f.store.clones.cancelClone(names[0])
        await expectEqual(ended(running), .cancelled)
        try #require(await waitUntil { f.graceSleeps() })
        try #require(f.gitClock).advance(by: RepoGit.stopGrace)
        try #require(await waitUntil { holding.clones.count == 2 })
        #expect(f.temporaryFolders(names[1]).isEmpty && f.temporaryFolders(names[2]).count == 1)
        await f.stop(f.store)
        await expectEqual(ended(shared[1]), .cancelled)
        expectEqual(holding.clones.count, 2)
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
        expectEqual(runner.clones, 2)
        await expectEqual(f.store.clones.hasClone(name), (drops == 1))
        expectEqual(
            error?.message,
            (drops == 1
                ? nil : "Bifrost couldn't copy owner-a/repo-a: error: RPC failed; curl 56"))
        #expect(f.temporaryFolders(name).isEmpty)
    }

    @Test func aFailedCloneSaysWhatItMeans() throws {
        let name = try repo("owner-a/repo-a")
        func text(_ stderr: String) -> String {
            RepoClones.cloneFailure(name, ExecResult(.exited(128), stderr: stderr))
        }
        expectEqual(
            text("Cloning into '.'...\nerror: RPC failed; curl 28 Operation too slow."),
            "GitHub stopped answering while Bifrost copied owner-a/repo-a.")
        expectEqual(
            text("Cloning into '.'...\nfatal: repository 'https://github.com/o/r.git/' not found"),
            "Bifrost couldn't open owner-a/repo-a with your GitHub account.")
    }

    // One that's made ahead ends for one that somebody waits for, as if it had never started, and
    // it only starts when nobody waits for any.
    @Test func aCloneMadeAheadIsInNobodysWay() async throws {
        let f = try RepoFixture(holding: true)
        defer { f.folder.remove() }
        let holding = try #require(f.holding)
        let (a, b) = (try repo("owner-a/repo-a"), try repo("owner-b/repo-b"))
        #expect(f.store.clones.canCloneAhead(a))
        let ahead = asking(f, a, ahead: true)
        try #require(await waitUntil { holding.clones.count == 1 })
        #expect(!f.store.clones.canCloneAhead(b))
        let wanted = asking(f, b)
        await expectEqual(ended(ahead), .cancelled)
        #expect(!f.store.clones.failedRecently(a) && f.log.values.isEmpty)
        try #require(await waitUntil { f.graceSleeps() })
        try #require(f.gitClock).advance(by: RepoGit.stopGrace)
        try #require(await waitUntil { holding.clones.count == 2 })
        #expect(f.temporaryFolders(a).isEmpty && f.temporaryFolders(b).count == 1)
        #expect(!f.store.clones.canCloneAhead(a))
        await f.stop(f.store)
        await expectEqual(ended(wanted), .cancelled)
        #expect(f.store.clones.canCloneAhead(a))
    }

    // Once somebody asks for the one that's made ahead it's theirs, and it ends for nobody.
    @Test func aCloneMadeAheadCanBecomeOneThatsWanted() async throws {
        let f = try RepoFixture(holding: true)
        defer { f.folder.remove() }
        let holding = try #require(f.holding)
        let (a, b) = (try repo("owner-a/repo-a"), try repo("owner-b/repo-b"))
        let ahead = asking(f, a, ahead: true)
        try #require(await waitUntil { holding.clones.count == 1 })
        let wanted = asking(f, a)
        for _ in 0..<20 { await Task.yield() }
        let next = asking(f, b)
        #expect(await waitUntil { f.store.clones.progress[b] == .waiting })
        expectEqual(f.store.clones.progress[a], .starting)
        #expect(holding.clones.count == 1 && kill(holding.clones[0].pid, 0) == 0)
        await f.stop(f.store)
        for task in [ahead, wanted, next] { await expectEqual(ended(task), .cancelled) }
    }

    // One that has just failed waits its hour. After Remove all copies none comes back by itself,
    // as somebody who wants the room would have them all again.
    @Test func noneIsMadeAheadAfterAFailureOrARemoval() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let (missing, name) = (try repo("owner-a/missing"), try repo("owner-a/repo-a"))
        await #expect(throws: RepoError.self) { try await f.store.clones.cloneAhead(missing) }
        #expect(!f.store.clones.canCloneAhead(missing) && f.store.clones.canCloneAhead(name))
        f.clock.advance(by: RepoClones.retryAfter)
        #expect(f.store.clones.canCloneAhead(missing))
        try await f.source(name)
        try await f.store.clones.cloneAhead(name)
        #expect(await f.store.clones.hasClone(name))
        _ = try await f.store.clones.removeAll(busy: [])
        #expect(!f.store.clones.canCloneAhead(name))
        try await f.store.clones.ensureClone(name)
        #expect(await f.store.clones.hasClone(name))
    }

    private func asking(
        _ f: RepoFixture, _ name: RepoName, ahead: Bool = false
    ) -> Task<RepoError?, Never> {
        Task {
            do throws(RepoError) {
                if ahead {
                    try await f.store.clones.cloneAhead(name)
                } else {
                    try await f.store.clones.ensureClone(name)
                }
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
        let first = Task { try? await f.store.clones.ensureClone(name) }
        try #require(await waitUntil { holding.clones.count == 1 })
        let restarted = RepoStore(
            layout: f.layout, git: f.git, cloneAddress: f.address, clock: ManualClock(),
            log: Recorder<ReviewsLogEvent>())
        let second = Task { try? await restarted.clones.ensureClone(name) }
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
            try await f.store.clones.ensureClone(name)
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
        #expect(try await f.store.removeAllClones().repos.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: reposRoot).isEmpty)
        #expect(f.exists(reviews + "state.json"))
        #expect(f.exists(outside + "/keep.txt"))
        for name in names { #expect(!(await f.store.clones.hasClone(name))) }
        // With no repos folder, the removal does nothing.
        try FileManager.default.removeItem(atPath: reposRoot)
        #expect(try await f.store.removeAllClones().repos.isEmpty)
    }

    // A hook of the clone never runs: after the clone, a post-checkout hook in the .git/hooks
    // folder of the clone writes a marker file, and the checkout of the worktree runs no hook.
    @Test func noCommandRunsAHookOfTheRepo() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        let head = try await f.source(name)
        try await f.store.clones.ensureClone(name)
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
        _ = try await f.store.copies.prepareWorktree(pr, head: head)
        _ = await f.store.copies.discardAll(pr, to: head)
        _ = await f.store.saved.setAside(pr, withInput: true)
        await f.store.saved.idle()
        #expect(!f.exists(marker))
    }

    // git's own tidying runs once a day in each clone, one clone at a time, and never while
    // somebody waits for one.
    @Test func eachCloneIsTidiedOnceADay() async throws {
        let runner = StepRunner()
        let f = try RepoFixture(runner: runner)
        defer { f.folder.remove() }
        let tidied = Recorder<String>()
        runner.onCommand { arguments, ended in
            guard ended, arguments.contains("maintenance"),
                let place = arguments.first(where: { $0.hasPrefix("--git-dir=") })
            else { return }
            tidied.record(place.contains("repo-a") ? "a" : "b")
        }
        for name in [try repo("owner-a/repo-a"), try repo("owner-b/repo-b")] {
            try await f.source(name)
            try await f.store.clones.ensureClone(name)
        }
        func poll() async {
            f.store.clones.maintain()
            await f.store.clones.idle()
        }
        for _ in 0..<4 { await poll() }
        expectEqual(tidied.values, ["a", "b"])
        f.clock.advance(by: RepoClones.maintainAfter)
        await poll()
        expectEqual(tidied.values, ["a", "b", "a"])
        f.store.clones.maintain()
        await f.store.clones.cancelClones()
        expectEqual(tidied.values, ["a", "b", "a"])
    }

    // A clone from an older Bifrost that nobody has asked for since doesn't say yet that git keeps
    // its commits, so the tidying says so first.
    @Test func anOldCloneKeepsItsCommitsBeforeItsTidied() async throws {
        let f = try RepoFixture()
        defer { f.folder.remove() }
        let name = try repo("owner-a/repo-a")
        try await f.source(name)
        try await f.store.clones.ensureClone(name)
        let clone = f.clone(name)
        try await f.setup(["config", "--unset", "gc.reflogExpireUnreachable"], in: clone)
        let runner = StepRunner()
        let kept = Recorder<String>()
        runner.onCommand { arguments, ended in
            if ended, arguments.contains("gc.reflogExpireUnreachable") { kept.record("kept") }
            if !ended, arguments.contains("maintenance") { kept.record("tidied") }
        }
        let store = f.restart(runner: runner)
        store.clones.maintain()
        await store.clones.idle()
        expectEqual(kept.values, ["kept", "tidied"])
        await f.stop(store)
    }
}
