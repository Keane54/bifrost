import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostFoundation
@testable import BifrostSessions

// The path of claude: the PATH search of the login environment.

private let shellPath = ExecResult(.exited(0), stdout: "/Users/test/.local/bin/claude\n")
private let shellFailed = ExecResult(.exited(1))
private let testHome = URL(fileURLWithPath: "/Users/test", isDirectory: true)
private let knownFolders = "/Users/test/.local/bin:/opt/homebrew/bin:/usr/local/bin"

// The output of the one login shell: the path of claude between the claude markers, then
// recorded output of "/usr/bin/env -0" between the env markers.
private let claudeMarker = LoginEnvironmentText.claudeMarker
private let marker = LoginEnvironmentText.marker

// env -i PATH=/login /usr/bin/env -0
private let loginPath = "PATH=/login\u{0}"

private func shellOutput(claude: String = "/Users/test/.local/bin/claude\n", _ env: String)
    -> ExecResult
{
    ExecResult(
        .exited(0),
        stdout: "banner\n\(claudeMarker)\(claude)\(claudeMarker)\(marker)\(env)\(marker)")
}

// The end of the login shell of a log event of a failed shell, or nil.
private func failedEnd(_ event: SessionsLogEvent?) -> ExecEnd? {
    guard case .loginShellFailed(let end, _)? = event else { return nil }
    return end
}

// The one login shell of the start gives the path of claude and the env of the claude runs.
@Suite("the login shell", .testTimeLimit, .tags(.realProcess))
struct LoginShellTests {
    private func load(
        _ result: ExecResult, shell: String? = "/bin/zsh", fallback: [String: String] = [:],
        isRunnable: (String) -> Bool = { _ in false },
        log: Recorder<SessionsLogEvent> = Recorder<SessionsLogEvent>()
    ) async -> (LoginShell.Result, FakeRunner) {
        let runner = FakeRunner(result)
        let loaded = await LoginShell.load(
            runner: runner, shell: shell, fallback: fallback, home: testHome,
            isRunnable: isRunnable, log: log)
        return (loaded, runner)
    }

    // One interactive login shell with a small env gives both values.
    @Test func oneLoginShellGivesThePathOfClaudeAndTheEnv() async {
        // macOS gives the socket of its SSH agent to the app and not to a shell.
        let fallback = [
            "CLAUDECODE": "1", "HOME": "/h", "PATH": "/fb", "USER": "u", "SSH_AUTH_SOCK": "/s",
        ]
        let (loaded, runner) = await load(shellOutput(loginPath), fallback: fallback)
        expectEqual(loaded.claudePath, "/Users/test/.local/bin/claude")
        expectEqual(loaded.environment, ["PATH": "/login"])
        expectEqual(runner.commands.count, 1)
        let command = runner.commands.first
        expectEqual(command?.executable, "/bin/zsh")
        expectEqual(command?.arguments, ["-lic", LoginEnvironmentText.script])
        expectEqual(command?.timeout, .seconds(5))
        expectEqual(command?.environment, ["HOME": "/h", "USER": "u", "SSH_AUTH_SOCK": "/s"])
    }

    @Test func noPathWhenTheShellAndTheKnownPathsDoNotFindClaude() async {
        let (failed, _) = await load(shellFailed)
        #expect(failed.claudePath == nil)
        let (none, _) = await load(shellOutput(claude: "", loginPath))
        #expect(none.claudePath == nil)
        // An alias is not a path.
        let (alias, _) = await load(shellOutput(claude: "claude: aliased to x\n", loginPath))
        #expect(alias.claudePath == nil)
    }

    @Test func theFirstRunnableKnownPathWinsWhenTheShellGivesNoPath() async {
        let local = "/Users/test/.local/bin/claude"
        let runnable = { (path: String) in path == local || path == "/usr/local/bin/claude" }
        let (failed, _) = await load(shellFailed, isRunnable: runnable)
        expectEqual(failed.claudePath, local)
        let (empty, _) = await load(shellOutput(claude: "\n", loginPath), isRunnable: runnable)
        expectEqual(empty.claudePath, local)
    }

