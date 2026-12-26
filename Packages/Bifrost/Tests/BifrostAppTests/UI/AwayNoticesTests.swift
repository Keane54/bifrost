import AppKit
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostApp

@MainActor
@Suite("the notices of a time away", .testTimeLimit)
struct AwayNoticesTests {
    @Test func eachNoticeOfTheMacComesThrough() async {
        let center = NotificationCenter()
        var heard: [AwayTime.Notice] = []
        let follows = AwayNotices.follow(center) { heard.append($0) }
        defer { for follow in follows { follow.cancel() } }
        let notices: [(Notification.Name, AwayTime.Notice)] = [
            (NSWorkspace.screensDidSleepNotification, .screenDark),
            (NSWorkspace.willSleepNotification, .sleep),
            (NSWorkspace.didWakeNotification, .wake),
            (NSWorkspace.screensDidWakeNotification, .screenOn),
        ]
        for (index, (name, notice)) in notices.enumerated() {
            center.post(name: name, object: nil)
            await waitUntil { heard.count == index + 1 }
            expectEqual(heard.last, notice)
        }
    }
}
