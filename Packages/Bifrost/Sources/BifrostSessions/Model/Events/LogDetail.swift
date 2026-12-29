// What shows under a row of the Event log when it's open, and what Copy gives of it
// (docs/behaviour/panels.md, The Event log panel).
import BifrostFoundation
import Foundation

package struct LogDetail: Equatable, Sendable {
    package struct Line: Equatable, Sendable {
        // What a line is, so the panel can tell a sentence from a fact.
        package enum Kind: Sendable { case title, sentence, fact, said }

        // nil for the first line, which says what happened.
        package var label: String?
        package var text: String
        package var kind = Kind.fact
    }

    package var lines: [Line]
    // Where a button goes, or nil.
    package var about: LogSubject?
    package var aboutLabel: String?
    package var setting: String?

    // The same lines as text, for the clipboard. A line of another program is in it, as whoever
    // looks into the problem needs that one most.
    package var copied: String {
        lines.map { line in line.label.map { "\($0): \(line.text)" } ?? line.text }
            .joined(separator: "\n")
    }

    package init(
        _ entry: LogEntry, names: [String: String], under level: LogFilter.Level = .everything,
        now: Int, zone: TimeZone = .current
    ) {
        func time(_ ms: Int) -> String { TimeText.when(ms, now: now, zone: zone) }
        let label = entry.about.map { LogView.label($0, names: names) }
        // A record says more in its own words.
        let title = entry.record?.text ?? LogView.text(entry, under: level)
        lines = [Line(label: nil, text: title, kind: .title)]
        about = entry.about
        aboutLabel = label
        setting = entry.record?.setting
        func add(_ name: String, _ text: String?, _ kind: Line.Kind = .fact) {
            guard let text, !text.isEmpty else { return }
            lines.append(Line(label: name, text: text, kind: kind))
        }
        let from = [entry.source.title, label].compactMap { $0 }.joined(separator: ", ")
        guard let record = entry.record, let run = entry.run else {
            add("When", time(entry.at))
            add("From", from)
            return
        }
        add("Why", record.why, .sentence)
        add("What to do", record.next, .sentence)
        add("What failed", record.fault?.title(about: record.task.about))
        add("While", record.task.doing)
        add("When", Self.when(entry.at, run, time))
        add("From", from)
        add("It said", record.detail, .said)
    }

    // "Worked again" only shows when it did. Some things are never tried again by themselves, so
    // there's no telling that one is still wrong.
    private static func when(_ last: Int, _ run: LogRun, _ time: (Int) -> String) -> String {
        var text =
            run.count == 1
            ? time(last) : "\(run.count) times, first \(time(run.first)), last \(time(last))"
        if let worked = run.worked { text += ". Worked again \(time(worked))" }
        return text
    }
}

extension LogFault {
    // The agent has a name on a pull request.
    package func title(about: LogSubject?) -> String {
        switch self {
        case .bifrost: "Bifrost"
        case .outside: "Outside Bifrost"
        case .agent: if case .pr? = about { "Huginn" } else { "Agent" }
        case .setting: "A setting"
        }
    }
}
