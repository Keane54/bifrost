// One writer for each pull request (docs/behaviour/reviews.md, "A submission"). A submission of
// your draft, the writes of a round or an Apply, a merge and an update of the branch each take the
// PR's turn before their last read of GitHub and give it back after their last write, so none of
// them decides on something another one is just changing. The turns go in the order they were asked
// for. The work runs in the task of whoever took the turn, so a quit still stops it.
import Foundation

@MainActor
package final class PRTurns {
    // Who waits for each PR whose turn is taken.
    private(set) var waiting: [PRKey: [CheckedContinuation<Void, Never>]] = [:]

    package init() {}

    package func isTaken(_ pr: PRKey) -> Bool { waiting[pr] != nil }

    // Wait for the turn of the PR. Whoever took it gives it back, however its work ends.
    package func take(_ pr: PRKey) async {
        guard isTaken(pr) else {
            waiting[pr] = []
            return
        }
        await withCheckedContinuation { waiting[pr, default: []].append($0) }
    }

    package func give(_ pr: PRKey) {
        guard var next = waiting[pr], !next.isEmpty else {
            waiting[pr] = nil
            return
        }
        let first = next.removeFirst()
        waiting[pr] = next
        first.resume()
    }
}
