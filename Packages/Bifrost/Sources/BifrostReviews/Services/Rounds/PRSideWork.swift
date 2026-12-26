// What runs on a PR beside its rounds: your own request, an Apply, Discard changes and the clean-up
// of a PR that went away (SideWork). Each runs in a task that this owns, and no round of the PR
// starts until it has ended. The end of any of them goes through ended, where ReviewRounds wakes
// the queue, so a click that came meanwhile never waits for the next poll. Whether one may start is
// for the rules of each (RequestGate, ApplyRule).
import Foundation
import Observation

@MainActor
@Observable
final class PRSideWork {
    private struct Work {
        // The items an Apply covers.
        let items: Set<NodeID>
        let cancel: () -> Void
        let waitForEnd: () async -> Void
    }

    private var works: [PRKey: [SideWork: Work]] = [:]
    // Something started or ended.
    @ObservationIgnored private let changed: () -> Void
    // One ended, and has left the list.
    @ObservationIgnored private let ended: (SideWork, PRKey) -> Void

    init(changed: @escaping () -> Void, ended: @escaping (SideWork, PRKey) -> Void) {
        self.changed = changed
        self.ended = ended
    }

    // Run the work in a task. The caller has checked that nothing in its way runs on the PR.
    @discardableResult
    func start<Value: Sendable>(
        _ kind: SideWork, on pr: PRKey, items: Set<NodeID> = [],
        _ body: @escaping @MainActor () async -> Value
    ) -> Task<Value, Never> {
        let task = Task {
            let value = await body()
            works[pr]?[kind] = nil
            if works[pr]?.isEmpty == true { works[pr] = nil }
            changed()
            ended(kind, pr)
            return value
        }
        works[pr, default: [:]][kind] = Work(
            items: items, cancel: { task.cancel() }, waitForEnd: { _ = await task.value })
        changed()
        return task
    }

    func running(on pr: PRKey) -> Set<SideWork> {
        Set(works[pr].map { Array($0.keys) } ?? [])
    }

    // True while something runs on the PR. A caller that leaves a kind out says why.
    func isBusy(_ pr: PRKey, except left: Set<SideWork> = []) -> Bool {
        !running(on: pr).isSubset(of: left)
    }

    // The items that the Apply of the PR covers while it runs.
    func applying(_ pr: PRKey) -> Set<NodeID> { works[pr]?[.apply]?.items ?? [] }

    // A quit, or Watch GitHub off. Your own request and an Apply go on at the next start from what
    // they saved. A discard and a clean-up change the copy, so they run to their end.
    func stop() {
        for work in works.values {
            work[.ownRequest]?.cancel()
            work[.apply]?.cancel()
        }
    }

    // Wait for the end of everything that runs, one kind after another.
    func waitForEnd() async {
        for kind in SideWork.allCases {
            for work in works.values.compactMap({ $0[kind] }) { await work.waitForEnd() }
        }
    }

    // Wait for the end of the one of that kind on the PR. A test does.
    func waitForEnd(of kind: SideWork, on pr: PRKey) async {
        await works[pr]?[kind]?.waitForEnd()
    }
}
