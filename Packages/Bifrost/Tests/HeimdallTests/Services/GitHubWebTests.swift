// GitHub's releases over HTTPS. Safety: each session of these tests has the stub below as its
// first protocol, so no request reaches the network, and the sandbox of the tests refuses each
// outbound connection.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

private let api = "https://api.github.com/repos/example-owner/demo-module"
private let fileURL = "https://release-assets.githubusercontent.com/demo/module.js"
private let tagSha = String(repeating: "abcdef0123", count: 4)
private let commitSha = String(repeating: "0123456789", count: 4)

private enum StubAnswer: Sendable {
    case answer(status: Int, body: Data)
    // A 302 to the URL.
    case redirect(to: String)
    // The request fails before an answer.
    case failure
}

private struct SeenRequest: Sendable {
    var url: String
    var headers: [String: String]
    // The request's time limit in seconds, which GuardedGet gives the session too.
    var timeout: TimeInterval
}

// The stub of the URL loading system, answering by URL. A URL with no answer gets a 418, so a
// request the test didn't expect can't pass for a good one. The state is shared, so the suite runs
// its tests one at a time.
private final class StubProtocol: URLProtocol {
    private struct State {
        var answers: [String: StubAnswer] = [:]
        var seen: [SeenRequest] = []
    }

    private static let state = Mutex(State())

    static func reset(_ answers: [String: StubAnswer]) {
        state.withLock { $0 = State(answers: answers) }
    }
    static var seen: [SeenRequest] { state.withLock { $0.seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let seen = SeenRequest(
            url: url.absoluteString, headers: request.allHTTPHeaderFields ?? [:],
            timeout: request.timeoutInterval)
        let answer = Self.state.withLock { s in
            s.seen.append(seen)
            return s.answers[url.absoluteString]
        }
        switch answer ?? .answer(status: 418, body: Data()) {
        case .answer(let status, let body):
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])
            else { return }
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: body)
            client.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            guard let targetURL = URL(string: target),
                let response = HTTPURLResponse(
                    url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target])
            else { return }
            client.urlProtocol(
                self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: response)
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
        case .failure:
            client.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }

    override func stopLoading() {}
}

private func stubbed() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return configuration
}

private func web(_ answers: [String: StubAnswer]) -> GitHubWeb {
    StubProtocol.reset(answers)
    return GitHubWeb(get: GuardedGet(configuration: stubbed), limits: .standard)
}

private func json(_ text: String, status: Int = 200) -> StubAnswer {
    .answer(status: status, body: Data(text.utf8))
}

private let demoRepo = GitHubRepo.parse("example-owner/demo-module")

