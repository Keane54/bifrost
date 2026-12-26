import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Observation
import Synchronization
import Testing

@testable import Heimdall

// The module job queue with a manual clock, a fake run and a policy each test can change while
// its jobs wait. Nothing here starts a CLI.

private let answer = WireValue.object(["text": .string("done")])

// Stands in for JobRun. Each run waits until the test answers it or its task is cancelled, and a
// cancel answers job-cancelled, as the real run does once the CLI has gone. With ignoresCancel a
// run waits for its answer whatever happens, like a CLI that exits 0 just as the cancel lands.
private final class FakeRuns: Sendable {
    struct Call: Sendable, Equatable {
        let module: String
        let model: ModelChoice
        let prompt: String
    }

    private struct Held {
        let id: Int
        let module: String
        let reply: CheckedContinuation<Result<WireValue, CallRefusal>, Never>
    }

    private struct State {
        var calls: [Call] = []
        var held: [Held] = []
        var cancelled: Set<Int> = []
        var nextID = 0
    }

    private let state = Mutex(State())
    private let ignoresCancel: Bool

    init(ignoresCancel: Bool = false) {
        self.ignoresCancel = ignoresCancel
    }

    // Every run that's started, in order.
    var calls: [Call] { state.withLock { $0.calls } }
    var modules: [String] { calls.map(\.module) }
    // The runs still waiting for an answer.
    var running: Int { state.withLock { $0.held.count } }

    func run(_ request: JobRequest, _ module: String, _ model: ModelChoice) async
        -> Result<WireValue, CallRefusal>
    {
        let call = Call(module: module, model: model, prompt: request.prompt)
        let id = state.withLock { s in
            s.nextID += 1
            return s.nextID
        }
        // The call is recorded in the same lock that holds it, so a test that sees the call can
        // answer it.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                let early = state.withLock { s in
                    s.calls.append(call)
                    if s.cancelled.contains(id) { return true }
                    s.held.append(Held(id: id, module: module, reply: reply))
                    return false
                }
                if early { reply.resume(returning: .failure(.jobCancelled)) }
            }
        } onCancel: { [ignoresCancel] in
            guard !ignoresCancel else { return }
            let held = state.withLock { s -> Held? in
                guard let index = s.held.firstIndex(where: { $0.id == id }) else {
                    s.cancelled.insert(id)
                    return nil
                }
                return s.held.remove(at: index)
            }
            held?.reply.resume(returning: .failure(.jobCancelled))
        }
    }

    // Answers the module's oldest run that's still waiting.
    func finish(_ module: String, with result: Result<WireValue, CallRefusal> = .success(answer)) {
        let held = state.withLock { s -> Held? in
            guard let index = s.held.firstIndex(where: { $0.module == module }) else { return nil }
            return s.held.remove(at: index)
        }
        if held == nil { Issue.record("No run of \(module) is waiting.") }
        held?.reply.resume(returning: result)
    }
}

// Each module's policy, and the modules each count was for. usedToday follows the counts, as the
// store's record does. Every policy carries the cap for all modules and the count of every
// module's jobs, which a count raises at once, as the core's does, and with the cap left at its
// most nothing caps all modules.
@MainActor
private final class Policies {
    var policies: [String: JobPolicy] = [:]
    var counted: [String] = []
    var capInAll = Int.max
    var usedInAll = 0
    // Why no job can start now, or nil.
    var refusal: CallRefusal?

    func policy(_ module: String) -> JobPolicy? {
        guard var policy = policies[module] else { return nil }
        policy.capInAll = capInAll
        policy.usedTodayInAll = usedInAll
        return policy
    }

    func count(_ module: String) {
        counted.append(module)
        policies[module]?.usedToday += 1
        usedInAll += 1
    }
}

@MainActor
private struct Harness {
    let clock: ManualClock
    let policies: Policies
    let runs: FakeRuns
    let jobs: ModuleJobs

