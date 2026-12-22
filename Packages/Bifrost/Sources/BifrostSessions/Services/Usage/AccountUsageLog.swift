import BifrostFoundation
import OSLog

// The reason of a poll of the account usage that gave no new values. It is also the event for the
// log. SECURITY: no event holds a text. Each event is a fixed reason, with an HTTP status at most,
// so no log line can hold the token or the answer.
package enum AccountUsageEvent: Sendable, Hashable {
    // The Keychain has no Claude Code login.
    case noLogin
    // The Keychain read gave no token: a failed read, an expired token or another shape.
    case noToken
    // The user refused the Keychain read. The poller reads nothing more until its next start.
    case denied
    // Nobody answered the question of macOS about the Keychain read. The poller stops as after a
    // refusal, so the question doesn't keep coming back.
    case unanswered
    // 401 or 403: the login has expired. Claude Code refreshes the token itself.
    case loginRefused(status: Int)
    // 429: the poller waits 15 minutes.
    case rateLimited
    // Another status that is not 2xx, also a redirect that the fetcher refused.
    case badStatus(Int)
    // The request got no answer: no network, a timeout or a refused connection.
    case fetchFailed
    // The read of the body failed.
    case readFailed
    // The body is over the limit, is not JSON, or has no good window.
    case badAnswer
    // The poll did not end within its deadline.
    case pastDeadline

    // The result of the poll for the health log.
    package var result: PollResult {
        switch self {
        case .noLogin, .noToken, .denied, .unanswered, .loginRefused, .rateLimited: .noData
        case .badStatus, .fetchFailed, .readFailed, .badAnswer, .pastDeadline: .failed
        }
    }

    // True when the poll clears the values, so the session values show at once. The other reasons
    // keep the old values. After a no to the Keychain question, Bifrost doesn't go on showing what
    // it read before. No answer isn't a no.
    package var clearsValues: Bool {
        switch self {
        case .denied, .loginRefused, .badAnswer: true
        case .noLogin, .noToken, .unanswered, .rateLimited, .badStatus, .fetchFailed,
            .readFailed, .pastDeadline:
            false
        }
    }

    // What the user can do about it, or nil when only the next poll can help.
    package var problem: AccountUsageProblem? {
        switch self {
        case .noLogin: .noLogin
        case .denied, .unanswered: .notAllowed
        case .noToken, .loginRefused, .rateLimited, .badStatus, .fetchFailed, .readFailed,
            .badAnswer, .pastDeadline:
            nil
        }
    }

    // The line of the log, in fixed words and numbers only.
    package var message: String {
        switch self {
        case .noLogin: "Account usage: no Claude Code login, so no request."
        case .noToken: "Account usage: no token, so no request."
        case .denied:
            "Account usage: the Keychain read was refused. The next read is after a restart, or "
                + "when the setting is turned on again."
        case .unanswered:
            "Account usage: nobody answered the Keychain question. The next read is after a "
                + "restart, or when the setting is turned on again."
        case .loginRefused(let status):
            "Account usage: the login has expired (status \(status)). The next poll tries again."
        case .rateLimited: "Account usage: rate limited (status 429). The next poll is in 15 min."
        case .badStatus(let status): "Account usage: the request failed with status \(status)."
        case .fetchFailed: "Account usage: the request failed with no answer."
        case .readFailed: "Account usage: the read of the answer failed."
        case .badAnswer: "Account usage: the answer is not usable."
        case .pastDeadline: "Account usage: the poll did not end within its deadline."
        }
    }
}

// Where the poller sends its events. The app uses SystemAccountUsageLog. A test records the
// events.
package protocol AccountUsageLog: Sendable {
    func record(_ event: AccountUsageEvent)
}

// The log of the account usage in the unified log of macOS.
package struct SystemAccountUsageLog: AccountUsageLog {
    private static let logger = Logger(bifrost: "usage")

    package init() {}

    package func record(_ event: AccountUsageEvent) {
        let log = Self.logger
        switch event {
        // No login is a normal state, so it does not show in the default log.
        case .noLogin, .noToken:
            log.info("\(event.message, privacy: .public)")
        case .denied, .unanswered, .loginRefused, .rateLimited:
            log.notice("\(event.message, privacy: .public)")
        case .badStatus, .fetchFailed, .readFailed, .badAnswer, .pastDeadline:
            log.error("\(event.message, privacy: .public)")
        }
    }
}
