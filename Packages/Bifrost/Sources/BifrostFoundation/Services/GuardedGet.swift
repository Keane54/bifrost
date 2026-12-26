import Foundation
import Synchronization

// Which redirects a GET follows. refuse ends the request at the first one. within follows a
// redirect only over HTTPS to one of the hosts, on the standard port, and at most hops of them in
// a row, so a download can reach a file host without the request going anywhere else. Any other
// redirect ends the request with the redirect as its answer. The hosts are in lower case.
package enum RedirectRule: Sendable, Equatable {
    case refuse
    case within(hosts: Set<String>, hops: Int)
}

// One GET, HEAD or form POST with the rules that every network call of Bifrost follows. Each
// request has its own ephemeral URLSession with no cookies, no cache and no stored credentials, a
// time limit for the whole request, and a delegate that refuses each redirect unless the caller
// lists where one may go, so a header never goes to an address nobody chose. The read of the body
// stops one byte over the cap, so a large answer never fills the memory. The helper logs nothing
// and keeps no error text, because an error text can hold request data. The app uses the
// ephemeral configuration. A test adds its stub protocol.
package struct GuardedGet: Sendable {
    // The answer: the status, and the body of at most maxBytes + 1 bytes. body is nil when the
    // read of the body failed after the response came, so the status stays for the caller.
    // tooLarge is true when the answer has more than maxBytes bytes, by its declared length or by
    // the read. A declared length over the cap gives an empty body. retryAfter is the answer's
    // Retry-After, when it's a whole number of seconds from 0 to 86,400, which is how a server
    // that's rate limiting says how long to wait.
    package struct Answer: Sendable, Equatable {
        package var status: Int
        package var body: Data?
        package var tooLarge: Bool
        package var retryAfter: Duration? = nil

        package var isSuccess: Bool { (200..<300).contains(status) }
    }

    // The end of one HEAD request.
    package enum HeadAnswer: Sendable, Equatable {
        // The server answered with this status. Each status counts, also a redirect status.
        case status(Int)
        // No answer came before the time limit.
        case timedOut
        // The request failed before an answer: for example a DNS error, a refused connection or
        // no network.
        case failed
    }

    private let makeConfiguration: @Sendable () -> URLSessionConfiguration

    package init(
        configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
    ) {
        makeConfiguration = configuration
    }

    // nil when no response came: a fetch error, or the time limit before the response. The time
    // limit holds for the whole request, every redirect it follows included.
    package func get(
        _ url: URL, headers: [String: String], timeout: Duration, maxBytes: Int,
        redirects: RedirectRule = .refuse
    ) async -> Answer? {
        let reader = BodyReader(maxBytes: maxBytes, redirects: redirects)
        let session = makeSession(timeout: timeout, delegate: reader)
        // The invalidation also releases the delegate.
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(
            with: Self.request(url, method: "GET", headers: headers, timeout: timeout))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reader.start(task, answer: $0) }
        } onCancel: {
            task.cancel()
        }
    }
}