    init(runsIgnoreCancel: Bool = false) {
        let clock = ManualClock()
        let policies = Policies()
        let runs = FakeRuns(ignoresCancel: runsIgnoreCancel)
        self.clock = clock
        self.policies = policies
        self.runs = runs
        jobs = ModuleJobs(
            limits: .standard, clock: clock, policy: { policies.policy($0) },
            refusal: { _ in policies.refusal }, count: { policies.count($0) },
            run: { await runs.run($0, $1, $2) })
    }

    func allow(
        _ module: String, auto: Bool, model: ModelChoice = .standard, cap: Int = 50
    ) {
        policies.policies[module] = JobPolicy(
            allowed: true, auto: auto, model: model, cap: cap, usedToday: 0)
    }

    // Submits a job in a task of its own, as a module's call does.
    func submit(_ module: String, prompt: String = "Sum this up")
        -> Task<Result<WireValue, CallRefusal>, Never>
    {
        let jobs = jobs
        return Task {
            await jobs.submit(JobRequest(prompt: prompt, input: "", json: false), module: module)
        }
    }
}

// A signal sent once a change reaches what the body read.
@MainActor
private func observing(_ body: () -> Void) -> TestSignal {
    let signal = TestSignal()
    withObservationTracking(body, onChange: { signal.send() })
    return signal
}

@MainActor
@Suite("Module jobs", .testTimeLimit)
struct ModuleJobsTests {
    @Test func aJobWithAutoRunsAtOnce() async {
        let h = Harness()
        h.allow("notes", auto: true, model: .haiku)
        let job = h.submit("notes", prompt: "Sort these")
        await waitUntil { h.runs.calls.count == 1 }
        expectEqual(h.runs.calls, [.init(module: "notes", model: .haiku, prompt: "Sort these")])
        expectEqual(h.policies.counted, ["notes"])
        expectEqual(h.jobs.waiting("notes"), 0)
        h.runs.finish("notes")
        await expectEqual(ended(job), .success(answer))
    }

    @Test func aModuleWithoutLLMJobsIsRefused() async {
        let h = Harness()
        await expectEqual(ended(h.submit("unknown")), .failure(.notAllowed))
        h.policies.policies["notes"] = JobPolicy(
            allowed: false, auto: true, model: .standard, cap: 50, usedToday: 0)
        await expectEqual(ended(h.submit("notes")), .failure(.notAllowed))
        #expect(h.policies.counted.isEmpty)
        #expect(h.runs.calls.isEmpty)
    }

    @Test func withoutAutoAJobWaitsForRefresh() async {
        let h = Harness()
        h.allow("notes", auto: false)
        h.allow("other", auto: false)
        let job = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.jobs.refresh("other")
        expectEqual(h.jobs.waiting("notes"), 1)
        #expect(h.policies.counted.isEmpty)
        #expect(h.runs.calls.isEmpty)
        h.jobs.cancel("notes")
        await expectEqual(ended(job), .failure(.jobCancelled))
    }

    @Test func refreshRunsTheWaitingJobs() async {
        let h = Harness()
        h.allow("notes", auto: false)
        let first = h.submit("notes", prompt: "one")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        let second = h.submit("notes", prompt: "two")
        await waitUntil { h.jobs.waiting("notes") == 2 }
        h.jobs.refresh("notes")
        // Only one runs for a module at a time, and the second starts after it without another
        // Refresh, while a job asked for after the Refresh waits for the next one.
        expectEqual(h.policies.counted, ["notes"])
        expectEqual(h.jobs.waiting("notes"), 0)
        let third = h.submit("notes", prompt: "three")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        await waitUntil { h.runs.calls.count == 1 }
        h.runs.finish("notes")
        await expectEqual(ended(first), .success(answer))
        await waitUntil { h.runs.calls.count == 2 }
        expectEqual(h.runs.calls.map(\.prompt), ["one", "two"])
        h.runs.finish("notes")
        await expectEqual(ended(second), .success(answer))
        expectEqual(h.jobs.waiting("notes"), 1)
        h.jobs.refresh("notes")
        await waitUntil { h.runs.calls.count == 3 }
        h.runs.finish("notes")
        await expectEqual(ended(third), .success(answer))
    }

