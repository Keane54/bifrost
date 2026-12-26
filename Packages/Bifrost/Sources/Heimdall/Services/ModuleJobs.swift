import BifrostFoundation
import BifrostModuleHostCore
import Observation
import Synchronization

// What the queue reads about a module when one of its jobs asks to start: whether it holds
// llm-jobs, whether llm-jobs-auto lets its jobs start without a Refresh, the model and daily cap
// it has, how many jobs it's started today, and the daily cap for all modules with how many jobs
// every module together has started today. A policy that leaves the last two out puts no cap on
// all modules.
package struct JobPolicy: Sendable, Equatable {
    package var allowed: Bool
    package var auto: Bool
    package var model: ModelChoice
    package var cap: Int
    package var usedToday: Int
    package var capInAll: Int = .max
    package var usedTodayInAll: Int = 0
}

// Decides when each module job runs. A job needs llm-jobs, room under its module's daily cap and
// then room under the daily cap for all modules, so a module that's used its own jobs hears
// job-cap-reached even once the cap for all modules is reached too. It then waits for Refresh
// unless the module has llm-jobs-auto, then for a place: jobsPerModule for its module and
// jobsInAll across modules. A freed place goes to the module that started a job least recently,
// and a module's own jobs go in the order they came, so two busy modules can't keep a third one
// waiting. One that's waited jobWait in all is cancelled. The policy is read again whenever the
// queue moves, so a permission removed while a job waits ends it and llm-jobs-auto turned on or
// off frees it or sends it back to wait for Refresh. A job only counts against the caps once it
// starts, so usedToday and usedTodayInAll hold every job that's started today. When a job is
// asked for, the module's own waiting jobs count against its cap too, but only started jobs count
// against the cap for all modules, so one module's queue can't hold every other module's room,
// and start checks both caps again before a job takes its place. One that has nothing to run it
// ends there and never counts.
@MainActor
@Observable
package final class ModuleJobs {
    private struct Job {
        let id: Int
        let module: String
        let request: JobRequest
        let wake: JobWake
        // Free to start once there's a place: Refresh was pressed for it, or the module had
        // llm-jobs-auto when the policy was last read.
        var ready: Bool
        var clicked = false
        // The run, once the job has started and holds a place.
        var run: Task<Result<WireValue, CallRefusal>, Never>?
        // cancel or stopAll ended the run, so the caller gets job-cancelled whatever it answered.
        var cancelled = false
    }

    private var jobs: [Job] = []
    // Set by stopAll, as Bifrost quits, and from then on every job is refused.
    private var stopped = false
    @ObservationIgnored private var nextID = 0
    // When each module last started a job, as a count of starts, which decides whose turn it is.
    @ObservationIgnored private var starts = 0
    @ObservationIgnored private var lastStart: [String: Int] = [:]
    // Each waiting job's jobWait timer.
    @ObservationIgnored private var timers: [Int: Task<Void, Never>] = [:]

    private let limits: CallLimits
    private let clock: any Clock<Duration>
    private let policy: @MainActor (String) -> JobPolicy?
    private let refusal: @MainActor (String) -> CallRefusal?
    private let count: @MainActor (String) -> Void
    private let run:
        @Sendable (JobRequest, String, ModelChoice) async -> Result<WireValue, CallRefusal>

    // policy gives nil for a module the queue shouldn't know, which refuses its jobs. refusal gives
    // what ends a job whose turn has come while there's nothing to run it with. count records that
    // one of the module's jobs started, in the module's count and the count for all modules before
    // it returns, and run runs a job with the model it's given.
    package init(
        limits: CallLimits, clock: any Clock<Duration>,
        policy: @escaping @MainActor (String) -> JobPolicy?,
        refusal: @escaping @MainActor (String) -> CallRefusal? = { _ in nil },
        count: @escaping @MainActor (String) -> Void,
        run: @escaping @Sendable (JobRequest, String, ModelChoice) async
            -> Result<WireValue, CallRefusal>
    ) {
        self.limits = limits
        self.clock = clock
        self.policy = policy
        self.refusal = refusal
        self.count = count
        self.run = run
    }

    // Waits for the job's turn, then runs it. A cancel of the calling task ends the wait at once,
    // or cancels the run, which answers once the CLI has gone, and either way gives job-cancelled.
    package func submit(_ request: JobRequest, module: String) async
        -> Result<WireValue, CallRefusal>
    {
        guard !stopped, !Task.isCancelled else { return .failure(.jobCancelled) }
        guard let policy = policy(module), policy.allowed else { return .failure(.notAllowed) }
        // A job that's started is already in usedToday, so the module's own waiting jobs are
        // added for its cap. The cap for all modules counts only what's started, so jobs another
        // module has waiting, maybe for a Refresh that never comes, can't hold this one back, and
        // start checks that cap again as each job's turn comes.
        guard Self.adding(policy.usedToday, queued(module)) < policy.cap else {
            return .failure(.jobCapReached)
        }
        guard policy.usedTodayInAll < policy.capInAll else {
            return .failure(.bifrostJobCapReached)
        }
        nextID += 1
        let id = nextID
        let wake = JobWake()
        jobs.append(Job(id: id, module: module, request: request, wake: wake, ready: policy.auto))
        startNext()
        if let job = job(id), job.run == nil { startTimer(id) }
        let outcome = await withTaskCancellationHandler {
            await wake.wait()
        } onCancel: {
            _ = wake.settle(.ended(.jobCancelled))
        }
        guard outcome == .started, let run = job(id)?.run else {
            drop(id)
            if case .ended(let refusal) = outcome { return .failure(refusal) }
            return .failure(.jobCancelled)
        }
        let result = await withTaskCancellationHandler {
            await run.value
        } onCancel: {
            run.cancel()
        }
        let cancelled = job(id)?.cancelled == true || Task.isCancelled
        drop(id)
        startNext()
        return cancelled ? .failure(.jobCancelled) : result
    }

    // The module's jobs that are waiting for Refresh, which the title bar shows.
    package func waiting(_ module: String) -> Int {
        jobs.count { $0.module == module && $0.run == nil && !$0.ready }
    }

    // Lets the module's waiting jobs start. A job asked for after this waits for the next one.
    package func refresh(_ module: String) {
        for index in jobs.indices where jobs[index].module == module && jobs[index].run == nil {
            jobs[index].clicked = true
            jobs[index].ready = true
        }
        startNext()
    }

    // Ends the module's waiting jobs and cancels its running ones, as when its last panel closes.
    // Its later jobs queue as usual.
    package func cancel(_ module: String) {
        for job in jobs where job.module == module { stop(job) }
    }

    // The runs of the module's jobs that have started, so forget can wait for them to end
    // before it empties their folder.
    func runs(of module: String) -> [Task<Result<WireValue, CallRefusal>, Never>] {
        jobs.compactMap { $0.module == module ? $0.run : nil }
    }

    // Ends every job, running ones too, and refuses any later one, as Bifrost quits.
    package func stopAll() {
        stopped = true
        for job in jobs { stop(job) }
    }

    // MARK: Places

    // Reads the policy again for every job that hasn't started, then fills the free places.
    private func startNext() {
        guard !stopped else { return }
        for job in jobs where job.run == nil { recheck(job) }
        while running(nil) < limits.jobsInAll, let job = nextTurn() {
            start(job)
        }
    }

    // A module that's lost llm-jobs ends the job, and one that's gained or lost llm-jobs-auto
    // frees it or sends it back to wait for Refresh.
    private func recheck(_ job: Job) {
        guard let policy = policy(job.module), policy.allowed else {
            return end(job.id, .jobCancelled)
        }
        let ready = job.clicked || policy.auto
        if ready != job.ready { update(job.id) { $0.ready = ready } }
    }

    // The first ready job of the module that started a job least recently, out of the modules
    // with a place left. A module that's never started one comes first, and a tie goes to the
    // job that came first.
    private func nextTurn() -> Job? {
        var next: Job?
        for job in jobs where job.run == nil && job.ready {
            guard running(job.module) < limits.jobsPerModule else { continue }
            if let chosen = next, turn(of: job.module) >= turn(of: chosen.module) { continue }
            next = job
        }
        return next
    }

    private func turn(of module: String) -> Int {
        lastStart[module] ?? 0
    }

    // Reads the policy once more before the job takes its place. Both caps are checked again too,
    // in case either was lowered while the job waited, and count raises usedTodayInAll at once,
    // so a second job started in the same pass sees the first. Whatever happens, the job leaves
    // the ready ones that haven't started, so startNext's loop always ends.
    private func start(_ job: Job) {
        let id = job.id
        guard let policy = policy(job.module), policy.allowed else {
            return end(id, .jobCancelled)
        }
        guard policy.usedToday < policy.cap else { return end(id, .jobCapReached) }
        guard policy.usedTodayInAll < policy.capInAll else {
            return end(id, .bifrostJobCapReached)
        }
        guard policy.auto || job.clicked else { return update(id) { $0.ready = false } }
        if let refusal = refusal(job.module) { return end(id, refusal) }
        // A caller that's gone has already settled the wake, and its submit would drop the job.
        guard job.wake.settle(.started) else { return drop(id) }
        timers.removeValue(forKey: id)?.cancel()
        starts += 1
        lastStart[job.module] = starts
        count(job.module)
        let run = run
        let request = job.request
        let module = job.module
        let model = policy.model
        // A cancel that lands before the task begins means no CLI is started at all.
        update(id) {
            $0.run = Task {
                guard !Task.isCancelled else { return .failure(.jobCancelled) }
                return await run(request, module, model)
            }
        }
    }

    // Jobs running in all, or for one module.
    private func running(_ module: String?) -> Int {
        jobs.count { $0.run != nil && (module == nil || $0.module == module) }
    }

    // The module's jobs that haven't started yet.
    private func queued(_ module: String) -> Int {
        jobs.count { $0.run == nil && $0.module == module }
    }

    // A count with the waiting jobs added, which stops at Int's top rather than overflowing, so a
    // hand-edited count only reads as a cap that's reached.
    private static func adding(_ count: Int, _ waiting: Int) -> Int {
        let (sum, overflowed) = count.addingReportingOverflow(waiting)
        return overflowed ? .max : sum
    }

    // MARK: Ending

    private func startTimer(_ id: Int) {
        timers[id] = Task { [weak self, clock, wait = limits.jobWait] in
            do {
                try await clock.sleep(for: wait)
            } catch {
                return
            }
            self?.end(id, .jobCancelled)
        }
    }

    // A waiting job ends at once, and a running one is cancelled and ends once its run does.
    private func stop(_ job: Job) {
        guard let run = job.run else { return end(job.id, .jobCancelled) }
        update(job.id) { $0.cancelled = true }
        run.cancel()
    }

    // Ends a job that hasn't started, and its caller gets the refusal.
    private func end(_ id: Int, _ refusal: CallRefusal) {
        guard let job = job(id), job.run == nil else { return }
        job.wake.settle(.ended(refusal))
        drop(id)
    }

    private func drop(_ id: Int) {
        timers.removeValue(forKey: id)?.cancel()
        if let index = jobs.firstIndex(where: { $0.id == id }) { jobs.remove(at: index) }
    }

    private func job(_ id: Int) -> Job? {
        jobs.first { $0.id == id }
    }

    private func update(_ id: Int, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }
}

