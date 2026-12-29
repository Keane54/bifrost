// What finished, failed or asked in the sessions, as Bifrost heard it, for the list of Selected
// Item. It keeps the newest events of this run in memory and is never written anywhere.
struct ActivityHistory: Sendable, Equatable {
    static let maxEvents = 1000
    // As much of a response as a tooltip has room for.
    static let responseMax = 500

    private struct Entry: Sendable, Equatable {
        var rowId: String
        var event: SessionEvent
    }

    private var entries: [Entry] = []
    private var lastId = 0

    mutating func add(
        _ rowId: String, at: Int, _ kind: SessionEvent.Kind, agent: SessionAgent? = nil,
        text: String? = nil
    ) {
        lastId += 1
        let event = SessionEvent(id: lastId, at: at, kind: kind, agent: agent, text: text)
        entries.append(Entry(rowId: rowId, event: event))
        if entries.count > Self.maxEvents {
            entries.removeFirst(entries.count - Self.maxEvents)
        }
    }

    // A turn that ended on a question isn't finished. The list only says so a moment after the
    // turn's end, which is in here as finished by then.
    mutating func addQuestion(_ rowId: String, at: Int, text: String?) {
        let last = entries.lastIndex { $0.rowId == rowId && $0.event.agent == nil }
        if let last, entries[last].event.kind == .finished, entries[last].event.at == at {
            entries.remove(at: last)
        }
        add(rowId, at: at, .question, text: text)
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
        entries[index].event.text = text
    }

    mutating func forget(_ rowId: String) { entries.removeAll { $0.rowId == rowId } }

    // Newest first.
    func events(of rowId: String) -> [SessionEvent] {
        entries.filter { $0.rowId == rowId }.map(\.event).sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }
}