    @Test func theWaitingCountFollowsTheQueue() async {
        let h = Harness()
        h.allow("notes", auto: false)
        let queued = observing { _ = h.jobs.waiting("notes") }
        let job = h.submit("notes")
        await queued.wait(for: "a change to the waiting count")
        expectEqual(h.jobs.waiting("notes"), 1)
        let refreshed = observing { _ = h.jobs.waiting("notes") }
        h.jobs.refresh("notes")
        #expect(refreshed.sent)
        expectEqual(h.jobs.waiting("notes"), 0)
        await waitUntil { h.runs.calls.count == 1 }
        h.runs.finish("notes")
        await expectEqual(ended(job), .success(answer))
    }

    @Test func theCapCountsWaitingAndRunningJobs() async {
        let h = Harness()
        h.allow("notes", auto: true, cap: 2)
        let running = h.submit("notes")
        await waitUntil { h.runs.calls.count == 1 }
        let waiting = h.submit("notes")
        // Only a waiting job has a timer, so its sleeper shows it's in the queue.
        await h.clock.waitForSleepers(1)
        await expectEqual(ended(h.submit("notes")), .failure(.jobCapReached))
        expectEqual(h.policies.counted, ["notes"])
        h.runs.finish("notes")
        await expectEqual(ended(running), .success(answer))
        await waitUntil { h.runs.calls.count == 2 }
        h.runs.finish("notes")
        await expectEqual(ended(waiting), .success(answer))
        await expectEqual(ended(h.submit("notes")), .failure(.jobCapReached))
    }

    // With nothing to run them, jobs end as their turn comes and use none of the day's cap, so the
    // module still has it once they can run. One that waits for a Refresh goes on waiting.
    @Test func aJobNothingCanRunDoesntCount() async {
        let h = Harness()
        h.allow("notes", auto: true, cap: 2)
        h.allow("quiet", auto: false)
        let waiting = h.submit("quiet")
        await waitUntil { h.jobs.waiting("quiet") == 1 }
        h.policies.refusal = .jobFailed
        for _ in 0..<3 { await expectEqual(ended(h.submit("notes")), .failure(.jobFailed)) }
        #expect(h.policies.counted.isEmpty && h.runs.calls.isEmpty)
        expectEqual(h.jobs.waiting("quiet"), 1)
        h.policies.refusal = nil
        h.jobs.refresh("quiet")
        await waitUntil { h.runs.calls.count == 1 }
        h.runs.finish("quiet")
        await expectEqual(ended(waiting), .success(answer))
        expectEqual(h.policies.counted, ["quiet"])
    }

    @Test func aCapLoweredWhileAJobWaitsEndsIt() async {
        let h = Harness()
        h.allow("notes", auto: false, cap: 5)
        h.policies.policies["notes"]?.usedToday = 3
        let job = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.policies.policies["notes"]?.cap = 3
        h.jobs.refresh("notes")
        await expectEqual(ended(job), .failure(.jobCapReached))
        #expect(h.policies.counted.isEmpty)
        #expect(h.runs.calls.isEmpty)
    }

    // Two modules each well under their own cap share the cap for all modules, which counts
    // every module's jobs started today, so a job asked for once it's reached is refused with
    // bifrost-job-cap-reached whichever module asks, and one that was already waiting ends at its
    // turn.
    @Test func theCapInAllRefusesAcrossModules() async {
        let h = Harness()
        h.allow("a", auto: true)
        h.allow("b", auto: true)
        h.policies.capInAll = 3
        let a1 = h.submit("a")
        await waitUntil { h.runs.calls.count == 1 }
        let b1 = h.submit("b")
        await waitUntil { h.runs.calls.count == 2 }
        // Each module's second job waits for its module's place, as only two have started.
        let a2 = h.submit("a")
        await h.clock.waitForSleepers(1)
        let b2 = h.submit("b")
        await h.clock.waitForSleepers(2)
        expectEqual(h.policies.counted, ["a", "b"])
        h.runs.finish("a")
        await expectEqual(ended(a1), .success(answer))
        await waitUntil { h.runs.calls.count == 3 }
        // a2 has taken the last of the cap, so b2 ends at its turn and a new job is refused.
        h.runs.finish("b")
        await expectEqual(ended(b1), .success(answer))
        await expectEqual(ended(b2), .failure(.bifrostJobCapReached))
        await expectEqual(ended(h.submit("a")), .failure(.bifrostJobCapReached))
        h.runs.finish("a")
        await expectEqual(ended(a2), .success(answer))
        expectEqual(h.policies.counted, ["a", "b", "a"])
        expectEqual(h.policies.policies["a"]?.usedToday, 2)
        expectEqual(h.policies.policies["b"]?.usedToday, 1)
        await expectEqual(ended(h.submit("b")), .failure(.bifrostJobCapReached))
        expectEqual(h.runs.calls.count, 3)
    }

