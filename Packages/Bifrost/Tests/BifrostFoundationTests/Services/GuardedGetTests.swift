// The shared rules of the network reads (GuardedGet). Safety: each session of these tests has the
// stub below as its first protocol, so no request reaches the network, and the sandbox of the
// tests refuses each outbound connection.
import Foundation
import Synchronization
import Testing

@testable import BifrostFoundation

private let pageURL = URL(string: "https://example.invalid/data") ?? URL(filePath: "/")
private let otherURL = "https://example.invalid/other"
// The host a redirect may go to, in the tests of RedirectRule.
private let filesHost = "files.example.invalid"
private let fileURL = "https://\(filesHost)/file"

private enum StubAnswer: Sendable {
    case answer(status: Int, headers: [String: String], body: Data)
    case redirect(to: String)
    case failure
    // The headers and the first byte of the body, then the connection drops. The answer has a
    // content type, or the URL loading system holds the response back to guess one from the body.
    case brokenBody(status: Int)
    // The headers and then nothing more, so the read of the body waits until the time limit.
    case stalledBody(status: Int)
    // No answer at all, so the request waits until its time limit.
    case silent
}

private struct SeenRequest: Sendable {
    var url: String
    var method: String?
    var headers: [String: String]
    var timeout: TimeInterval
    var handlesCookies: Bool
    var body: Data
}

// The stub of the URL loading system. Its state is shared, so the suite runs its tests one at a
// time.
private final class StubProtocol: URLProtocol {
    private struct State {
        var answer = StubAnswer.answer(status: 200, headers: [:], body: Data())
        var seen: [SeenRequest] = []
        // Runs when a request reaches the stub, before the stub answers.
        var onStart: (@Sendable () -> Void)?
        // A chain of redirects: each URL here, the page among them, redirects to its value.
        var hops: [String: String] = [:]
    }

    private static let state = Mutex(State())

    static func reset(
        _ answer: StubAnswer, hops: [String: String] = [:],
        onStart: (@Sendable () -> Void)? = nil
    ) {
        state.withLock { $0 = State(answer: answer, onStart: onStart, hops: hops) }
    }
    static var seen: [SeenRequest] { state.withLock { $0.seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let seen = SeenRequest(
            url: url.absoluteString, method: request.httpMethod,
            headers: request.allHTTPHeaderFields ?? [:], timeout: request.timeoutInterval,
            handlesCookies: request.httpShouldHandleCookies,
            body: request.httpBody ?? Self.read(request.httpBodyStream))
        let (answer, onStart, hop) = Self.state.withLock { s in
            s.seen.append(seen)
            return (s.answer, s.onStart, s.hops[url.absoluteString])
        }
        onStart?()
        if let hop {
            redirect(from: url, to: hop, client: client)
            return
        }
        guard url == pageURL else {
            send(status: 200, headers: [:], body: Data("other".utf8), url: url, to: client)
            return
        }
        switch answer {
        case .answer(let status, let headers, let body):
            send(status: status, headers: headers, body: body, url: url, to: client)
        case .redirect(let target):
            redirect(from: url, to: target, client: client)
        case .failure:
            client.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .brokenBody(let status):
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"])
            else { return }
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data("{".utf8))
            client.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        case .stalledBody(let status):
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"])
            else { return }
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        case .silent:
            break
        }
    }

    override func stopLoading() {}

    // The loading system hands a stub a POST's body as a stream.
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

    // A 302 to the target. When the session refuses it, the 302 is the answer.
    private func redirect(from url: URL, to target: String, client: any URLProtocolClient) {
        guard let targetURL = URL(string: target),
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": target])
        else { return }
        client.urlProtocol(
            self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: response)
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocolDidFinishLoading(self)
    }

    private func send(
        status: Int, headers: [String: String], body: Data, url: URL,
        to client: any URLProtocolClient
    ) {
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: body)
        client.urlProtocolDidFinishLoading(self)
    }
}

private func stubbed() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return configuration
}

private let cap = 1000

private func get(
    _ answer: StubAnswer, headers: [String: String] = [:], timeout: Duration = .seconds(5),
    onStart: (@Sendable () -> Void)? = nil
) async -> GuardedGet.Answer? {
    StubProtocol.reset(answer, onStart: onStart)
    return await GuardedGet(configuration: stubbed).get(
        pageURL, headers: headers, timeout: timeout, maxBytes: cap)
}

