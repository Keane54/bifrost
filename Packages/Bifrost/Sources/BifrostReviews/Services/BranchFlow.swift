// The click on Update branch (docs/behaviour/reviews.md, "Updating a branch"): a fresh read, one
// write with the commit that was on the screen, and a read of the branch, which decides what
// happened. GitHub's own answer decides nothing, as the update can land a moment after it.
// - A write in doubt is never sent again by itself. Each good poll looks for it, until the branch
//   has changed or half a minute has passed without that. A click in that time only looks too: it
//   isn't known whether GitHub checks the commit it expects when it takes the call or when it
//   merges, so two calls could make two merges.
// - Only memory knows of that. After a restart the sheet reads the branch again, and so does the
//   click, which finds the first one if it has landed by then.
// - What GitHub said no to or didn't answer is a record in the Event log, once for each click.
import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

@MainActor
@Observable
package final class BranchFlow {
    // A write that may still land.
    private struct Sent: Equatable {
        var pr: PRKey
        var head: CommitID
        var target: String
        var at: Date
        // Why there was no answer, and whether the Event log has it.
        var lost: GitHubError?
        var isLogged = false
    }

    // What the branch says of an update.
    private enum Sight {
        case updated(CommitID)
        case unchanged
        case changed(by: String?)
        // The read failed.
        case unknown
        // GitHub has a new commit and doesn't list it yet.
        case unlisted
    }

    // The last result of each PR, until clear or the next click.
    package private(set) var results: [PRKey: UpdateResult] = [:]
    package private(set) var running: Set<PRKey> = []
    private var inDoubt: [PRKey: Sent] = [:]

    @ObservationIgnored private let sends: Bool
    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let merger: MergeFlow
    @ObservationIgnored private let busy: @MainActor (PRKey) -> Bool
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let eventLine: @MainActor (String) -> Void
    @ObservationIgnored private let log: LogWriter
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let turns: PRTurns

    // sends: false leaves the write out. merger is the other write that changes the branch, so the
    // two know of each other. busy gives whether Bifrost has other work on the PR (a round or a
    // review that goes), ended asks for a poll, and eventLine and log write to the Event log.
    package init(
        sends: Bool, github: GitHubClient, merger: MergeFlow, turns: PRTurns,
        busy: @escaping @MainActor (PRKey) -> Bool,
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }, log: LogWriter = .none,
        now: @escaping () -> Date = Date.init
    ) {
        self.sends = sends
        self.turns = turns
        self.github = github
        self.merger = merger
        self.busy = busy
        self.ended = ended
        self.eventLine = eventLine
        self.log = log
        self.now = now
        merger.updates = self
    }

    // One was sent and may still land, so a click only looks for it.
    package func isInDoubt(_ pr: PRKey) -> Bool { inDoubt[pr] != nil }

    // The branch may be about to change, so nothing merges.
    package func isBusy(_ pr: PRKey) -> Bool { running.contains(pr) || isInDoubt(pr) }

    // The PR as it is now, and the commits an update would bring in, for the sheet.
    package func read(_ pr: PRKey) async throws(GitHubError) -> BranchNow {
        try await BranchQueries.now(pr, on: github)
    }

    package func incoming(
        _ pr: PRKey, from target: String
    ) async throws(GitHubError) -> IncomingCommits {
        try await BranchQueries.incoming(pr, from: target, on: github)
    }

    // Update the branch of the PR, which the sheet showed like this.
    package func update(_ pr: PRKey, _ shown: BranchNow, click: UserClick) async {
        guard running.insert(pr).inserted else { return }
        results[pr] = nil
        results[pr] = await result(pr, shown, click: click)
        running.remove(pr)
    }

    // The result has been seen.
    package func clear(_ pr: PRKey) { results[pr] = nil }

    // Look for each update in doubt. For after each good poll, so Refresh does it too.
    package func check() async {
        for (pr, sent) in inDoubt where !running.contains(pr) {
            let result = await settle(sent)
            // A click in the meantime has its own result.
            guard let result, inDoubt[pr] == sent, !running.contains(pr) else { continue }
            results[pr] = end(pr, result)
        }
    }

    private func result(
        _ pr: PRKey, _ shown: BranchNow, click: UserClick
    ) async -> UpdateResult {
        guard sends else { return .switchedOff }
        if let sent = inDoubt[pr] {
            guard let result = await settle(sent) else { return .notConfirmed }
            return end(pr, result)
        }
        if busy(pr) || merger.isBusy(pr) || turns.isTaken(pr) { return .held(.busy) }
        await turns.take(pr)
        defer { turns.give(pr) }
        let fresh: BranchNow
        do throws(GitHubError) {
            fresh = try await BranchQueries.now(pr, on: github)
        } catch {
            log.record(.notRead(pr, error))
            return .failed(error)
        }
        log.worked(.reading(pr))
        // A click from before a restart got there, or somebody did the same on GitHub.
        if fresh.target == shown.target, let merge = fresh.update(of: shown.head) {
            log.worked(.on(pr, Self.updating))
            return .updated(target: shown.target, from: shown.head, to: merge)
        }
        if let hold = fresh.hold(since: shown) { return .held(hold) }
        // Work of Bifrost's own can start during the read.
        if busy(pr) { return .held(.busy) }

        defer { ended() }
        var sent = Sent(pr: pr, head: shown.head, target: shown.target, at: now())
        do throws(GitHubError) {
            _ = try await github.write(.updateBranch(pr: fresh.id, head: shown.head, click: click))
        } catch where !error.writeMayHaveHappened {
            // Only a refusal says for sure that it isn't there.
            switch await look(sent) {
            case .updated(let merge):
                log.worked(.on(pr, Self.updating))
                return .updated(target: sent.target, from: sent.head, to: merge)
            case .changed(let author): return .pushedFirst(by: author)
            case .unlisted: return .pushedFirst(by: nil)
            case .unchanged, .unknown:
                note(error, pr)
                return .failed(error)
            }
        } catch {
            sent.lost = error
        }
        inDoubt[pr] = sent
        guard let result = await settle(sent) else {
            if let lost = sent.lost {
                note(lost, pr)
                inDoubt[pr]?.isLogged = true
            }
            return .notConfirmed
        }
        return end(pr, result)
    }

    private static let updating = "Updating the branch"

    private func note(_ error: GitHubError, _ pr: PRKey) {
        log.record(.notSent(.on(pr, Self.updating), "the branch update", pr, error))
    }

    // What became of the one in doubt, or nil while that's open.
    private func settle(_ sent: Sent) async -> UpdateResult? {
        let isOver = now().timeIntervalSince(sent.at) >= Submission.settleTime
        return switch await look(sent) {
        case .updated(let merge): .updated(target: sent.target, from: sent.head, to: merge)
        case .changed: .cannotTell
        case .unlisted: isOver ? .cannotTell : nil
        case .unchanged: isOver ? .notThere : nil
        case .unknown: nil
        }
    }

    // With another target by now, the merge may be of that one, so it's only a change.
    private func look(_ sent: Sent) async -> Sight {
        guard let now = try? await BranchQueries.now(sent.pr, on: github) else { return .unknown }
        if now.target == sent.target, let merge = now.update(of: sent.head) {
            return .updated(merge)
        }
        if now.head == sent.head { return .unchanged }
        let isListed = now.commits.contains { $0.id == now.head }
        return isListed ? .changed(by: now.headAuthor) : .unlisted
    }

    private func end(_ pr: PRKey, _ result: UpdateResult) -> UpdateResult {
        let sent = inDoubt.removeValue(forKey: pr)
        if case .updated(let target, _, _) = result {
            log.worked(.on(pr, Self.updating))
            eventLine("Reviews: Updated \(pr.text) with \(withoutHiddenCharacters(target)).")
        } else if let sent, !sent.isLogged {
            // With no error, GitHub took it and the branch doesn't show it.
            note(sent.lost ?? .unknownOutcome(""), pr)
        }
        return result
    }
}
