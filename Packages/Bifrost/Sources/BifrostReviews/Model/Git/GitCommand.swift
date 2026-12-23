// Each git command of Reviews, and nothing else (docs/behaviour/reviews.md, "Safety"). RepoGit
// runs only these cases, with the safe config items before them. The push has one form: a fast
// forward of one commit to one branch, with no force, no delete and no other ref. No command
// signs, and no command has the word "force": a worktree goes with worktreePrune after its folder
// goes. Each list of paths comes after "--", and each other text that is not an ID, or a ref name
// that Bifrost builds from a PR number, comes after --end-of-options, so a text can never read as
// an option. No command looks into a submodule folder, which a session can write: status and diff
// ignore the submodules, reset does not go into them, and the diff of the review window only names
// their two commits (RepoGit also refuses add and commit in a worktree with a submodule).
import Foundation

// The local ref of a held commit of PR <number>: refs/bifrost/held/<number>/<commit>. The commit
// waits there, unpushed, until the user applies it. The name is made only from the number and an
// ID, so it can never read as an option or a pattern.
package struct HeldRef: Sendable, Equatable {
    package let number: Int
    package let commit: CommitID

    package init(number: Int, commit: CommitID) {
        self.number = number
        self.commit = commit
    }

    package var name: String { Self.prefix(number) + commit.hex }

    // The start of every held ref name of one PR. It ends in "/", so no ref of PR 70 starts with
    // the prefix of PR 7.
    package static func prefix(_ number: Int) -> String { "refs/bifrost/held/\(number)/" }
}

// The local ref of a commit that you reviewed on PR <number>: refs/bifrost/seen/<number>/<commit>.
// It keeps the commit, and with it every merge base of then, when the PR or its target is
// rewritten. The name has the same rules as HeldRef.
package struct SeenRef: Sendable, Equatable {
    package let number: Int
    package let commit: CommitID

    package init(number: Int, commit: CommitID) {
        self.number = number
        self.commit = commit
    }

    package var name: String { Self.prefix(number) + commit.hex }

    // The ref with the name, or nil for another name.
    package init?(name: some StringProtocol) {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, let number = Int(parts[3]), let commit = CommitID(String(parts[4]))
        else { return nil }
        self.init(number: number, commit: commit)
        guard self.name == name else { return nil }
    }

    // The start of every such name, or of those of one PR.
    package static func prefix(_ number: Int? = nil) -> String {
        "refs/bifrost/seen/" + (number.map { "\($0)/" } ?? "")
    }
}

// The target of a push: one commit to one branch of origin.
package struct GitPush: Sendable, Equatable {
    package let commit: CommitID
    package let branch: BranchName

    package init(commit: CommitID, branch: BranchName) {
        self.commit = commit
        self.branch = branch
    }
}

