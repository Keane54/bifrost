import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// The process runner with real programs (/bin/sh, /bin/cat, /bin/sleep) in the test sandbox. The
// timeouts run on a manual clock: a test waits until the program runs (its mark file) and the
// timer of the timeout sleeps, then it moves the clock. One test runs a short timeout on the real
// clock. ExecEnd says how a run ended: exited, a signal, timed out, over the output limit,
// cancelled or not started.

private func run(_ command: Command) async -> ExecResult {
    await ProcessRunner().run(command)
}

// The time limit of a program that ends by itself. On a test host under load the start of a
// program can take more than 5 s, so the limit is wide. The default of a command is 10 s.
private let ends = Duration.seconds(60)

// The pid that a program wrote to the file, or nil.
private func pidIn(_ path: String) -> pid_t? {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
}

// A run of the command with a manual clock for its timeout.
private func start(_ command: Command, on clock: ManualClock) -> Task<ExecResult, Never> {
    let runner = ProcessRunner(clock: clock)
    return Task { await runner.run(command) }
}

// The start of a script that leaves a child behind: a sleep in the background, in the script's
// process group, which writes its pid to the file child in the folder the script gets as $1.
private let leaveChild = "/bin/sleep 60 & echo $! > \"$1/child\"; "

// A script in the folder, as a command that owns its process group.
private func ownGroup(
    _ script: String, in temp: TemporaryFolder, timeout: Duration = .seconds(10),
    killSignal: KillSignal = .kill, outputLimit: Int = 1_048_576, waitsForEnd: Bool = false
) -> Command {
    Command(
        "/bin/sh", ["-c", script, "sh", temp.path], timeout: timeout, killSignal: killSignal,
        outputLimit: outputLimit, waitsForEnd: waitsForEnd, ownsGroup: true)
}

// True once the process has ended and been reaped, as a zombie still answers kill(pid, 0).
private func isGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
}

// How long a test waits for a killed child to go: well short of the child's 60 s sleep, so a
// child nothing killed is still there when the wait ends.
private let childGoes = Duration.seconds(30)

// The test of a program that leaves its group needs perl, as sh can't move itself into another
// group, so it skips on a Mac without it.
private let hasPerl = FileManager.default.isExecutableFile(atPath: "/usr/bin/perl")

// A runner that only has run(_:), as the tests' fakes do, so it gets run(_:started:)'s default.
private struct OnlyRun: CommandRunner {
    func run(_ command: Command) async -> ExecResult {
        ExecResult(.exited(0), stdout: "ran")
    }
}

@Suite("process runner", .testTimeLimit, .tags(.realProcess))
struct ProcessRunnerTests {
    // The tests start real programs.
    init() throws { try TestSandbox.require() }

