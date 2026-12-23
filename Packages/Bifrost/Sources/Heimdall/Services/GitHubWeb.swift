import BifrostFoundation
import Foundation

// GitHub's releases over plain HTTPS, with no token and no cookie, so it only ever sees what's
// public. A 404 means the repo is private or missing, and the refusal says signing in to gh might
// help, which is also how GitHubReleases knows to try gh.
package struct GitHubWeb: CodeHost {
    // The API version every request names, so GitHub's answers keep the shape Bifrost reads.
    package static let apiVersion = "2022-11-28"
    // Where a download may be redirected: GitHub itself and the hosts it serves release files
    // from.
    package static let fileHosts: Set<String> = [
        "api.github.com", "github.com", "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    private let flow: ReleaseFlow

    package init(get: GuardedGet, limits: InstallLimits) {
        flow = ReleaseFlow(transport: HTTPSTransport(get: get, limits: limits), limits: limits)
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

// One GET of api.github.com through GuardedGet. Only a file download follows redirects, and only
// to GitHub's file hosts, and only it gets the longer time limit, which covers every redirect.
private struct HTTPSTransport: GitHubTransport {
    private static let apiHost = "api.github.com"

    let get: GuardedGet
    let limits: InstallLimits

    var notFound: ReleaseRefusal { .notFoundSignIn }

    func read(_ path: GitHubPath, as kind: GitHubReadKind, limit: Int) async -> GitHubRead {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.apiHost
        components.percentEncodedPath = "/" + path.encoded
        guard let url = components.url else { return .badAnswer }
        let accept = kind == .file ? "application/octet-stream" : "application/vnd.github+json"
        let headers = ["Accept": accept, "X-GitHub-Api-Version": GitHubWeb.apiVersion]
        let redirects: RedirectRule =
            kind == .file
            ? .within(hosts: GitHubWeb.fileHosts, hops: limits.redirectHops) : .refuse
        let timeout = kind == .file ? limits.fileTimeout : limits.requestTimeout
        guard
            let answer = await get.get(
                url, headers: headers, timeout: timeout, maxBytes: limit, redirects: redirects)
        else { return .offline }
        switch answer.status {
        case 200..<300:
            if answer.tooLarge { return .tooLarge }
            // The answer started but the body never finished, so the connection went.
            guard let body = answer.body else { return .offline }
            return .body(body)
        case 404: return .notFound
        case 403, 429: return .rateLimited
        // A redirect that wasn't followed lands here too.
        default: return .badAnswer
        }
    }
}