    // Jobs one module has waiting for a Refresh that doesn't come hold none of the cap for all
    // modules, so another module's jobs still run, and the cap still holds when the waiting jobs'
    // turn does come, ending each with bifrost-job-cap-reached (final review M2).
    @Test func waitingJobsHoldNoneOfTheCapInAll() async {
        let h = Harness()
        h.allow("a", auto: false)
        h.allow("b", auto: true)
        h.policies.capInAll = 2
        let waiting = [h.submit("a"), h.submit("a")]
        await h.clock.waitForSleepers(2)
        expectEqual(h.jobs.waiting("a"), 2)
        let b1 = h.submit("b")
        await waitUntil { h.runs.calls.count == 1 }
        h.runs.finish("b")
        await expectEqual(ended(b1), .success(answer))
        let b2 = h.submit("b")
        await waitUntil { h.runs.calls.count == 2 }
        h.jobs.refresh("a")
        for job in waiting { await expectEqual(ended(job), .failure(.bifrostJobCapReached)) }
        await expectEqual(ended(h.submit("a")), .failure(.bifrostJobCapReached))
        h.runs.finish("b")
        await expectEqual(ended(b2), .success(answer))
        expectEqual(h.policies.counted, ["b", "b"])
        expectEqual(h.runs.modules, ["b", "b"])
    }

    // A module that's used its own jobs hears job-cap-reached even with the cap for all modules
    // reached too, so it can tell the two apart, and so does a waiting job when both caps came
    // down while it waited.
    @Test func theModulesOwnCapComesFirst() async {
        let h = Harness()
        h.allow("a", auto: true, cap: 1)
        h.allow("b", auto: false, cap: 5)
        h.policies.policies["b"]?.usedToday = 3
        h.policies.capInAll = 1
        let a1 = h.submit("a")
        await waitUntil { h.runs.calls.count == 1 }
        await expectEqual(ended(h.submit("a")), .failure(.jobCapReached))
        await expectEqual(ended(h.submit("b")), .failure(.bifrostJobCapReached))
        h.runs.finish("a")
        await expectEqual(ended(a1), .success(answer))

        h.policies.capInAll = 2
        let waiting = h.submit("b")
        await waitUntil { h.jobs.waiting("b") == 1 }
        h.policies.policies["b"]?.cap = 3
        h.policies.capInAll = 1
        h.jobs.refresh("b")
        await expectEqual(ended(waiting), .failure(.jobCapReached))
        expectEqual(h.policies.counted, ["a"])
        expectEqual(h.runs.calls.count, 1)
    }

    // A cap for all modules lowered to what's started today while jobs wait ends each at its
    // turn with bifrost-job-cap-reached, uncounted and with no run, whether it waited for a place
    // or for Refresh, and the job that was running goes on.
    @Test func aWaitingJobEndsWhenTheCapInAllIsReached() async {
        let h = Harness()
        h.allow("a", auto: true)
        h.allow("b", auto: false)
        h.policies.capInAll = 10
        let running = h.submit("a")
        await waitUntil { h.runs.calls.count == 1 }
        let forAPlace = h.submit("a")
        let forRefresh = h.submit("b")
        await h.clock.waitForSleepers(2)
        h.policies.capInAll = 1
        h.runs.finish("a")
        await expectEqual(ended(running), .success(answer))
        await expectEqual(ended(forAPlace), .failure(.bifrostJobCapReached))
        expectEqual(h.jobs.waiting("b"), 1)
        h.jobs.refresh("b")
        await expectEqual(ended(forRefresh), .failure(.bifrostJobCapReached))
        expectEqual(h.jobs.waiting("b"), 0)
        expectEqual(h.policies.counted, ["a"])
        expectEqual(h.runs.calls.count, 1)
    }

