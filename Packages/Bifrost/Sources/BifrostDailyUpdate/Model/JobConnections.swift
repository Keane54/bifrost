import BifrostFoundation

// Which MCP servers each of Bifrost's own jobs gets (docs/behaviour/daily-update.md,
// "Connections"). They're the servers of the user's Claude Code, which has their addresses, their
// keys and their sign-ins. Bifrost keeps a name and a fingerprint of where it goes, and what a
// connection may do is decided where it's signed in.

// A job that can have connections of its own. A new kind of job is a case here, with its row in
// Settings (ConnectionsRow).
package enum ConnectionJob: String, Sendable, CaseIterable {
    case dailyUpdate, ticketPreparation, ticketChanges

    // The most that can be chosen for it. The daily update has the ticket source besides.
    package var most: Int { self == .dailyUpdate ? 5 : 1 }
}

// A server that a job uses.
package struct JobConnection: Sendable, Equatable, Codable {
    package var name: String
    // Where it went when it was chosen (Inventory.adding(places:to:)). nil only for a ticket source
    // from before, which goes by its name.
    package var place: String?

    package init(name: String, place: String? = nil) {
        self.name = name
        self.place = place
    }

    // What stands in for a choice that can't be read. No server ever goes there, so its job stops
    // until the user chooses again, and never runs with something else.
    static let unreadable = JobConnection(name: "unknown", place: unreadablePlace)
    private static let unreadablePlace = "unreadable"
    private static let maxPlace = 100

    // The place in a settings file: missing, one that was saved, or one that can't be right.
    static func place(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        guard let place = value.string, isPlace(place) else { return unreadablePlace }
        return place
    }

    static func isPlace(_ place: String) -> Bool { (1...maxPlace).contains(place.count) }

    // The choices for a job in a settings file.
    static func list(_ value: JSONValue, for job: ConnectionJob) -> [JobConnection] {
        guard let items = value.array else { return [unreadable] }
        let list = items.map { item in
            guard let fields = item.object, let name = fields["name"]?.string,
                let place = fields["place"]?.string
            else { return unreadable }
            return JobConnection(name: name, place: place)
        }
        return isValid(list, for: job) ? list : [unreadable]
    }

    static func isValid(_ list: [JobConnection], for job: ConnectionJob) -> Bool {
        (1...job.most).contains(list.count) && Set(list.map(\.name)).count == list.count
            && list.allSatisfy {
                (1...DailySettings.maxServer).contains($0.name.count)
                    && $0.place.map(isPlace) == true
            }
    }
}

// Why a job doesn't start: one of its connections, and its status.
package struct ConnectionProblem: Error, Sendable, Equatable {
    package static let gone = "not found"
    // Another address or command than when it was chosen.
    package static let changed = "changed"
    // Claude Code didn't say where it goes.
    package static let unchecked = "not checked"

    package var name: String
    package var status: String

    package init(_ name: String, _ status: String) {
        self.name = name
        self.status = status
    }

    // What to do about one that Bifrost stopped by itself, or nil when the server isn't there or
    // isn't connected.
    package var text: String? {
        switch status {
        case Self.changed:
            "\(name): address or command changed. Check Settings > Connections."
        case Self.unchecked:
            "\(name) not checked. Check Settings > Connections."
        default: nil
        }
    }
}

extension DailySettings {
    // What the job really gets. The daily update always reads the ticket source, with the chosen
    // ones beside it. A ticket job has the ticket source or its own one. Without a ticket source
    // there's no board, so no job has any.
    package func connections(for job: ConnectionJob) -> [JobConnection] {
        guard let server = source.server else { return [] }
        let board = JobConnection(name: server, place: source.place)
        guard let chosen = jobConnections[job] else { return [board] }
        return job == .dailyUpdate ? [board] + chosen.filter { $0.name != server } : chosen
    }

    // True once the user chose what the job gets, so it's held to that by place as well as by name.
    func isChosen(for job: ConnectionJob) -> Bool {
        source.place != nil || jobConnections[job] != nil
    }

    // The server that the write tools of the ticket edits belong to.
    package var changesServer: String? { connections(for: .ticketChanges).first?.name }

    // Change the ticket source or a choice. The write tools of the ticket edits go when they
    // belong to another server afterwards.
    package mutating func changeConnections(_ change: (inout DailySettings) -> Void) {
        let before = changesServer
        change(&self)
        if changesServer != before { ticketEdits.tools = [:] }
    }

    // The server goes somewhere else now, and the user says that's right. That holds for every job
    // that has it.
    package mutating func move(_ name: String, to place: String) {
        if source.server == name { source.place = place }
        for (job, list) in jobConnections {
            jobConnections[job] = list.map {
                $0.name == name ? JobConnection(name: name, place: place) : $0
            }
        }
    }
}

extension Inventory {
    // The first connection that can't be used, or nil when the job can start.
    package static func problem(
        of connections: [JobConnection], in inventory: MCPInventory
    ) -> ConnectionProblem? {
        for connection in connections {
            if let status = problem(of: connection.name, in: inventory) {
                return ConnectionProblem(connection.name, status)
            }
            guard let place = connection.place else { continue }
            let now = inventory.server(named: connection.name)?.place
            if now != place {
                return ConnectionProblem(
                    connection.name,
                    now == nil ? ConnectionProblem.unchecked : ConnectionProblem.changed)
            }
        }
        return nil
    }
}

extension RunFailure {
    // The notice of a draft that's written without the board. It names the connection when that's
    // known, as it can be another one than the board.
    var boardNotice: DailyNotice {
        guard case .sourceUnavailable(let server?, let status) = self else {
            return DailyNotice(.boardMissing)
        }
        return DailyNotice(.boardMissing, detail: server, status: status)
    }
}
