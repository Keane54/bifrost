import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// One module job against a fake CLI in a TemporaryFolder, never the real one. The fake writes its
// arguments and its environment (NUL apart), its stdin, its folder and a dump of every file in
// that folder to out/, leaves a file of its own behind, writes its pid, prints what it started
// with, then runs its tail, which prints a result unless a test gives another. For --version, which
// comes first, it writes only its folder to out/version. Each token is a fake made from a known
// start and repeated letters.

private let token = "ghp_" + String(repeating: "A", count: 36)
private let result = #"{"type":"result","is_error":false,"result":"hi"}"#
private let module = "notes"

private struct FakeJobCLI {
    let temp: TemporaryFolder

    var claude: String { temp.appending("bin/claude") }
    var root: URL { temp.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory) }
    var folder: String { temp.appending("jobs/bifrost-test/\(module)") }

    // leavesChild starts a sleep in the background before the tail, as a managed hook could
    // start a program of its own, and the sleep writes its pid to out/child.
    init(
        start: String = SealedEvents.start, tail: String = "printf '%s' '\(result)'",
        leavesChild: Bool = false,
        version: String = "2.1.318 (Claude Code)"
    ) throws {
        temp = try TemporaryFolder()
        for name in ["bin", "out", "home"] {
            try FileManager.default.createDirectory(
                atPath: temp.appending(name), withIntermediateDirectories: true)
        }
        let child = leavesChild ? "/bin/sleep 60 & echo $! > '\(temp.appending("out/child"))'" : ""
        let script = """
            #!/bin/sh
            [ "$1" = --version ] && /bin/pwd -P > '\(out("version"))' && echo '\(version)' && exit 0
            printf '%s\\0' "$@" > '\(out("args"))'
            /usr/bin/env -0 > '\(out("env"))'
            /bin/cat > '\(out("stdin"))'
            /bin/pwd -P > '\(out("cwd"))'
            /usr/bin/find . -type f -exec /bin/cat {} + > '\(out("dump"))'
            echo 'left by the job' > left-behind
            echo $$ > '\(out("pid"))'
            \(child)
            echo '\(start)'
            \(tail)

            """
        try script.write(toFile: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude)
    }

    func out(_ name: String) -> String { temp.appending("out/\(name)") }

    func text(_ name: String) -> String? {
        FileManager.default.contents(atPath: out(name)).map { String(decoding: $0, as: UTF8.self) }
    }

    func arguments() -> [String] { entries("args") }

    func environment() -> [String: String] {
        var env: [String: String] = [:]
        for entry in entries("env") {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            env[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return env
    }

    private func entries(_ name: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: out(name)) else { return [] }
        var parts = data.split(separator: 0, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    var pid: pid_t? { text("pid").flatMap { pid_t($0.trimmed()) } }

    var child: pid_t? { text("child").flatMap { pid_t($0.trimmed()) } }

    func jobRun(
        limits: CallLimits = .standard, clock: any Clock<Duration> = ContinuousClock(),
        log: Recorder<String>? = nil
    ) -> JobRun {
        JobRun(
            claude: runner(clock: clock), root: root, limits: limits,
            records: log.map(LogWriter.reasons) ?? .none, log: { _ in })
    }

    func runner(clock: any Clock<Duration> = ContinuousClock()) -> ClaudeRunner {
        ClaudeRunner(
            path: claude,
            baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": temp.appending("home")],
            runner: ProcessRunner(clock: clock))
    }

    func folderIsEmptyAndPrivate() throws -> Bool {
        var info = stat()
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        let contents = try FileManager.default.contentsOfDirectory(atPath: folder)
        return info.st_mode & 0o777 == 0o700 && contents.isEmpty
    }
}

private func isGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
}

// How long a test waits for a job's child to go: well short of its 60 s sleep, so a child the
// job's end didn't kill is still there when the wait ends.
private let childGoes = Duration.seconds(30)

// What the CLI prints for --version, which a job asks for before its run.
private let versionAnswer = ExecResult(.exited(0), stdout: "2.1.318 (Claude Code)\n")

// Records each job's command and answers with a result, without starting anything.
private final class RecordingRunner: CommandRunner {
    let commands = Recorder<Command>()

    func run(_ command: Command) async -> ExecResult {
        if command.arguments == ["--version"] { return versionAnswer }
        commands.record(command)
        return ExecResult(.exited(0), stdout: "\(SealedEvents.start)\n\(result)")
    }
}

// Records each job's command and answers as the runner does for a CLI that didn't start in a
// process group of its own.
private final class GroupRefusingRunner: CommandRunner {
    let commands = Recorder<Command>()

    func run(_ command: Command) async -> ExecResult {
        if command.arguments == ["--version"] { return versionAnswer }
        commands.record(command)
        return ExecResult(.notStarted, stderr: Command.groupRefusedText)
    }
}

@MainActor
@Suite("Module job run", .testTimeLimit, .tags(.realProcess))
struct JobRunTests {
    init() throws { try TestSandbox.require() }

    @Test func aJobRunsWithNoSessionAndInputOnStdin() async throws {
        let fake = try FakeJobCLI()
        defer { fake.temp.remove() }
        // Something an earlier job left behind, which the run must clear before it starts.
        try FileManager.default.createDirectory(
            atPath: fake.folder, withIntermediateDirectories: true)
        try "stale from before".write(
            toFile: "\(fake.folder)/old", atomically: true, encoding: .utf8)
        let request = JobRequest(prompt: "Summarise this.", input: "the input text 42", json: false)
        let answer = await fake.jobRun().run(
            request, module: module, model: .standard, secrets: [])
        expectEqual(answer, .success(.object(["text": .string("hi")])))
        expectEqual(fake.arguments(), SealedRun.arguments(model: .standard))
        #expect(fake.arguments().contains("--no-session-persistence"))
        #expect(fake.arguments().contains("--safe-mode"))
        #expect(fake.arguments().contains { $0.contains(#""deny":["Read(//**)"]"#) })
        #expect(fake.arguments().contains { $0.contains(#""includeGitInstructions":false"#) })
        expectEqual(fake.environment()["CLAUDE_CODE_DISABLE_FILE_MENTIONS"], "1")
        expectEqual(fake.environment()["CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS"], "1")
        expectEqual(fake.environment()["HOME"], fake.temp.appending("home"))
        expectEqual(fake.text("stdin"), JobArgs.text(request, secrets: []))
        expectEqual(fake.text("version"), fake.text("cwd"))
        let dump = try #require(fake.text("dump"))
        #expect(!dump.contains("the input text 42"))
        #expect(!dump.contains("stale from before"))
        expectEqual(
            fake.text("cwd")?.trimmed(), "\(fake.temp.realPath)/jobs/bifrost-test/\(module)")
        #expect(try fake.folderIsEmptyAndPrivate())
    }

    // An older CLI ignores the switch that turns file mentions off, so no job starts on one, nor
    // on one whose version can't be read, and the Event log says why.
    @Test func aCLIThatMightReadANamedFileRunsNoJob() async throws {
        let request = JobRequest(prompt: "Sum up @/some/file.", input: "", json: false)
        let cases = [
            (
                "2.1.298 (Claude Code)",
                "Module jobs need Claude Code 2.1.299 or later, and this Mac has 2.1.298. Update "
                    + "Claude Code."
            ),
            (
                "hello",
                "Bifrost couldn't check the Claude Code version, and module jobs need 2.1.299 or "
                    + "later."
            ),
        ]
        for (version, line) in cases {
            let fake = try FakeJobCLI(version: version)
            defer { fake.temp.remove() }
            let lines = Recorder<String>()
            let answer = await fake.jobRun(log: lines).run(
                request, module: module, model: .standard, secrets: [])
            expectEqual(answer, .failure(.jobFailed))
            expectEqual(lines.values, [line])
            #expect(fake.pid == nil && fake.text("stdin") == nil)
            #expect(try fake.folderIsEmptyAndPrivate())
        }
        let first = try FakeJobCLI(version: "2.1.299 (Claude Code)")
        defer { first.temp.remove() }
        let answer = await first.jobRun().run(
            request, module: module, model: .standard, secrets: [])
        expectEqual(answer, .success(.object(["text": .string("hi")])))
    }

    // The timeout runs on a manual clock, so a slow start on a busy host can't eat the second.
    @Test func aJobOverItsTimeIsTimedOut() async throws {
        let fake = try FakeJobCLI(tail: "exec /bin/sleep 60")
        defer { fake.temp.remove() }
        var limits = CallLimits.standard
        limits.jobRun = .seconds(1)
        let clock = ManualClock()
        let lines = Recorder<String>()
        let job = fake.jobRun(limits: limits, clock: clock, log: lines)
        let request = JobRequest(prompt: "Wait.", input: "", json: false)
        let run = Task { await job.run(request, module: module, model: .standard, secrets: []) }
        defer { run.cancel() }
        try #require(await waitUntil { fake.pid != nil })
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(1))
        await expectEqual(ended(run), .failure(.jobTimedOut))
        // The Event log says so as it does for any job that failed.
        expectEqual(lines.values.count, 1)
        #expect(isGone(try #require(fake.pid)))
        #expect(try fake.folderIsEmptyAndPrivate())
    }

    // A job whose module goes away is cancelled, and the answer only comes once the fake has gone.
    @Test func aCancelledJobEndsItsRun() async throws {
        let fake = try FakeJobCLI(tail: "exec /bin/sleep 60")
        defer { fake.temp.remove() }
        let job = fake.jobRun()
        let request = JobRequest(prompt: "Wait.", input: "", json: false)
        let run = Task { await job.run(request, module: module, model: .standard, secrets: []) }
        try #require(await waitUntil { fake.pid != nil })
        run.cancel()
        await expectEqual(ended(run), .failure(.jobCancelled))
        #expect(isGone(try #require(fake.pid)))
        #expect(try fake.folderIsEmptyAndPrivate())
    }

    // A program the CLI started, as a managed hook could, goes with a cancelled job, as the kill
    // reaches the CLI's whole process group.
    @Test func aCancelledJobLeavesNoChild() async throws {
        let fake = try FakeJobCLI(tail: "exec /bin/sleep 60", leavesChild: true)
        defer { fake.temp.remove() }
        let job = fake.jobRun()
        let request = JobRequest(prompt: "Wait.", input: "", json: false)
        let run = Task { await job.run(request, module: module, model: .standard, secrets: []) }
        defer { run.cancel() }
        try #require(await waitUntil { fake.child != nil })
        let child = try #require(fake.child)
        run.cancel()
        await expectEqual(ended(run), .failure(.jobCancelled))
        #expect(isGone(try #require(fake.pid)))
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    // The same for a job that runs over its time, on a manual clock.
    @Test func aTimedOutJobLeavesNoChild() async throws {
        let fake = try FakeJobCLI(tail: "exec /bin/sleep 60", leavesChild: true)
        defer { fake.temp.remove() }
        var limits = CallLimits.standard
        limits.jobRun = .seconds(1)
        let clock = ManualClock()
        let job = fake.jobRun(limits: limits, clock: clock)
        let request = JobRequest(prompt: "Wait.", input: "", json: false)
        let run = Task { await job.run(request, module: module, model: .standard, secrets: []) }
        defer { run.cancel() }
        try #require(await waitUntil { fake.child != nil })
        let child = try #require(fake.child)
        try #require(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(1))
        await expectEqual(ended(run), .failure(.jobTimedOut))
        #expect(await waitUntil(within: childGoes) { isGone(child) })
    }

    // The job asks for its own process group, and a CLI the runner refused for not leading one
    // fails the job with the approved line on its own, not as a job failure's detail.
    @Test func aJobThatCantLeadItsGroupSaysSo() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let refusing = GroupRefusingRunner()
        let claude = ClaudeRunner(
            path: temp.appending("bin/claude"), baseEnvironment: [:], runner: refusing)
        let root = temp.url.appending(path: "jobs", directoryHint: .isDirectory)
        let lines = Recorder<String>()
        let job = JobRun(
            claude: claude, root: root, limits: .standard, records: .reasons(lines),
            log: { _ in })
        let request = JobRequest(prompt: "Go.", input: "", json: false)
        let answer = await job.run(request, module: module, model: .standard, secrets: [])
        expectEqual(answer, .failure(.jobFailed))
        expectEqual(refusing.commands.values.map(\.ownsGroup), [true])
        expectEqual(lines.values, ["Couldn't start the module job in its own process group."])
    }

    // Explain and the writer of the Daily update refuse the same, and what counts is in
    // ExplainRunTests. The module gets nothing of the answer, however the run ended.
    @Test func aJobThatDidntStartSealedIsRefused() async throws {
        let team = #"[\#(SealedEvents.builtInPlugin),{"name":"b","source":"b@team"}]"#
        let cases = [
            (SealedEvents.start(tools: #"["Bash"]"#), 0, "started with tools: Bash."),
            (SealedEvents.start(plugins: team), 0, "started with plugins: b."),
            (SealedEvents.start(tools: #"["Bash"]"#), 1, "started with tools: Bash."),
            ("not an event", 0, "didn't say what it started with."),
        ]
        for (start, code, line) in cases {
            let fake = try FakeJobCLI(
                start: start, tail: "printf '%s' '\(result)'; exit \(code)")
            defer { fake.temp.remove() }
            let records = Recorder<LogRecord>()
            let log = LogWriter(record: { records.record($0) }, worked: { _ in })
            let job = JobRun(
                claude: fake.runner(), root: fake.root, limits: .standard, records: log,
                log: { _ in })
            let request = JobRequest(prompt: "Go.", input: "", json: false)
            let answer = await job.run(request, module: module, model: .standard, secrets: [])
            expectEqual(answer, .failure(.jobFailed), "\(start)")
            let record = try #require(records.values.first)
            #expect(records.values.count == 1 && record.fault == .outside)
            expectEqual(record.text, "A module job failed.")
            expectEqual(record.detail, "Version 2.1.318 \(line)")
            #expect(record.keepsDetailInMemory)
            #expect(try fake.folderIsEmptyAndPrivate())
        }
    }

    @Test func aFailedRunGivesAFixedRefusal() async throws {
        let filler = String(repeating: "x", count: 300)
        let fake = try FakeJobCLI(
            tail: "echo 'it broke: \(token) \(filler)' >&2; echo 'second line' >&2; exit 1")
        defer { fake.temp.remove() }
        let lines = Recorder<String>()
        let job = fake.jobRun(log: lines)
        let request = JobRequest(prompt: "Go.", input: "", json: false)
        let answer = await job.run(request, module: module, model: .standard, secrets: [])
        expectEqual(answer, .failure(.jobFailed))
        let detail = "it broke: *** " + String(repeating: "x", count: 200 - 14)
        expectEqual(lines.values, [detail])
        #expect(try fake.folderIsEmptyAndPrivate())
    }

    @Test func anAnswerThatCantBeReadSaysSo() async throws {
        let fake = try FakeJobCLI(tail: "printf 'not the result object'")
        defer { fake.temp.remove() }
        let lines = Recorder<String>()
        let job = fake.jobRun(log: lines)
        let request = JobRequest(prompt: "Go.", input: "", json: false)
        let answer = await job.run(request, module: module, model: .standard, secrets: [])
        expectEqual(answer, .failure(.jobFailed))
        expectEqual(lines.values, ["the job's answer couldn't be read."])
    }

    @Test func theJobAsksForUtilityPriority() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let recording = RecordingRunner()
        let claude = ClaudeRunner(
            path: temp.appending("bin/claude"), baseEnvironment: [:], runner: recording)
        let root = temp.url.appending(path: "jobs", directoryHint: .isDirectory)
        let job = JobRun(claude: claude, root: root, limits: .standard, log: { _ in })
        let request = JobRequest(prompt: "Use \(token).", input: "some input", json: true)
        let answer = await job.run(request, module: module, model: .opus, secrets: [])
        expectEqual(answer, .failure(.jobNotJSON))
        let command = try #require(recording.commands.values.first)
        expectEqual(recording.commands.values.count, 1)
        expectEqual(command.priority, .utility)
        expectEqual(command.input, Data(JobArgs.text(request, secrets: []).utf8))
        expectEqual(
            command.input.map { String(decoding: $0, as: UTF8.self) }?.contains(token), false)
        expectEqual(command.arguments, SealedRun.arguments(model: .opus))
        expectEqual(command.environment?["CLAUDE_CODE_DISABLE_FILE_MENTIONS"], "1")
        expectEqual(command.environment?["CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS"], "1")
        expectEqual(command.directory, temp.appending("jobs/\(module)"))
        expectEqual(command.timeout, CallLimits.standard.jobRun)
        expectEqual(command.outputLimit, CallLimits.standard.jobOutputBytes)
        expectEqual(command.killSignal, .kill)
        #expect(command.waitsForEnd)
    }
}
