import BifrostFoundation
import BifrostModuleHostCore
import Foundation
import Synchronization

// Module jobs behind jobs.json's call. The queue, ModuleJobs, decides when each job runs and
// JobRun runs it with Bifrost's CLI in the module's own folder under the job root. A job needs
// llm-jobs, read in the same main-actor turn as it joins the queue, so a switch the user turned
// off while the call waited starts nothing, and the queue reads the module's policy again
// whenever it moves, its daily cap and the cap for all modules among it. llm-jobs turned off and
// a run's end cancel the module's jobs, running or waiting, a Remove waits for its runs to end
// before it empties its folder, and the quit ends every job and refuses any later one.
@MainActor
package final class JobsService: JobsCalls {
    // The queue, which a test can hand a job straight to.
    package let queue: ModuleJobs
    private let root: URL
    private let running: RunningJobs
    private let records: LogWriter
    private let claude: @MainActor () -> ClaudeRunner?
    private let claudeSearch: @MainActor () async -> Void
    // The modules the Event log has had a line for, saying there's no Claude Code to run their
    // jobs. One is enough, as Bifrost only looks for it as it opens.
    private var saidMissing: Set<String> = []

    // clock times a job's wait for its turn. policy gives nil for a module the queue shouldn't
    // know, which refuses its jobs, count records that one of the module's jobs started, in its
    // own count and the count for all modules before it returns, and each line a run logs goes to
    // log with the module's id in front. root is the job root, whose folders the runs use.
    package init(
        limits: CallLimits, clock: any Clock<Duration>, root: URL, links: HeimdallLinks,
        policy: @escaping @MainActor (String) -> JobPolicy?,
        count: @escaping @MainActor (String) -> Void,
        log: @escaping @Sendable (String) -> Void
    ) {
        self.root = root
        records = links.records
        claude = links.claude
        claudeSearch = links.claudeSearch
        let running = RunningJobs()
        self.running = running
        let me = ServiceRef()
        queue = ModuleJobs(
            limits: limits, clock: clock, policy: policy,
            refusal: { me.service?.noClaude(for: $0) }, count: count,
            run: { [links, running] request, module, model in
                guard let claude = await links.claude() else { return .failure(.jobFailed) }
                return await running.follow(module: module) { started in
                    await JobsService.runJob(
                        request, module: module, model: model, claude: claude, root: root,
                        limits: limits, secrets: links.secrets, started: started, log: log,
                        records: links.records)
                }
            })
        me.service = self
    }

    // Without Claude Code a job ends before it counts against the day's caps.
    private func noClaude(for module: String) -> CallRefusal? {
        guard claude() == nil else { return nil }
        if saidMissing.insert(module).inserted {
            records.record(
                LogRecord(
                    .job(of: module), fault: .outside, "A module job didn't start.",
                    why: "Bifrost can't find Claude Code.",
                    next: "Install it, then open Bifrost again."))
        }
        return .jobFailed
    }

    // The run's answer comes back as the module gets it, {"text": ...} or {"json": ...}, so one
    // that's neither can only be a run gone wrong. A module that asks as Bifrost opens waits until
    // Bifrost has looked for Claude Code, or its job would fail on a Mac that has it.
    package func job(prompt: String, input: String, json: Bool, for module: CallingModule) async
        -> Result<JobAnswer, CallRefusal>
    {
        if claude() == nil { await claudeSearch() }
        guard module.allows(.jobs) else { return .failure(.notAllowed) }
        let request = JobRequest(prompt: prompt, input: input, json: json)
        switch await queue.submit(request, module: module.id) {
        case .success(let wire):
            guard let answer = JobAnswer(wire: wire) else { return .failure(.jobFailed) }
            return .success(answer)
        case .failure(let refusal):
            return .failure(refusal)
        }
    }

    // The module's jobs that wait for Refresh, which the title bar shows.
    package func waiting(_ module: String) -> Int {
        queue.waiting(module)
    }

    // Lets the module's waiting jobs start, as the title bar's Refresh and llm-jobs-auto turned
    // on do.
    package func refresh(_ module: String) {
        queue.refresh(module)
    }

    // The CLI of every job that runs now, for the Performance panel. Each has its module's id for
    // its name, and the hub puts the module's own name in.
    package func processes() -> [ModuleProcess] {
        running.processes
    }

    // Takes the job root away with whatever the last quit left in it, which the core does before
    // heimdall.json opens, so nothing a job left behind survives.
    func emptyRoot() async {
        await Self.remove(root, of: nil, records: records)
    }

    // MARK: Lifecycle

    // A run's end cancels the module's jobs, running or waiting (user decision, 2026-12-01), and
    // a second end, as a Remove of a running module sends, finds nothing left to cancel.
    package func runEnded(module: String) {
        queue.cancel(module)
    }

    package func revoked(_ permission: ModulePermission, module: String) {
        guard permission == .jobs else { return }
        queue.cancel(module)
    }

    // The run's end has cancelled the module's jobs by now, so this waits for their runs to end
    // and only then empties the module's folder, as a run empties it again as it ends.
    package func forget(module id: String) async {
        for run in queue.runs(of: id) { _ = await run.value }
        guard ModuleManifest.isValidID(id) else { return }
        await Self.remove(
            root.appending(path: id, directoryHint: .isDirectory), of: id, records: records)
    }

    package func stopAll() {
        queue.stopAll()
    }

    // MARK: Runs and days

    // Today as yyyy-MM-dd in the Mac's time zone, the day a job counts against, for its module
    // and for all modules.
    nonisolated static func today() -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = calendar.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    // Reads Bifrost's secrets off the main actor, as they can take a moment, then runs the job.
    // Its log lines go to the Event log, each with the module's id in front.
    @concurrent
    private static func runJob(
        _ request: JobRequest, module: String, model: ModelChoice, claude: ClaudeRunner,
        root: URL, limits: CallLimits, secrets: @Sendable () -> [String],
        started: @escaping @Sendable (pid_t) -> Void, log: @escaping @Sendable (String) -> Void,
        records: LogWriter
    ) async -> Result<WireValue, CallRefusal> {
        let run = JobRun(
            claude: claude, root: root, limits: limits, records: records
        ) { log("\(module): \($0)") }
        return await run.run(
            request, module: module, model: model, secrets: secrets(), started: started)
    }

    // Takes the job folder of a module away with whatever it holds, or the folder of them all
    // with no module. A link in its place goes as a link. One that stays gets a record, as what's
    // in it came from the module.
    @concurrent
    private static func remove(_ folder: URL, of module: String?, records: LogWriter) async {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        if lstat(path, &info) == 0 {
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                let failure = FileError(error, call: .remove, path: path)
                await records.record(.jobFilesStay(of: module, failure))
                return
            }
        }
        await records.worked(.deletingJobFiles(of: module))
    }
}

