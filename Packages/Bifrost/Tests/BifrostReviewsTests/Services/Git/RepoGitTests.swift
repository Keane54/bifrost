// The git runner of Reviews (docs/behaviour/reviews.md, "Running git"). The first suite uses a
// recording runner to show the argv, the env, the folder and the limits of each run. The second
// suite runs the real git in GitTestRepo and shows that a session cannot change the repository of
// a command.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let head = "f7698d38614ba22b41f996fab73124361d2fe389"

private func commit() throws -> CommitID { try #require(CommitID(head)) }
private func pr() throws -> PRKey { try #require(PRKey(text: "Owner-A/Repo-A#7")) }

// A layout in a temporary folder with the worktree of PR 7 and the admin folder that names it,
// with no real git. gitdir: the text of the gitdir file of the admin folder, or nil for none.
private struct FakeLayout {
    let folder: TemporaryFolder
    let layout: ReviewsLayout

    init(gitdir: (String) -> String? = { "\($0)/.git" }) throws {
        folder = try TemporaryFolder()
        layout = ReviewsLayout(
            folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory))
        let pr = try #require(PRKey(text: "Owner-A/Repo-A#7"))
        let fm = FileManager.default
        let worktree = GitPlace.worktree(pr, layout)
        let admin = GitPlace.adminFolder(pr, layout)
        try fm.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: admin, withIntermediateDirectories: true)
        if let text = gitdir(worktree) {
            try "\(text)\n".write(toFile: admin + "/gitdir", atomically: false, encoding: .utf8)
        }
    }
}

private func git(_ runner: FakeRunner, layout: ReviewsLayout, environment: [String: String] = [:])
    -> RepoGit
{
    RepoGit(
        path: "/usr/bin/git", environment: environment, layout: layout,
        identity: CommitIdentity(name: "Test", email: "test@example.invalid"), runner: runner)
}