private let manifestBytes = Data(#"{"id":"demo"}"#.utf8)
private let codeBytes = Data("export default {}\n".utf8)

private let manifestAsset = ReleaseAsset(
    id: 11, name: "bifrost-module.json", size: manifestBytes.count,
    sha256: ModuleCode.sha256(of: manifestBytes))
private let codeAsset = ReleaseAsset(
    id: 12, name: "module.js", size: codeBytes.count, sha256: ModuleCode.sha256(of: codeBytes))

private let releaseJSON = """
    {"tag_name":"v1.2.0","body":"Notes","assets":[
    {"id":11,"name":"bifrost-module.json","size":\(manifestBytes.count),
     "digest":"sha256:\(manifestAsset.sha256)"},
    {"id":12,"name":"module.js","size":\(codeBytes.count),"digest":"sha256:\(codeAsset.sha256)"}]}
    """

private func target(_ type: String, _ sha: String) -> StubAnswer {
    json(#"{"ref":"refs/tags/v1.2.0","object":{"type":"\#(type)","sha":"\#(sha)"}}"#)
}

@Suite("GitHub web", .serialized, .testTimeLimit)
struct GitHubWebTests {
    @Test func theLatestReleaseIsReadFromTheAPI() async throws {
        let repo = try #require(demoRepo)
        let host = web(["\(api)/releases/latest": json(releaseJSON)])
        let release = try await host.latestRelease(repo).get()
        let version = try #require(ModuleVersion.fromTag("v1.2.0"))
        expectEqual(
            release,
            ReleaseInfo(
                tag: "v1.2.0", version: version, notes: "Notes", manifest: manifestAsset,
                code: codeAsset))
        let seen = try #require(StubProtocol.seen.first)
        expectEqual(StubProtocol.seen.count, 1)
        expectEqual(seen.url, "\(api)/releases/latest")
        expectEqual(seen.headers["Accept"], "application/vnd.github+json")
        expectEqual(seen.headers["X-GitHub-Api-Version"], "2022-11-28")
        #expect(seen.headers["Authorization"] == nil)
        #expect(seen.headers["Cookie"] == nil)
    }

    // M4: the repo's numeric id comes from the repo's own answer, read as JSON with no token, and
    // an answer that doesn't give one is a bad answer. A 404 says signing in to gh might help, as
    // for a release, and a renamed repo's redirect isn't followed.
    @Test func repoIDReadsTheNumericID() async throws {
        let repo = try #require(demoRepo)
        let answer = json(#"{"id":1296269,"name":"demo-module","owner":{"id":42}}"#)
        await expectEqual(web([api: answer]).repoID(repo), .success(1_296_269))
        let seen = try #require(StubProtocol.seen.first)
        expectEqual(StubProtocol.seen.map(\.url), [api])
        expectEqual(seen.headers["Accept"], "application/vnd.github+json")
        expectEqual(seen.headers["X-GitHub-Api-Version"], "2022-11-28")
        #expect(seen.headers["Authorization"] == nil && seen.headers["Cookie"] == nil)

        let renamed = "https://api.github.com/repositories/1296269"
        let rows: [(String, StubAnswer, ReleaseRefusal)] = [
            ("no id", json(#"{"name":"demo-module"}"#), .badAnswer),
            ("an id in words", json(#"{"id":"1296269"}"#), .badAnswer),
            ("a 404", json("{}", status: 404), .notFoundSignIn),
            ("a rate limit", json("{}", status: 403), .rateLimited),
            ("no answer", .failure, .offline),
            ("a redirect", .redirect(to: renamed), .badAnswer),
        ]
        for (label, stub, refusal) in rows {
            let host = web([api: stub, renamed: answer])
            await expectEqual(host.repoID(repo), .failure(refusal), "\(label)")
            expectEqual(StubProtocol.seen.map(\.url), [api], "\(label)")
        }
    }

    // A 404 for the release, but the repo's there: it just hasn't released anything.
    @Test func a404WithARepoIsNoRelease() async throws {
        let repo = try #require(demoRepo)
        let host = web(["\(api)/releases/latest": json("{}", status: 404), api: json("{}")])
        await expectEqual(host.latestRelease(repo), .failure(.noRelease))
        expectEqual(StubProtocol.seen.map(\.url), ["\(api)/releases/latest", api])
    }

    // The repo's a 404 as well, so it's private or missing, and signing in to gh might help.
    @Test func a404WithNoRepoIsNotFound() async throws {
        let repo = try #require(demoRepo)
        let host = web([
            "\(api)/releases/latest": json("{}", status: 404), api: json("{}", status: 404),
        ])
        await expectEqual(host.latestRelease(repo), .failure(.notFoundSignIn))
    }

    // R14: a missing tag or file means the same as a missing repo, so gh gets its turn for those
    // too.
    @Test func a404OnATagOrAFileIsNotFound() async throws {
        let repo = try #require(demoRepo)
        let host = web([
            "\(api)/git/ref/tags/v1.2.0": json("{}", status: 404),
            "\(api)/releases/assets/12": json("{}", status: 404),
        ])
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .failure(.notFoundSignIn))
        await expectEqual(host.download(codeAsset, in: repo, limit: 100), .failure(.notFoundSignIn))
    }

    @Test func a403Or429IsRateLimited() async throws {
        let repo = try #require(demoRepo)
        for status in [403, 429] {
            let host = web(["\(api)/releases/latest": json("{}", status: status)])
            await expectEqual(host.latestRelease(repo), .failure(.rateLimited), "\(status)")
        }
    }

    @Test func noAnswerIsOffline() async throws {
        let repo = try #require(demoRepo)
        let host = web(["\(api)/releases/latest": .failure])
        await expectEqual(host.latestRelease(repo), .failure(.offline))
    }

    // An annotated tag's ref points at the tag object, which points at the commit.
    @Test func aTagPeelsToItsCommit() async throws {
        let repo = try #require(demoRepo)
        let host = web([
            "\(api)/git/ref/tags/v1.2.0": target("tag", tagSha),
            "\(api)/git/tags/\(tagSha)": target("commit", commitSha),
        ])
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .success(commitSha))
        expectEqual(
            StubProtocol.seen.map(\.url),
            [
                "\(api)/git/ref/tags/v1.2.0", "\(api)/git/tags/\(tagSha)",
            ])
    }

    // Two tag objects are followed and a third is refused, and a tag goes into the path as one
    // percent-encoded segment.
    @Test func aTagPeelStopsAfterTwoLevels() async throws {
        let repo = try #require(demoRepo)
        let second = String(repeating: "1234567890", count: 4)
        let third = String(repeating: "fedcba9876", count: 4)
        let host = web([
            "\(api)/git/ref/tags/a%2F..%3Fb": target("tag", tagSha),
            "\(api)/git/tags/\(tagSha)": target("tag", second),
            "\(api)/git/tags/\(second)": target("tag", third),
        ])
        await expectEqual(host.commit(of: "a/..?b", in: repo), .failure(.badAnswer))
        expectEqual(StubProtocol.seen.count, 3)
        expectEqual(StubProtocol.seen.last?.url, "\(api)/git/tags/\(second)")
    }

    @Test func aDownloadFollowsARedirectToGitHubsFiles() async throws {
        let repo = try #require(demoRepo)
        let host = web([
            "\(api)/releases/assets/12": .redirect(to: fileURL),
            fileURL: .answer(status: 200, body: codeBytes),
        ])
        await expectEqual(host.download(codeAsset, in: repo, limit: 100), .success(codeBytes))
        expectEqual(StubProtocol.seen.map(\.url), ["\(api)/releases/assets/12", fileURL])
        let first = try #require(StubProtocol.seen.first)
        expectEqual(first.headers["Accept"], "application/octet-stream")
        #expect(StubProtocol.seen.allSatisfy { $0.headers["Authorization"] == nil })
    }

    @Test func aRedirectElsewhereIsRefused() async throws {
        let repo = try #require(demoRepo)
        let elsewhere = "https://example.com/module.js"
        let host = web([
            "\(api)/releases/assets/12": .redirect(to: elsewhere),
            elsewhere: .answer(status: 200, body: codeBytes),
        ])
        await expectEqual(host.download(codeAsset, in: repo, limit: 100), .failure(.badAnswer))
        expectEqual(StubProtocol.seen.map(\.url), ["\(api)/releases/assets/12"])
    }

    // A JSON read never follows a redirect, so a 302 on the latest release is a bad answer and
    // its target is never asked.
    @Test func aRedirectOnAJSONReadIsRefused() async throws {
        let repo = try #require(demoRepo)
        let target = "https://release-assets.githubusercontent.com/demo/release.json"
        let host = web([
            "\(api)/releases/latest": .redirect(to: target),
            target: json(releaseJSON),
        ])
        await expectEqual(host.latestRelease(repo), .failure(.badAnswer))
        expectEqual(StubProtocol.seen.map(\.url), ["\(api)/releases/latest"])
    }

    // The cap is on the bytes that came: the asset says it's 4 bytes, but more than the limit
    // arrives.
    @Test func aDownloadOverItsLimitStops() async throws {
        let repo = try #require(demoRepo)
        let claimed = ReleaseAsset(
            id: 12, name: "module.js", size: 4, sha256: ModuleCode.sha256(of: codeBytes))
        let host = web(["\(api)/releases/assets/12": .answer(status: 200, body: codeBytes)])
        let result = await host.download(claimed, in: repo, limit: codeBytes.count - 1)
        expectEqual(result, .failure(.tooLarge))
    }

    // 1C M6: a download gets fileTimeout, two minutes, as a big module.js on a slow link can
    // take longer than the 30 s a JSON answer gets.
    @Test func aFileReadGetsTheLongerLimit() async throws {
        let repo = try #require(demoRepo)
        expectEqual(InstallLimits.standard.fileTimeout, .seconds(120))
        let host = web(["\(api)/releases/assets/12": .answer(status: 200, body: codeBytes)])
        await expectEqual(host.download(codeAsset, in: repo, limit: 100), .success(codeBytes))
        expectEqual(StubProtocol.seen.map(\.timeout), [120])
    }

    // The latest release, a tag's ref and the repo's id are JSON, so each keeps requestTimeout.
    @Test func aJSONReadKeepsTheShortOne() async throws {
        let repo = try #require(demoRepo)
        expectEqual(InstallLimits.standard.requestTimeout, .seconds(30))
        let host = web([
            "\(api)/releases/latest": json(releaseJSON),
            "\(api)/git/ref/tags/v1.2.0": target("commit", commitSha),
            api: json(#"{"id":1296269}"#),
        ])
        try await expectEqual(host.latestRelease(repo).get().tag, "v1.2.0")
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .success(commitSha))
        await expectEqual(host.repoID(repo), .success(1_296_269))
        expectEqual(StubProtocol.seen.map(\.timeout), [30, 30, 30])
    }

    // Bytes that don't hash to the release's digest never leave the code host.
    @Test func aDownloadThatDoesntMatchItsDigestIsRefused() async throws {
        let repo = try #require(demoRepo)
        let host = web(["\(api)/releases/assets/12": .answer(status: 200, body: manifestBytes)])
        let result = await host.download(codeAsset, in: repo, limit: 100)
        expectEqual(result, .failure(.checksumMismatch))
    }
}
