import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// The read-only Bifrost data a module can ask for, each with the shape it goes out in. Times are
// whole milliseconds since 1970, and a field with nothing in it goes out as null rather than being
// left off, so a module always finds every key it reads.

// One row of sessions.list. The id and the short id are only for Bifrost, to tell rows apart and
// to leave out the sessions Discuss started, which are known by their short id from the moment
// they launch. Neither goes out. The short id has no default, so the code that makes the rows
// has to say what it is, or the Discuss sessions would show.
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

    package var wire: WireValue {
        .object([
            "branch": wireText(branch), "folder": .string(folder), "name": .string(name),
            "state": .string(Self.wireName(state)),
        ])
    }

    // The answer to sessions.list: the newest activity first, up to listRows rows, with the
    // oldest dropped until the rest fit listBytes, so a long list comes back cut short rather
    // than refused as too large. Rows with the same time keep the order of their ids, so the
    // same sessions always give the same list.
    package static func list(_ sessions: [SessionSummary]) -> WireValue {
        let newest = sessions.sorted { a, b in
            a.lastActivity != b.lastActivity ? a.lastActivity > b.lastActivity : a.id < b.id
        }
        // The brackets, then each row and the comma before every row but the first.
        var bytes = 2
        var rows: [WireValue] = []
        for session in newest.prefix(listRows) {
            let row = session.wire
            guard let size = try? JSONFile.encode(row, form: .compact).count else { break }
            bytes += size + (rows.isEmpty ? 0 : 1)
            guard bytes <= listBytes else { break }
            rows.append(row)
        }
        return .array(rows)
    }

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

// One window of plan usage: how much of it is used, and when it starts again if Bifrost knows.
package struct UsageWindow: Sendable, Equatable {
    package let usedPercent: Int
    package let resetsAt: Int?

    package init(usedPercent: Int, resetsAt: Int?) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    package var wire: WireValue {
        .object(["resetsAt": wireNumber(resetsAt), "usedPercent": wireNumber(usedPercent)])
    }
}

// The answer to usage.get. source is account or session, for where Bifrost read the usage.
package struct UsageSummary: Sendable, Equatable {
    package let source: String
    package let updatedAt: Int
    package let fiveHour: UsageWindow?
    package let sevenDay: UsageWindow?

    package init(source: String, updatedAt: Int, fiveHour: UsageWindow?, sevenDay: UsageWindow?) {
        self.source = source
        self.updatedAt = updatedAt
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    package var wire: WireValue {
        .object([
            "fiveHour": fiveHour?.wire ?? .null, "sevenDay": sevenDay?.wire ?? .null,
            "source": .string(source), "updatedAt": wireNumber(updatedAt),
        ])
    }
}

// One incident on a service Bifrost checks. impact is a ServiceLevel raw value.
package struct IncidentSummary: Sendable, Equatable {
    package let name: String
    package let impact: String
    package let status: String
    package let startedAt: Int?

    package init(name: String, impact: String, status: String, startedAt: Int?) {
        self.name = name
        self.impact = impact
        self.status = status
        self.startedAt = startedAt
    }

    package var wire: WireValue {
        .object([
            "impact": .string(impact), "name": .string(name), "startedAt": wireNumber(startedAt),
            "status": .string(status),
        ])
    }
}

// One row of serviceStatus.get. level is a ServiceLevel raw value, since is when it last changed
// and checkedAt when Bifrost last looked.
package struct ServiceSummary: Sendable, Equatable {
    package let id: String
    package let name: String
    package let level: String
    package let since: Int?
    package let checkedAt: Int?
    package let incidents: [IncidentSummary]

    package init(
        id: String, name: String, level: String, since: Int?, checkedAt: Int?,
        incidents: [IncidentSummary]
    ) {
        self.id = id
        self.name = name
        self.level = level
        self.since = since
        self.checkedAt = checkedAt
        self.incidents = incidents
    }

    package var wire: WireValue {
        .object([
            "checkedAt": wireNumber(checkedAt), "id": .string(id),
            "incidents": .array(incidents.map(\.wire)), "level": .string(level),
            "name": .string(name), "since": wireNumber(since),
        ])
    }
}

private func wireNumber(_ number: Int?) -> WireValue {
    number.map { .number(Double($0)) } ?? .null
}

private func wireText(_ text: String?) -> WireValue {
    text.map(WireValue.string) ?? .null
}
