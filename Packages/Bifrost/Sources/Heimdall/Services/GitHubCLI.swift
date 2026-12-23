import BifrostFoundation
import Foundation

// Whether gh is there and signed in to github.com.
package enum GHLogin: Sendable, Equatable {
    case signedIn, signedOut, missing
}

// GitHub's releases through gh api, for a private repo the user's own login can see. Bifrost never
// reads the token: gh uses its login itself. The command is read at every call, because the app
// only knows where gh is once it's found claude, after the code host already exists.
package struct GitHubCLI: CodeHost {
    private static let authStatus = ["auth", "status", "--hostname", "github.com"]

    private let gh: @Sendable () async -> GHCommand?
    private let limits: InstallLimits
    private let flow: ReleaseFlow

    package init(gh: @escaping @Sendable () async -> GHCommand?, limits: InstallLimits) {
        self.gh = gh
        self.limits = limits
        flow = ReleaseFlow(transport: GHTransport(gh: gh, limits: limits), limits: limits)
    }

    // gh auth status ends with 0 only when there's a login for github.com. gh that can't start, or
    // no gh known yet, is missing.
    package func login() async -> GHLogin {
        guard let command = await gh() else { return .missing }
        let result = await command.run(Self.authStatus, timeout: limits.requestTimeout)
        switch result.end {
        case .exited(0): return .signedIn
        case .notStarted: return .missing
        default: return .signedOut
        }
    }

    package func latestRelease(_ repo: GitHubRepo) async -> Result<ReleaseInfo, ReleaseRefusal> {
        await flow.latestRelease(repo)
    }

    package func commit(of tag: String, in repo: GitHubRepo) async -> Result<String, ReleaseRefusal>
    {
        await flow.commit(of: tag, in: repo)
    }

    package func download(
        _ asset: ReleaseAsset, in repo: GitHubRepo, limit: Int
    ) async -> Result<Data, ReleaseRefusal> {
        await flow.download(asset, in: repo, limit: limit)
    }

    package func repoID(_ repo: GitHubRepo) async -> Result<Int, ReleaseRefusal> {
        await flow.repoID(repo)
    }
}

// One gh api call, with stdout kept as bytes and capped at the read's limit. gh's stderr can hold
// request details, so it's only ever checked for the 404 and never kept.
private struct GHTransport: GitHubTransport {
    // Pinned to github.com, so a GH_HOST in the user's environment can't send a read elsewhere.
    private static let api = ["api", "--hostname", "github.com"]
    private static let fileAccept = ["-H", "Accept:application/octet-stream"]

    let gh: @Sendable () async -> GHCommand?
    let limits: InstallLimits

    var notFound: ReleaseRefusal { .notFoundWithGh }

    // A 429, or a 403 that says it's a rate limit. A bare 403 is something else, such as an
    // organisation's SAML enforcement, which limiting requests wouldn't explain.
    private static func isRateLimit(_ stderr: String) -> Bool {
        if stderr.contains("HTTP 429") { return true }
        return stderr.contains("HTTP 403") && stderr.localizedCaseInsensitiveContains("rate limit")
    }

    func read(_ path: GitHubPath, as kind: GitHubReadKind, limit: Int) async -> GitHubRead {
        // gh went away after the login check, which nothing here can read as an answer.
        guard let command = await gh() else { return .badAnswer }
        // A file download gets the longer limit, as it does over HTTPS.
        let headers = kind == .file ? Self.fileAccept : []
        let timeout = kind == .file ? limits.fileTimeout : limits.requestTimeout
        let result = await command.run(
            Self.api + headers + [path.encoded], timeout: timeout, outputLimit: limit,
            keepsBytes: true)
        switch result.end {
        case .exited(0): return .body(result.stdoutBytes ?? Data(result.stdout.utf8))
        case .exited where result.stderr.contains("HTTP 404"): return .notFound
        case .exited where Self.isRateLimit(result.stderr): return .rateLimited
        case .timedOut: return .offline
        case .overflow: return .tooLarge
        default: return .badAnswer
        }
    }
}
