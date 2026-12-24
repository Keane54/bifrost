// Whether the findings of a review can be asked for again (docs/behaviour/reviews.md, "Updating the
// findings"): only once you've talked with the agent since it last wrote them.
import BifrostSessions
import Foundation

package struct FindingsUpdate: Sendable, Equatable {
    // False while the agent is busy or waits for you.
    package var canStart: Bool
    // The last one didn't work.
    package var hasFailed: Bool

    package init(canStart: Bool, hasFailed: Bool = false) {
        self.canStart = canStart
        self.hasFailed = hasFailed
    }
}

extension ReviewRun {
    // The round can end while the agent still writes the last line of its answer, so work that
    // soon after it is still the review's own.
    private static let lastLine: TimeInterval = 15

    // The session has worked since the agent last wrote the findings.
    func hasTalked(_ session: SessionRow) -> Bool { lastTalk(session) != nil }

    // When it last did, or nil when the findings have all of it.
    func lastTalk(_ session: SessionRow) -> Date? {
        guard let busy = session.lastBusyAt else { return nil }
        let talk = Date(timeIntervalSince1970: Double(busy) / 1000)
        return talk > (updatedAt ?? at).addingTimeInterval(Self.lastLine) ? talk : nil
    }
}
