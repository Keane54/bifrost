import BifrostModuleHostCore
import BifrostSessions
import Foundation

// Bifrost's own data behind bifrost-data.json's calls: the session list without the sessions
// Discuss started, the plan usage and the service status. ModuleCall.serve checks the module's
// grant before each and again once it's answered, so nothing here has to. The session list waits
// for a Discuss start that's under way first, so the session it launched is hidden before the
// rows are read and never shows.
@MainActor
package final class BifrostDataService: BifrostDataCalls {
    private let links: HeimdallLinks
    private let hidden: @MainActor () -> Set<String>
    private let hide: @MainActor (String) -> Void
    private let waitForStart: @MainActor () async -> Void
    // The Discuss starts whose session id couldn't be read and whose row hasn't shown yet.
    private var unnamed: [UnnamedStart] = []

    // A session's name and folder, and the rows there were before it started.
    private struct UnnamedStart {
        let name: String
        let folder: String
        let before: Set<String>

        func made(_ row: SessionSummary) -> Bool {
            row.name == name && !before.contains(row.id) && Self.path(row.folder) == folder
        }

        // The folder with its links followed, as Claude Code gives it back.
        static func path(_ folder: String) -> String {
            URL(filePath: folder, directoryHint: .isDirectory).resolvingSymlinksInPath()
                .path(percentEncoded: false)
        }
    }

    // hidden gives the row ids and short ids of the sessions Discuss started, and hide adds a row
    // id to them.
    package init(
        links: HeimdallLinks, hidden: @escaping @MainActor () -> Set<String>,
        hide: @escaping @MainActor (String) -> Void,
        waitForStart: @escaping @MainActor () async -> Void
    ) {
        self.links = links
        self.hidden = hidden
        self.hide = hide
        self.waitForStart = waitForStart
    }

    // A Discuss start that gave no id Bifrost could read. A session may be up all the same, so
    // the first new row with its name in its folder is taken for it and hidden like the others.
    func hideStart(_ spec: NewSessionSpec, besides before: Set<String>) {
        unnamed.append(
            UnnamedStart(name: spec.name, folder: UnnamedStart.path(spec.cwd), before: before))
    }

    package func sessions(for module: CallingModule) async -> Result<[Session], CallRefusal> {
        await waitForStart()
        return .success(SessionSummary.newestFirst(listed()).map(\.answer))
    }

    package func usage(for module: CallingModule) async -> Result<UsageSummary?, CallRefusal> {
        .success(links.usage())
    }

    package func serviceStatus(for module: CallingModule) async
        -> Result<[ServiceSummary], CallRefusal>
    {
        .success(await links.serviceStatus())
    }

    // Bifrost's sessions apart from the ones Discuss started, matched by row id and by short id,
    // as a session's recorded by its short id the moment it launches, before it has a row.
    func listed() -> [SessionSummary] {
        let rows = links.sessions()
        unnamed.removeAll { start in
            guard let row = rows.first(where: start.made) else { return false }
            hide(row.id)
            return true
        }
        let hidden = hidden()
        return rows.filter { row in
            !hidden.contains(row.id) && !(row.shortId.map { hidden.contains($0) } ?? false)
        }
    }
}
