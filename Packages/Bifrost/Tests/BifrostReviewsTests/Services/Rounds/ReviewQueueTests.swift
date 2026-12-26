// The queue of the PR rounds (docs/behaviour/reviews.md, "PR sessions"): at most maxSessions
// rounds run, the oldest ready job starts first, and a round that ends frees its slot.
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The rounds of the tests: each round waits at a gate until the test ends it.
@MainActor
private final class Rounds {
    private(set) var started: [PRKey] = []
    private var gates: [PRKey: CheckedContinuation<Void, Never>] = [:]
    // The rounds that an end reached before they waited at their gate.
    private var ended: Set<PRKey> = []

    func run(_ job: QueuedJob) async {
        started.append(job.pr)
        await withTaskCancellationHandler {
            await withCheckedContinuation { gate in
                if ended.remove(job.pr) != nil { gate.resume() } else { gates[job.pr] = gate }
            }
        } onCancel: {
            Task { @MainActor in self.end(job.pr) }
        }
    }

    // End the round of the PR.
    func end(_ pr: PRKey) {
        if let gate = gates.removeValue(forKey: pr) {
            gate.resume()
        } else {
            ended.insert(pr)
        }
    }
}

@MainActor
@Suite("the queue of the PR rounds", .testTimeLimit)
struct ReviewQueueTests {
    private func pr(_ number: Int) throws -> PRKey {
        try ReviewData.pr("Owner-A/Repo-A#\(number)")
    }

    private func job(_ number: Int, at seconds: Double) throws -> QueuedJob {
        QueuedJob(
            pr: try pr(number), kind: .review, since: Date(timeIntervalSince1970: seconds))
    }

    // A round that waits for you leaves its slot to the next one, and still goes on when you've
    // answered.
    @Test func aRoundThatWaitsForYouTakesNoSlot() async throws {
        let rounds = Rounds()
        let queue = ReviewQueue(maxSessions: 1) { await rounds.run($0) }
        queue.add(try job(1, at: 10))
        queue.add(try job(2, at: 20))
        queue.add(try job(3, at: 30))
        await waitUntil { rounds.started.count == 1 }
        queue.setWaits(try pr(1), true)
        await waitUntil { rounds.started.count == 2 }
        expectEqual(rounds.started, [try pr(1), try pr(2)])
        queue.setWaits(try pr(1), false)
        rounds.end(try pr(2))
        await waitUntil { queue.running == [try? pr(1)].compactMap(\.self) }
        expectEqual(queue.waiting, [try pr(3)])
        rounds.end(try pr(1))
        await waitUntil { rounds.started.count == 3 }
        rounds.end(try pr(3))
    }

    // Two slots: the two oldest jobs start, in the order of their times; the third waits until a
    // round ends. A second add of a job keeps the older time.
    @Test func atMostMaxSessionsRunAndTheOldestStartsFirst() async throws {
        let rounds = Rounds()
        let queue = ReviewQueue(maxSessions: 2) { await rounds.run($0) }
        queue.isReady = { _ in false }
        queue.add(try job(3, at: 30))
        queue.add(try job(1, at: 10))
        queue.add(try job(2, at: 20))
        queue.add(try job(3, at: 5))
        expectEqual(queue.waiting, [try pr(3), try pr(1), try pr(2)])
        queue.isReady = { _ in true }
        queue.wake()
        await waitUntil { rounds.started.count == 2 }
        expectEqual(rounds.started, [try pr(3), try pr(1)])
        expectEqual(queue.running, [try pr(3), try pr(1)])
        expectEqual(queue.waiting, [try pr(2)])
        rounds.end(try pr(1))
        await waitUntil { rounds.started.count == 3 }
        expectEqual(rounds.started.last, (try pr(2)))
        expectEqual(queue.running, [try pr(3), try pr(2)])
        // A larger limit starts more at once; a job that is not ready keeps its place.
        queue.isReady = { $0.pr.number != 4 }
        queue.add(try job(4, at: 1))
        queue.add(try job(5, at: 2))
        queue.setMax(3)
        await waitUntil { rounds.started.count == 4 }
        expectEqual(rounds.started.last, (try pr(5)))
        expectEqual(queue.waiting, [try pr(4)])
        queue.stop()
        await waitUntil { queue.running.isEmpty }
        #expect(queue.waiting.isEmpty)
    }