    // The shell ignores SIGTERM and writes its mark. exec keeps the ignored SIGTERM, so only
    // SIGKILL (the default kill signal) can stop the sleep. At the timeout the run ends.
    @MainActor
    @Test func aProgramThatIgnoresSIGTERMStopsAtTheTimeout() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let mark = temp.appending("trap set")
        let clock = ManualClock()
        let script = "trap \"\" TERM; : > '\(mark)'; exec sleep 60"
        let task = start(Command("/bin/sh", ["-c", script], timeout: .seconds(10)), on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(mark) })
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        await expectEqual(task.value.end, .timedOut)
    }

    // git writes its progress to stderr while it runs. The program here waits for a file that only
    // comes once the first line has been heard, so a hook that hears nothing until the end times
    // out. The result still has all of it.
    @Test func stderrIsHeardWhileTheProgramRuns() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let go = temp.appending("go")
        let script = "echo one >&2; while [ ! -e '\(go)' ]; do sleep 0.05; done; echo two >&2"
        let heard = Recorder<Data>()
        let result = await ProcessRunner().run(Command("/bin/sh", ["-c", script], timeout: ends)) {
            heard.record($0)
            FileManager.default.createFile(atPath: go, contents: nil)
        }
        #expect(result.succeeded && result.stderr == "one\ntwo\n")
        #expect(heard.values.count > 1)
        expectEqual(String(decoding: Data(heard.values.joined()), as: UTF8.self), "one\ntwo\n")
        // A fake hears it at the end.
        let late = Recorder<Data>()
        _ = await OnlyRun().run(Command("/bin/sh", timeout: ends)) { late.record($0) }
        expectEqual(late.values.count, 1)
    }

    // claude adds piped stdin to the prompt. So each program gets an empty, closed stdin.
    // cat reads stdin until its end. With an open stdin, cat waits until the timeout.
    @Test("the program gets an empty, closed stdin")
    func closedStdin() async {
        // The timeout is wide, so a slow start under load does not count. With an open stdin, cat
        // waits the 10 s of the timeout, and the last check fails.
        let result = await run(Command("/bin/cat", timeout: .seconds(10)))
        expectEqual(result.end, .exited(0))
        expectEqual(result.stdout, "")
    }

    // The timeout uses the time limit of the command, not the default of 10 s, and it sends the
    // kill signal of the command (SIGTERM). The trap of the shell ends it with code 7, and the
    // end is still "timed out". The shell reads its stdin before the mark: an empty, closed stdin
    // ends the read at once, and the shell writes the file "eof". With an open stdin, the read
    // waits and no mark comes. The timeout stops the reads at once, so the test checks no output.
    @MainActor
    @Test func theTimeoutSendsTheKillSignalOfTheCommandAndSetsTimedOut() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let script =
            "trap \"exit 7\" TERM; read -r line || : > \"$1/eof\"; : > \"$1/trap set\"; "
            + "while :; do sleep 0.05; done"
        let task = start(
            Command(
                "/bin/sh", ["-c", script, "sh", temp.path], timeout: .seconds(15),
                killSignal: .terminate),
            on: clock)
        defer { task.cancel() }
        try #require(
            await waitUntil { fileExists(temp.appending("trap set")) },
            "The stdin of the program was open.")
        #expect(fileExists(temp.appending("eof")))
        try #require(await clock.waitForSleepers(1))
        expectEqual(clock.nextDeadline, ManualClock.Instant(offset: .seconds(15)))
        clock.advance(by: .seconds(15))
        let result = await task.value
        expectEqual(result.end, .timedOut)
        expectEqual(result.stderr, "")
    }

    // A program that ignores SIGTERM gets SIGKILL at the end of the grace, and not before. The
    // shell writes its pid, then exec keeps the ignored SIGTERM for the sleep.
    @MainActor
    @Test func aProgramThatIgnoresSIGTERMGetsSIGKILLAtTheEndOfTheGrace() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let script = "trap \"\" TERM; echo $$ > \"$1/pid\"; : > \"$1/mark\"; exec sleep 60"
        let task = start(
            Command(
                "/bin/sh", ["-c", script, "sh", temp.path], timeout: .seconds(10),
                killSignal: .terminate),
            on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(temp.appending("mark")) })
        let pid = try #require(pidIn(temp.appending("pid")))
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        try #require(await clock.waitForSleepers(1))
        expectEqual(clock.nextDeadline, ManualClock.Instant(offset: .seconds(15)))
        expectEqual(Command.defaultTerminateGrace, .seconds(5))
        clock.advance(by: .seconds(5) - .milliseconds(1))
        expectEqual(kill(pid, 0), 0)
        clock.advance(by: .milliseconds(1))
        await expectEqual(task.value.end, .timedOut)
        #expect(await waitUntil { kill(pid, 0) != 0 })
    }

    // A program that ends within the grace gets no SIGKILL: it exits with code 0, and the
    // grace ends with it.
    @MainActor
    @Test func aProgramThatEndsWithinTheGraceGetsNoSIGKILL() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let run = temp.appending("run")
        try FileManager.default.createDirectory(atPath: run, withIntermediateDirectories: true)
        let script =
            "trap ': > \"$1/term\"' TERM; : > \"$1/mark\"; "
            + "while [ -d \"$1/run\" ]; do sleep 0.05; done; exit 0"
        let task = start(
            Command(
                "/bin/sh", ["-c", script, "sh", temp.path], timeout: .seconds(10),
                killSignal: .terminate),
            on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(temp.appending("mark")) })
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        try #require(await waitUntil { fileExists(temp.appending("term")) })
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(5) - .milliseconds(1))
        try FileManager.default.removeItem(atPath: run)
        await expectEqual(task.value.end, .exited(0))
        #expect(await clock.waitUntilNoSleepers())
    }

    // A cancel returns at once, and its SIGTERM starts the grace too: a program that ignores it
    // gets SIGKILL at the end of the grace.
    @MainActor
    @Test func aCancelWithSIGTERMGetsSIGKILLAfterTheGrace() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let script = "trap \"\" TERM; echo $$ > \"$1/pid\"; : > \"$1/mark\"; exec sleep 60"
        let task = start(
            Command(
                "/bin/sh", ["-c", script, "sh", temp.path], timeout: .seconds(60),
                killSignal: .terminate),
            on: clock)
        try #require(await waitUntil { fileExists(temp.appending("mark")) })
        let pid = try #require(pidIn(temp.appending("pid")))
        try #require(await clock.waitForSleepers(1))
        task.cancel()
        await expectEqual(task.value.end, .cancelled)
        expectEqual(kill(pid, 0), 0)
        try #require(await clock.waitForSleepers(exactly: 1))
        clock.advance(by: .seconds(5))
        #expect(await waitUntil { kill(pid, 0) != 0 })
    }

    // A command that waits for its end gives the result of a cancel only when the program ended:
    // here after the SIGKILL at the end of the grace.
    @MainActor
    @Test func aCancelOfACommandThatWaitsForItsEndGivesTheResultAfterTheEnd() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let script = "trap \"\" TERM; echo $$ > \"$1/pid\"; : > \"$1/mark\"; exec sleep 60"
        let task = start(
            Command(
                "/bin/sh", ["-c", script, "sh", temp.path], timeout: .seconds(60),
                killSignal: .terminate, waitsForEnd: true),
            on: clock)
        let end = TaskEnd(task)
        try #require(await waitUntil { fileExists(temp.appending("mark")) })
        let pid = try #require(pidIn(temp.appending("pid")))
        try #require(await clock.waitForSleepers(1))
        task.cancel()
        // The timer of the timeout goes, and the grace of the SIGTERM sleeps.
        try #require(await clock.waitForSleepers(exactly: 1))
        #expect(!end.ended)
        expectEqual(kill(pid, 0), 0)
        clock.advance(by: .seconds(5))
        await expectEqual(task.value.end, .cancelled)
        // The system reaped the program before the result came.
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    // With no grace, a program that ignores SIGTERM gets no SIGKILL: the caller sets its own
    // limit.
    @MainActor
    @Test func noGraceSendsNoSIGKILL() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let run = temp.appending("run")
        try FileManager.default.createDirectory(atPath: run, withIntermediateDirectories: true)
        let script =
            "trap ': > \"$1/term\"' TERM; : > \"$1/mark\"; "
            + "while [ -d \"$1/run\" ]; do sleep 0.05; done; exit 0"
        let task = start(
            Command(
                "/bin/sh", ["-c", script, "sh", temp.path], timeout: .seconds(10),
                killSignal: .terminate, terminateGrace: nil),
            on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(temp.appending("mark")) })
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        try #require(await waitUntil { fileExists(temp.appending("term")) })
        expectEqual(clock.sleeperCount, 0)
        clock.advance(by: .seconds(3600))
        try FileManager.default.removeItem(atPath: run)
        await expectEqual(task.value.end, .exited(0))
    }

    @Test("the result gives the signal that ended the program")
    func signal() async {
        let result = await run(Command("/bin/sh", ["-c", "kill -TERM $$"], timeout: ends))
        expectEqual(result.end, .signal(SIGTERM))
        #expect(result.end != .timedOut)
        #expect(result.end != .cancelled)
    }

    @Test("a program that exits with an error is not timed out")
    func exitCode() async {
        let result = await run(Command("/bin/sh", ["-c", "exit 3"], timeout: ends))
        expectEqual(result.end, .exited(3))
    }

    // The Swift text names the limit in place of the word maxBuffer.
    @Test("a program stops at the output limit and the result names the limit")
    func limit() async {
        let result = await run(
            Command("/bin/sh", ["-c", "printf \"%064d\" 0"], timeout: ends, outputLimit: 16))
        expectEqual(result.stderr, "The output is over the limit of 16 bytes.")
        // The limit is not the timeout.
        expectEqual(result.end, .overflow)
        #expect(result.end != .timedOut)
    }

    @Test
    func limitWithStderr() async {
        let script = "echo note >&2; printf \"%064d\" 0"
        let result = await run(
            Command("/bin/sh", ["-c", script], timeout: ends, outputLimit: 16))
        expectEqual(result.end, .overflow)
        #expect(result.end != .timedOut)
    }

    // The runner stops the program only when the output is more than the limit. An output of
    // exactly 16 bytes with a limit of 16 is not over the limit.
    @Test
    func outputAtTheLimit() async {
        let result = await run(
            Command("/bin/sh", ["-c", "printf \"%016d\" 0"], timeout: ends, outputLimit: 16))
        expectEqual(result.end, .exited(0))
        expectEqual(result.stdout.utf8.count, 16)
    }

    // A command that keeps the bytes of stdout gets each byte as it is, also a byte that is not
    // UTF-8. The text form has U+FFFD for that byte. A command that does not keep them gets nil.
    @Test func theBytesOfStdoutStayAsTheyAre() async {
        let script = "printf 'a\\377\\376'"
        let kept = await run(
            Command("/bin/sh", ["-c", script], timeout: ends, keepsStdoutBytes: true))
        expectEqual(kept.end, .exited(0))
        expectEqual(kept.stdoutBytes, Data([0x61, 0xFF, 0xFE]))
        expectEqual(kept.stdout, "a\u{FFFD}\u{FFFD}")
        let plain = await run(Command("/bin/sh", ["-c", script], timeout: ends))
        #expect(plain.stdoutBytes == nil)
    }

    @Test("the default output limit applies when none is given")
    func defaultLimit() async {
        let result = await run(Command("/bin/sh", ["-c", "printf \"%064d\" 0"], timeout: ends))
        expectEqual(result.end, .exited(0))
        expectEqual(result.stdout.utf8.count, 64)
    }

    // gh reads a request body from stdin. cat gives the input back, so the test sees each byte.
    // The input is larger than a pipe buffer and has a character of more than one byte.
    @Test("the input goes to stdin")
    func input() async {
        let input = "café \(String(repeating: "x", count: 200_000))\n"
        let result = await run(Command("/bin/cat", timeout: ends, input: Data(input.utf8)))
        expectEqual(result.end, .exited(0))
        expectEqual(result.stdout, input)
    }

    // The program ends before it reads stdin. The write then fails with EPIPE, not SIGPIPE. The
    // runner ignores that error and gives the result of the program.
    @Test
    func inputNotRead() async {
        let input = Data(String(repeating: "x", count: 1_000_000).utf8)
        let result = await run(Command("/bin/sh", ["-c", "exit 3"], timeout: ends, input: input))
        expectEqual(result.end, .exited(3))
    }

    // A cancel of the task stops a program that runs. The program writes its mark first, so the
    // cancel always stops a program that runs. The sleep and the timeout are longer than the time
    // limit of the suite, so a result comes only from the cancel.
    @MainActor
    @Test func aCancelStopsTheProgram() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let mark = temp.appending("started")
        let script = ": > '\(mark)'; exec sleep 300"
        let task = Task {
            await run(Command("/bin/sh", ["-c", script], timeout: .seconds(300)))
        }
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(mark) })
        task.cancel()
        await expectEqual(task.value.end, .cancelled)
    }

    // A task that is cancelled before the start starts no program.
    @Test func aTaskThatIsCancelledBeforeTheStartStartsNoProgram() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let folder = temp.url
        let marker = folder.appendingPathComponent("ran").path
        let task = Task {
            // The sleep ends at the cancel, so the run starts in a cancelled task.
            try? await Task.sleep(for: .seconds(10))
            return await run(Command("/bin/sh", ["-c", "touch '\(marker)'"]))
        }
        task.cancel()
        let result = await task.value
        expectEqual(result, ExecResult(.cancelled, stderr: stoppedText))
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test("the program reads the input text on stdin")
    func inputText() async {
        let command = Command("/bin/cat", timeout: .seconds(10), input: Data("a job text".utf8))
        let result = await run(command)
        expectEqual(result, ExecResult(.exited(0), stdout: "a job text", stderr: ""))
    }

    // A name with no slash is found through the PATH of the env of the command.
    @Test func aNameWithNoSlashUsesThePathOfTheEnvironment() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let folder = temp.url
        let name = "bifrost-probe"
        let program = folder.appendingPathComponent(name)
        try Data("#!/bin/sh\necho found\n".utf8).write(to: program)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: program.path)
        let found = await run(
            Command(name, environment: ["PATH": "/nowhere:\(folder.path)"], timeout: ends))
        expectEqual(found, ExecResult(.exited(0), stdout: "found\n"))
        let missing = await run(Command(name, environment: ["PATH": "/nowhere"]))
        expectEqual(missing.end, .notStarted)
    }

    // A program that cannot start gets the start text: the program, the folder when
    // the folder is the problem, and the text of the system for the error number.
    @Test func aProgramThatCannotStartGivesTheStartText() async throws {
        let missing = await run(Command("/nowhere/program"))
        let enoent = "Cannot start /nowhere/program: No such file or directory."
        expectEqual(missing, ExecResult(.notStarted, stderr: enoent))
        let noFolder = await run(Command("/bin/sh", ["-c", "true"], directory: "/nowhere"))
        let inFolder = "Cannot start /bin/sh in /nowhere: No such file or directory."
        expectEqual(noFolder, ExecResult(.notStarted, stderr: inFolder))
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let folder = temp.url
        let text = folder.appendingPathComponent("text")
        try Data("echo no\n".utf8).write(to: text)
        let notExecutable = await run(Command(text.path))
        expectEqual(notExecutable.stderr, "Cannot start \(text.path): Permission denied.")
        expectEqual(notExecutable.end, .notStarted)
    }

    // A program with no exit code and no stderr gets the text of the signal that ended it. The
    // registry shows that text in the error line when claude does not end by itself. A program
    // that the time limit stopped (with SIGKILL, 9) gets the text of the time limit. This is the
    // one test of a timeout on the real clock.
    @Test(.tags(.timing)) func aProgramWithNoExitCodeGetsTheSignalText() async {
        let signal = await run(Command("/bin/sh", ["-c", "kill -TERM $$"], timeout: ends))
        expectEqual(signal.stderr, "/bin/sh stopped with signal 15.")
        // The sleep of 60 s ends only at the timeout, also after a slow start under load.
        let timeout = await run(Command("/bin/sleep", ["60"], timeout: .milliseconds(100)))
        expectEqual(
            timeout,
            ExecResult(.timedOut, stderr: "/bin/sleep did not finish within 0.1 s."))
        let withStderr = await run(
            Command("/bin/sh", ["-c", "echo bad >&2; kill -TERM $$"], timeout: ends))
        expectEqual(withStderr.stderr, "bad\n")
    }

    // Bifrost stops a program at a cancel. An empty stderr becomes the text of the stop. The
    // program sleeps for two wait limits. The cancel comes at most one wait limit after the
    // start, so only the cancel can end the program, also on a busy machine. A cancel that does
    // not work gives a wrong result after two wait limits, inside the time limit of the suite.
    @MainActor
    @Test func aCancelGivesTheStopText() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let mark = temp.appending("started")
        let sleep = 2 * testWaitLimit.components.seconds
        let task = Task {
            await run(Command("/bin/sh", ["-c", ": > '\(mark)'; exec sleep \(sleep)"]))
        }
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(mark) })
        task.cancel()
        let result = await task.value
        expectEqual(result, ExecResult(.cancelled, stderr: stoppedText))
    }

    // The shell prints and ends at once, but its child keeps stdout open while the temp folder
    // exists. At the timeout the runner stops the reads, so the result comes while the child
    // runs. The shell exited with code 0, so the end is "exited": a program that exits with code
    // 0 is not timed out. The child writes a mark when the shell ended, and then the test moves
    // the clock to the timeout. The child writes a second mark at its end.
    @MainActor
    @Test func aTimeoutStopsTheReadsOfAProgramThatLeftAChild() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let child =
            "p=$$; while kill -0 $p 2>/dev/null; do sleep 0.02; done; : > \"$1/shell ended\"; "
            + "i=0; while [ -d \"$1\" ] && [ $i -lt 1200 ]; do sleep 0.05; i=$((i + 1)); done; "
            + ": > \"$1/child ended\""
        let task = start(
            Command(
                "/bin/sh", ["-c", "(\(child)) & echo left", "sh", temp.path],
                timeout: .seconds(10)),
            on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(temp.appending("shell ended")) })
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        let result = await task.value
        expectEqual(result.end, .exited(0))
        #expect(!fileExists(temp.appending("child ended")))
    }

    // With a grace for the streams, the result comes that long after the end of the program, though
    // the child still holds stdout, and it has what the program wrote.
    @MainActor
    @Test func theStreamsOfAProgramThatLeftAChildCloseAfterTheirGrace() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let child =
            "p=$$; while kill -0 $p 2>/dev/null; do sleep 0.02; done; : > \"$1/shell ended\"; "
            + "i=0; while [ -d \"$1\" ] && [ $i -lt 1200 ]; do sleep 0.05; i=$((i + 1)); done"
        let task = start(
            Command(
                "/bin/sh", ["-c", "(\(child)) & echo left", "sh", temp.path],
                timeout: .seconds(10), streamGrace: .seconds(1)),
            on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(temp.appending("shell ended")) })
        // The time limit and the grace.
        try #require(await clock.waitForSleepers(2))
        clock.advance(by: .seconds(1))
        await expectEqual(task.value, ExecResult(.exited(0), stdout: "left\n"))
    }

    // The output before the timeout stays in the result. The timeout is wide, so the shell prints
    // and ends long before it, also on a test host under load. This test runs on the real clock.
    @Test(.tags(.timing)) func theOutputBeforeTheTimeoutStays() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let child =
            "i=0; while [ -d \"$1\" ] && [ $i -lt 1200 ]; do sleep 0.05; i=$((i + 1)); done"
        let result = await run(
            Command(
                "/bin/sh", ["-c", "(\(child)) & echo left", "sh", temp.path],
                timeout: .seconds(10)))
        expectEqual(result, ExecResult(.exited(0), stdout: "left\n"))
    }

    // The program records the SIGTERM of the timeout and goes on, so the run waits for its end. A
    // cancel then ends the wait at once. The loop of the program ends when the test removes its
    // folder.
    @MainActor
    @Test func aCancelAfterTheTimeoutEndsTheWait() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let script =
            "trap ': > \"$1/term\"' TERM; : > \"$1/mark\"; "
            + "while [ -d \"$1\" ]; do sleep 0.05; done"
        let task = start(
            Command(
                "/bin/sh", ["-c", script, "sh", temp.path], timeout: .seconds(10),
                killSignal: .terminate),
            on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { fileExists(temp.appending("mark")) })
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        try #require(await waitUntil { fileExists(temp.appending("term")) })
        task.cancel()
        // The cancel stops the reads at once, so the output can lack the last bytes.
        let result = await task.value
        expectEqual(result.end, .cancelled)
        expectEqual(result.stderr, stoppedText)
    }

    // MARK: A command that owns its process group

    // Foundation's Process starts the script in a process group of its own, which a command
    // that owns its group relies on, and the child the script leaves is in that group too.
    @MainActor
    @Test func aCommandThatOwnsItsGroupLeadsIt() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let script = leaveChild + "echo $$ > \"$1/pid\"; exec /bin/sleep 60"
        let task = start(ownGroup(script, in: temp), on: ManualClock())
        defer { task.cancel() }
        try #require(await waitUntil { pidIn(temp.appending("pid")) != nil })
        let pid = try #require(pidIn(temp.appending("pid")))
        let child = try #require(pidIn(temp.appending("child")))
        expectEqual(getpgid(pid), pid)
        expectEqual(getpgid(child), pid)
        task.cancel()
        await expectEqual(ended(task).end, .cancelled)
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    // A cancel of a command that waits for its end takes the whole group, and the result comes
    // once the script has gone.
    @MainActor
    @Test func aCancelKillsTheGroup() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let script = leaveChild + "echo $$ > \"$1/pid\"; exec /bin/sleep 60"
        let task = start(ownGroup(script, in: temp, waitsForEnd: true), on: ManualClock())
        defer { task.cancel() }
        try #require(await waitUntil { pidIn(temp.appending("pid")) != nil })
        let pid = try #require(pidIn(temp.appending("pid")))
        let child = try #require(pidIn(temp.appending("child")))
        task.cancel()
        await expectEqual(ended(task).end, .cancelled)
        #expect(isGone(pid))
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    @MainActor
    @Test func aTimeoutKillsTheGroup() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let task = start(ownGroup(leaveChild + "exec /bin/sleep 60", in: temp), on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { pidIn(temp.appending("child")) != nil })
        let child = try #require(pidIn(temp.appending("child")))
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        await expectEqual(ended(task).end, .timedOut)
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    @MainActor
    @Test func anOverflowKillsTheGroup() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let script = leaveChild + "printf \"%064d\" 0; exec /bin/sleep 60"
        let task = start(ownGroup(script, in: temp, outputLimit: 16), on: ManualClock())
        defer { task.cancel() }
        await expectEqual(ended(task).end, .overflow)
        let child = try #require(pidIn(temp.appending("child")))
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    // The script ends by itself and leaves its child running, with its output somewhere else so
    // the result doesn't wait for it. The SIGKILL to the group after the end still takes it.
    @MainActor
    @Test func aChildLeftAtTheEndIsKilled() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let script = "/bin/sleep 60 > /dev/null 2>&1 & echo $! > \"$1/child\"; exit 0"
        let task = start(ownGroup(script, in: temp), on: ManualClock())
        defer { task.cancel() }
        await expectEqual(ended(task), ExecResult(.exited(0)))
        let child = try #require(pidIn(temp.appending("child")))
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    // The child keeps the script's stdout open, which held a result until the timeout before
    // (aTimeoutStopsTheReadsOfAProgramThatLeftAChild). The clock never moves, so the result can
    // only come from the group's SIGKILL at the script's end, and it comes well before the
    // child's own sleep would have ended.
    @MainActor
    @Test func aChildHoldingStdoutDoesntHoldTheAnswer() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let task = start(ownGroup(leaveChild + "echo done", in: temp), on: ManualClock())
        defer { task.cancel() }
        let end = TaskEnd(task)
        try #require(await waitUntil(within: childGoes) { end.ended })
        await expectEqual(ended(task), ExecResult(.exited(0), stdout: "done\n"))
        let child = try #require(pidIn(temp.appending("child")))
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    // The script ignores SIGTERM and waits for its child, which it started before the trap, so
    // only a SIGTERM to the whole group can end the child while the script still runs. The
    // group's SIGKILL after the end can't stand in for it, as the script only ends at the
    // grace's SIGKILL, and the clock gets there after the child has been checked.
    @MainActor
    @Test func aSIGTERMGoesToTheWholeGroup() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let script = leaveChild + "trap '' TERM; echo $$ > \"$1/pid\"; wait; exec /bin/sleep 60"
        let task = start(ownGroup(script, in: temp, killSignal: .terminate), on: clock)
        defer { task.cancel() }
        try #require(await waitUntil { pidIn(temp.appending("pid")) != nil })
        let pid = try #require(pidIn(temp.appending("pid")))
        let child = try #require(pidIn(temp.appending("child")))
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(10))
        #expect(await waitUntil(within: childGoes) { isGone(child) })
        expectEqual(kill(pid, 0), 0)
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: Command.defaultTerminateGrace)
        await expectEqual(ended(task).end, .timedOut)
    }

    // A program that moves itself into another group of its session, here the test's own,
    // leaves nothing in the group the runner signals, so only the signal to its own pid can
    // stop it. It moves once the timeout's sleeper shows the run has checked its group.
    @MainActor
    @Test(.enabled(if: hasPerl, "Needs /usr/bin/perl"))
    func aProgramThatLeavesItsGroupStillStops() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let clock = ManualClock()
        let script = [
            #"my ($d, $g) = @ARGV;"#,
            #"for (1 .. 3000) { last if -e "$d/go"; select(undef, undef, undef, 0.02) }"#,
            #"-e "$d/go" or exit 1; setpgrp(0, $g) or exit 1;"#,
            #"open(my $f, '>', "$d/pid") or exit 1; print $f "$$\n"; close($f); sleep 60;"#,
        ].joined(separator: " ")
        let command = Command(
            "/usr/bin/perl", ["-e", script, temp.path, String(getpgrp())], waitsForEnd: true,
            ownsGroup: true)
        let task = start(command, on: clock)
        defer { task.cancel() }
        try #require(await clock.waitForSleepers(1))
        try Data().write(to: temp.url.appending(path: "go"))
        try #require(await waitUntil { pidIn(temp.appending("pid")) != nil })
        let pid = try #require(pidIn(temp.appending("pid")))
        expectEqual(getpgid(pid), getpgrp())
        let end = TaskEnd(task)
        task.cancel()
        // The wait records the issue itself, and a program nothing stopped is stopped here so
        // it doesn't sit in the test's group.
        let stopped = await waitUntil(within: childGoes) { end.ended }
        if !stopped { kill(pid, SIGKILL) }
        await expectEqual(ended(task).end, .cancelled)
        #expect(isGone(pid))
    }

    // R17: a program can end, and even be reaped, before the runner checks its group, and its
    // result stands, as the check takes ESRCH as a program that has already gone.
    @Test func aCommandThatExitsAtOnceKeepsItsResult() async {
        for _ in 0..<5 {
            let result = await run(Command("/bin/echo", ["hi"], timeout: ends, ownsGroup: true))
            expectEqual(result, ExecResult(.exited(0), stdout: "hi\n"))
        }
    }

    // started hears the pid the program itself prints, once, and a program that can't start
    // gives it nothing.
    @Test func startedGivesThePidOnce() async {
        let pids = Recorder<pid_t>()
        let result = await ProcessRunner().run(
            Command("/bin/sh", ["-c", "echo $$"], timeout: ends), started: { pids.record($0) })
        expectEqual(result.end, .exited(0))
        expectEqual(pids.values.map { "\($0)\n" }, [result.stdout])
        let none = Recorder<pid_t>()
        let missing = await ProcessRunner().run(
            Command("/bin/no-such-program", [], timeout: ends), started: { none.record($0) })
        expectEqual(missing.end, .notStarted)
        #expect(none.values.isEmpty)
    }

    // R17: ClaudeRunner holds its runner as any CommandRunner, so the real runner's own form has
    // to be the one a call through the existential reaches. A runner with only run(_:) still runs
    // the command and has no pid to give.
    @Test func startedComesThroughAnyCommandRunner() async {
        let runner: any CommandRunner = ProcessRunner()
        let pids = Recorder<pid_t>()
        let result = await runner.run(
            Command("/bin/sh", ["-c", "echo $$"], timeout: ends), started: { pids.record($0) })
        expectEqual(result.end, .exited(0))
        expectEqual(pids.values.map { "\($0)\n" }, [result.stdout])
        let plain: any CommandRunner = OnlyRun()
        let none = Recorder<pid_t>()
        let answer = await plain.run(
            Command("/bin/sh", ["-c", "exit 0"], timeout: ends), started: { none.record($0) })
        expectEqual(answer.stdout, "ran")
        #expect(none.values.isEmpty)
    }

    // A run the runner refuses for not leading its group ends notStarted, so started hears
    // nothing. Foundation always starts the program in a group of its own, so the group check
    // here says no to reach the refusal, and the runner kills the program as it would then.
    @Test func startedHearsNothingWhenTheGroupIsRefused() async {
        let pids = Recorder<pid_t>()
        let execution = Execution(
            Command("/bin/sleep", ["60"], timeout: ends, waitsForEnd: true, ownsGroup: true),
            clock: ManualClock(), started: { pids.record($0) }, groupCheck: { _ in false })
        let result = await execution.run()
        expectEqual(result, ExecResult(.notStarted, stderr: Command.groupRefusedText))
        #expect(pids.values.isEmpty)
    }

    // The group gets one SIGKILL at most. A stop's SIGKILL reaches every member while the program
    // still runs, so none goes after its end, when the pid may already be free, while a program
    // that ends by itself, or on a SIGTERM, still leaves its group the one after the end (final
    // review M4).
    @Test func theGroupGetsOneSIGKILLAtMost() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let stopped = Recorder<Int32>()
        let pids = Recorder<pid_t>()
        let execution = Execution(
            Command("/bin/sleep", ["60"], timeout: ends, waitsForEnd: true, ownsGroup: true),
            clock: ManualClock(), started: { pids.record($0) },
            groupSignal: { stopped.record($0) })
        let run = Task { await execution.run() }
        #expect(await waitUntil { !pids.values.isEmpty })
        execution.stop(.cancelled)
        await expectEqual(ended(run).end, .cancelled)
        expectEqual(stopped.values, [SIGKILL])

        let exited = Recorder<Int32>()
        let done = await Execution(
            Command("/bin/sh", ["-c", "exit 0"], timeout: ends, ownsGroup: true),
            clock: ManualClock(), groupSignal: { exited.record($0) }
        ).run()
        expectEqual(done.end, .exited(0))
        expectEqual(exited.values, [SIGKILL])

        let terminated = Recorder<Int32>()
        let marked = Recorder<pid_t>()
        let gentle = Execution(
            ownGroup("exec /bin/sleep 60", in: temp, timeout: ends, killSignal: .terminate),
            clock: ManualClock(), started: { marked.record($0) },
            groupSignal: { terminated.record($0) })
        let ending = Task { await gentle.run() }
        #expect(await waitUntil { !marked.values.isEmpty })
        gentle.stop(.timedOut)
        await expectEqual(ended(ending).end, .timedOut)
        expectEqual(terminated.values, [SIGTERM, SIGKILL])
    }

    // The task's cancel handler calls stop whenever the cancel comes, so a cancel can reach the
    // run after it has begun but before the spawn. The run then starts no program and started
    // hears nothing.
    @Test func startedHearsNothingForACancelBeforeTheSpawn() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let mark = temp.appending("ran")
        let pids = Recorder<pid_t>()
        let execution = Execution(
            Command(
                "/bin/sh", ["-c", ": > '\(mark)'"], timeout: ends, waitsForEnd: true,
                ownsGroup: true),
            clock: ManualClock(), started: { pids.record($0) })
        execution.stop(.cancelled)
        let result = await execution.run()
        expectEqual(result, ExecResult(.cancelled, stderr: stoppedText))
        #expect(pids.values.isEmpty)
        #expect(!fileExists(mark))
    }
}
