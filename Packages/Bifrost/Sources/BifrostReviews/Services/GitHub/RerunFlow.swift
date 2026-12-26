// The click on Re-run failed (docs/behaviour/reviews.md, "Re-running failed checks"): a fresh read
// of the head, and then for each workflow a read of its run and the one write that starts its
// failed jobs again, one after the other.
// - It only sends for the failed jobs that were on the screen. With another commit, or once one of
//   them has run again, nothing goes. A run that isn't done can't be started, so it's left alone.
// - What GitHub says no to is that workflow's own result, and the next one goes on.
// - A write in doubt is never sent again by itself, and nothing goes after it until the run says
//   that it did start. Each good poll looks for it, until half a minute has passed without that. A
//   click in that time only looks too.
// - Only memory knows of that. After a restart the click reads the run, which has started by then,
//   and GitHub starts no run that goes already.
// - None of this counts for the re-run that an agent may ask for (CIRule.maxRetries).
import BifrostFoundation
import Foundation
import Observation

@MainActor
@Observable
package final class RerunFlow {
    // A write that may still land: its run, and how often that had gone before.
    private struct Doubt: Equatable {
        var run: RunID
        var attempt: Int
        var at: Date
        var lost: GitHubError
    }

    // The last result of each PR, until the next click.
    package private(set) var results: [PRKey: RerunResult] = [:]
    package private(set) var running: Set<PRKey> = []
    private var inDoubt: [PRKey: Doubt] = [:]

    @ObservationIgnored private let sends: Bool
    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let turns: PRTurns
    @ObservationIgnored private let busy: @MainActor (PRKey) -> Bool
    @ObservationIgnored private let pause: @MainActor () async -> Void
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let eventLine: @MainActor (String) -> Void
    @ObservationIgnored private let log: LogWriter
    @ObservationIgnored private let now: () -> Date

    // sends: false leaves the write out. busy gives whether Bifrost has other work on the PR, pause
    // waits between two writes, ended asks for a poll, and the Event log gets eventLine and log.
    package init(
        sends: Bool, github: GitHubClient, turns: PRTurns = PRTurns(),
        busy: @escaping @MainActor (PRKey) -> Bool = { _ in false },
        pause: @escaping @MainActor () async -> Void = {},
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }, log: LogWriter = .none,
        now: @escaping () -> Date = Date.init
    ) {
        self.sends = sends
        self.github = github
        self.turns = turns
        self.busy = busy
        self.pause = pause
        self.ended = ended
        self.eventLine = eventLine
        self.log = log
        self.now = now
    }

    package func isInDoubt(_ pr: PRKey) -> Bool { inDoubt[pr] != nil }

    // The run of a workflow as it is now, for its name and whether it's done.
    package func read(_ run: RunID, of pr: PRKey) async throws(GitHubError) -> RunRead {
        guard let read = RunRead.decode(try await github.fetch(.run(pr.repo, run))) else {
            throw .badAnswer
        }
        return read
    }

    // Start the failed jobs of the offer again, which the window showed like this.
    package func rerun(_ pr: PRKey, _ offer: RerunOffer, click: UserClick) async {
        guard running.insert(pr).inserted else { return }
        defer { running.remove(pr) }
        // One that may still land is only looked for.
        guard inDoubt[pr] == nil else { return await settle(pr) }
        results[pr] = RerunResult(offer: offer)
        if let hold = await send(pr, offer, click: click) {
            results[pr]?.hold = hold
            results[pr]?.states = [:]
        }
    }

    // Look for each one in doubt. For after each good poll, so Refresh does it too.
    package func check() async {
        for pr in inDoubt.keys where running.insert(pr).inserted {
            await settle(pr)
            running.remove(pr)
        }
    }

    // Why nothing was sent at all, or nil.
    private func send(
        _ pr: PRKey, _ offer: RerunOffer, click: UserClick
    ) async -> RerunResult.Hold? {
        guard sends else { return .switchedOff }
        if busy(pr) || turns.isTaken(pr) { return .busy }
        await turns.take(pr)
        defer { turns.give(pr) }
        let fresh: HeadRead
        do throws(GitHubError) {
            fresh = try await HeadQueries.read(pr, client: github)
        } catch {
            log.record(.notRead(pr, error))
            return .failed(error)
        }
        log.worked(.reading(pr))
        // Work of Bifrost's own can start during the read.
        if busy(pr) { return .busy }
        guard fresh.head == offer.head, fresh.checks.onHead,
            Set(offer.runs.flatMap(\.jobs)).isSubset(of: fresh.checks.jobKey)
        else { return .changed }
        var hasSent = false
        for run in offer.runs {
            if hasSent { await pause() }
            guard let state = await start(run, pr, click: click, hasSent: &hasSent) else {
                // Nothing more goes while nobody knows of this one.
                results[pr]?.states[run.id] = .unsure
                for rest in offer.runs where results[pr]?.states[rest.id] == nil {
                    results[pr]?.states[rest.id] = .notStarted(.stopped)
                }
                break
            }
            results[pr]?.states[run.id] = state
        }
        if hasSent { ended() }
        return nil
    }

    // What became of one workflow, or nil while that isn't known.
    private func start(
        _ run: RerunOffer.Run, _ pr: PRKey, click: UserClick, hasSent: inout Bool
    ) async -> RerunResult.State? {
        let before: RunRead
        do throws(GitHubError) {
            before = try await read(run.id, of: pr)
        } catch {
            log.record(.notRead(pr, error))
            return .notStarted(.failed(error))
        }
        guard before.isDone else { return .notStarted(.running) }
        hasSent = true
        do throws(GitHubError) {
            _ = try await github.write(.rerunFailedJobs(pr.repo, run.id, by: .click(click)))
        } catch where !error.writeMayHaveHappened {
            note(error, pr)
            return .notStarted(.failed(error))
        } catch {
            let doubt = Doubt(run: run.id, attempt: before.attempt, at: now(), lost: error)
            guard await hasStarted(doubt, pr) == true else {
                note(error, pr)
                inDoubt[pr] = doubt
                return nil
            }
        }
        started(run.name, pr)
        return .started
    }

    // Whether the run has gone again since. nil: GitHub didn't say.
    private func hasStarted(_ doubt: Doubt, _ pr: PRKey) async -> Bool? {
        guard let run = try? await read(doubt.run, of: pr) else { return nil }
        return run.attempt > doubt.attempt || !run.isDone
    }

    // Without an answer the doubt ends as well, as the run may have been deleted. The next click
    // looks at the run before it sends anything.
    private func settle(_ pr: PRKey) async {
        guard let doubt = inDoubt[pr] else { return }
        let has = await hasStarted(doubt, pr) ?? false
        let isOver = now().timeIntervalSince(doubt.at) >= Submission.settleTime
        guard has || isOver else { return }
        inDoubt[pr] = nil
        let name = results[pr]?.offer.runs.first { $0.id == doubt.run }?.name ?? ""
        results[pr]?.states[doubt.run] = has ? .started : .notStarted(.failed(doubt.lost))
        if has { started(name, pr) }
    }

    private static let rerunning = "Re-running failed checks"

    private func note(_ error: GitHubError, _ pr: PRKey) {
        log.record(.notSent(.on(pr, Self.rerunning), "the re-run", pr, error))
    }

    private func started(_ name: String, _ pr: PRKey) {
        log.worked(.on(pr, Self.rerunning))
        eventLine(
            "Reviews: Started the failed jobs of \(withoutHiddenCharacters(name)) again for "
                + "\(pr.text).")
    }
}
