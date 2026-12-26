import Foundation

// What finished, failed or asked in the sessions, as Bifrost heard it, for the recent activity. It
// keeps the newest events of this run in memory and is never written anywhere.
struct ActivityHistory: Sendable {
    static let maxEvents = 1000
    // The longest text of an event.
    static let textMax = 120

    private struct Entry: Sendable {
        var rowId: String
        var name: String
        var event: RecentActivity.Event
    }

    private var entries: [Entry] = []
    private var lastId = 0

    mutating func add(
        _ rowId: String, name: String, at: Int, _ kind: RecentActivity.Kind,
        agent: String? = nil, text: String? = nil
    ) {
        lastId += 1
        let event = RecentActivity.Event(
            id: lastId, at: at, kind: kind, agent: agent, text: text.flatMap(Self.line))
        entries.append(Entry(rowId: rowId, name: name, event: event))
        if entries.count > Self.maxEvents {
            entries.removeFirst(entries.count - Self.maxEvents)
        }
    }

    // A turn that ended on a question isn't finished. The list only says so a moment after the
    // turn's end, which is in here as finished by then.
    mutating func addQuestion(_ rowId: String, name: String, at: Int, text: String?) {
        let last = entries.lastIndex { $0.rowId == rowId && $0.event.agent == nil }
        if let last, entries[last].event.kind == .finished, entries[last].event.at == at {
            entries.remove(at: last)
        }
        add(rowId, name: name, at: at, .question, text: text)
    }

    // The turn that ended then was stopped. The end of it came first, looking like any other.
    mutating func interrupt(_ rowId: String, at: Int) {
        guard
            let last = entries.lastIndex(where: {
                $0.rowId == rowId && $0.event.agent == nil && $0.event.at == at
            }), entries[last].event.kind == .finished
        else { return }
        entries[last].event.kind = .interrupted
    }

    // The reason of an error can come a moment after the error itself.
    mutating func explainError(_ rowId: String, _ text: String?) {
        guard let text,
            let index = entries.lastIndex(where: { $0.rowId == rowId && $0.event.agent == nil }),
            entries[index].event.kind == .error, entries[index].event.text == nil
        else { return }
        entries[index].event.text = Self.line(text)
    }

    mutating func forget(_ rowId: String) { entries.removeAll { $0.rowId == rowId } }

    // The events of a time away, or nil with none. A session that asks comes first, then one with
    // an error or a failed agent, then the one with the newest event.
    func recent(
        _ away: RecentActivity.Span, asleep: [RecentActivity.Span], names: [String: String]
    ) -> RecentActivity? {
        let heard = entries.filter { (away.from...away.to).contains($0.event.at) }
        guard !heard.isEmpty else { return nil }
        let sessions = Dictionary(grouping: heard, by: \.rowId).map { rowId, entries in
            RecentActivity.Session(
                id: rowId, name: names[rowId] ?? entries.last?.name ?? "",
                events: entries.map(\.event).sorted { ($0.at, $0.id) < ($1.at, $1.id) })
        }
        return RecentActivity(
            away: away, asleep: asleep,
            sessions: sessions.sorted {
                (rank($0), -($0.events.last?.at ?? 0), $0.id)
                    < (rank($1), -($1.events.last?.at ?? 0), $1.id)
            })
    }

    private func rank(_ session: RecentActivity.Session) -> Int {
        let kinds = session.events.map(\.kind)
        if kinds.last == .question || kinds.last == .approval { return 0 }
        return kinds.contains { $0 == .error || $0 == .failed } ? 1 : 2
    }

    // The first line, cut.
    private static func line(_ text: String) -> String? {
        ActivityText.prose(
            text.split(whereSeparator: \.isNewline).first.map(String.init), max: textMax)
    }
}
