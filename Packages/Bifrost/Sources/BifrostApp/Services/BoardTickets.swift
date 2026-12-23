import BifrostDailyUpdate
import BifrostReviews
import BifrostSessions

// The ticket board of Reviews (docs/behaviour/reviews.md, "Ticket edits"): the daily update's
// board, reached through its two locked jobs (TicketJobRunner). Reviews can't import the daily
// update, so it asks through TicketBoard and this joins the two. The runner reads the Daily update
// settings when a job's turn comes, which can be minutes after the call, so a board or tool the
// user switched off while it waited is never used. A job that fails, and a write that Bifrost
// couldn't confirm, go to the Event log as records that name the ticket and never hold its text. A
// stop isn't a failure of the board, so it writes none, and nor is a prepare whose field the user
// switched off while it waited. A Claude Code that's too old for the jobs, or whose version can't
// be read, says nothing about the ticket, so a prepare then answers later, and every poll tries
// again until the version is right.
@MainActor
package final class BoardTickets: TicketBoard {
    private let runner: TicketJobRunner
    private let settings: @MainActor () -> DailySettings
    private let log: LogWriter

    // settings gives the Daily update settings of now, and log is the Event log.
    package init(
        runner: TicketJobRunner, settings: @escaping @MainActor () -> DailySettings,
        log: LogWriter
    ) {
        self.runner = runner
        self.settings = settings
        self.log = log
    }

    package var name: String? { settings().source.server }

    package var wait: TicketWait? {
        runner.refused.map { $0.version == nil ? .unknownVersion : .oldVersion }
    }

    // A board, the field ticked and a write tool that doesn't delete or remove things
    // (DailySettings.writeTool(for:)), the same check the apply job makes.
    package func canEdit(_ field: TicketField) -> Bool {
        settings().writeTool(for: Self.boardField(field)) != nil
    }

    package func prepare(_ pr: PRKey, key: String, field: TicketField, change: String) async
        -> TicketRead
    {
        // The board the rounds asked for, for the record, also when the user removes it while the
        // job waits. The rounds only ask while there's one, so the fallback is for safety.
        let board = name ?? "the board"
        let task = Self.task("Reading \(key)'s", field, pr)
        do throws(TicketJobFailure) {
            let texts = try await runner.prepare(
                settings, key: key, field: Self.boardField(field), change: change)
            log.worked(task)
            return .texts(TicketTexts(current: texts.current, new: texts.new))
        } catch {
            // A field the user switched off (unticked, no tool or no board) while the job waited
            // isn't a failure: the rounds leave the edit for a later read (RequestRounds
            // .prepareTicketsNow), so there's nothing to log. Switched off and back on before
            // the job ends, it's marked prepareFailed and isn't read again by itself, which is
            // rare enough to accept.
            let next: String?
            let read: TicketRead
            switch error {
            case .claudeTooOld: (read, next) = (.later, "Bifrost tries again by itself.")
            case .tooLong: (read, next) = (.tooLong, "Edit the ticket on the board.")
            default: (read, next) = (.failed, "Choose Try again on the ticket's card.")
            }
            if error != .stopped, canEdit(field) {
                record(error, task, "Bifrost couldn't read \(key) from \(board).", next: next)
            }
            return read
        }
    }

    package func apply(
        _ pr: PRKey, key: String, field: TicketField, expected: String, new: String
    ) async -> TicketWrite? {
        let task = Self.task("Updating \(key)'s", field, pr)
        do throws(TicketJobFailure) {
            let write = try await runner.apply(
                settings, key: key, field: Self.boardField(field), expected: expected, new: new)
            return told(write, key: key, field: field, pr)
        } catch {
            if error != .stopped {
                record(
                    error, task, "Bifrost couldn't update \(key).",
                    next: "Apply it again, Bifrost reads the ticket first.")
            }
            return nil
        }
    }

    // What the rounds hear of a job that ended. A write that Bifrost couldn't confirm is logged.
    func told(
        _ write: BoardWrite, key: String, field: TicketField, _ pr: PRKey
    ) -> TicketWrite {
        let updating = Self.task("Updating \(key)'s", field, pr)
        let checking = Self.task("Checking \(key)'s new", field, pr)
        switch write {
        case .written:
            log.worked(updating)
            log.worked(checking)
            return .written
        case .changed:
            log.worked(updating)
            return .changed
        case .unchecked:
            log.record(
                LogRecord(
                    checking, .warning, fault: nil,
                    "\(key) may have been edited, but Bifrost couldn't confirm the text.",
                    why: "The board's answer didn't confirm it.",
                    next: "Check the ticket, correct it if you need to, then choose Reply and "
                        + "resolve on its card."))
            return .doubtful
        }
    }

    // MARK: - The records

    // One field of one ticket, so an edit that works never ends the row of another one.
    private static func task(_ doing: String, _ field: TicketField, _ pr: PRKey) -> LogTask {
        let name =
            switch field {
            case .criteria: "acceptance criteria"
            case .description: "description"
            case .title: "title"
            }
        return LogTask(.github, "\(doing) \(name)", about: .pr(pr.text))
    }

    private func record(
        _ failure: TicketJobFailure, _ task: LogTask, _ text: String, next: String?
    ) {
        let fault: LogFault?
        var severity = LogSeverity.error
        var (why, next, said) = (failure.message, next, String?.none)
        switch failure {
        // The reason says where in Settings to look.
        case .noBoard, .noTool: (fault, severity, next) = (.setting, .info, nil)
        case .sourceUnavailable: fault = .outside
        // Every poll tries a read again.
        case .claudeTooOld: (fault, severity) = (.outside, .warning)
        case .timeout, .badResult: fault = .agent
        case .tooLong: fault = .bifrost
        // The agent may have printed the ticket's text, so it's said and not a detail.
        case .claudeFailed(let reason):
            fault = nil
            (why, said) = (TicketJobFailure.claudeFailed(nil).message, reason)
        case .stopped: return
        }
        log.record(
            LogRecord(
                task, severity, fault: fault, text, why: why, next: next, said: said))
    }

    // The board's field for a field of a proposal: the same three, one for one.
    package static func boardField(_ field: TicketField) -> BoardField {
        switch field {
        case .criteria: .criteria
        case .description: .description
        case .title: .title
        }
    }
}