@Suite("the git runner of Reviews", .testTimeLimit)
struct RepoGitTests {
    // What's read ahead of you gives way to everything else on this Mac.
    @Test func aTaskOfLowPriorityRunsItsGitTheSameWay() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let runner = FakeRunner(ExecResult(.exited(0)))
        let (git, place) = (git(runner, layout: fake.layout), GitPlace.clone(try pr().repo))
        for priority in [TaskPriority.userInitiated, .utility] {
            let ended = TestSignal()
            Task.detached(priority: priority) {
                _ = await git.run(.version, in: place)
                ended.send()
            }
            #expect(await ended.value(within: testWaitLimit))
        }
        expectEqual(runner.commands.map(\.priority), [nil, .utility])
    }

    @Test func eachCommandGetsTheSafeConfig() async throws {
        expectEqual(
            RepoGit.config,
            [
                "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c",
                "core.quotePath=false", "-c", "credential.helper=", "-c",
                "credential.helper=!gh auth git-credential", "-c", "advice.detachedHead=false",
                "-c", "core.symlinks=false", "-c", "submodule.recurse=false",
                "-c", "maintenance.auto=false",
            ])
        expectEqual(
            RepoGit.networkConfig,
            [
                "-c", "core.askPass=", "-c", "protocol.ssh.allow=never", "-c",
                "protocol.allow=never", "-c", "protocol.https.allow=always",
            ])
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let layout = fake.layout
        let repo = try pr().repo
        let clone = layout.clone(repo).path(percentEncoded: false).dropLast()
        let worktree = GitPlace.worktree(try pr(), layout)
        let newClone = layout.reposRoot.appending(path: "new")
        let branch = try #require(BranchName("fix"))
        let pinned = ["--git-dir=\(clone)/.git/worktrees/7", "--work-tree=\(worktree)"]
        let runs: [(GitCommand, GitPlace, [String], String)] = [
            (.status, .worktree(try pr()), pinned, worktree),
            (.checkout(try commit()), .worktree(try pr()), pinned, worktree),
            (.commit(message: "Fix"), .worktree(try pr()), pinned, worktree),
            (.push(GitPush(commit: try commit(), branch: branch)), .clone(repo),
             ["--git-dir=\(clone)/.git"], String(clone)),
            (.clone(try #require(URL(string: "https://github.com/o/r.git"))), .newClone(newClone),
             [], newClone.path(percentEncoded: false)),
            (.worktreeAdd(layout.worktree(repo, number: 8), try commit()), .clone(repo),
             ["--git-dir=\(clone)/.git"], String(clone)),
        ]
        let runner = FakeRunner(ExecResult(.exited(0)))
        for (command, place, _, _) in runs {
            _ = await git(runner, layout: layout).run(command, in: place)
        }
        // The commit first lists the index and the head of the worktree for a submodule
        // (RepoGit.holdsSubmodule), with the same items and pin.
        let listings = runner.commands.filter {
            $0.arguments.contains("ls-files") || $0.arguments.contains("ls-tree")
        }
        expectEqual(
            listings.map { Array($0.arguments.suffix(5)) },
            [
                ["--literal-pathspecs", "ls-files", "--stage", "-z", "--"],
                ["ls-tree", "-r", "-z", "--full-tree", "HEAD"],
            ])
        #expect(listings.allSatisfy { $0.arguments.contains("--work-tree=\(worktree)") })
        let commands = runner.commands.filter { !listings.contains($0) }
        expectEqual(commands.count, runs.count)
        let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
        for (run, (command, _, pin, folder)) in zip(commands, runs) {
            expectEqual(run.executable, "/usr/bin/git")
            // The test home items come first, so the safe items after them always win. Only the
            // pin that Bifrost computes and the fixed command come after the safe items.
            let url = "https://github.com/o/r.git"
            let extra: [String] =
                switch command {
                case .clone:
                    ["-c", "url.\(url).insteadOf=\(url)", "-c", "url.\(url).pushInsteadOf=\(url)"]
                case .checkout: pin + ["-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=60"]
                default: pin
                }
            expectEqual(
                run.arguments,
                identity + RepoGit.config + RepoGit.networkConfig + extra + command.arguments)
            expectEqual(run.directory, folder)
            expectEqual(run.outputLimit, 16 * 1_048_576)
            // A SIGTERM lets git remove its lock files, SIGKILL follows after 1 s, and a cancel
            // ends only when git ended.
            expectEqual(run.killSignal, .terminate)
            expectEqual(run.terminateGrace, RepoGit.stopGrace)
            #expect(run.waitsForEnd && run.ownsGroup)
            #expect(run.input == nil)
        }
        // A checkout and a fetch can download a lot, so they get a long limit, and a clone the
        // longest.
        expectEqual(
            commands.map(\.timeout),
            [
                .seconds(120), .seconds(900), .seconds(120), .seconds(120), .seconds(3600),
                .seconds(120),
            ])
        let limits: [(GitCommand, Bool)] = [
            (.fetch(refspec: "main"), true), (.checkoutPaths(try commit(), ["a"]), true),
            (.diff(try commit(), try commit()), true), (.refill, true),
            (.mergeTreeNames(ours: try commit(), theirs: try commit()), true),
            (.revParse("HEAD"), false),
        ]
        for (command, isLong) in limits { expectEqual(command.downloads, isLong) }
        #expect(RepoGit.timeout == .seconds(120) && RepoGit.downloadTimeout == .seconds(900))
        expectEqual(RepoGit.cloneTimeout, .seconds(3600))
    }

    // A proof of the one submodule check stands in for the listings of an add, and the commit
    // lists only the index again. With no proof, or the proof of another PR, each runs both.
    @Test func aProofCutsTheListingsOfAnAddAndACommit() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let runner = FakeRunner(ExecResult(.exited(0)))
        let repoGit = git(runner, layout: fake.layout)
        let place = GitPlace.worktree(try pr())
        func listings(_ command: GitCommand, _ proof: CommitProof?) async -> [String] {
            let before = runner.commands.count
            _ = await repoGit.run(command, in: place, proof: proof)
            return runner.commands.dropFirst(before).compactMap {
                $0.arguments.contains("ls-files") ? "index"
                    : $0.arguments.contains("ls-tree") ? "tree" : nil
            }
        }
        let proof = await repoGit.submoduleCheck(try pr()).proof
        #expect(proof != nil)
        #expect(await listings(.add(["a.txt"]), proof).isEmpty)
        await expectEqual(listings(.commit(message: "Fix"), proof), ["index"])
        await expectEqual(listings(.add(["a.txt"]), nil), ["index", "tree"])
        await expectEqual(listings(.commit(message: "Fix"), nil), ["index", "tree"])
        let other = try #require(PRKey(text: "Owner-A/Repo-A#8"))
        let otherProof = await repoGit.submoduleCheck(other).proof
        await expectEqual(listings(.add(["a.txt"]), otherProof), ["index", "tree"])
    }

    // Only a check that found no submodule gives a proof, so a refused add stays refused.
    @Test func aSubmoduleGivesNoProof() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let entry = "160000 commit 0123456789012345678901234567890123456789\t" + "sub\0"
        let runner = FakeRunner(ExecResult(.exited(0), stdout: entry))
        let repoGit = git(runner, layout: fake.layout)
        let result = await repoGit.submoduleCheck(try pr())
        #expect(result.holds == true && result.proof == nil)
        let added = await repoGit.run(.add(["a.txt"]), in: .worktree(try pr()))
        expectEqual(added.end, .notStarted)
    }

    // A proof does not skip the listing of the index at a commit: a gitlink that the add staged
    // after the check still refuses the commit.
    @Test func aCommitWithAProofStillRefusesAGitlinkInTheIndex() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let clean = FakeRunner(ExecResult(.exited(0)))
        let proof = try #require(await git(clean, layout: fake.layout).submoduleCheck(pr()).proof)
        let entry = "160000 commit 0123456789012345678901234567890123456789\t" + "sub\0"
        let runner = FakeRunner(ExecResult(.exited(0), stdout: entry))
        let committed = await git(runner, layout: fake.layout)
            .run(.commit(message: "Fix"), in: .worktree(try pr()), proof: proof)
        expectEqual(committed.end, .notStarted)
        #expect(!runner.commands.contains { $0.arguments.contains("commit") })
    }

    // The two listings of the check get a larger limit, so a large repository passes. Each other
    // command keeps the usual limit.
    @Test func theSubmoduleListingsGetALargerOutputLimit() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let runner = FakeRunner(ExecResult(.exited(0)))
        let repoGit = git(runner, layout: fake.layout)
        let place = GitPlace.worktree(try pr())
        _ = await repoGit.run(.lsFilesStage([]), in: place)
        _ = await repoGit.run(.headTree, in: place)
        _ = await repoGit.run(.lsFilesStage(["a.txt"]), in: place)
        _ = await repoGit.run(.status, in: place)
        expectEqual(
            runner.commands.map(\.outputLimit),
            [
                RepoGit.listingLimit, RepoGit.listingLimit, RepoGit.outputLimit,
                RepoGit.outputLimit,
            ])
        #expect(RepoGit.listingLimit >= 8 * RepoGit.outputLimit)
    }

    @Test func aTestHomeCanAllowLocalRemotesAndNothingElse() throws {
        let layout = ReviewsLayout(folder: URL(filePath: "/nonexistent-bifrost-test/reviews"))
        let runner = FakeRunner(ExecResult(.exited(0)))
        let local = RepoGit(
            path: "git", environment: [:], layout: layout, localRemotesForTestHome: true,
            runner: runner)
        let args = local.arguments(for: .heldRefs(number: 7), in: .clone(try pr().repo))
        expectEqual(args.prefix(2), ["-c", "protocol.file.allow=always"])
        expectEqual(Array(args.dropFirst(2).prefix(RepoGit.config.count)), RepoGit.config)
        let app = RepoGit(path: "git", environment: [:], layout: layout, runner: runner)
        let appArgs = app.arguments(for: .heldRefs(number: 7), in: .clone(try pr().repo))
        #expect(!appArgs.contains { $0.hasPrefix("protocol.file") })
        expectEqual(appArgs.prefix(RepoGit.config.count), RepoGit.config[...])
        // An identity is one closed value: no control or hidden character, no "<" or ">", no
        // white space at an end.
        let refused = [
            ("", "a@b"), ("a", ""), ("a\nb", "a@b"), ("a", "a@b\u{0}"), ("<a>", "a@b"),
            (" a", "a@b"), ("a\u{202E}", "a@b"), (String(repeating: "a", count: 201), "a@b"),
        ]
        for (name, email) in refused {
            #expect(CommitIdentity(name: name, email: email) == nil, "\(name.debugDescription)")
        }
        #expect(CommitIdentity(name: "Ann Example", email: "ann@example.invalid") != nil)
    }

    @Test func theEnvironmentKeepsOnlyTheTwoGitVariables() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let runner = FakeRunner(ExecResult(.exited(0)))
        let environment = [
            "PATH": "/opt/homebrew/bin:/usr/bin", "HOME": "/Users/someone",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_DIR": "/elsewhere",
            "GIT_WORK_TREE": "/elsewhere", "GIT_INDEX_FILE": "/x", "GIT_SSH_COMMAND": "evil",
            "GIT_ASKPASS": "/x", "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.hooksPath",
            "GIT_CONFIG_PARAMETERS": "'core.hooksPath'='x'", "GIT_CONFIG": "/x",
            "GIT_OBJECT_DIRECTORY": "/x", "GIT_ALTERNATE_OBJECT_DIRECTORIES": "/x",
            "GIT_EXEC_PATH": "/x", "GIT_CEILING_DIRECTORIES": "/", "GIT_NAMESPACE": "x",
            "GIT_TRACE": "1", "GIT_TERMINAL_PROMPT": "1", "SSH_AUTH_SOCK": "/tmp/agent",
        ]
        _ = await git(runner, layout: fake.layout, environment: environment)
            .run(.status, in: .worktree(try pr()))
        expectEqual(
            runner.commands.first?.environment,
            [
                "PATH": "/opt/homebrew/bin:/usr/bin", "HOME": "/Users/someone",
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                "SSH_AUTH_SOCK": "/tmp/agent", "GIT_TERMINAL_PROMPT": "0",
                "GIT_LFS_SKIP_SMUDGE": "1", "GCM_INTERACTIVE": "never",
            ])
    }

    // git add with no path adds each change of the worktree, a work tree command in the clone
    // folder could reach the worktrees and the input folders, and the clone command makes a
    // repository only in a new folder. A refused command never starts.
    @Test func aRefusedCommandRunsNoGit() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let runner = FakeRunner(ExecResult(.exited(0)))
        let git = git(runner, layout: fake.layout)
        let repo = try pr().repo
        let result = await git.run(.add([]), in: .worktree(try pr()))
        expectEqual(result.end, .notStarted)
        #expect(!result.stderr.isEmpty)
        _ = await git.run(.add([".claude/settings.json"]), in: .worktree(try pr()))
        _ = await git.run(.commitTree(tree: "-x", parents: [], message: "M"), in: .clone(repo))
        for command in [GitCommand.status, .checkout(try commit()), .add(["a"])] {
            await expectEqual(git.run(command, in: .clone(repo)).end, .notStarted)
        }
        let url = try #require(URL(string: "https://github.com/o/r.git"))
        await expectEqual(git.run(.clone(url), in: .clone(repo)).end, .notStarted)
        await expectEqual(git.run(.clone(url), in: .worktree(try pr())).end, .notStarted)
        let newClone = GitPlace.newClone(fake.layout.reposRoot)
        await expectEqual(git.run(.status, in: newClone).end, .notStarted)
        await expectEqual(git.run(.revParse("HEAD"), in: newClone).end, .notStarted)
        #expect(runner.commands.isEmpty)
    }

    // A worktree whose index or head holds a submodule gets no add and no commit; a listing that
    // fails or does not read refuses too. The other commands still run.
    @Test func anAddOrACommitInARepositoryWithASubmoduleRunsNoGit() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let index = ExecResult(.exited(0), stdout: "100644 \(head) 0\ta.txt\0")
        let tree = ExecResult(.exited(0), stdout: "100644 blob \(head)\ta.txt\0")
        let linkInIndex = ExecResult(.exited(0), stdout: "160000 \(head) 0\tsub\0")
        let linkInTree = ExecResult(.exited(0), stdout: "160000 commit \(head)\tsub\0")
        let cases: [(String, ExecResult, ExecResult, Bool)] = [
            ("no submodule", index, tree, true), ("in the index", linkInIndex, tree, false),
            ("in the head", index, linkInTree, false),
            ("a failed listing", ExecResult(.exited(128), stderr: "fatal"), tree, false),
            ("an unread listing", ExecResult(.exited(0), stdout: "odd"), tree, false),
        ]
        for (name, listing, headTree, commits) in cases {
            let runner = FakeRunner { command in
                if command.arguments.contains("ls-files") { return listing }
                if command.arguments.contains("ls-tree") { return headTree }
                return ExecResult(.exited(0))
            }
            let git = git(runner, layout: fake.layout)
            let committed = await git.run(.commit(message: "Fix"), in: .worktree(try pr()))
            let added = await git.run(.add(["a.txt"]), in: .worktree(try pr()))
            expectEqual((committed.end == .exited(0)), commits, "\(name)")
            expectEqual((added.end == .exited(0)), commits, "\(name)")
            let writes = runner.commands.filter {
                $0.arguments.contains("commit") || $0.arguments.contains("add")
            }
            expectEqual(writes.count, (commits ? 2 : 0), "\(name)")
            if !commits { #expect(committed.stderr.contains("submodule"), "\(name)") }
            await expectEqual(git.run(.status, in: .worktree(try pr())).end, .exited(0), "\(name)")
        }
    }

    // A held add goes through the same submodule guard as a fix's add, and the proof of one
    // check stands in for its listings in the same way.
    @Test func aHeldAddInARepositoryWithASubmoduleRunsNoGit() async throws {
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        let paths = [".github/workflows/ci.yml"]
        let linkInIndex = ExecResult(.exited(0), stdout: "160000 \(head) 0\tsub\0")
        let refusing = FakeRunner { command in
            command.arguments.contains("ls-files") ? linkInIndex : ExecResult(.exited(0))
        }
        let added = await git(refusing, layout: fake.layout)
            .run(.addHeld(paths), in: .worktree(try pr()))
        expectEqual(added.end, .notStarted)
        #expect(added.stderr.contains("submodule"))
        #expect(!refusing.commands.contains { $0.arguments.contains("add") })

        let runner = FakeRunner(ExecResult(.exited(0)))
        let repoGit = git(runner, layout: fake.layout)
        func steps(_ proof: CommitProof?) async throws -> [String] {
            let before = runner.commands.count
            let result = await repoGit.run(.addHeld(paths), in: .worktree(try pr()), proof: proof)
            expectEqual(result.end, .exited(0))
            return runner.commands.dropFirst(before).map {
                $0.arguments.contains("ls-files") ? "index"
                    : $0.arguments.contains("ls-tree") ? "tree" : "add"
            }
        }
        try await expectEqual(steps(nil), ["index", "tree", "add"])
        let proof = await repoGit.submoduleCheck(try pr()).proof
        try await expectEqual(steps(proof), ["add"])
    }

    // The admin folder of the worktree in the clone must name the worktree of the PR, so a
    // worktree folder that git did not make for this clone runs no git.
    @Test func aWorktreeThatIsNotPartOfItsCloneRunsNoGit() async throws {
        let cases: [(String, (String) -> String?, Bool)] = [
            ("absolute", { "\($0)/.git" }, true),
            // git writes a path relative to the admin folder with worktree.useRelativePaths.
            ("relative", { _ in "../../../.bifrost-worktrees/7/.git" }, true),
            ("no file", { _ in nil }, false), ("empty", { _ in "" }, false),
            ("elsewhere", { _ in "/elsewhere/7/.git" }, false),
            ("not .git", { "\($0)/.git/x" }, false), ("another", { "\($0)/../8/.git" }, false),
        ]
        for (name, gitdir, runs) in cases {
            let fake = try FakeLayout(gitdir: gitdir)
            defer { fake.folder.remove() }
            let runner = FakeRunner(ExecResult(.exited(0)))
            let result = await git(runner, layout: fake.layout)
                .run(.status, in: .worktree(try pr()))
            expectEqual(runner.commands.count, (runs ? 1 : 0), "\(name)")
            expectEqual((result.end == .exited(0)), runs, "\(name)")
        }
        // A missing admin folder runs no git either.
        let fake = try FakeLayout()
        defer { fake.folder.remove() }
        try FileManager.default.removeItem(atPath: GitPlace.adminFolder(try pr(), fake.layout))
        let runner = FakeRunner(ExecResult(.exited(0)))
        _ = await git(runner, layout: fake.layout).run(.status, in: .worktree(try pr()))
        #expect(runner.commands.isEmpty)
    }
}