// A GET whose redirects may go to the files host, three hops at most.
private func follow(_ hops: [String: String]) async -> GuardedGet.Answer? {
    StubProtocol.reset(.answer(status: 200, headers: [:], body: Data()), hops: hops)
    return await GuardedGet(configuration: stubbed).get(
        pageURL, headers: [:], timeout: .seconds(5), maxBytes: cap,
        redirects: .within(hosts: [filesHost], hops: 3))
}

// An actor on a queue that a test can hold, so the code after the answer of GuardedGet, which
// runs on the actor of its caller, can be made to start late on purpose.
private let readerQueue = DispatchSerialQueue(label: "guarded-get-tests.reader")

private actor LateReader {
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        readerQueue.asUnownedSerialExecutor()
    }

    func get(timeout: Duration) async -> GuardedGet.Answer? {
        await GuardedGet(configuration: stubbed).get(
            pageURL, headers: [:], timeout: timeout, maxBytes: cap)
    }
}

@Suite("guarded get", .serialized)
struct GuardedGetTests {
    @Test func aGoodAnswerComesBackWithItsStatus() async {
        let body = Data("{}".utf8)
        let answer = await get(.answer(status: 200, headers: [:], body: body))
        #expect(answer == GuardedGet.Answer(status: 200, body: body, tooLarge: false))
        #expect(answer?.isSuccess == true)
    }

