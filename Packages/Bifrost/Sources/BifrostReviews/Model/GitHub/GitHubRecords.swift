// The Event log's records of what GitHub said no to or didn't answer (docs/behaviour/panels.md,
// "What gets a record"). The reason is in Bifrost's words, and the line of GitHub or gh is the
// detail, as it can be another one each time.
import BifrostFoundation

extension LogTask {
    // Something Bifrost does on GitHub or in its copy for one pull request.
    package static func on(_ pr: PRKey, _ doing: String) -> LogTask {
        LogTask(.github, doing, about: .pr(pr.text))
    }

    package static let refresh = LogTask(.github, "Checking GitHub")
}

extension LogRecord {
    // next: nil says what helps with this error, if anything does.
    package init(
        _ task: LogTask, _ text: String, _ error: GitHubError, severity: LogSeverity = .error,
        next: String? = nil
    ) {
        self.init(
            task, severity, fault: error.logFault, text, why: error.logWhy,
            next: next ?? error.logNext, detail: error.logLine)
    }
}

extension LogTask {
    // The read of a pull request before something is sent to it.
    static func reading(_ pr: PRKey) -> LogTask { .on(pr, "Reading the pull request") }
}

extension LogRecord {
    static func notRead(_ pr: PRKey, _ error: GitHubError) -> LogRecord {
        LogRecord(.reading(pr), "Bifrost couldn't read \(pr.text) on GitHub.", error)
    }

    // A write that failed. what is what was sent, as in "the approval". When GitHub may have it,
    // the text says so rather than that it failed.
    static func notSent(
        _ task: LogTask, _ what: String, _ pr: PRKey, _ error: GitHubError
    ) -> LogRecord {
        guard error.writeMayHaveHappened else {
            return LogRecord(task, "GitHub didn't take \(what) of \(pr.text).", error)
        }
        return LogRecord(
            task, "Bifrost can't tell whether GitHub has \(what) of \(pr.text).", error,
            next: "Look at the pull request on GitHub before you try again.")
    }
}

extension GitHubError {
    fileprivate var logFault: LogFault {
        switch self {
        case .notSent: .bifrost
        case .readOnly: .setting
        case .notInstalled, .notLoggedIn, .refused, .timedOut, .badAnswer, .unknownOutcome:
            .outside
        }
    }

    // The message with none of GitHub's own words in it.
    fileprivate var logWhy: String {
        switch self {
        case .notInstalled: "GitHub CLI (gh) isn't installed."
        case .notLoggedIn: "GitHub CLI (gh) isn't logged in."
        case .refused: Self.refused("").message
        case .unknownOutcome: Self.unknownOutcome("").message
        case .notSent, .readOnly, .timedOut, .badAnswer: message
        }
    }

    fileprivate var logNext: String? {
        switch self {
        case .notInstalled:
            "Install it with Homebrew (brew install gh), then log in with gh auth login -s "
                + "workflow."
        case .notLoggedIn: "Run gh auth login -s workflow in a terminal, then click Refresh."
        default: nil
        }
    }

    fileprivate var logLine: String? {
        switch self {
        case .refused(let line), .unknownOutcome(let line): line
        default: nil
        }
    }
}
