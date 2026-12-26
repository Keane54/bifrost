import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A made-up repository, and Bifrost's own clone of it: partial and with nothing checked out, as
// RepoGit makes it. The real git runs in a temporary folder with no config of the user, unless a
// test gives one. Every command goes through the filter of Bifrost Inside too, so when reading
// comes to need one that build refuses, a test says so.
struct DiffRepo {
    let folder: TemporaryFolder
    let work: String
    let name: RepoName
    let key: PRKey
    let git: RepoGit
    let env: [String: String]
    private let clone: URL

    // config: the user's own git config. runner: for a test that makes git's output too long.
    init(config: String = "", runner: any CommandRunner = ProcessRunner()) async throws {
        folder = try TemporaryFolder()
        let root = folder.realPath
        work = root + "/work"
        name = try #require(RepoName("owner-a/repo-a"))
        key = try #require(PRKey(repo: name, number: 7))
        let global = root + "/gitconfig"
        try "[include]\n    path = \(testGitConfig)\n\(config)".write(
            toFile: global, atomically: false, encoding: .utf8)
        env = [
            "PATH": "/usr/bin:/bin", "HOME": root, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": testGitConfig,
        ]
        let layout = ReviewsLayout(
            folder: URL(filePath: root + "/reviews", directoryHint: .isDirectory))
        clone = layout.clone(name)
        git = RepoGit(
            path: testGit, environment: env.merging(["GIT_CONFIG_GLOBAL": global]) { $1 },
            layout: layout, localRemotesForTestHome: true,
            runner: ReadOnlyRunner(
                runner, in: layout.folder,
                testHome: RepoGit.testHomeConfig(nil, localRemotes: true),
                refused: { command, _ in
                    Issue.record("Bifrost Inside refuses this: \(command.arguments)")
                }))
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try await run(["init", "-q", "-b", "main"])
        try await run(["config", "uploadpack.allowFilter", "true"])
        try await run(["config", "uploadpack.allowAnySHA1InWant", "true"])
    }

    var reader: CloneReader { CloneReader(git: git, repo: name) }

    // The output of plain git in the made-up repository. fails: an exit code of 1 is an answer too.
    @discardableResult
    func run(_ args: [String], fails: Bool = false, input: Data? = nil) async throws
        -> String
    {
        let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
        let result = await ProcessRunner().run(
            Command(
                testGit, identity + ["-C", work] + args, environment: env, timeout: .seconds(30),
                outputLimit: 32 * 1_048_576, input: input))
        let ok = result.succeeded || fails && result.end == .exited(1)
        try #require(ok, "git \(args.joined(separator: " ")): \(result.stderr)")
        return result.stdout
    }

    func write(_ path: String, _ data: Data) throws {
        let file = work + "/" + path
        try FileManager.default.createDirectory(
            atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(filePath: file))
    }

    func write(_ path: String, _ text: String) throws { try write(path, Data(text.utf8)) }

    func remove(_ path: String) throws {
        try FileManager.default.removeItem(atPath: work + "/" + path)
    }

    // Everything as it is now, on the branch that's checked out. submodules: path to commit.
    func commit(submodules: [String: String] = [:]) async throws -> CommitID {
        try await run(["add", "-A"])
        for (path, commit) in submodules {
            try await run(["update-index", "--add", "--cacheinfo", "160000,\(commit),\(path)"])
        }
        try await run(["commit", "-q", "--allow-empty", "-m", "next"])
        return try #require(CommitID(try await run(["rev-parse", "HEAD"]).trimmed()))
    }

    // Bifrost's clone gets every branch as it is now, or the refs of the refspec.
    func fetch(_ refspec: String = "+refs/heads/*:refs/remotes/origin/*") async throws {
        if !FileManager.default.fileExists(atPath: clone.path(percentEncoded: false)) {
            try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
            let cloned = await git.run(.clone(URL(filePath: work)), in: .newClone(clone))
            try #require(cloned.succeeded, "\(cloned.stderr)")
        }
        let fetched = await git.run(.fetch(refspec: refspec), in: .clone(name))
        try #require(fetched.succeeded, "\(fetched.stderr)")
    }

    func pr(_ head: CommitID, _ tip: CommitID, merged: PRNow.Merged = .no) throws -> PRNow {
        PRNow(key: key, head: head, target: "main", tip: tip, merged: merged)
    }

    func all(_ head: CommitID, _ tip: CommitID) async throws -> Comparison {
        try await reader.compare(try pr(head, tip), .all, saved: SavedReview())
    }

    // The hunks of plain git's own diff of two blobs, each with a bare "@@" in the place of its
    // numbers. nil: the file isn't there.
    func plainDiff(_ old: String?, _ new: String?) async throws -> String {
        let empty = try await run(["hash-object", "-w", "-t", "blob", "/dev/null"]).trimmed()
        let text = try await run(["diff", old ?? empty, new ?? empty])
        guard let start = text.utf8.firstRange(of: "\n@@ ".utf8) else { return "" }
        let lines = text.utf8[start.upperBound...]
            .split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        // The first one is the rest of a line of numbers.
        return "@@\n"
            + lines.dropFirst().map { $0.hasPrefix("@@ ") ? "@@" : $0 }.joined(separator: "\n")
    }
}

// A runner of real commands that takes less output than the app does, for the commands that have
// the argument.
struct ShortOutput: CommandRunner {
    let argument: String
    let limit: Int

    func run(_ command: Command) async -> ExecResult {
        var command = command
        if command.arguments.contains(argument) { command.outputLimit = limit }
        return await ProcessRunner().run(command)
    }
}

// A runner of real commands where some of them take too long.
struct SlowOutput: CommandRunner {
    let isSlow: @Sendable ([String]) -> Bool

    func run(_ command: Command) async -> ExecResult {
        isSlow(command.arguments)
            ? ExecResult(.timedOut) : await ProcessRunner().run(command)
    }
}

extension FileDiff {
    // The rows as git writes them, with a bare "@@" where a hunk begins.
    var asPatch: String {
        var text = ""
        var inHunk = false
        for row in rows(.unified) {
            guard case .line(let old, let new, let changed) = row else {
                inHunk = false
                continue
            }
            if !inHunk { text += "@@\n" }
            inHunk = true
            let (side, number): (DiffSide, Int) =
                new.map { (.right, $0) } ?? (.left, old ?? 0)
            text += (changed ? (side == .right ? "+" : "-") : " ") + line(number, side)
            let ending = ending(number, side)
            text += ending.isEmpty ? "\n\\ No newline at end of file\n" : ending
        }
        return text
    }

    // The lines of each stretch of rows between two gaps, as GitHub's hunks have them.
    var asHunks: [Hunk] {
        var hunks: [Hunk] = []
        for part in rows(.unified).split(whereSeparator: {
            if case .gap = $0 { true } else { false }
        }) {
            var (old, new): ([Int], [Int]) = ([], [])
            for case .line(let left, let right, _) in part {
                old += [left].compactMap { $0 }
                new += [right].compactMap { $0 }
            }
            func range(_ lines: [Int]) -> ClosedRange<Int>? {
                lines.first.flatMap { first in lines.last.map { first...$0 } }
            }
            hunks.append(Hunk(left: range(old), right: range(new)))
        }
        return hunks
    }
}

// The same numbers for the same seed, so a run that fails can be made again.
struct SeededNumbers: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
