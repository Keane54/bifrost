// The Event log (docs/behaviour/panels.md, The Event log): the newest state events of the
// sessions, the notice lines of Bifrost for the user, and the records of what went wrong
// (LogRecord). The events are in memory only, and the rest is on disk as well (SavedLog).
//
// Bifrost's own lines and the turns that failed have a list of their own, so a busy session with
// thousands of tool events never pushes out why something failed. entries puts the two together.
//
// Each text of the log is safe to show (EventLog.safe): the tool of an event and the text of a
// notice or a line come from Claude Code or from an error, so the log removes the hidden
// characters and the default-ignorable characters, hides each secret (TokenMask) and cuts the
// text to textMax Characters, in that order. The clean comes before the mask, so an invisible
// character inside a token does not stop the mask. The cut comes after the mask, so a cut never
// leaves a part of a token. A line and a record also lose the home folder and the sign-in of a web
// address (LogRecord.safe).
import BifrostFoundation

// One entry of the Event log: a state event of a session, a notice line of Bifrost, or a record of
// something that went wrong (LogRecord).
package struct LogEntry: Sendable, Equatable {
    // What the entry holds.
    package enum Kind: Sendable, Equatable {
        // A state event of a session: the row ID of the session, the event, and the safe text of
        // its tool when it has one.
        case event(sessionId: String, name: HookEventName, tool: String?)
        // A line of Bifrost for the user, with its safe text.
        case notice(String)
        // Something that went wrong, with its safe texts, how often, and whether it's over.
        case record(LogRecord, LogRun)
    }

    // The number of the entry in the log, which gives its place. The log has its own numbers: they
    // are not the numbers of the mod. A record that happens again gets a new one.
    package var seq: Int
    // The number that stays with the entry: the first one of a record.
    package var id: Int
    // The time of the event in milliseconds since 1970 (row D1 of docs/ports/registry). For a
    // record it's the last time.
    package var at: Int
    package var kind: Kind
    // Where a line comes from. An event and a record know it themselves (source).
    private var lineSource = LogSource.bifrost
    private var lineAbout: LogSubject?

    // A state event of a session.
    package init(seq: Int, at: Int, sessionId: String, name: HookEventName, tool: String? = nil) {
        self.seq = seq
        id = seq
        self.at = at
        kind = .event(sessionId: sessionId, name: name, tool: tool)
    }

    // A notice line of Bifrost.
    package init(
        seq: Int, at: Int, notice text: String, from source: LogSource = .bifrost,
        about: LogSubject? = nil
    ) {
        self.seq = seq
        id = seq
        self.at = at
        kind = .notice(text)
        lineSource = source
        lineAbout = about
    }

    package init(seq: Int, id: Int, at: Int, record: LogRecord, run: LogRun) {
        self.seq = seq
        self.id = id
        self.at = at
        kind = .record(record, run)
    }

    package var source: LogSource {
        switch kind {
        case .event: .sessions
        case .notice: lineSource
        case .record(let record, _): record.task.source
        }
    }

    // Each event and each line is Info. A turn that failed is a record (LogRecord.failedTurn).
    package var severity: LogSeverity {
        switch kind {
        case .event, .notice: .info
        case .record(let record, _): record.severity
        }
    }

    package var about: LogSubject? {
        switch kind {
        case .event(let sessionId, _, _): .session(sessionId)
        case .notice: lineAbout
        case .record(let record, _): record.task.about
        }
    }

    package var record: LogRecord? {
        if case .record(let record, _) = kind { record } else { nil }
    }

    package var run: LogRun? {
        if case .record(_, let run) = kind { run } else { nil }
    }

    // The row ID of the session of an event, or nil for a notice.
    package var sessionId: String? {
        if case .event(let sessionId, _, _) = kind { sessionId } else { nil }
    }

    // The safe text of the tool of an event, or nil for an event with no tool and for a notice.
    package var tool: String? {
        if case .event(_, _, let tool) = kind { tool } else { nil }
    }

    // True for a notice line of Bifrost.
    package var isNotice: Bool {
        if case .notice = kind { true } else { false }
    }
}

