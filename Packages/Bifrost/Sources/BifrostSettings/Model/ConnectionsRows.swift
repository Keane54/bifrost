// The rows of Settings > Connections (docs/behaviour/daily-update.md, "Connections"): one for each
// job of Bifrost with the MCP servers that it really gets, and one that finds the servers.
import BifrostDailyUpdate

// The rows in order. The raw value is the label.
package enum ConnectionsRow: String, Sendable, CaseIterable {
    case dailyUpdate = "Daily update"
    case ticketPreparation = "Ticket preparation"
    case ticketChanges = "Ticket changes"
    // Reviews and explanations run with no server at all (PRSessionArgs, SealedRun), so there's
    // nothing to choose.
    case reviews = "PR reviews"
    case servers = "MCP servers"

    // The job that the row chooses for.
    package var job: ConnectionJob? {
        switch self {
        case .dailyUpdate: .dailyUpdate
        case .ticketPreparation: .ticketPreparation
        case .ticketChanges: .ticketChanges
        case .reviews, .servers: nil
        }
    }

    package var row: SettingsRowID { SettingsRowID(.connections, rawValue) }

    package var hint: String? {
        switch self {
        case .dailyUpdate: "Read only. Other connections give background for the tickets."
        case .ticketPreparation: "Read only."
        case .ticketChanges: "Can also use the write tools picked under Ticket edits."
        case .reviews: nil
        case .servers: "Managed in Claude Code."
        }
    }

    init(_ job: ConnectionJob) {
        switch job {
        case .dailyUpdate: self = .dailyUpdate
        case .ticketPreparation: self = .ticketPreparation
        case .ticketChanges: self = .ticketChanges
        }
    }
}

// What's wrong with a connection of a job.
package struct ConnectionNote: Sendable, Equatable {
    package var text: String
    // The server when it goes somewhere else now, which the user can take.
    package var moved: String?
}

package enum ConnectionsRows {
    package static let none = "None"
    package static let acceptButton = "Accept change"
    package static let toolsGone =
        "The tools for ticket edits were for the old connection. Pick them again in "
        + "Settings > Pull requests."

    package static func found(_ count: Int) -> String {
        count == 1 ? "1 found" : "\(count) found"
    }

    // The choice that a ticket job has without one.
    package static func ticketSource(_ settings: DailySettings) -> String {
        settings.source.server.map { "Ticket source (\($0))" } ?? none
    }

    // The names of what a job gets, as the row shows them.
    package static func names(_ settings: DailySettings, _ job: ConnectionJob) -> String {
        let names = settings.connections(for: job).map(\.name)
        return names.isEmpty ? none : names.joined(separator: ", ")
    }

    // The servers to choose from for a job besides the ticket source: those of the last read, with
    // the chosen ones that it doesn't have in front, so the menu never shows less than the job has.
    package static func servers(
        _ inventory: MCPInventory?, _ settings: DailySettings, _ job: ConnectionJob
    ) -> [ServerChoice] {
        let chosen = (settings.jobConnections[job] ?? []).map(\.name)
        let found = DailyUpdateRows.serverChoices(inventory).filter {
            $0.name != settings.source.server || chosen.contains($0.name)
        }
        let missing = chosen.filter { name in !found.contains { $0.name == name } }
        return missing.map { ServerChoice(name: $0, label: $0, enabled: true) } + found
    }

    // Why a server can't be chosen, or nil. The job would stop at once with one that isn't
    // connected, and couldn't be held to one whose address isn't known.
    package static func refusal(of name: String, in inventory: MCPInventory?) -> String? {
        guard let server = inventory?.server(named: name) else { return gone(name) }
        if server.status != "connected" { return DailyUpdateRows.notConnected(server) }
        return server.place == nil ? unchecked(name) : nil
    }

    // What's wrong with what the job has, by the last read of the servers.
    package static func note(
        _ inventory: MCPInventory?, _ settings: DailySettings, _ job: ConnectionJob
    ) -> ConnectionNote? {
        let connections = settings.connections(for: job)
        guard let inventory, let problem = Inventory.problem(of: connections, in: inventory)
        else { return nil }
        let name = problem.name
        switch problem.status {
        case ConnectionProblem.changed:
            return ConnectionNote(text: "\(name): address or command changed.", moved: name)
        case ConnectionProblem.unchecked: return ConnectionNote(text: unchecked(name))
        case ConnectionProblem.gone:
            let place = connections.first { $0.name == name }?.place
            let same = inventory.servers.first { place != nil && $0.place == place }
            return ConnectionNote(text: gone(name, same: same?.name))
        default:
            return inventory.server(named: name).map {
                ConnectionNote(text: DailyUpdateRows.notConnected($0))
            }
        }
    }

    // same: another server that goes to the same place.
    private static func gone(_ name: String, same: String? = nil) -> String {
        "\(name) not found. \(same.map { "\($0) has the same address." } ?? "Find servers again.")"
    }

    private static func unchecked(_ name: String) -> String {
        "\(name) not checked. Find servers again."
    }
}
