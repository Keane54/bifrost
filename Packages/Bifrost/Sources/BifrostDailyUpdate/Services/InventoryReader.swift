import BifrostFoundation
import Foundation

// Reads the MCP servers of the Claude Code of the user and their tools: the probe of RunArgs, with
// the env of a print run, stopped at its first system/init event (ProcessLines). The probe
// gets SIGTERM, so claude can end its MCP servers, and SIGKILL 2 s later if it still runs. The run
// of the drafts reads the servers before its claude run, and Settings reads them for the ticket
// source picker.
package struct InventoryReader: Sendable {
    // The time from the SIGTERM of the probe to its SIGKILL.
    package static let grace = Duration.seconds(2)

    package let claude: ClaudeRunner

    package init(claude: ClaudeRunner) {
        self.claude = claude
    }

    // The probe in the folder. The folder must exist.
    package func command(in folder: URL) -> Command {
        let arguments = RunArgs.inventory()
        return Command(
            claude.path, arguments, directory: folder.path(percentEncoded: false),
            environment: claude.environment(for: arguments), timeout: RunArgs.inventoryLimit,
            killSignal: .terminate, terminateGrace: Self.grace)
    }

    // The servers and the tools, or nil when the probe ended with no init event (claude failed,
    // or the time limit came first). places reads where each server goes as well, with "claude mcp
    // list" beside the probe, as the event doesn't say it. When that fails, the servers have no
    // place, and a chosen one isn't used.
    @concurrent package func read(in folder: URL, places: Bool = false) async -> MCPInventory? {
        async let listing = places ? list(in: folder) : nil
        let line = await ProcessLines.firstLine(command(in: folder)) {
            Inventory.parseInit($0) != nil
        }
        guard let inventory = line.flatMap(Inventory.parseInit) else { return nil }
        guard let text = await listing else { return inventory }
        return Inventory.adding(places: text, to: inventory)
    }

    // The arguments of the list of the servers with their addresses.
    package static let listArguments = ["mcp", "list"]

    private func list(in folder: URL) async -> String? {
        let result = await claude.run(
            Self.listArguments, directory: folder.path(percentEncoded: false),
            timeout: RunArgs.inventoryLimit, killSignal: .terminate, terminateGrace: Self.grace,
            waitsForEnd: true)
        return result.end == .exited(0) ? result.stdout : nil
    }
}
