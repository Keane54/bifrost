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
    // The login shell gets only these variables from the app.
    package static let shellKeys = ["HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR"]

    // The limit of the first run, and of the one more that a shell gets when it ran out of time. A
    // shell that starts on a busy Mac, or that waits for something once, answers the second time.
    // The app waits for it, because the first claude call can start the background service, and
    // every session would keep the short env.
    static let timeout = Duration.seconds(5)
    static let secondTimeout = Duration.seconds(15)

    // The path of claude, or nil when the app cannot find it, the env of the claude runs, and how
    // the shell ended when the env isn't its own.
    package struct Result: Sendable, Equatable {
        package var claudePath: String?
        package var environment: [String: String]
        package var failure: ExecEnd?
    }

    package static let logTask = LogTask(.bifrost, "Asking your login shell where your tools are")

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
            "Your login shell didn't say where your tools are, so Bifrost only looks in the usual "
                + "folders.",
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
    package static let arguments = ["-lic", LoginEnvironmentText.script]

    package static func load(
        runner: any CommandRunner, shell: String?, fallback: [String: String], home: URL,
        isRunnable: (String) -> Bool = ProgramLookup.isRunnable,
        log: any SessionsLog = SystemSessionsLog()
    ) async -> Result {
        let shell = shell ?? fallback["SHELL"] ?? "/bin/zsh"
        let env = fallback.filter { key, _ in shellKeys.contains(key) }
        let clock = ContinuousClock()
        let start = clock.now
        func ask(_ limit: Duration) async -> ExecResult {
            await runner.run(Command(shell, Self.arguments, environment: env, timeout: limit))
        }
        var result = await ask(timeout)
        if result.end == .timedOut { result = await ask(secondTimeout) }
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

// MARK: - The path of claude

package enum ClaudeLocator {
    // The folders that Claude Code's own installer and Homebrew use, for gh as well.
    static func folders(home: URL) -> [String] {
        [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
    }

    // The first runnable known path of claude, or nil.
    package static func knownPath(home: URL, isRunnable: (String) -> Bool) -> String? {
        folders(home: home).map { $0 + "/claude" }.first { isRunnable($0) }
    }

    // The first absolute folder of the PATH text that holds a runnable file with this name, or
    // nil (ProgramLookup skips an empty or a relative folder). So the path of claude never
    // depends on the current folder.
    package static func findOnPath(_ name: String, path: String?) -> String? {
        path.flatMap { ProgramLookup.find(name, path: $0) }
    }
}

// MARK: - The claude runner

// Runs claude. Each claude run gets the child env of the base env, the login-shell env. A claude
// run has no TTY, so the env does not set TERM or COLORTERM. claude adds piped stdin to the
// prompt, so only a module job and Explain get input: their whole prompt comes on stdin rather than
// as an argument, so none of it shows in the process list or lands in a file.
// A PTY of PTYManager gets this env with TERM and COLORTERM.
package struct ClaudeRunner: Sendable {
    package let path: String
    package let environment: [String: String]
    let runner: any CommandRunner

    package init(path: String, baseEnvironment: [String: String], runner: any CommandRunner) {
        self.path = path
        environment = ChildEnvironment.make(from: baseEnvironment, pty: false)
        self.runner = runner
    }

    // On top of the env of every print run (-p). Claude Code reads each file that an @path in a
    // prompt names, anywhere on the Mac, with no tool call and without asking, and these prompts
    // can hold a review comment's or a ticket's text. The variable turns that off. It says nothing
    // about @server:resource, which claude -p doesn't expand today: a version that does needs
    // another guard, as the ticket jobs start the user's MCP servers.
    package static let printEnvironment = ["CLAUDE_CODE_DISABLE_FILE_MENTIONS": "1"]

    // The env of a run with these arguments. A print run has -p or --print anywhere, and no --bg,
    // whose arguments hold the user's own prompt. Only a print run gets printEnvironment, as any
    // other command can start the background service of Claude Code, which hands its own env to
    // every session, and the user's sessions keep their mentions.
    package func environment(for arguments: [String]) -> [String: String] {
        let prints = arguments.contains { $0 == "-p" || $0 == "--print" }
        guard prints, arguments.first != "--bg" else { return environment }
        return environment.merging(Self.printEnvironment) { _, own in own }
    }

    // A cancel of the calling task stops the run. The kill signal stops the run at the timeout
    // and at a cancel: SIGKILL by default. Give terminate only for a command that a SIGKILL can
    // leave half done. A program that still runs at the end of terminateGrace then gets SIGKILL;
    // nil gives no SIGKILL, and the caller sets its own limit (KillSignal.terminate). waitsForEnd:
    // after a cancel the result comes when claude ended (Command.waitsForEnd). outputLimit caps
    // stdout and stderr, input goes to stdin (only a module job and Explain send any) and priority
    // sets the QoS class claude starts at. extraEnvironment goes on top of the child env after its
    // clean, so a run can set a CLAUDE_CODE_ variable the clean would otherwise take out.
    // ownsGroup starts claude in a process group of its own, which every kill reaches, so nothing
    // it starts outlives the run (Command.ownsGroup). started hears claude's pid once it runs
    // (CommandRunner.run(_:started:)).
    package func run(
        _ arguments: [String], directory: String? = nil, timeout: Duration = .seconds(10),
        killSignal: KillSignal = .kill,
        terminateGrace: Duration? = Command.defaultTerminateGrace, waitsForEnd: Bool = false,
        outputLimit: Int = 1_048_576, input: Data? = nil, priority: QualityOfService? = nil,
        extraEnvironment: [String: String] = [:], ownsGroup: Bool = false,
        started: (@Sendable (pid_t) -> Void)? = nil
    ) async -> ExecResult {
        let env = environment(for: arguments).merging(extraEnvironment) { _, extra in extra }
        let command = Command(
            path, arguments, directory: directory, environment: env, timeout: timeout,
            killSignal: killSignal, terminateGrace: terminateGrace, outputLimit: outputLimit,
            input: input, waitsForEnd: waitsForEnd, priority: priority, ownsGroup: ownsGroup)
        guard let started else { return await runner.run(command) }
        return await runner.run(command, started: started)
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
