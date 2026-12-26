// What the Event log panel shows (docs/behaviour/panels.md, The Event log panel): how bad, where
// from, one session or pull request, and a search. They all have to fit, so "Errors" with "GitHub
// and pull requests" shows only the errors of GitHub.
import BifrostFoundation
import Foundation

package struct LogFilter: Equatable, Sendable {
    // Problems are warnings and errors. A panel starts there, as the events of a busy session are
    // nearly always what's in the way.
    package enum Level: Int, Sendable, CaseIterable {
        case everything, problems, errors

        package var title: String {
            switch self {
            case .everything: "Everything"
            case .problems: "Problems"
            case .errors: "Errors"
            }
        }

        // The count at the end of the bar.
        package func count(_ number: Int) -> String {
            let word =
                switch self {
                case .everything: "event"
                case .problems: "problem"
                case .errors: "error"
                }
            return number == 1 ? "1 \(word)" : "\(number) \(word)s"
        }

        fileprivate var least: LogSeverity {
            switch self {
            case .everything: .info
            case .problems: .warning
            case .errors: .error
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
            guard entry.severity >= level.least, source == nil || entry.source == source,
                about == nil || entry.about == about
            else { return false }
            guard !words.isEmpty else { return true }
            let text = Self.searched(entry, names: names)
            return words.allSatisfy {
                text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    // Every word that the row or its details show.
    private static func searched(_ entry: LogEntry, names: [String: String]) -> String {
        var texts = [LogView.text(entry)]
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
