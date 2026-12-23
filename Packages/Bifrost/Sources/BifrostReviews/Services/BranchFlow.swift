// The click on Update branch (docs/behaviour/reviews.md, "Updating a branch"): a fresh read, one
// write with the commit that was on the screen, and a read of the branch, which decides what
// happened. GitHub's own answer decides nothing, as the update can land a moment after it.
// - A write in doubt is never sent again by itself. Each good poll looks for it, until the branch
//   has changed or half a minute has passed without that. A click in that time only looks too: it
//   isn't known whether GitHub checks the commit it expects when it takes the call or when it
//   merges, so two calls could make two merges.
// - Only memory knows of that. After a restart the sheet reads the branch again, and so does the
//   click, which finds the first one if it has landed by then.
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
            let result = await settle(sent)
            // A click in the meantime has its own result.
            guard let result, inDoubt[pr] == sent, !running.contains(pr) else { continue }
            results[pr] = end(pr, result)
        }
    }

    private func result(
        _ pr: PRKey, _ shown: BranchNow, click: UserClick
    ) async -> UpdateResult {
        if let sent = inDoubt[pr] {
            guard let result = await settle(sent) else { return .notConfirmed }
            return end(pr, result)
        }
        if busy(pr) { return .held(.busy) }
        let fresh: BranchNow
        do throws(GitHubError) {
            fresh = try await BranchQueries.now(pr, on: github)
        } catch {
            return .failed(error)
        }
        // A click from before a restart got there, or somebody did the same on GitHub.
        if fresh.target == shown.target, let merge = fresh.update(of: shown.head) {
            return .updated(target: shown.target, from: shown.head, to: merge)
        }
        if let hold = fresh.hold(since: shown) { return .held(hold) }
        // Work of Bifrost's own can start during the read.
        if busy(pr) { return .held(.busy) }

        defer { ended() }
        let sent = Sent(pr: pr, head: shown.head, target: shown.target, at: now())
        do throws(GitHubError) {
            _ = try await github.write(.updateBranch(pr: fresh.id, head: shown.head, click: click))
        } catch where !error.writeMayHaveHappened {
            // Only a refusal says for sure that it isn't there.
            return switch await look(sent) {
            case .updated(let merge):
                .updated(target: sent.target, from: sent.head, to: merge)
            case .changed(let author): .pushedFirst(by: author)
            case .unlisted: .pushedFirst(by: nil)
            case .unchanged, .unknown: .failed(error)
            }
        } catch {}
        inDoubt[pr] = sent
        guard let result = await settle(sent) else { return .notConfirmed }
        return end(pr, result)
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
        inDoubt[pr] = nil
        if case .updated(let target, _, _) = result {
            eventLine("Reviews: Updated \(pr.text) with \(withoutHiddenCharacters(target)).")
        }
        return result
    }
}
