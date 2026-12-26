// What Bifrost writes down when something goes wrong (docs/behaviour/panels.md, "Records"): a
// typed entry of the Event log, so the panel can filter it, count it and say when it worked again.
// A plain line (EventLog.line) is for something that went as it should.
//
// A record goes to disk, so it never holds chat, a prompt, the text of a pull request or a
// comment, code, or what a module or an agent wrote. It says what happened to it instead. What the
// agent or another program printed can be any of those, so it goes in as said and stays in memory.
import Foundation

// The part of Bifrost that an entry comes from.
package enum LogSource: String, Sendable, Codable, CaseIterable {
    // GitHub, git and all the work on pull requests.
    case github
    // Sessions, agents and Live details.
    case sessions
    // Heimdall, the modules and the services they connect to.
    case modules
    case dailyUpdate
    // Everything else: settings, saved files, updates, notifications, usage.
    case bifrost
}

package enum LogSeverity: Int, Sendable, Codable, Comparable {
    case info, warning, error

    package static func < (one: LogSeverity, other: LogSeverity) -> Bool {
        one.rawValue < other.rawValue
    }
}

// Who couldn't do it.
package enum LogFault: String, Sendable, Codable {
    // Bifrost did something wrong, or couldn't do its own part.
    case bifrost
    // Something Bifrost needs said no or didn't answer: GitHub, git, the network, the disk, macOS.
    case outside
    // The agent ended without what it was asked for.
    case agent
    // One of your settings says no, so nothing is broken. This is Info in nearly every case.
    case setting
}

// What an entry is about. The values are the ones the app finds the thing by.
package enum LogSubject: Sendable, Hashable, Codable {
    // "owner/repo#7" (PRKey.text).
    case pr(String)
    // The row ID of the session.
    case session(String)
    // The ID of the module.
    case module(String)
}

// Something Bifrost does that can fail. A failure and the success after it name the same task, so
// the log can count the failures in a row and say when it worked again.
package struct LogTask: Sendable, Hashable, Codable {
    package var source: LogSource
    // What Bifrost was doing, as in "Getting the code". It's always the same words for the same
    // work, so it never holds a number or a reason. A name that's in the text and that about can't
    // hold, such as a file's or a repository's, is in here too, or the success of one thing would
    // close the failure of another.
    package var doing: String
    package var about: LogSubject?

    package init(_ source: LogSource, _ doing: String, about: LogSubject? = nil) {
        self.source = source
        self.doing = doing
        self.about = about
    }
}

package struct LogRecord: Sendable, Equatable, Codable {
    // The next step of something that Bifrost does again without you.
    package static let retrying = "Retrying automatically."

    package var task: LogTask
    package var severity: LogSeverity
    // nil when Bifrost doesn't know whose it was.
    package var fault: LogFault?
    // What happened, in a sentence that makes sense by itself.
    package var text: String
    // Why, in Bifrost's own words, or nil when it isn't known. The same task with another reason
    // is another row, so what changes each time (a number, a time) goes in detail.
    package var why: String?
    // What the person can do about it, or nil when there's nothing to do.
    package var next: String?
    // The setting that says no or that helps, by the label its row has in Settings.
    package var setting: String?
    // One line of GitHub, git, the system or an error, as it came.
    package var detail: String?
    // True when the detail never goes to disk (SavedLog).
    package private(set) var keepsDetailInMemory = false

    // The flag isn't in the file, as a detail that's in there may be.
    private enum CodingKeys: String, CodingKey {
        case task, severity, fault, text, why, next, setting, detail
    }

    // said is what the agent or a program it ran printed: the detail, but in memory only.
    package init(
        _ task: LogTask, _ severity: LogSeverity = .error, fault: LogFault?, _ text: String,
        why: String? = nil, next: String? = nil, setting: String? = nil, detail: String? = nil,
        said: String? = nil
    ) {
        self.task = task
        self.severity = severity
        self.fault = fault
        self.text = text
        self.why = why
        self.next = next
        self.setting = setting
        self.detail = said ?? detail
        keepsDetailInMemory = said != nil
    }

    // The record as the log keeps it: every text safe (SafeLogText), with no home folder and no
    // sign-in of a web address, and an empty one gone.
    package var safe: LogRecord {
        var safe = self
        safe.task.doing = Self.safe(task.doing)
        safe.text = Self.safe(text)
        safe.why = Self.optional(why)
        safe.next = Self.optional(next)
        safe.setting = Self.optional(setting)
        safe.detail = Self.optional(detail)
        return safe
    }

    // True when the other one is the same thing going wrong again.
    package func isSame(as other: LogRecord) -> Bool {
        task == other.task && fault == other.fault && why == other.why
    }

    private static func optional(_ text: String?) -> String? {
        guard let text else { return nil }
        let safe = safe(text)
        return safe.isEmpty ? nil : safe
    }

    package static func safe(_ text: String) -> String {
        SafeLogText.of(
            text.replacing(/\/Users\/[^\/\s]+/, with: "~")
                .replacing(/:\/\/[^\/\s@]+@/, with: "://")
        ).trimmingCharacters(in: .whitespaces)
    }
}

// How often a record happened, and whether it's over.
package struct LogRun: Sendable, Equatable, Codable {
    // The time of the first one. The entry's own time is the last one.
    package var first: Int
    package var count: Int
    // When the task worked again, or nil.
    package var worked: Int?

    package init(first: Int, count: Int = 1, worked: Int? = nil) {
        self.first = first
        self.count = count
        self.worked = worked
    }
}

// Where the parts of Bifrost that can fail write it down: the two calls of the Event log as one
// value to hand on (EventLogModel.writer). A test gives its own, or none.
package struct LogWriter: Sendable {
    package let record: @MainActor @Sendable (LogRecord) -> Void
    // Say it after each success of a task that can fail. With nothing wrong it costs nothing.
    package let worked: @MainActor @Sendable (LogTask) -> Void

    package init(
        record: @escaping @MainActor @Sendable (LogRecord) -> Void,
        worked: @escaping @MainActor @Sendable (LogTask) -> Void
    ) {
        self.record = record
        self.worked = worked
    }

    package static let none = LogWriter(record: { _ in }, worked: { _ in })
}

extension LogWriter {
    // The same calls from any thread. They keep their order.
    package func later(_ record: LogRecord) {
        Task { @MainActor in self.record(record) }
    }

    package func laterWorked(_ task: LogTask) {
        Task { @MainActor in self.worked(task) }
    }
}
