import BifrostFoundation
import Foundation
import OSLog

// The run that writes the drafts of the Daily update (docs/behaviour/daily-update.md, "The run").
// One run, in this order:
// 1. With no ticket source and no merged PRs there is nothing to read.
// 2. A new folder under runs/ with mode 0700, named by the UTC start time. The newest keptRuns
//    folders stay.
// 3. The merged PRs through gh, when the setting is on. With a board to read, a failure costs the
//    drafts only the PRs, and they say so. With none, the run fails before claude runs.
// 4. The probe of the MCP servers (InventoryReader). It comes after gh, so its tool list is as
//    new as it can be: the deny list of the run comes from it. A source that is not connected
//    is left out when there are merged PRs to write from, and the drafts say so. With none, the
//    run fails before claude runs.
// 5. input.json (mode 0600) in the folder, then claude -p in the folder with RunArgs.run and no
//    stdin. The run has no tool that writes.
// 6. The check of the output (RunResult).
//
// The owner starts one run at a time (DailyUpdateService). The whole run has a limit of 5 minutes
// on the clock; at the limit the run stops its program and fails with timeout. A cancel of the
// caller stops the run in the same way, and the run fails with stopped. A stopped run is no
// result: it writes no line. The run ends only after its programs ended, so a second run never
// starts while claude of the first still runs.
//
// That's the run of somebody who hasn't picked a repository. With one picked, steps 3 to 6 are
// WorkReader, which reads Git, GitHub and the board, and DraftWriter, which has the drafts written
// from what it found.
//
// report gets the start, the end and each failure, and the two notices of a run (the tool calls
// that the permissions refused, and the PRs that gh could not read). The app writes them to the
// Event log. The run never shows in the Overview: it is no session.
@MainActor
package final class DailyRunner {
    package static let limit = Duration.seconds(300)
    // The number of run folders to keep, the new one included.
    package static let keptRuns = 10

    // The short reasons of a claude failure that Bifrost found itself.
    nonisolated static let notPrepared = "Bifrost couldn't prepare the run."
    static let noServers = "Bifrost couldn't read your MCP servers."
    static let signalled = "Something stopped it before it finished."

    private let claude: ClaudeRunner
    private let gh: GHCommand
    private let git: WorkGit
    private let layout: DailyLayout
    private let writerFolder: URL
    private let skills: URL
    private let report: @MainActor (DailyRunEvent) -> Void
    private let clock: any Clock<Duration>
    private let calendar: Calendar
    private static let logger = Logger(bifrost: "daily-update")

    // skills is the skills plugin folder of the app. calendar gives the days and the time zone
    // of the periods of the areas; a test pins it. writerFolder is the empty folder that the writer
    // runs in, and a suggestion of the style gets one beside it. It isn't in the layout, as the
    // agent can tell its model where it runs and the home folder has the name of the user's account
    // in it.
    package init(
        claude: ClaudeRunner, gh: GHCommand, git: WorkGit, layout: DailyLayout, writerFolder: URL,
        skills: URL, report: @escaping @MainActor (DailyRunEvent) -> Void,
        clock: any Clock<Duration>, calendar: Calendar = .autoupdatingCurrent
    ) {
        self.claude = claude
        self.gh = gh
        self.git = git
        self.layout = layout
        self.writerFolder = writerFolder
        self.skills = skills
        self.report = report
        self.clock = clock
        self.calendar = calendar
    }

    // Run with the settings and the state of now. The state gives the last send of each area. With
    // keepsAreas, work that's behind a draft already stays in the area of that draft.
    package func run(
        _ settings: DailySettings, state: DailyState, now: Date, keepsAreas: Bool = false
    ) async throws(RunFailure) -> DailyResult {
        report(.started)
        let (clock, limit) = (clock, Self.limit)
        // The draft and the limit race in one group: the first that ends wins, and the cancel of
        // the group stops the other. The cancel sends the kill signal to the program of the run,
        // and each program of the run waits for its end (Command.waitsForEnd): after a SIGTERM,
        // at most the grace and then SIGKILL. The group waits for the draft, so the run ends only
        // after its programs ended. A cancel of the caller cancels the group in the same way.
        let first = await withTaskGroup(of: Result<DailyResult, RunFailure>?.self) { group in
            group.addTask {
                await self.draftResult(settings, state: state, now: now, keepsAreas: keepsAreas)
            }
            // The limit gives nil, at its end or at a cancel.
            group.addTask {
                try? await clock.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            // At the limit, a draft that only lacked a last look at its sentences is still there.
            if first == nil, !Task.isCancelled {
                let late = await group.next() ?? nil
                if case .success? = late { return late }
            }
            return first
        }
        // No draft result: the limit came first, or the caller stopped the run.
        let outcome = first ?? .failure(Task.isCancelled ? .stopped : .timeout)
        switch outcome {
        case .success(let result):
            report(.finished)
            return result
        case .failure(.stopped):
            throw .stopped
        case .failure(let failure):
            report(.failed(failure))
            throw failure
        }
    }

    // MARK: - The steps

    // The draft as a value, so the group of the run can race it with the limit.
    private func draftResult(
        _ settings: DailySettings, state: DailyState, now: Date, keepsAreas: Bool
    ) async -> Result<DailyResult, RunFailure> {
        do throws(RunFailure) {
            return .success(
                try await draft(settings, state: state, now: now, keepsAreas: keepsAreas))
        } catch {
            return .failure(error)
        }
    }

    private func draft(
        _ settings: DailySettings, state: DailyState, now: Date, keepsAreas: Bool
    ) async throws(RunFailure) -> DailyResult {
        // Somebody who picked repositories gets a draft of what they did in them. The rest of this
        // is for everybody else.
        if !settings.repos.isEmpty {
            return try await fromWork(settings, state: state, now: now, keepsAreas: keepsAreas)
        }
        let server = settings.source.server
        if server == nil && !settings.mergedPrs { throw .nothingToRead }
        let folder: URL
        let skills: URL
        do throws(FileError) {
            folder = try await RunFolders.prepare(
                in: layout.runsFolder, of: layout, at: now, keep: Self.keptRuns)
            skills = try await RunFolders.real(self.skills)
        } catch {
            Self.logger.error(
                "Bifrost cannot prepare the Daily update run: \(error.message, privacy: .private)")
            throw .claudeFailed(Self.notPrepared)
        }
        try stopIfCancelled()
        let found = try await mergedPRs(settings, state: state, now: now)
        let prs = found ?? []
        let inventory = await InventoryReader(claude: claude).read(
            in: folder, places: server != nil && settings.isChosen(for: .dailyUpdate))
        try stopIfCancelled()
        guard let inventory else { throw .claudeFailed(Self.noServers) }
        var settings = settings
        var notices = found == nil ? [DailyNotice(.pullRequestsMissing)] : []
        let connections = settings.connections(for: .dailyUpdate)
        if let problem = Inventory.problem(of: connections, in: inventory) {
            let failure = RunFailure.sourceUnavailable(
                server: problem.name, status: problem.status)
            if prs.isEmpty { throw failure }
            report(.boardMissing(failure))
            notices.append(failure.boardNotice)
            // Without a server the run has no connection at all, and not the rest of them.
            settings.source = DailySource(place: settings.source.place)
        } else if server != nil {
            report(.boardRead)
        }
        let sources = RunArgs.sources(settings, .dailyUpdate, inventory: inventory)
        let input = RunInput(
            settings: settings, state: state, now: now, calendar: calendar, prs: prs,
            tools: sources.first?.tools ?? [], background: Array(sources.dropFirst()))
        let file = folder.appending(path: "input.json", directoryHint: .notDirectory)
        do throws(FileError) {
            try await RunFolders.write(input, to: file)
        } catch {
            Self.logger.error(
                "Bifrost cannot write the Daily update input: \(error.message, privacy: .private)")
            throw .claudeFailed(Self.notPrepared)
        }
        let args = RunArgs.run(
            input: file, folder: folder, skills: skills, settings: settings, inventory: inventory)
        let result = await claude.run(
            args, directory: folder.path(percentEncoded: false), timeout: Self.limit,
            killSignal: .terminate, waitsForEnd: true)
        try stopIfCancelled()
        var drafts = try read(result, input: input)
        drafts.notices = notices
        return drafts
    }

    // MARK: - From the picked repositories

    // The drafts out of the pieces of work: Git, GitHub and the board are read, then the writer
    // gets the pieces as text.
    private func fromWork(
        _ settings: DailySettings, state: DailyState, now: Date, keepsAreas: Bool
    ) async throws(RunFailure) -> DailyResult {
        let folder: URL
        let skills: URL
        do throws(FileError) {
            folder = try await RunFolders.prepare(
                in: layout.runsFolder, of: layout, at: now, keep: Self.keptRuns)
            skills = try await RunFolders.real(self.skills)
        } catch {
            Self.logger.error(
                "Bifrost can't prepare the Daily update run: \(error.message, privacy: .private)")
            throw .claudeFailed(Self.notPrepared)
        }
        try stopIfCancelled()
        let reader = WorkReader(
            claude: claude, git: git, hub: WorkHub(gh: gh), layout: layout, skills: skills,
            report: report, calendar: calendar)
        let reading = try await reader.read(settings, state: state, now: now, folder: folder)
        try stopIfCancelled()
        let areas = settings.areas.filter(\.on)
        let template = DraftTemplate(settings.format.template)
        // What the user left out today isn't sent, and stays on the list beside the draft.
        let out = Set(state.leftOut)
        var pieces = reading.pieces.filter { !out.contains($0.id) }
        if keepsAreas {
            for index in pieces.indices where pieces[index].area == nil {
                pieces[index].area = areas.first { area in
                    state.work[area.id]?.pieces.contains { $0.isSame(as: pieces[index]) } == true
                }?.id
            }
        }
        let notes = state.notes.filter { note in areas.contains { $0.id == note.area } }
        let input = WriterInput(
            .draft, settings: settings, areas: areas, pieces: pieces, isLonger: state.isLonger)
        var work: [String: AreaWork] = [:]
        var day = DayWork()
        var sent: [String] = []
        if input.pieces.isEmpty {
            // Nothing happened, and asking an agent wouldn't change that.
            day.isEmpty = reading.pieces.isEmpty && notes.isEmpty
            for area in areas {
                work[area.id] = AreaWork(sentences: DraftBuilder.quiet(template.headings))
            }
        } else {
            let written = try await writer(skills, in: writerFolder).write(
                input, model: settings.model, refused: state.refusedAgent)
            sent = written.sent
            for area in areas { work[area.id] = written.builder.work(of: area.id) }
            day.unplaced = written.builder.pieces.filter { $0.area == nil }
        }
        // What the user typed in goes in as they typed it, and the agent doesn't get it.
        for note in notes where !out.contains(note.id) {
            guard let area = note.area else { continue }
            work[area]?.pieces.append(note)
            work[area]?.add(notes: [
                DraftSentence(id: note.id, heading: 0, text: note.what, work: [note.id])
            ])
        }
        for piece in (reading.pieces + notes).filter({ out.contains($0.id) }) + reading.rest {
            if let area = piece.area, work[area] != nil {
                work[area]?.pieces.append(piece)
            } else {
                day.unplaced.append(piece)
            }
        }
        day.tickets = reading.tickets
        var result = DailyResult(
            areas: areas.map { area in
                let own = work[area.id] ?? AreaWork()
                return DailyAreaResult(
                    id: area.id, moved: !own.pieces.isEmpty, items: own.pieces.map(\.item),
                    draft: template.draft(own.sentences), work: own)
            }, unplaced: day.unplaced.map(\.item), since: reading.since, notices: reading.notices)
        result.day = day
        result.sent = sent
        return result
    }

    private func writer(_ skills: URL, in folder: URL) -> DraftWriter {
        DraftWriter(
            run: WriterRun(claude: claude, folder: folder), skills: skills, report: report)
    }

    // Write an area again from the work that's behind its draft, or only one heading of it. Nothing
    // is read for it. leftOut has the IDs of the pieces that stay out.
    package func rewrite(
        _ settings: DailySettings, area: WorkArea, heading: Int?, work: AreaWork,
        leftOut: [String], isLonger: Bool, refused: String?
    ) async throws(RunFailure) -> (work: AreaWork, sent: [String]) {
        let pieces = work.pieces.filter { !leftOut.contains($0.id) && $0.kind != .said }
        // With only the user's own words in it, there's nothing to write again.
        if pieces.isEmpty { return (work, []) }
        let part = work.sentences.filter { heading == nil || $0.heading == heading }
        var task = WriterInput.Task.draft
        if let heading {
            let before = part.filter { !work.isNote($0) }.map(\.text)
            task = .part(area: area.id, heading: heading, before: before)
        }
        let input = WriterInput(
            task, settings: settings, areas: [area],
            pieces: Array(pieces.prefix(PieceBuilder.most)), isLonger: isLonger)
        do throws(RunFailure) {
            let written = try await writer(skills, in: writerFolder).write(
                input, model: settings.model, refused: refused)
            var new = written.builder.work(of: area.id, only: heading)
            new.add(notes: part.filter(work.isNote))
            // The list stays as long as it was.
            new.pieces = work.pieces
            report(.rewritten)
            return (new, written.sent)
        } catch {
            report(.rewriteFailed(error))
            throw error
        }
    }

    // A suggestion for "How you write", from the user's examples.
    package func suggestStyle(
        _ settings: DailySettings, refused: String?
    ) async throws(RunFailure) -> String {
        do throws(RunFailure) {
            // A draft can be on its way, and each run clears its folder first.
            let folder = writerFolder.appendingPathExtension("style")
            let style = try await writer(skills, in: folder).style(
                from: settings.allExamples, model: settings.model, refused: refused)
            report(.styleMade)
            return style
        } catch {
            report(.styleFailed(error))
            throw error
        }
    }

    // MARK: - From the board and the merged PRs

    // The merged PRs since the earliest start of the areas, or none when the setting is off. When
    // gh fails it's nil, and with no board to read either, there's nothing to write from.
    private func mergedPRs(_ settings: DailySettings, state: DailyState, now: Date) async
        throws(RunFailure) -> [MergedPR]?
    {
        guard settings.mergedPrs else { return [] }
        let since = RunInput.earliestSince(settings, state: state, now: now, calendar: calendar)
        let answer = await MergedPRsReader(gh: gh).read(since: since)
        try stopIfCancelled()
        switch answer {
        case .success(let prs):
            report(.pullRequestsRead)
            return prs
        case .failure(let error):
            guard settings.source.server != nil else { throw .gitHubMissing(error) }
            report(.pullRequestsMissing(error))
            return nil
        }
    }

    // The result of the output of claude.
    private func read(_ result: ExecResult, input: RunInput) throws(RunFailure) -> DailyResult {
        let output = Data(result.stdout.utf8)
        let reply = RunResult.reply(output)
        if let denials = reply?.denials, denials > 0 { report(.callsDenied(denials)) }
        switch result.end {
        case .exited(0) where RunResult.errorLine(reply) == nil:
            return try RunResult.check(output, input: input).get()
        case .timedOut: throw .timeout
        case .overflow: throw .badResult
        case .cancelled: throw .stopped
        default: throw .claudeFailed(Self.reason(of: result, reply: reply))
        }
    }

    // The short reason of a failed claude: a fixed text for a signal, then the reason of an
    // error reply, then the text of the output. A JSON reply with no error reason is no text for
    // the user, so the reason does not use it.
    static func reason(of result: ExecResult, reply: ClaudeReply?) -> String {
        if case .signal = result.end { return signalled }
        if let line = RunResult.errorLine(reply) {
            return ClaudeFailure(ExecResult(result.end, stdout: line)).message
        }
        let stdout = reply == nil ? result.stdout : ""
        return ClaudeFailure(
            ExecResult(result.end, stdout: stdout, stderr: result.stderr)
        ).message
    }

    private func stopIfCancelled() throws(RunFailure) {
        if Task.isCancelled { throw .stopped }
    }
}

// The folders of the runs: runs/<UTC start time>, for example runs/20261118-093000, with mode
// 0700, and the ticket jobs' folders in ticket-jobs/ the same way. The names sort in the order of
// time. A name that is taken gets a number: -2, -3 and so on. Only the folders with such a name
// are removed, never the new one or a busy one.
enum RunFolders {
    private static let maxTries = 100
    private static let logger = Logger(bifrost: "daily-update")

    // Make the Daily update folder and runs (a folder in it, mode 0700 for both), and a new
    // folder in runs for a run at now. Remove the oldest run folders there, so keep folders stay,
    // and give the real path of the new folder. busy names the folders of jobs that still run,
    // which stay on top of the keep, however old they are.
    @concurrent static func prepare(
        in runs: URL, of layout: DailyLayout, at now: Date, keep: Int, busy: Set<String> = []
    ) async throws(FileError) -> URL {
        try await BlockingExecutor.run { () throws(FileError) -> URL in
            try PrivateFolder.make(layout.folder)
            try PrivateFolder.make(runs)
            let run = try newFolder(in: runs, base: name(at: now))
            prune(runs, keeping: busy.union([run]), keep: keep)
            return try realFolder(runs.appending(path: run, directoryHint: .isDirectory))
        }
    }

    // Remove the folder of a run that never started. One that can't go is pruned later.
    @concurrent static func remove(_ folder: URL) async {
        await BlockingExecutor.run { try? FileManager.default.removeItem(at: folder) }
    }

    // The real path of a folder that's there, such as the skills folder.
    @concurrent static func real(_ folder: URL) async throws(FileError) -> URL {
        try await BlockingExecutor.run { () throws(FileError) -> URL in try realFolder(folder) }
    }

    // Write the input file with mode 0600.
    @concurrent static func write(
        _ input: some Encodable & Sendable, to file: URL
    ) async throws(FileError) {
        try await BlockingExecutor.run { () throws(FileError) in
            do {
                try JSONFile.write(JSONFile.encode(input), to: file)
            } catch {
                throw FileError(error, call: .save, path: file.path(percentEncoded: false))
            }
        }
    }

    // The name of the folder of a run at the time: its UTC date and time.
    static func name(at date: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let parts = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d", parts.year ?? 0, parts.month ?? 0,
            parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    // True for the name of a run folder.
    static func isRunName(_ name: String) -> Bool {
        name.wholeMatch(of: /\d{8}-\d{6}(-\d+)?/) != nil
    }

    private static func newFolder(in runs: URL, base: String) throws(FileError) -> String {
        for number in 1...maxTries {
            let name = number == 1 ? base : "\(base)-\(number)"
            let path = runs.appending(path: name).path(percentEncoded: false)
            if mkdir(path, 0o700) == 0 {
                // The mask of the process can take bits away, never add them.
                if chmod(path, 0o700) != 0 {
                    throw .system(.setPermissions, path: path, code: errno)
                }
                return name
            }
            let code = errno
            if code != EEXIST { throw .system(.createFolder, path: path, code: code) }
        }
        throw .other("Bifrost found no free name for the run folder.")
    }

    // Remove the oldest run folders, so keep folders stay with the new one. The folders in kept
    // (the new one and the busy ones) always stay. A failure goes to the log only: the run goes
    // on.
    private static func prune(_ runs: URL, keeping kept: Set<String>, keep: Int) {
        let manager = FileManager.default
        let path = runs.path(percentEncoded: false)
        do {
            let names = try manager.contentsOfDirectory(atPath: path)
                .filter { !kept.contains($0) && isRunName($0) }.sorted()
            for name in names.dropLast(max(keep - 1, 0)) {
                try manager.removeItem(at: runs.appending(path: name))
            }
        } catch {
            let reason = ErrorText.of(error)
            logger.error(
                "Bifrost cannot remove old Daily update run folders: \(reason, privacy: .private)")
        }
    }

    // The real path of a folder, or a failure when nothing is there.
    private static func realFolder(_ folder: URL) throws(FileError) -> URL {
        let path = folder.path(percentEncoded: false)
        guard let real = RealPath.of(path) else { throw .system(.check, path: path, code: ENOENT) }
        return URL(filePath: real, directoryHint: .isDirectory)
    }
}
