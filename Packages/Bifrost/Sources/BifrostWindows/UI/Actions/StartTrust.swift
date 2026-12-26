// The trust step of a New session (docs/behaviour/actions.md, "New session"): the trust run in the
// folder that claude --bg just refused, and the read of its trust. It needs nothing of Reviews
// that Watch GitHub turns on. The trust window (TrustPanels) shows the run, and the user answers
// Claude Code's own prompt there. This is the only file outside Reviews that may check a trust run
// (the forbidden rule trust-run), and only for a RefusedFolder.
import BifrostSessions
import Foundation

@MainActor
package struct StartTrust {
    // The size of the terminal until its view has one.
    private static let size = TerminalSize(cols: 100, rows: 30)

    private let ptys: PTYManager
    private let home: URL

    // home holds the .claude.json of the trust read.
    package init(ptys: PTYManager, home: URL) {
        self.ptys = ptys
        self.home = home
    }

    // claude with no prompt in the folder, or nil when the folder is gone or claude didn't
    // start.
    package func open(_ refused: RefusedFolder) async -> PTYRun? {
        guard let checked = await TrustRuns.check(refused: refused) else { return nil }
        do throws(PTYError) {
            return try await ptys.openTrust(checked, size: Self.size)
        } catch {
            return nil
        }
    }

    // The entries of ~/.claude.json that trust the folder now, or nil when the file can't be read.
    package func entries(_ refused: RefusedFolder) async -> Set<String>? {
        await TrustCheck.entries(
            for: URL(filePath: refused.path, directoryHint: .isDirectory), home: home)
    }

    package func changes() -> AsyncStream<Void> { TrustCheck.changes(home: home) }
}
