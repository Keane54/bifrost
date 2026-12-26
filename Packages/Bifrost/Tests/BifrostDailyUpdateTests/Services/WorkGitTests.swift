import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The commits of a picked repository, read with the real git from throwaway repositories
// (docs/behaviour/daily-update.md, "Repositories").
@Suite("the user's commits", .testTimeLimit, .tags(.realProcess))
struct WorkGitTests {
    // A folder inside a repository gives the repository, and one in none gives nothing.
    @Test func theRootOfAFolder() async throws {
        try await withRepo { repo in
            let inside = repo.path + "/docs/notes"
            try FileManager.default.createDirectory(
                atPath: inside, withIntermediateDirectories: true)
            func git(_ skip: [String]) -> WorkGit {
                WorkGit(
                    path: testGit, environment: ThrowawayRepo.environment,
                    skipRoots: SkipRoots(skip), runner: ProcessRunner())
            }
            await expectEqual(git([]).root(of: inside), repo.path)
            #expect(await git([]).root(of: repo.home.path) == nil)
            #expect(await git([repo.path]).root(of: inside) == nil)
        }
    }

    // Work in a linked worktree used to be invisible: the board and the merged PRs don't have it.
    @Test func aCommitInALinkedWorktreeIsFound() async throws {
        try await withRepo { repo in
            let first = try repo.commit("Start", at: day(3, 9))
            try repo.remote("main", at: first)
            let tree = repo.path + "-tree"
            try repo.git("worktree", "add", "-q", "-b", "shop-7-basket", tree)
            let commit = try repo.commit("Hold the basket", at: day(1, 15), in: tree)
            let work = try await repo.read(since: day(1, 9))
            expectEqual(work.commits.map(\.hash), [commit])
            expectEqual(work.commits.first?.branch, "shop-7-basket")
            // It was never pushed, and that's certain.
            expectEqual(work.commits.first?.pushed, .no)
            expectEqual(work.commits.first?.isOnRemoteDefault, false)
        }
    }

    // Agents often work on no branch at all.
    @Test func aWorktreeOnNoBranchCounts() async throws {
        try await withRepo { repo in
            try repo.commit("Start", at: day(3, 9))
            let tree = repo.path + "-tree"
            try repo.git("worktree", "add", "-q", "--detach", tree)
            try repo.commit("Try it", at: day(1, 15), in: tree)
            let work = try await repo.read(since: day(1, 9))
            expectEqual(work.commits.map(\.subject), ["Try it"])
            #expect(work.commits.first?.branch == nil)
        }
    }

    // A rebase gives old commits a new date, so they come back in the log, with the same patch.
    @Test func aRebaseKeepsThePatchAndAnAmendDoesNot() async throws {
        try await withRepo { repo in
            try repo.commit("Start", at: day(5, 9))
            try repo.git("checkout", "-q", "-b", "basket")
            try repo.commit("Hold the basket", file: "b.txt", at: day(4, 9))
            let before = try await repo.read(since: day(5, 0)).commits
            let patch = try #require(before.first { $0.branch == "basket" }?.patch)
            try repo.git("checkout", "-q", "main")
            try repo.commit("Other work", file: "c.txt", at: day(2, 9), email: "her@example.com")
            try repo.git("checkout", "-q", "basket")
            try repo.git("rebase", "-q", "main", at: day(0, 8))
            let rebased = try await repo.read(since: day(1, 9)).commits
            expectEqual(rebased.map(\.patch), [patch])
            try Data("more\n".utf8).write(to: URL(filePath: repo.path).appending(path: "b.txt"))
            try repo.git("commit", "-q", "-a", "--amend", "--no-edit", at: day(0, 8, 30))
            let amended = try await repo.read(since: day(1, 9)).commits
            #expect(amended.count == 1 && amended.first?.patch != patch)
        }
    }