    // A count no real day reaches, as a hand-edited file could hold, reads as a cap that's
    // reached: the module's own once its waiting jobs are added to it, rather than overflowing,
    // and the count for all modules as it is.
    @Test func aCountAtIntsTopIsACapReached() async {
        let h = Harness()
        h.allow("a", auto: false)
        h.allow("b", auto: false)
        let waiting = h.submit("a")
        await h.clock.waitForSleepers(1)
        h.policies.usedInAll = .max
        await expectEqual(ended(h.submit("b")), .failure(.bifrostJobCapReached))
        h.policies.usedInAll = 0
        h.policies.policies["a"]?.usedToday = .max
        await expectEqual(ended(h.submit("a")), .failure(.jobCapReached))
        h.jobs.cancel("a")
        await expectEqual(ended(waiting), .failure(.jobCancelled))
        #expect(h.policies.counted.isEmpty)
    }

    @Test func oneJobPerModuleAndTwoInAll() async {
        let h = Harness()
        for module in ["a", "b", "c"] { h.allow(module, auto: true) }
        let a1 = h.submit("a")
        await waitUntil { h.runs.calls.count == 1 }
        let a2 = h.submit("a")
        await h.clock.waitForSleepers(1)
        let b1 = h.submit("b")
        await waitUntil { h.runs.calls.count == 2 }
        let c1 = h.submit("c")
        await h.clock.waitForSleepers(2)
        expectEqual(h.runs.modules, ["a", "b"])
        // a's second job can't take the place b's leaves, as a's first one still runs.
        h.runs.finish("b")
        await expectEqual(ended(b1), .success(answer))
        await waitUntil { h.runs.calls.count == 3 }
        expectEqual(h.runs.modules, ["a", "b", "c"])
        expectEqual(h.runs.running, 2)
        h.runs.finish("a")
        await expectEqual(ended(a1), .success(answer))
        await waitUntil { h.runs.calls.count == 4 }
        expectEqual(h.runs.modules, ["a", "b", "c", "a"])
        h.runs.finish("a")
        h.runs.finish("c")
        await expectEqual(ended(a2), .success(answer))
        await expectEqual(ended(c1), .success(answer))
    }

    @Test func aThirdModuleGetsATurn() async {
        let h = Harness()
        for module in ["a", "b", "c"] { h.allow(module, auto: true) }
        var tasks: [Task<Result<WireValue, CallRefusal>, Never>] = []
        tasks.append(h.submit("a"))
        await waitUntil { h.runs.calls.count == 1 }
        tasks.append(h.submit("b"))
        await waitUntil { h.runs.calls.count == 2 }
        for (index, module) in ["a", "a", "b", "c"].enumerated() {
            tasks.append(h.submit(module))
            await h.clock.waitForSleepers(index + 1)
        }
        // c's job came last but c hasn't had a turn, then a goes before b, as a started first.
        h.runs.finish("a")
        await waitUntil { h.runs.calls.count == 3 }
        expectEqual(h.runs.modules, ["a", "b", "c"])
        h.runs.finish("b")
        await waitUntil { h.runs.calls.count == 4 }
        expectEqual(h.runs.modules, ["a", "b", "c", "a"])
        h.runs.finish("c")
        await waitUntil { h.runs.calls.count == 5 }
        expectEqual(h.runs.modules, ["a", "b", "c", "a", "b"])
        h.runs.finish("a")
        await waitUntil { h.runs.calls.count == 6 }
        expectEqual(h.runs.modules, ["a", "b", "c", "a", "b", "a"])
        h.runs.finish("b")
        h.runs.finish("a")
        for task in tasks { await expectEqual(ended(task), .success(answer)) }
    }

