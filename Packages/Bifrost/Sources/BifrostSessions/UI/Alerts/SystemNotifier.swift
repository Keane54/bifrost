import BifrostFoundation
import Foundation
import UserNotifications

// The notifier of the app: the notification centre of macOS, for the bundle ID of the app
// (docs/behaviour/alerts.md, "Notifications"). Each show asks for the permission first. macOS
// asks the user only one time, at the first notification, and later gives the answer of the user.
// A refusal or an error calls onFailed of the notification, and the log gets the first refusal of
// the run only. A first question to the user covers the number on the Dock icon too, and nobody who
// has answered one is asked about the number (options).
//
// The notifier keeps the click action of each open notification, at most the newest
// OpenNotifications.limit of them. A click on a notification takes its action. A click on an older
// notification, or on one from an earlier run, only brings the app to the front, as macOS does,
// unless it's the notification of a session.
//
// The identifier of a session's notification holds the row ID of the session, so macOS keeps one
// for each session and Bifrost needs no list of its own on disk: a click after a restart still
// finds the session, and a session that doesn't need the user any more loses its notification
// (needYou), also one that an earlier run showed.
//
// The notifications show also while the app is active: the alert rules choose when a notification
// shows.
//
// The app makes the notifier before its launch ends, so the notifier is the delegate of the
// centre in time for a click. A test home and the tests of the other parts use RecordingNotifier
// or a fake. The tests of this type give fakes of the calls of the centre (Centre), so no test
// calls the notification centre.
@MainActor
package final class SystemNotifier: NSObject, Notifier, UNUserNotificationCenterDelegate {
    // The calls of the notification centre: the permission and then the add of the request for a
    // show, and the identifiers that Notification Centre holds with the removal of some.
    package struct Centre {
        package var authorize: @MainActor () async throws -> Bool
        package var add: @MainActor (UNNotificationRequest) async throws -> Void
        package var delivered: @MainActor () async -> [String]
        package var remove: @MainActor ([String]) -> Void

        package init(
            authorize: @escaping @MainActor () async throws -> Bool,
            add: @escaping @MainActor (UNNotificationRequest) async throws -> Void,
            delivered: @escaping @MainActor () async -> [String],
            remove: @escaping @MainActor ([String]) -> Void
        ) {
            self.authorize = authorize
            self.add = add
            self.delivered = delivered
            self.remove = remove
        }
    }

    private let centre: Centre
    private let log: any NotifierLog
    private var open = OpenNotifications<() -> Void>()
    private var refusalLogged = false
    // The task of the last show. A test waits for it.
    package private(set) var lastShow: Task<Void, Never>?
    // The sessions of the last needYou, or nil before the first list, and the task that takes the
    // other notifications away. A test waits for it.
    private var needed: (sessions: Set<String>, unsure: Set<String>)?
    package private(set) var lastTidy: Task<Void, Never>?
    // A click that starts the app comes before the alerts are there, so it waits for them.
    private var waitingClick: String?
    package var onOldClick: ((String) -> Void)? {
        didSet {
            guard let onOldClick, let sessionId = waitingClick else { return }
            waitingClick = nil
            onOldClick(sessionId)
        }
    }

    // The notifier of the app: it becomes the delegate of the notification centre, so it gets
    // each click.
    override package convenience init() {
        let centre = UNUserNotificationCenter.current()
        self.init(
            centre: Centre(
                authorize: {
                    let options = await withCheckedContinuation { done in
                        centre.getNotificationSettings { @Sendable settings in
                            done.resume(
                                returning: Self.options(
                                    status: settings.authorizationStatus,
                                    badge: settings.badgeSetting))
                        }
                    }
                    return try await centre.requestAuthorization(options: options)
                },
                add: { try await centre.add($0) },
                delivered: {
                    await withCheckedContinuation { done in
                        centre.getDeliveredNotifications { @Sendable notes in
                            done.resume(returning: notes.map(\.request.identifier))
                        }
                    }
                },
                remove: { centre.removeDeliveredNotifications(withIdentifiers: $0) }))
        centre.delegate = self
    }

    // The seam of the tests: this init never touches the notification centre.
    package init(centre: Centre, log: any NotifierLog = SystemNotifierLog()) {
        self.centre = centre
        self.log = log
        super.init()
    }

    package func show(
        _ note: AlertNote, onClick: @escaping (String?) -> Void, onFailed: @escaping () -> Void
    ) {
        let id = Self.identifier(note.source)
        let sessionId = note.sessionId
        open.add(id) { onClick(sessionId) }
        let request = UNNotificationRequest(
            identifier: id, content: Self.content(note), trigger: nil)
        let centre = centre
        lastShow = Task {
            do {
                guard try await centre.authorize() else { throw NotificationRefusal.notAllowed }
                // The session can get its answer while macOS asks for the permission or shows
                // the notification.
                guard isNeeded(id) else { return }
                try await centre.add(request)
                log.record(.showed(note.source))
                if !isNeeded(id) { centre.remove([id]) }
            } catch {
                _ = open.take(id)
                if !refusalLogged {
                    refusalLogged = true
                    log.record(.refused(detail: String(describing: error)))
                }
                onFailed()
            }
        }
    }

    // What to ask the permission for. Apple doesn't say whether macOS asks the user again when an
    // app that has its answer wants one thing more, so the number on the Dock icon is only part of
    // the first question, and of those after it on a Mac that has heard of it.
    nonisolated static func options(
        status: UNAuthorizationStatus, badge: UNNotificationSetting
    ) -> UNAuthorizationOptions {
        status == .notDetermined || badge != .notSupported
            ? [.alert, .sound, .badge] : [.alert, .sound]
    }

    // The content of the notification. A notification that does not ask for sound is silent.
    nonisolated package static func content(_ note: AlertNote) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = note.title
        content.body = note.body
        content.sound = note.sound ? .default : nil
        return content
    }

    // MARK: - The notifications of the sessions

    private static let sessionPrefix = "session:"
    private static let summaryID = "sessions"

    // A session has one notification, and so has the summary, so a new one takes the place of the
    // old one. Each other notification has an identifier of its own.
    private static func identifier(_ source: AlertNote.Source) -> String {
        switch source {
        case .box(let sessionId): sessionPrefix + sessionId
        case .boxSummary: summaryID
        case .usageLimit, .extraUsage, .reviews, .dailyUpdate, .module: UUID().uuidString
        }
    }

    private static func session(_ id: String) -> String? {
        id.hasPrefix(sessionPrefix) ? String(id.dropFirst(sessionPrefix.count)) : nil
    }

    // False for the notification of a session that doesn't need the user now, and for the summary
    // when none does.
    private func isNeeded(_ id: String) -> Bool {
        guard let needed else { return true }
        if id == Self.summaryID { return !needed.sessions.isEmpty }
        guard let session = Self.session(id) else { return true }
        return needed.sessions.contains(session) || needed.unsure.contains(session)
    }

    // The first call also takes away what an earlier run left. The check runs again after the
    // read, so a notification that came during it stays.
    package func needYou(_ sessions: Set<String>, unsure: Set<String>) {
        if let needed, needed == (sessions, unsure) { return }
        needed = (sessions, unsure)
        lastTidy = Task {
            let old = await centre.delivered().filter { !isNeeded($0) }
            if !old.isEmpty { centre.remove(old) }
        }
    }

    // A click on the notification with the ID: its action runs one time. With no action, the
    // notification of a session is one from an earlier run, and each other one runs nothing.
    func click(id: String) {
        if let action = open.take(id) { return action() }
        guard let sessionId = Self.session(id) else { return }
        if let onOldClick { onOldClick(sessionId) } else { waitingClick = sessionId }
    }

    // MARK: - The delegate

    // A click on a notification runs its action.
    package func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        click(id: response.notification.request.identifier)
    }

    // A notification shows also while the app is active, with its sound only when it has one.
    package func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
    }
}

// The user did not allow notifications for the app.
private enum NotificationRefusal: Error {
    case notAllowed
}
