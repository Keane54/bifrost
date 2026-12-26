import BifrostFoundation
import BifrostSessions
import Foundation

// What Heimdall's core needs from the rest of the app. The shell fills it in, and `none` is a
// Bifrost with nothing behind it, for tests and previews: no notifications, no data, no sessions,
// no CLI and no browser, so a job fails, a Discuss start is refused and nothing opens. No closure
// has a default, so a new one doesn't compile until the shell has filled it in.
package struct HeimdallLinks: Sendable {
    // Whether Settings has Notifications on, and a notification from a module, given the module's
    // id and a title that already starts with the module's name.
    package var notificationsOn: @MainActor @Sendable () -> Bool
    package var notify: @MainActor @Sendable (_ module: String, _ title: String, _ body: String)
        -> Void
    // Bifrost's own data, as each call gives it to a module once Heimdall has checked it.
    package var sessions: @MainActor @Sendable () -> [SessionSummary]
    package var usage: @MainActor @Sendable () -> UsageSummary?
    package var serviceStatus: @MainActor @Sendable () async -> [ServiceSummary]
    // Starts a session for Discuss and gives its row id. launched gets the session's short id the
    // moment it launches, before the start waits for its row.
    package var startSession:
        @MainActor @Sendable (
            NewSessionSpec, _ launched: @escaping @MainActor (String) -> Void
        ) async -> Result<String, ActionRefusal>
    // The CLI that module jobs run, or nil when Bifrost can't find it.
    package var claude: @MainActor @Sendable () -> ClaudeRunner?
    // Waits until Bifrost has looked for that CLI, as the modules start before it has.
    package var claudeSearch: @MainActor @Sendable () async -> Void
    // Bifrost's own secrets, which the filter masks wherever they show up.
    package var secrets: @Sendable () -> [String]
    // Shows and hides Heimdall's panel.
    package var openHeimdall: @MainActor @Sendable () -> Void
    package var closeHeimdall: @MainActor @Sendable () -> Void
    // Opens an https link in the default browser and says whether it did.
    package var openInBrowser: @MainActor @Sendable (URL) async -> Bool

    // The Event log's records of what goes wrong.
    package var records: LogWriter

    package init(
        notificationsOn: @escaping @MainActor @Sendable () -> Bool,
        notify: @escaping @MainActor @Sendable (String, String, String) -> Void,
        sessions: @escaping @MainActor @Sendable () -> [SessionSummary],
        usage: @escaping @MainActor @Sendable () -> UsageSummary?,
        serviceStatus: @escaping @MainActor @Sendable () async -> [ServiceSummary],
        startSession: @escaping @MainActor @Sendable (
            NewSessionSpec, _ launched: @escaping @MainActor (String) -> Void
        ) async -> Result<String, ActionRefusal>,
        claude: @escaping @MainActor @Sendable () -> ClaudeRunner?,
        claudeSearch: @escaping @MainActor @Sendable () async -> Void = {},
        secrets: @escaping @Sendable () -> [String],
        openHeimdall: @escaping @MainActor @Sendable () -> Void,
        closeHeimdall: @escaping @MainActor @Sendable () -> Void,
        openInBrowser: @escaping @MainActor @Sendable (URL) async -> Bool,
        records: LogWriter = .none
    ) {
        self.notificationsOn = notificationsOn
        self.notify = notify
        self.sessions = sessions
        self.usage = usage
        self.serviceStatus = serviceStatus
        self.startSession = startSession
        self.claude = claude
        self.claudeSearch = claudeSearch
        self.secrets = secrets
        self.openHeimdall = openHeimdall
        self.closeHeimdall = closeHeimdall
        self.openInBrowser = openInBrowser
        self.records = records
    }

    package static let none = HeimdallLinks(
        notificationsOn: { false }, notify: { _, _, _ in }, sessions: { [] }, usage: { nil },
        serviceStatus: { [] }, startSession: { _, _ in .failure(.claudeNotFound) },
        claude: { nil }, secrets: { [] }, openHeimdall: {}, closeHeimdall: {},
        openInBrowser: { _ in false })
}