    @Test func aJobThatWaitsTenMinutesIsCancelled() async {
        let h = Harness()
        h.allow("notes", auto: true)
        h.allow("other", auto: false)
        let running = h.submit("notes")
        await waitUntil { h.runs.calls.count == 1 }
        let forAPlace = h.submit("notes")
        let forRefresh = h.submit("other")
        await h.clock.waitForSleepers(2)
        h.clock.advance(by: .seconds(599))
        expectEqual(h.clock.sleeperCount, 2)
        expectEqual(h.jobs.waiting("other"), 1)
        h.clock.advance(by: .seconds(1))
        await expectEqual(ended(forAPlace), .failure(.jobCancelled))
        await expectEqual(ended(forRefresh), .failure(.jobCancelled))
        expectEqual(h.jobs.waiting("other"), 0)
        expectEqual(h.policies.counted, ["notes"])
        // A run has its own limit, so the wait's timer leaves a running job alone.
        h.runs.finish("notes")
        await expectEqual(ended(running), .success(answer))
    }

    @Test func removingJobsCancelsAWaitingJob() async {
        let h = Harness()
        h.allow("notes", auto: false)
        let job = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.policies.policies["notes"]?.allowed = false
        h.jobs.refresh("notes")
        await expectEqual(ended(job), .failure(.jobCancelled))
        #expect(h.policies.counted.isEmpty)
        #expect(h.runs.calls.isEmpty)
    }

    @Test func losingAutoSendsAJobBackToWaiting() async {
        let h = Harness()
        h.allow("notes", auto: true)
        let first = h.submit("notes")
        await waitUntil { h.runs.calls.count == 1 }
        let second = h.submit("notes")
        await h.clock.waitForSleepers(1)
        expectEqual(h.jobs.waiting("notes"), 0)
        h.policies.policies["notes"]?.auto = false
        h.runs.finish("notes")
        await expectEqual(ended(first), .success(answer))
        expectEqual(h.jobs.waiting("notes"), 1)
        expectEqual(h.policies.counted, ["notes"])
        h.jobs.refresh("notes")
        expectEqual(h.policies.counted, ["notes", "notes"])
        await waitUntil { h.runs.calls.count == 2 }
        h.runs.finish("notes")
        await expectEqual(ended(second), .success(answer))
    }

    @Test func turningOnAutoFreesTheWaitingJobs() async {
        let h = Harness()
        h.allow("notes", auto: false)
        let first = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.jobs.refresh("notes")
        let second = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.policies.policies["notes"]?.auto = true
        await waitUntil { h.runs.calls.count == 1 }
        h.runs.finish("notes")
        await expectEqual(ended(first), .success(answer))
        expectEqual(h.jobs.waiting("notes"), 0)
        expectEqual(h.policies.counted, ["notes", "notes"])
        await waitUntil { h.runs.calls.count == 2 }
        h.runs.finish("notes")
        await expectEqual(ended(second), .success(answer))
    }

    @Test func aJobCountsWhenItStarts() async {
        let h = Harness()
        h.allow("notes", auto: false, model: .sonnet)
        let job = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        #expect(h.policies.counted.isEmpty)
        expectEqual(h.policies.policies["notes"]?.usedToday, 0)
        // The model is read as the job starts as well, so a change while it waited counts.
        h.policies.policies["notes"]?.model = .opus
        h.jobs.refresh("notes")
        expectEqual(h.policies.counted, ["notes"])
        await waitUntil { h.runs.calls.count == 1 }
        expectEqual(h.runs.calls.first?.model, .opus)
        h.runs.finish("notes")
        await expectEqual(ended(job), .success(answer))
        expectEqual(h.policies.counted, ["notes"])
    }

