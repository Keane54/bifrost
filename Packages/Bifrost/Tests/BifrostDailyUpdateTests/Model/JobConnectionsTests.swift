import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// Which MCP servers each job of Bifrost gets (docs/behaviour/daily-update.md, "Connections"). A
// job runs with the chosen ones and no other, or it doesn't run.

private let editTools = ["mcp__board-edit__get_item", "mcp__board-edit__update_item"]
private let notesTools = ["mcp__notes__search_notes", "mcp__notes__add_note"]

// What "claude mcp list" prints, with a status of each kind.
private let fiveServers = """
    Checking MCP server health…

    board: https://board.example.com/mcp (HTTP) - ✔ Connected
    board-edit: https://board.example.com/mcp (HTTP) - ✔ Connected
    notes: /usr/local/bin/notes --key a-key - - Not checked (folder not trusted)
    plugin:slack:slack: https://slack.example.com/mcp (HTTP) - ✘ Failed to connect — a - ! b
    claude.ai Claude Docs: https://docs.example.com/mcp - ! Needs authentication
    """

// The board, a second connection to the same board, the notes, a plugin and a connector.
private func found(_ text: String = fiveServers, notes: String = "connected") -> MCPInventory {
    let servers = [
        board, MCPServer(name: "board-edit", status: "connected", tools: editTools),
        MCPServer(name: "notes", status: notes, tools: notesTools), slack, docs,
    ]
    let all = MCPInventory(
        servers: servers, tools: boardTools + editTools + notesTools + slackTools + docsTools)
    return Inventory.adding(places: text, to: all)
}

private func place(_ name: String, in inventory: MCPInventory = found()) throws -> String {
    try #require(inventory.server(named: name)?.place)
}

// The board for reading, board-edit for the changes, and the notes beside the board.
private func chosenSettings() throws -> DailySettings {
    var settings = boardSettings()
    settings.source.place = try place("board")
    settings.jobConnections = [
        .dailyUpdate: [JobConnection(name: "notes", place: try place("notes"))],
        .ticketChanges: [JobConnection(name: "board-edit", place: try place("board-edit"))],
    ]
    settings.ticketEdits.tools = [.criteria: "mcp__board-edit__update_item"]
    return settings
}

private func values(of flag: String, in args: [String]) -> [String] {
    guard let start = args.firstIndex(of: flag) else { return [] }
    return Array(args[(start + 1)...].prefix { !$0.hasPrefix("--") })
}

// The servers that the --settings of a run keep from starting.
private func blocked(_ args: [String]) throws -> [String] {
    let text = try #require(values(of: "--settings", in: args).first)
    let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    #expect(value.object?["disableAllHooks"] == true)
    return (value.object?["deniedMcpServers"]?.array ?? [])
        .compactMap { $0.object?["serverName"]?.string }
}

private func dailyArgs(_ settings: DailySettings, _ inventory: MCPInventory) -> [String] {
    let folder = URL(filePath: "/nonexistent/run", directoryHint: .isDirectory)
    return RunArgs.run(
        input: folder.appending(path: "input.json"), folder: folder, skills: folder,
        settings: settings, inventory: inventory, step: .board)
}

@Suite("the connections of a job")
struct JobConnectionsTests {
    // MARK: - What a job gets

