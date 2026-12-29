import BifrostFoundation
import Foundation
import OSLog
import Observation

// The two locked jobs of a ticket edit on the daily update's board (docs/behaviour/reviews.md,
// "Ticket edits"). Prepare reads the field and gives its text now and after the change, and apply
// reads it again and writes the new text only if nothing changed in between. Each job, in order:
// 1. The job waits for its turn: at most maxRunning jobs run at once, across every PR, and the
//    rest wait, each end handing its turn straight to the oldest apply job that waits, or else to
//    the oldest prepare job. The user waits on an Apply, while the prepares run in the
//    background. A stop while it waits ends it with nothing run.
// 2. The wait can take minutes, so the job reads the settings only now, and fails with noBoard
//    or noTool when there's no board or its field isn't set up (DailySettings.writeTool).
// 3. A new private folder (mode 0700) under ticket-jobs/, named by the UTC start time, as a run
//    folder is. The newest keptJobs folders stay, which is more than can run at once, and the
//    folders of the jobs that run now always stay too, so no job loses its folder under it.
// 4. The version check of Claude Code, in that folder. The job's prompt holds somebody else's
//    text, and only a version that can turn file mentions off keeps an @path in it from being
//    read, so an older one, or one whose version can't be read, fails here and its empty folder
//    goes. A prepare that waits for the right version comes back at every poll, so the check is
//    ahead of the probe, which starts all of the user's MCP servers.
// 5. The probe of the MCP servers in that folder (InventoryReader), so the deny list is as new as
//    it can be. A connection of the job that isn't connected, or isn't the one that was chosen,
//    fails before claude runs, and so does a board with no read tool, or no longer the field's
//    write tool.
// 6. claude -p in the folder with TicketJobArgs and the prompt on stdin, then the check of its
//    answer (TicketJobResult).
// 7. For an apply job, the check of what it really sent to the board against the text the user
//    approved, from the steps the run printed (TicketWriteCheck). It counts as written only when
//    the job says so too. A job that failed, ran out of time or was stopped is checked as well,
//    as it can have written first.
//
// From its turn on, the job has a limit of 3 minutes on the clock, and a cancel of the caller
// stops it the same way, with stopped. The job ends only after its programs ended. It writes no
// Event log line itself, the caller does that with the failure's message.
@MainActor
@Observable
package final class TicketJobRunner {
    // The number of job folders to keep, the new one included. It has to be more than
    // maxRunning, so the prune never needs the folder of a job that runs.
    package static let keptJobs = 10
    // The most jobs that run at once. Reviews prepares the tickets of each PR in a task of its
    // own, so without this the count would grow with the PRs.
    package static let maxRunning = 3

    // The last version check, when it stopped its job, or nil once a job gets past it. A view that
    // shows it follows it, so a waiting card changes as soon as the version is right.
    package private(set) var refused: ClaudeVersionCheck?

    private let claude: ClaudeRunner
    private let layout: DailyLayout
    private let clock: any Clock<Duration>
    private static let logger = Logger(bifrost: "daily-update")
    // The jobs that have their turn now, the folders they run in, and the jobs that wait for a
    // turn, oldest first, each marked when it's an apply job.
    private var running = 0
    private var folders: Set<String> = []
    private var turns: [(id: Int, apply: Bool, wake: CheckedContinuation<Bool, Never>)] = []
    private var lastTurn = 0

    package init(claude: ClaudeRunner, layout: DailyLayout, clock: any Clock<Duration>) {
        self.claude = claude
        self.layout = layout
        self.clock = clock
    }

    // Read the field and give its whole text now and with the change made. Nothing is written.
    // settings gives the Daily update settings of now, which the job reads at its turn.
    package func prepare(
        _ settings: @MainActor () -> DailySettings, key: String, field: BoardField,
        change: String
    ) async throws(TicketJobFailure) -> BoardTexts {
        let end = await run(.prepare(key: key, field: field, change: change), settings)
        if let failure = end.failure { throw failure }
        return try TicketJobResult.prepared(Data(end.output.utf8)).get()
    }

    // Write new to the field if it still holds expected, and say how that ended by what the run
    // did as well as what it said. A failure means nothing was written as far as Bifrost can see.
    // The settings are read as for prepare.
    package func apply(
        _ settings: @MainActor () -> DailySettings, key: String, field: BoardField,
        expected: String, new: String
    ) async throws(TicketJobFailure) -> BoardWrite {
        let job = Job.apply(key: key, field: field, expected: expected, new: new)
        let end = await run(job, settings)
        let said: Result<BoardWrite, TicketJobFailure> =
            end.failure.map { .failure($0) } ?? TicketJobResult.applied(end.record.reply)
        guard let tool = end.writeTool else { return try said.get() }
        let check = TicketWriteCheck(
            key: key, field: field, tool: tool, expected: expected, new: new)
        return try await check.outcome(of: end.record, said: said).get()
    }

    // MARK: - The steps

    private enum Job {
        case prepare(key: String, field: BoardField, change: String)
        case apply(key: String, field: BoardField, expected: String, new: String)

        var isApply: Bool {
            if case .apply = self { true } else { false }
        }

        var field: BoardField {
            switch self {
            case .prepare(_, let field, _), .apply(_, let field, _, _): field
            }
        }

        // Which connections it gets.
        var kind: ConnectionJob { isApply ? .ticketChanges : .ticketPreparation }

        // Whether the settings have a board, with the job's field set up on it.
        func check(_ settings: DailySettings) throws(TicketJobFailure) {
            guard settings.source.server != nil else { throw .noBoard }
            guard settings.writeTool(for: field) != nil else { throw .noTool }
        }

        // The arguments of the job, or nil when the board in the inventory doesn't give it the
        // tools it needs.
        func args(_ settings: DailySettings, _ inventory: MCPInventory) -> [String]? {
            switch self {
            case .prepare:
                let reads = RunArgs.allowed(settings, kind, inventory: inventory)
                guard !reads.isEmpty else { return nil }
                return TicketJobArgs.prepare(settings: settings, inventory: inventory)
            case .apply(_, let field, _, _):
                return TicketJobArgs.apply(field: field, settings: settings, inventory: inventory)
            }
        }

        var prompt: String {
            switch self {
            case .prepare(let key, let field, let change):
                TicketJobArgs.preparePrompt(key: key, field: field, change: change)
            case .apply(let key, let field, let expected, let new):
                TicketJobArgs.applyPrompt(key: key, field: field, expected: expected, new: new)
            }
        }
    }

    // How a job's run ended: what a prepare printed, the steps of an apply, which can be a part of
    // them when the run was cut off, and why the job failed, or nil. writeTool: the field's, once
    // the settings were read.
    private struct JobEnd: Sendable {
        var output = ""
        var record = TicketRecord()
        var failure: TicketJobFailure?
        var writeTool: String?
    }

    // The job and the limit race in one group, as the daily update's run does: the first to end
    // wins, and the cancel of the group stops the other.
    private func run(_ job: Job, _ read: @MainActor () -> DailySettings) async -> JobEnd {
        guard await takeTurn(apply: job.isApply) else { return JobEnd(failure: .stopped) }
        defer { endTurn() }
        let settings = read()
        do throws(TicketJobFailure) {
            try job.check(settings)
        } catch {
            return JobEnd(failure: error)
        }
        let (clock, limit) = (clock, TicketJobArgs.limit)
        var end = await withTaskGroup(of: JobEnd?.self) { group in
            group.addTask {
                await self.end(job, settings)
            }
            // The limit gives nil, at its end or at a cancel.
            group.addTask {
                try? await clock.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let first { return first }
            // The limit came first, or the caller stopped the job. The run's steps up to then
            // still say whether it wrote anything.
            let late = await group.next() ?? nil
            return JobEnd(
                record: late?.record ?? TicketRecord(),
                failure: Task.isCancelled ? .stopped : .timeout)
        }
        end.writeTool = settings.writeTool(for: job.field)
        return end
    }

    private func end(_ job: Job, _ settings: DailySettings) async -> JobEnd {
        let result: ExecResult
        do throws(TicketJobFailure) {
            result = try await claudeRun(job, settings)
        } catch {
            return JobEnd(failure: error)
        }
        guard job.isApply else {
            return JobEnd(output: result.stdout, failure: Self.failure(of: result))
        }
        // The steps hold the ticket's text, so only the reply can go into a reason.
        let record = await TicketRecord.read(result.stdout)
        var reply = result
        reply.stdout = String(decoding: record.reply, as: UTF8.self)
        return JobEnd(record: record, failure: Self.failure(of: reply))
    }

    // Why a claude run that ended gave no answer, or nil.
    private static func failure(of result: ExecResult) -> TicketJobFailure? {
        if Task.isCancelled { return .stopped }
        let reply = RunResult.reply(Data(result.stdout.utf8))
        switch result.end {
        case .exited(0) where RunResult.errorLine(reply) == nil: return nil
        case .timedOut: return .timeout
        case .overflow: return .badResult
        case .cancelled: return .stopped
        default: return .claudeFailed(DailyRunner.reason(of: result, reply: reply))
        }
    }

    private func claudeRun(_ job: Job, _ settings: DailySettings) async
        throws(TicketJobFailure) -> ExecResult
    {
        let folder: URL
        do throws(FileError) {
            folder = try await RunFolders.prepare(
                in: layout.ticketJobsFolder, of: layout, at: Date(), keep: Self.keptJobs,
                busy: folders)
        } catch {
            Self.logger.error(
                "Bifrost cannot prepare a ticket job: \(error.message, privacy: .private)")
            throw .claudeFailed(DailyRunner.notPrepared)
        }
        let name = folder.lastPathComponent
        folders.insert(name)
        defer { folders.remove(name) }
        try stopIfCancelled()
        let version = await ClaudeVersion.check(
            claude, minimum: ClaudeVersionCheck.mentionsMinimum,
            directory: folder.path(percentEncoded: false))
        try stopIfCancelled()
        refused = version.ok ? nil : version
        guard version.ok else {
            await RunFolders.remove(folder)
            throw .claudeTooOld(version.version)
        }
        let inventory = await InventoryReader(claude: claude).read(
            in: folder, places: settings.isChosen(for: job.kind))
        try stopIfCancelled()
        guard let inventory else { throw .claudeFailed(DailyRunner.noServers) }
        if let problem = Inventory.problem(
            of: settings.connections(for: job.kind), in: inventory)
        {
            throw .sourceUnavailable(problem)
        }
        guard let args = job.args(settings, inventory) else { throw .noTool }
        return await claude.run(
            args, directory: folder.path(percentEncoded: false), timeout: TicketJobArgs.limit,
            killSignal: .terminate, waitsForEnd: true,
            outputLimit: job.isApply ? TicketRecord.maxOutput : RunResult.maxOutput,
            input: Data(job.prompt.utf8))
    }

    private func stopIfCancelled() throws(TicketJobFailure) {
        if Task.isCancelled { throw .stopped }
    }

    // MARK: - The turns

    // The jobs that have a turn now, and the jobs that wait for one.
    package var runningJobs: Int { running }
    package var waiting: Int { turns.count }

    // Wait for a turn to run. false: the caller stopped the job while it waited, and it never
    // got one.
    private func takeTurn(apply: Bool) async -> Bool {
        if running < Self.maxRunning {
            running += 1
            return true
        }
        lastTurn += 1
        let id = lastTurn
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    wake.resume(returning: false)
                } else {
                    turns.append((id, apply, wake))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.dropTurn(id) }
        }
    }

    // A job ended: its turn goes straight to the oldest apply job that waits, else to the oldest
    // prepare job, if there's one.
    private func endTurn() {
        guard let next = turns.firstIndex(where: { $0.apply }) ?? turns.indices.first else {
            running -= 1
            return
        }
        turns.remove(at: next).wake.resume(returning: true)
    }

    // The caller of a job that waits stopped it, so it leaves the line without a turn.
    private func dropTurn(_ id: Int) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        turns.remove(at: index).wake.resume(returning: false)
    }
}
