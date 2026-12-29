import BifrostSessions

// The groups of the sessions column: the ones of an Overview (OverviewList), without the pull
// requests. The user approved the line under a name on 26 December 2026.

// A line of a group: a session of the list, or a New session start that isn't listed yet.
package enum FixedItem: Sendable, Equatable {
    case row(SessionRow)
    case starting(StartingSession)
}

package struct FixedSessionGroup: Sendable, Equatable {
    package var group: SessionGroup
    package var items: [FixedItem]

    package init(group: SessionGroup, items: [FixedItem]) {
        self.group = group
        self.items = items
    }
}

package enum FixedSessionGroups {
    // Each group has its rows in the order the Overview has them in.
    package static func groups(_ rows: [SessionRow], starting: [StartingSession])
        -> [FixedSessionGroup]
    {
        func item(_ spot: OverviewSpot) -> FixedItem? {
            switch spot {
            case .row(let id): rows.first { $0.sessionId == id }.map(FixedItem.row)
            case .trust: starting.first { $0.refused != nil }.map(FixedItem.starting)
            case .start(let id): starting.first { $0.id == id }.map(FixedItem.starting)
            case .group, .pulls: nil
            }
        }
        return OverviewList(rows: rows, starting: starting).sections.map {
            FixedSessionGroup(group: $0.group, items: $0.spots.compactMap(item))
        }
    }

    // The header of a group, with how many lines it holds: "Working (3)".
    package static func title(_ group: FixedSessionGroup) -> String {
        "\(group.group.title) (\(group.items.count))"
    }

    // The line under a session's name: what it asks or does, in the words of the Overview, and its
    // project where the group's title already says that.
    package static func subtitle(_ row: SessionRow, now: Int) -> String {
        switch row.group {
        case .attention, .working, .dismissed: ActivityWords.of(row, now: now).text
        case .error, .newResponse, .idle, .parked: OverviewFormat.projectLabel(row.cwd)
        }
    }
}
