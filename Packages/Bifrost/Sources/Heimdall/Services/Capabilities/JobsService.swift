import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// Module jobs behind jobs.json's call. The queue, ModuleJobs, decides when each job runs and
// JobRun runs it with Bifrost's CLI in the module's own folder under the job root. A job needs
// llm-jobs, read in the same main-actor turn as it joins the queue, so a switch the user turned
// off while the call waited starts nothing, and the queue reads the module's policy again
// whenever it moves, its daily cap and the cap for all modules among it. llm-jobs turned off and
// a run's end cancel the module's jobs, running or waiting, a Remove waits for its runs to end
// before it empties its folder, and the quit ends every job and refuses any later one.
@MainActor
package final class JobsService: JobsCalls {
    // The queue, which the core's jobs still hands out until jobs' step 8 part.
    package let queue: ModuleJobs
    private let root: URL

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
        queue = ModuleJobs(
            limits: limits, clock: clock, policy: policy, count: count,
            run: { [links] request, module, model in
                guard let claude = await links.claude() else { return .failure(.jobFailed) }
                return await JobsService.runJob(
                    request, module: module, model: model, claude: claude, root: root,
                    limits: limits, secrets: links.secrets, log: log)
            })
    }

    // The run's answer comes back as the module gets it, {"text": ...} or {"json": ...}, so one
    // that's neither can only be a run gone wrong.
    package func job(prompt: String, input: String, json: Bool, for module: CallingModule) async
        -> Result<JobAnswer, CallRefusal>
    {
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

    // Takes the job root away with whatever the last quit left in it, which the core does before
    // heimdall.json opens, so nothing a job left behind survives.
    func emptyRoot() async {
        await Self.remove(root)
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
        await Self.remove(root.appending(path: id, directoryHint: .isDirectory))
    }

    package func stopAll() {
        queue.stopAll()
    }

    // MARK: Runs and days

    // Today as yyyy-MM-dd in the Mac's time zone, the day a job counts against, for its module
    // and for all modules.
    static func today() -> String {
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
        log: @escaping @Sendable (String) -> Void
    ) async -> Result<WireValue, CallRefusal> {
        let run = JobRun(claude: claude, root: root, limits: limits) { log("\(module): \($0)") }
        return await run.run(request, module: module, model: model, secrets: secrets())
    }

    // Takes a folder away with whatever it holds. A link in its place goes as a link.
    @concurrent
    private static func remove(_ folder: URL) async {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        try? FileManager.default.removeItem(atPath: path)
    }
}
