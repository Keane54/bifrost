import BifrostModuleHostCore

// Bifrost's own data behind bifrost-data.json's calls: the session list without the sessions
// Discuss started, the plan usage and the service status. Each reads the module's grant in the
// same main-actor turn as it reads the data, and a module that's gone off or lost the permission
// meanwhile gets an empty answer rather than a refusal, as it always has. The session list waits
// for a Discuss start that's under way first, so the session it launched is hidden before the
// rows are read and never shows.
@MainActor
package final class BifrostDataService: BifrostDataCalls {
    private let links: HeimdallLinks
    private let hidden: @MainActor () -> Set<String>
    private let waitForStart: @MainActor () async -> Void

    // hidden gives the row ids and short ids of the sessions Discuss started.
    package init(
        links: HeimdallLinks, hidden: @escaping @MainActor () -> Set<String>,
        waitForStart: @escaping @MainActor () async -> Void
    ) {
        self.links = links
        self.hidden = hidden
        self.waitForStart = waitForStart
    }

    package func sessions(for module: CallingModule) async -> Result<[Session], CallRefusal> {
        let seen = await rows(for: module)
        return .success(SessionSummary.newestFirst(seen).map(\.answer))
    }

    package func usage(for module: CallingModule) async -> Result<UsageSummary?, CallRefusal> {
        .success(module.allows(.readUsage) ? links.usage() : nil)
    }

    package func serviceStatus(for module: CallingModule) async
        -> Result<[ServiceSummary], CallRefusal>
    {
        .success(module.allows(.readServiceStatus) ? links.serviceStatus() : [])
    }

    // The rows the module may see, in no order, once any Discuss start under way has finished.
    // CoreServices hands them to the router as they are until bifrost-data's step 8 part, as the
    // router still orders and cuts the list itself.
    func rows(for module: CallingModule) async -> [SessionSummary] {
        await waitForStart()
        guard module.allows(.readSessions) else { return [] }
        return listed()
    }

    // Bifrost's sessions apart from the ones Discuss started, matched by row id and by short id,
    // as a session's recorded by its short id the moment it launches, before it has a row.
    func listed() -> [SessionSummary] {
        let hidden = hidden()
        return links.sessions().filter { row in
            !hidden.contains(row.id) && !(row.shortId.map { hidden.contains($0) } ?? false)
        }
    }
}