// A job's wait for its turn. The first settle wins, whether it's the queue starting or ending
// the job or a cancel of the caller's task. A cancel handler runs on whatever thread cancels, so
// the state sits behind a lock, and a settle that lands before the wait begins is kept for it.
private final class JobWake: Sendable {
    enum Outcome: Sendable, Equatable {
        case started
        case ended(CallRefusal)
    }

    private struct State {
        var outcome: Outcome?
        var waiter: CheckedContinuation<Outcome, Never>?
    }

    private let state = Mutex(State())

    // False when it was already settled.
    @discardableResult
    func settle(_ outcome: Outcome) -> Bool {
        let (settled, waiter) = state.withLock {
            s -> (Bool, CheckedContinuation<Outcome, Never>?) in
            guard s.outcome == nil else { return (false, nil) }
            s.outcome = outcome
            defer { s.waiter = nil }
            return (true, s.waiter)
        }
        waiter?.resume(returning: outcome)
        return settled
    }

    func wait() async -> Outcome {
        await withCheckedContinuation { (waiter: CheckedContinuation<Outcome, Never>) in
            let now = state.withLock { s -> Outcome? in
                if let outcome = s.outcome { return outcome }
                s.waiter = waiter
                return nil
            }
            if let now { waiter.resume(returning: now) }
        }
    }
}
