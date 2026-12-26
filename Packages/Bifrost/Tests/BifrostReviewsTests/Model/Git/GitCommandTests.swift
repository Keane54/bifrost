// The closed set of git commands of Reviews (docs/behaviour/reviews.md, "Safety"). The push has
// one form with no force, no command signs, and a path never reads as an option.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let head = "f7698d38614ba22b41f996fab73124361d2fe389"
private let other = String(repeating: "a", count: 40)

private func commit(_ hex: String = head) throws -> CommitID { try #require(CommitID(hex)) }
private func pr() throws -> PRKey { try #require(PRKey(text: "Owner-A/Repo-A#7")) }
private let layout = ReviewsLayout(
    folder: URL(filePath: "/Users/someone/.bifrost/reviews", directoryHint: .isDirectory))

private func push() throws -> GitPush {
    GitPush(commit: try commit(), branch: try #require(BranchName("fix/thing")))
}

// One sample of each case.
private func samples() throws -> [GitCommand] {
    let folder = URL(filePath: "/r/.bifrost-worktrees/7", directoryHint: .isDirectory)
    return [
        .clone(try #require(URL(string: "https://github.com/owner-a/repo-a.git"))),
        .fetch(refspec: "+refs/pull/7/head:refs/bifrost/pr/7"),
        .worktreeAdd(folder, try commit()), .checkout(try commit()),
        .resetIndex(try commit()), .checkoutPaths(try commit(), ["src/a.swift"]),
        .status, .add(["src/a.swift"]), .commit(message: "Fix the thing"),
        .mergeTree(base: try commit(), ours: try commit(other), theirs: try commit()),
        .mergeTreeNames(ours: try commit(other), theirs: try commit()),
        .mergeMarks(in: try commit(), ["src/a.swift"]),
        .writeTree,
        .commitTree(tree: other, parents: [try commit(), try commit(other)], message: "Merge"),
        .revParse("HEAD^{commit}"), .catFile(head), .blob(other),
        .hasObject(try commit()),
        .configGetAll("remote.origin.url"), .remoteURLs(push: true),
        .treeEntries(try commit(), ["src/a.swift"]), .treeSizes(try commit(), ["src/a.swift"]),
        .lsFilesStage(["src/a.swift"]), .headTree, .checkAttrFilter(["src/a.swift"]),
        .hashObjects(["src/a.swift"]), .diff(try commit(), try commit(other)),
        .pathDiff(try commit(), try commit(other), ["src/a.swift"]),
        .changedPaths(try commit(), try commit(other)), .mergeDiff(try commit()),
        .push(try push()),
        .isAncestor(try commit(), of: try commit(other)),
        .commitsBetween(try commit(), try commit(other)),
        .newCommits(since: try commit(), to: try commit(other), target: try commit()),
        .mergeBase(try commit(), try commit(other)), .onlyHere([try commit()], number: 7),
        .onlyInClone, .marks, .filtered, .refill,
        .save(id: "7-a", try commit()), .unsave(id: "7-a", try commit()),
        .savedRefs, .ownRefs(try commit()),
        .published(after: try commit(), number: 7), .place(number: 7, try commit()),
        .ignored, .neverExpire(.reflog),
        .addHeld([".github/workflows/ci.yml"]), .heldRefs(number: 7),
        .updateRef(HeldRef(number: 7, commit: try commit())),
        .deleteRef(HeldRef(number: 7, commit: try commit())), .seenRefs(number: 7),
        .keepSeen(SeenRef(number: 7, commit: try commit())),
        .dropSeen(SeenRef(number: 7, commit: try commit())),
        .fileList(from: head, to: other, renames: true),
        .replay(try commit(), from: try commit(), onto: try commit()),
        .patch(from: head, to: other, ["src/a.swift"]), .blobPatch(head, other), .blobSize(head),
        .lineCounts(from: try commit(), to: try commit(other)),
        .find(["-x"], in: head, ["src/a.swift"]), .generatedMarks(in: head, ["src/a.swift"]),
        .isHere(try commit()), .identity, .version, .maintain,
    ]
}

// The cases of GitCommand with nothing in them, so a test can go through them all.
private enum CommandCase: String, CaseIterable {
    case add, addHeld, blob, blobPatch, blobSize, catFile, changedPaths, checkAttrFilter
    case checkout, checkoutPaths, clone, commit, commitsBetween, commitTree, configGetAll
    case deleteRef, diff, dropSeen, fetch, fileList, filtered, find, generatedMarks
    case hashObjects, hasObject, headTree, heldRefs, identity, ignored, isAncestor, isHere
    case keepSeen, lineCounts, lsFilesStage, maintain, marks, mergeBase, mergeDiff, mergeMarks
    case mergeTree, mergeTreeNames, neverExpire, newCommits, onlyHere, onlyInClone, ownRefs, patch
    case pathDiff, place, published, push, refill, remoteURLs, replay, resetIndex, revParse
    case save, savedRefs, seenRefs, status, treeEntries, treeSizes, unsave, updateRef, version
    case worktreeAdd, writeTree
}

// The case of a command. The switch has no default, so a new command doesn't compile until it has a
// case above, and then eachCaseHasASample wants a sample of it.
private func caseName(_ command: GitCommand) -> CommandCase {
    switch command {
    case .clone: .clone
    case .fetch: .fetch
    case .worktreeAdd: .worktreeAdd
    case .checkout: .checkout
    case .resetIndex: .resetIndex
    case .checkoutPaths: .checkoutPaths
    case .status: .status
    case .add: .add
    case .commit: .commit
    case .mergeTree: .mergeTree
    case .mergeTreeNames: .mergeTreeNames
    case .mergeMarks: .mergeMarks
    case .writeTree: .writeTree
    case .commitTree: .commitTree
    case .revParse: .revParse
    case .catFile: .catFile
    case .hasObject: .hasObject
    case .blob: .blob
    case .configGetAll: .configGetAll
    case .remoteURLs: .remoteURLs
    case .treeEntries: .treeEntries
    case .treeSizes: .treeSizes
    case .lsFilesStage: .lsFilesStage
    case .headTree: .headTree
    case .checkAttrFilter: .checkAttrFilter
    case .hashObjects: .hashObjects
    case .diff: .diff
    case .pathDiff: .pathDiff
    case .changedPaths: .changedPaths
    case .mergeDiff: .mergeDiff
    case .push: .push
    case .isAncestor: .isAncestor
    case .commitsBetween: .commitsBetween
    case .newCommits: .newCommits
    case .onlyHere: .onlyHere
    case .onlyInClone: .onlyInClone
    case .marks: .marks
    case .filtered: .filtered
    case .refill: .refill
    case .save: .save
    case .unsave: .unsave
    case .savedRefs: .savedRefs
    case .ownRefs: .ownRefs
    case .published: .published
    case .place: .place
    case .ignored: .ignored
    case .neverExpire: .neverExpire
    case .mergeBase: .mergeBase
    case .addHeld: .addHeld
    case .updateRef: .updateRef
    case .deleteRef: .deleteRef
    case .heldRefs: .heldRefs
    case .keepSeen: .keepSeen
    case .dropSeen: .dropSeen
    case .seenRefs: .seenRefs
    case .fileList: .fileList
    case .replay: .replay
    case .patch: .patch
    case .lineCounts: .lineCounts
    case .blobPatch: .blobPatch
    case .blobSize: .blobSize
    case .find: .find
    case .generatedMarks: .generatedMarks
    case .isHere: .isHere
    case .identity: .identity
    case .version: .version
    case .maintain: .maintain
    }
}

@Suite("the git commands of Reviews", .testTimeLimit)
struct GitCommandTests {
    @Test func eachCaseHasASample() throws {
        expectEqual(Set(try samples().map(caseName)), Set(CommandCase.allCases))
    }

    @Test func thePushHasOneFormAndNoForce() throws {
        expectEqual(
            GitCommand.push(try push()).arguments,
            [
                "-c", "push.gpgSign=false", "push", "--porcelain", "--no-follow-tags",
                "--recurse-submodules=no", "origin", "\(head):refs/heads/fix/thing",
            ])
        for command in try samples() {
            let args = command.arguments
            #expect(!args.contains { $0.lowercased().contains("force") }, "\(caseName(command))")
            #expect(!args.contains { $0.hasPrefix("--mirror") || $0.hasPrefix("--delete") })
            #expect(!args.contains("-f"), "\(caseName(command))")
            // Only the drops of a held, a saved and a seen ref delete, and their forms are pinned
            // below.
            #expect(
                !args.contains("-d")
                    || [.deleteRef, .unsave, .dropSeen].contains(caseName(command)))
            // Only the push command pushes.
            let pushes = args.contains("push") || args.contains("send-pack")
            expectEqual(pushes, (caseName(command) == .push), "\(caseName(command))")
        }
    }

    @Test func noCommandSigns() throws {
        for command in try samples() {
            let args = command.arguments
            let signs = args.contains {
                $0 == "-S" || $0.hasPrefix("--gpg-sign") || $0.hasPrefix("--signed")
                    || $0.hasPrefix("-S") || $0.lowercased().hasSuffix("gpgsign=true")
            }
            #expect(!signs, "\(caseName(command))")
        }
        let made = GitCommand.commit(message: "Fix")
        expectEqual(
            made.arguments,
            [
                "-c", "user.useConfigOnly=true", "commit", "--quiet", "--no-gpg-sign",
                "--no-verify", "--cleanup=whitespace", "-m", "Fix",
            ])
        let tree = GitCommand.commitTree(tree: other, parents: [try commit()], message: "M")
        expectEqual(
            tree.arguments,
            [
                "-c", "user.useConfigOnly=true", "commit-tree", "--no-gpg-sign", "-p", head, "-m",
                "M", other,
            ])
        expectEqual(GitCommand.push(try push()).arguments.prefix(2), ["-c", "push.gpgSign=false"])
    }

    // A partial clone can download a file from origin in any command (a checkout, a reset, a
    // diff, a merge), so each command gets the items that stop a prompt and ssh.
    @Test func everyCommandGetsTheNoPromptConfig() throws {
        let runner = FakeRunner(ExecResult(.exited(0)))
        let git = RepoGit(path: "git", environment: [:], layout: layout, runner: runner)
        expectEqual(
            RepoGit.networkConfig,
            [
                "-c", "core.askPass=", "-c", "protocol.ssh.allow=never", "-c",
                "protocol.allow=never", "-c", "protocol.https.allow=always",
            ])
        let items = RepoGit.config + RepoGit.networkConfig
        let newClone = URL(filePath: "/r/new", directoryHint: .isDirectory)
        for command in try samples() {
            let place: GitPlace =
                caseName(command) == .clone ? .newClone(newClone) : .worktree(try pr())
            let args = git.arguments(for: command, in: place)
            expectEqual(Array(args.prefix(items.count)), items, "\(caseName(command))")
            // Only the address, the pin, the limit of a stall and the command come after the items,
            // and none of them can undo them.
            let url = "https://github.com/owner-a/repo-a.git"
            let address = [
                "-c", "url.\(url).insteadOf=\(url)", "-c", "url.\(url).pushInsteadOf=\(url)",
            ]
            expectEqual(
                Array(args.dropFirst(items.count)),
                (caseName(command) == .clone ? address : []) + place.arguments(layout)
                    + (command.downloads ? GitCommand.stallLimit : []) + command.arguments)
            let network = [.clone, .fetch, .push].contains(caseName(command))
            expectEqual(command.usesNetwork, network, "\(caseName(command))")
        }
    }

    // Each command runs only at a place that pins its repository. A command that needs a work
    // tree runs only in a worktree, and the clone command only in a new folder.
    @Test func eachCommandRunsOnlyAtItsPlace() throws {
        let newClone = GitPlace.newClone(URL(filePath: "/r/new", directoryHint: .isDirectory))
        let clone = GitPlace.clone(try pr().repo)
        let worktree = GitPlace.worktree(try pr())
        let workTree: Set<CommandCase> = [
            .checkout, .resetIndex, .checkoutPaths, .status, .add, .addHeld,
            .commit, .writeTree, .lsFilesStage, .headTree, .checkAttrFilter, .hashObjects,
            .ignored, .marks, .filtered, .refill,
        ]
        for command in try samples() {
            let name = caseName(command)
            expectEqual(command.needsWorkTree, workTree.contains(name), "\(name)")
            expectEqual(newClone.allows(command), (name == .clone), "\(name)")
            expectEqual(clone.allows(command), (name != .clone && !workTree.contains(name)))
            expectEqual(worktree.allows(command), (name != .clone), "\(name)")
        }
        let root = "/Users/someone/.bifrost/reviews/repos/owner-a/repo-a"
        #expect(newClone.arguments(layout).isEmpty)
        expectEqual(newClone.folder(layout), "/r/new")
        expectEqual(clone.arguments(layout), ["--git-dir=\(root)/.git"])
        expectEqual(clone.folder(layout), root)
        expectEqual(
            worktree.arguments(layout),
            [
                "--git-dir=\(root)/.git/worktrees/7", "--work-tree=\(root)/.bifrost-worktrees/7",
            ])
        expectEqual(worktree.folder(layout), "\(root)/.bifrost-worktrees/7")
    }

    @Test func aPathLikeAFlagIsNeverAdded() throws {
        expectEqual(
            GitCommand.add(["-A"]).arguments, ["--literal-pathspecs", "add", "-A", "--", "-A"])
        expectEqual(CommitFileRule.pathRefusal("-A"), .outside)
        expectEqual(
            GitCommand.lsFilesStage(["-x"]).arguments,
            [
                "--literal-pathspecs", "ls-files", "--stage", "-z", "--", "-x",
            ])
        expectEqual(
            GitCommand.checkAttrFilter(["-x"]).arguments,
            [
                "--literal-pathspecs", "check-attr", "-z", "filter", "--", "-x",
            ])
        expectEqual(
            GitCommand.hashObjects(["-x"]).arguments, ["hash-object", "--no-filters", "--", "-x"])
        // A text that is not a path ends the options first.
        expectEqual(
            GitCommand.revParse("-x").arguments,
            [
                "rev-parse", "--verify", "--quiet", "--end-of-options", "-x",
            ])
        expectEqual(
            GitCommand.catFile("-x").arguments,
            [
                "cat-file", "commit", "--end-of-options", "-x",
            ])
        expectEqual(
            GitCommand.configGetAll("-x").arguments,
            [
                "config", "--get-all", "--end-of-options", "-x",
            ])
        expectEqual(
            GitCommand.fetch(refspec: "-x").arguments,
            [
                "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--refmap=", "--",
                "origin", "-x",
            ])
        let folder = URL(filePath: "/r/-x", directoryHint: .isDirectory)
        expectEqual(
            GitCommand.worktreeAdd(folder, try commit()).arguments,
            [
                "worktree", "add", "--quiet", "--no-checkout", "--lock", "--reason",
                "initializing", "--detach", "--", "/r/-x", head,
            ])
    }

    // git add with no path adds each change of the worktree, and a path that the rule refuses
    // never goes to git. commit-tree takes only an object ID as its tree.
    @Test func aCommandThatCouldReachOtherFilesIsRefused() throws {
        #expect(GitCommand.add([]).isRefused)
        // A diff or a search takes object IDs only, and a search needs a text and a path.
        for command: GitCommand in [
            .fileList(from: "-x", to: head, renames: true),
            .fileList(from: head, to: "HEAD", renames: false),
            .patch(from: head, to: "--output=x", []), .blobPatch("-x", head), .blobSize("-x"),
            .generatedMarks(in: "HEAD", ["a"]), .find(["a"], in: "HEAD", ["a"]),
            .find([], in: head, ["a"]), .find(["a"], in: head, []), .find([""], in: head, ["a"]),
            .find(["a\nb"], in: head, ["a"]),
        ] {
            #expect(command.isRefused, "\(command)")
        }
        let refused = ["-A", ".github/workflows/ci.yml", ".claude/x", ".git/config", "../x"]
        for path in refused + [".gitmodules"] {
            #expect(GitCommand.add(["ok.txt", path]).isRefused, "\(path)")
        }
        #expect(!GitCommand.add(["ok.txt", "src/a.swift"]).isRefused)
        // A checkout of no path would move HEAD to the commit.
        #expect(GitCommand.checkoutPaths(try commit(), []).isRefused)
        #expect(!GitCommand.checkoutPaths(try commit(), ["src/a.swift"]).isRefused)
        #expect(GitCommand.commitTree(tree: "-x", parents: [], message: "M").isRefused)
        #expect(GitCommand.commitTree(tree: "HEAD", parents: [], message: "M").isRefused)
        #expect(!GitCommand.commitTree(tree: other, parents: [], message: "M").isRefused)
        for command in try samples() {
            #expect(!command.isRefused, "\(caseName(command))")
        }
    }

    // A session can write the folder of a submodule, so no command looks into one: status and
    // diff ignore the submodules, and the commands that could go into them say no.
    @Test func noCommandLooksIntoASubmodule() throws {
        let forms: [CommandCase: String] = [
            .status: "--ignore-submodules=all", .diff: "--ignore-submodules=all",
            .pathDiff: "--ignore-submodules=all",
            .checkout: "--no-recurse-submodules", .resetIndex: "--no-recurse-submodules",
            .fetch: "--no-recurse-submodules",
            .push: "--recurse-submodules=no",
        ]
        for command in try samples() {
            guard let flag = forms[caseName(command)] else { continue }
            #expect(command.arguments.contains(flag), "\(caseName(command))")
        }
        #expect(RepoGit.config.contains("submodule.recurse=false"))
    }

    // A held add is the same git add with the rule of a held commit, so it takes a workflow path
    // that a fix's add refuses, and refuses everything else a fix's add refuses.
    @Test func addHeldTakesAWorkflowPathAndRefusesTheRest() {
        let workflow = ".github/workflows/ci.yml"
        #expect(!GitCommand.addHeld([workflow]).isRefused)
        #expect(GitCommand.add([workflow]).isRefused)
        #expect(GitCommand.addHeld([]).isRefused)
        for path in [".claude/x", "-A", ".git/config", "../x", ".gitmodules"] {
            #expect(GitCommand.addHeld([workflow, path]).isRefused, "\(path)")
        }
        let paths = [workflow, "src/a.swift"]
        expectEqual(GitCommand.addHeld(paths).arguments, GitCommand.add(paths).arguments)
        #expect(GitCommand.addHeld(paths).needsWorkTree)
    }

    // A held commit lives under refs/bifrost/held/<number>/<commit>. update-ref never follows a
    // symbolic ref, and the drop names the commit, so it only deletes a ref that still holds it.
    @Test func theHeldRefCommandsHaveFixedForms() throws {
        let ref = HeldRef(number: 7, commit: try commit())
        let name = "refs/bifrost/held/7/\(head)"
        expectEqual(ref.name, name)
        expectEqual(HeldRef.prefix(7), "refs/bifrost/held/7/")
        expectEqual(GitCommand.updateRef(ref).arguments, ["update-ref", "--no-deref", name, head])
        expectEqual(
            GitCommand.deleteRef(ref).arguments, ["update-ref", "--no-deref", "-d", name, head])
        expectEqual(
            GitCommand.heldRefs(number: 7).arguments,
            [
                "for-each-ref", "--format=%(objectname) %(refname)", "refs/bifrost/held/7/",
            ])
        let commands: [GitCommand] = [.updateRef(ref), .deleteRef(ref), .heldRefs(number: 7)]
        for command in commands {
            #expect(!command.needsWorkTree && !command.usesNetwork && !command.isRefused)
            #expect(GitPlace.clone(try pr().repo).allows(command), "\(caseName(command))")
        }
    }

    // The commits you reviewed have the same three commands under refs/bifrost/seen.
    @Test func theSeenRefCommandsHaveTheFormsOfTheHeldOnes() throws {
        let (seen, held) = (
            SeenRef(number: 7, commit: try commit()), HeldRef(number: 7, commit: try commit())
        )
        expectEqual(seen.name, "refs/bifrost/seen/7/\(head)")
        let pairs: [(GitCommand, GitCommand)] = [
            (.keepSeen(seen), .updateRef(held)), (.dropSeen(seen), .deleteRef(held)),
            (.seenRefs(number: 7), .heldRefs(number: 7)),
        ]
        for (command, same) in pairs {
            expectEqual(
                command.arguments,
                same.arguments.map { $0.replacing("bifrost/held/", with: "bifrost/seen/") })
            #expect(!command.needsWorkTree && !command.isRefused)
        }
        expectEqual(GitCommand.seenRefs(number: nil).arguments.last, "refs/bifrost/seen/")
        // Only a name that Bifrost makes reads back as a ref.
        expectEqual(SeenRef(name: seen.name), seen)
        for name in [held.name, seen.name + "/x", "refs/bifrost/seen/07/\(head)", "7/\(head)"] {
            #expect(SeenRef(name: name) == nil)
        }
    }

    @Test func theAncestorAndRevListFormsAreExact() throws {
        expectEqual(
            GitCommand.isAncestor(try commit(), of: try commit(other)).arguments,
            [
                "merge-base", "--is-ancestor", head, other,
            ])
        expectEqual(
            GitCommand.mergeBase(try commit(), try commit(other)).arguments,
            [
                "merge-base", "--all", head, other,
            ])
        expectEqual(
            GitCommand.commitsBetween(try commit(), try commit(other)).arguments,
            [
                "rev-list", "--ancestry-path", "--parents", "\(head)..\(other)",
            ])
        expectEqual(
            GitCommand.onlyHere([try commit()], number: 7).arguments,
            [
                "rev-list", "--ignore-missing", head, "--not", "--remotes",
                "--glob=refs/bifrost/pr/*", "--glob=refs/bifrost/base/*",
                "--glob=refs/bifrost/remote/*", "--glob=refs/bifrost/target/*",
                "--glob=refs/bifrost/approval/*", "--glob=refs/bifrost/placed/7/*", "--",
            ])
        expectEqual(
            GitCommand.unsave(id: "7-a", try commit()).arguments,
            [
                "update-ref", "--no-deref", "-d", "refs/bifrost/saved/7-a/\(head)", head,
            ])
        expectEqual(
            GitCommand.published(after: try commit(), number: 7).arguments,
            [
                "rev-list", "--ignore-missing", "--max-count=1000", "--format=%T %P", "--remotes",
                "refs/bifrost/pr/7", "refs/bifrost/remote/7", "--glob=refs/bifrost/placed/7/*",
                "--not", head, "--",
            ])
        expectEqual(
            GitCommand.place(number: 7, try commit()).arguments,
            [
                "update-ref", "--no-deref", "refs/bifrost/placed/7/\(head)", head,
            ])
    }

    // The checks of a push target read the addresses of origin from the config only, and the
    // signed push reads the entries of a commit at its literal paths.
    @Test func theRemoteAndTreeFormsAreExact() throws {
        expectEqual(
            GitCommand.remoteURLs(push: false).arguments,
            [
                "remote", "get-url", "--all", "origin",
            ])
        expectEqual(
            GitCommand.remoteURLs(push: true).arguments,
            [
                "remote", "get-url", "--push", "--all", "origin",
            ])
        expectEqual(
            GitCommand.treeEntries(try commit(), ["-a", "src/*.swift"]).arguments,
            [
                "-c", "core.precomposeunicode=true", "--literal-pathspecs",
                "ls-tree", "-r", "-z", "--full-tree", head, "--", "-a",
                "src/*.swift",
            ])
        expectEqual(
            GitCommand.treeSizes(try commit(), ["-a"]).arguments,
            [
                "--literal-pathspecs", "ls-tree", "-r", "-z", "-l", "--full-tree", head, "--", "-a",
            ])
        #expect(!GitCommand.remoteURLs(push: true).usesNetwork)
        #expect(!GitCommand.treeEntries(try commit(), []).needsWorkTree)
        #expect(!GitCommand.treeSizes(try commit(), []).needsWorkTree)
    }

    // The signed push reads the bytes of a blob as git keeps them, and the check of a fix commit
    // lists the changed paths of two commits. Neither needs a work tree. The list of the paths
    // has each submodule entry: it compares two trees, so git reads no folder of a submodule.
    @Test func theBlobAndChangedPathFormsAreExact() throws {
        expectEqual(
            GitCommand.blob(other).arguments, ["cat-file", "blob", "--end-of-options", other])
        expectEqual(
            GitCommand.changedPaths(try commit(), try commit(other)).arguments,
            [
                "diff", "--no-ext-diff", "--no-textconv", "--no-renames",
                "--ignore-submodules=none", "--name-only", "-z", head, other, "--",
            ])
        #expect(!GitCommand.blob(other).needsWorkTree && !GitCommand.blob(other).usesNetwork)
        #expect(!GitCommand.changedPaths(try commit(), try commit(other)).needsWorkTree)
    }

    @Test func theOtherFormsAreExact() throws {
        expectEqual(
            GitCommand.clone(try #require(URL(string: "https://github.com/o/r.git"))).arguments,
            [
                "-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=60", "clone", "--progress",
                "--no-checkout", "--single-branch", "--no-tags", "--filter=blob:none", "--origin",
                "origin", "--template=", "--", "https://github.com/o/r.git", ".",
            ])
        expectEqual(
            GitExpiry.allCases.map { GitCommand.neverExpire($0).arguments },
            [
                ["config", "gc.reflogExpire", "never"],
                ["config", "gc.reflogExpireUnreachable", "never"],
                ["config", "gc.worktreePruneExpire", "never"],
            ])
        expectEqual(
            GitCommand.checkout(try commit()).arguments,
            [
                "checkout", "--quiet", "--no-overwrite-ignore", "--no-recurse-submodules",
                "--detach", head, "--",
            ])
        expectEqual(
            GitCommand.resetIndex(try commit()).arguments,
            [
                "reset", "--mixed", "--quiet", "--no-recurse-submodules", head, "--",
            ])
        expectEqual(GitCommand.headTree.arguments, ["ls-tree", "-r", "-z", "--full-tree", "HEAD"])
        expectEqual(
            GitCommand.status.arguments,
            [
                "--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all",
                "--no-renames", "--ignore-submodules=all",
            ])
        expectEqual(
            GitCommand.ignored.arguments,
            [
                "ls-files", "--others", "--ignored", "--exclude-standard", "--directory",
                "--no-empty-directory", "-z",
            ])
        expectEqual(
            GitCommand.mergeTree(base: try commit(), ours: try commit(other), theirs: try commit())
                .arguments,
            [
                "merge-tree", "--write-tree", "--no-messages", "--merge-base=\(head)", other,
                head,
            ])
        expectEqual(
            GitCommand.diff(try commit(), try commit(other)).arguments,
            [
                "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--find-renames",
                "--ignore-submodules=all", "--src-prefix=a/", "--dst-prefix=b/", head, other,
                "--",
            ])
    }

    // A conflict round reads only the names of the conflicted files, each with a NUL after it,
    // and no message of git. git finds each merge base itself, as git merge does. The command
    // reads trees only, so it needs no work tree.
    @Test func theMergeTreeNamesCommandListsOnlyNames() throws {
        let command = GitCommand.mergeTreeNames(ours: try commit(other), theirs: try commit())
        expectEqual(
            command.arguments,
            [
                "merge-tree", "--write-tree", "--name-only", "-z", "--no-messages", other, head,
            ])
        let union = GitCommand.mergeTreeNames(
            ours: try commit(other), theirs: try commit(), attributes: "/tmp/union")
        expectEqual(
            union.arguments, ["-c", "core.attributesFile=/tmp/union"] + command.arguments)
        // The paths and the values, whatever other attribute comes with them.
        expectEqual(
            GitCommand.attributes("a b.md\0merge\0union\0c.md\0merge\0unspecified\0").map {
                "\($0.path)=\($0.value)"
            }, ["a b.md=union", "c.md=unspecified"])
        #expect(!command.needsWorkTree && !command.usesNetwork && !command.isRefused)
    }

    // write-tree reads the index of the worktree, so it runs only in a worktree.
    @Test func writeTreeNeedsAWorkTree() throws {
        expectEqual(GitCommand.writeTree.arguments, ["write-tree"])
        #expect(GitCommand.writeTree.needsWorkTree && !GitCommand.writeTree.usesNetwork)
        #expect(!GitPlace.clone(try pr().repo).allows(.writeTree))
        #expect(GitPlace.worktree(try pr()).allows(.writeTree))
    }

    // The diff of some paths has the flags of the full diff, and each path comes after "--" as a
    // literal path: a path like a flag or a pattern is only a path.
    @Test func aPathDiffTakesLiteralPaths() throws {
        let command = GitCommand.pathDiff(try commit(), try commit(other), ["-a", "src/*.swift"])
        expectEqual(
            command.arguments,
            [
                "--literal-pathspecs", "diff", "--no-ext-diff", "--no-textconv", "--no-color",
                "--find-renames", "--ignore-submodules=all", "--src-prefix=a/", "--dst-prefix=b/",
                head, other, "--", "-a", "src/*.swift",
            ])
        #expect(!command.needsWorkTree && !command.usesNetwork && !command.isRefused)
    }
}
