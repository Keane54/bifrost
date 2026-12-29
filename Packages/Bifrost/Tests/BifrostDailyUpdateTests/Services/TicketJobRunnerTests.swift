import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The two ticket jobs (docs/behaviour/reviews.md, "Ticket edits") with the fake claude -p in a
// test home (RunHome). The limit of 3 minutes runs on a manual clock. Safety: the fake reads and
// writes only the test home, and no test uses a real model.

// The board as the source, with update_item as the criteria's write tool.
private func ticketSettings() -> DailySettings {
    var settings = boardSettings()
    settings.mergedPrs = false
    settings.ticketEdits.tools = [.criteria: "mcp__board__update_item"]
    return settings
}

private let change = "Leave Dependabot PRs out of the rule."
private let current = "Given a PR"
private let new = "Given a PR (except Dependabot PRs)"
private let prepared = #"{"current":"Given a PR","new":"Given a PR (except Dependabot PRs)"}"#

// The arguments of the probe, as the fake logs them.
private let probe = RunArgs.inventory().joined(separator: " ")

// The settings a waiting job reads at its turn, which a test changes while it waits.
@MainActor
private final class SettingsBox {
    var value = ticketSettings()
}

// Three prepare jobs that wait in their claude runs, which takes every turn. The limit of 3
// minutes on the test clock ends them.
@MainActor
private func hangThree(_ runner: TicketJobRunner, _ home: RunHome) async throws
    -> [Task<BoardTexts, any Error>]
{
    try home.write("fake-daily-hang", "")
    let running = (1...3).map { _ in
        Task {
            try await runner.prepare(
                ticketSettings, key: "PTF-0808", field: .criteria, change: change)
        }
    }
    try #require(await home.clock.waitForSleepers(3))
    try #require(await waitUntil { home.runCalls.count == 3 })
    return running
}

// The settings of a waiting job, which records its name when its turn comes and it reads them.
@MainActor
private func named(_ name: String, _ turns: Recorder<String>) -> @MainActor () -> DailySettings {
    {
        turns.record(name)
        return ticketSettings()
    }
}

// The value of a job task, or its failure.
private func outcome<Value>(_ task: Task<Value, any Error>) async -> TicketJobFailure? {
    do {
        _ = try await task.value
        return nil
    } catch {
        return error as? TicketJobFailure
    }
}

// A job's claude run that has printed its steps and goes on until something stops it. The version
// check and the probe run as they are.
private struct CutOffRunner: CommandRunner {
    let steps: String
    let jobs = Recorder<[String]>()

    func run(_ command: Command) async -> ExecResult {
        guard command.arguments.contains("--allowedTools") else {
            return await ProcessRunner().run(command)
        }
        jobs.record(command.arguments)
        try? await Task.sleep(for: .seconds(600))
        return ExecResult(.cancelled, stdout: steps)
    }
}

private func isGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
}

