// What the watchdog asks the runtime to do after a tick.
package enum WatchdogAction: Equatable, Sendable {
    case ping(Int)
    case killOverMemory(UInt64)
    case killHung
    case killBusy
}

// Watches a host's memory and whether it still answers. The runtime ticks it about every
// footprintPoll with the host's footprint, and it pings every pingEvery. A ping that's still
// unanswered when the next one is due is a missed pong, and missedPongs of them in a row kill the
// host. macOS has no memory cap of its own for a process, so a footprint over the cap kills it too,
// and so does a processor core that the host keeps mostly busy for all of busyFor. A module that
// loops in small steps answers every ping and would drain the battery with nobody looking.
//
// A tick that comes more than two pings after the last one means the Mac slept or App Nap held
// Bifrost's timers, and then a missing pong says nothing about the host, so the count starts
// again. Otherwise a module would come back from sleep as "stopped responding".
package struct Watchdog: Sendable {
    private let pingEvery: Duration
    private let missedPongs: Int
    private let footprintCap: UInt64
    private let busyFor: Duration
    // Where the stretch began that the host's processor time is measured over, and what it had
    // used by then.
    private var stretch: (start: Duration, cpuTime: Duration)?
    private var lastTick: Duration?
    private var lastPing: Duration?
    private var pingID = 0
    // The last ping hasn't had its pong yet.
    private var waiting = false
    private var missed = 0

    package init(limits: ModuleLimits) {
        pingEvery = limits.pingEvery
        missedPongs = limits.missedPongs
        footprintCap = UInt64(max(limits.footprintBytes, 0))
        busyFor = limits.busyFor
    }

    // now is any steadily rising time, such as the time since the run started.
    package mutating func tick(at now: Duration, footprint: UInt64?, cpuTime: Duration? = nil)
        -> [WatchdogAction]
    {
        if let footprint, footprint > footprintCap { return [.killOverMemory(footprint)] }
        if let lastTick, now - lastTick > pingEvery * 2 {
            missed = 0
            waiting = false
            lastPing = nil
            stretch = nil
        }
        lastTick = now
        if let cpuTime, isBusy(at: now, cpuTime) { return [.killBusy] }
        if let lastPing, now - lastPing < pingEvery { return [] }
        if waiting {
            missed += 1
            if missed >= missedPongs { return [.killHung] }
        }
        pingID = pingID == Int(Int32.max) ? 1 : pingID + 1
        lastPing = now
        waiting = true
        return [.ping(pingID)]
    }

    // Three quarters of a core over a whole stretch, and each stretch that ends makes way for the
    // next, so a busy half minute now and then never counts.
    private mutating func isBusy(at now: Duration, _ cpuTime: Duration) -> Bool {
        guard let last = stretch else {
            stretch = (now, cpuTime)
            return false
        }
        let length = now - last.start
        guard length >= busyFor else { return false }
        stretch = (now, cpuTime)
        return cpuTime - last.cpuTime >= length * 3 / 4
    }

    // Any pong for a ping that went out shows the host is still running its main queue, so it
    // clears the count, even a late one. Only the last ping's pong ends the wait for it.
    package mutating func ponged(_ id: Int) {
        guard id >= 1, id <= pingID else { return }
        missed = 0
        if id == pingID { waiting = false }
    }
}