    // The shell gets a small env, so it can miss a claude that only the PATH of the app has.
    // That claude comes before the known paths. A relative folder of the PATH is skipped.
    @Test func aClaudeOnThePathOfTheAppComesBeforeTheKnownPaths() async {
        let app = "/app/bin/claude"
        let runnable = { (path: String) in path == app || path == "/Users/test/.local/bin/claude" }
        let fallback = ["PATH": "bin:/nowhere:/app/bin"]
        let (failed, _) = await load(shellFailed, fallback: fallback, isRunnable: runnable)
        expectEqual(failed.claudePath, app)
        let (empty, _) = await load(
            shellOutput(claude: "\n", loginPath), fallback: fallback, isRunnable: runnable)
        expectEqual(empty.claudePath, app)
        let (noPath, _) = await load(shellFailed, isRunnable: runnable)
        expectEqual(noPath.claudePath, "/Users/test/.local/bin/claude")
    }

    @Test func theKnownPathsAreNotCheckedWhenTheShellFindsClaude() async {
        let checked = Mutex<[String]>([])
        _ = await load(
            shellOutput(loginPath),
            isRunnable: { path in
                checked.withLock { $0.append(path) }
                return true
            })
        #expect(checked.withLock { $0 }.isEmpty)
    }

    // A shell that's slow once gets one more try, with more time, and its env is the one that
    // claude and gh run with.
    @Test func aShellThatTimesOutOnceIsAskedAgain() async {
        let log = Recorder<SessionsLogEvent>()
        let runner = FakeRunner { command in
            command.timeout == .seconds(5) ? ExecResult(.timedOut) : shellOutput(loginPath)
        }
        let loaded = await LoginShell.load(
            runner: runner, shell: "/bin/zsh", fallback: ["PATH": "/fb"], home: testHome,
            isRunnable: { _ in false }, log: log)
        expectEqual(loaded.claudePath, "/Users/test/.local/bin/claude")
        expectEqual(loaded.environment, ["PATH": "/login"])
        #expect(loaded.failure == nil)
        expectEqual(runner.commands.map(\.timeout), [.seconds(5), .seconds(15)])
        #expect(log.values.isEmpty)
    }

    // A shell that never answers is asked twice, and one that fails in another way once, as it
    // would only fail again.
    @Test func aShellIsNeverAskedMoreThanTwice() async {
        let (slow, twice) = await load(ExecResult(.timedOut), fallback: ["PATH": "/fb"])
        #expect(twice.commands.count == 2 && slow.failure == .timedOut)
        let (broken, once) = await load(shellFailed, fallback: ["PATH": "/fb"])
        #expect(once.commands.count == 1 && broken.failure == .exited(1))
    }

    // A shell that's slower than that is asked again after each pause, as every session would
    // keep the short env of a start that gave up.
    @Test func aShellThatIsVerySlowIsAskedAgainAfterEachPause() async throws {
        let clock = ManualClock()
        let tries = Mutex(0)
        let runner = FakeRunner { _ in
            let count = tries.withLock { count in
                count += 1
                return count
            }
            return count > 3 ? shellOutput(loginPath) : ExecResult(.timedOut)
        }
        let asked = Mutex(0)
        let load = Task {
            await LoginShell.load(
                runner: runner, shell: "/bin/zsh", fallback: ["PATH": "/fb"], home: testHome,
                isRunnable: { _ in false }, log: Recorder<SessionsLogEvent>(),
                pauses: LoginShell.pauses, clock: clock,
                goesOn: {
                    asked.withLock { $0 += 1 }
                    return true
                })
        }
        for pause in LoginShell.pauses.prefix(2) {
            try #require(await clock.waitForSleepers(1))
            clock.advance(by: pause)
        }
        let loaded = await load.value
        expectEqual(loaded.environment, ["PATH": "/login"])
        #expect(loaded.failure == nil)
        expectEqual(runner.commands.count, 4)
        expectEqual(asked.withLock { $0 }, 2)
    }

