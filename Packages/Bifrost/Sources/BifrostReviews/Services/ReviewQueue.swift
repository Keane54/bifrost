// The queue of the PR rounds (docs/behaviour/reviews.md, "PR sessions"): at most maxSessions
// rounds run at one time. What you asked for starts before what Bifrost queued by itself, and the
// oldest first in each. A round that ran when Bifrost quit goes on before both and needs no free
// slot: its session works already, so a limit only leaves its end unseen. A job that is not ready
// (its repository waits for the trust of the user) keeps its place and blocks no other job, and
// heldUp has the PRs where something else runs first.
//
// The queue owns one task for each running job: the round of the job (run). A round that ends
// frees its slot, so a session that waits for the user after its round (Needs you) uses no slot.
// A review that waits for your answer gives its slot back while it does (setWaits), and goes on
// once you've answered, also when that's one too many for a while.
// cancel(_:) and stop() cancel the task of a running job, and the round ends at its next step.
// waitForEnd() waits for the end of each running job, so the owner of a stop knows when no round
// runs.
// The queue keeps no state on disk: the owner keeps the queue of state.json in step with it.
import Foundation
import Observation

// Why the running round of a PR must stop at its next step (ReviewRounds.halt). The reason is a
// part of the running job, so it ends with that job.
package enum RoundHalt: Sendable, Equatable {
    // requestGone: the review request went, or the PR of the user merged. prClosed: the PR of the
    // user closed, so its round stops while its cards stay (ReviewRounds.closeRound).
    case userStop, requestGone, prClosed, clonesRemoved
}

// Why a request round starts (Task 9). A review round has no trigger. rework is Ask for changes
// or Redo it on a proposal, a short round that only takes the items the user answered.
package enum RoundTrigger: Sendable, Equatable {
    case newWork, handleNow, copilot, tryAgain, answer, rework
}

// Which jobs start first.
package enum QueueRank: Int, Sendable, Comparable {
    // A round of the state that goes on after a restart.
    case goesOn
    // A click or an answer of the user.
    case asked
    case automatic

    package static func < (one: QueueRank, other: QueueRank) -> Bool {
        one.rawValue < other.rawValue
    }
}

package struct QueuedJob: Sendable, Equatable {
    package var pr: PRKey
    package var kind: PRSessionKind
    // The time of the queue entry: the oldest job starts first.
    package var since: Date
    package var trigger: RoundTrigger?
    // True for Address now and Try again since this start, which also send a push again that a quit
    // or a lost answer cut off. Address Copilot comments is about other conversations, so it isn't
    // one. A job from the file never has it, whatever its saved click was, since that click may
    // have made the push already.
    package var isClick: Bool
    package var rank: QueueRank

    package init(
        pr: PRKey, kind: PRSessionKind, since: Date, trigger: RoundTrigger? = nil,
        isClick: Bool = false, rank: QueueRank = .automatic
    ) {
        self.pr = pr
        self.kind = kind
        self.since = since
        self.trigger = trigger
        self.isClick = isClick
        self.rank = rank
    }
}

