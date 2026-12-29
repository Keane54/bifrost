// What the Daily update tells the Event log (docs/behaviour/daily-update.md, "The Event log"): a
// line for what went as it should, and a record for what didn't (LogRecord). Neither ever holds the
// text of a commit, a pull request, a ticket or a draft. What the agent printed can be any of
// those, so it's shown while Bifrost runs and isn't written to disk (said).
import BifrostFoundation
import Foundation

// The parts of a run that can fail by themselves.
package enum DailyTask {
    package static let drafts = LogTask(.dailyUpdate, "Writing the drafts")
    package static let pullRequests = LogTask(.dailyUpdate, "Reading your pull requests")
    package static let board = LogTask(.dailyUpdate, "Reading your board")
    package static let repos = LogTask(.dailyUpdate, "Reading your repositories")
    package static let check = LogTask(.dailyUpdate, "Checking the drafts")
    package static let rewrite = LogTask(.dailyUpdate, "Writing a part again")
    package static let style = LogTask(.dailyUpdate, "Suggesting how you write")
}

// What a run did. A stopped run says nothing.
package enum DailyRunEvent: Sendable, Equatable {
    case started, finished
    case failed(RunFailure)
    // The run tried tool calls that it may not make. Only the count: the names stay out of the log.
    case callsDenied(Int)
    // gh gave no pull requests, so the drafts leave them out.
    case pullRequestsMissing(MergedPRsError)
    case pullRequestsRead
    // The board isn't there or didn't answer, so the drafts are written without it.
    case boardMissing(RunFailure)
    case boardRead
    // A picked repository that git can't read, by the name of its folder.
    case repoMissing(String)
    case reposRead
    // How many sentences still had something a draft never has after they were written again.
    // Bifrost put plain ones in their place.
    case sentencesFailed(Int)
    // The run that writes them again failed.
    case fixFailed(RunFailure)
    case sentencesPassed
    // The user asked for one draft or one part of it again, or for a suggestion of how they write.
    case rewritten
    case rewriteFailed(RunFailure)
    case styleMade
    case styleFailed(RunFailure)

    package var line: String? {
        switch self {
        case .started: "Daily update: Bifrost is writing the drafts."
        case .finished: "Daily update: the drafts are ready."
        default: nil
        }
    }

    // The task that went well, so what was wrong with it is over.
    package var worked: LogTask? {
        switch self {
        case .finished: DailyTask.drafts
        case .pullRequestsRead: DailyTask.pullRequests
        case .boardRead: DailyTask.board
        case .reposRead: DailyTask.repos
        case .sentencesPassed: DailyTask.check
        case .rewritten: DailyTask.rewrite
        case .styleMade: DailyTask.style
        default: nil
        }
    }

    package var record: LogRecord? {
        switch self {
        case .started, .finished, .pullRequestsRead, .boardRead, .reposRead,
            .sentencesPassed, .rewritten, .styleMade:
            return nil
        case .failed(let failure):
            return failure.record
        case .callsDenied(let count):
            return LogRecord(
                LogTask(.dailyUpdate, "Keeping to the tools you picked"), .info, fault: .agent,
                "The agent tried tools that the Daily update doesn't let it use.",
                detail: count == 1 ? "1 call" : "\(count) calls")
        case .pullRequestsMissing(let error):
            return LogRecord(
                DailyTask.pullRequests, .warning, fault: .outside,
                "The Daily update was written without your pull requests.", why: error.why,
                next: "Choose Refresh in the Daily update.", detail: error.detail)
        case .boardMissing(let failure):
            return LogRecord(
                DailyTask.board, .warning, fault: failure.fault,
                "The Daily update was written without your board.",
                why: failure == .timeout ? "It took too long to answer." : failure.reason,
                next: "Choose Refresh in the Daily update.", said: failure.detail)
        case .sentencesFailed(let count):
            return LogRecord(
                DailyTask.check, .info, fault: .agent,
                "A sentence of the draft broke the rules.",
                why: "Replaced with a plain sentence and marked.",
                next: "Read it in the Daily update before you copy.",
                detail: count == 1 ? "1 sentence" : "\(count) sentences")
        case .rewriteFailed(let failure):
            if failure == .stopped { return nil }
            return LogRecord(
                DailyTask.rewrite, .warning, fault: failure.fault,
                "The agent couldn't write part of a Daily update again.", why: failure.reason,
                said: failure.detail)
        case .styleFailed(let failure):
            if failure == .stopped { return nil }
            return LogRecord(
                DailyTask.style, .warning, fault: failure.fault,
                "The agent couldn't suggest how you write.", why: failure.reason,
                said: failure.detail)
        case .fixFailed(let failure):
            return LogRecord(
                DailyTask.check, .warning, fault: failure.fault,
                "The agent couldn't put a sentence right.", why: failure.reason,
                said: failure.detail)
        case .repoMissing(let name):
            return LogRecord(
                DailyTask.repos, .warning, fault: .setting,
                "The Daily update left out a repository.",
                why: "It isn't there any more, or git can't read it.",
                next: "Check your repositories in Settings > Daily update.", detail: name)
        }
    }

    // The records of the event. The caller adds its line first.
    @MainActor
    package func write(to log: LogWriter) {
        if let worked { log.worked(worked) }
        if let record { log.record(record) }
    }
}

