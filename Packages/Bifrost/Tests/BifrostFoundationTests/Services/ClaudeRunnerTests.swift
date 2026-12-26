import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

private let ok = ExecResult(.exited(0))

// A runner that waits until the task is cancelled, or 10 s. It tells if the task was cancelled.
private struct CancelProbe: CommandRunner {
    func run(_ command: Command) async -> ExecResult {
        try? await Task.sleep(for: .seconds(10))
        return Task.isCancelled ? ExecResult(.cancelled) : ok
    }
}

// The runs of claude: the program, the env, the time limit and the output.

@Suite("running Claude", .testTimeLimit, .tags(.realProcess))
struct ClaudeRunnerTests {
    @Test("the Claude run uses the base environment without the removed variables")
    func childEnvironment() async {
        let runner = FakeRunner(ok)
        let env = ["CLAUDECODE": "1", "PATH": "/login"]
        _ = await ClaudeRunner(path: "/c", baseEnvironment: env, runner: runner).run(["--version"])
        expectEqual(runner.commands.first?.environment, ["PATH": "/login"])
    }

    // A print run never reads the files that an @path in its prompt names, however its flag is
    // written and wherever it stands. Every other command
    // keeps the env as it is, since it can start the background service that hands its env to the
    // user's own sessions. So a value of the user's stays there, and a print run doesn't get it.
    @Test func onlyAPrintRunTurnsFileMentionsOff() async {
        let runner = FakeRunner(ok)
        let claude = ClaudeRunner(
            path: "/c",
            baseEnvironment: ["PATH": "/login", "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "0"],
            runner: runner)
        _ = await claude.run(["-p", "--output-format", "json", "Hello"])
        for arguments in [["--print", "Hello"], ["--model", "haiku", "-p", "Hello"]] {
            _ = await claude.run(arguments)
        }
        _ = await claude.run(["-p"], extraEnvironment: ["CLAUDE_CODE_OTHER": "1"])
        let others = [
            ["agents", "--json"], ["--bg", "--name", "x", "-p"], ["attach", "abcd1234"],
            ["plugin", "list", "--json"], ["--version"], [],
        ]
        for arguments in others { _ = await claude.run(arguments) }
        let off = ["PATH": "/login", "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "1"]
        expectEqual(
            runner.commands.map(\.environment),
            [off, off, off, off.merging(["CLAUDE_CODE_OTHER": "1"]) { $1 }]
                + others.map { _ in ["PATH": "/login", "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "0"] })
    }

    @Test
    func argumentsAndFolder() async {
        let runner = FakeRunner(ok)
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: runner)
        _ = await claude.run(["agents", "--json"], directory: "/tmp")
        let command = runner.commands.first
        #expect(
            command?.executable == "/bin/claude" && command?.arguments == ["agents", "--json"]
                && command?.directory == "/tmp")
    }

    // claude adds piped stdin to the prompt. So a claude run never gets input. The Swift run has
    // no input parameter, so a caller cannot pass one.
    @Test("the Claude run never passes input")
    func noInput() async {
        let runner = FakeRunner(ok)
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: runner)
        _ = await claude.run(["-p"], directory: "/w")
        #expect(runner.commands.first?.input == nil)
        expectEqual(runner.commands.first?.directory, "/w")
    }

    // A claude run stops with SIGKILL by default. A run that a SIGKILL can leave half done gives
    // SIGTERM.
    @Test func theKillSignalReachesTheCommand() async {
        let runner = FakeRunner(ok)
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: runner)
        _ = await claude.run(["stop", "abcd1234"])
        _ = await claude.run(["rm", "abcd1234"], timeout: .seconds(600), killSignal: .terminate)
        _ = await claude.run(
            ["rm", "abcd1234"], killSignal: .terminate, terminateGrace: .seconds(30))
        _ = await claude.run(["rm", "abcd1234"], killSignal: .terminate, terminateGrace: nil)
        expectEqual(runner.commands.map(\.killSignal), [.kill, .terminate, .terminate, .terminate])
        expectEqual(runner.commands.map(\.timeout).prefix(2), [.seconds(10), .seconds(600)])
        expectEqual(
            runner.commands.map(\.terminateGrace),
            [
                .seconds(5), .seconds(5), .seconds(30), nil,
            ])
    }

    // The cancel of the task of the claude run reaches the runner.
    @Test("the Claude run passes the cancel signal to the process")
    func cancel() async {
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: CancelProbe())
        let task = Task { await claude.run(["-p"]) }
        task.cancel()
        await expectEqual(task.value.end, .cancelled)
    }
}

// The path of claude.

@Suite("the path of claude")
struct ClaudeLocatorTests {
    // The PATH search is the one program lookup (ProgramLookupTests), so the path
    // of claude never depends on the current folder. No PATH gives no path.
    @Test func findOnPathUsesTheProgramLookup() throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let folder = temp.url
        let claude = folder.appendingPathComponent("claude")
        try Data("#!/bin/sh\n".utf8).write(to: claude)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let path = "rel:/nowhere:\(folder.path)"
        expectEqual(ClaudeLocator.findOnPath("claude", path: path), claude.path)
        #expect(ClaudeLocator.findOnPath("claude", path: "/nowhere") == nil)
        #expect(ClaudeLocator.findOnPath("claude", path: nil) == nil)
    }
}
