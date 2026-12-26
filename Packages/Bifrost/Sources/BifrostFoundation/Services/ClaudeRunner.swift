import Foundation

// MARK: - The path of claude

package enum ClaudeLocator {
    // The folders that Claude Code's own installer and Homebrew use, for gh as well.
    package static func folders(home: URL) -> [String] {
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
// prompt, so only a module job, Explain and a ticket job get input: their whole prompt comes on
// stdin rather than as an argument, so none of it shows in the process list or lands in a file.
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
    // stdout and stderr, input goes to stdin (ClaudeRunner says who sends any) and priority
    // sets the QoS class claude starts at. extraEnvironment goes on top of the child env after its
    // clean, so a run's own CLAUDE_CODE_ variable wins over the user's.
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
