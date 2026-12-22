import BifrostFoundation
import BifrostSessions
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
//    it can be. A board that isn't connected fails before claude runs, and so does a board with
//    no read tool, or no longer the field's write tool.
// 6. claude -p in the folder with TicketJobArgs, then the check of its answer (TicketJobResult).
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
        let output = try await run(.prepare(key: key, field: field, change: change), settings)
        return try TicketJobResult.prepared(output).get()
    }

    // Write new to the field if it still holds expected. changed: it didn't, and nothing was
    // written. The settings are read as for prepare.
    package func apply(
        _ settings: @MainActor () -> DailySettings, key: String, field: BoardField,
        expected: String, new: String
    ) async throws(TicketJobFailure) -> BoardWrite {
        let job = Job.apply(key: key, field: field, expected: expected, new: new)
        return try TicketJobResult.applied(try await run(job, settings)).get()
    }

    // MARK: - The steps

    private enum Job {
        case prepare(key: String, field: BoardField, change: String)
        case apply(key: String, field: BoardField, expected: String, new: String)

        var isApply: Bool {
            if case .apply = self { true } else { false }
        }

        // The board of the settings, when the job's field is set up on it.
        func board(in settings: DailySettings) throws(TicketJobFailure) -> String {
            guard let board = settings.source.server else { throw .noBoard }
            let field =
                switch self {
                case .prepare(_, let field, _), .apply(_, let field, _, _): field
                }
            guard settings.writeTool(for: field) != nil else { throw .noTool }
            return board
        }

        // The arguments of the job, or nil when the board in the inventory doesn't give it the
        // tools it needs.
        func args(_ settings: DailySettings, _ inventory: MCPInventory) -> [String]? {
            switch self {
            case .prepare(let key, let field, let change):
                guard !RunArgs.allowed(settings, inventory: inventory).isEmpty else { return nil }
                return TicketJobArgs.prepare(
                    key: key, field: field, change: change, settings: settings,
                    inventory: inventory)
            case .apply(let key, let field, let expected, let new):
                return TicketJobArgs.apply(
                    key: key, field: field, expected: expected, new: new, settings: settings,
                    inventory: inventory)
            }
        }
    }

    // The output of the job's claude run. The job and the limit race in one group, as the daily
    // update's run does: the first to end wins, and the cancel of the group stops the other.
    private func run(_ job: Job, _ read: @MainActor () -> DailySettings)
        async throws(TicketJobFailure) -> Data
    {
        guard await takeTurn(apply: job.isApply) else { throw .stopped }
        defer { endTurn() }
        let settings = read()
        let board = try job.board(in: settings)
        let (clock, limit) = (clock, TicketJobArgs.limit)
        let first = await withTaskGroup(of: Result<Data, TicketJobFailure>?.self) { group in
            group.addTask {
                await self.outputResult(job, settings, board: board)
            }
            // The limit gives nil, at its end or at a cancel.
            group.addTask {
                try? await clock.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        // No output: the limit came first, or the caller stopped the job.
        let outcome = first ?? .failure(Task.isCancelled ? .stopped : .timeout)
        return try outcome.get()
    }

    private func outputResult(_ job: Job, _ settings: DailySettings, board: String) async
        -> Result<Data, TicketJobFailure>
    {
        do throws(TicketJobFailure) {
            return .success(try await output(job, settings, board: board))
        } catch {
            return .failure(error)
        }
    }

    private func output(_ job: Job, _ settings: DailySettings, board: String) async
        throws(TicketJobFailure) -> Data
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
        let inventory: MCPInventory?
        do throws(ActionRefusal) {
            inventory = try await InventoryReader(claude: claude).read(in: folder)
        } catch {
            throw .claudeFailed(error.message)
        }
        try stopIfCancelled()
        guard let inventory else { throw .claudeFailed(DailyRunner.noServers) }
        if let status = Inventory.problem(of: board, in: inventory) {
            throw .sourceUnavailable(status)
        }
        guard let args = job.args(settings, inventory) else { throw .noTool }
        let result = await claude.run(
            args, directory: folder.path(percentEncoded: false), timeout: TicketJobArgs.limit,
            killSignal: .terminate, waitsForEnd: true)
        try stopIfCancelled()
        let output = Data(result.stdout.utf8)
        let reply = RunResult.reply(output)
        switch result.end {
        case .exited(0) where RunResult.errorLine(reply) == nil: return output
        case .timedOut: throw .timeout
        case .overflow: throw .badResult
        case .cancelled: throw .stopped
        default: throw .claudeFailed(DailyRunner.reason(of: result, reply: reply))
        }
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
