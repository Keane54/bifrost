import BifrostFoundation
import BifrostSessions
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
    // or the time limit came first). It's a print run, so it throws with no probe when it isn't
    // known which account would pay.
    @concurrent package func read(in folder: URL) async throws(ActionRefusal)
        -> MCPInventory?
    {
        guard await claude.mayStart() else { throw .accountUnknown }
        let line = await ProcessLines.firstLine(command(in: folder)) {
            Inventory.parseInit($0) != nil
        }
        return line.flatMap(Inventory.parseInit)
    }
}
