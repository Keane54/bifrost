import BifrostDailyUpdate
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSettings

// Settings > Connections (docs/behaviour/daily-update.md, "Connections"): what each job gets, and
// the choice of it. The read of the MCP servers is a fake link, so no claude runs.

private func server(_ name: String, _ status: String = "connected", at place: String? = "a")
    -> MCPServer
{
    let prefix = DailySource.toolPrefix(of: name)
    var server = MCPServer(
        name: name, status: status, tools: ["\(prefix)get_item", "\(prefix)update_item"])
    server.place = place
    return server
}

private func inventory(_ servers: MCPServer...) -> MCPInventory {
    MCPInventory(servers: servers, tools: servers.flatMap(\.tools))
}

private let all = inventory(
    server("board"), server("board-edit"), server("notes", at: "n"), server("wiki", "needs-auth"),
    server("files", at: nil))

// What the fake link gives, which a test changes between two reads.
@MainActor
private final class Servers {
    var found = all
}

@MainActor
private struct Parts {
    let p: SettingsParts
    let servers = Servers()
    var section: ConnectionsSection { ConnectionsSection(model: p.model) }
    var daily: DailySettings { p.store.settings.dailyUpdate ?? .defaults }

    // The board is the ticket source from before, with a write tool for the ticket edits.
    init(source: String? = "board") async throws {
        p = try await SettingsParts()
        let servers = servers
        p.model.links = SettingsLinks(
            dailyUpdate: DailyUpdateLinks(readInventory: { .found(servers.found) }))
        guard let source else { return }
        let saving = p.model.save(SettingsRowID(.dailyUpdate, "test")) { settings in
            var daily = DailySettings.defaults
            daily.source = DailySource(server: source, tools: ["mcp__board__get_item"])
            daily.ticketEdits.tools = [.criteria: "mcp__board__update_item"]
            settings.dailyUpdate = daily
        }
        try #require(await saving.value)
        await section.findServers()
    }
}

@MainActor
@Suite("Settings > Connections", .serialized, .testTimeLimit, .tags(.window))
struct ConnectionsSectionTests {
    @Test func eachJobHasARow() async throws {
        let parts = try await Parts()
        await expectEqual(shownLabels(parts.section), ConnectionsRow.allCases.map(\.rawValue))
        // Every job that has connections of its own has a row to choose them in.
        expectEqual(Set(ConnectionsRow.allCases.compactMap(\.job)), Set(ConnectionJob.allCases))
    }

    @Test func withoutAChoiceEachJobShowsTheTicketSource() async throws {
        let parts = try await Parts()
        for job in ConnectionJob.allCases {
            expectEqual(parts.section.names(of: job), "board")
            #expect(parts.section.note(of: job) == nil)
        }
        expectEqual(
            parts.section.choices(for: .ticketChanges).map(\.value),
            ["", "board-edit", "notes", "wiki", "files"])
        #expect(parts.daily.jobConnections.isEmpty && parts.daily.source.place == nil)
        let none = try await Parts(source: nil)
        expectEqual(none.section.names(of: .ticketChanges), ConnectionsRows.none)
    }

    @Test func aTicketJobTakesOneOfItsOwn() async throws {
        let parts = try await Parts()
        await expectEqual(parts.section.choose("board-edit", for: .ticketChanges)?.value, true)
        expectEqual(parts.section.names(of: .ticketChanges), "board-edit")
        expectEqual(parts.section.names(of: .ticketPreparation), "board")
        // The write tools were the board's, so they go, and the row says so. From now on the
        // ticket source is held to its address as well.
        #expect(parts.daily.ticketEdits.tools.isEmpty)
        #expect(parts.p.model.dailyUpdate.sourceNote != nil)
        expectEqual(parts.daily.source.place, "a")
        expectEqual(
            ReviewsSection(model: parts.p.model).toolChoices(for: .criteria).map(\.text),
            ["No tool", "update_item"])
        // Back to the ticket source.
        await expectEqual(parts.section.choose("", for: .ticketChanges)?.value, true)
        expectEqual(parts.section.names(of: .ticketChanges), "board")
        #expect(parts.daily.jobConnections.isEmpty)
    }

    // One that isn't connected, or whose address nobody knows, can't be chosen.
    @Test func aConnectionThatIsNotReadyIsRefused() async throws {
        let parts = try await Parts()
        for name in ["wiki", "files"] {
            for job in [ConnectionJob.ticketPreparation, .dailyUpdate] {
                #expect(parts.section.choose(name, for: job) == nil)
                let row = try #require(ConnectionsRow.allCases.first { $0.job == job })
                expectEqual(parts.p.model.error(of: row.row)?.contains(name), true)
            }
        }
        #expect(parts.daily.jobConnections.isEmpty)
    }