    @Test func onlyTheUsersCommitsCountAndABotIsNoColleague() async throws {
        try await withRepo { repo in
            try repo.commit("Mine", at: day(1, 10))
            try repo.commit("Hers", at: day(1, 11), email: "her@example.com")
            try repo.commit("From my other address", at: day(1, 12), email: "me@home.example")
            try repo.commit(
                "Together\n\nCo-authored-by: Her <her@example.com>", at: day(1, 13))
            try repo.commit(
                "With an assistant\n\nCo-authored-by: An assistant <noreply@example.com>",
                at: day(1, 14))
            try repo.commit(
                "Hers with me\n\nCo-authored-by: Me <ME@example.com>", at: day(1, 15),
                email: "her@example.com")
            let work = try await repo.read(since: day(1, 9), emails: ["me@home.example"])
            let shared = Dictionary(
                uniqueKeysWithValues: work.commits.map { ($0.subject, $0.isShared) })
            expectEqual(
                shared,
                [
                    "Mine": false, "From my other address": false, "Together": true,
                    "With an assistant": false, "Hers with me": true,
                ])
        }
    }

    // With one branch on top of another, each keeps its own commits.
    @Test func aBranchOnTopOfAnotherKeepsItsOwnCommits() async throws {
        try await withRepo { repo in
            try repo.commit("Start", at: day(5, 9))
            try repo.git("checkout", "-q", "-b", "one")
            let one = try repo.commit("One", at: day(1, 10))
            try repo.remote("one", at: one)
            try repo.git("checkout", "-q", "-b", "two")
            try repo.commit("Two", at: day(1, 11))
            let commits = try await repo.read(since: day(1, 9)).commits
            let branches = Dictionary(
                uniqueKeysWithValues: commits.map { ($0.subject, $0.branch) })
            expectEqual(branches, ["One": "one", "Two": "two"])
            expectEqual(commits.first { $0.subject == "One" }?.pushed, .yes)
            expectEqual(commits.first { $0.subject == "Two" }?.pushed, .no)
        }
    }

    // After a merge on GitHub the remote branch is gone, and nobody here can tell what happened.
    @Test func aBranchWhoseRemoteIsGoneIsNotKnown() async throws {
        try await withRepo { repo in
            try repo.commit("Start", at: day(5, 9))
            try repo.git("remote", "add", "origin", "https://github.com/example/shop.git")
            try repo.git("checkout", "-q", "-b", "basket")
            try repo.commit("Hold the basket", at: day(1, 10))
            try repo.git("config", "branch.basket.remote", "origin")
            try repo.git("config", "branch.basket.merge", "refs/heads/basket")
            let work = try await repo.read(since: day(1, 9))
            expectEqual(work.commits.first?.pushed, .unknown)
            expectEqual(work.gitHub, "example/shop")
        }
    }

