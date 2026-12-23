import Dispatch
import Synchronization

// The one timer behind every FolderWatcher's polling. While any watcher on it watches a folder,
// each tick asks every one of them to look at all its folders, and as their looks run on this
// poll's queue too, one tick checks every dev module's folder in one pass. Once no watcher watches
// anything the timer goes, so nothing wakes up for it. The hub only watches while Developer mode
// is on and a dev module is loaded, which makes those the only times Bifrost polls.
//
// The poll is the safety net for what kqueue and FSEvents both miss: on a busy Mac fseventsd has
// run minutes late or lost events outright, so a change neither reports is still found within one
// interval. The app uses shared, and a test makes its own so it can tell when polling runs.
package final class FolderPoll: Sendable {
    package static let shared = FolderPoll()

    private struct State {
        var members: [ObjectIdentifier: @Sendable () -> Void] = [:]
        var timer: (any DispatchSourceTimer)?
        var ticks = 0
    }

    // The serial queue every look of the watchers on this poll runs on. It's user-initiated, as an
    // author is waiting to see the build, and each look is only a few lstat calls.
    let queue = DispatchQueue(label: "bifrost.folder-watcher", qos: .userInitiated)
    private let interval: Duration
    private let state = Mutex(State())

    package init(interval: Duration = .seconds(1)) {
        self.interval = interval
    }

    // True while the timer runs, which is while some watcher on this poll watches a folder.
    package var isRunning: Bool { state.withLock { $0.timer != nil } }

    // How many times the timer has fired.
    package var ticks: Int { state.withLock { $0.ticks } }

    // Adds a watcher, whose tick is called on the queue at every tick, and starts the timer if it
    // wasn't running. The timer's 100 ms of leeway lets the system fire it with other wakeups.
    func join(_ member: ObjectIdentifier, tick: @escaping @Sendable () -> Void) {
        state.withLock { state in
            state.members[member] = tick
            guard state.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let every = interval.dispatchInterval
            timer.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.activate()
            state.timer = timer
        }
    }

    // Takes a watcher off, and stops the timer once none is left.
    func leave(_ member: ObjectIdentifier) {
        state.withLock { state in
            state.members[member] = nil
            guard state.members.isEmpty, let timer = state.timer else { return }
            timer.cancel()
            state.timer = nil
        }
    }

    private func tick() {
        let members = state.withLock { state in
            state.ticks += 1
            return Array(state.members.values)
        }
        for tick in members { tick() }
    }
}

extension Duration {
    // The duration for a dispatch timer, to the nanosecond.
    var dispatchInterval: DispatchTimeInterval {
        let (seconds, attoseconds) = components
        return .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
    }

    // The duration in seconds, as CoreServices takes it.
    var timeInterval: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
