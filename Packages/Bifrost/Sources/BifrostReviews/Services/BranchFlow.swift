// The click on Update branch (docs/behaviour/reviews.md, "Updating a branch"): a fresh read, one
// write with the commit that was on the screen, and a read of the branch, which decides what
// happened. GitHub's own answer decides nothing, as the update can land a moment after it.
// - A write in doubt is never sent again by itself. Each good poll looks for it, until the branch
//   has it, has gone on without it, or hasn't changed for half a minute.
// - Only memory knows of that. After a restart the sheet reads the branch again, and a second click
//   can't do it twice: it expects the same commit, which isn't the newest one any more once the
//   first click has worked.
import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

@MainActor
@Observable
package final class BranchFlow {
    // A write that may still land.
    private struct Sent: Equatable {
        var head: CommitID
        var target: String
        var at: Date
    }

    // What the branch says of an update from a commit.
    private enum Sight {
        case settled(UpdateResult)
        case unchanged
        case unclear
    }

    // The last result of each PR, until clear or the next click.
    package private(set) var results: [PRKey: UpdateResult] = [:]
    package private(set) var running: Set<PRKey> = []
    @ObservationIgnored private var inDoubt: [PRKey: Sent] = [:]

    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let busy: @MainActor (PRKey) -> Bool
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let eventLine: @MainActor (String) -> Void
    @ObservationIgnored private let now: () -> Date

    // busy gives whether Bifrost has other work on the PR (a round, a merge or a review that goes),
    // ended asks for a poll, and eventLine adds a line to the Event log.
    package init(
        github: GitHubClient, busy: @escaping @MainActor (PRKey) -> Bool,
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in },
        now: @escaping () -> Date = Date.init
    ) {
        self.github = github
        self.busy = busy
        self.ended = ended
        self.eventLine = eventLine
        self.now = now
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
            let started = now()
            let sight = await look(pr, sent.head, sent.target)
            // A click in the meantime has its own result.
            guard inDoubt[pr] == sent, !running.contains(pr) else { continue }
            switch sight {
            case .settled(let result): results[pr] = settled(pr, result)
            case .unchanged where started.timeIntervalSince(sent.at) >= Submission.settleTime:
                results[pr] = settled(pr, .notThere)
            case .unchanged, .unclear: break
            }
        }
    }

    private func result(
        _ pr: PRKey, _ shown: BranchNow, click: UserClick
    ) async -> UpdateResult {
        if busy(pr) { return .held(.busy) }
        let fresh: BranchNow
        do throws(GitHubError) {
            fresh = try await BranchQueries.now(pr, on: github)
        } catch {
            return .failed(error)
        }
        // An earlier click got there after all, or somebody did the same on GitHub.
        if let merge = fresh.update(of: shown.head) {
            return settled(pr, .updated(target: shown.target, from: shown.head, to: merge))
        }
        if let hold = fresh.hold(since: shown) { return .held(hold) }
        // Work of Bifrost's own can start during the read.
        if busy(pr) { return .held(.busy) }

        var refusal: GitHubError?
        let sent = Sent(head: shown.head, target: shown.target, at: now())
        do throws(GitHubError) {
            _ = try await github.write(.updateBranch(pr: fresh.id, head: shown.head, click: click))
            inDoubt[pr] = sent
        } catch {
            if error.writeMayHaveHappened { inDoubt[pr] = sent } else { refusal = error }
        }
        let sight = await look(pr, shown.head, shown.target)
        ended()
        if case .settled(let result) = sight { return settled(pr, result) }
        return refusal.map(UpdateResult.failed) ?? .notConfirmed
    }

    // GitHub may show the new commit before it lists it, and then the next look decides.
    private func look(_ pr: PRKey, _ head: CommitID, _ target: String) async -> Sight {
        guard let now = try? await BranchQueries.now(pr, on: github) else { return .unclear }
        if let merge = now.update(of: head) {
            return .settled(.updated(target: target, from: head, to: merge))
        }
        if now.head == head { return .unchanged }
        return now.commits.contains { $0.id == now.head } ? .settled(.held(now.pushed)) : .unclear
    }

    private func settled(_ pr: PRKey, _ result: UpdateResult) -> UpdateResult {
        if inDoubt.removeValue(forKey: pr) != nil, case .updated(let target, _, _) = result {
            eventLine("Reviews: Updated \(pr.text) with \(withoutHiddenCharacters(target)).")
        }
        return result
    }
}