extension RunFailure {
    // The record of a run with no drafts. The reason that claude gave isn't in why, as it can
    // be another one each time.
    var record: LogRecord? {
        if self == .stopped { return nil }
        // With a setting at fault it's still an error, as the drafts didn't come.
        return LogRecord(
            DailyTask.drafts, fault: fault, "Bifrost couldn't write your Daily update.",
            why: reason, next: "Choose Refresh in the Daily update.", said: detail)
    }

    fileprivate var fault: LogFault {
        switch self {
        case .nothingToRead, .reposMissing, .noUser, .toolDenied, .agentTooOld: .setting
        case .notSealed, .sourceUnavailable, .gitHubMissing, .timeout, .claudeFailed, .stopped:
            .outside
        case .badResult: .agent
        }
    }

    // The words of the failure with no detail in them.
    fileprivate var reason: String? {
        if case .sourceUnavailable(let server, let status) = self {
            let problem = server.map { ConnectionProblem($0, status ?? "") }
            return problem?.text ?? FailureCode.sourceUnavailable.text(server: server)
        }
        return code?.text()
    }
}

extension MergedPRsError {
    // The reason without the line of gh, which can be another one each time.
    var why: String {
        switch self {
        case .failed: "GitHub CLI (gh) stopped with an error."
        default: message
        }
    }

    var detail: String? {
        if case .failed(let line) = self { line } else { nil }
    }
}

// Something that a run couldn't read. The drafts are there all the same, and the panel says what
// they lack.
package struct DailyNotice: Sendable, Equatable, Codable {
    package enum Kind: String, Sendable, Codable {
        // detail is the connection that it was for, and status what was wrong with it.
        case boardMissing = "board-missing"
        // detail is owner/name when it's only that one.
        case pullRequestsMissing = "pull-requests-missing"
        // A picked repository that's gone or that git can't read. detail is its folder's name.
        case repoMissing = "repo-missing"
        // GitHub had more pull requests than Bifrost reads.
        case listCut = "list-cut"

        // The next draft reads it again. A list that's too long would only be cut again.
        var isReadAgain: Bool { self != .listCut }
    }

    package var kind: Kind
    package var detail: String?
    package var status: String?

    package init(_ kind: Kind, detail: String? = nil, status: String? = nil) {
        self.kind = kind
        self.detail = detail
        self.status = status
    }

    package var text: String {
        switch kind {
        case .boardMissing: "\(boardProblem) Draft written without board data."
        case .pullRequestsMissing:
            detail.map { "GitHub didn't show \($0), so its reviews and merges are left out." }
                ?? "GitHub didn't answer, so the draft doesn't say what's reviewed or merged."
        case .repoMissing: "Bifrost couldn't read \(detail ?? "a repository"), so it's left out."
        case .listCut: "There were too many pull requests, so the oldest are left out."
        }
    }

    private var boardProblem: String {
        guard let detail else { return "No answer from the board." }
        if let text = ConnectionProblem(detail, status ?? "").text { return text }
        let words = status == "needs-auth" ? "needs sign-in" : status
        return "No answer from \(detail)\(words.map { " (\($0))" } ?? "")."
    }
}
