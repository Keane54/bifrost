import Foundation
import Synchronization

// One GET or HEAD request with the rules that every network read of Bifrost follows. Each request
// has its own ephemeral URLSession with no cookies, no cache and no stored credentials, a time
// limit for the whole request, and a delegate that refuses each redirect, so a header never goes
// to another address. The read of the body stops one byte over the cap, so a large answer never
// fills the memory. The helper logs nothing and keeps no error text, because an error text can
// hold request data. The app uses the ephemeral configuration. A test adds its stub protocol.
package struct GuardedGet: Sendable {
    // The answer: the status, and the body of at most maxBytes + 1 bytes. body is nil when the
    // read of the body failed after the response came, so the status stays for the caller.
    // tooLarge is true when the answer has more than maxBytes bytes, by its declared length or by
    // the read. A declared length over the cap gives an empty body.
    package struct Answer: Sendable, Equatable {
        package var status: Int
        package var body: Data?
        package var tooLarge: Bool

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

    // nil when no response came: a fetch error, or the time limit before the response.
    package func get(
        _ url: URL, headers: [String: String], timeout: Duration, maxBytes: Int
    ) async -> Answer? {
        let reader = BodyReader(maxBytes: maxBytes)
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
    // One HEAD request with no extra header. The answer comes with the headers of the response,
    // and the body is never read. A redirect is refused, so its status is the answer.
    package func head(_ url: URL, timeout: Duration) async -> HeadAnswer {
        let session = makeSession(timeout: timeout, delegate: RedirectRefusal())
        defer { session.invalidateAndCancel() }
        let request = Self.request(url, method: "HEAD", headers: [:], timeout: timeout)
        do {
            let (_, response) = try await session.bytes(for: request)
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
    // the whole request, and a delegate that refuses each redirect.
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
private final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// Takes the answer of one GET as it comes, up to one byte over the cap, and refuses each redirect.
// The body used to come through bytes(for:), but that keeps the task suspended at the response
// until the caller asks for the bytes, while the time limit keeps running. So a caller that got
// its turn late, as on a busy CI runner, lost a body the server had already sent. Here the task
// ends at the last byte, however late the caller is.
private final class BodyReader: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var status: Int?
        var body = Data()
        var caller: CheckedContinuation<GuardedGet.Answer?, Never>?
        // Set once the task has ended, so a caller that comes after the end still gets it.
        var answer: GuardedGet.Answer??
    }

    private let maxBytes: Int
    private let state = Mutex(State())

    // The cap is clamped, so a negative cap acts as 0 and maxBytes + 1 can't overflow.
    init(maxBytes: Int) { self.maxBytes = min(max(maxBytes, 0), Int.max - 1) }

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
        if http.expectedContentLength > maxBytes {
            finish(GuardedGet.Answer(status: http.statusCode, body: Data(), tooLarge: true))
            return completionHandler(.cancel)
        }
        state.withLock { $0.status = http.statusCode }
        completionHandler(.allow)
    }

    // The body stops at the first byte over the cap, so a large answer never fills the memory.
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let full = state.withLock { s -> GuardedGet.Answer? in
            s.body.append(data.prefix(maxBytes + 1 - s.body.count))
            guard s.body.count > maxBytes, let status = s.status else { return nil }
            return GuardedGet.Answer(status: status, body: s.body, tooLarge: true)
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
                GuardedGet.Answer(status: $0, body: error == nil ? s.body : nil, tooLarge: false)
            }
        }
        finish(answer)
    }

    // The same refusal as RedirectRefusal, in the completion handler form for the same reason.
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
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
