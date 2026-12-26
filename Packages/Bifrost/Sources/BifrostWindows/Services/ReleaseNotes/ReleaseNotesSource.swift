// The source of the release notes (docs/behaviour/updates.md, "Release notes"). It reads the
// GitHub releases of Bifrost only for the dialog, and keeps the last good answer in memory for ten
// minutes. The releases are public, so the app asks for them with no login
// (SessionReleasesFetcher), and only when that gives no list through gh, which has one
// (GHReleasesFetcher). A test home uses FileReleasesFetcher, and a test gives a fake, so no test
// reaches the network.
import BifrostFoundation
import Foundation
import OSLog

// Reads the answer of the releases API. nil: no answer (a fetch error, a timeout, a redirect, a
// status that is not 2xx, or a body over ReleaseNotesSource.maxBytes).
package protocol ReleasesFetcher: Sendable {
    func fetch() async -> Data?
}

@MainActor
package final class ReleaseNotesSource {
    // How long a good answer stays, the time limit of one request, and the most bytes of one
    // answer. Ten release bodies have a few tens of kB.
    nonisolated package static let cache = Duration.seconds(600)
    nonisolated package static let timeout = Duration.seconds(10)
    nonisolated package static let maxBytes = 2_000_000

    private nonisolated static let logger = Logger(bifrost: "release-notes")

    private let fetcher: any ReleasesFetcher
    // What to ask when fetcher gives no list, or nil (readThroughGH).
    private var fallback: (any ReleasesFetcher)?
    private let releasesPage: URL
    private let timeline: Timeline
    // The last good answer and its time. It stays after the cache time, for page(of:).
    private var last: (at: Duration, releases: [Release])?
    // The load that runs, so two opens at the same time share one request.
    private var running: Task<[Release]?, Never>?

    // releasesPage is the Releases page of the project on GitHub. Each release page must be below
    // it.
    package init(fetcher: any ReleasesFetcher, releasesPage: URL, clock: any Clock<Duration>) {
        self.fetcher = fetcher
        self.releasesPage = releasesPage
        timeline = Timeline(clock)
    }

    // Ask gh for the same list when the request with no login gives none.
    package func readThroughGH(_ gh: @escaping @Sendable () async -> GHCommand?) {
        fallback = GHReleasesFetcher(releasesPage: releasesPage, gh: gh)
    }

    // The releases, newest first, or nil when they could not load. A good answer of the last ten
    // minutes comes from memory.
    package func list() async -> [Release]? {
        if let last, timeline.now() - last.at < Self.cache { return last.releases }
        if let running { return await running.value }
        let load = Task { [fetchers = [fetcher, fallback].compactMap(\.self), releasesPage] in
            let releases = await Self.load(fetchers, under: releasesPage)
            self.finish(releases)
            return releases
        }
        running = load
        return await load.value
    }

    // The page to open: the Releases page for nil, else the page of a release of the last good
    // answer. Each other version gives nil. So the dialog never opens another address.
    package func page(of version: ReleaseVersion?) -> URL? {
        guard let version else { return releasesPage }
        return last?.releases.first { $0.version == version }?.page
    }

    private func finish(_ releases: [Release]?) {
        running = nil
        if let releases { last = (timeline.now(), releases) }
    }

    // The first list that one of the fetchers gives. Each is asked once at most. The log lines have
    // no request data.
    @concurrent private static func load(
        _ fetchers: [any ReleasesFetcher], under page: URL
    ) async -> [Release]? {
        for fetcher in fetchers {
            guard let data = await fetcher.fetch() else {
                logger.info("A read of the release notes gave no answer.")
                continue
            }
            if data.count <= maxBytes, let releases = ReleaseNotes.parse(data, pagesUnder: page) {
                return releases
            }
            logger.info("A read of the release notes gave something else than a list of releases.")
        }
        return nil
    }
}

// The fetcher of a test home: the text of a file in the test home. A missing file is no answer.
package struct FileReleasesFetcher: ReleasesFetcher {
    private let file: URL

    package init(file: URL) {
        self.file = file
    }

    package func fetch() async -> Data? {
        let file = file
        return await BlockingExecutor.run { try? Data(contentsOf: file) }
    }
}

// The path in GitHub's API for the Releases page "https://github.com/<owner>/<repo>/releases", or
// nil for another form of address.
private func apiPath(ofReleasesPage page: URL) -> String? {
    let parts = page.pathComponents.filter { $0 != "/" }
    guard page.scheme == "https", page.host() == "github.com", parts.count == 3,
        parts[2] == "releases"
    else { return nil }
    return "repos/\(parts[0])/\(parts[1])/releases?per_page=\(ReleaseNotes.maxReleases)"
}

// The first fetcher of the app. The request follows the rules of GuardedGet, and carries no token
// or data of the user.
package struct SessionReleasesFetcher: ReleasesFetcher {
    private let api: URL
    private let get: GuardedGet

    // api is the address of the releases API. A test gives its own address and its stub protocol.
    package init(
        api: URL, configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
    ) {
        self.api = api
        get = GuardedGet(configuration: configuration)
    }

    // nil when the page isn't the Releases page of a repo on GitHub.
    package init?(
        releasesPage page: URL,
        configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
    ) {
        guard let path = apiPath(ofReleasesPage: page),
            let api = URL(string: "https://api.github.com/\(path)")
        else { return nil }
        self.init(api: api, configuration: configuration)
    }

    package func fetch() async -> Data? {
        let answer = await get.get(
            api, headers: ["Accept": "application/vnd.github+json"],
            timeout: ReleaseNotesSource.timeout, maxBytes: ReleaseNotesSource.maxBytes)
        guard let answer, answer.isSuccess, !answer.tooLarge else { return nil }
        return answer.body  // nil: the read of the body failed
    }
}

// The same list through gh. GitHub answers only 60 requests with no login an hour for each internet
// address, and everything on the Mac and in the office behind it shares them, while a login has
// its own limit. gh uses its login itself, so Bifrost never sees the token, and with no login it
// ends without a request.
package struct GHReleasesFetcher: ReleasesFetcher {
    private let path: String
    private let gh: @Sendable () async -> GHCommand?

    // nil when the page isn't the Releases page of a repo on GitHub. gh is read at each fetch, as
    // the app only knows it once it has found claude.
    package init?(releasesPage: URL, gh: @escaping @Sendable () async -> GHCommand?) {
        guard let path = apiPath(ofReleasesPage: releasesPage) else { return nil }
        self.path = path
        self.gh = gh
    }

    package func fetch() async -> Data? {
        guard let command = await gh() else { return nil }
        // The host is fixed, so a GH_HOST in the user's environment can't send this elsewhere.
        let result = await command.run(
            ["api", "--hostname", "github.com", path], timeout: ReleaseNotesSource.timeout,
            outputLimit: ReleaseNotesSource.maxBytes, keepsBytes: true)
        guard result.succeeded else { return nil }
        return result.stdoutBytes ?? Data(result.stdout.utf8)
    }
}