    // What you asked for starts before older automatic rounds, and a click on a PR whose automatic
    // round waits moves that one up.
    @Test func whatYouAskedForStartsFirst() async throws {
        let rounds = Rounds()
        let queue = ReviewQueue(maxSessions: 1) { await rounds.run($0) }
        queue.add(try job(1, at: 1))
        queue.add(try job(2, at: 2))
        queue.add(try job(3, at: 3))
        var click = try job(4, at: 9)
        click.rank = .asked
        queue.add(click)
        expectEqual(queue.waiting, [try pr(4), try pr(2), try pr(3)])
        var answer = try job(3, at: 8)
        answer.rank = .asked
        queue.add(answer)
        expectEqual(queue.waiting, [try pr(3), try pr(4), try pr(2)])
        await waitUntil { rounds.started.count == 1 }
        queue.stop()
        await queue.waitForEnd()
    }

    // A round that goes on after a restart is followed whatever the limit is, and it counts for the
    // new ones.
    @Test func aRoundThatGoesOnNeedsNoFreeSlot() async throws {
        let rounds = Rounds()
        let queue = ReviewQueue(maxSessions: 1) { await rounds.run($0) }
        for number in 1...3 {
            var running = try job(number, at: Double(number))
            running.rank = .goesOn
            queue.add(running)
        }
        queue.add(try job(4, at: 0))
        await waitUntil { rounds.started.count == 3 }
        expectEqual(queue.running, [try pr(1), try pr(2), try pr(3)])
        expectEqual(queue.waiting, [try pr(4)])
        rounds.end(try pr(1))
        rounds.end(try pr(2))
        await waitUntil { queue.running.count == 1 }
        expectEqual(queue.waiting, [try pr(4)])
        queue.stop()
        await queue.waitForEnd()
    }

    // A waiting job says what holds its PR up, and each change of that is told once.
    @Test func aWaitingJobSaysWhatHoldsItUp() throws {
        let queue = ReviewQueue(maxSessions: 1) { _ in }
        var told = 0
        queue.isReady = { _ in false }
        queue.isHeldUp = { _ in true }
        queue.heldUpChanged = { told += 1 }
        queue.add(try job(1, at: 1))
        queue.updateHeldUp()
        expectEqual(queue.heldUp, [try pr(1)])
        expectEqual(told, 1)
        queue.isHeldUp = { _ in false }
        queue.updateHeldUp()
        #expect(queue.heldUp.isEmpty && told == 2)
        queue.stop()
    }

    // A second add keeps the waiting job and its trigger, so a click that needs its own shape
    // gives the waiting job a new trigger instead, but only where its rule lets it.
    @Test func aWaitingJobTakesANewTriggerOnlyWhereItMay() throws {
        let queue = ReviewQueue(maxSessions: 1) { _ in }
        queue.isReady = { _ in false }
        let at = Date(timeIntervalSince1970: 10)
        let automatic = QueuedJob(pr: try pr(1), kind: .request, since: at, trigger: .newWork)
        let clicked = QueuedJob(pr: try pr(2), kind: .request, since: at, trigger: .handleNow)
        let answered = QueuedJob(pr: try pr(3), kind: .request, since: at, trigger: .answer)
        for job in [automatic, clicked, answered] {
            queue.add(job)
            queue.add(QueuedJob(pr: job.pr, kind: .request, since: at + 5, trigger: .rework))
            queue.retrigger(job.pr, kind: .request, to: .rework) {
                $0 == .newWork || $0 == .answer
            }
        }
        expectEqual(queue.waitingTrigger(of: try pr(1), kind: .request), .rework)
        expectEqual(queue.waitingTrigger(of: try pr(2), kind: .request), .handleNow)
        expectEqual(queue.waitingTrigger(of: try pr(3), kind: .request), .rework)
        #expect(queue.waitingTrigger(of: try pr(1), kind: .review) == nil)
        queue.stop()
    }