@MainActor
@Observable
package final class ReviewQueue {
    // The PRs of the running jobs, oldest first, and of the waiting jobs, in the order they start.
    package private(set) var running: [PRKey] = []
    package private(set) var waiting: [PRKey] = []
    // The PRs whose job waits for something else on the same PR (isHeldUp), so not for a slot.
    package private(set) var heldUp: Set<PRKey> = []

    // True when the job can start now. The default says yes. The owner calls wake() when the
    // answer can have changed.
    @ObservationIgnored package var isReady: @MainActor (QueuedJob) -> Bool = { _ in true }
    // True while something else runs on the PR, and a call after each change of heldUp.
    @ObservationIgnored package var isHeldUp: @MainActor (PRKey) -> Bool = { _ in false }
    @ObservationIgnored package var heldUpChanged: @MainActor () -> Void = {}

    @ObservationIgnored private let run: @MainActor (QueuedJob) async -> Void
    @ObservationIgnored private var maxSessions: Int
    @ObservationIgnored private var jobs: [QueuedJob] = []
    // A running job: its task, and the reason of a halt that came while it runs.
    private struct Running {
        let job: QueuedJob
        let task: Task<Void, Never>
        var halt: RoundHalt?
        var waits = false
    }

    @ObservationIgnored private var tasks: [PRKey: Running] = [:]
    @ObservationIgnored private var stopped = false

    package init(maxSessions: Int, run: @escaping @MainActor (QueuedJob) async -> Void) {
        self.maxSessions = max(maxSessions, 1)
        self.run = run
    }

    // The task of the running job of the PR, or nil. A test waits for it.
    package func task(of pr: PRKey) -> Task<Void, Never>? { tasks[pr]?.task }

    // The running job of the PR, or nil.
    package func runningJob(of pr: PRKey) -> QueuedJob? { tasks[pr]?.job }

    // The reason of the halt of the running job of the PR, or nil.
    package func halt(of pr: PRKey) -> RoundHalt? { tasks[pr]?.halt }

    // Keep the reason of a halt with the running job of the PR. A PR with no running job keeps
    // nothing. The caller cancels the job (cancel(_:)) when the halt must stop it now.
    package func setHalt(_ reason: RoundHalt, of pr: PRKey) {
        tasks[pr]?.halt = reason
    }

    // The round of the PR waits for your answer, or goes on.
    package func setWaits(_ pr: PRKey, _ waits: Bool) {
        guard tasks[pr] != nil, tasks[pr]?.waits != waits else { return }
        tasks[pr]?.waits = waits
        wake()
    }

    private var takenSlots: Int { tasks.values.count { !$0.waits } }

    // A new limit: more slots start more jobs at once; fewer slots let the running jobs end.
    package func setMax(_ n: Int) {
        maxSessions = max(n, 1)
        wake()
    }

    // Add the job. One job of each PR and kind waits: a second add keeps the older time and the
    // better rank, so a click moves an automatic job up. A PR runs one job at a time, so a job of a
    // PR that runs waits for the end of that job.
    package func add(_ job: QueuedJob) {
        guard !stopped else { return }
        if let index = jobs.firstIndex(where: { $0.pr == job.pr && $0.kind == job.kind }) {
            let rank = min(job.rank, jobs[index].rank)
            if job.since < jobs[index].since { jobs[index] = job }
            jobs[index].rank = rank
        } else {
            jobs.append(job)
        }
        wake()
    }

    // Give the waiting job of the PR and kind a new trigger when replaces says its own one can
    // go. A job that already runs keeps its trigger, since its round may have chosen its items.
    package func retrigger(
        _ pr: PRKey, kind: PRSessionKind, to trigger: RoundTrigger,
        when replaces: (RoundTrigger?) -> Bool
    ) {
        guard let index = jobs.firstIndex(where: { $0.pr == pr && $0.kind == kind }),
            replaces(jobs[index].trigger)
        else { return }
        jobs[index].trigger = trigger
    }

    // An Apply or an own request of the PR began a push after the click of its waiting jobs, so
    // that click says nothing about sending it again.
    package func forgetClick(of pr: PRKey) {
        for index in jobs.indices where jobs[index].pr == pr { jobs[index].isClick = false }
    }

    // The trigger of the waiting job of the PR and kind, or nil when none waits or it has none.
    package func waitingTrigger(of pr: PRKey, kind: PRSessionKind) -> RoundTrigger? {
        jobs.first { $0.pr == pr && $0.kind == kind }?.trigger
    }

    // Drop the waiting jobs of the PR, and cancel its running job.
    package func cancel(_ pr: PRKey) {
        jobs.removeAll { $0.pr == pr }
        tasks[pr]?.task.cancel()
        publish()
    }

    // Drop each waiting job and cancel each running job. No job starts after it. A stop gives no
    // reason, so each cancelled round leaves its state for the next start.
    package func stop() {
        stopped = true
        jobs = []
        for pr in tasks.keys {
            tasks[pr]?.halt = nil
            tasks[pr]?.task.cancel()
        }
        publish()
    }

    // Wait until each job that runs now ended. After stop(), no job starts, so the wait ends
    // when the last cancelled round ended.
    package func waitForEnd() async {
        for task in tasks.values.map(\.task) { await task.value }
    }

    // The order in which the waiting jobs start. The jobs of one time keep the order of their adds.
    private var ordered: [QueuedJob] {
        jobs.enumerated().sorted {
            ($0.element.rank, $0.element.since, $0.offset)
                < ($1.element.rank, $1.element.since, $1.offset)
        }.map(\.element)
    }

    // Start the ready jobs while slots are free, and each round that goes on in any case.
    package func wake() {
        guard !stopped else { return }
        for job in ordered where job.rank == .goesOn || takenSlots < maxSessions {
            guard tasks[job.pr] == nil, isReady(job) else { continue }
            jobs.removeAll { $0 == job }
            start(job)
        }
        publish()
    }

    private func start(_ job: QueuedJob) {
        let task = Task { [weak self] in
            await self?.run(job)
            self?.finished(job.pr)
        }
        tasks[job.pr] = Running(job: job, task: task)
    }

    // The round of the job ended: its slot is free.
    private func finished(_ pr: PRKey) {
        tasks[pr] = nil
        wake()
        publish()
    }

    // Look again at which waiting jobs something else on their PR holds up.
    package func updateHeldUp() {
        let new = Set(jobs.map(\.pr).filter { tasks[$0] == nil && isHeldUp($0) })
        guard heldUp != new else { return }
        heldUp = new
        heldUpChanged()
    }

    // The observed lists, from the jobs and the tasks.
    private func publish() {
        updateHeldUp()
        let ordered = ordered.map(\.pr)
        let runningNow = tasks.values.sorted { $0.job.since < $1.job.since }.map(\.job.pr)
        if waiting != ordered { waiting = ordered }
        if running != runningNow { running = runningNow }
    }
}
