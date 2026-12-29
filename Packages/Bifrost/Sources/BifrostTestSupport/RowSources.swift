import BifrostSessions
import Darwin
import Observation

// The sources of the rows for the tests of the views.

// A source with the rows that a test gives. It is observable, as the registry service is.
@MainActor
@Observable
package final class FakeRowSource: SessionRowSource {
    package private(set) var rows: [SessionRow] = []
    package private(set) var error: AgentListError?
    package private(set) var loaded = false
    package var updatedAt: Int?
    // What happened in each session, newest first.
    package var history: [String: [SessionEvent]] = [:]

    package init() {}

    package func history(of sessionId: String) -> [SessionEvent] { history[sessionId] ?? [] }

    // What somebody dismissed, opened or marked, with the same outcome as in the registry.
    package func dismiss(_ sessionId: String) -> Bool {
        change(sessionId, where: { $0.attentionAction == .dismiss }) { $0.isDismissed = true }
    }

    package func restore(_ sessionId: String) -> Bool {
        change(sessionId, where: \.isDismissed) { $0.isDismissed = false }
    }

    package private(set) var looks: [String] = []
    package func markSeen(_ sessionId: String) -> Bool {
        looks.append(sessionId)
        return change(sessionId, where: \.alert.goesWithALook) {
            $0.readSince = $0.alert.since
            $0.alert = .none
            $0.isMarkedUnread = false
            if $0.state == .needsYou { $0.state = .idle }
        }
    }

    package func markUnread(_ sessionId: String) -> Bool {
        change(sessionId, where: { $0.attentionAction == .markUnread }) {
            $0.alert = .yellow(since: $0.readSince ?? $0.activity.since ?? $0.lastActivity)
            $0.readSince = nil
            $0.isMarkedUnread = true
            $0.state = .needsYou
        }
    }

    private func change(
        _ id: String, where fits: (SessionRow) -> Bool, _ change: (inout SessionRow) -> Void
    ) -> Bool {
        guard let index = rows.firstIndex(where: { $0.sessionId == id }), fits(rows[index]) else {
            return false
        }
        change(&rows[index])
        return true
    }

    // An update of the list, as an active poll of the registry gives it.
    package func apply(rows: [SessionRow], error: AgentListError?) {
        self.rows = rows
        self.error = error
        loaded = true
    }

    // An update with one idle row for each ID, in this order. An ID in owned is an owned row,
    // and another ID is an external row. With no owned set, each row is owned.
    package func apply(ids: [String], owned: Set<String>? = nil) {
        let rows = ids.map { id in
            SessionRow.test(
                sessionId: id, kind: owned.map { $0.contains(id) } ?? true ? .owned : .external)
        }
        apply(rows: rows, error: nil)
    }
}

extension SessionListModel {
    // A list that reads its rows from the source, for a test of the views.
    package static func reading(_ source: FakeRowSource) -> SessionListModel {
        let list = SessionListModel()
        list.read(from: source)
        return list
    }
}

// The dependencies of a real registry service with a fixed session list. The --all list fails,
// so it changes nothing. No branch, no process table, and a save does nothing.
package struct FixedRegistryDeps: RegistryServiceDeps {
    private let active: [AgentEntry]

    package init(active: [AgentEntry]) {
        self.active = active
    }

    package func listActive() async throws -> AgentList { AgentList(entries: active) }
    package func listAll() async throws -> AgentList {
        .failed(.commandFailed(detail: "not in the test"))
    }
    package func readBranch(_ cwd: String) async throws -> String? { nil }
    package func readTerminalApps(_ pids: [pid_t]) async -> TerminalApps { TerminalApps() }
    package func readAttachClients() async -> [AttachClient] { [] }
    package func saveStore(_ store: RegistryStore) async throws {}
}