    // A round that ends while its session waits for the user (Requires attention) frees its slot,
    // so the next job starts. The queue counts rounds, not sessions.
    @Test func aSessionThatWaitsUsesNoSlot() async throws {
        let rounds = Rounds()
        let queue = ReviewQueue(maxSessions: 1) { await rounds.run($0) }
        let first = try pr(1)
        queue.add(try job(1, at: 10))
        queue.add(try job(2, at: 20))
        await waitUntil { rounds.started == [first] }
        // The round of PR 1 ends: its session stays and waits for the user.
        rounds.end(try pr(1))
        await waitUntil { rounds.started.count == 2 }
        expectEqual(queue.running, [try pr(2)])
        // A cancel ends a running round and drops a waiting job.
        queue.add(try job(3, at: 30))
        queue.cancel(try pr(3))
        queue.cancel(try pr(2))
        await waitUntil { queue.running.isEmpty }
        #expect(queue.waiting.isEmpty)
        expectEqual(rounds.started.count, 2)
    }

    // stop() cancels each running round at once, and waitForEnd() ends only when each of them
    // ended, also a round that takes time to stop (a git that ends at the end of its grace).
    @Test func waitForEndWaitsForEachStoppedRound() async throws {
        let gate = TestGate()
        let cancels = Recorder<PRKey>()
        let queue = ReviewQueue(maxSessions: 2) { job in
            await withTaskCancellationHandler {
                await gate.pass()
            } onCancel: {
                cancels.record(job.pr)
            }
        }
        queue.add(try job(1, at: 10))
        queue.add(try job(2, at: 20))
        #expect(await gate.waitUntilHolding(2))
        queue.stop()
        expectEqual(Set(cancels.values), [try pr(1), try pr(2)])
        let waitEnded = Recorder<Void>()
        let waiting = Task {
            await queue.waitForEnd()
            waitEnded.record(())
        }
        gate.open()
        await waitUntil { queue.running.count == 1 }
        #expect(waitEnded.values.isEmpty)
        gate.openAll()
        await ended(waiting)
        #expect(queue.running.isEmpty && waitEnded.values.count == 1)
    }

    // The reason of a halt is a part of the running job: a PR with no running job keeps none,
    // and the reason ends with the job, so it never reaches a later round of the PR. A stop gives
    // no reason.
    @Test func theReasonOfAHaltEndsWithItsJob() async throws {
        let rounds = Rounds()
        let queue = ReviewQueue(maxSessions: 2) { await rounds.run($0) }
        let (first, second) = (try pr(1), try pr(2))
        queue.setHalt(.userStop, of: first)
        #expect(queue.halt(of: first) == nil)
        queue.add(try job(1, at: 10))
        queue.add(try job(2, at: 20))
        await waitUntil { rounds.started.count == 2 }
        queue.setHalt(.requestGone, of: first)
        expectEqual(queue.halt(of: first), .requestGone)
        rounds.end(first)
        await waitUntil { queue.runningJob(of: first) == nil }
        #expect(queue.halt(of: first) == nil)
        queue.setHalt(.clonesRemoved, of: second)
        queue.stop()
        #expect(queue.halt(of: second) == nil)
        await queue.waitForEnd()
    }

    // Remove all clones drops what waits. A round that runs goes on, also one whose PR has another
    // round waiting.
    @Test func onlyWhatWaitsIsDropped() async throws {
        let rounds = Rounds()
        let queue = ReviewQueue(maxSessions: 1) { job in
            await rounds.run(job)
            #expect(!Task.isCancelled)
        }
        queue.add(try job(1, at: 10))
        await waitUntil { rounds.started.count == 1 }
        queue.add(QueuedJob(pr: try pr(1), kind: .conflict, since: .now))
        queue.add(try job(2, at: 20))
        queue.dropWaiting()
        #expect(queue.waiting.isEmpty)
        expectEqual(queue.running, [try pr(1)])
        rounds.end(try pr(1))
        await waitUntil { queue.running.isEmpty }
        expectEqual(rounds.started.count, 1)
    }

    // An Apply of the first PR stopped in its push after the click on its waiting job, so the job
    // runs with no click. The job of another PR keeps its own.
    @Test func aWaitingJobForgetsItsClick() async throws {
        let clicks = Recorder<Bool>()
        let queue = ReviewQueue(maxSessions: 1) { clicks.record($0.isClick) }
        queue.isReady = { _ in false }
        for number in 1...2 {
            var clicked = try job(number, at: Double(number))
            clicked.isClick = true
            queue.add(clicked)
        }
        queue.forgetClick(of: try pr(1))
        queue.isReady = { _ in true }
        queue.wake()
        await waitUntil { clicks.values.count == 2 }
        expectEqual(clicks.values, [false, true])
    }
}