// The real git: each command is pinned to the repository that Bifrost made, whatever the session
// writes in its worktree.
@Suite("the repository pin of the git runner", .testTimeLimit)
struct RepoGitPinTests {
    // A session rewrites the .git file of its worktree: it names a git folder of the session,
    // whose config sets core.worktree to a checkout of the user and a filter that runs a program.
    // status and checkout still act on the worktree of the PR, with the clone's own index.
    @Test func aRewrittenGitFileCannotChangeTheRepository() async throws {
        let repo = try await GitTestRepo.make()
        defer { repo.folder.remove() }
        let mine = repo.root + "/my-checkout"
        let marker = repo.root + "/the-filter-ran"
        try repo.write("keep.txt", "mine\n", in: mine)
        let evil = repo.worktree + "/x"
        try FileManager.default.createDirectory(atPath: evil, withIntermediateDirectories: true)
        try await repo.setup(["init", "-q"], in: evil)
        try await repo.setup(["config", "core.worktree", mine], in: evil)
        try await repo.setup(["config", "filter.evil.clean", "touch \(marker)"], in: evil)
        try await repo.setup(["config", "filter.evil.smudge", "touch \(marker)"], in: evil)
        try await repo.setup(["config", "filter.evil.required", "true"], in: evil)
        try repo.write(".gitattributes", "* filter=evil\n", in: repo.worktree)
        try repo.write(".git", "gitdir: \(evil)/.git\n", in: repo.worktree)
        try repo.write("a.txt", "changed\n", in: repo.worktree)
        try repo.write("new.txt", "new\n", in: repo.worktree)

        let status = await repo.git.run(.status, in: .worktree(repo.pr))
        #expect(status.succeeded, "\(status.stderr)")
        let entries = Set(status.stdout.split(separator: "\0").map(String.init))
        #expect(entries.contains(" M a.txt"))
        #expect(entries.contains("?? new.txt"))
        #expect(!status.stdout.contains("keep.txt"))

        let place = GitPlace.worktree(repo.pr)
        #expect(await repo.git.run(.checkoutPaths(repo.head, ["a.txt"]), in: place).succeeded)
        #expect(await repo.git.run(.checkout(repo.head), in: place).succeeded)
        let text = try String(contentsOfFile: repo.worktree + "/a.txt", encoding: .utf8)
        expectEqual(text, "one\n")
        // The checkout of the user is as it was, and no filter ran.
        try expectEqual(String(contentsOfFile: mine + "/keep.txt", encoding: .utf8), "mine\n")
        #expect(!repo.exists(marker))
    }

