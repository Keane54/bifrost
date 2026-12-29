// What the Event log panel shows (docs/behaviour/panels.md, The Event log panel): which kind, where
// from, one session or pull request, and a search. They all have to fit, so "Errors" with "GitHub
// and pull requests" shows only the errors of GitHub.
import BifrostFoundation
import Foundation

package struct LogFilter: Equatable, Sendable {
    // Activity is what the sessions did that somebody may want to know, in the words of the
    // Overview. Problems are warnings and errors. A panel starts there, as the events of a busy
    // session are nearly always what's in the way.
    package enum Level: String, Sendable, CaseIterable {
        case everything, activity, problems, errors

        package var title: String {
            switch self {
            case .everything: "Everything"
            case .activity: "Activity"
            case .problems: "Problems"
            case .errors: "Errors"
            }
        }

        // The count at the end of the bar.
        package func count(_ number: Int) -> String {
            let word =
                switch self {
                case .everything, .activity: "event"
                case .problems: "problem"
                case .errors: "error"
                }
            return number == 1 ? "1 \(word)" : "\(number) \(word)s"
        }

        fileprivate func shows(_ entry: LogEntry) -> Bool {
            switch self {
            case .everything: true
            case .activity: LogView.activity(entry) != nil
            case .problems: entry.severity >= .warning
            case .errors: entry.severity >= .error
            }
        }
    }

    package var level: Level
    package var source: LogSource?
    package var about: LogSubject?
    package var search: String

    package init(
        level: Level = .problems, source: LogSource? = nil, about: LogSubject? = nil,
        search: String = ""
    ) {
        self.level = level
        self.source = source
        self.about = about
        self.search = search
    }

    // names are the names of the sessions (LogView.names), which the search looks at too.
    package func apply(to entries: [LogEntry], names: [String: String]) -> [LogEntry] {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        if level == .everything && source == nil && about == nil && words.isEmpty { return entries }
        return entries.filter { entry in
            guard level.shows(entry), source == nil || entry.source == source,
                about == nil || entry.about == about
            else { return false }
            guard !words.isEmpty else { return true }
            let text = searched(entry, names: names)
            return words.allSatisfy {
                text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    // Every word that the row or its details show.
    private func searched(_ entry: LogEntry, names: [String: String]) -> String {
        var texts = [LogView.text(entry, under: level)]
        if let about = entry.about { texts.append(LogView.label(about, names: names)) }
        if let record = entry.record {
            texts += [record.task.doing, record.why, record.next, record.detail].compactMap { $0 }
        }
        return texts.joined(separator: "\n")
    }
}

extension LogSource {
    package var title: String {
        switch self {
        case .github: "GitHub and pull requests"
        case .sessions: "Sessions and agents"
        case .modules: "Modules and Heimdall"
        case .dailyUpdate: "Daily update"
        case .bifrost: "Bifrost"
        }
    }
}