// Lets the init hand the queue a closure that reaches the service, which only exists once it's
// made.
@MainActor
private final class ServiceRef {
    weak var service: JobsService?
}

// The CLIs of the module jobs that run now. A run's CLI joins once it's started and leaves as the
// run ends, on whatever thread the run is on, so the list has a lock of its own rather than the
// main actor, and a CLI can never be left on it.
final class RunningJobs: Sendable {
    private struct State {
        var next = 0
        var runs: [Int: ModuleProcess] = [:]
    }

    private let state = Mutex(State())

    // The CLIs in the order their runs began.
    var processes: [ModuleProcess] {
        state.withLock { s in s.runs.sorted { $0.key < $1.key }.map(\.value) }
    }

    // Runs the job, handing it what its CLI's start calls with the pid, and takes the CLI off the
    // list when the run's done.
    func follow<Value: Sendable>(
        module: String, _ run: (@escaping @Sendable (pid_t) -> Void) async -> Value
    ) async -> Value {
        let key = state.withLock { s in
            s.next += 1
            return s.next
        }
        defer { state.withLock { _ = $0.runs.removeValue(forKey: key) } }
        return await run { [self] pid in
            state.withLock {
                $0.runs[key] = ModuleProcess(pid: pid, module: module, name: module, kind: .job)
            }
        }
    }
}