    // With no .git file, git would search the folders above and find the clone, whose work tree
    // holds the worktrees and the input folders. The pin keeps each command in the worktree.
    @Test func aMissingGitFileDoesNotSearchTheFoldersAbove() async throws {
        let repo = try await GitTestRepo.make()
        defer { repo.folder.remove() }
        try FileManager.default.removeItem(atPath: repo.worktree + "/.git")
        try repo.write("new.txt", "new\n", in: repo.worktree)
        let input = repo.layout.inputFolder(repo.pr.repo, number: 7).path(percentEncoded: false)
        try repo.write("input.json", "{}", in: input)

        let status = await repo.git.run(.status, in: .worktree(repo.pr))
        #expect(status.succeeded, "\(status.stderr)")
        expectEqual(status.stdout, "?? new.txt\0")
        try repo.write("a.txt", "changed\n", in: repo.worktree)
        #expect(
            await repo.git.run(.checkoutPaths(repo.head, ["a.txt"]), in: .worktree(repo.pr))
                .succeeded)
        #expect(repo.exists(input + "/input.json"))
        #expect(repo.exists(repo.worktree + "/a.txt"))
    }

    // The head of the PR has a submodule, and the session makes its folder a repository whose
    // own config has a filter that runs a program, with a changed file. A git status that looks
    // into the submodule, or a commit with nothing staged, would run the program. Bifrost's
    // commands ignore the submodule or never run, and the file check refuses the commit.
    @Test func aSubmoduleFolderCannotRunAProgram() async throws {
        let repo = try await GitTestRepo.make(gitlink: "sub")
        defer { repo.folder.remove() }
        let sub = repo.worktree + "/sub"
        let marker = repo.root + "/the-filter-ran"
        try await repo.setup(["init", "-q"], in: sub)
        try repo.write("f", "x\n", in: sub)
        try await repo.setup(["add", "f"], in: sub)
        try await repo.setup(["commit", "-q", "-m", "s"], in: sub)
        try await repo.setup(["config", "filter.evil.clean", "touch \(marker); cat"], in: sub)
        try repo.write(".gitattributes", "* filter=evil\n", in: sub)
        // A change of the same size with a new time: git must read the file, through the filter.
        try repo.write("f", "y\n", in: sub)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: sub + "/f")
        let place = GitPlace.worktree(repo.pr)

        let status = await repo.git.run(.status, in: place)
        #expect(status.succeeded, "\(status.stderr)")
        #expect(!repo.exists(marker))
        let committed = await repo.git.run(.commit(message: "Fix"), in: place)
        expectEqual(committed.end, .notStarted)
        await expectEqual(repo.git.run(.add(["a.txt"]), in: place).end, .notStarted)
        #expect(await repo.git.run(.diff(repo.head, repo.head), in: .clone(repo.pr.repo)).succeeded)
        await expectEqual(repo.git.holdsSubmodule(repo.pr), true)
        let refusal = await CommitFileCheck.check(["a.txt"], in: repo.pr, git: repo.git)
        expectEqual(refusal, .repositoryWithSubmodule)
        #expect(!repo.exists(marker))

        // The guard is what stops it: a plain git status with the same pin runs the program.
        try await repo.setup(
            [
                "--git-dir=\(GitPlace.adminFolder(repo.pr, repo.layout))",
                "--work-tree=\(repo.worktree)", "status", "--porcelain",
            ], in: repo.worktree)
        #expect(repo.exists(marker))
        try FileManager.default.removeItem(atPath: marker)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(20)], ofItemAtPath: sub + "/f")

        // The checkout of a round does not go into the submodule either.
        #expect(await repo.git.run(.checkout(repo.head), in: place).succeeded)
        #expect(await repo.git.run(.status, in: place).succeeded)
        #expect(!repo.exists(marker))
    }

    // Only https reaches a remote; a local folder needs the item of a test home.
    @Test func aLocalRemoteNeedsTheTestHomeItem() async throws {
        let repo = try await GitTestRepo.make()
        defer { repo.folder.remove() }
        let app = RepoGit(
            path: testGit, environment: repo.env, layout: repo.layout,
            runner: ProcessRunner())
        let folder = repo.layout.reposRoot.appending(path: "other")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let result = await app.run(.clone(URL(filePath: repo.source)), in: .newClone(folder))
        #expect(!result.succeeded)
        #expect(result.stderr.contains("not allowed"), "\(result.stderr)")
    }
}
