import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// A repository in a temporary folder, made with the real git and no config of the user. The times
// are given, so a test can put a commit on any day.
struct ThrowawayRepo {
    static let me = "me@example.com"
    static let environment = [
        "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
        "HOME": "/nonexistent-bifrost-test",
    ]

    let home: TemporaryFolder
    let path: String

    init(_ name: String = "shop", in home: TemporaryFolder) throws {
        self.home = home
        // git prints the real path of a worktree, and the temporary folder is behind a link.
        try FileManager.default.createDirectory(
            atPath: home.appending(name), withIntermediateDirectories: true)
        path = try #require(RealPath.of(home.appending(name)))
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", Self.me)
        try git("config", "user.name", "Me")
    }

    @discardableResult
    func git(
        _ arguments: String..., at time: Date = wednesday(9, 0), email: String = Self.me,
        in folder: String? = nil
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: testGit)
        process.arguments = arguments
        process.currentDirectoryURL = URL(filePath: folder ?? path)
        let stamp = "\(Int(time.timeIntervalSince1970)) +0000"
        var env = Self.environment
        env["GIT_COMMITTER_DATE"] = stamp
        // A rebase and an amend keep the time and the author of the commit they copy.
        if arguments.first == "commit", !arguments.contains("--amend") {
            env["GIT_AUTHOR_DATE"] = stamp
            env["GIT_AUTHOR_EMAIL"] = email
        }
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        try #require(process.terminationStatus == 0, "git \(arguments): \(text)")
        return text.trimmed()
    }

    // Write a file and commit it, and give the commit.
    @discardableResult
    func commit(
        _ subject: String, file: String = "a.txt", text: String? = nil, at time: Date,
        email: String = Self.me, in folder: String? = nil
    ) throws -> String {
        try Data("\(text ?? subject)\n".utf8).write(
            to: URL(filePath: folder ?? path).appending(path: file))
        try git("add", "-A", in: folder)
        try git("commit", "-q", "-m", subject, at: time, email: email, in: folder)
        return try git("rev-parse", "HEAD", in: folder)
    }

    // What the remote's branches look like from here, with no remote to reach.
    func remote(_ branch: String, at commit: String) throws {
        try git("update-ref", "refs/remotes/origin/\(branch)", commit)
    }

    func read(since: Date, emails: [String] = []) async throws -> RepoWork {
        let git = WorkGit(
            path: testGit, environment: Self.environment, skipRoots: SkipRoots([]),
            runner: ProcessRunner())
        return try #require(
            await git.read(DailyRepo(path: path), since: since, emails: emails))
    }
}

func withRepo(_ body: (ThrowawayRepo) async throws -> Void) async throws {
    let home = try TemporaryFolder()
    defer { home.remove() }
    try await body(try ThrowawayRepo(in: home))
}

// The days around the Wednesday of the other tests.
func day(_ back: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar().date(byAdding: .day, value: -back, to: wednesday(hour, minute)) ?? .distantPast
}
