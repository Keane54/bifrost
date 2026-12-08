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

    // The row a wire answer describes, with exactly the keys wire gives and a state it names, or
    // nil for anything else. The wire carries no ids or time, so the caller gives the id and the
    // time that orders the row, and the short id is nil, as only a Discuss start has one.
    package init?(wire: WireValue, id: String = "", lastActivity: Int = 0) {
        guard let fields = exactFields(wire, ["branch", "folder", "name", "state"]),
            case .string(let name)? = fields["name"], case .string(let folder)? = fields["folder"],
            case .string(let stateName)? = fields["state"],
            let state = SessionState.allWireStates.first(where: {
                Self.wireName($0) == stateName
            }),
            let branch = nullable(fields["branch"], wireString)
        else { return nil }
        self.init(
            id: id, shortId: nil, name: name, state: state, folder: folder, branch: branch,
            lastActivity: lastActivity)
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

    // A whole percent from 0 to 100, as Bifrost rounds and clamps the real one, and a time or
    // null for the reset.
    package init?(wire: WireValue) {
        guard let fields = exactFields(wire, ["resetsAt", "usedPercent"]),
            let percent = wireWhole(fields["usedPercent"], in: 0...100),
            let resetsAt = nullable(fields["resetsAt"], wireTime)
        else { return nil }
        self.init(usedPercent: percent, resetsAt: resetsAt)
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

    // The sources Bifrost reads usage from.
    private static let sources: Set<String> = ["account", "session"]

    package init?(wire: WireValue) {
        guard let fields = exactFields(wire, ["fiveHour", "sevenDay", "source", "updatedAt"]),
            case .string(let source)? = fields["source"], Self.sources.contains(source),
            let updatedAt = wireTime(fields["updatedAt"]),
            let fiveHour = nullable(fields["fiveHour"], UsageWindow.init(wire:)),
            let sevenDay = nullable(fields["sevenDay"], UsageWindow.init(wire:))
        else { return nil }
        self.init(source: source, updatedAt: updatedAt, fiveHour: fiveHour, sevenDay: sevenDay)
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

    package init?(wire: WireValue) {
        guard let fields = exactFields(wire, ["impact", "name", "startedAt", "status"]),
            case .string(let name)? = fields["name"], case .string(let status)? = fields["status"],
            let impact = wireLevel(fields["impact"]),
            let startedAt = nullable(fields["startedAt"], wireTime)
        else { return nil }
        self.init(name: name, impact: impact, status: status, startedAt: startedAt)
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

    package init?(wire: WireValue) {
        let keys: Set<String> = ["checkedAt", "id", "incidents", "level", "name", "since"]
        guard let fields = exactFields(wire, keys), case .string(let id)? = fields["id"],
            case .string(let name)? = fields["name"], let level = wireLevel(fields["level"]),
            let since = nullable(fields["since"], wireTime),
            let checkedAt = nullable(fields["checkedAt"], wireTime),
            case .array(let items)? = fields["incidents"]
        else { return nil }
        let incidents = items.compactMap(IncidentSummary.init(wire:))
        guard incidents.count == items.count else { return nil }
        self.init(
            id: id, name: name, level: level, since: since, checkedAt: checkedAt,
            incidents: incidents)
    }
}

private func wireNumber(_ number: Int?) -> WireValue {
    number.map { .number(Double($0)) } ?? .null
}

private func wireText(_ text: String?) -> WireValue {
    text.map(WireValue.string) ?? .null
}

// Reading a wire answer back, which is how sample data gives a module the answers the real calls
// would. Each read is nil for anything the real answer couldn't hold.

// The ServiceLevel raw values a service's level and an incident's impact take.
private let wireLevels: Set<String> = [
    "none", "minor", "major", "critical", "maintenance", "unknown",
]

// The largest whole number a module's JavaScript holds exactly, which bounds every time.
private let wireTimes = 0...9_007_199_254_740_991

// The object's fields when it has exactly these keys, as wire always writes every one of them.
private func exactFields(_ value: WireValue, _ keys: Set<String>) -> [String: WireValue]? {
    guard case .object(let fields) = value, Set(fields.keys) == keys else { return nil }
    return fields
}

// .some(nil) for null, .some(the value) when read takes it, and nil when it doesn't.
private func nullable<T>(_ value: WireValue?, _ read: (WireValue) -> T?) -> T?? {
    guard let value else { return nil }
    if value == .null { return .some(nil) }
    return read(value).map { .some($0) }
}

private func wireString(_ value: WireValue) -> String? {
    guard case .string(let text) = value else { return nil }
    return text
}

private func wireWhole(_ value: WireValue?, in range: ClosedRange<Int>) -> Int? {
    guard case .number(let number)? = value, isWhole(number, in: range) else { return nil }
    return Int(number)
}

// A time in whole milliseconds since 1970.
private func wireTime(_ value: WireValue?) -> Int? {
    wireWhole(value, in: wireTimes)
}

private func wireLevel(_ value: WireValue?) -> String? {
    guard case .string(let level)? = value, wireLevels.contains(level) else { return nil }
    return level
}

extension SessionState {
    // Every state, in the order wire names them, for reading a wire row back.
    fileprivate static let allWireStates: [SessionState] = [
        .working, .needsYou, .error, .idle, .parked,
    ]
}
