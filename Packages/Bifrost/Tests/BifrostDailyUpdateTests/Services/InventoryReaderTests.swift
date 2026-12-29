import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The probe of the MCP servers with the fake claude: it prints the init event and then waits as
// a run that calls the model. The reader stops it after the event.
@MainActor
@Suite("the read of the MCP servers", .testTimeLimit, .tags(.realProcess))
struct InventoryReaderTests {
    @Test func theProbeGivesTheServersAndStops() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let reader = InventoryReader(claude: home.claude)
        let found = await reader.read(in: home.folder.url)
        expectEqual(found, inventory)
        expectEqual(home.calls, [RunArgs.inventory().joined(separator: " ")])
        expectEqual(home.printRuns, ["stream-json 1"])
    }

    // Where the servers go is only asked for when it's needed. Without an answer the servers are
    // there and have no place.
    @Test func thePlacesComeFromTheListOfTheServers() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let reader = InventoryReader(claude: home.claude)
        let without = try #require(await reader.read(in: home.folder.url, places: true))
        expectEqual(without, inventory)
        try home.write("fake-mcp-list.txt", listing)
        let found = try #require(await reader.read(in: home.folder.url, places: true))
        expectEqual(found, Inventory.adding(places: listing, to: inventory))
        #expect(found.servers.allSatisfy { $0.place != nil })
        expectEqual(home.calls.filter { $0 == "mcp list" }.count, 2)
    }

    @Test func aProbeWithNoInitEventGivesNothing() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let initFile = home.folder.url.appending(path: "fake-mcp-init.json")
        try FileManager.default.removeItem(at: initFile)
        let reader = InventoryReader(claude: home.claude)
        #expect(await reader.read(in: home.folder.url) == nil)
    }
}
