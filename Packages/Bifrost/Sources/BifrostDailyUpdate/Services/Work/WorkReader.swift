import BifrostFoundation
import Foundation

// What a run found out about the user's day.
struct WorkReading: Sendable, Equatable {
    var pieces: [Piece] = []
    // Pieces that didn't fit among those the writer gets.
    var rest: [Piece] = []
    var since: [String: Date] = [:]
    // The tickets that the board run read, for "See what's sent".
    var tickets: [String] = []
    var notices: [DailyNotice] = []
}

// Reads the picked repositories, then GitHub, then the board, and makes the pieces of work
// (docs/behaviour/daily-update.md, "Repositories"). Git comes first, as it's the only place that
// has work nobody has seen yet. Without GitHub or the board there's still a draft, which says less.
@MainActor
struct WorkReader {
    // The board gets most of a run's time and leaves enough for the writer.
    static let boardLimit = Duration.seconds(140)
    // How far back an earlier merge is looked for in the releases.
    static let releaseWait: TimeInterval = 30 * 86400

    let claude: ClaudeRunner
    let git: WorkGit
    let hub: WorkHub
    let layout: DailyLayout
    let skills: URL
    let report: @MainActor (DailyRunEvent) -> Void
    let calendar: Calendar

    // folder is the folder of the run.
    func read(
        _ settings: DailySettings, state: DailyState, now: Date, folder: URL
    ) async throws(RunFailure) -> WorkReading {
        var reading = WorkReading()
        let input = RunInput(
            settings: settings, state: state, now: now, calendar: calendar, prs: [], tools: [])
        reading.since = input.since
        let start = input.since.values.min() ?? now
        let repos = try await repositories(settings, since: start, notices: &reading.notices)
        var builder = PieceBuilder(
            settings: settings, since: input.since, repos: repos, covered: state.covered)
        builder.hub = try await gitHub(
            settings, repos: repos, since: start, now: now, state: state,
            notices: &reading.notices)
        if settings.source.server != nil {
            let tickets = await Self.tickets(of: builder)
            do throws(RunFailure) {
                builder.board = try await board(
                    settings, tickets: tickets, since: start, folder: folder)
                reading.tickets = tickets
                report(.boardRead)
            } catch .stopped {
                throw .stopped
            } catch {
                report(.boardMissing(error))
                reading.notices.append(error.boardNotice)
            }
        }
        // Nothing could be read at all, so an empty day would be a lie.
        if repos.isEmpty && builder.board == nil { throw .reposMissing }
        let answer = await Self.build(builder)
        if Task.isCancelled { throw .stopped }
        reading.pieces = answer.pieces
        reading.rest = answer.rest
        return reading
    }

    // A big repository has thousands of branches, and each title is searched for their names, so
    // this is never on the main actor.
    @concurrent private static func build(_ builder: PieceBuilder) async -> PieceBuilder.Answer {
        builder.build()
    }

    @concurrent private static func tickets(of builder: PieceBuilder) async -> [String] {
        builder.tickets()
    }

    // MARK: - Git

    private func repositories(
        _ settings: DailySettings, since: Date, notices: inout [DailyNotice]
    ) async throws(RunFailure) -> [RepoWork] {
        // An area that's off has no draft, so its repositories stay closed.
        let off = Set(settings.areas.filter { !$0.on }.map(\.id))
        var repos: [RepoWork] = []
        var isWhole = true
        for repo in settings.repos where !(repo.area.map(off.contains) ?? false) {
            let work = await git.read(repo, since: since, emails: settings.emails)
            if Task.isCancelled { throw .stopped }
            guard let work else {
                isWhole = false
                report(.repoMissing(repo.name))
                notices.append(DailyNotice(.repoMissing, detail: repo.name))
                continue
            }
            // Two worktrees of one repository are the same repository.
            if !repos.contains(where: { $0.gitFolder == work.gitFolder }) { repos.append(work) }
        }
        if isWhole { report(.reposRead) }
        return repos
    }

    // MARK: - GitHub

    private func gitHub(
        _ settings: DailySettings, repos: [RepoWork], since: Date, now: Date, state: DailyState,
        notices: inout [DailyNotice]
    ) async throws(RunFailure) -> HubWork? {
        let names = Array(Set(repos.compactMap(\.gitHub))).sorted()
        guard settings.mergedPrs, !names.isEmpty else { return nil }
        let open = state.covered.filter {
            !$0.piece.hasEnded && now.timeIntervalSince($0.sent.date) < Self.releaseWait
        }
        let merges = open.flatMap(\.piece.merges).filter { names.contains($0.repo) }
        let answer = await hub.read(repos: names, since: since, now: now, merges: merges)
        if Task.isCancelled { throw .stopped }
        switch answer {
        case .success(let work):
            report(.pullRequestsRead)
            if work.isCut { notices.append(DailyNotice(.listCut)) }
            // GitHub leaves out one that the login can't see, and says nothing else about it.
            notices += work.missing.map { DailyNotice(.pullRequestsMissing, detail: $0) }
            return work
        case .failure(let error):
            report(.pullRequestsMissing(error))
            notices.append(DailyNotice(.pullRequestsMissing))
            return nil
        }
    }

    // MARK: - The board

    // A run of its own with the flags of the drafts from before: the connections of the daily
    // update and no other. It gives facts and writes nothing. When one of them can't be used, it
    // doesn't run with the rest.
    private func board(
        _ settings: DailySettings, tickets: [String], since: Date, folder: URL
    ) async throws(RunFailure) -> [BoardTicket] {
        let server = settings.source.server
        let inventory = await InventoryReader(claude: claude).read(
            in: folder, places: settings.isChosen(for: .dailyUpdate))
        if Task.isCancelled { throw .stopped }
        guard let inventory else { throw .claudeFailed(DailyRunner.noServers) }
        let connections = settings.connections(for: .dailyUpdate)
        if let problem = Inventory.problem(of: connections, in: inventory) {
            throw .sourceUnavailable(server: problem.name, status: problem.status)
        }
        let sources = RunArgs.sources(settings, .dailyUpdate, inventory: inventory)
        let input = BoardInput(
            you: settings.you, since: since, tickets: tickets,
            source: sources.first ?? DailySource(server: server),
            background: Array(sources.dropFirst()))
        let file = folder.appending(path: "input.json", directoryHint: .notDirectory)
        do throws(FileError) {
            try await RunFolders.write(input, to: file)
        } catch {
            throw .claudeFailed(DailyRunner.notPrepared)
        }
        let result = await claude.run(
            RunArgs.run(
                input: file, folder: folder, skills: skills, settings: settings,
                inventory: inventory, step: .board),
            directory: folder.path(percentEncoded: false), timeout: Self.boardLimit,
            killSignal: .terminate, waitsForEnd: true)
        if Task.isCancelled { throw .stopped }
        let output = Data(result.stdout.utf8)
        let reply = RunResult.reply(output)
        if let denials = reply?.denials, denials > 0 { report(.callsDenied(denials)) }
        switch result.end {
        case .exited(0) where RunResult.errorLine(reply) == nil:
            return try BoardResult.check(output, server: server).get()
        case .timedOut: throw .timeout
        case .overflow: throw .badResult
        case .cancelled: throw .stopped
        default: throw .claudeFailed(DailyRunner.reason(of: result, reply: reply))
        }
    }
}