    // The server sends the whole answer at once, but the caller only gets its turn after the time
    // limit, as on a busy CI runner where a task can wait seconds for a thread. The answer still
    // comes back whole, because the limit is there for a slow server, not for a late caller.
    @Test func aWholeAnswerComesBackWhenTheCallerIsLate() async {
        let body = Data("{}".utf8)
        StubProtocol.reset(.answer(status: 200, headers: [:], body: body)) {
            // Holds the queue of the caller before the answer goes out, and frees it a second
            // after the limit. The limit leaves the stub plenty of time to send the answer on a
            // busy runner, so only a lost body can fail the test.
            readerQueue.suspend()
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(3)) {
                readerQueue.resume()
            }
        }
        let answer = await LateReader().get(timeout: .seconds(2))
        #expect(answer == GuardedGet.Answer(status: 200, body: body, tooLarge: false))
    }

    @Test func aStatusThatIsNot2xxComesBackAsNoSuccess() async {
        let answer = await get(.answer(status: 404, headers: [:], body: Data("x".utf8)))
        #expect(answer?.status == 404)
        #expect(answer?.isSuccess == false)
    }

    @Test func aRedirectIsRefused() async {
        let answer = await get(.redirect(to: otherURL))
        #expect(answer?.isSuccess != true)
        // The helper never asks the second URL.
        #expect(StubProtocol.seen.map(\.url) == [pageURL.absoluteString])
    }

    // A redirect over HTTPS to a listed host is followed, and the answer is the one from there.
    @Test func redirectsWithinTheHostsAreFollowed() async {
        let answer = await follow([pageURL.absoluteString: fileURL])
        #expect(answer == GuardedGet.Answer(status: 200, body: Data("other".utf8), tooLarge: false))
        #expect(StubProtocol.seen.map(\.url) == [pageURL.absoluteString, fileURL])
    }

    // Plain HTTP, a host that isn't listed and a listed host on a port of its own each end the
    // request with the redirect as its answer, and the second address is never asked.
    @Test func anHTTPRedirectOrAnotherHostIsRefused() async {
        let targets = [
            "http://\(filesHost)/file", "https://elsewhere.invalid/file",
            "https://\(filesHost):8443/file",
        ]
        for target in targets {
            let answer = await follow([pageURL.absoluteString: target])
            #expect(answer?.status == 302, "\(target)")
            #expect(StubProtocol.seen.map(\.url) == [pageURL.absoluteString], "\(target)")
        }
    }

    // Three hops are allowed, so the fourth redirect is the answer and its target isn't asked.
    @Test func hopsAreCapped() async {
        let chain = (1...4).map { "https://\(filesHost)/\($0)" }
        var hops = [pageURL.absoluteString: chain[0]]
        for (from, to) in zip(chain, chain.dropFirst()) { hops[from] = to }
        let answer = await follow(hops)
        #expect(answer?.status == 302)
        #expect(StubProtocol.seen.map(\.url) == [pageURL.absoluteString] + chain.prefix(3))
    }

    @Test func aFetchErrorIsNoAnswer() async {
        #expect(await get(.failure) == nil)
    }

    @Test func aServerThatNeverAnswersGivesNoAnswerAtTheLimit() async {
        #expect(await get(.silent, timeout: .milliseconds(200)) == nil)
    }

    // A cancel ends the request at once, long before its limit.
    @Test func aCancelledGetGivesNoAnswerAtOnce() async {
        let (started, reached) = AsyncStream<Void>.makeStream()
        let clock = ContinuousClock()
        let begin = clock.now
        let fetch = Task {
            await get(.silent, timeout: .seconds(60)) { reached.yield() }
        }
        for await _ in started { break }
        fetch.cancel()
        #expect(await fetch.value == nil)
        #expect(clock.now - begin < .seconds(30))
    }

    // Headers and then no body: the limit ends the read, and the caller keeps the status.
    @Test func aBodyThatStallsGivesTheStatusAndNoBodyAtTheLimit() async {
        let answer = await get(.stalledBody(status: 200), timeout: .seconds(2))
        #expect(answer == GuardedGet.Answer(status: 200, body: nil, tooLarge: false))
    }

    // A failed read of the body gives no body, so the caller keeps the status it already has.
    @Test func aFailedReadOfTheBodyGivesNoBody() async {
        let answer = await get(.brokenBody(status: 200))
        #expect(answer == GuardedGet.Answer(status: 200, body: nil, tooLarge: false))
    }

    @Test func theBodyIsReadUpToOneByteOverTheCap() async {
        let atCap = Data(repeating: UInt8(ascii: "a"), count: cap)
        let first = await get(.answer(status: 200, headers: [:], body: atCap))
        #expect(first?.body?.count == cap)
        #expect(first?.tooLarge == false)
        let over = Data(repeating: UInt8(ascii: "a"), count: cap * 3)
        let second = await get(.answer(status: 200, headers: [:], body: over))
        #expect(second?.body?.count == cap + 1)
        #expect(second?.tooLarge == true)
    }

    @Test func aLengthOverTheCapInTheHeaderStopsTheRead() async {
        let header = ["Content-Length": "\(cap + 1)"]
        let answer = await get(.answer(status: 200, headers: header, body: Data("{}".utf8)))
        #expect(answer?.tooLarge == true)
        #expect(answer?.body?.isEmpty == true)
    }

    // The configuration of the test has one cookie store that accepts each cookie and holds a
    // cookie of the host. A stub protocol gets no cookie from a store, so the test checks that the
    // helper takes the store and the cookie rules out of that configuration, and that each request
    // sends no cookie, also after an answer that sets one.
    @Test func noCookieIsSentOrKept() async throws {
        let storage = HTTPCookieStorage()
        storage.cookieAcceptPolicy = .always
        let cookie = try #require(
            HTTPCookie(properties: [
                .domain: "example.invalid", .path: "/", .name: "session",
                .value: "fake-cookie", .secure: "TRUE",
            ]))
        storage.setCookie(cookie)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        configuration.httpCookieStorage = storage
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        let headers = ["Set-Cookie": "other=fake-cookie-2; Path=/; Secure"]
        StubProtocol.reset(.answer(status: 200, headers: headers, body: Data("{}".utf8)))
        let helper = GuardedGet { configuration }
        for _ in 0..<2 {
            _ = await helper.get(pageURL, headers: [:], timeout: .seconds(5), maxBytes: cap)
        }
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(StubProtocol.seen.count == 2)
        #expect(StubProtocol.seen.allSatisfy { $0.headers["Cookie"] == nil && !$0.handlesCookies })
    }

    @Test func theTimeLimitHoldsForTheWholeRequest() async {
        let configuration = stubbed()
        StubProtocol.reset(.answer(status: 200, headers: [:], body: Data("{}".utf8)))
        _ = await GuardedGet { configuration }.get(
            pageURL, headers: [:], timeout: .seconds(7), maxBytes: cap)
        #expect(StubProtocol.seen.map(\.timeout) == [7])
        #expect(configuration.timeoutIntervalForRequest == 7)
        #expect(configuration.timeoutIntervalForResource == 7)
    }

    @Test func theRequestIsAGetWithTheHeadersAndNothingElse() async throws {
        _ = await get(
            .answer(status: 200, headers: [:], body: Data("{}".utf8)),
            headers: ["Accept": "application/json", "X-Test": "1"])
        let seen = try #require(StubProtocol.seen.first)
        #expect(seen.method == "GET")
        #expect(seen.headers["Accept"] == "application/json")
        #expect(seen.headers["X-Test"] == "1")
        #expect(seen.headers["User-Agent"] == "Bifrost")
        #expect(seen.headers["Authorization"] == nil)
        #expect(seen.headers["Cookie"] == nil)
    }

    @Test func aHeadRequestGivesTheStatusOfEachAnswer() async throws {
        StubProtocol.reset(.answer(status: 404, headers: [:], body: Data("x".utf8)))
        let answer = await GuardedGet(configuration: stubbed).head(pageURL, timeout: .seconds(5))
        #expect(answer == .status(404))
        let seen = try #require(StubProtocol.seen.first)
        #expect(seen.method == "HEAD")
        #expect(seen.headers["User-Agent"] == "Bifrost")
        #expect(seen.headers["Authorization"] == nil)
        #expect(seen.headers["Cookie"] == nil)
    }

    @Test func aHeadRequestRefusesARedirect() async {
        StubProtocol.reset(.redirect(to: otherURL))
        let answer = await GuardedGet(configuration: stubbed).head(pageURL, timeout: .seconds(5))
        #expect(answer == .status(302))
        #expect(StubProtocol.seen.map(\.url) == [pageURL.absoluteString])
    }

    // A form POST: the form is the body, percent-encoded down to the unreserved characters, with
    // its content type, the headers given and Bifrost's user agent, and the answer as a GET's.
    @Test func aPostSendsItsFormAsTheBody() async throws {
        StubProtocol.reset(.answer(status: 200, headers: [:], body: Data("{}".utf8)))
        let form = [("a", "b c+d"), ("redirect_uri", "bifrost-dev://slack-auth"), ("e", "")]
        let answer = await GuardedGet(configuration: stubbed).post(
            pageURL, form: form, headers: ["Authorization": "Bearer test"],
            timeout: .seconds(5), maxBytes: cap)
        #expect(answer == GuardedGet.Answer(status: 200, body: Data("{}".utf8), tooLarge: false))
        let seen = try #require(StubProtocol.seen.first)
        #expect(seen.method == "POST")
        #expect(seen.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(seen.headers["Authorization"] == "Bearer test")
        #expect(seen.headers["User-Agent"] == "Bifrost")
        #expect(seen.headers["Cookie"] == nil)
        #expect(
            String(decoding: seen.body, as: UTF8.self)
                == "a=b%20c%2Bd&redirect_uri=bifrost-dev%3A%2F%2Fslack-auth&e=")
        #expect(seen.url == pageURL.absoluteString)
    }

    @Test func aPostRefusesARedirect() async {
        StubProtocol.reset(.redirect(to: otherURL))
        let answer = await GuardedGet(configuration: stubbed).post(
            pageURL, form: [("a", "b")], headers: [:], timeout: .seconds(5), maxBytes: cap)
        #expect(answer?.status == 302)
        #expect(StubProtocol.seen.map(\.url) == [pageURL.absoluteString])
    }

    // A Retry-After of whole seconds from 0 to 86,400 comes back with the answer, and the date
    // form, a number over a day or none gives nil.
    @Test func retryAfterIsReadFromTheAnswer() async {
        let cases: [(String?, Duration?)] = [
            ("120", .seconds(120)), ("0", .zero), ("86400", .seconds(86_400)), ("86401", nil),
            ("Wed, 21 Oct 2026 07:28:00 GMT", nil), ("-5", nil), ("1.5", nil), (nil, nil),
        ]
        for (header, wait) in cases {
            let headers = header.map { ["Retry-After": $0] } ?? [:]
            let answer = await get(.answer(status: 429, headers: headers, body: Data()))
            #expect(answer?.status == 429)
            #expect(answer?.retryAfter == wait, "\(header ?? "none")")
        }
    }

    @Test func aHeadRequestTellsATimeoutFromAFailure() async {
        StubProtocol.reset(.failure)
        let helper = GuardedGet(configuration: stubbed)
        #expect(await helper.head(pageURL, timeout: .seconds(5)) == .failed)
        StubProtocol.reset(.silent)
        #expect(await helper.head(pageURL, timeout: .milliseconds(200)) == .timedOut)
    }
}
