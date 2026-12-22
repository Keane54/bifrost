import BifrostFoundation
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import BifrostReviews

// The move of a copy out of its place, with real git and a folder in place of the Trash.
@MainActor
@Suite("a copy that moves away", .testTimeLimit)
struct CopyMoveTests {
    // A copy of PR 7 at its head, with a file that git ignores.
    @MainActor private struct Copy {
        let f: RepoFixture
        let pr: PRKey
        let head: CommitID
        // The folder of the copies, and the copy in its place.
        let copies: String
        var path: String { copies + "/7" }
        var records: String { f.clone(pr.repo) + ".git/worktrees" }

        init(runner: any CommandRunner = ProcessRunner()) async throws {
            f = try RepoFixture(runner: runner)
            let name = try #require(RepoName("owner-a/repo-a"))
            head = try await f.source(name, files: ["a.txt": "one\n", ".gitignore": ".env\n"])
            try await f.store.ensureClone(name)
            pr = try #require(PRKey(repo: name, number: 7))
            // A copy counts as clean only when the ref of the PR is there.
            try await f.setup(["update-ref", "refs/bifrost/pr/7", head.hex], in: f.clone(name))
            let url = try await f.store.prepareWorktree(pr, head: head)
            copies = url.deletingLastPathComponent().path(percentEncoded: false).withoutSlash
            try write(path, ".env")
        }

        func write(_ folder: String, _ file: String) throws {
            try "\(file)\n".write(toFile: folder + "/" + file, atomically: false, encoding: .utf8)
        }

        // Commit a file of the user in the folder, and give the commit.
        func commit(_ folder: String, _ file: String) async throws -> String {
            try write(folder, file)
            try await f.setup(["add", file], in: folder)
            try await f.setup(["commit", "-q", "-m", file], in: folder)
            return await f.gitOutput(["rev-parse", "HEAD"], in: folder)
        }

        // True when the clone still has the commit after git cleaned up everything it can.
        func survives(_ commit: String) async throws -> Bool {
            try await f.setup(["gc", "-q", "--prune=now"], in: f.clone(pr.repo))
            return await f.gitOutput(["cat-file", "-t", commit], in: f.clone(pr.repo)) == "commit"
        }

        func trash() async throws -> (name: String, ignored: [String]) {
            let moved = await f.store.trashCopy(pr) { true }
            guard case .trashed(let name, let ignored) = moved else {
                throw FileError.other("The copy didn't go to the Trash: \(moved)")
            }
            return (name, ignored)
        }
    }

