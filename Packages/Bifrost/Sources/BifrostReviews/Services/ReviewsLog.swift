import BifrostFoundation
import BifrostSessions
import OSLog

// What the Reviews watcher and the repo store log. Each case is one line of the log.
package enum ReviewsLogEvent: Sendable, Equatable {
    // The watcher starts to poll. interval is the wait between two polls.
    case started(interval: Duration)
    // The watcher stopped: Watch GitHub is off, or the app quits.
    case stopped
    // A poll failed. The watcher logs only a change of the failure, so a failure that lasts does
    // not fill the log.
    case pollFailed(GitHubError)
    // Reviews does not start, because the store did not open.
    case notStarted(ReviewsStoreError)
    // The clone of the repository failed. The repo store logs only the first failure of a row
    // of failures, so a clone that fails at each poll does not fill the log.
    case cloneFailed(RepoName, RepoError)
    // The clone of it worked after one that failed.
    case clonedAgain(RepoName)
    // The reset of the worktree of the PR after a round removed this count of changes.
    case worktreeReset(PRKey, changes: Int)
    // At the start of a round, Bifrost could not keep the worktree of the last round of the PR,
    // so it made the worktree again (RepoStore.placeWorktree). The turn starts a new session.
    case worktreeMadeAgain(PRKey)
}

// Where the Reviews watcher sends its events. The app uses SystemReviewsLog. A test records the
// events.
package protocol ReviewsLog: Sendable {
    func record(_ event: ReviewsLogEvent)
    // Something that can fail went well. The system log says nothing about it.
    func worked(_ task: LogTask)
}

extension ReviewsLog {
    package func worked(_ task: LogTask) {}
}

extension LogTask {
    package static let startingReviews = LogTask(.github, "Starting Reviews")

    // A repository isn't one of the things a record can be about, so it's in the words.
    static func cloning(_ repo: RepoName) -> LogTask {
        LogTask(.github, "Making a copy of \(repo)")
    }
}

// The Event log's records of what Reviews couldn't do as a whole. A refresh that failed isn't here,
// as this only hears of a change of the failure (ReviewsWatcher.failures).
package struct RecordingReviewsLog: ReviewsLog {
    private let base: any ReviewsLog
    private let log: LogWriter

    package init(_ base: any ReviewsLog = SystemReviewsLog(), log: LogWriter) {
        self.base = base
        self.log = log
    }

    package func record(_ event: ReviewsLogEvent) {
        base.record(event)
        if case .started = event { return log.laterWorked(.startingReviews) }
        if let record = Self.of(event) { log.later(record) }
    }

    package func worked(_ task: LogTask) {
        base.worked(task)
        log.laterWorked(task)
    }

    static func of(_ event: ReviewsLogEvent) -> LogRecord? {
        switch event {
        case .notStarted(let error):
            LogRecord(
                .startingReviews,
                fault: error == .laterVersion || error == .otherCopy ? .outside : .bifrost,
                "Reviews didn't start.", why: error.logWhy, detail: error.logDetail)
        case .cloneFailed(let repo, let error):
            LogRecord(
                .cloning(repo), fault: .outside, "Bifrost couldn't make its copy of \(repo).",
                why: StepReason.words(error.message), next: "Bifrost tries again by itself.",
                detail: error.message)
        case .worktreeMadeAgain(let pr):
            LogRecord(
                .on(pr, "Keeping Bifrost's copy"), .info, fault: nil,
                "Bifrost made its copy of \(pr.text) again, so its session starts over.")
        case .started, .stopped, .pollFailed, .clonedAgain, .worktreeReset: nil
        }
    }
}

extension ReviewsStoreError {
    fileprivate var logWhy: String {
        if case .unreadable = self { "Bifrost can't open its files." } else { message }
    }

    fileprivate var logDetail: String? {
        if case .unreadable(let failure) = self { failure.message } else { nil }
    }
}

// The log of Reviews in the unified log of macOS. The text of a GitHub failure is private.
package struct SystemReviewsLog: ReviewsLog {
    private static let logger = Logger(bifrost: "reviews")

    package init() {}

    package func record(_ event: ReviewsLogEvent) {
        let logger = Self.logger
        switch event {
        case .started(let interval):
            logger.info(
                "Bifrost watches GitHub. It polls each \(interval.description, privacy: .public).")
        case .stopped:
            logger.info("Bifrost stopped to watch GitHub.")
        case .pollFailed(let failure):
            logger.error("A poll of GitHub failed. \(failure.message, privacy: .private)")
        case .notStarted(let failure):
            logger.error("Reviews did not start. \(failure.message, privacy: .private)")
        case .cloneFailed(let repo, let failure):
            logger.error(
                """
                The clone of \(repo.description, privacy: .private) failed. \
                \(failure.message, privacy: .private)
                """)
        case .clonedAgain(let repo):
            logger.notice("The clone of \(repo.description, privacy: .private) worked again.")
        case .worktreeReset(let pr, let changes):
            logger.info(
                """
                The reset of the worktree of \(pr.text, privacy: .private) removed \
                \(changes, privacy: .public) changes.
                """)
        case .worktreeMadeAgain(let pr):
            logger.notice(
                """
                Bifrost couldn't keep the worktree of \(pr.text, privacy: .private), so it made \
                the worktree again. The next turn starts a new session.
                """)
        }
    }
}
