// The Event log's records for what the stores and the sessions already tell the system log
// (docs/behaviour/panels.md, "What gets a record"). Each of these passes an event on as before and
// writes a record for the ones that mean something went wrong, so the parts themselves don't know
// about the Event log. What went well closes the records of it, also the ones of an earlier run.
import BifrostFoundation

extension LogWriter {
    // The same calls from any thread. They keep their order.
    package func later(_ record: LogRecord) {
        Task { @MainActor in self.record(record) }
    }

    package func laterWorked(_ task: LogTask) {
        Task { @MainActor in self.worked(task) }
    }
}

// What a store couldn't read or save. what is the store's name for its data, and a read goes by the
// path of the file, as several files can have the same name.
package struct RecordingStoreLog: StoreLog {
    private let base: any StoreLog
    private let log: LogWriter

    package init(_ base: any StoreLog = SystemStoreLog(), log: LogWriter) {
        self.base = base
        self.log = log
    }

    package static func saving(_ what: String) -> LogTask { LogTask(.bifrost, "Saving \(what)") }

    package static func reading(_ file: String) -> LogTask { LogTask(.bifrost, "Reading \(file)") }

    package func record(_ event: StoreEvent) {
        base.record(event)
        if let record = Self.of(event) { log.later(record) }
    }

    package func worked(_ work: StoreWork) {
        base.worked(work)
        switch work {
        case .read(let file): log.laterWorked(Self.reading(file))
        case .saved(let what): log.laterWorked(Self.saving(what))
        }
    }

    static func of(_ event: StoreEvent) -> LogRecord? {
        switch event {
        case .saveFailed(let what, let error):
            LogRecord(
                saving(what), fault: .outside, "Bifrost couldn't save \(what).", why: error.cause,
                next: "Check that the disk has room and that Bifrost can write there.",
                detail: error.message)
        case .copyFailed(_, _, let what, let error):
            LogRecord(
                saving(what), fault: .outside,
                "Bifrost couldn't save \(what), as it couldn't copy the old file first.",
                why: error.cause, next: "Check that the disk has room.", detail: error.message)
        case .tooLarge(let file, let what, let limit):
            LogRecord(
                saving(what), fault: .bifrost, "Bifrost couldn't save \(what).",
                why: "There's too much of it.", detail: "\(file) can have \(limit) bytes.")
        case .readFailed(let file, let what, let error):
            LogRecord(
                reading(file), fault: .outside,
                "Bifrost couldn't read \(what), so it starts without it and saves nothing there.",
                why: error.cause, next: "Check the file, then open Bifrost again.",
                detail: error.message)
        case .keptUnreadableCopy(let file, let copy):
            LogRecord(
                reading(file), .warning, fault: .outside,
                "One of Bifrost's files made no sense, so it started a new one and kept the old.",
                detail: "\(file) is now \(copy)")
        case .defaulted(let file, let keys):
            LogRecord(
                reading(file), .warning, fault: .outside,
                "Some values in one of Bifrost's files made no sense, so it uses its defaults.",
                detail: "\(file): \(keys.joined(separator: ", "))")
        case .savedAgain: nil
        }
    }
}

extension FileError {
    // The reason alone, as in "Permission denied.", or nil when it isn't an error of the system.
    package var cause: String? {
        if case .system(_, _, let code) = self { ErrorText.reason(code) + "." } else { nil }
    }
}

