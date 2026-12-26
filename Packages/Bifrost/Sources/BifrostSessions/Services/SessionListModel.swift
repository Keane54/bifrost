import Observation

// The status of the session list.
package enum SessionListStatus: Sendable, Equatable {
    // The app starts, and no list came yet.
    case starting
    // The app cannot find claude. The registry does not start until it does
    // (docs/behaviour/shell.md, The start order).
    case claudeNotFound
    // The last update had no error.
    case ready
    // The last update had this error. The rows of the update stay on screen.
    case failed(AgentListError)
}

// The one place of the rows of the sessions and of the state of their list. The app gives the
// registry service. A test of the views gives a fake.
@MainActor
package protocol SessionRowSource: AnyObject, Observable {
    // The rows after the last change.
    var rows: [SessionRow] { get }
    // The error of the last active poll, or nil.
    var error: AgentListError? { get }
    // True when the first active poll ended.
    var loaded: Bool { get }
    // The time of the last list that had no error, in milliseconds since 1970.
    var updatedAt: Int? { get }
    // What happened while the user was away, or nil when there's nothing to show.
    var recent: RecentActivity? { get }
    // Take one session out of the recent activity, or all of it with nil.
    func dismissRecent(_ sessionId: String?)
    // The user has seen that a session ended unexpectedly.
    func dismissEnded(_ sessionId: String)
    // The user has looked at a session, so a finished turn asks for nothing any more. It has no
    // default, as a source without it would leave every box flashing and nobody would know why.
    func markSeen(_ sessionId: String)
}

extension SessionRowSource {
    package var updatedAt: Int? { nil }
    package var recent: RecentActivity? { nil }
    package func dismissRecent(_ sessionId: String?) {}
    package func dismissEnded(_ sessionId: String) {}
}

extension RegistryService: SessionRowSource {}

// The session list that the window shows. It keeps no copy of the rows: it reads them from their
// one source, the registry service, so a change of the registry is in the list in the same turn
// (user decision, 2026-11-16). Each read goes through Observation, so the shell, the panels and
// the chats see each change. The init is synchronous, so the window can show the "starting"
// status at once (docs/behaviour/shell.md, The start order).
@MainActor
@Observable
public final class SessionListModel {
    // The source of the rows, from the step of the start that made the registry.
    private var source: (any SessionRowSource)?
    private var claudeNotFound = false

    package init() {}

    // The rows of the source from its first active poll. No rows before it, and none with no
    // claude.
    public var rows: [SessionRow] {
        guard !claudeNotFound, let source, source.loaded else { return [] }
        return source.rows
    }

    // The status of the list. The rows of a poll with an error stay on screen. The status
    // "claude not found" stays until a later search finds claude.
    package var status: SessionListStatus {
        if claudeNotFound { return .claudeNotFound }
        guard let source, source.loaded else { return .starting }
        return source.error.map(SessionListStatus.failed) ?? .ready
    }

    // The time of the last list that had no error, for the line under the list when one fails.
    package var updatedAt: Int? { source?.updatedAt }

    // What happened while the user was away, or nil when there's nothing to show.
    package var recent: RecentActivity? {
        guard !claudeNotFound, let source, source.loaded else { return nil }
        return source.recent
    }

    // Take one session out of the recent activity (its row ID), or all of it with nil.
    package func dismissRecent(_ sessionId: String? = nil) { source?.dismissRecent(sessionId) }

    // Take the error off a session that ended unexpectedly. It's a parked one from then on.
    package func dismissEnded(_ sessionId: String) { source?.dismissEnded(sessionId) }

    // Take the box of a finished turn away, as the user has looked at the session.
    package func markSeen(_ sessionId: String) { source?.markSeen(sessionId) }

    // True from the first active poll of the registry. Until then a chat shows "Waiting for the
    // session list.". With no claude, the list never loads.
    public var loaded: Bool {
        switch status {
        case .ready, .failed: true
        case .starting, .claudeNotFound: false
        }
    }

    // True once a list came without an error. The first poll can fail, and then nobody knows yet
    // which sessions there are.
    package var hasList: Bool { loaded && updatedAt != nil }

    // Read the rows and the error from the source from now on. The start gives it when it has
    // claude, also when an earlier search found none.
    package func read(from source: any SessionRowSource) {
        claudeNotFound = false
        self.source = source
    }

    // The app cannot find claude. This status stays until read(from:).
    package func claudeMissing() {
        source = nil
        claudeNotFound = true
    }
}