    @Test func aCancelledCallerFreesItsPlace() async {
        let h = Harness()
        h.allow("notes", auto: true)
        h.allow("other", auto: false)
        let first = h.submit("notes")
        await waitUntil { h.runs.calls.count == 1 }
        let second = h.submit("notes")
        await h.clock.waitForSleepers(1)
        first.cancel()
        await expectEqual(ended(first), .failure(.jobCancelled))
        await waitUntil { h.runs.calls.count == 2 }
        expectEqual(h.runs.running, 1)
        // A caller cancelled while it waits for Refresh leaves the queue at once, uncounted.
        let waiting = h.submit("other")
        await waitUntil { h.jobs.waiting("other") == 1 }
        waiting.cancel()
        await expectEqual(ended(waiting), .failure(.jobCancelled))
        expectEqual(h.jobs.waiting("other"), 0)
        expectEqual(h.policies.counted, ["notes", "notes"])
        h.runs.finish("notes")
        await expectEqual(ended(second), .success(answer))
    }

    @Test func cancelEndsTheModulesJobs() async {
        let h = Harness()
        h.allow("notes", auto: false)
        h.allow("other", auto: true)
        let running = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.jobs.refresh("notes")
        let waiting = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        let otherModule = h.submit("other")
        await waitUntil { h.runs.calls.count == 2 }
        h.jobs.cancel("notes")
        expectEqual(h.jobs.waiting("notes"), 0)
        await expectEqual(ended(running), .failure(.jobCancelled))
        await expectEqual(ended(waiting), .failure(.jobCancelled))
        expectEqual(h.runs.running, 1)
        // The module's later jobs queue as usual, and the other module's job went on.
        let later = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.jobs.refresh("notes")
        await waitUntil { h.runs.calls.count == 3 }
        h.runs.finish("notes")
        h.runs.finish("other")
        await expectEqual(ended(later), .success(answer))
        await expectEqual(ended(otherModule), .success(answer))
    }

    @Test func aCancelledJobsAnswerIsDropped() async {
        let h = Harness(runsIgnoreCancel: true)
        h.allow("notes", auto: true)
        h.allow("other", auto: true)
        let cancelled = h.submit("notes")
        await waitUntil { h.runs.calls.count == 1 }
        let callerGone = h.submit("other")
        await waitUntil { h.runs.calls.count == 2 }
        h.jobs.cancel("notes")
        callerGone.cancel()
        // The place stays taken until the run ends, so a job asked for now waits for it.
        let next = h.submit("notes")
        await h.clock.waitForSleepers(1)
        h.runs.finish("notes")
        h.runs.finish("other")
        await expectEqual(ended(cancelled), .failure(.jobCancelled))
        await expectEqual(ended(callerGone), .failure(.jobCancelled))
        await waitUntil { h.runs.calls.count == 3 }
        h.runs.finish("notes")
        await expectEqual(ended(next), .success(answer))
    }

    @Test func aJobCancelledAsItStartsRunsNothing() async {
        let h = Harness()
        h.allow("notes", auto: false)
        let job = h.submit("notes")
        await waitUntil { h.jobs.waiting("notes") == 1 }
        h.jobs.refresh("notes")
        h.jobs.cancel("notes")
        await expectEqual(ended(job), .failure(.jobCancelled))
        #expect(h.runs.calls.isEmpty)
        expectEqual(h.policies.counted, ["notes"])
    }

    @Test func stopAllEndsEverything() async {
        let h = Harness()
        h.allow("notes", auto: true)
        h.allow("other", auto: false)
        let running = h.submit("notes")
        await waitUntil { h.runs.calls.count == 1 }
        let forAPlace = h.submit("notes")
        let forRefresh = h.submit("other")
        await h.clock.waitForSleepers(2)
        h.jobs.stopAll()
        expectEqual(h.jobs.waiting("other"), 0)
        await expectEqual(ended(running), .failure(.jobCancelled))
        await expectEqual(ended(forAPlace), .failure(.jobCancelled))
        await expectEqual(ended(forRefresh), .failure(.jobCancelled))
        expectEqual(h.runs.running, 0)
        await expectEqual(ended(h.submit("notes")), .failure(.jobCancelled))
        h.jobs.refresh("other")
        expectEqual(h.runs.calls.count, 1)
        expectEqual(h.policies.counted, ["notes"])
    }
}