    // The app stopped, so nothing asks the shell again.
    @Test func aStopEndsTheTries() async {
        let runner = FakeRunner(ExecResult(.timedOut))
        let loaded = await LoginShell.load(
            runner: runner, shell: "/bin/zsh", fallback: ["PATH": "/fb"], home: testHome,
            isRunnable: { _ in false }, log: Recorder<SessionsLogEvent>(),
            pauses: LoginShell.pauses, clock: ManualClock(), goesOn: { false })
        expectEqual(loaded.failure, .timedOut)
        expectEqual(runner.commands.count, 2)
    }

    // The Event log names the shell as what went wrong, each way of failing with its reason.
    @Test func theRecordNamesTheShellAndWhy() {
        for (end, why) in [
            (ExecEnd.timedOut, "It didn't answer in time."),
            (.exited(0), "Its answer had no PATH that Bifrost can read."),
            (.exited(1), "It ended with an error when it started."),
            (.notStarted, "It ended with an error when it started."),
        ] {
            let record = LoginShell.record(end)
            #expect(record.task == LoginShell.logTask && record.severity == .warning)
            #expect(record.text.hasPrefix("Couldn't read PATH from the login shell"))
            expectEqual(record.why, why)
        }
        expectEqual(LoginShell.record(.exited(1)).detail, "exit code 1")
    }

    // The known folders of claude are on the PATH, so a gh from Homebrew works without the shell.
    @Test func aFailedShellGivesTheFallbackEnvAndOneLogLine() async {
        let log = Recorder<SessionsLogEvent>()
        let (loaded, _) = await load(
            ExecResult(.exited(1), stderr: "x"), shell: nil, fallback: ["PATH": "/fb"], log: log)
        expectEqual(loaded.environment, ["PATH": "/fb:\(knownFolders)"])
        expectEqual(log.values.count, 1)
        expectEqual(failedEnd(log.values.first), .exited(1), "\(log.values)")
    }

    @Test func aShellTimeoutIsLogged() async {
        let log = Recorder<SessionsLogEvent>()
        _ = await load(ExecResult(.timedOut), shell: nil, fallback: ["PATH": "/fb"], log: log)
        expectEqual(log.values.count, 1)
        expectEqual(failedEnd(log.values.first), .timedOut, "\(log.values)")
    }

    @Test func outputWithNoEnvMarkersFallsBackAndIsLogged() async {
        let log = Recorder<SessionsLogEvent>()
        let (loaded, _) = await load(
            ExecResult(.exited(0), stdout: "banner only"), shell: nil, fallback: ["PATH": "/fb"],
            log: log)
        expectEqual(loaded.environment, ["PATH": "/fb:\(knownFolders)"])
        expectEqual(log.values.count, 1)
        expectEqual(failedEnd(log.values.first), .exited(0), "\(log.values)")
    }

    @Test func aGoodEnvLogsNothing() async {
        let log = Recorder<SessionsLogEvent>()
        let (loaded, _) = await load(shellOutput(loginPath), shell: nil, log: log)
        expectEqual(loaded.environment, ["PATH": "/login"])
        #expect(log.values.isEmpty)
    }

    // With no shell, the login shell is the SHELL of the fallback, then /bin/zsh.
    @Test func theShellComesFromTheFallbackThenZsh() async {
        let (_, bash) = await load(
            shellOutput(loginPath), shell: nil, fallback: ["SHELL": "/bin/bash"])
        let (_, zsh) = await load(shellOutput(loginPath), shell: nil)
        expectEqual(bash.commands.map(\.executable), ["/bin/bash"])
        expectEqual(zsh.commands.map(\.executable), ["/bin/zsh"])
    }

