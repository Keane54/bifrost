import Foundation

// The code host Heimdall installs and updates through: HTTPS first, then gh when the answer was
// "private or missing" or a rate limit and the user is signed in to gh. Signed out or with no gh,
// the HTTPS refusal stands, which for a missing repo says how to sign in. A public repo never
// runs gh at all.
package struct GitHubReleases: CodeHost {
    private let web: any CodeHost
    private let cli: (any CodeHost)?
    private let login: @Sendable () async -> GHLogin

    package init(
        web: any CodeHost, cli: (any CodeHost)?, login: @escaping @Sendable () async -> GHLogin
    ) {
        self.web = web
        self.cli = cli
        self.login = login
    }

    package func latestRelease(_ repo: GitHubRepo) async -> Result<ReleaseInfo, ReleaseRefusal> {
        await answer { await $0.latestRelease(repo) }
    }

    package func commit(of tag: String, in repo: GitHubRepo) async -> Result<String, ReleaseRefusal>
    {
        await answer { await $0.commit(of: tag, in: repo) }
    }

    package func download(
        _ asset: ReleaseAsset, in repo: GitHubRepo, limit: Int
    ) async -> Result<Data, ReleaseRefusal> {
        await answer { await $0.download(asset, in: repo, limit: limit) }
    }

    package func repoID(_ repo: GitHubRepo) async -> Result<Int, ReleaseRefusal> {
        await answer { await $0.repoID(repo) }
    }

    // The same order for every call, so a private repo's id, tag and files come through gh just
    // as its release did.
    private func answer<Value>(
        _ call: (any CodeHost) async -> Result<Value, ReleaseRefusal>
    ) async -> Result<Value, ReleaseRefusal> {
        let first = await call(web)
        guard case .failure(let refusal) = first, [.notFoundSignIn, .rateLimited].contains(refusal),
            let cli, await login() == .signedIn
        else { return first }
        return await call(cli)
    }
}
