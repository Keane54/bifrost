// What Bifrost Inside lets out (docs/behaviour/shell.md, "Bifrost Inside"). The runner behind the
// filter is a fake that keeps each command it gets, so nothing real starts here. Each kind of
// GitHub write goes through it in GitHubWriteTests.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

private let home = URL(filePath: "/nonexistent-bifrost-test/inside", directoryHint: .isDirectory)
private let own = "/nonexistent-bifrost-test/inside/.bifrost/reviews"

private func reader(_ base: FakeRunner = FakeRunner(ExecResult(.exited(0)))) -> ReadOnlyRunner {
    ReadOnlyRunner(base, in: home, refused: { _, _ in })
}

private func gh(_ arguments: [String], _ input: String? = nil, in folder: String? = own)
    -> Command
{
    Command(
        "gh", arguments, directory: folder, timeout: .seconds(1),
        input: input.map { Data($0.utf8) })
}

// As RepoGit writes it: its settings, the repository, then the words.
private func git(_ words: [String], in folder: String? = own, at place: String = own) -> Command {
    Command(
        "/usr/bin/git",
        RepoGit.config + RepoGit.networkConfig + ["--git-dir=\(place)/x/.git"] + words,
        directory: folder, timeout: .seconds(1))
}

private let look = ["rev-parse", "--verify", "--quiet", "--end-of-options", "HEAD"]
private let diff = ["diff", "--no-ext-diff", "--no-textconv"]

// Whether reading needs it. The switch has no default, so a new command doesn't compile until it's
// here, and then it needs a sample below. One that reading needs goes in ReadOnlyRunner too.
private func isForReading(_ command: GitCommand) -> Bool {
    switch command {
    case .clone, .fetch, .mergeTree, .mergeTreeNames, .replay, .revParse, .catFile, .hasObject,
        .blob, .configGetAll, .remoteURLs, .lsFilesStage, .headTree, .treeEntries, .treeSizes,
        .checkAttrFilter, .diff, .pathDiff, .mergeDiff, .changedPaths, .fileList, .patch,
        .lineCounts, .blobPatch, .blobSize, .find, .generatedMarks, .mergeMarks, .isAncestor,
        .isHere, .mergeBase, .maintain,
        .commitsBetween, .newCommits, .onlyHere, .onlyInClone, .published, .ignored,
        .neverExpire, .marks, .filtered,
        .save, .unsave, .savedRefs, .ownRefs, .place, .updateRef, .deleteRef,
        .heldRefs, .keepSeen, .dropSeen, .seenRefs:
        true
    case .worktreeAdd, .checkout, .resetIndex, .checkoutPaths, .status, .add, .addHeld, .commit,
        .writeTree, .commitTree, .hashObjects, .push, .refill, .identity, .version:
        false
    }
}

