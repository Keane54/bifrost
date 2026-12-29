import BifrostSessions

// The groups of the sessions column: every session under the one that says what it needs, as in
// the tiles of an Overview (OverviewTiles). The user approved the line under a name on
// 26 December 2026.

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
    // The longest wait and the newest response come first, and the others keep the order of rows.
    // A start leads its group, as the user has just made it.
    package static func groups(_ rows: [SessionRow], starting: [StartingSession])
        -> [FixedSessionGroup]
    {
        let starts = StartingSession.shown(starting, rows: rows)
        return SessionGroup.allCases.compactMap { group in
            var inGroup = rows.filter { $0.group == group }
            var first: [StartingSession] = []
            switch group {
            case .attention:
                inGroup = inGroup.longestWaitFirst
                first = starts.filter { $0.refused != nil }
            case .newResponse: inGroup = inGroup.newestFirst
            case .working: first = starts.filter { $0.refused == nil }
            case .error, .idle, .dismissed, .parked: break
            }
            let items = first.map(FixedItem.starting) + inGroup.map(FixedItem.row)
            return items.isEmpty ? nil : FixedSessionGroup(group: group, items: items)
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