    // A hook or a file monitor of the repository would run as the user, and a partial clone would
    // download what's missing.
    @Test func aCloneNeverDownloadsAndNothingOfItRuns() async throws {
        try await withRepo { repo in
            try repo.commit("Start", file: "b.txt", at: day(3, 9))
            try repo.commit("Hold the basket", file: "b.txt", at: day(1, 10))
            try repo.git("config", "uploadpack.allowFilter", "true")
            let clone = repo.path + "-clone"
            try repo.git(
                "clone", "-q", "--no-checkout", "--filter=blob:none", "file://" + repo.path, clone)
            try repo.git("config", "user.email", ThrowawayRepo.me, in: clone)
            let mark = repo.path + "-ran"
            let script = "\(clone)/monitor.sh"
            try Data("#!/bin/sh\ntouch '\(mark)'\n".utf8).write(to: URL(filePath: script))
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: script)
            try repo.git("config", "core.fsmonitor", script, in: clone)
            let list = ["rev-list", "--objects", "--all", "--missing=print"]
            let missing = try repo.git(list[0], list[1], list[2], list[3], in: clone)
            #expect(missing.contains("?"))
            let git = WorkGit(
                path: testGit, environment: ThrowawayRepo.environment, skipRoots: SkipRoots([]),
                runner: ProcessRunner())
            let work = try #require(
                await git.read(DailyRepo(path: clone), since: day(1, 9), emails: []))
            // The commit is there, by the time it was written, as its patch can't be read.
            expectEqual(work.commits.map(\.subject), ["Hold the basket"])
            expectEqual(work.commits.first?.patch.hasPrefix("t"), true)
            let after = try repo.git(list[0], list[1], list[2], list[3], in: clone)
            expectEqual(after, missing)
            #expect(!FileManager.default.fileExists(atPath: mark))
        }
    }

    // The clocks go back on 25 October. The period is a moment, so the hour that comes twice is
    // read once and nothing in it is lost.
    @Test func aClockChangeLosesNothing() async throws {
        let sent = moment(2026, 10, 24, 17, 0, in: calendar())
        // 01:30 for the second time that night.
        let night = moment(2026, 10, 25, 0, 30, in: calendar()).addingTimeInterval(2 * 3600)
        try await withRepo { repo in
            try repo.commit("Before the send", at: sent.addingTimeInterval(-60))
            try repo.commit("In the second hour", at: night)
            let work = try await repo.read(since: sent)
            expectEqual(work.commits.map(\.subject), ["In the second hour"])
        }
    }

    // Monday starts where Friday's draft stopped, so the weekend is in it.
    @Test func mondayHasTheWeekend() async throws {
        let friday = moment(2026, 11, 13, 9, 30, in: calendar())
        var state = DailyState(marks: .fresh("2026-11-13"))
        state.apply(
            run: [DailyAreaResult(id: "area-1", moved: true, items: [], draft: "Done.")],
            unplaced: [], at: friday, readTo: friday)
        state.markSent("area-1", at: friday.addingTimeInterval(1500))
        let monday = moment(2026, 11, 16, 9, 30, in: calendar())
        let start = RunInput.earliestSince(
            settings(), state: state, now: monday, calendar: calendar())
        expectEqual(start, friday)
        try await withRepo { repo in
            try repo.commit("In Friday's draft", at: friday.addingTimeInterval(-60))
            try repo.commit("After the draft", at: friday.addingTimeInterval(600))
            try repo.commit("On Saturday", at: moment(2026, 11, 14, 22, 0, in: calendar()))
            let work = try await repo.read(since: start)
            expectEqual(work.commits.map(\.subject), ["On Saturday", "After the draft"])
        }
    }

    @Test func aFolderThatIsNoRepositoryGivesNothing() async throws {
        let home = try TemporaryFolder()
        defer { home.remove() }
        let git = WorkGit(
            path: testGit, environment: ThrowawayRepo.environment, skipRoots: SkipRoots([]),
            runner: ProcessRunner())
        #expect(await git.read(DailyRepo(path: home.path), since: day(1, 9), emails: []) == nil)
        // Bifrost's own copies of other people's work aren't read either, and no git starts.
        let fake = FakeRunner(ExecResult(.exited(0)))
        let kept = WorkGit(
            path: "git", environment: [:], skipRoots: SkipRoots([home.path]), runner: fake)
        let inside = DailyRepo(path: home.path + "/pr-12")
        #expect(await kept.read(inside, since: day(1, 9), emails: []) == nil)
        #expect(fake.commands.isEmpty)
    }

    // Every git that starts is one of these, with nothing in it that could write or reach out.
    @Test func everyGitIsASafeOne() async throws {
        let fake = FakeRunner { command in
            command.arguments.contains("for-each-ref")
                ? ExecResult(.exited(0), stdout: "refs/heads/main\u{1f}abc\u{1f}\u{1f}\n")
                : ExecResult(.exited(0), stdout: "/tmp/shop/.git")
        }
        let base = ["GIT_DIR": "/elsewhere", "GIT_SSH_COMMAND": "evil", "PATH": "/usr/bin"]
        let git = WorkGit(environment: base, skipRoots: SkipRoots([]), runner: fake)
        _ = await git.read(DailyRepo(path: "/tmp/shop"), since: day(1, 9), emails: [])
        #expect(!fake.commands.isEmpty)
        let reads: Set = [
            "rev-parse", "config", "remote", "for-each-ref", "worktree", "log", "diff-tree",
            "patch-id", "status",
        ]
        for command in fake.commands {
            expectEqual(Array(command.arguments.prefix(WorkGit.config.count)), WorkGit.config)
            let rest = command.arguments.dropFirst(WorkGit.config.count)
            expectEqual(rest.first, "-C")
            #expect(reads.contains(rest.dropFirst(2).first ?? ""))
            #expect(command.environment?["GIT_DIR"] == nil)
            #expect(command.environment?["GIT_SSH_COMMAND"] == nil)
            expectEqual(command.environment?["GIT_NO_LAZY_FETCH"], "1")
        }
    }

    @Test func theGitHubNameComesFromTheRemote() {
        func name(_ lines: String...) -> String? {
            GitWork.gitHub(GitRemote.parse(lines.joined(separator: "\n")))
        }
        let fork = "fork\tgit@github.com:me/shop.git (fetch)"
        let push = "origin\tgit@github.com:me/pushed.git (push)"
        let origin = "origin\tssh://git@github.com/example/shop.git (fetch) [blob:none]"
        expectEqual(name(fork, push, origin), "example/shop")
        expectEqual(name(fork, origin, "upstream\thttps://github.com/up/shop (fetch)"), "up/shop")
        expectEqual(name(fork), "me/shop")
        for url in [
            "https://github.com/a/b.c", "https://me:word@github.com/a/b.c.git", "github.com:a/b.c",
            "http://www.github.com/a/b.c/", "ssh://git@ssh.github.com:443/a/b.c.git",
            "org-1234@github.com:a/b.c.git", "ssh://GitHub.com/a/b.c",
        ] {
            expectEqual(name("origin\t\(url) (fetch)"), "a/b.c", "\(url)")
        }
        for url in [
            "https://gitlab.com/a/b.git", "https://github.com.evil.example/a/b", "/github.com/a/b",
            "https://github.com/a", "git@-oProxyCommand=x:a/b", "file:///github.com/a/b",
        ] {
            #expect(name("origin\t\(url) (fetch)") == nil, "\(url)")
        }
    }

    // With two accounts, a remote often has a name that only the SSH config knows. git's own
    // insteadOf is already in what git remote says.
    @Test(arguments: ["gh-work", "github.com-work"])
    func anSSHNameIsLookedUp(_ host: String) async throws {
        let fake = FakeRunner { command in
            if command.executable == "/usr/bin/ssh" {
                return ExecResult(.exited(0), stdout: "user git\nhostname github.com\nport 22\n")
            }
            return command.arguments.contains("remote")
                ? ExecResult(.exited(0), stdout: "origin\tgit@\(host):example/shop.git (fetch)\n")
                : ExecResult(.exited(0), stdout: "/tmp/shop/.git")
        }
        let git = WorkGit(environment: [:], skipRoots: SkipRoots([]), runner: fake)
        let work = await git.read(DailyRepo(path: "/tmp/shop"), since: day(1, 9), emails: [])
        expectEqual(work?.gitHub, "example/shop")
        let asked = fake.commands.filter { $0.executable == "/usr/bin/ssh" }
        expectEqual(asked.map(\.arguments), [["-G", "--", host]])
        await expectEqual(git.isOnGitHub("/tmp/shop"), true)
    }

    // Settings says which repositories aren't on GitHub, and nothing about one that git can't read.
    @Test func aRepositoryCanBeSomewhereElse() async throws {
        try await withRepo { repo in
            await expectEqual(repo.workGit.isOnGitHub(repo.path), false)
            try repo.git("remote", "add", "origin", "https://gitlab.com/example/shop.git")
            await expectEqual(repo.workGit.isOnGitHub(repo.path), false)
            try repo.git("remote", "add", "mirror", "https://github.com/example/shop.git")
            await expectEqual(repo.workGit.isOnGitHub(repo.path), true)
            #expect(await repo.workGit.isOnGitHub(repo.path + "-gone") == nil)
        }
    }

    @Test func gitGivesTheAddressItUses() async throws {
        try await withRepo { repo in
            try repo.commit("Hold the basket", at: day(1, 10))
            try repo.git("remote", "add", "origin", "work:shop.git")
            try repo.git("config", "url.https://github.com/example/.insteadOf", "work:")
            try await expectEqual(repo.read(since: day(1, 9)).gitHub, "example/shop")
        }
    }
}
