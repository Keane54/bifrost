// The order the code host tries HTTPS and gh in, with a fake for each, so nothing reaches GitHub
// and no gh runs.
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

private let demoRepo = GitHubRepo.parse("example-owner/demo-module")
private let commitSha = String(repeating: "0123456789", count: 4)
private let codeBytes = Data("export default {}\n".utf8)

private let manifestAsset = ReleaseAsset(
    id: 11, name: "bifrost-module.json", size: 10,
    sha256: String(repeating: "0123456789abcdef", count: 4))
private let codeAsset = ReleaseAsset(
    id: 12, name: "module.js", size: codeBytes.count, sha256: ModuleCode.sha256(of: codeBytes))

private func release() throws -> ReleaseInfo {
    let version = try #require(ModuleVersion.fromTag("v1.2.0"))
    return ReleaseInfo(
        tag: "v1.2.0", version: version, notes: "", manifest: manifestAsset, code: codeAsset)
}

// The gh login the code host sees, and how many times it asked.
private final class Login: Sendable {
    private let state: Mutex<(answer: GHLogin, asked: Int)>

    init(_ answer: GHLogin) { state = Mutex((answer, 0)) }

    var asked: Int { state.withLock { $0.asked } }

    func read() -> GHLogin {
        state.withLock { s in
            s.asked += 1
            return s.answer
        }
    }
}

// A code host whose HTTPS side refuses every call the same way.
private func refusingWeb(_ refusal: ReleaseRefusal) -> FakeCodeHost {
    let web = FakeCodeHost()
    web.release = .failure(refusal)
    web.answer(commit: .failure(refusal), for: "v1.2.0")
    web.answer(download: .failure(refusal), for: codeAsset.id)
    web.answer(repoID: .failure(refusal))
    return web
}

private func releases(
    web: FakeCodeHost, cli: FakeCodeHost?, login: Login
) -> GitHubReleases {
    GitHubReleases(web: web, cli: cli, login: { login.read() })
}