    @Test func theDailyUpdateTakesOthersBesideTheTicketSource() async throws {
        let parts = try await Parts()
        await expectEqual(parts.section.choose("notes", for: .dailyUpdate)?.value, true)
        await expectEqual(parts.section.choose("board-edit", for: .dailyUpdate)?.value, true)
        expectEqual(parts.section.names(of: .dailyUpdate), "board, notes, board-edit")
        // The ticket source is always one of them.
        #expect(parts.section.choose("board", for: .dailyUpdate) == nil)
        // The write tools stay, as the ticket changes go on with the ticket source.
        #expect(!parts.daily.ticketEdits.tools.isEmpty)
        await expectEqual(parts.section.choose("notes", for: .dailyUpdate)?.value, true)
        expectEqual(parts.section.names(of: .dailyUpdate), "board, board-edit")
    }

    // MARK: - One that isn't right

    @Test func aNewAddressIsShownAndTakenByHand() async throws {
        let parts = try await Parts()
        await expectEqual(parts.section.choose("notes", for: .ticketChanges)?.value, true)
        parts.servers.found = inventory(server("board"), server("notes", at: "elsewhere"))
        await parts.section.findServers()
        let note = try #require(parts.section.note(of: .ticketChanges))
        #expect(note.text.contains("notes") && note.moved == "notes")
        #expect(parts.section.note(of: .ticketPreparation) == nil)
        await expectEqual(parts.section.acceptChange(for: .ticketChanges)?.value, true)
        #expect(parts.section.note(of: .ticketChanges) == nil)
        expectEqual(
            parts.daily.jobConnections[.ticketChanges],
            [JobConnection(name: "notes", place: "elsewhere")])
    }

    // Two went somewhere else at once: a click takes the one that the row names, and never the
    // other in silence.
    @Test func eachNewAddressIsTakenByItself() async throws {
        let parts = try await Parts()
        await expectEqual(parts.section.choose("notes", for: .dailyUpdate)?.value, true)
        parts.servers.found = inventory(
            server("board", at: "elsewhere"), server("notes", at: "elsewhere too"))
        await parts.section.findServers()
        expectEqual(parts.section.note(of: .dailyUpdate)?.moved, "board")
        await expectEqual(parts.section.acceptChange(for: .dailyUpdate)?.value, true)
        expectEqual(parts.section.note(of: .dailyUpdate)?.moved, "notes")
        expectEqual(parts.daily.jobConnections[.dailyUpdate]?.first?.place, "n")
    }

    // It's gone, and the row says which other one goes to the same address. It takes nothing by
    // itself, as that one can have another sign-in.
    @Test func aNameThatIsGoneIsNeverFollowed() async throws {
        let parts = try await Parts()
        await expectEqual(parts.section.choose("notes", for: .ticketChanges)?.value, true)
        parts.servers.found = inventory(server("board"), server("my-notes", at: "n"))
        await parts.section.findServers()
        let note = try #require(parts.section.note(of: .ticketChanges))
        #expect(note.text.contains("notes") && note.text.contains("my-notes") && note.moved == nil)
        expectEqual(parts.section.names(of: .ticketChanges), "notes")
        // The saved one stays in the menu, so the row never shows something it isn't.
        #expect(parts.section.choices(for: .ticketChanges).contains { $0.value == "notes" })
    }

    // Another ticket source leaves the write tools of a connection that isn't it.
    @Test func aNewTicketSourceKeepsTheToolsOfAnotherConnection() async throws {
        let parts = try await Parts()
        await expectEqual(parts.section.choose("board-edit", for: .ticketChanges)?.value, true)
        let reviews = ReviewsSection(model: parts.p.model)
        let tool = "mcp__board-edit__update_item"
        await expectEqual(reviews.choose(tool: tool, for: .criteria)?.value, true)
        let daily = DailyUpdateSection(model: parts.p.model)
        await expectEqual(daily.choose(server: "notes")?.value, true)
        expectEqual(parts.daily.ticketEdits.tools, [.criteria: tool])
        expectEqual(parts.daily.source.place, "n")
        await expectEqual(daily.choose(server: nil)?.value, true)
        #expect(parts.daily.ticketEdits.tools.isEmpty)
    }
}
