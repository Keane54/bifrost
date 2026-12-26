// The lines above the table with their texts, ready to draw. A line is only made again when
// something in it changed, so a minute that passes redraws only the lines with an age.
import BifrostSessions

package enum OverviewTopItem: Sendable, Equatable {
    case heading(Heading)
    case ask(Ask)
    case pulls(String, isSelected: Bool)
    case recent(Recent)
    // When the Mac slept.
    case note(String)

    package struct Heading: Sendable, Equatable {
        package var title: String
        package var detail: String
        // nil for a heading that can't be selected.
        package var spot: OverviewSpot?
        package var isSelected = false
    }

    package struct Ask: Sendable, Equatable {
        package var ask: OverviewTop.Ask
        package var age: String
        // From three on, only the selected one shows its choices and its button.
        package var isFull: Bool
        package var isSelected: Bool
    }

    package struct Recent: Sendable, Equatable {
        package struct Part: Sendable, Equatable {
            package var text: String
            package var isBad = false
        }

        package struct Line: Sendable, Equatable, Identifiable {
            package var id: Int
            package var time: String
            package var text: String?
            package var state: Part
        }

        package var id: String
        package var name: String
        package var parts: [Part]
        package var count: String
        // The events, while the line is open.
        package var lines: [Line]?
        package var isSelected: Bool
    }

    // What the view of the line is kept under.
    package enum Key: Hashable, Sendable {
        case needs, slept
        case spot(OverviewSpot)
    }

    package var key: Key {
        switch self {
        case .heading(let heading): heading.spot.map(Key.spot) ?? .needs
        case .ask(let ask): .spot(ask.ask.spot)
        case .pulls: .spot(.pulls)
        case .recent(let recent): .spot(.recentSession(recent.id))
        case .note: .slept
        }
    }

    // spot is the selected line, open the sessions whose events show.
    package static func items(
        _ top: OverviewTop, spot: OverviewSpot?, open: Set<String>, now: Int
    ) -> [OverviewTopItem] {
        var items: [OverviewTopItem] = []
        if top.count > 0 {
            items.append(
                .heading(Heading(title: "Requires attention", detail: "(\(top.count))")))
        }
        for ask in top.asks {
            let isSelected = spot == ask.spot
            items.append(
                .ask(
                    Ask(
                        ask: ask,
                        age: ask.since.map { ActivityWords.length($0, now) } ?? "",
                        isFull: top.asks.count < 3 || isSelected, isSelected: isSelected)))
        }
        if let pulls = top.pulls { items.append(.pulls(pulls, isSelected: spot == .pulls)) }
        guard let recent = top.recent else { return items }
        items.append(
            .heading(
                Heading(
                    title: "Recent activity", detail: "(\(length(recent.away)))", spot: .recent,
                    isSelected: spot == .recent)))
        for session in recent.sessions {
            items.append(
                .recent(
                    Recent(
                        session, isOpen: open.contains(session.id),
                        isSelected: spot == .recentSession(session.id), now: now)))
        }
        if !recent.asleep.isEmpty {
            let spans = recent.asleep.map {
                "from \(TimeText.clockOrDay($0.from, now: now)) to "
                    + TimeText.clockOrDay($0.to, now: now)
            }
            items.append(.note("Mac asleep " + spans.joined(separator: ", ")))
        }
        return items
    }

    // "4h", or "45m" for less than an hour.
    private static func length(_ span: RecentActivity.Span) -> String {
        let minutes = Int(span.length.components.seconds / 60)
        return minutes < 60 ? "\(minutes)m" : "\((minutes + 30) / 60)h"
    }
}

extension OverviewTopItem.Recent {
    // The agents by their number, then the last thing the session itself did.
    init(_ session: RecentActivity.Session, isOpen: Bool, isSelected: Bool, now: Int) {
        id = session.id
        name = session.name
        self.isSelected = isSelected
        let events = session.events
        let agents = events.filter { $0.agent != nil }
        let finished = agents.count { $0.kind == .finished }
        let failed = agents.count { $0.kind == .failed || $0.kind == .error }
        parts = []
        if finished > 0 {
            parts.append(Part(text: "\(finished) \(finished == 1 ? "agent" : "agents") finished"))
        }
        if failed > 0 {
            let noun = finished > 0 ? "" : failed == 1 ? " agent" : " agents"
            parts.append(Part(text: "\(failed)\(noun) failed", isBad: true))
        }
        if let last = events.last(where: { $0.agent == nil }) {
            let word = Self.word(last.kind)
            parts.append(
                Part(
                    text: (parts.isEmpty ? word.text : word.text.lowercased())
                        + " at \(TimeText.clockOrDay(last.at, now: now))", isBad: word.isBad))
        }
        count = events.count == 1 ? "1 event" : "\(events.count) events"
        lines = isOpen
            ? events.map {
                Line(
                    id: $0.id, time: TimeText.clockOrDay($0.at, now: now),
                    text: $0.agent ?? $0.text,
                    state: Self.word($0.kind))
            } : nil
    }

    private static func word(_ kind: RecentActivity.Kind) -> Part {
        switch kind {
        case .finished: Part(text: "Finished")
        case .failed: Part(text: "Failed", isBad: true)
        case .error: Part(text: "Error", isBad: true)
        case .interrupted: Part(text: "Interrupted")
        case .question: Part(text: "Question")
        case .approval: Part(text: "Requires approval")
        }
    }
}
