import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSessions

// Which window of which session gives the account's limits, through the lines of real rows, as
// only the limits of a session with a row count.

private let hr = 3_600_000

// Rows for the session IDs, so their rate limits count.
private func known(_ ids: String...) -> [AgentEntry] {
    ids.map { bg(id: nil, name: $0, sessionId: $0) }
}

@Suite("usage picks each window on its own")
struct UsageWindowsTests {
    @Test("an idle session that sends last with an old lower value does not win")
    func oldLower() {
        var r = registry()
        r.applyAgents([bg(id: "aaaaaaaa", name: "alpha", sessionId: "a")], sampledAt: 100)
        r.applyUsage("a", LiveUsage(rateLimits: RateLimits(sevenDay: win(34, 9 * hr))), at: 1000)
        r.applyUsage("b", LiveUsage(rateLimits: RateLimits(sevenDay: win(4, 9 * hr))), at: 2000)
        expectEqual(
            r.usage(),
            UsageSnapshot(
                sessionId: "a", name: "alpha", updatedAt: 1000,
                limits: RateLimits(sevenDay: win(34, 9 * hr))))
    }

    @Test("a new window beats a higher value of the old window")
    func newWindow() {
        var r = registry()
        r.applyAgents(known("a", "b"), sampledAt: 100)
        r.applyUsage("a", LiveUsage(rateLimits: RateLimits(fiveHour: win(90, 5 * hr))), at: 1000)
        r.applyUsage("b", LiveUsage(rateLimits: RateLimits(fiveHour: win(2, 10 * hr))), at: 2000)
        expectEqual(r.usage()?.limits.fiveHour, win(2, 10 * hr))
    }

    @Test("two resets 5 minutes apart count as one window")
    func fiveMinutes() {
        var r = registry()
        r.applyAgents(known("a", "b", "c"), sampledAt: 100)
        r.applyUsage("a", LiveUsage(rateLimits: RateLimits(sevenDay: win(50, 9 * hr))), at: 1000)
        r.applyUsage(
            "b", LiveUsage(rateLimits: RateLimits(sevenDay: win(20, 9 * hr + 300_000))), at: 2000)
        expectEqual(r.usage()?.limits.sevenDay, win(50, 9 * hr))
        r.applyUsage(
            "c", LiveUsage(rateLimits: RateLimits(sevenDay: win(60, 9 * hr - 300_000))), at: 3000)
        expectEqual(r.usage()?.limits.sevenDay, win(60, 9 * hr - 300_000))
    }

    @Test("resets more than 10 minutes apart are different windows")
    func elevenMinutes() {
        var r = registry()
        r.applyAgents(known("a", "b"), sampledAt: 100)
        r.applyUsage("a", LiveUsage(rateLimits: RateLimits(sevenDay: win(50, 9 * hr))), at: 1000)
        r.applyUsage(
            "b", LiveUsage(rateLimits: RateLimits(sevenDay: win(5, 9 * hr + 11 * 60_000))),
            at: 2000)
        expectEqual(r.usage()?.limits.sevenDay, win(5, 9 * hr + 11 * 60_000))
    }

    @Test("a value that is not finite never wins over a finite one")
    func notFinite() {
        var r = registry()
        r.applyAgents(known("a", "b"), sampledAt: 100)
        r.applyUsage("a", LiveUsage(rateLimits: RateLimits(sevenDay: win(10, 9 * hr))), at: 1000)
        r.applyUsage(
            "b", LiveUsage(rateLimits: RateLimits(sevenDay: win(.nan, 9 * hr))), at: 2000)
        expectEqual(r.usage()?.limits.sevenDay, win(10, 9 * hr))
    }

    @Test("the 5-hour and 7-day values can come from different sessions")
    func differentSessions() {
        var r = registry()
        r.applyAgents([bg(id: "bbbbbbbb", name: "beta", sessionId: "b")], sampledAt: 100)
        r.applyUsage(
            "a",
            LiveUsage(
                rateLimits: RateLimits(fiveHour: win(10, 5 * hr), sevenDay: win(5, 9 * hr))),
            at: 1000)
        r.applyUsage(
            "b",
            LiveUsage(
                rateLimits: RateLimits(fiveHour: win(3, 8 * hr), sevenDay: win(34, 9 * hr))),
            at: 900)
        expectEqual(
            r.usage(),
            UsageSnapshot(
                sessionId: "b", name: "beta", updatedAt: 900,
                limits: RateLimits(fiveHour: win(3, 8 * hr), sevenDay: win(34, 9 * hr))))
    }

    // An idle session keeps the last reading it had, for days, and that can be of another account.
    // So it only counts while no live session has one.
    @Test func aLiveSessionBeatsAHigherReadingOfAnIdleOne() {
        var r = registry()
        r.applyAgents(known("a", "b"), sampledAt: 100)
        let old = RateLimits(fiveHour: win(80, 5 * hr), sevenDay: win(92, 99 * hr))
        r.applyUsage("a", LiveUsage(rateLimits: old), at: 1000)
        r.tick(now: 2 * hr)
        expectEqual(r.usage()?.limits, old)
        r.applyUsage(
            "b", LiveUsage(rateLimits: RateLimits(sevenDay: win(12, 90 * hr))), at: 2 * hr)
        expectEqual(r.usage()?.limits.sevenDay, win(12, 90 * hr))
        // No live session says anything about the 5-hour limit.
        expectEqual(r.usage()?.limits.fiveHour, win(80, 5 * hr))
    }

    // A tie of use and time has one result, the reading of the lowest session ID (row D8 of
    // docs/ports/registry/DELIBERATE-DIFFERENCES.md).
    @Test("a tie in use and time gives the lowest session ID")
    func tie() {
        var r = registry()
        r.applyAgents(known("a", "b", "c"), sampledAt: 100)
        r.applyUsage("b", LiveUsage(rateLimits: RateLimits(sevenDay: win(40, 9 * hr))), at: 1000)
        r.applyUsage("a", LiveUsage(rateLimits: RateLimits(sevenDay: win(40, 9 * hr))), at: 1000)
        expectEqual(r.usage()?.sessionId, "a")
        r.applyUsage("a", LiveUsage(rateLimits: RateLimits(sevenDay: win(40, 9 * hr))), at: 900)
        r.applyUsage("c", LiveUsage(rateLimits: RateLimits(sevenDay: win(40, 9 * hr))), at: 1100)
        expectEqual(r.usage()?.sessionId, "c")
    }
}