private func samples() throws -> [GitCommand] {
    let one = try #require(CommitID(String(repeating: "a", count: 40)))
    let url = try #require(URL(string: "https://github.com/Owner-A/Repo-A.git"))
    let push = GitPush(commit: one, branch: try #require(BranchName("main")))
    let (held, seen) = (HeldRef(number: 7, commit: one), SeenRef(number: 7, commit: one))
    let (paths, id) = (["-x", "a b.swift"], one.hex)
    return [
        .clone(url), .fetch(refspec: "refs/pull/7/head:refs/bifrost/pr/7"),
        .mergeTree(base: one, ours: one, theirs: one), .mergeTreeNames(ours: one, theirs: one),
        .replay(one, from: one, onto: one), .revParse("HEAD"), .catFile(id), .hasObject(one),
        .blob(id), .configGetAll("remote.origin.url"), .remoteURLs(push: false),
        .remoteURLs(push: true), .lsFilesStage(paths), .headTree, .treeEntries(one, paths),
        .treeSizes(one, paths), .checkAttrFilter(paths), .diff(one, one),
        .pathDiff(one, one, paths), .mergeDiff(one), .changedPaths(one, one),
        .fileList(from: id, to: id, renames: true), .fileList(from: id, to: id, renames: false),
        .patch(from: id, to: id, []), .patch(from: id, to: id, paths),
        .patch(from: id, to: id, paths, renames: true), .blobPatch(id, id), .blobSize(id),
        .find(["--upload-pack", "x"], in: id, paths), .generatedMarks(in: id, paths),
        .mergeMarks(in: one, paths), .isAncestor(one, of: one), .isHere(one),
        .mergeBase(one, one), .commitsBetween(one, one),
        .newCommits(since: one, to: one, target: one),
        .onlyHere([one], number: 7), .onlyInClone, .published(after: one, number: 7), .ignored,
        .neverExpire(.reflog), .neverExpire(.unreachable), .neverExpire(.worktrees), .marks,
        .filtered, .save(id: "a", one), .unsave(id: "a", one), .savedRefs, .ownRefs(one),
        .place(number: 7, one), .updateRef(held), .deleteRef(held), .heldRefs(number: 7),
        .keepSeen(seen), .dropSeen(seen), .seenRefs(number: 7), .seenRefs(number: nil),
        .worktreeAdd(URL(filePath: own + "/7"), one), .checkout(one), .resetIndex(one),
        .checkoutPaths(one, paths), .status, .add(paths), .addHeld(paths), .commit(message: "x"),
        .writeTree, .commitTree(tree: id, parents: [one], message: "x"), .hashObjects(paths),
        .push(push), .refill, .identity, .version, .maintain,
    ]
}

private func query(_ text: String) -> Data {
    GitHubQuery(name: "Q", text: text, variables: ["n": .int(1), "s": .string("mutation")]).input
}

@Suite("the filter of Bifrost Inside", .testTimeLimit)
struct ReadOnlyRunnerTests {
    @Test func aQueryAndAPlainGetRun() async throws {
        let base = FakeRunner(ExecResult(.exited(0), stdout: "{}"))
        let runner = GHRunner(
            gh: GHCommand(
                path: "gh", environment: [:], folder: URL(filePath: own), runner: reader(base)))
        _ = try await runner.read(PollQuery.query)
        _ = try? await runner.scopes()
        let repo = try #require(RepoName("Owner-A/Repo-A"))
        _ = try await runner.fetch(.jobLog(repo, try #require(JobID(1))))
        expectEqual(base.commands.count, 3)
    }

    // gh turns a call with a field or an input into a POST without being told to.
    @Test(arguments: [
        ["api", "repos/a/b/issues/1/comments", "-f", "body=x"],
        ["api", "repos/a/b/issues/1/comments", "-F", "body=x"],
        ["api", "repos/a/b/issues/1/comments", "-fbody=x"],
        ["api", "repos/a/b/issues/1/comments", "--field=body=x"],
        ["api", "repos/a/b/issues/1/comments", "--raw-field", "body=x"],
        ["api", "repos/a/b/pulls/1/merge", "--input", "file.json"],
        ["api", "--method", "POST", "repos/a/b/issues"], ["api", "-XDELETE", "repos/a/b"],
        ["api", "graphql", "-f", "query=query { viewer { login } }"], ["api", "graphql"],
        ["api"], ["api", "user", "repos/a/b"], ["pr", "merge", "1"], ["pr", "view"],
        ["auth", "token"],
    ])
    func anyOtherGhIsRefused(arguments: [String]) {
        #expect(!reader().allows(gh(arguments)))
    }

    @Test func aGetWithAnInputIsRefused() {
        #expect(reader().allows(gh(["api", "user"], "")))
        #expect(!reader().allows(gh(["api", "user"], "{}")))
    }

    // What's checked has to be what GitHub gets, so a body that reads differently to two parsers
    // doesn't go.
    @Test func theTextOfAGraphQLCallDecides() {
        func allows(_ input: Data?) -> Bool {
            var command = gh(GitHubQuery.arguments)
            command.input = input
            return reader().allows(command)
        }
        #expect(allows(query("query Q { viewer { login } }")))
        #expect(!allows(query("mutation M { addComment(input: {}) { clientMutationId } }")))
        #expect(!allows(query("query Q { viewer { login } } mutation M { a }")))
        #expect(!allows(query("query Q { a }\nMUTATION{a}")))
        #expect(!allows(nil))
        #expect(!allows(Data("not JSON".utf8)))
        #expect(!allows(Data(#"{"variables":{}}"#.utf8)))
        #expect(!allows(Data(#"{"query":"mutation { a }","query":"query { a }"}"#.utf8)))
        #expect(!allows(Data(#"{"query":"\u006dutation { a }"}"#.utf8)))
    }

    @Test func whatReadingNeedsFromGitRunsAndTheRestDoesNot() throws {
        let layout = ReviewsLayout(folder: URL(filePath: own, directoryHint: .isDirectory))
        let git = RepoGit(
            path: "git", environment: [:], layout: layout,
            runner: FakeRunner(ExecResult(.exited(0))))
        let repo = try #require(RepoName("Owner-A/Repo-A"))
        for sample in try samples() {
            let command = Command(
                "git", git.arguments(for: sample, in: .clone(repo)), directory: own,
                timeout: .seconds(1))
            expectEqual(reader().allows(command), isForReading(sample), "\(sample.arguments)")
        }
    }

    // A setting or an option can name a program for git to start, so only the ones Bifrost writes
    // get by, wherever they stand.
    @Test func nothingThatStartsAProgramGetsBy() {
        let runner = reader()
        #expect(runner.allows(git(look)) && runner.allows(git(diff)))
        for words in [
            ["-c", "core.sshCommand=x"] + look, ["-c", "alias.rev-parse=!x"] + look,
            ["-c", "credential.helper=!x"] + look, ["-c", "protocol.allow=always"] + look,
            ["--exec-path=/tmp"] + look, ["--config-env=core.sshCommand=X"] + look,
            ["fetch", "--upload-pack=x", "--", "origin"], ["fetch", "--upload-p=x", "origin"],
            ["fetch", "--upload-pack", "x", "origin"], ["clone", "-u", "x", "--", "y", "."],
            ["clone", "-c", "core.sshCommand=x", "--", "y", "."],
            ["clone", "--config=core.sshCommand=x", "--", "y", "."],
            ["clone", "--template=/tmp/x", "--", "y", "."],
            ["diff"], ["diff", "--no-ext-diff"], diff + ["--ext-diff"], diff + ["--textconv"],
            ["diff", "--"] + diff.dropFirst(), ["diff-tree", "--end-of-options"] + diff.dropFirst(),
            ["rev-list", "--format=%G?", "x"], ["for-each-ref", "--format=%(signature)"],
            diff + ["--output=/tmp/x"], ["grep", "-Ox", "-e", "y"], ["grep", "--open-files", "x"],
            ["cat-file", "--filters", "x"], ["cat-file", "-e", "--textconv"],
            ["config", "--global", "core.sshCommand", "x"], ["config", "core.sshCommand", "x"],
            ["config", "--global", "gc.reflogExpire", "never"], ["config", "--edit"],
            ["config", "--get-all", "--end-of-options", "a", "b"], ["update-ref", "--stdin"],
        ] {
            #expect(!runner.allows(git(words)), "\(words)")
        }
        // Without the settings in front, or with only some of them, git would use yours.
        var command = git(look)
        for left in [[], RepoGit.config, RepoGit.networkConfig, ["-c", "user.name=x"]] {
            command.arguments = left + look
            #expect(!runner.allows(command), "\(left.count)")
        }
        command.arguments = ["-c", "core.sshCommand=x"] + git(look).arguments
        #expect(!runner.allows(command))
    }

    // The app's own push, then the other ways to spell one.
    @Test func aPushNeverStarts() async throws {
        let base = FakeRunner(ExecResult(.exited(0)))
        let layout = ReviewsLayout(folder: URL(filePath: own, directoryHint: .isDirectory))
        let refusals = Mutex(0)
        let runner = ReadOnlyRunner(
            base, in: home, refused: { _, _ in refusals.withLock { $0 += 1 } })
        let push = GitPush(
            commit: try #require(CommitID(String(repeating: "a", count: 40))),
            branch: try #require(BranchName("main")))
        let result = await RepoGit(path: "git", environment: [:], layout: layout, runner: runner)
            .run(.push(push), in: .clone(try #require(RepoName("Owner-A/Repo-A"))))
        #expect(!result.succeeded)
        expectEqual(result.stderr, GitHubError.readOnlyRefusal)
        for words in [
            ["push"], ["send-pack"], ["http-push"], ["remote-https"], ["lfs", "push"],
            ["subtree", "push"], ["-c", "alias.p=push", "p"], ["-c", "diff", "push"],
            ["--git-dir", "diff", "push"], ["-C", "/tmp", "push"], ["--exec-path=/tmp", "push"],
            ["--paginate", "diff", "push"],
            ["remote", "set-url", "--push", "origin", "x"], ["remote"], ["commit"], ["-c"], [],
        ] {
            #expect(await !runner.run(git(words)).succeeded, "\(words)")
        }
        #expect(base.commands.isEmpty)
        expectEqual(refusals.withLock { $0 }, 18)
    }

    @Test func nothingRunsInAnotherFolder() {
        let runner = reader()
        #expect(runner.allows(git(look)))
        for folder in [nil, "/", "/Users/someone/repo", own + "/../../../other", home.path + "-2"] {
            #expect(!runner.allows(git(look, in: folder)), "\(folder ?? "none")")
            #expect(!runner.allows(gh(["api", "user"], in: folder)), "\(folder ?? "none")")
        }
        #expect(!runner.allows(git(look, at: "/Users/someone/repo")))
        #expect(!runner.allows(git(["--work-tree=/Users/someone/repo"] + look)))
    }

    // Only the shell that reads the environment, and in all three ways a command can run.
    @Test func noOtherProgramStarts() async {
        let base = FakeRunner(ExecResult(.exited(0)))
        let runner = reader(base)
        #expect(runner.allows(Command("/bin/zsh", LoginShell.arguments, timeout: .seconds(1))))
        for command in [
            Command("claude", ["--bg", "x"], directory: own, timeout: .seconds(1)),
            Command("/bin/zsh", ["-lic", "gh pr merge 1"], timeout: .seconds(1)),
            Command("/usr/bin/open", ["x"], directory: own, timeout: .seconds(1)),
        ] {
            await expectEqual(runner.run(command).end, .notStarted)
            await expectEqual(runner.run(command, started: { _ in }).end, .notStarted)
            await expectEqual(runner.run(command, onStderr: { _ in }).end, .notStarted)
        }
        #expect(base.commands.isEmpty)
    }
}
