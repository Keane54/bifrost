// What the Event log keeps on disk (docs/behaviour/panels.md, "On disk"): Bifrost's own lines and
// records of the last 14 days, so you can still see why something went wrong after a restart. The
// events of the sessions stay in memory, and so does what a module logs, as Bifrost can't know
// what's in it.
import BifrostFoundation

package struct SavedLog: Sendable, Equatable, Codable {
    // How long an entry stays, in milliseconds.
    package static let age = 14 * 24 * 3600 * 1000

    package struct Entry: Sendable, Equatable, Codable {
        package var at: Int
        // A line has its text and where it comes from, and a record has the other two.
        package var line: String?
        package var source: LogSource?
        package var about: LogSubject?
        package var record: LogRecord?
        package var run: LogRun?
    }

    package var version = 1
    package var entries: [Entry]

    package init(entries: [Entry]) {
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey { case version, entries }

    // An entry that this Bifrost can't read, for example one of a newer version, is left out.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        entries = try values.decode([Lenient<Entry>].self, forKey: .entries).compactMap(\.decoded)
    }
}

extension SavedLog.Entry {
    // nil for an entry that stays in memory.
    init?(_ entry: LogEntry) {
        switch entry.kind {
        case .event: return nil
        case .notice where entry.source == .modules: return nil
        case .notice(let text):
            self.init(at: entry.at, line: text, source: entry.source, about: entry.about)
        case .record(var record, let run):
            // The detail of a module's can be something it wrote, or the agent of its job.
            if record.keepsDetailInMemory || entry.source == .modules { record.detail = nil }
            self.init(at: entry.at, record: record, run: run)
        }
    }

    // The entry with its number in the log of now, or nil when it holds nothing. Its texts go
    // through the same steps again, as the file could have been changed.
    func entry(seq: Int) -> LogEntry? {
        if let record {
            return LogEntry(
                seq: seq, id: seq, at: at, record: record.safe, run: run ?? LogRun(first: at))
        }
        guard let line else { return nil }
        return LogEntry(
            seq: seq, at: at, notice: LogRecord.safe(line), from: source ?? .bifrost, about: about)
    }
}
