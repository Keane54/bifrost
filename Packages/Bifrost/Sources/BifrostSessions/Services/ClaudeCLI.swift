import BifrostFoundation
import Foundation

// MARK: - The login shell

// One interactive login shell at the start gives the path of claude and the env of each claude
// run. The app can start from Finder or the Dock, so its env has the short launchd PATH, which
// can miss the folder of claude. A login shell without -i does not read .zshrc, and .zshrc can
// add that folder. The first claude call can start the shared background service of Claude Code,
// and each background session gets the env of that service. The path and the env come from the
// same shell and the same small env, so claude runs in the env where the shell found it.
package enum LoginShell {
    // The login shell gets only these variables from the app. macOS gives the socket of its SSH
    // agent to each app and not to a shell, so without it no session could use a key of the agent.
    package static let shellKeys = [
        "HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR", "SSH_AUTH_SOCK",
    ]

    // The limit of the first run, and of the one more that a shell gets when it ran out of time. A
    // shell that starts on a busy Mac, or that waits for something once, answers the second time.
    // The app waits for it, because the first claude call can start the background service, and
    // every session would keep the short env.
    static let timeout = Duration.seconds(5)
    static let secondTimeout = Duration.seconds(15)
    // The waits before each further try of a shell that ran out of time twice, as a Mac that's
    // still starting everything up can need a few minutes.
    package static let pauses: [Duration] = [.seconds(10), .seconds(20), .seconds(30)]
    // The time a stream of the shell stays open after the shell has ended. Something that a start
    // file left running can hold it open for as long as it lives.
    static let streamGrace = Duration.seconds(1)

    // The path of claude, or nil when the app cannot find it, the env of the claude runs, and how
    // the shell ended when the env isn't its own.
    package struct Result: Sendable, Equatable {
        package var claudePath: String?
        package var environment: [String: String]
        package var failure: ExecEnd?
    }

    package static let logTask = LogTask(.bifrost, "Asking your login shell where your tools are")

    // What the Event log says while a shell that ran out of time is asked again.
    package static let retrying = LogRecord(
        logTask, .warning, fault: .outside,
        "Couldn't read PATH from the login shell, retrying.",
        why: "It didn't answer in time.")

    // What the Event log says about a shell that gave no env, so a tool that seems to be missing
    // has its real reason.
    package static func record(_ end: ExecEnd) -> LogRecord {
        let why =
            switch end {
            case .timedOut: "It didn't answer in time."
            case .exited(0): "Its answer had no PATH that Bifrost can read."
            default: "It ended with an error when it started."
            }
        return LogRecord(
            logTask, .warning, fault: .outside,
            "Couldn't read PATH from the login shell. Only the usual folders are searched.",
            why: why,
            next: "If Bifrost can't find a tool like gh, check what your shell runs when it "
                + "starts, then open Bifrost again.",
            detail: SystemSessionsLog.word(end))
    }

    // Run the login shell. The shell is shell, else the SHELL of the fallback, else /bin/zsh.
    // When the shell gives no path, the path is the first claude on the PATH of the fallback (the
    // env of the app), else the first runnable known path. The shell gets a small env, so it can
    // miss a claude that only the PATH of the app has. When the shell gives no env, the env is
    // the fallback with the known folders on its PATH, and one log line gives the reason and the
    // time that the shell took.
    //
    // A shell that ran out of time twice is asked again after each of the pauses, as long as
    // goesOn says so, which hears of it before each wait.
    package static let arguments = ["-lic", LoginEnvironmentText.script]

    package static func load(
        runner: any CommandRunner, shell: String?, fallback: [String: String], home: URL,
        isRunnable: (String) -> Bool = ProgramLookup.isRunnable,
        log: any SessionsLog = SystemSessionsLog(), pauses: [Duration] = [],
        clock wait: any Clock<Duration> = ContinuousClock(),
        goesOn: @MainActor () -> Bool = { true }
    ) async -> Result {
        let shell = shell ?? fallback["SHELL"] ?? "/bin/zsh"
        let env = fallback.filter { key, _ in shellKeys.contains(key) }
        let clock = ContinuousClock()
        let start = clock.now
        func ask(_ limit: Duration) async -> ExecResult {
            await runner.run(
                Command(
                    shell, Self.arguments, environment: env, timeout: limit,
                    streamGrace: streamGrace))
        }
        var result = await ask(timeout)
        if result.end == .timedOut { result = await ask(secondTimeout) }
        for pause in pauses where result.end == .timedOut {
            guard await goesOn(), (try? await wait.sleep(for: pause)) != nil else { break }
            result = await ask(secondTimeout)
        }
        let took = clock.now - start
        let path =
            (result.succeeded ? LoginEnvironmentText.claudePath(result.stdout) : nil)
            ?? fallback["PATH"].flatMap {
                ProgramLookup.find("claude", path: $0, isRunnable: isRunnable)
            }
            ?? ClaudeLocator.knownPath(home: home, isRunnable: isRunnable)
        if result.succeeded, let parsed = LoginEnvironmentText.parse(result.stdout) {
            return Result(claudePath: path, environment: parsed)
        }
        log.record(.loginShellFailed(result.end, took: took))
        var known = fallback
        known["PATH"] = ([fallback["PATH"] ?? "/usr/bin:/bin"] + ClaudeLocator.folders(home: home))
            .joined(separator: ":")
        return Result(claudePath: path, environment: known, failure: result.end)
    }
}

// MARK: - The session list

// Run "claude agents --json", with "--all" when all is true. A run that does not succeed gives
// commandFailed with the trimmed stderr as the detail. When stderr is empty, the detail is the
// text of the end, for example "claude stopped with code <n>." (ErrorText). The parse runs off
// the actor of the caller.
@concurrent package func listAgents(_ claude: ClaudeRunner, all: Bool) async -> AgentList {
    let result = await claude.run(["agents", "--json"] + (all ? ["--all"] : []))
    guard result.succeeded else {
        let text = result.stderr.trimmed()
        let detail = text.isEmpty ? ErrorText.ended("claude", result.end) : text
        return .failed(.commandFailed(detail: detail))
    }
    return AgentList(output: result.stdout)
}
