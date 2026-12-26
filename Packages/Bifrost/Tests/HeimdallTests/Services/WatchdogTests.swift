import BifrostTestSupport
import Testing

@testable import Heimdall

// The watchdog with the standard limits: a ping every second, a kill after five missed pongs and
// a 256 MB footprint cap.
@Suite("watchdog")
struct WatchdogTests {
    // The ids of the pings among the actions.
    private func pings(_ actions: [WatchdogAction]) -> [Int] {
        actions.compactMap { action -> Int? in
            guard case .ping(let id) = action else { return nil }
            return id
        }
    }

    @Test func fiveOnTimeMissesKill() {
        var watchdog = Watchdog(limits: .standard)
        var sent: [Int] = []
        for step in 0..<20 {
            let actions = watchdog.tick(at: .milliseconds(250 * step), footprint: 1_000_000)
            #expect(!actions.contains(.killHung), "tick \(step)")
            sent += pings(actions)
        }
        expectEqual(sent, [1, 2, 3, 4, 5])
        expectEqual(watchdog.tick(at: .seconds(5), footprint: 1_000_000), [.killHung])
    }

    // RF1: the Mac slept or App Nap held the timers, so the misses before the gap don't count.
    @Test func aLateTickStartsTheCountAgain() {
        var watchdog = Watchdog(limits: .standard)
        for second in 0...4 {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        expectEqual(watchdog.tick(at: .seconds(64), footprint: nil), [.ping(6)])
        for second in 65...68 {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        expectEqual(watchdog.tick(at: .seconds(69), footprint: nil), [.killHung])
    }

    // A gap of two pings is still on time, so ticks a second apart count every miss.
    @Test func aTickTwoPingsLateStillCounts() {
        var watchdog = Watchdog(limits: .standard)
        for second in [0, 2, 4, 6, 8] {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        expectEqual(watchdog.tick(at: .seconds(10), footprint: nil), [.killHung])
    }

    @Test func aPongClearsTheCount() {
        var watchdog = Watchdog(limits: .standard)
        var last = 0
        for second in 0...4 {
            last = pings(watchdog.tick(at: .seconds(second), footprint: nil)).last ?? last
        }
        watchdog.ponged(last)
        for second in 5...9 {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        expectEqual(watchdog.tick(at: .seconds(10), footprint: nil), [.killHung])
    }

    // A late pong still shows the host is running, but one for a ping that never went out shows
    // nothing.
    @Test func onlyAPongForAPingSentCounts() {
        var watchdog = Watchdog(limits: .standard)
        for second in 0...3 { _ = watchdog.tick(at: .seconds(second), footprint: nil) }
        watchdog.ponged(2)
        for second in 4...7 {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        watchdog.ponged(99)
        expectEqual(watchdog.tick(at: .seconds(8), footprint: nil), [.killHung])
    }

    @Test func overTheFootprintCapKills() {
        var watchdog = Watchdog(limits: .standard)
        expectEqual(watchdog.tick(at: .zero, footprint: 268_435_456), [.ping(1)])
        expectEqual(
            watchdog.tick(at: .milliseconds(250), footprint: 300_000_000),
            [.killOverMemory(300_000_000)])
    }

    // The actions of ticks four a second from start to end, for a host that answers every ping and
    // has used the processor time the test gives for each second.
    private func ticks(
        _ watchdog: inout Watchdog, from start: Int = 0, to end: Int,
        cpuTime: (Double) -> Double
    ) -> [WatchdogAction] {
        var actions: [WatchdogAction] = []
        for step in (start * 4)...(end * 4) {
            let now = Double(step) / 4
            let new = watchdog.tick(
                at: .seconds(now), footprint: nil, cpuTime: .seconds(cpuTime(now)))
            for id in pings(new) { watchdog.ponged(id) }
            actions += new.filter { if case .ping = $0 { false } else { true } }
        }
        return actions
    }

    // A module that loops in small steps answers its pings all the while.
    @Test func aCoreBusyForAMinuteKills() {
        var watchdog = Watchdog(limits: .standard)
        expectEqual(ticks(&watchdog, to: 59) { $0 * 0.9 }, [])
        expectEqual(ticks(&watchdog, from: 60, to: 60) { $0 * 0.9 }, [.killBusy])
    }

    // Half a core for as long as it likes, and a whole one for half a minute, are fine, and what
    // the host used around a sleep says nothing about how long it took.
    @Test func aModuleThatWorksHardNowAndThenGoesOn() {
        var half = Watchdog(limits: .standard)
        expectEqual(ticks(&half, to: 300) { $0 / 2 }, [])
        var burst = Watchdog(limits: .standard)
        expectEqual(ticks(&burst, to: 300) { min($0, 30) }, [])
        var slept = Watchdog(limits: .standard)
        expectEqual(ticks(&slept, to: 40) { $0 }, [])
        expectEqual(ticks(&slept, from: 100, to: 150) { $0 }, [])
    }

    @Test func noFootprintIsNoKill() {
        var watchdog = Watchdog(limits: .standard)
        expectEqual(watchdog.tick(at: .zero, footprint: nil), [.ping(1)])
        expectEqual(watchdog.tick(at: .milliseconds(250), footprint: nil), [])
    }
}
