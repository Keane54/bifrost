import BifrostFoundation
import Foundation

// Reads the user's commits from the repositories they picked (docs/behaviour/daily-update.md,
// "Repositories"). It only looks: it never fetches, downloads or writes, and no hook or file
// monitor of the repository runs. A repository that isn't picked never gets a git.
package struct WorkGit: Sendable {
    // On top of SafeGit. No transport is allowed, so a partial clone can't fetch a missing file, on
    // a git too old for GIT_NO_LAZY_FETCH as well. No signature is checked, as that starts gpg.
    static let config = SafeGit.config + [
        "--no-pager", "--no-optional-locks", "-c", "core.quotePath=false", "-c",
        "protocol.allow=never", "-c", "log.showSignature=false", "-c", "credential.helper=", "-c",
        "core.askPass=",
    ]
    static let timeout = Duration.seconds(20)
    static let maxCommits = 5000
    // The patches of more commits than this aren't read. The rest go by the time they were written.
    // A day that's read again after a failed read makes the period longer, and a commit that was
    // told by its patch has to be known by it then too.
    static let maxPatches = 1000
    static let patchesAtOnce = 200
    static let outputLimit = 32 * 1_048_576

    private let path: String
    private let environment: [String: String]
    private let runner: any CommandRunner
    private let skipRoots: SkipRoots

    // path is the git program, a path or a name on the PATH of the env.
    package init(
        path: String = "git", environment: [String: String], skipRoots: SkipRoots,
        runner: any CommandRunner
    ) {
        self.path = path
        self.environment = SafeGit.environment(
            from: environment,
            adding: ["GIT_NO_LAZY_FETCH": "1", "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"])
        self.skipRoots = skipRoots
        self.runner = runner
    }

    // The top folder of the repository or worktree that holds the folder, or nil when it's in none.
    @concurrent package func root(of folder: String) async -> String? {
        guard !(await skipRoots.contains(folder, realPath: RealPath.of)),
            let root = await text(["rev-parse", "--show-toplevel"], in: folder)?.trimmed(),
            !root.isEmpty
        else { return nil }
        return RealPath.of(root) ?? root
    }

    // The work in the repository since the time, or nil when git can't read it. emails are the
    // user's other addresses.
    @concurrent package func read(
        _ repo: DailyRepo, since: Date, emails: [String]
    ) async -> RepoWork? {
        // Bifrost's own copies of other people's pull requests aren't the user's repositories.
        if await skipRoots.contains(repo.path, realPath: RealPath.of) { return nil }
        guard
            let folder = await text(
                ["rev-parse", "--path-format=absolute", "--git-common-dir"], in: repo.path)
        else { return nil }
        var work = RepoWork(path: repo.path, gitFolder: folder.trimmed(), area: repo.area)
        work.gitHub = await gitHub(await text(Self.remotes, in: repo.path) ?? "")
        guard
            let refText = await text(
                ["for-each-ref", GitRef.format, "refs/heads", "refs/remotes"], in: repo.path)
        else { return nil }
        let refs = GitRef.parse(refText)
        work.branches = Array(Set(refs.map(\.branch)))
        let treeText = await text(["worktree", "list", "--porcelain", "-z"], in: repo.path)
        let trees = GitWorktree.parse(treeText ?? "")
        // A worktree on no branch holds commits that no branch has.
        let detached = trees.filter { $0.branch == nil }.compactMap(\.hash)
            .filter { !$0.allSatisfy { $0 == "0" } }
        // A repository with no commit yet has nothing to log.
        if !refs.isEmpty || !detached.isEmpty {
            let own = await text(["config", "--get", "user.email"], in: repo.path)
            let mine = Set((emails + [own ?? ""]).map { $0.trimmed().lowercased() })
                .subtracting([""])
            let start = "--since=\(Int(since.timeIntervalSince1970.rounded(.down)))"
            guard
                let logText = await text(
                    [
                        "log", "-z", "--branches", "--remotes", start,
                        "--max-count=\(Self.maxCommits)", LogCommit.format,
                    ] + detached + ["--"], in: repo.path)
            else { return nil }
            let log = LogCommit.parse(logText)
            work.commits = GitWork.commits(log, refs: refs, detached: detached, mine: mine)
            let patches = await patches(of: work.commits.map(\.hash), in: repo.path)
            for index in work.commits.indices {
                if let patch = patches[work.commits[index].hash] {
                    work.commits[index].patch = patch
                }
            }
        }
        return work
    }

    // True when a remote of the repository in the folder is on GitHub, or nil when git can't read
    // them.
    @concurrent package func isOnGitHub(_ folder: String) async -> Bool? {
        guard !(await skipRoots.contains(folder, realPath: RealPath.of)),
            let remotes = await text(Self.remotes, in: folder)
        else { return nil }
        return await gitHub(remotes) != nil
    }

    // This gives the addresses as git uses them, after any insteadOf of the user's.
    private static let remotes = ["remote", "-v"]

    // The name on GitHub of a repository with these remotes.
    private func gitHub(_ remotes: String) async -> String? {
        let remotes = GitRemote.parse(remotes)
        return GitWork.gitHub(remotes, hosts: await hosts(behind: remotes))
    }

    // The real host of each name that can be from the user's SSH config, as with one name for each
    // of two accounts. ssh prints its settings for it and connects to nothing.
    private func hosts(behind remotes: [GitRemote]) async -> [String: String] {
        var hosts: [String: String] = [:]
        for name in Set(remotes.compactMap(\.alias)) {
            let result = await runner.run(
                Command(
                    "/usr/bin/ssh", ["-G", "--", name], directory: "/", environment: environment,
                    timeout: .seconds(5), waitsForEnd: true, priority: .utility))
            guard result.succeeded else { continue }
            hosts[name] = result.stdout.split(separator: "\n")
                .first { $0.hasPrefix("hostname ") }.map { String($0.dropFirst(9)).trimmed() }
        }
        return hosts
    }

    private func patches(of commits: [String], in folder: String) async -> [String: String] {
        var patches: [String: String] = [:]
        let commits = Array(commits.prefix(Self.maxPatches))
        for start in stride(from: 0, to: commits.count, by: Self.patchesAtOnce) {
            let part = commits[start..<min(commits.count, start + Self.patchesAtOnce)]
            patches.merge(await readPatches(of: part, in: folder)) { first, _ in first }
        }
        return patches
    }

    // The patch of each commit goes from one git to the other and nowhere else.
    private func readPatches(
        of commits: ArraySlice<String>, in folder: String
    ) async -> [String: String] {
        let list = commits.joined(separator: "\n") + "\n"
        let diffs = await run(
            ["diff-tree", "--stdin", "--root", "-p", "-r", "--no-ext-diff", "--no-textconv"],
            in: folder, input: Data(list.utf8), keepsBytes: true)
        guard diffs.succeeded, let bytes = diffs.stdoutBytes else { return [:] }
        let ids = await run(["patch-id", "--stable"], in: folder, input: bytes)
        return ids.succeeded ? GitWork.patches(ids.stdout) : [:]
    }

    // The output of a git that ended well.
    private func text(_ arguments: [String], in folder: String) async -> String? {
        let result = await run(arguments, in: folder)
        return result.succeeded ? result.stdout : nil
    }

    private func run(
        _ arguments: [String], in folder: String, input: Data? = nil, keepsBytes: Bool = false
    ) async -> ExecResult {
        await runner.run(
            Command(
                path, Self.config + ["-C", folder] + arguments, directory: "/",
                environment: environment, timeout: Self.timeout, outputLimit: Self.outputLimit,
                input: input, waitsForEnd: true, keepsStdoutBytes: keepsBytes,
                priority: .utility))
    }
}
