import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// The read-only Bifrost data a module can ask for. bifrost-data.json describes what goes out, and
// the generator writes Session, UsageWindow, UsageSummary, IncidentSummary and ServiceSummary from
// it, so only the session row Bifrost keeps for itself is here.

// One row of sessions.list as Bifrost holds it. The id and the short id are only for Bifrost, to
// tell rows apart and to leave out the sessions Discuss started, which are known by their short id
// from the moment they launch, and the time orders the list. None of them goes out: answer is the
// row a module gets. The short id has no default, so the code that makes the rows has to say what
// it is, or the Discuss sessions would show.
package struct SessionSummary: Sendable, Equatable {
    package let id: String
    package let shortId: String?
    package let name: String
    package let state: SessionState
    package let folder: String
    package let branch: String?
    package let lastActivity: Int

    // sessions.list gives at most listRows rows, and they fit in listBytes once encoded: the
    // host's line cap, less a KiB for the rest of the result line. The secret filter that runs
    // after only ever makes text shorter, so the answer still fits once it's masked.
    package static let listRows = 200
    package static let listBytes = HostLimits.lineBytes - 1_024

    package init(
        id: String, shortId: String?, name: String, state: SessionState, folder: String,
        branch: String?, lastActivity: Int
    ) {
        self.id = id
        self.shortId = shortId
        self.name = name
        self.state = state
        self.folder = folder
        self.branch = branch
        self.lastActivity = lastActivity
    }

    // The row as a module gets it.
    package var answer: Session {
        Session(name: name, state: Self.wireName(state), folder: folder, branch: branch)
    }

    package var wire: WireValue { answer.wire }

    // The row a wire answer describes, read as Session reads it, or nil for anything else. The
    // wire carries no ids or time, so the caller gives the id and the time that orders the row,
    // and the short id is nil, as only a Discuss start has one.
    package init?(wire: WireValue, id: String = "", lastActivity: Int = 0) {
        guard let row = Session(wire: wire),
            let state = Self.wireStates.first(where: { Self.wireName($0) == row.state })
        else { return nil }
        self.init(
            id: id, shortId: nil, name: row.name, state: state, folder: row.folder,
            branch: row.branch, lastActivity: lastActivity)
    }

    // The answer to sessions.list, newest first and fitted.
    package static func list(_ sessions: [SessionSummary]) -> WireValue {
        fitted(newestFirst(sessions).map(\.answer))
    }

    // The newest activity first. Rows with the same time keep the order of their ids, so the same
    // sessions always give the same list.
    package static func newestFirst(_ sessions: [SessionSummary]) -> [SessionSummary] {
        sessions.sorted { a, b in
            a.lastActivity != b.lastActivity ? a.lastActivity > b.lastActivity : a.id < b.id
        }
    }

    // The rows in the order they come, up to listRows of them, with the rest dropped from the
    // end until what's left fits listBytes, so a long list comes back cut short rather than
    // refused as too large.
    package static func fitted(_ rows: [Session]) -> WireValue {
        // The brackets, then each row and the comma before every row but the first.
        var bytes = 2
        var kept: [WireValue] = []
        for row in rows.prefix(listRows) {
            let wire = row.wire
            guard let size = try? JSONFile.encode(wire, form: .compact).count else { break }
            bytes += size + (kept.isEmpty ? 0 : 1)
            guard bytes <= listBytes else { break }
            kept.append(wire)
        }
        return .array(kept)
    }

    // Every state, in the order bifrost-data.json lists their wire names.
    private static let wireStates: [SessionState] = [.working, .needsYou, .error, .idle, .parked]

    private static func wireName(_ state: SessionState) -> String {
        switch state {
        case .working: "working"
        case .needsYou: "needs-you"
        case .error: "error"
        case .idle: "idle"
        case .parked: "parked"
        }
    }
}
