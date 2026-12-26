import AppKit
import BifrostSessions

// Tells the registry when the Mac or its screen goes to sleep and wakes, for the recent activity
// (docs/behaviour/registry.md, "What happened while you were away"). center is the one of
// NSWorkspace, and a test has its own. Cancel the tasks to stop.
@MainActor
enum AwayNotices {
    static func follow(
        _ center: NotificationCenter, tell: @escaping @MainActor (AwayTime.Notice) -> Void
    ) -> [Task<Void, Never>] {
        let notices: [(Notification.Name, AwayTime.Notice)] = [
            (NSWorkspace.screensDidSleepNotification, .screenDark),
            (NSWorkspace.screensDidWakeNotification, .screenOn),
            (NSWorkspace.willSleepNotification, .sleep),
            (NSWorkspace.didWakeNotification, .wake),
        ]
        return notices.map { name, notice in
            let stream = center.notifications(named: name).map { _ in notice }
            return Task {
                for await notice in stream { tell(notice) }
            }
        }
    }
}