extension GuardedGet {
    // One POST of a form, as application/x-www-form-urlencoded with every value percent-encoded
    // (FormText), under the same rules as a GET. A redirect is always refused, as a redirected
    // POST could take the form, and whatever secret is in it, somewhere nobody chose.
    package func post(
        _ url: URL, form: [(String, String)], headers: [String: String], timeout: Duration,
        maxBytes: Int
    ) async -> Answer? {
        let reader = BodyReader(maxBytes: maxBytes, redirects: .refuse)
        let session = makeSession(timeout: timeout, delegate: reader)
        defer { session.invalidateAndCancel() }
        var request = Self.request(url, method: "POST", headers: headers, timeout: timeout)
        request.setValue(
            "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(FormText.encode(form).utf8)
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reader.start(task, answer: $0) }
        } onCancel: {
            task.cancel()
        }
    }

    // A Retry-After of whole seconds from 0 to 86,400. The date form, and anything else, gives
    // nil.
    static func retryAfter(_ value: String?) -> Duration? {
        guard let value, value.wholeMatch(of: /[0-9]{1,5}/) != nil, let seconds = Int(value),
            seconds <= 86_400
        else { return nil }
        return .seconds(seconds)
    }

    // One HEAD request with no extra header. A HEAD answer has no body, so it's done with the
    // headers of the response. A redirect is refused, so its status is the answer.
    package func head(_ url: URL, timeout: Duration) async -> HeadAnswer {
        await head(url, timeout: timeout, delegate: RedirectRefusal())
    }

    // The same with the delegate given, so a test can see that it goes with the request. This
    // can't use bytes(for:), as a body that nobody reads to its end keeps the session, its
    // connection and its delegate for good, also after the invalidation.
    func head(_ url: URL, timeout: Duration, delegate: RedirectRefusal) async -> HeadAnswer {
        let session = makeSession(timeout: timeout, delegate: delegate)
        defer { session.invalidateAndCancel() }
        let request = Self.request(url, method: "HEAD", headers: [:], timeout: timeout)
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed }
            return .status(http.statusCode)
        } catch let error as URLError where error.code == .timedOut {
            return .timedOut
        } catch {
            // The error text can hold request data, so it goes nowhere.
            return .failed
        }
    }

    // A session of one request: no cookies, no cache, no stored credentials, the time limit for
    // the whole request, and a delegate that follows redirects only as its rule allows.
    private func makeSession(timeout: Duration, delegate: any URLSessionDelegate) -> URLSession {
        let seconds = timeout / .seconds(1)
        let configuration = makeConfiguration()
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    // The request: the method, the headers and the user agent of Bifrost, and no cookie.
    private static func request(
        _ url: URL, method: String, headers: [String: String], timeout: Duration
    ) -> URLRequest {
        var request = URLRequest(
            url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeout / .seconds(1))
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("Bifrost", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }
}

// Refuses each redirect. The request then ends with the redirect answer, which is no success. The
// method has the completion handler form: the Swift 6.3 compiler crashes on the async form of
// this delegate method.
final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// Takes the answer of one GET as it comes, up to one byte over the cap, and follows a redirect
// only as its rule allows.
//
// The body used to come through bytes(for:), but that keeps the task suspended at the response
// until the caller asks for the bytes, while the time limit keeps running. So a caller that got
// its turn late, as on a busy CI runner, lost a body the server had already sent. Here the task
// ends at the last byte, however late the caller is.
private final class BodyReader: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var status: Int?
        var retryAfter: Duration?
        var body = Data()
        var caller: CheckedContinuation<GuardedGet.Answer?, Never>?
        // Set once the task has ended, so a caller that comes after the end still gets it.
        var answer: GuardedGet.Answer??
        // The redirects followed so far.
        var hops = 0
    }

    private let maxBytes: Int
    private let redirects: RedirectRule
    private let state = Mutex(State())

    // The cap is clamped, so a negative cap acts as 0 and maxBytes + 1 can't overflow.
    init(maxBytes: Int, redirects: RedirectRule) {
        self.maxBytes = min(max(maxBytes, 0), Int.max - 1)
        self.redirects = redirects
    }

    // Starts the task, or answers at once when it already ended (a cancel before the start).
    func start(
        _ task: URLSessionTask, answer caller: CheckedContinuation<GuardedGet.Answer?, Never>
    ) {
        let answer = state.withLock { s in
            if s.answer == nil { s.caller = caller }
            return s.answer
        }
        if let answer { caller.resume(returning: answer) } else { task.resume() }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finish(nil)
            return completionHandler(.cancel)
        }
        let retryAfter = GuardedGet.retryAfter(http.value(forHTTPHeaderField: "Retry-After"))
        if http.expectedContentLength > maxBytes {
            finish(
                GuardedGet.Answer(
                    status: http.statusCode, body: Data(), tooLarge: true, retryAfter: retryAfter))
            return completionHandler(.cancel)
        }
        state.withLock { s in
            s.status = http.statusCode
            s.retryAfter = retryAfter
        }
        completionHandler(.allow)
    }

    // The body stops at the first byte over the cap, so a large answer never fills the memory.
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let full = state.withLock { s -> GuardedGet.Answer? in
            s.body.append(data.prefix(maxBytes + 1 - s.body.count))
            guard s.body.count > maxBytes, let status = s.status else { return nil }
            return GuardedGet.Answer(
                status: status, body: s.body, tooLarge: true, retryAfter: s.retryAfter)
        }
        guard let full else { return }
        finish(full)
        dataTask.cancel()
    }

    // An error after the response gives no body, so the caller keeps the status. The error text
    // can hold request data, so it goes nowhere.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        let answer = state.withLock { s in
            s.status.map {
                GuardedGet.Answer(
                    status: $0, body: error == nil ? s.body : nil, tooLarge: false,
                    retryAfter: s.retryAfter)
            }
        }
        finish(answer)
    }

    // Follows the redirect when the rule allows it and refuses it otherwise, so the request ends
    // with the redirect as its answer. The completion handler form is there for the same reason
    // as in RedirectRefusal.
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let follows = state.withLock { s in
            guard case .within(let hosts, let hops) = redirects, s.hops < hops,
                let url = request.url, Self.isAllowed(url, hosts: hosts)
            else { return false }
            s.hops += 1
            return true
        }
        completionHandler(follows ? request : nil)
    }

    // HTTPS to one of the hosts on the standard port. A port of its own makes it another server,
    // even on a host that's listed.
    private static func isAllowed(_ url: URL, hosts: Set<String>) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else {
            return false
        }
        return hosts.contains(host) && (url.port == nil || url.port == 443)
    }

    // Gives the answer to the caller once. The first end counts, so the cancel after a full or
    // too large answer changes nothing.
    private func finish(_ answer: GuardedGet.Answer?) {
        let caller = state.withLock { s -> CheckedContinuation<GuardedGet.Answer?, Never>? in
            guard s.answer == nil else { return nil }
            s.answer = .some(answer)
            defer { s.caller = nil }
            return s.caller
        }
        caller?.resume(returning: answer)
    }
}
