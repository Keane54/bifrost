// When the user was away: the Mac slept or its screen was dark. Working in another app doesn't
// count, and neither does the lock screen, which macOS has no documented notice for.
package struct AwayTime: Sendable {
    package enum Notice: Sendable { case screenDark, screenOn, sleep, wake }

    // A shorter absence brings nothing up.
    package static let shortest = Duration.seconds(30 * 60)

    private var since: Int?
    private var isScreenDark = false
    private var sleptAt: Int?
    private var asleep: [RecentActivity.Span] = []

    package init() {}

    // The whole time away with the parts of it asleep, when this notice ends one that was long
    // enough.
    package mutating func hear(
        _ notice: Notice, at: Int
    ) -> (away: RecentActivity.Span, asleep: [RecentActivity.Span])? {
        switch notice {
        case .screenDark:
            since = since ?? at
            isScreenDark = true
            return nil
        case .sleep:
            since = since ?? at
            sleptAt = sleptAt ?? at
            return nil
        case .wake:
            closeSleep(at: at)
            // The Mac can wake for a moment by itself, and then the screen stays dark.
            return isScreenDark ? nil : end(at: at)
        case .screenOn:
            isScreenDark = false
            return end(at: at)
        }
    }

    private mutating func closeSleep(at: Int) {
        if let sleptAt { asleep.append(.init(from: sleptAt, to: max(sleptAt, at))) }
        sleptAt = nil
    }

    private mutating func end(
        at: Int
    ) -> (away: RecentActivity.Span, asleep: [RecentActivity.Span])? {
        guard let since else { return nil }
        // The screen can come on just before the notice that the Mac is awake.
        closeSleep(at: at)
        let away = RecentActivity.Span(from: since, to: max(since, at))
        defer {
            self.since = nil
            asleep = []
        }
        return away.length >= Self.shortest ? (away, asleep) : nil
    }
}