// What went wrong with the session list and with the session commands. A command that says no
// because of the session it was for (it's working, it's parked) isn't one of them: the notice
// already said so, and nothing is broken.
package struct RecordingSessionsLog: SessionsLog {
    private let base: any SessionsLog
    private let log: LogWriter

    package static let list = LogTask(.sessions, "Reading the session list")

    package init(_ base: any SessionsLog = SystemSessionsLog(), log: LogWriter) {
        self.base = base
        self.log = log
    }

    package func record(_ event: SessionsLogEvent) {
        base.record(event)
        if case .sessionCommandDone(let command, let session) = event {
            return log.laterWorked(Self.task(command, session))
        }
        if let record = Self.of(event) { log.later(record) }
    }

    package func worked(_ task: LogTask) {
        base.worked(task)
        log.laterWorked(task)
    }

    static func of(_ event: SessionsLogEvent) -> LogRecord? {
        switch event {
        case .registryLoopFailed(let message):
            LogRecord(
                .followingSessions, .warning, fault: nil,
                "Bifrost couldn't follow your sessions for a moment.",
                next: "Bifrost tries again by itself.", detail: message)
        case .registryStoreSaveFailed(let message):
            LogRecord(
                .savingSessions, fault: .outside, "Bifrost couldn't save the session list.",
                next: "Check that the disk has room and that Bifrost can write there.",
                detail: message)
        case .hiddenAttachFailed(let message):
            LogRecord(
                .typingIntoSession, fault: nil,
                "Bifrost couldn't open a session to type into it.", detail: message)
        case .sessionCommandFailed(let command, let session, let refusal):
            of(command, session, refusal)
        // The registry only logs the first failed list, and the log counts them all (list). The
        // login shell runs before there's a log, so AppServices writes that one.
        case .agentListFailed, .registryStoreSavedAgain, .sessionCommandDone,
            .claudeRmEndedAfterItsJob, .loginShellFailed:
            nil
        }
    }

    // A read of the session list that failed. Bifrost reads it again a moment later.
    package static func list(_ error: AgentListError) -> LogRecord {
        // What claude printed can be anything, so it's said and not a detail.
        let (why, said): (String, String?) =
            switch error {
            case .emptyOutput: ("Claude Code sent an empty list.", nil)
            case .noArray, .notAnArray: ("Bifrost doesn't understand the list.", nil)
            case .badJSON(let detail): ("Bifrost doesn't understand the list.", detail)
            case .commandFailed(let detail): ("Claude Code ran into a problem.", detail)
            case .claudeNotFound: ("Bifrost can't find Claude Code.", nil)
            }
        return LogRecord(
            list, .warning, fault: .outside, "Bifrost couldn't read the session list.", why: why,
            next: "Bifrost tries again by itself.", said: said)
    }

    // A command that starts a session has no session to be about until it works.
    static func task(_ command: ActionID, _ session: String?) -> LogTask {
        let about = command == .newSession ? nil : session.map(LogSubject.session)
        return LogTask(.sessions, "\(command.title), asked for in Bifrost", about: about)
    }

    private static func of(
        _ command: ActionID, _ session: String?, _ refusal: ActionRefusal
    ) -> LogRecord? {
        guard let fault = refusal.logFault else { return nil }
        let text =
            switch command {
            case .newSession: "Bifrost couldn't start a new session."
            case .stop: "Bifrost couldn't stop the session."
            case .resume, .resumeAll: "Bifrost couldn't resume the session."
            case .delete: "Bifrost couldn't delete the session."
            case .takeControl: "Bifrost couldn't take control of the session."
            default: "Bifrost couldn't do “\(command.title)”."
            }
        // A text of the agent or of the system can be another one each time.
        let isFixed = !refusal.hasOtherWords
        let isSaid = if case .claudeReported = refusal { true } else { false }
        return LogRecord(
            task(command, session), fault: fault, text, why: isFixed ? refusal.message : nil,
            detail: isFixed || isSaid ? nil : refusal.message,
            said: isSaid ? refusal.message : nil)
    }
}

extension LogTask {
    static let savingSessions = LogTask(.sessions, "Saving the session list")
    static let followingSessions = LogTask(.sessions, "Following the sessions")
    static let typingIntoSession = LogTask(.sessions, "Typing into a session")
}

extension ActionRefusal {
    // Whose it was when something went wrong, or nil for a no that belongs to the session, to what
    // was typed or to a click.
    fileprivate var logFault: LogFault? {
        switch self {
        case .claudeReported, .claudeExited, .claudeFailed, .claudeNotFound, .startGaveNoId,
            .notStarted, .notResumed, .notEnded, .resumeFailed, .unconfirmed, .rmTooSlow,
            .notStopped, .signalFailed, .openFailed, .folderUnreadable, .folderUnchecked:
            .outside
        case .commandFileFailed: .bifrost
        default: nil
        }
    }

    fileprivate var hasOtherWords: Bool {
        switch self {
        case .claudeReported, .openFailed, .notStarted, .resumeFailed, .folderUnreadable: true
        default: false
        }
    }
}