package enum GitCommand: Sendable, Equatable {
    // A clone into the folder of the run, with no checkout and no blobs (a partial clone).
    case clone(URL)
    // One refspec from origin, with no tags.
    case fetch(refspec: String)
    // A detached worktree at the commit.
    case worktreeAdd(URL, CommitID)
    case worktreePrune
    case resetHard(CommitID)
    // HEAD and the index go to the commit, and the files of the work tree stay as they are: the
    // files of a commit that did not reach GitHub become changes again (RepoStore.uncommit).
    case resetIndex(CommitID)
    // Remove each file that git does not track, also the ignored files and the nested clones.
    case clean
    // Put these paths of the worktree back as they are in the commit, index and files. A path is
    // a literal path, never a pattern, and each must be in the commit.
    case checkoutPaths(CommitID, [String])
    // Each change of the worktree, also each new file, one entry for each path. The ignored files
    // are not listed: git add refuses them, and an ignored folder can hold very many files. The
    // submodules are not looked at: git would run the status of a submodule in its folder, with
    // the config and the filters of that folder.
    case status
    // Add these paths to the index. A path is a literal path, never a pattern.
    case add([String])
    // The same add for a held commit, so the paths follow the held rule of CommitFileRule: a
    // workflow or an action can go in, and nothing else that a fix refuses.
    case addHeld([String])
    // Commit the index with the message, with the identity of the user. It never signs.
    case commit(message: String)
    // The tree of a merge of ours and theirs, with no worktree and no hook.
    case mergeTree(base: CommitID, ours: CommitID, theirs: CommitID)
    // A merge of ours and theirs, with only the path of each file that has a conflict after the
    // tree, each with a NUL after it (MergeTreeOutput). Exit code 1 means a conflict. git finds
    // each merge base itself, as git merge does, so a history with more than one merge base
    // (a criss-cross history) merges as it does on GitHub.
    case mergeTreeNames(ours: CommitID, theirs: CommitID)
    // The tree of the index, as an object of the clone.
    case writeTree
    // What the commit did since the old base, put on the new one: a tree, and the paths that
    // conflict.
    case replay(CommitID, from: CommitID, onto: CommitID)
    // A commit of a tree with these parents. It never signs.
    case commitTree(tree: String, parents: [CommitID], message: String)
    // The commit ID of a revision, for example refs/bifrost/pr/7^{commit}.
    case revParse(String)
    // The raw form of a commit: its tree, its parents and its message.
    case catFile(String)
    // The bytes of a blob as git keeps them: no filter, no change of the line ends and no other
    // attribute. RepoGit keeps the bytes of its stdout (ExecResult.stdoutBytes).
    case blob(String)
    // Each value of a config key, for example remote.origin.url.
    case configGetAll(String)
    // Each address of origin that git fetches from, or pushes to with push, after the insteadOf
    // and pushInsteadOf rules of the config. git reads only the config: nothing reaches origin.
    case remoteURLs(push: Bool)
    // The mode, the object and the stage of each path in the index. An empty list gives each
    // entry of the index.
    case lsFilesStage([String])
    // The mode, the type, the object and the path of each entry of the tree of HEAD, at each depth.
    case headTree
    // The mode, the type, the object and the path of each entry of the tree of a commit at the
    // paths, at each depth. A path is a literal path, never a pattern.
    case treeEntries(CommitID, [String])
    // The same entries with the size of each blob. git reads each blob for its size, so the
    // blobs must be in the clone (the files of a fix commit).
    case treeSizes(CommitID, [String])
    // The value of the filter attribute of each path.
    case checkAttrFilter([String])
    // The blob ID of the bytes of a file of the worktree, with no filter.
    case hashObject(String)
    // The diff from the first commit to the second one, with fixed prefixes.
    case diff(CommitID, CommitID)
    // The same diff of only these paths. A path is a literal path, never a pattern.
    case pathDiff(CommitID, CommitID, [String])
    // The patch of a merge against both of its parents. "++" starts a line that neither had.
    case mergeDiff(CommitID)
    // The path of each entry that changed from the first commit to the second one, with no
    // rename (a rename gives both paths) and with each submodule entry.
    case changedPaths(CommitID, CommitID)
    // The diff of the review window (docs/behaviour/review-diff.md): what differs between two
    // commits or trees, as modes, blob IDs and paths, with renames and submodules. Only a rename
    // that isn't exact needs the contents of files.
    case fileList(from: String, to: String, renames: Bool)
    // The patch of the same two, in the same order. With paths it's only theirs, with no renames.
    case patch(from: String, to: String, [String])
    // The same patch of two blobs.
    case blobPatch(String, String)
    // The size of a blob in bytes.
    case blobSize(String)
    // The lines of these files of a commit or tree that hold one of the texts, whatever the case.
    // A file that git takes for binary has none.
    case find([String], in: String, [String])
    // Whether .gitattributes in a commit says these files are generated.
    case generatedMarks(in: String, [String])
    case push(GitPush)
    // True (exit 0) when the first commit is an ancestor of the second one, or the same commit.
    case isAncestor(CommitID, of: CommitID)
    // Prints the ID when the clone has the commit. It never downloads one that's missing, as every
    // other command does in a partial clone.
    case isHere(CommitID)
    // Every best common ancestor of two commits. The first is the start of the full diff of a PR.
    case mergeBase(CommitID, CommitID)
    // The commits after the first that lead to the second, each with its parents, for the lookup
    // of the commit that GitHub made for a signed fix.
    case commitsBetween(CommitID, CommitID)
    // One commit of HEAD that is not on GitHub: a commit that neither a remote ref nor the head of
    // the PR that Bifrost fetched (refs/bifrost/pr/<number>) holds. No output means that GitHub
    // has every commit of HEAD. A missing ref makes the command fail.
    case unpublished(number: Int)
    // Point a held ref at its commit. --no-deref writes the ref itself, never a ref that a
    // symbolic ref names.
    case updateRef(HeldRef)
    // Drop a held ref, and only while it still names its commit, so a ref that moved stays.
    case deleteRef(HeldRef)
    // The object and the name of each held ref of PR <number>, one ref on each line.
    case heldRefs(number: Int)
    // The same three for the commits you reviewed.
    case keepSeen(SeenRef)
    case dropSeen(SeenRef)
    // Of one PR, or of all of them.
    case seenRefs(number: Int?)

    // The argv after the config items of RepoGit.
    package var arguments: [String] {
        switch self {
        case .clone(let url):
            [
                "clone", "--quiet", "--no-checkout", "--filter=blob:none", "--origin", "origin",
                "--template=", "--", url.absoluteString, ".",
            ]
        case .fetch(let refspec):
            ["fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--", "origin", refspec]
        case .worktreeAdd(let folder, let commit):
            ["worktree", "add", "--quiet", "--detach", "--", folder.plainPath, commit.hex]
        case .worktreePrune: ["worktree", "prune"]
        // "--" ends the revisions, so a file named as the commit never makes it ambiguous.
        case .resetHard(let commit):
            ["reset", "--hard", "--quiet", "--no-recurse-submodules", commit.hex, "--"]
        case .resetIndex(let commit):
            ["reset", "--mixed", "--quiet", "--no-recurse-submodules", commit.hex, "--"]
        case .clean: ["clean", "-ffdx", "--quiet"]
        case .checkoutPaths(let commit, let paths):
            ["--literal-pathspecs", "checkout", "--quiet", commit.hex, "--"] + paths
        case .status:
            [
                "--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all",
                "--no-renames", "--ignore-submodules=all",
            ]
        case .add(let paths), .addHeld(let paths):
            ["--literal-pathspecs", "add", "-A", "--"] + paths
        case .commit(let message):
            [
                "commit", "--quiet", "--no-gpg-sign", "--no-verify", "--cleanup=whitespace", "-m",
                message,
            ]
        case .mergeTree(let base, let ours, let theirs):
            [
                "merge-tree", "--write-tree", "--no-messages", "--merge-base=\(base.hex)", ours.hex,
                theirs.hex,
            ]
        case .mergeTreeNames(let ours, let theirs):
            [
                "merge-tree", "--write-tree", "--name-only", "-z", "--no-messages", ours.hex,
                theirs.hex,
            ]
        case .replay(let commit, let old, let new):
            Self.pins
                + [
                    // A folder the target renamed doesn't take the author's new files along. The
                    // rest is git's own default, as a config of the user could run a program.
                    "-c", "merge.directoryRenames=false", "-c", "merge.renames=true",
                    "-c", "merge.renameLimit=7000", "-c", "merge.default=text",
                    "-c", "merge.renormalize=false", "-c", "diff.algorithm=histogram",
                    "merge-tree", "--write-tree", "--name-only", "-z", "--no-messages",
                    "--merge-base=\(old.hex)", new.hex, commit.hex,
                ]
        case .writeTree: ["write-tree"]
        case .commitTree(let tree, let parents, let message):
            ["commit-tree", "--no-gpg-sign"] + parents.flatMap { ["-p", $0.hex] }
                + ["-m", message, tree]
        case .revParse(let revision):
            ["rev-parse", "--verify", "--quiet", "--end-of-options", revision]
        case .catFile(let object): ["cat-file", "commit", "--end-of-options", object]
        case .blob(let object): ["cat-file", "blob", "--end-of-options", object]
        case .configGetAll(let key): ["config", "--get-all", "--end-of-options", key]
        case .remoteURLs(let push):
            ["remote", "get-url"] + (push ? ["--push"] : []) + ["--all", "origin"]
        case .lsFilesStage(let paths):
            ["--literal-pathspecs", "ls-files", "--stage", "-z", "--"] + paths
        case .headTree: ["ls-tree", "-r", "-z", "--full-tree", "HEAD"]
        case .treeEntries(let commit, let paths):
            Self.ownPaths
                + ["--literal-pathspecs", "ls-tree", "-r", "-z", "--full-tree", commit.hex, "--"]
                + paths
        case .treeSizes(let commit, let paths):
            ["--literal-pathspecs", "ls-tree", "-r", "-z", "-l", "--full-tree", commit.hex, "--"]
                + paths
        case .checkAttrFilter(let paths):
            ["--literal-pathspecs", "check-attr", "-z", "filter", "--"] + paths
        case .hashObject(let path): ["hash-object", "--no-filters", "--", path]
        case .diff(let from, let to):
            [
                "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--find-renames",
                "--ignore-submodules=all", "--src-prefix=a/", "--dst-prefix=b/", from.hex, to.hex,
                "--",
            ]
        // The flags of diff end with "--", so the paths come after it.
        case .pathDiff(let from, let to, let paths):
            ["--literal-pathspecs"] + Self.diff(from, to).arguments + paths
        case .mergeDiff(let merge):
            [
                "-c", "core.quotePath=false", "diff-tree", "--no-commit-id", "--cc", "-p",
                "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames",
                "--ignore-submodules=all", merge.hex, "--",
            ]
        case .changedPaths(let from, let to):
            [
                "diff", "--no-ext-diff", "--no-textconv", "--no-renames",
                "--ignore-submodules=none", "--name-only", "-z", from.hex, to.hex, "--",
            ]
        case .fileList(let from, let to, let renames):
            Self.reviewDiff + ["--raw", "-z", "--no-abbrev"]
                + (renames ? Self.renames : ["--no-renames"]) + [from, to, "--"]
        case .patch(let from, let to, let paths):
            Self.reviewDiff + Self.patch + (paths.isEmpty ? Self.renames : ["--no-renames"])
                + [from, to, "--"] + paths
        case .blobPatch(let old, let new): Self.reviewDiff + Self.patch + [old, new, "--"]
        case .blobSize(let blob): ["cat-file", "-s", "--end-of-options", blob]
        case .find(let texts, let tree, let paths):
            Self.pins
                + [
                    "--literal-pathspecs", "grep", "-z", "--line-number", "--no-column",
                    "--no-color", "--full-name", "-I", "--no-textconv", "--ignore-case",
                    "--fixed-strings",
                ] + texts.flatMap { ["-e", $0] } + [tree, "--"] + paths
        case .generatedMarks(let commit, let paths):
            Self.pins
                + [
                    "--literal-pathspecs", "check-attr", "-z", "--source=\(commit)",
                    "linguist-generated", "--",
                ] + paths
        case .push(let target):
            [
                "-c", "push.gpgSign=false", "push", "--porcelain", "--no-follow-tags",
                "--recurse-submodules=no", "origin",
                "\(target.commit.hex):refs/heads/\(target.branch.text)",
            ]
        case .isAncestor(let commit, let descendant):
            ["merge-base", "--is-ancestor", commit.hex, descendant.hex]
        case .isHere(let commit):
            ["rev-list", "--missing=print", "--no-walk", "--end-of-options", commit.hex]
        case .mergeBase(let first, let second): ["merge-base", "--all", first.hex, second.hex]
        case .commitsBetween(let from, let to):
            ["rev-list", "--ancestry-path", "--parents", "\(from.hex)..\(to.hex)"]
        case .unpublished(let number):
            [
                "rev-list", "--max-count=1", "HEAD", "--not", "--remotes",
                "refs/bifrost/pr/\(number)", "--",
            ]
        case .updateRef(let ref): ["update-ref", "--no-deref", ref.name, ref.commit.hex]
        case .deleteRef(let ref): ["update-ref", "--no-deref", "-d", ref.name, ref.commit.hex]
        case .heldRefs(let number):
            ["for-each-ref", "--format=%(objectname) %(refname)", HeldRef.prefix(number)]
        case .keepSeen(let ref): ["update-ref", "--no-deref", ref.name, ref.commit.hex]
        case .dropSeen(let ref): ["update-ref", "--no-deref", "-d", ref.name, ref.commit.hex]
        case .seenRefs(let number):
            ["for-each-ref", "--format=%(objectname) %(refname)", SeenRef.prefix(number)]
        }
    }

    // The start of each diff of the review window. It pins what a git config of the user could
    // change, as GitHub takes a comment only on the lines of an ordinary diff with three lines
    // around each change.
    private static let reviewDiff =
        pins + [
            "--literal-pathspecs", "diff", "--no-ext-diff", "--no-textconv", "--no-color",
            "--diff-algorithm=myers", "--indent-heuristic", "--full-index",
            "--ignore-submodules=none", "--submodule=short", "--src-prefix=a/", "--dst-prefix=b/",
            "-O/dev/null",
        ]
    // Asking for lines around a change asks for the patch too, so the list doesn't.
    private static let patch = ["--patch", "--unified=3", "--inter-hunk-context=0"]
    private static let renames = ["--find-renames", "-l1000"]
    // Attributes and a low limit of the user can call an ordinary file binary.
    private static let pins = [
        "-c", "core.attributesFile=/dev/null", "-c", "attr.tree=",
        "-c", "core.bigFileThreshold=512m",
    ] + ownPaths
    // macOS takes the accents apart in every word it hands to a program. This has git put them
    // together again, as nearly every path and text has them.
    private static let ownPaths = ["-c", "core.precomposeunicode=true"]

    // True for the commands that read or change the files of a work tree. They run only in a
    // worktree (GitPlace.worktree).
    package var needsWorkTree: Bool {
        switch self {
        case .resetHard, .resetIndex, .clean, .checkoutPaths, .status, .add, .addHeld, .commit,
            .writeTree, .lsFilesStage, .headTree, .checkAttrFilter, .hashObject:
            true
        default: false
        }
    }

    // True for the commands that always reach origin. In a partial clone, the other commands can
    // also download a file from origin, so RepoGit gives the network items to each command.
    package var usesNetwork: Bool {
        switch self {
        case .clone, .fetch, .push: true
        default: false
        }
    }

    // A command that RepoGit never runs: a diff or a search of something that is not an object ID,
    // a search with no text, with a line break in one (git takes each line as a text of its own)
    // or with no path (it searches every file), git add with no path (it adds each change of the
    // worktree), git add of a path that CommitFileRule refuses for that kind of commit, a checkout
    // of no path (it would move HEAD to the commit), and commit-tree of a tree that is not an
    // object ID (a text that starts with "-" would read as an option).
    package var isRefused: Bool {
        switch self {
        case .add(let paths):
            paths.isEmpty || paths.contains { CommitFileRule.pathRefusal($0) != nil }
        case .addHeld(let paths):
            paths.isEmpty || paths.contains { CommitFileRule.pathRefusal($0, for: .held) != nil }
        case .checkoutPaths(_, let paths): paths.isEmpty
        case .commitTree(let tree, _, _): !CommitID.isObjectID(tree)
        case .fileList(let one, let other, _), .patch(let one, let other, _),
            .blobPatch(let one, let other):
            !CommitID.isObjectID(one) || !CommitID.isObjectID(other)
        case .blobSize(let id): !CommitID.isObjectID(id)
        case .find(let texts, let tree, let paths):
            !CommitID.isObjectID(tree) || texts.isEmpty || paths.isEmpty
                || texts.contains { $0.isEmpty || $0.utf8.contains { $0 == 0 || $0 == 10 } }
        case .generatedMarks(let commit, _): !CommitID.isObjectID(commit)
        default: false
        }
    }
}