package struct EventLog: Sendable {
    // The log keeps this many state events, the newest.
    package static let max = 5000
    // It keeps this many lines of Bifrost and failed turns.
    package static let keptMax = 1000
    // The most Characters of one text of the log. A longer text ends with an ellipsis.
    package static let textMax = 500
    // macOS doesn't tell why it showed no notification, and nearly always they're off for Bifrost.
    package static let notificationRefused = LogRecord(
        LogTask(.bifrost, "Showing a notification"), .warning, fault: .outside,
        "macOS didn't show a notification.",
        next: "Allow notifications for Bifrost in System Settings.")

    private var events: Newest
    private var kept = Newest(limit: keptMax)
    private var next = 1
    // The records that haven't worked again yet, by their task: the numbers of their entries.
    private var open: [LogTask: [Int]] = [:]
    // What has worked before the entries of the disk came (restore), or nil once they have.
    private var workedEarly: Set<LogTask>? = []

    // A limit below 1 keeps 1 entry.
    package init(max: Int = EventLog.max) {
        events = Newest(limit: Swift.max(max, 1))
    }

    // The newest entries of both lists, in the order of their numbers.
    package var entries: [LogEntry] {
        let (events, kept) = (events.entries, kept.entries)
        guard let first = kept.first else { return Array(events) }
        // The numbers of each list go up, so the events before the first kept one stay in front.
        var merged: [LogEntry] = []
        merged.reserveCapacity(events.count + kept.count)
        var next = kept.startIndex
        for event in events {
            if event.seq > first.seq {
                while next < kept.endIndex, kept[next].seq < event.seq {
                    merged.append(kept[next])
                    next += 1
                }
            }
            merged.append(event)
        }
        return merged + kept[next...]
    }

    // Add one entry for each event, and for a turn that failed a record instead, which the next
    // turn that ends well closes. Return the new entries.
    package mutating func append(_ events: [HookEvent]) -> [LogEntry] {
        events.compactMap { event in
            if event.name == .stopFailure { return failedTurn(event) }
            if event.name == .stop { _ = worked(.turn(event.sessionId), at: event.at) }
            let entry = LogEntry(
                seq: next, at: event.at, sessionId: event.sessionId, name: event.name,
                tool: event.toolName.map(Self.safe))
            next += 1
            self.events.add(entry)
            return entry
        }
    }

    // Claude Code can say twice that one turn failed, once with the error and once without, in
    // either order. So one without an error adds nothing to a failure that has one, and the error
    // goes to the failure that's still without.
    private mutating func failedTurn(_ event: HookEvent) -> LogEntry? {
        let new = LogRecord.failedTurn(event.sessionId, event.reason).safe
        for seq in open[new.task] ?? [] {
            guard let old = kept[seq], let was = old.record, let run = old.run else { continue }
            if new.detail == nil, was.detail != nil { return nil }
            if new.detail != nil, was.detail == nil {
                drop(seq, of: new.task)
                return add(new, id: old.id, at: event.at, run: run)
            }
        }
        return record(new, at: event.at)
    }

    // Add a line for the user each time, for example a line of a Daily update run. Return the
    // new entry.
    package mutating func line(
        _ text: String, at: Int, from source: LogSource = .bifrost, about: LogSubject? = nil
    ) -> LogEntry {
        let entry = LogEntry(
            seq: next, at: at, notice: LogRecord.safe(text), from: source, about: about)
        next += 1
        kept.add(entry)
        return entry
    }

    // Write down that something went wrong. When it's the same thing as before and it hasn't
    // worked since, the entry that's there counts one more and moves to now, with the texts of
    // this time.
    package mutating func record(_ record: LogRecord, at: Int) -> LogEntry {
        let record = record.safe
        for seq in open[record.task] ?? [] {
            guard let old = kept[seq], let was = old.record, let before = old.run,
                was.isSame(as: record)
            else { continue }
            drop(seq, of: record.task)
            let run = LogRun(first: before.first, count: before.count + 1)
            return add(record, id: old.id, at: at, run: run)
        }
        return add(record, id: next, at: at, run: LogRun(first: at))
    }

    private mutating func drop(_ seq: Int, of task: LogTask) {
        kept.remove(seq)
        open[task]?.removeAll { $0 == seq }
    }

    private mutating func add(_ record: LogRecord, id: Int, at: Int, run: LogRun) -> LogEntry {
        let entry = LogEntry(seq: next, id: id, at: at, record: record, run: run)
        next += 1
        kept.add(entry)
        // An entry that the log has dropped can't happen again.
        open[record.task] = (open[record.task] ?? []).filter { kept[$0] != nil } + [entry.seq]
        return entry
    }

    // The ID of the entry that a link to the thing leads to: what's still wrong with it, else what
    // went wrong with it last, else what happened to it last. nil when the log has none any more.
    func find(_ subject: LogSubject) -> Int? {
        let own = kept.entries.filter { $0.about == subject }
        let wrong = own.filter { $0.severity > .info }
        return (wrong.last { $0.run?.worked == nil } ?? wrong.last ?? own.last)?.id
    }

    // Something went wrong and hasn't worked since.
    var hasProblems: Bool { !open.isEmpty }

    // The task worked, so each record of it that's open is over. Return the entries that changed.
    // It costs nothing when nothing was wrong, so a caller can say it after every success.
    package mutating func worked(_ task: LogTask, at: Int) -> [LogEntry] {
        guard workedEarly != nil || !open.isEmpty else { return [] }
        var task = task
        task.doing = LogRecord.safe(task.doing)
        workedEarly?.insert(task)
        return (open.removeValue(forKey: task) ?? []).compactMap { seq in
            guard var entry = kept[seq], let record = entry.record, var run = entry.run
            else { return nil }
            run.worked = at
            entry.kind = .record(record, run)
            kept.replace(entry)
            return entry
        }
    }

    // What goes to disk at this time. What's too old for it goes from the log as well.
    package mutating func saved(at now: Int) -> SavedLog {
        kept.removeBefore(now - SavedLog.age)
        return SavedLog(entries: kept.entries.compactMap(SavedLog.Entry.init))
    }

    // Put the entries of the disk in front of the ones that are here already. A record that was
    // still going wrong goes on counting, unless its task has worked since the start.
    package mutating func restore(_ saved: SavedLog, at now: Int) {
        let recent = saved.entries.filter { $0.at >= now - SavedLog.age }.suffix(kept.limit)
        // The numbers of this run start at 1, so the older ones count up to 0.
        let old = recent.enumerated().compactMap { place, saved in
            var entry = saved.entry(seq: place - recent.count + 1)
            if let record = entry?.record, var run = entry?.run, run.worked == nil,
                workedEarly?.contains(record.task) == true
            {
                run.worked = now
                entry?.kind = .record(record, run)
            }
            return entry
        }
        workedEarly = nil
        kept.putInFront(old)
        for entry in old where entry.run?.worked == nil {
            if let task = entry.record?.task { open[task, default: []].insert(entry.seq, at: 0) }
        }
    }

    // Empty the log.
    package mutating func clear() {
        events.removeAll()
        kept.removeAll()
        open = [:]
    }

    // The text with no hidden or default-ignorable character, with each secret hidden, and cut
    // to textMax Characters. A line break or a tab becomes a space, so the words stay apart. A
    // default-ignorable character (for example a soft hyphen, a word joiner or a variation
    // selector) shows nothing, so it could split a token and stop the mask. A visible mark (a
    // combining accent or a no-break space) stays. The Event log panel gives the names of the
    // session rows the same rule (LogView.names).
    package static func safe(_ text: String) -> String {
        var spaced = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !scalar.properties.isDefaultIgnorableCodePoint {
            spaced.append(isBreak(scalar) ? " " : scalar)
        }
        let masked = TokenMask.mask(withoutHiddenCharacters(String(spaced)), token: nil)
        guard masked.count > textMax else { return masked }
        return String(masked.prefix(textMax - 1)) + "…"
    }

    // A tab, a line break, or the line and paragraph separators.
    private static func isBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }
}

