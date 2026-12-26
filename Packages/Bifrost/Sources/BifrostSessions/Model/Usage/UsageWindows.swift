import Foundation

// The usage limits of the account, worked out from what each session last said about them
// (docs/behaviour/usage.md). SessionRegistry keeps the lines and puts a name to the result.

// The last usage line of a session. A line without rate limits keeps the rate limits of the
// session. limitsAt is the time of the line that had them.
struct UsageLine {
    var usage: LiveUsage
    var updatedAt: Int
    var limitsAt: Int?
}

// The account's limits as the lines of all sessions give them, and the session and the time of
// the line they came from.
struct UsageWindows: Equatable {
    var limits: RateLimits
    var sessionId: String
    var at: Int

    // A rate limit window counts only when it resets within this time from now.
    static let horizon = Duration.seconds(8 * 24 * 60 * 60)
    // Two rate window readings with resetsAt values within this time are the same window.
    static let sameWindowTime = Duration.seconds(10 * 60)

    // The windows that reset from now to now + horizon, or nil when none does.
    static func trusted(_ limits: RateLimits?, now: Int) -> RateLimits? {
        let last = now + Int(horizon / .milliseconds(1))
        let inRange = { (window: RateWindow?) in
            window.flatMap { (now...last).contains($0.resetsAt) ? $0 : nil }
        }
        let kept = RateLimits(
            fiveHour: inRange(limits?.fiveHour), sevenDay: inRange(limits?.sevenDay))
        return kept == RateLimits() ? nil : kept
    }

    // The newest value of each window, chosen on its own from the usage lines by session ID: the
    // latest resetsAt wins; readings within sameWindowTime are one window; in one window the
    // highest use wins. A session that isn't live only counts while no live one has a value for the
    // window, as its account or its plan can be another one by now. sessionId and at come from the
    // line of the 7-day value, else of the 5-hour value. nil when no session has a window.
    init?(_ lines: [String: UsageLine], isLive: (_ sessionId: String) -> Bool) {
        let fiveHour = Self.pick(\.fiveHour, lines, isLive)
        let sevenDay = Self.pick(\.sevenDay, lines, isLive)
        guard let source = sevenDay ?? fiveHour else { return nil }
        limits = RateLimits(fiveHour: fiveHour?.window, sevenDay: sevenDay?.window)
        sessionId = source.sessionId
        at = source.at
    }

    private struct Reading {
        var window: RateWindow
        var sessionId: String
        var at: Int
    }

    // The readings go in the order of their session IDs, so a tie has one result (D8).
    private static func pick(
        _ key: KeyPath<RateLimits, RateWindow?>, _ lines: [String: UsageLine],
        _ isLive: (String) -> Bool
    ) -> Reading? {
        var readings: [Reading] = []
        for (sessionId, line) in lines.sorted(by: { $0.key < $1.key }) {
            guard let window = line.usage.rateLimits?[keyPath: key], let at = line.limitsAt else {
                continue
            }
            readings.append(Reading(window: window, sessionId: sessionId, at: at))
        }
        let live = readings.filter { isLive($0.sessionId) }
        if !live.isEmpty { readings = live }
        guard let latestReset = readings.map(\.window.resetsAt).max() else { return nil }
        var best: Reading?
        for r in readings
        where .milliseconds(latestReset - r.window.resetsAt) <= sameWindowTime {
            guard let b = best else {
                best = r
                continue
            }
            if beats(r.window.usedPercent, b.window.usedPercent)
                || (r.window.usedPercent == b.window.usedPercent && r.at > b.at)
            {
                best = r
            }
        }
        return best
    }

    // True when the use value a is higher than b. A value that is not finite never wins.
    private static func beats(_ a: Double, _ b: Double) -> Bool {
        a.isFinite && (!b.isFinite || a > b)
    }
}