@MainActor
@Suite("the ticket jobs", .testTimeLimit, .tags(.realProcess))
struct TicketJobRunnerTests {
    @Test func aSourceThatIsNotConnectedFailsBeforeTheRun() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        var settings = ticketSettings()
        settings.source = DailySource(server: "claude.ai Claude Docs", tools: docsTools)
        settings.ticketEdits.tools = [.criteria: "mcp__claude_ai_Claude_Docs__create"]
        let problem = ConnectionProblem("claude.ai Claude Docs", "needs-auth")
        await #expect(throws: TicketJobFailure.sourceUnavailable(problem)) {
            try await runner.prepare(
                { settings }, key: "PTF-0808", field: .criteria, change: change)
        }
        await #expect(throws: TicketJobFailure.sourceUnavailable(problem)) {
            try await runner.apply(
                { settings }, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        #expect(home.runCalls.isEmpty)
        expectEqual(home.calls.filter { $0 == probe }.count, 2)
        // With no board, or no tool for the field, nothing runs, not even the probe.
        var none = ticketSettings()
        none.source = DailySource()
        none.ticketEdits.tools = [:]
        await #expect(throws: TicketJobFailure.noBoard) {
            try await runner.prepare(
                { none }, key: "PTF-0808", field: .criteria, change: change)
        }
        await #expect(throws: TicketJobFailure.noTool) {
            try await runner.apply(
                ticketSettings, key: "PTF-0808", field: .title, expected: current, new: new)
        }
        expectEqual(home.calls.filter { $0 == probe }.count, 2)
    }

    // The board has another address than when it was chosen, or nobody can say where it goes. The
    // job then doesn't start, and it doesn't take another server for it.
    @Test func aBoardThatWentElsewhereFailsBeforeTheRun() async throws {
        let home = try RunHome()
        defer { home.finish() }
        try home.write("fake-daily-result.json", ticketOutput(prepared))
        let runner = home.ticketRunner()
        var settings = ticketSettings()
        settings.source.place = try listedPlace("board")
        let moved = listing.replacing("board.example.com", with: "other.example.com")
        for (text, status) in [
            ("", ConnectionProblem.unchecked), (moved, ConnectionProblem.changed),
        ] {
            try home.write("fake-mcp-list.txt", text)
            let problem = ConnectionProblem("board", status)
            await #expect(throws: TicketJobFailure.sourceUnavailable(problem)) {
                try await runner.prepare(
                    { settings }, key: "PTF-0808", field: .criteria, change: change)
            }
        }
        #expect(home.runCalls.isEmpty)
        try home.write("fake-mcp-list.txt", listing)
        _ = try await runner.prepare(
            { settings }, key: "PTF-0808", field: .criteria, change: change)
        let run = try #require(home.runCalls.first)
        #expect(run.contains(#""deniedMcpServers":[{"serverName":"plugin:slack:slack"}"#))
    }

    @Test func eachJobRunsInAPrivateFolderOfItsOwn() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let jobs = home.layout.ticketJobsFolder
        let old = (1...12).map { String(format: "20261101-0900%02d", $0) }
        for name in old {
            try FileManager.default.createDirectory(
                at: jobs.appending(path: name), withIntermediateDirectories: true)
        }
        try home.write("fake-daily-result.json", ticketOutput(prepared))
        let runner = home.ticketRunner()
        let texts = try await runner.prepare(
            ticketSettings, key: "PTF-0808", field: .criteria, change: change)
        expectEqual(texts, BoardTexts(current: current, new: new))
        _ = try await runner.prepare(
            ticketSettings, key: "PTF-0808", field: .criteria, change: change)
        // The two new folders and the 8 newest old ones stay. The runs folder isn't touched.
        let folders = home.jobFolders
        expectEqual(folders.count, 10)
        expectEqual(Array(folders.prefix(8)), Array(old.suffix(8)))
        let fresh = folders.suffix(2)
        #expect(Set(fresh).count == 2 && fresh.allSatisfy { !old.contains($0) })
        #expect(home.runFolders.isEmpty)
        let path = jobs.path(percentEncoded: false)
        expectEqual(mode(of: home.layout.folder.path(percentEncoded: false)), 0o700)
        expectEqual(mode(of: path), 0o700)
        #expect(fresh.allSatisfy { mode(of: "\(path)/\($0)") == 0o700 })
        // The version check in the job's own folder, the probe, then the job with the arguments of
        // the tools that the probe found.
        let args = TicketJobArgs.prepare(settings: ticketSettings(), inventory: inventory)
        expectEqual(Array(home.calls.prefix(2)), ["--version", probe])
        expectEqual(Set(home.versionFolders.map { ($0 as NSString).lastPathComponent }), Set(fresh))
        expectEqual(home.runCalls.first, args.joined(separator: " "))
    }

    @Test func aChangedFieldGivesChanged() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        try home.write("fake-daily-result.json", ticketOutput(#"{"outcome":"changed"}"#))
        let write = try await runner.apply(
            ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
        expectEqual(write, .changed)
        try home.write("fake-daily-result.json", writtenRun(new))
        let written = try await runner.apply(
            ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
        expectEqual(written, .written)
        let args = try #require(
            TicketJobArgs.apply(
                field: .criteria, settings: ticketSettings(), inventory: inventory))
        expectEqual(home.runCalls.last, args.joined(separator: " "))
        #expect(args.contains("mcp__board__update_item"))
        // A tool that the board no longer lists gives no job, after the probe.
        var gone = ticketSettings()
        gone.ticketEdits.tools = [.criteria: "mcp__board__set_criteria"]
        await #expect(throws: TicketJobFailure.noTool) {
            try await runner.apply(
                { gone }, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        expectEqual(home.runCalls.count, 2)
        // A failed claude gives its reason, and an answer of the wrong shape is bad.
        try home.write("fake-daily-result.json", reply("API Error: overloaded", isError: true))
        await #expect(
            throws: TicketJobFailure.claudeFailed(
                "Claude Code reported a problem: API Error: overloaded")
        ) {
            try await runner.apply(
                ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        try home.write("fake-daily-result.json", ticketOutput(prepared))
        await #expect(throws: TicketJobFailure.badResult) {
            try await runner.apply(
                ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
    }

    // The change comes from a review comment and the two texts from the ticket, so a file that one
    // of them names with an @ has to stay text: both jobs run with file mentions turned off, and
    // the words reach claude as they were written.
    @Test func aFileNamedInTheTextIsNeverReadIntoAJob() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        let named = "Add what @/some/file says, and @~/notes.txt"
        try home.write("fake-daily-result.json", ticketOutput(prepared))
        _ = try await runner.prepare(
            ticketSettings, key: "PTF-0808", field: .criteria, change: named)
        try home.write("fake-daily-result.json", writtenRun("\(named) too"))
        _ = try await runner.apply(
            ticketSettings, key: "PTF-0808", field: .criteria, expected: "First\n\(named)",
            new: "\(named) too")
        expectEqual(home.printRuns, ["stream-json 1", "json 1", "stream-json 1", "stream-json 1"])
        // Every program on the Mac can read the arguments, so the words go in on stdin only.
        #expect(!home.calls.contains { $0.contains("@/some/file") })
        let lines = home.inputs.filter { $0.hasPrefix("{") }
        try #require(lines.count == 2)
        #expect(lines[0].contains(#""change":"\#(named)""#))
        #expect(lines[1].contains(#""expected":"First\n\#(named)""#))
        #expect(lines[1].contains(#""new":"\#(named) too""#))
    }

    // An older Claude Code doesn't know the variable and ignores it without a word, so neither job
    // starts on one, nor on one whose version can't be read, and the failure says why. Not even
    // the probe runs, and no empty folder stays, as a prepare that waits comes back at each poll.
    @Test func aClaudeThatMightReadANamedFileRunsNoJob() async throws {
        let home = try RunHome()
        defer { home.finish() }
        try home.write("fake-daily-result.json", ticketOutput(prepared))
        let runner = home.ticketRunner()
        let cases: [(String, ClaudeCodeVersion?)] = [
            ("2.1.298 (Claude Code)\n", "2.1.298"), ("hello\n", nil),
        ]
        for (text, version) in cases {
            try home.write("fake-version", text)
            await #expect(throws: TicketJobFailure.claudeTooOld(version)) {
                try await runner.prepare(
                    ticketSettings, key: "PTF-0808", field: .criteria, change: change)
            }
            await #expect(throws: TicketJobFailure.claudeTooOld(version)) {
                try await runner.apply(
                    ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
            }
        }
        expectEqual(home.calls, Array(repeating: "--version", count: 4))
        #expect(home.jobFolders.isEmpty)
        try home.write("fake-version", "2.1.299 (Claude Code)\n")
        let texts = try await runner.prepare(
            ticketSettings, key: "PTF-0808", field: .criteria, change: change)
        expectEqual(texts, BoardTexts(current: current, new: new))
        expectEqual(
            TicketJobFailure.claudeTooOld("2.1.298").message,
            "Ticket edits need Claude Code 2.1.299 or later, and this Mac has 2.1.298. "
                + "Update Claude Code.")
        expectEqual(
            TicketJobFailure.claudeTooOld(nil).message,
            "Bifrost couldn't check the Claude Code version, and ticket edits need 2.1.299 "
                + "or later.")
    }

    // A refused version is there for the waiting cards, and it goes as soon as a job gets past the
    // check, while that job still runs.
    @Test func theRefusedVersionGoesWhileTheNextJobRuns() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        #expect(runner.refused == nil)
        try home.write("fake-version", "2.1.298 (Claude Code)\n")
        await #expect(throws: TicketJobFailure.claudeTooOld("2.1.298")) {
            try await runner.prepare(
                ticketSettings, key: "PTF-0808", field: .criteria, change: change)
        }
        expectEqual(runner.refused?.version, "2.1.298")
        try home.write("fake-version", "2.1.299 (Claude Code)\n")
        try home.write("fake-daily-hang", "")
        let job = Task {
            try await runner.prepare(
                ticketSettings, key: "PTF-0808", field: .criteria, change: change)
        }
        try #require(await waitUntil { home.hangingPid != nil })
        #expect(runner.refused == nil)
        job.cancel()
        await expectEqual(outcome(job), .stopped)
    }

    // Apply re-reads the field before it writes, so with no read tool it never runs, also when
    // the field has its write tool. The probe still runs, since it says which tools are there.
    @Test func anApplyWithNoReadToolRunsNothing() async throws {
        let home = try RunHome()
        defer { home.finish() }
        try home.write("fake-daily-result.json", ticketOutput(#"{"outcome":"written"}"#))
        var settings = ticketSettings()
        settings.source.tools = []
        await #expect(throws: TicketJobFailure.noTool) {
            try await home.ticketRunner().apply(
                { settings }, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        expectEqual(home.calls.filter { $0 == probe }.count, 1)
        #expect(home.runCalls.isEmpty)
    }

    // A saved write tool that deletes or removes things counts as none, so the apply job fails
    // at once and nothing runs, not even the probe.
    @Test func anApplyWithAToolThatRemovesThingsRunsNothing() async throws {
        let home = try RunHome()
        defer { home.finish() }
        var settings = ticketSettings()
        settings.ticketEdits.tools = [.criteria: "mcp__board__remove_item"]
        await #expect(throws: TicketJobFailure.noTool) {
            try await home.ticketRunner().apply(
                { settings }, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        #expect(home.calls.isEmpty)
    }

    // At most maxRunning jobs run at once, across every PR, and the prune keeps more folders
    // than that. The jobs that come while three run wait with no folder and no probe, and each
    // end hands its turn straight to the oldest job still waiting. A stop while a job waits takes
    // it out of the line, and the limit of a job only starts with its turn.
    @Test func atMostThreeJobsRunAtOnceAndTheRestTakeTurns() async throws {
        expectEqual(TicketJobRunner.maxRunning, 3)
        #expect(TicketJobRunner.keptJobs > TicketJobRunner.maxRunning)
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        let running = try await hangThree(runner, home)
        // A job reads the settings at its turn, so each waiting one records its name and the
        // jobs that had a turn then.
        let turns = Recorder<String>()
        var waiters: [Task<BoardTexts, any Error>] = []
        for (index, name) in ["A", "B", "C", "D"].enumerated() {
            waiters.append(
                Task {
                    try await runner.prepare(
                        {
                            turns.record("\(name) \(runner.runningJobs)")
                            return ticketSettings()
                        }, key: "PTF-0808", field: .criteria, change: change)
                })
            try #require(await waitUntil { runner.waiting == index + 1 })
        }
        #expect(home.clock.sleeperCount == 3 && home.jobFolders.count == 3)
        expectEqual(home.calls.filter { $0 == probe }.count, 3)
        waiters[1].cancel()
        await expectEqual(outcome(waiters[1]), .stopped)
        #expect(runner.waiting == 3 && runner.runningJobs == 3)
        // The three time out, and A, C and D each get a turn with three running. Those turns go
        // out at about the same moment and each job then carries on as its own task, so the order
        // of their settings reads isn't fixed; the next test checks the order of the turns.
        try FileManager.default.removeItem(at: home.folder.url.appending(path: "fake-daily-hang"))
        try home.write("fake-daily-result.json", ticketOutput(prepared))
        home.clock.advance(by: .seconds(180))
        for job in running { await expectEqual(outcome(job), .timeout) }
        for index in [0, 2, 3] {
            try await expectEqual(waiters[index].value, BoardTexts(current: current, new: new))
        }
        expectEqual(turns.values.sorted(), ["A 3", "C 3", "D 3"])
        #expect(runner.waiting == 0 && runner.runningJobs == 0)
        expectEqual(home.jobFolders.count, 6)
    }

    // An apply job takes the next free turn ahead of the prepare jobs that wait, since the user
    // waits on its Apply while the prepares run in the background, and among the prepares the
    // older one goes first.
    @Test func anApplyTakesTheNextTurnAheadOfWaitingPrepares() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        let running = try await hangThree(runner, home)
        let turns = Recorder<String>()
        var prepares: [Task<BoardTexts, any Error>] = []
        for (index, name) in ["A", "B"].enumerated() {
            prepares.append(
                Task {
                    try await runner.prepare(
                        named(name, turns), key: "PTF-0808", field: .criteria, change: change)
                })
            try #require(await waitUntil { runner.waiting == index + 1 })
        }
        var applies: [Task<BoardWrite, any Error>] = []
        for (index, name) in ["C", "D"].enumerated() {
            applies.append(
                Task {
                    try await runner.apply(
                        named(name, turns), key: "PTF-0808", field: .criteria,
                        expected: current, new: new)
                })
            try #require(await waitUntil { runner.waiting == index + 3 })
        }
        // The three time out and their turns go to C, D and A, ahead of B, which came before C
        // and D. Those three go out at about the same moment, so their reads come in no fixed
        // order, but B only gets a turn once one of them has run to its end.
        try FileManager.default.removeItem(at: home.folder.url.appending(path: "fake-daily-hang"))
        try home.write("fake-daily-result.json", writtenRun(new))
        home.clock.advance(by: .seconds(180))
        for job in running { await expectEqual(outcome(job), .timeout) }
        for job in applies { try await expectEqual(job.value, .written) }
        for job in prepares { await expectEqual(outcome(job), .badResult) }
        expectEqual(turns.values.dropLast().sorted(), ["A", "C", "D"])
        expectEqual(turns.values.last, "B")
        #expect(runner.waiting == 0 && runner.runningJobs == 0)
    }

    // Each freed turn goes to the oldest apply that waits, then the next apply, and only then to a
    // prepare. Stopping one hung job at a time frees one turn at a time, so which job reads the
    // settings next is fixed.
    @Test func eachFreedTurnGoesToTheOldestApplyFirst() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        let running = try await hangThree(runner, home)
        let turns = Recorder<String>()
        let prepare = Task {
            try await runner.prepare(
                named("A", turns), key: "PTF-0808", field: .criteria, change: change)
        }
        try #require(await waitUntil { runner.waiting == 1 })
        var applies: [Task<BoardWrite, any Error>] = []
        for (index, name) in ["C", "D"].enumerated() {
            applies.append(
                Task {
                    try await runner.apply(
                        named(name, turns), key: "PTF-0808", field: .criteria,
                        expected: current, new: new)
                })
            try #require(await waitUntil { runner.waiting == index + 2 })
        }
        for (index, name) in ["C", "D", "A"].enumerated() {
            running[index].cancel()
            await expectEqual(outcome(running[index]), .stopped)
            try #require(await waitUntil { turns.values.count == index + 1 })
            expectEqual(turns.values.last, name)
        }
        #expect(runner.waiting == 0 && runner.runningJobs == 3)
        for job in applies { job.cancel() }
        prepare.cancel()
        for job in applies { await expectEqual(outcome(job), .stopped) }
        await expectEqual(outcome(prepare), .stopped)
        expectEqual(runner.runningJobs, 0)
    }

    // A job reads the settings when its turn comes, not when it's asked for, so a field the user
    // switched to "No tool" while it waited fails it with noTool, and nothing runs for it.
    @Test func aJobReadsTheSettingsWhenItsTurnComes() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        let running = try await hangThree(runner, home)
        let box = SettingsBox()
        let apply = Task {
            try await runner.apply(
                { box.value }, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        let prepare = Task {
            try await runner.prepare(
                { box.value }, key: "PTF-0808", field: .criteria, change: change)
        }
        try #require(await waitUntil { runner.waiting == 2 })
        box.value.ticketEdits.tools = [:]
        home.clock.advance(by: .seconds(180))
        for job in running { await expectEqual(outcome(job), .timeout) }
        await expectEqual(outcome(apply), .noTool)
        await expectEqual(outcome(prepare), .noTool)
        #expect(home.calls.filter { $0 == probe }.count == 3 && home.jobFolders.count == 3)
        expectEqual(runner.runningJobs, 0)
    }

    // The job's word isn't enough. It says written each time here, but once the text isn't the one
    // that was approved and once there's no write at all.
    @Test func aJobThatSaysWrittenIsCheckedAgainstItsSteps() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let runner = home.ticketRunner()
        let (old, new) = ("Given a PR from here\nIt runs", "Given a PR from here\nIt runs twice")
        let cases: [(Data, BoardWrite)] = [
            (writtenRun("Given a PR from here\nIt runs once"), .unchecked),
            (ticketOutput(#"{"outcome":"written"}"#), .unchecked),
            (writtenRun(new), .written),
        ]
        for (output, write) in cases {
            try home.write("fake-daily-result.json", output)
            try await expectEqual(
                runner.apply(
                    ticketSettings, key: "PTF-0808", field: .criteria, expected: old, new: new),
                write)
        }
        expectEqual(home.runCalls.count, 3)
    }

    // A job that's cut off after its write, at its limit or at a stop, isn't one that failed with
    // nothing written, and it never got to say that the write went right.
    @Test(arguments: [false, true]) func aJobCutOffAfterItsWriteIsUnchecked(isStopped: Bool)
        async throws
    {
        let home = try RunHome()
        defer { home.finish() }
        let call = TestCall("mcp__board__update_item", ["id": "PTF-0808", "criteria": .string(new)])
        let cutOff = CutOffRunner(steps: String(decoding: ticketRun([call]), as: UTF8.self))
        let runner = TicketJobRunner(
            claude: ClaudeRunner(
                path: home.claude.path, baseEnvironment: home.claude.environment, runner: cutOff),
            layout: home.layout, clock: home.clock)
        let job = Task {
            try await runner.apply(
                ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        try #require(await waitUntil { !cutOff.jobs.values.isEmpty })
        try #require(await home.clock.waitForSleepers(1))
        if isStopped { job.cancel() } else { home.clock.advance(by: .seconds(180)) }
        try await expectEqual(job.value, .unchecked)
        expectEqual(runner.runningJobs, 0)
    }

    // The same for a job whose board refused the edit in words: it ends with no result.
    @Test func aJobThatLeavesItsResultOutAfterAWriteIsUnchecked() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let call = TestCall(
            "mcp__board__update_item", ["id": "PTF-0808", "criteria": .string(new)],
            answer: "Error: you can't edit this ticket")
        try home.write(
            "fake-daily-result.json", ticketRun([call], reply: reply("The board said no.")))
        try await expectEqual(
            home.ticketRunner().apply(
                ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new),
            .unchecked)
    }

    // A reason never holds a step, since those have the ticket's text.
    @Test func theReasonOfAFailedApplyNeverHoldsItsSteps() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let read = TestCall("mcp__board__get_item", ["id": "PTF-0808"], answer: "secret plans")
        try home.write("fake-daily-result.json", ticketRun([read]))
        try home.write("fake-daily-exit", "1")
        do {
            _ = try await home.ticketRunner().apply(
                ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
            Issue.record("The job has to fail.")
        } catch {
            guard case .claudeFailed(let reason) = error else {
                Issue.record("\(error)")
                return
            }
            #expect(reason?.contains("secret") != true && reason?.contains("tool_") != true)
        }
    }

    // The prune of the folders keeps the folder of a job that still runs, however old it is, on
    // top of the newest ones.
    @Test func theFolderOfARunningJobIsNeverPruned() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let jobs = home.layout.ticketJobsFolder
        let old = (1...12).map { String(format: "20261101-0900%02d", $0) }
        for name in old {
            try FileManager.default.createDirectory(
                at: jobs.appending(path: name), withIntermediateDirectories: true)
        }
        let now = Date(timeIntervalSince1970: 1_794_312_000)
        _ = try await RunFolders.prepare(
            in: jobs, of: home.layout, at: now, keep: 3, busy: [old[0]])
        expectEqual(home.jobFolders, [old[0]] + old.suffix(2) + [RunFolders.name(at: now)])
    }

    @Test func aJobStopsAtItsLimit() async throws {
        let home = try RunHome()
        defer { home.finish() }
        try home.write("fake-daily-hang", "")
        let runner = home.ticketRunner()
        let job = Task {
            try await runner.apply(
                ticketSettings, key: "PTF-0808", field: .criteria, expected: current, new: new)
        }
        try #require(await waitUntil { home.hangingPid != nil })
        let pid = try #require(home.hangingPid)
        try #require(await home.clock.waitForSleepers(1))
        home.clock.advance(by: .seconds(179))
        // One second before the limit the job still goes.
        expectEqual(home.clock.sleeperCount, 1)
        #expect(!isGone(pid))
        home.clock.advance(by: .seconds(1))
        await expectEqual(outcome(job), .timeout)
        // The job ends only after the program of claude ended.
        #expect(isGone(pid))
        expectEqual(
            TicketJobFailure.timeout.message,
            "Bifrost stopped the ticket job because it exceeded the time limit (3 minutes).")
    }
}
