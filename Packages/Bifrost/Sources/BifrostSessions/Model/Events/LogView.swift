// The texts of the Event log panel (docs/behaviour/panels.md, The Event log panel): a row, the
// labels of the sessions and what the menu of one session or pull request holds.
//
// The panel reads only the names of the session rows (names(_:known:)), not the rows. A row
// changes at each event of its session, and its name changes seldom, so the panel does no work
// for a change that its labels do not show. Each name gets the rule of the texts of the log
// (SafeLogText), so a label never shows a hidden character or a token.
import BifrostFoundation
import Foundation

// The mark at the start of a row. An entry that's only information has none.
package enum LogMark: Sendable, Equatable {
    case none, warning, error
    // It went wrong and has worked again since.
    case over
}

// The texts of one row of the panel. A row with no session gives its text the session column too.
package struct LogRow: Sendable, Equatable {
    package var mark: LogMark
    package var session: String?
    package var text: String
    // How often it happened, as in "7×", or nil for once.
    package var count: String?

    package init(mark: LogMark = .none, session: String?, text: String, count: String? = nil) {
        self.mark = mark
        self.session = session
        self.text = text
        self.count = count
    }
}

// One choice of the menu of sessions and pull requests.
package struct LogOption: Sendable, Equatable {
    package var about: LogSubject
    package var label: String

    package init(_ about: LogSubject, label: String) {
        self.about = about
        self.label = label
    }
}

package enum LogView {
    // The short form of a session ID: its first 8 Characters.
    private static let shortID = 8
    // The compare of the labels: the English order, where case and accents count less than the
    // letters.
    private static let english = Locale(identifier: "en")

    // The line as text for the clipboard: the time, the session when there is one, and the text.
    package static func copied(
        _ entry: LogEntry, names: [String: String], under level: LogFilter.Level = .everything
    ) -> String {
        let row = row(entry, names: names, under: level)
        return [TimeText.clockMs(entry.at), row.session, row.text, row.count].compactMap { $0 }
            .joined(separator: "  ")
    }

    // The name of the event, then the tool in brackets. A notice gives its own text.
    package static func text(_ entry: LogEntry) -> String {
        switch entry.kind {
        case .notice(let text): text
        case .record(let record, _): record.text
        case .event(_, let name, nil): name.rawValue
        case .event(_, let name, let tool?): "\(name.rawValue) (\(tool))"
        }
    }

    // What a session did, in the words of the Overview, or nil for an entry that isn't about that.
    // A question in ordinary words ends a turn like any other response, and the log can't tell.
    package static func activity(_ entry: LogEntry) -> String? {
        switch entry.kind {
        case .event(_, .stop, _): return SessionGroup.newResponseState
        case .event(_, .preToolUse, "AskUserQuestion"): return "Question"
        case .event(_, .permissionRequest, let tool):
            guard let tool, case .tool(let what) = ActivityText.subject(tool, nil) else {
                return "Requires approval"
            }
            return "Requires approval, " + what
        case .record(let record, _):
            guard case .session(let id)? = record.task.about, record.task == .turn(id) else {
                return nil
            }
            return ["Error", record.why].compactMap(\.self).joined(separator: ", ")
        case .event, .notice: return nil
        }
    }

    // Activity has its own words, and the rest of the panel the ones of the log.
    package static func text(_ entry: LogEntry, under level: LogFilter.Level) -> String {
        (level == .activity ? activity(entry) : nil) ?? text(entry)
    }

    package static func row(
        _ entry: LogEntry, names: [String: String], under level: LogFilter.Level = .everything
    ) -> LogRow {
        var session: String?
        if case .session(let id)? = entry.about { session = sessionLabel(id, names: names) }
        let mark: LogMark =
            switch entry.severity {
            case .info: .none
            case .warning: entry.run?.worked == nil ? .warning : .over
            case .error: entry.run?.worked == nil ? .error : .over
            }
        let count = entry.run.flatMap { $0.count > 1 ? "\($0.count)×" : nil }
        return LogRow(mark: mark, session: session, text: text(entry, under: level), count: count)
    }

    // The time of a row: to the millisecond today, and with its day before that.
    package static func time(_ ms: Int, now: Int, zone: TimeZone = .current) -> String {
        TimeText.sameDay(ms, now, zone: zone)
            ? TimeText.clockMs(ms, zone: zone) : TimeText.dayClock(ms, zone: zone)
    }

    // The safe name of each session row by row ID (SafeLogText). The first row of an ID gives
    // its name. known holds the safe form of each name of the last call, so a name that did not
    // change costs no new work. The call keeps in known only the names of these rows.
    package static func names(_ rows: [SessionRow], known: inout [String: String])
        -> [String: String]
    {
        var names: [String: String] = [:]
        var next: [String: String] = [:]
        for row in rows where names[row.sessionId] == nil {
            let safe = next[row.name] ?? known[row.name] ?? SafeLogText.of(row.name)
            next[row.name] = safe
            names[row.sessionId] = safe
        }
        known = next
        return names
    }

    // The label of a session: its safe name (names(_:known:)), else the first 8 Characters of
    // its safe ID.
    package static func sessionLabel(_ id: String, names: [String: String]) -> String {
        let name = names[id] ?? ""
        return name.isEmpty ? String(SafeLogText.of(id).prefix(shortID)) : name
    }

    package static func label(_ about: LogSubject, names: [String: String]) -> String {
        switch about {
        case .session(let id): sessionLabel(id, names: names)
        case .pr(let text): SafeLogText.of(text)
        case .module(let id): SafeLogText.of(id)
        }
    }

    // Everything the entries are about, one time each: the sessions, then the pull requests, then
    // the modules, each in the order of the labels. Two equal labels keep the order of their first
    // entry.
    package static func options(_ entries: [LogEntry], names: [String: String]) -> [LogOption] {
        var seen: Set<LogSubject> = []
        var options: [LogOption] = []
        for case let about? in entries.map(\.about) where seen.insert(about).inserted {
            options.append(LogOption(about, label: label(about, names: names)))
        }
        return options.sorted {
            let (one, other) = ($0.about.place, $1.about.place)
            guard one == other else { return one < other }
            return $0.label.compare($1.label, range: nil, locale: english) == .orderedAscending
        }
    }
}

extension LogSubject {
    // Its part of the menu.
    var place: Int {
        switch self {
        case .session: 0
        case .pr: 1
        case .module: 2
        }
    }
}