    // You committed in the copy and went back to the published commit, so the copy looks clean.
    // Its files go to the Trash with the name that the store gives, git still works in there and
    // lists the commit, no clean-up of git takes it, and the place is free for a new copy.
    @Test func aCleanCopyGoesToTheTrashWithEverythingInIt() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit(c.path, "mine.txt")
        try await c.f.setup(["checkout", "-q", "--detach", c.head.hex], in: c.path)
        #expect(await c.f.store.copyWork(c.pr) == nil)
        let (name, ignored) = try await c.trash()
        #expect(ignored == [".env"] && name.hasPrefix("owner-a-repo-a-7-"))
        let gone = c.f.trash + "/" + name
        #expect(!c.f.exists(c.path) && c.f.exists(gone + "/.env"))
        let log = await c.f.gitOutput(["reflog", "--format=%H"], in: gone)
        #expect(log.contains(mine))
        #expect(try await c.survives(mine))
        #expect(
            await c.f.gitOutput(
                ["config", "--get-regexp", "^gc.reflog"], in: c.f.clone(c.pr.repo))
                == "gc.reflogexpire never\ngc.reflogexpireunreachable never")
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        #expect(await c.f.store.hasWorktree(c.pr))
        #expect(try await c.survives(mine))
    }

    // The race that no check can close: a program has a file open and stands in the copy, and both
    // write after the last look. The file is in the Trash, and the commit is in the clone.
    @Test func workWrittenAfterTheLastLookIsStillThere() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let log = try #require(FileHandle(forWritingAtPath: c.path + "/.env"))
        let late = Late()
        let moved = await c.f.store.trashCopy(c.pr) {
            // The last look is over here, and the copy is at its new name.
            try? log.write(contentsOf: Data("late text\n".utf8))
            let names = try? FileManager.default.contentsOfDirectory(atPath: c.copies)
            if let name = names?.first(where: { $0 != "7" }) {
                late.commit = try? await c.commit(c.copies + "/" + name, "late.txt")
            }
            return true
        }
        guard case .trashed(let name, _) = moved else {
            Issue.record("The copy didn't go: \(moved)")
            return
        }
        let gone = c.f.trash + "/" + name
        #expect(try String(contentsOfFile: gone + "/.env", encoding: .utf8) == "late text\n")
        #expect(c.f.exists(gone + "/late.txt"))
        #expect(try await c.survives(try #require(late.commit)))
    }

    @MainActor private final class Late { var commit: String? }

    // Work that the last look finds puts the copy back, and so does a no of the caller. When
    // something took the place in the meantime, the copy stays under its new name.
    @Test(arguments: ["file", "no", "taken"])
    func theCopyGoesBack(_ kind: String) async throws {
        let runner = StepRunner()
        let c = try await Copy(runner: runner)
        defer { c.f.folder.remove() }
        let place = c.path
        runner.onCommand { arguments, ended in
            // The look at the copy under its new name.
            guard arguments.contains("status"), !ended, kind != "no",
                let tree = arguments.first(where: { $0.hasPrefix("--work-tree=") })?.dropFirst(12),
                !tree.hasSuffix("/7")
            else { return }
            try? "mine\n".write(toFile: tree + "/mine.txt", atomically: false, encoding: .utf8)
            if kind == "taken" {
                try? FileManager.default.createDirectory(
                    atPath: place + "/new", withIntermediateDirectories: true)
            }
        }
        let moved = await c.f.store.trashCopy(c.pr) { false }
        switch kind {
        case "file": #expect(moved == .kept(.files(["mine.txt"]), path: nil))
        case "no": #expect(moved == .inUse)
        default:
            guard case .kept(.files(["mine.txt"]), let path?) = moved else {
                Issue.record("The copy isn't beside its place: \(moved)")
                return
            }
            #expect(c.f.exists(path + "/.env") && c.f.exists(c.path + "/new"))
            #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: path) == c.head.hex)
            return
        }
        #expect(await c.f.store.hasWorktree(c.pr) && c.f.exists(c.path + "/.env"))
        #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: c.path) == c.head.hex)
        #expect(!c.f.exists(c.records + "/7/locked"))
    }

    // Bifrost stops after each step of the move out (1 to 5) or of the way back (6 to 10). The
    // next look puts the copy back. When a program made a new folder in the place by then, that
    // folder stays as it is, and so does the copy, under its new name.
    @Test(arguments: 1...10, [false, true])
    func aStopAfterEachStepIsFinishedOrPutBack(_ step: Int, _ late: Bool) async throws {
        // The folder is still in its place after step 1, and back in it after step 7.
        if late, step == 1 || step >= 7 { return }
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit(c.path, "mine.txt")
        try await c.f.setup(["checkout", "-q", "--detach", c.head.hex], in: c.path)
        let (name, fm) = ("owner-a-repo-a-7-x", FileManager.default)
        let (record, away) = (c.records + "/7", c.records + "/" + name)
        func text(_ text: String, _ path: String) throws {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let steps: [() throws -> Void] = [
            { try text("bifrost moving 7 \(name)\n", record + "/locked") },
            { try fm.moveItem(atPath: c.path, toPath: c.copies + "/" + name) },
            { try text(c.copies + "/\(name)/.git\n", record + "/gitdir") },
            { try fm.moveItem(atPath: record, toPath: away) },
            { try text("gitdir: \(away)\n", c.copies + "/\(name)/.git") },
            { try text("bifrost returning 7 \(name)\n", away + "/locked") },
            { try fm.moveItem(atPath: c.copies + "/" + name, toPath: c.path) },
            { try text(c.path + "/.git\n", away + "/gitdir") },
            { try fm.moveItem(atPath: away, toPath: record) },
            { try text("gitdir: \(record)\n", c.path + "/.git") },
        ]
        for run in steps.prefix(step) { try run() }
        if late {
            try fm.createDirectory(atPath: c.path, withIntermediateDirectories: true)
            try c.write(c.path, "late.txt")
        }
        await c.f.store.finishMove(c.pr)
        let at = late ? c.copies + "/" + name : c.path
        #expect(c.f.exists(at + "/.env"))
        #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: at) == c.head.hex)
        #expect(try await c.survives(mine))
        #expect(c.f.events.values.count == (late ? 1 : 0))
        guard late else {
            #expect(await c.f.store.hasWorktree(c.pr) && !c.f.exists(record + "/locked"))
            #expect(await c.f.store.copyWork(c.pr) == nil)
            return
        }
        // A new round sets the late folder aside, and doesn't touch the copy.
        #expect(try fm.contentsOfDirectory(atPath: c.path) == ["late.txt"])
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        #expect(await c.f.store.hasWorktree(c.pr) && c.f.exists(at + "/.env"))
        let kept = try fm.contentsOfDirectory(atPath: c.copies).filter { $0.contains("~kept-") }
        #expect(c.f.exists(c.copies + "/" + (try #require(kept.first)) + "/late.txt"))
    }

    // Bifrost stops right after the Trash took the copy: the next look says where it is, once, and
    // a new round gets its copy. Put Back then brings the folder back under its old name, and
    // Bifrost leaves it alone.
    @Test func aStopAfterTheTrashIsSaidOnceAndPutBackIsLeftAlone() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let (name, _) = try await c.trash()
        try "bifrost moving 7 \(name)\n".write(
            toFile: c.records + "/\(name)/locked", atomically: true, encoding: .utf8)
        await c.f.store.finishMove(c.pr)
        #expect(c.f.events.values.count == 1)
        #expect(c.f.events.values.first?.contains(name) == true)
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        try FileManager.default.moveItem(
            atPath: c.f.trash + "/" + name, toPath: c.copies + "/" + name)
        await c.f.store.finishMove(c.pr)
        #expect(c.f.exists(c.copies + "/\(name)/.env") && c.f.events.values.count == 1)
        #expect(await c.f.gitOutput(["status", "--porcelain"], in: c.copies + "/" + name) == "")
    }

    // The Trash refuses the copy: it's back in its place, whole.
    @Test func aTrashThatRefusesLeavesTheCopyInItsPlace() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        // A file at the place of the Trash folder makes each move into it fail.
        try "".write(toFile: c.f.trash, atomically: false, encoding: .utf8)
        guard case .refused = await c.f.store.trashCopy(c.pr, confirm: { true }) else {
            Issue.record("The copy left its place.")
            return
        }
        #expect(await c.f.store.hasWorktree(c.pr) && c.f.exists(c.path + "/.env"))
    }

    // A terminal is open in a folder of the copy, so the copy stays where it is.
    @Test func aProgramThatStandsInTheCopyKeepsIt() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let inside = c.path + "/node_modules"
        try FileManager.default.createDirectory(
            atPath: inside, withIntermediateDirectories: true)
        let program = Process()
        program.executableURL = URL(filePath: "/bin/cat")
        program.currentDirectoryURL = URL(filePath: inside)
        let input = Pipe()
        program.standardInput = input
        try program.run()
        #expect(await c.f.store.trashCopy(c.pr) { true } == .inUse)
        try input.fileHandleForWriting.close()
        program.waitUntilExit()
        #expect(await c.f.store.hasWorktree(c.pr))
        _ = try await c.trash()
    }

    // A round needs a new copy while the old one has work: the old one stays beside its place, and
    // the Event log says where. A clean one goes to the Trash.
    @Test func aNewCopyNeverDeletesTheOldOne() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        try c.write(c.path, "mine.txt")
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        let kept = try #require(
            try FileManager.default.contentsOfDirectory(atPath: c.copies)
                .first { $0.hasPrefix("7~kept-") })
        #expect(c.f.exists(c.copies + "/\(kept)/mine.txt") && !c.f.exists(c.path + "/mine.txt"))
        #expect(await c.f.gitOutput(["rev-parse", "HEAD"], in: c.copies + "/" + kept) == c.head.hex)
        let line = try #require(c.f.events.values.first)
        #expect(line.contains(kept) && line.contains("1 change that isn't on GitHub: mine.txt"))
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        let trashed = try FileManager.default.contentsOfDirectory(atPath: c.f.trash)
        #expect(trashed.count == 1 && c.f.events.values.count == 2)
        #expect(c.f.events.values.last?.contains(try #require(trashed.first)) == true)
    }

    // The folder of a copy was deleted by hand. git's record of it moves away, so its commit
    // stays and a new copy can be made.
    @Test func theRecordOfADeletedFolderKeepsItsCommits() async throws {
        let c = try await Copy()
        defer { c.f.folder.remove() }
        let mine = try await c.commit(c.path, "mine.txt")
        try FileManager.default.removeItem(atPath: c.path)
        _ = try await c.f.store.prepareWorktree(c.pr, head: c.head)
        #expect(await c.f.store.hasWorktree(c.pr))
        #expect(try await c.survives(mine))
    }
}

extension String {
    fileprivate var withoutSlash: String { hasSuffix("/") ? String(dropLast()) : self }
}