// The newest entries of one kind, in the order of their numbers. It removes the old ones in steps:
// it can hold up to two times the limit, so an append of one event does not move all entries.
private struct Newest {
    let limit: Int
    private var all: [LogEntry] = []

    init(limit: Int) {
        self.limit = limit
    }

    var entries: ArraySlice<LogEntry> { all.suffix(limit) }

    mutating func add(_ entry: LogEntry) {
        all.append(entry)
        if all.count >= 2 * limit { all.removeFirst(all.count - limit) }
    }

    mutating func putInFront(_ old: [LogEntry]) {
        all = old + all.suffix(limit)
    }

    mutating func removeBefore(_ time: Int) {
        all.removeAll { $0.at < time }
    }

    mutating func removeAll() {
        all = []
    }

    // The entry with the number, or nil when it has gone from the list.
    subscript(seq: Int) -> LogEntry? { index(of: seq).map { all[$0] } }

    // Put the entry in the place of the one with its number.
    mutating func replace(_ entry: LogEntry) {
        if let index = index(of: entry.seq) { all[index] = entry }
    }

    // The new ones are at the end, and those are the ones that get asked for. The list can hold
    // more than its limit, and those have gone for everybody else.
    private func index(of seq: Int) -> Int? {
        entries.lastIndex { $0.seq == seq }
    }

    mutating func remove(_ seq: Int) {
        if let index = all.lastIndex(where: { $0.seq == seq }) { all.remove(at: index) }
    }
}