    @Test func aJobWithoutAChoiceHasTheTicketSource() throws {
        let settings = boardSettings()
        for job in ConnectionJob.allCases {
            expectEqual(settings.connections(for: job), [JobConnection(name: "board")])
            #expect(DailySettings.defaults.connections(for: job).isEmpty)
        }
        // Nothing is blocked by name and nothing new is written, so it runs and saves as before.
        #expect(try blocked(dailyArgs(settings, found())).isEmpty)
        let saved = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(settings))
        #expect(saved.object?["jobConnections"] == nil)
        #expect(saved.object?["source"]?.object?["place"] == nil)
    }

    @Test func eachJobHasItsOwn() throws {
        let settings = try chosenSettings()
        expectEqual(settings.connections(for: .dailyUpdate).map(\.name), ["board", "notes"])
        expectEqual(settings.connections(for: .ticketPreparation).map(\.name), ["board"])
        expectEqual(settings.connections(for: .ticketChanges).map(\.name), ["board-edit"])
        // Everything hangs on the ticket source, so without one no job has any.
        var none = settings
        none.source = DailySource()
        #expect(ConnectionJob.allCases.allSatisfy { none.connections(for: $0).isEmpty })
    }

    @Test func aJobStartsOnlyTheChosenOnes() throws {
        let (settings, inventory) = (try chosenSettings(), found())
        let daily = dailyArgs(settings, inventory)
        expectEqual(
            Array(values(of: "--allowedTools", in: daily).prefix(3)),
            ["mcp__board__list_items", "mcp__board__get_item", "mcp__notes__search_notes"])
        expectEqual(
            try blocked(daily), ["board-edit", "plugin:slack:slack", "claude.ai Claude Docs"])

        let read = TicketJobArgs.prepare(settings: settings, inventory: inventory)
        expectEqual(
            values(of: "--allowedTools", in: read),
            ["mcp__board__list_items", "mcp__board__get_item"])
        #expect(try blocked(read).contains("board-edit"))

        let write = try #require(
            TicketJobArgs.apply(field: .criteria, settings: settings, inventory: inventory))
        expectEqual(values(of: "--allowedTools", in: write), editTools)
        #expect(try blocked(write).contains("board"))
        // The lists from before stay under it: every tool that isn't allowed is denied by name.
        for args in [daily, read, write] {
            let allowed = values(of: "--allowedTools", in: args)
            let denied = values(of: "--disallowedTools", in: args)
            expectEqual(
                Set(inventory.tools), Set(allowed + denied).intersection(inventory.tools))
            #expect(Set(allowed).isDisjoint(with: denied))
        }
    }

    // The tools with a write word stay out of a job that only reads, whatever the connection.
    @Test func aReadingJobGetsNoWriteTool() throws {
        var settings = try chosenSettings()
        settings.jobConnections[.ticketPreparation] = settings.jobConnections[.ticketChanges]
        let read = TicketJobArgs.prepare(settings: settings, inventory: found())
        expectEqual(values(of: "--allowedTools", in: read), ["mcp__board-edit__get_item"])
    }

    // MARK: - Where a connection goes

    @Test func aPlaceIsTheAddressOrTheCommandAndNeverReadable() throws {
        let inventory = found()
        #expect(inventory.servers.allSatisfy { $0.place != nil })
        // Two connections can go to the same place, and the status isn't part of it.
        expectEqual(try place("board"), try place("board-edit"))
        let later = found(
            fiveServers.replacing("✘ Failed to connect — a - ! b", with: "✔ Connected"))
        expectEqual(try place("plugin:slack:slack"), try place("plugin:slack:slack", in: later))
        let moved = found(fiveServers.replacing("--key a-key", with: "--key b-key"))
        #expect(try place("notes") != place("notes", in: moved))
        #expect(inventory.servers.allSatisfy { $0.place?.contains("example") == false })
        #expect(try !place("notes").contains("a-key"))
    }

    @Test func aPlaceThatCannotBeReadIsNoPlace() {
        for text in [
            "", "board https://board.example.com", "board: https://board.example.com",
            // Two of the same name: nobody can say which one a job gets.
            fiveServers + "\nboard: https://other.example.com (HTTP) - ✔ Connected",
        ] {
            #expect(found(text).server(named: "board")?.place == nil, "\(text)")
        }
    }

    // MARK: - One that isn't right

    @Test func aJobWithAProblemDoesNotRun() throws {
        let settings = try chosenSettings()
        func problem(_ job: ConnectionJob, _ inventory: MCPInventory) -> ConnectionProblem? {
            Inventory.problem(of: settings.connections(for: job), in: inventory)
        }
        #expect(ConnectionJob.allCases.allSatisfy { problem($0, found()) == nil })

        let off = found(notes: "failed")
        expectEqual(problem(.dailyUpdate, off), ConnectionProblem("notes", "failed"))
        #expect(problem(.ticketChanges, off) == nil)

        var gone = found()
        gone.servers.removeAll { $0.name == "board-edit" }
        expectEqual(
            problem(.ticketChanges, gone), ConnectionProblem("board-edit", ConnectionProblem.gone))

        let moved = found(
            fiveServers.replacing(
                "board-edit: https://board.example.com", with: "board-edit: https://other.example"))
        expectEqual(
            problem(.ticketChanges, moved),
            ConnectionProblem("board-edit", ConnectionProblem.changed))
        #expect(problem(.ticketPreparation, moved) == nil)

        expectEqual(
            problem(.ticketChanges, found("")),
            ConnectionProblem("board-edit", ConnectionProblem.unchecked))
    }

    // A ticket source from before has only its name, and works by that as it did.
    @Test func aTicketSourceFromBeforeGoesByItsName() {
        let connections = boardSettings().connections(for: .ticketPreparation)
        #expect(Inventory.problem(of: connections, in: found("")) == nil)
        #expect(!connections.contains { $0.place != nil })
    }

    // MARK: - The settings file

    @Test func theChoicesAreSavedAndReadAgain() throws {
        let settings = try chosenSettings()
        #expect(settings.isValid)
        let data = try JSONEncoder().encode(settings)
        expectEqual(try JSONDecoder().decode(DailySettings.self, from: data), settings)
    }

    // A damaged entry stops its job. It never falls back to the ticket source, and never goes on
    // with the others alone.
    @Test(arguments: [
        "null", "7", "[]", #"{"ticketChanges":[]}"#, #"{"ticketChanges":7}"#,
        #"{"ticketChanges":[7]}"#, #"{"ticketChanges":[{"name":"board-edit"}]}"#,
        #"{"ticketChanges":[{"name":"board-edit","place":7}]}"#,
        #"{"ticketChanges":[{"name":"","place":"x"}]}"#,
        #"{"ticketChanges":[{"name":"board","place":"x"},{"name":"notes","place":"x"}]}"#,
    ])
    func aDamagedChoiceStopsItsJob(_ text: String) throws {
        let json = """
            {"source":{"server":"board","tools":["mcp__board__get_item"]},\
            "jobConnections":\(text)}
            """
        let settings = try JSONDecoder().decode(DailySettings.self, from: Data(json.utf8))
        #expect(settings.isValid)
        let connections = settings.connections(for: .ticketChanges)
        #expect(Inventory.problem(of: connections, in: found()) != nil)
        // It's still damaged after a save.
        let again = try JSONDecoder().decode(
            DailySettings.self, from: JSONEncoder().encode(settings))
        expectEqual(again, settings)
    }

    @Test func aDamagedPlaceOfTheTicketSourceStopsItsJobs() throws {
        let json = #"{"source":{"server":"board","tools":[],"place":7}}"#
        let settings = try JSONDecoder().decode(DailySettings.self, from: Data(json.utf8))
        let connections = settings.connections(for: .dailyUpdate)
        #expect(Inventory.problem(of: connections, in: found()) != nil)
    }

    // A write tool of another server than the one for the changes is never used.
    @Test func aWriteToolBelongsToItsConnection() throws {
        var settings = try chosenSettings()
        expectEqual(settings.writeTool(for: .criteria), "mcp__board-edit__update_item")
        settings.ticketEdits.tools = [.criteria: "mcp__board__update_item"]
        #expect(!settings.isValid)
        let read = try JSONDecoder().decode(
            DailySettings.self, from: JSONEncoder().encode(settings))
        #expect(read.ticketEdits.tools.isEmpty)
    }

    // MARK: - The texts

    @Test func aProblemSaysWhereToLook() {
        let place = "Settings > Connections"
        for status in [ConnectionProblem.changed, ConnectionProblem.unchecked] {
            let text = FailureCode.sourceUnavailable.text(detail: status, server: "notes")
            #expect(text.contains("notes") && text.contains(place))
            let ticket = TicketJobFailure.sourceUnavailable(ConnectionProblem("notes", status))
            #expect(ticket.message.contains("notes") && ticket.message.contains(place))
            let notice = DailyNotice(.boardMissing, detail: "notes", status: status)
            #expect(notice.text.contains("notes") && notice.text.contains(place))
        }
        // One that didn't answer has the status in the text instead.
        let off = DailyNotice(.boardMissing, detail: "notes", status: "failed")
        #expect(off.text.contains("notes") && off.text.contains("failed"))
        #expect(!off.text.contains(place))
    }
}