    // The script runs in a plain shell (not a login shell), with a small env. The parser reads
    // the env of that shell, and the path of a program on its PATH.
    @Test func theScriptGivesTheEnvAndThePathOfClaude() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let folder = temp.url
        let claude = folder.appendingPathComponent("claude")
        try Data("#!/bin/sh\n".utf8).write(to: claude)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let command = Command(
            "/bin/sh", ["-c", LoginEnvironmentText.script],
            environment: ["PATH": "\(folder.path):/usr/bin:/bin", "X": "a=b", "NL": "one\ntwo"],
            // Wide, so a slow start on a test host under load does not count.
            timeout: .seconds(60))
        let result = await ProcessRunner().run(command)
        let env = LoginEnvironmentText.parse(result.stdout)
        expectEqual(env?["PATH"], "\(folder.path):/usr/bin:/bin")
        expectEqual(env?["X"], "a=b")
        expectEqual(env?["NL"], "one\ntwo")
        expectEqual(LoginEnvironmentText.claudePath(result.stdout), claude.path)
    }
}

// The list of the agents: "claude agents --json" and its parse.

@Suite("agent listing", .testTimeLimit, .tags(.realProcess))
struct ListAgentsTests {
    @Test("agent listing adds --all only when asked")
    func addsAll() async {
        let runner = FakeRunner(ExecResult(.exited(0), stdout: "[]"))
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: runner)
        _ = await listAgents(claude, all: false)
        _ = await listAgents(claude, all: true)
        expectEqual(
            runner.commands.map(\.arguments),
            [
                ["agents", "--json"],
                ["agents", "--json", "--all"],
            ])
    }

    @Test
    func stderrIsTheDetailOfTheError() async {
        let runner = FakeRunner(ExecResult(.exited(1), stderr: "boom"))
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: runner)
        await expectEqual(listAgents(claude, all: false), .failed(.commandFailed(detail: "boom")))
    }

    // "claude agents --json" has the default time limit of 10 s.
    @Test func listAgentsWaitsAtMost10Seconds() async {
        let runner = FakeRunner(ExecResult(.exited(0), stdout: "[]"))
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: runner)
        _ = await listAgents(claude, all: false)
        expectEqual(runner.commands.map(\.timeout), [.seconds(10)])
    }

    // With no stderr, the detail of the error names the exit code.
    @Test func noStderrGivesTheExitCode() async {
        let runner = FakeRunner(ExecResult(.exited(2), stderr: " \n"))
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: runner)
        await expectEqual(
            listAgents(claude, all: false),
            .failed(.commandFailed(detail: "claude stopped with code 2.")))
    }

    // With no claude, the lists fail with "claude not found" and run nothing.
    @Test func noClaudeGivesClaudeNotFound() async throws {
        let runner = FakeRunner(ExecResult(.exited(0), stdout: "[]"))
        let deps = RegistrySystemDeps(
            claude: nil, runner: runner, skipRoots: [], saver: .noFile)
        try await expectEqual(deps.listActive(), .failed(.claudeNotFound))
        try await expectEqual(deps.listAll(), .failed(.claudeNotFound))
        #expect(runner.commands.isEmpty)
    }

    // Each claude run of the registry gets the child env of the base env.
    @Test func theRegistryRunsClaudeWithTheChildEnvironment() async throws {
        let runner = FakeRunner(ExecResult(.exited(0), stdout: "[]"))
        let base = ["CLAUDECODE": "1", "PATH": "/login", "WARP_HONOR_PS1": "0"]
        let claude = ClaudeRunner(path: "/bin/claude", baseEnvironment: base, runner: runner)
        let deps = RegistrySystemDeps(
            claude: claude, runner: runner, skipRoots: [], saver: .noFile)
        _ = try await deps.listActive()
        expectEqual(runner.commands.map(\.environment), [["PATH": "/login"]])
    }
}