@Suite("GitHub releases", .testTimeLimit)
struct GitHubReleasesTests {
    // HTTPS answers, or refuses for a reason gh can't help with, so gh never runs.
    @Test func aPublicRepoNeverRunsGh() async throws {
        let repo = try #require(demoRepo)
        let info = try release()
        let web = FakeCodeHost()
        web.release = .success(info)
        web.answer(commit: .success(commitSha), for: "v1.2.0")
        web.answer(download: .success(codeBytes), for: codeAsset.id)
        web.answer(repoID: .success(1_296_269))
        let cli = FakeCodeHost()
        let login = Login(.signedIn)
        let host = releases(web: web, cli: cli, login: login)
        await expectEqual(host.latestRelease(repo), .success(info))
        await expectEqual(host.repoID(repo), .success(1_296_269))
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .success(commitSha))
        await expectEqual(host.download(codeAsset, in: repo, limit: 100), .success(codeBytes))
        for refusal in [ReleaseRefusal.noRelease, .offline, .badAnswer, .checksumMismatch] {
            web.release = .failure(refusal)
            await expectEqual(host.latestRelease(repo), .failure(refusal))
        }
        #expect(cli.calls.isEmpty)
        expectEqual(login.asked, 0)
    }

    // R14: every call goes to gh in the same order once HTTPS can't see the repo, the repo's id
    // among them.
    @Test func aPrivateRepoGoesThroughGh() async throws {
        let repo = try #require(demoRepo)
        let info = try release()
        let web = refusingWeb(.notFoundSignIn)
        let cli = FakeCodeHost()
        cli.release = .success(info)
        cli.answer(commit: .success(commitSha), for: "v1.2.0")
        cli.answer(download: .success(codeBytes), for: codeAsset.id)
        cli.answer(repoID: .success(1_296_269))
        let host = releases(web: web, cli: cli, login: Login(.signedIn))
        await expectEqual(host.latestRelease(repo), .success(info))
        await expectEqual(host.repoID(repo), .success(1_296_269))
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .success(commitSha))
        await expectEqual(host.download(codeAsset, in: repo, limit: 100), .success(codeBytes))
        let calls: [FakeCodeHost.Call] = [
            .latestRelease(repo), .repoID(repo), .commit(tag: "v1.2.0", repo: repo),
            .download(assetID: codeAsset.id, repo: repo, limit: 100),
        ]
        expectEqual(web.calls, calls)
        expectEqual(cli.calls, calls)
    }

    // RF5: signed out, or with no gh at all, the refusal says how to sign in, whatever gh said of
    // its own failure.
    @Test func aPrivateRepoWithNoGhLoginSaysHowToSignIn() async throws {
        let repo = try #require(demoRepo)
        for state in [GHLogin.signedOut, .missing] {
            let cli = refusingWeb(.offline)
            let login = Login(state)
            let host = releases(web: refusingWeb(.notFoundSignIn), cli: cli, login: login)
            await expectEqual(host.latestRelease(repo), .failure(.notFoundSignIn), "\(state)")
            await expectEqual(host.commit(of: "v1.2.0", in: repo), .failure(.notFoundSignIn))
            let download = await host.download(codeAsset, in: repo, limit: 100)
            expectEqual(download, .failure(.notFoundSignIn), "\(state)")
            #expect(cli.calls.isEmpty == (state == .missing), "\(state)")
            expectEqual(login.asked, 3, "\(state)")
        }
        // With no gh to try at all, nothing asks for a login either.
        let login = Login(.signedIn)
        let host = releases(web: refusingWeb(.notFoundSignIn), cli: nil, login: login)
        await expectEqual(host.latestRelease(repo), .failure(.notFoundSignIn))
        expectEqual(login.asked, 0)
    }

    // gh auth status ends badly when it runs out of time or one of several logins has expired,
    // while gh api still gets the release. A 404 from it says gh got through.
    @Test func ghIsTriedWhenItsStatusFails() async throws {
        let repo = try #require(demoRepo)
        let info = try release()
        let cli = FakeCodeHost()
        cli.release = .success(info)
        let host = releases(web: refusingWeb(.notFoundSignIn), cli: cli, login: Login(.signedOut))
        await expectEqual(host.latestRelease(repo), .success(info))
        cli.release = .failure(.notFoundWithGh)
        await expectEqual(host.latestRelease(repo), .failure(.notFoundWithGh))
    }

    // RF5: signed in, and gh gets a 404 as well.
    @Test func ghCantSeeItEither() async throws {
        let repo = try #require(demoRepo)
        let cli = refusingWeb(.notFoundWithGh)
        let host = releases(web: refusingWeb(.notFoundSignIn), cli: cli, login: Login(.signedIn))
        await expectEqual(host.latestRelease(repo), .failure(.notFoundWithGh))
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .failure(.notFoundWithGh))
        await expectEqual(host.download(codeAsset, in: repo, limit: 100), .failure(.notFoundWithGh))
    }

    // A rate limit on HTTPS goes to gh when signed in, which has a limit of its own, and stays a
    // rate limit when not.
    @Test func aRateLimitTriesGhWhenSignedIn() async throws {
        let repo = try #require(demoRepo)
        let info = try release()
        let cli = FakeCodeHost()
        cli.release = .success(info)
        let signedIn = releases(web: refusingWeb(.rateLimited), cli: cli, login: Login(.signedIn))
        await expectEqual(signedIn.latestRelease(repo), .success(info))
        expectEqual(cli.calls, [.latestRelease(repo)])
        let otherCLI = refusingWeb(.offline)
        let signedOut = releases(
            web: refusingWeb(.rateLimited), cli: otherCLI, login: Login(.signedOut))
        await expectEqual(signedOut.latestRelease(repo), .failure(.rateLimited))
    }
}
