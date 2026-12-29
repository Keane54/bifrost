// Whether the findings of a review can be asked for again, and what came of it the last time
// (docs/behaviour/reviews.md, "Updating the findings").
import BifrostFoundation
import BifrostSessions
import Foundation

// What the last update did to the findings.
package struct FindingsChange: Sendable, Equatable {
    package var new: Int
    package var changed: Int
    package var gone: Int
    // The agent suggests something else now.
    package var isOtherVerdict: Bool

    package init(new: Int = 0, changed: Int = 0, gone: Int = 0, isOtherVerdict: Bool = false) {
        self.new = new
        self.changed = changed
        self.gone = gone
        self.isOtherVerdict = isOtherVerdict
    }

    init?(_ value: JSONValue) {
        guard let fields = value.object, let new = fields["new"]?.wholeNumber,
            let changed = fields["changed"]?.wholeNumber, let gone = fields["gone"]?.wholeNumber
        else { return nil }
        self.init(
            new: new, changed: changed, gone: gone, isOtherVerdict: fields["verdict"] == true)
    }

    var json: JSONValue {
        [
            "new": .int(new), "changed": .int(changed), "gone": .int(gone),
            "verdict": .bool(isOtherVerdict),
        ]
    }
}

package struct FindingsUpdate: Sendable, Equatable {
    // False while the agent is busy or waits for you, or something else goes on.
    package var canStart: Bool
    // You've talked with the agent since it last wrote them.
    package var hasTalked: Bool
    // The last one didn't work.
    package var hasFailed: Bool
    // Why that was, or why it can't start now.
    package var why: String?
    // What came of the last one.
    package var change: FindingsChange?
    // From when the agent knows what was said on GitHub, or nil when nobody noted it.
    package var readAt: Date?

    package init(
        canStart: Bool, hasTalked: Bool = true, hasFailed: Bool = false, why: String? = nil,
        change: FindingsChange? = nil, readAt: Date? = nil
    ) {
        self.canStart = canStart
        self.hasTalked = hasTalked
        self.hasFailed = hasFailed
        self.why = why
        self.change = change
        self.readAt = readAt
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
