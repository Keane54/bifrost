import Synchronization

// At most a few of a test's cases at once. A parameterised test whose every case starts processes
// would otherwise start them all together, and that burst holds up every other test waiting on a
// process of its own, long enough on a loaded Mac for one to reach its wait limit. A case takes a
// place with `await limit.enter()` and gives it back with `defer { limit.leave() }`, and places go
// to the cases in the order they asked.
package final class RunLimit: Sendable {
    private struct State {
        var free: Int
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    package init(_ count: Int) {
        state = Mutex(State(free: count))
    }

    // Waits for a place.
    package func enter() async {
        await withCheckedContinuation { (place: CheckedContinuation<Void, Never>) in
            let now = state.withLock { state in
                guard state.free == 0 else {
                    state.free -= 1
                    return true
                }
                state.waiting.append(place)
                return false
            }
            if now { place.resume() }
        }
    }

    // Gives the place back, to the case that has waited longest.
    package func leave() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiting.isEmpty else {
                state.free += 1
                return nil
            }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}
