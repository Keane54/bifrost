// Slack over HTTPS. Safety: each session of these tests has the stub below as its first protocol,
// so no request reaches Slack, and the sandbox of the tests refuses each outbound connection.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

private enum StubAnswer: Sendable {
    case answer(status: Int, headers: [String: String], body: Data)
    // A 302 to the URL.
    case redirect(to: String)
    // The request fails before an answer.
    case failure
}

private struct SeenRequest: Sendable {
    var url: URL
    var method: String?
    var headers: [String: String]
    var body: Data
}

// The stub of the URL loading system: every request gets the one answer, and is recorded with its
// body. The state is shared, so the suite runs its tests one at a time.
private final class StubProtocol: URLProtocol {
    private struct State {
        var answer = StubAnswer.answer(status: 200, headers: [:], body: Data())
        var seen: [SeenRequest] = []
    }

    private static let state = Mutex(State())

    static func reset(_ answer: StubAnswer) {
        state.withLock { $0 = State(answer: answer) }
    }
    static var seen: [SeenRequest] { state.withLock { $0.seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let seen = SeenRequest(
            url: url, method: request.httpMethod, headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Self.read(request.httpBodyStream))
        let answer = Self.state.withLock { s in
            s.seen.append(seen)
            return s.answer
        }
        switch answer {
        case .answer(let status, let headers, let body):
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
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

    // The loading system hands a stub the body as a stream.
    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}

private func slack(_ answer: StubAnswer) -> SlackHTTP {
    StubProtocol.reset(answer)
    return SlackHTTP(
        get: GuardedGet {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubProtocol.self]
            return configuration
        })
}

private func ok(_ body: Data = Data(#"{"ok":true}"#.utf8)) -> StubAnswer {
    .answer(status: 200, headers: ["Content-Type": "application/json"], body: body)
}

// The form of a body, as names and values in order.
private func form(_ body: Data) -> [(String, String)] {
    let text = String(decoding: body, as: UTF8.self)
    return text.split(separator: "&").map { pair in
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1].removingPercentEncoding ?? "" : ""
        return (parts[0], value)
    }
}

@Suite("Slack over HTTPS", .serialized, .testTimeLimit)
struct SlackHTTPTests {
    @Test func aReadSendsTheTokenAsABearerHeaderOnly() async throws {
        let token = SlackFixtures.access[0]
        let reply = await slack(ok()).call(
            .conversationsHistory, [("channel", "C0EXAMPLE1"), ("limit", "15")], token: token)
        expectEqual(reply, .body(Data(#"{"ok":true}"#.utf8)))
        let seen = try #require(StubProtocol.seen.first)
        expectEqual(StubProtocol.seen.count, 1)
        expectEqual(seen.url.absoluteString, "https://slack.com/api/conversations.history")
        #expect(seen.url.query == nil)
        expectEqual(seen.method, "POST")
        expectEqual(seen.headers["Authorization"], "Bearer \(token)")
        #expect(seen.headers["Cookie"] == nil)
        #expect(!String(decoding: seen.body, as: UTF8.self).contains(token))
        expectEqual(form(seen.body).map(\.0), ["channel", "limit"])
    }

    @Test func theExchangePostsAFormWithNoSecret() async throws {
        let args = [
            ("client_id", SlackApp.bifrost.clientID), ("code", "test-code-1"),
            ("code_verifier", "test-verifier"), ("redirect_uri", "bifrost-dev://slack-auth"),
        ]
        let reply = await slack(ok(SlackFixtures.grant())).call(.oauthAccess, args, token: nil)
        expectEqual(reply, .body(SlackFixtures.grant()))
        let seen = try #require(StubProtocol.seen.first)
        expectEqual(seen.url.absoluteString, "https://slack.com/api/oauth.v2.access")
        #expect(seen.headers["Authorization"] == nil)
        expectEqual(seen.headers["Content-Type"], "application/x-www-form-urlencoded")
        let sent = form(seen.body)
        expectEqual(sent.map(\.0), ["client_id", "code", "code_verifier", "redirect_uri"])
        expectEqual(sent.map(\.1), args.map(\.1))
        #expect(!String(decoding: seen.body, as: UTF8.self).contains("secret"))
    }

    @Test func a429GivesRetryAfter() async {
        let limited = StubAnswer.answer(
            status: 429, headers: ["Retry-After": "30"], body: SlackFixtures.error("ratelimited"))
        await expectEqual(
            slack(limited).call(.usersInfo, [], token: "t"), .rateLimited(.seconds(30)))
        let bare = StubAnswer.answer(status: 429, headers: [:], body: Data())
        await expectEqual(slack(bare).call(.usersInfo, [], token: "t"), .rateLimited(.seconds(60)))
    }

    @Test func aRedirectIsRefused() async {
        let reply = await slack(.redirect(to: "https://example.invalid/api/auth.test")).call(
            .authTest, [], token: SlackFixtures.access[0])
        expectEqual(reply, .failed(302))
        expectEqual(StubProtocol.seen.map(\.url.host), ["slack.com"])
    }

    @Test func noAnswerIsOfflineAndAnotherStatusFails() async {
        await expectEqual(slack(.failure).call(.authTest, [], token: "t"), .offline)
        let broken = StubAnswer.answer(status: 500, headers: [:], body: Data())
        await expectEqual(slack(broken).call(.authTest, [], token: "t"), .failed(500))
    }

    @Test func onlySlackComIsCalled() async {
        for method in SlackMethod.allCases {
            _ = await slack(ok()).call(method, [], token: "t")
            let url = StubProtocol.seen.first?.url
            expectEqual(url?.scheme, "https")
            expectEqual(url?.host, "slack.com")
            expectEqual(url?.path, "/api/\(method.rawValue)")
            #expect(url?.query == nil)
        }
    }
}
