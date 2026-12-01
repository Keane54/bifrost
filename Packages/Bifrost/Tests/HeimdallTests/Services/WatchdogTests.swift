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
        #expect(sent == [1, 2, 3, 4, 5])
        #expect(watchdog.tick(at: .seconds(5), footprint: 1_000_000) == [.killHung])
    }

    // RF1: the Mac slept or App Nap held the timers, so the misses before the gap don't count.
    @Test func aLateTickStartsTheCountAgain() {
        var watchdog = Watchdog(limits: .standard)
        for second in 0...4 {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        #expect(watchdog.tick(at: .seconds(64), footprint: nil) == [.ping(6)])
        for second in 65...68 {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        #expect(watchdog.tick(at: .seconds(69), footprint: nil) == [.killHung])
    }

    // A gap of two pings is still on time, so ticks a second apart count every miss.
    @Test func aTickTwoPingsLateStillCounts() {
        var watchdog = Watchdog(limits: .standard)
        for second in [0, 2, 4, 6, 8] {
            #expect(!watchdog.tick(at: .seconds(second), footprint: nil).contains(.killHung))
        }
        #expect(watchdog.tick(at: .seconds(10), footprint: nil) == [.killHung])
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
        #expect(watchdog.tick(at: .seconds(10), footprint: nil) == [.killHung])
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
        #expect(watchdog.tick(at: .seconds(8), footprint: nil) == [.killHung])
    }

    @Test func overTheFootprintCapKills() {
        var watchdog = Watchdog(limits: .standard)
        #expect(watchdog.tick(at: .zero, footprint: 268_435_456) == [.ping(1)])
        #expect(
            watchdog.tick(at: .milliseconds(250), footprint: 300_000_000)
                == [.killOverMemory(300_000_000)])
    }

    @Test func noFootprintIsNoKill() {
        var watchdog = Watchdog(limits: .standard)
        #expect(watchdog.tick(at: .zero, footprint: nil) == [.ping(1)])
        #expect(watchdog.tick(at: .milliseconds(250), footprint: nil) == [])
    }
}
