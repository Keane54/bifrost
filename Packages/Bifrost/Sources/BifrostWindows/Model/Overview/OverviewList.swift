// The one list of an Overview, as plain values (docs/behaviour/overview.md, "The groups"): every
// session once, under a heading that says what it needs. OverviewRowsView draws it, and the Fixed
// layout takes its groups from here too.
import BifrostSessions
import Foundation

// A place in the list.
package enum OverviewSpot: Hashable, Sendable {
    // The heading of a group. It can only be selected while the group is folded.
    case group(SessionGroup)
    // The New session start that waits for the user to trust its folder.
    case trust
    // Any other start, until the session list has its session. It can't be selected.
    case start(Int)
    case row(String)
    case pulls

    // The row ID of the session it's about, or nil.
    package var session: String? {
        switch self {
        case .row(let id): id
        case .group, .trust, .start, .pulls: nil
        }
    }
}

// The pull requests that need the user, by what they need.
package struct PullsWaiting: Sendable, Equatable {
    package var toReview: Set<String>
    package var failedChecks: Set<String>

    package init(toReview: Set<String> = [], failedChecks: Set<String> = []) {
        self.toReview = toReview
        self.failedChecks = failedChecks
    }

    // "2 to review, 1 with failed checks", or nil when none needs them.
    package var text: String? {
        let parts = [
            toReview.isEmpty ? nil : "\(toReview.count) to review",
            failedChecks.isEmpty ? nil : "\(failedChecks.count) with failed checks",
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    // True when one of them wasn't there before.
    package func hasNews(since old: PullsWaiting) -> Bool {
        !toReview.isSubset(of: old.toReview) || !failedChecks.isSubset(of: old.failedChecks)
    }
}

package struct OverviewList: Sendable, Equatable {
    package struct Section: Sendable, Equatable {
        package let group: SessionGroup
        // From top to bottom, also while it's folded.
        package var spots: [OverviewSpot]
        package var isFolded = false
    }

    // In the order of SessionGroup, without the empty ones.
    package private(set) var sections: [Section]

    // The rows keep their order within a group, but for two. Of the ones that ask, the longest wait
    // comes first, so a new one never pushes another down, and the newest response is on top. A
    // start leads its group, as the user has just made it, and the pull requests come last.
    package init(
        rows: [SessionRow], starting: [StartingSession] = [], pulls: PullsWaiting? = nil,
        arePullsDismissed: Bool = false, folded: Set<SessionGroup> = []
    ) {
        var spots = Dictionary(grouping: rows, by: \.group).mapValues { rows in
            rows.map { OverviewSpot.row($0.sessionId) }
        }
        spots[.attention] = Self.byTime(rows, .attention) { $0 }
        spots[.newResponse] = Self.byTime(rows, .newResponse) { -$0 }
        let starts = StartingSession.shown(starting, rows: rows)
        spots[.working, default: []].insert(
            contentsOf: starts.filter { $0.refused == nil }.map { .start($0.id) }, at: 0)
        // There's only ever one.
        if starts.contains(where: { $0.refused != nil }) {
            spots[.attention, default: []].insert(.trust, at: 0)
        }
        if pulls?.text != nil {
            spots[arePullsDismissed ? .dismissed : .attention, default: []].append(.pulls)
        }
        sections = SessionGroup.allCases.compactMap { group in
            guard let spots = spots[group], !spots.isEmpty else { return nil }
            return Section(group: group, spots: spots, isFolded: folded.contains(group))
        }
    }

    // The ones of a group by the time their age counts from. One without a time comes last.
    private static func byTime(
        _ rows: [SessionRow], _ group: SessionGroup, order: (Int) -> Int
    ) -> [OverviewSpot] {
        rows.enumerated().filter { $0.element.group == group }
            .map { place, row in
                (time: row.waitsSince.map(order) ?? .max, place: place, id: row.sessionId)
            }
            .sorted { ($0.time, $0.place) < ($1.time, $1.place) }
            .map { .row($0.id) }
    }

    // What the arrow keys go through: the rows, and the heading of a folded group in their place.
    package var spots: [OverviewSpot] {
        sections.flatMap { section in
            section.isFolded
                ? [.group(section.group)]
                : section.spots.filter(Self.canSelect)
        }
    }

    // The first of the group that can be selected.
    package func first(in group: SessionGroup) -> OverviewSpot? {
        sections.first { $0.group == group }?.spots.first(where: Self.canSelect)
    }

    private static func canSelect(_ spot: OverviewSpot) -> Bool {
        if case .start = spot { false } else { true }
    }

    // What the keys for the next alert go through, folded or not.
    package var alerts: [OverviewSpot] {
        sections.filter { [.attention, .error, .newResponse].contains($0.group) }
            .flatMap(\.spots)
    }

    package func group(of spot: OverviewSpot) -> SessionGroup? {
        if case .group(let group) = spot { return group }
        return sections.first { $0.spots.contains(spot) }?.group
    }

    // Where the selection goes when spot leaves its group: the next one there, or the one before
    // when it was the last. nil when it was the only one.
    package func neighbour(of spot: OverviewSpot) -> OverviewSpot? {
        guard let section = sections.first(where: { $0.spots.contains(spot) }), !section.isFolded,
            let place = section.spots.firstIndex(of: spot)
        else { return nil }
        let others = section.spots[(place + 1)...] + section.spots[..<place].reversed()
        return others.first(where: Self.canSelect)
    }
}

extension SessionRow {
    // Since when it waits for the user, as far as that's known.
    fileprivate var waitsSince: Int? { activity.since ?? alert.since }

    // True when Bifrost has a chat for the session, or knows the terminal it runs in.
    package var canOpen: Bool {
        kind == .external ? terminalApp?.isEmpty == false : isOwnedAndNotParked
    }

    // A question with choices is answered in the session, and anything else is just opened.
    package var openLabel: String {
        guard group == .attention, case .questions(let questions)? = activity.request,
            questions.contains(where: { !$0.choices.isEmpty })
        else { return "Open" }
        return "Answer"
    }
}

extension [SessionRow] {
    // By name, as English does it: case and accents don't count, and s2 comes before s10.
    package var byName: [SessionRow] {
        enumerated().sorted { one, two in
            let order = one.element.name.compare(
                two.element.name, options: [.caseInsensitive, .diacriticInsensitive, .numeric],
                locale: Locale(identifier: "en"))
            return order == .orderedSame ? one.offset < two.offset : order == .orderedAscending
        }.map(\.element)
    }
}
