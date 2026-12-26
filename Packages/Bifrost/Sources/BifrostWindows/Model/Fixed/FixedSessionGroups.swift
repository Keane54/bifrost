import BifrostSessions

// The groups of the sessions column, so the sessions that need you are always first. Requires
// attention has the same sessions as in an Overview. The user approved the groups and the line
// under a name on 26 December 2026.

package enum FixedGroup: Sendable, CaseIterable {
    case needsYou, error, finished, working, idle, parked
}

// A line of a group: a session of the list, or a New session start that isn't listed yet.
package enum FixedItem: Sendable, Equatable {
    case row(SessionRow)
    case starting(StartingSession)
}

package struct FixedSessionGroup: Sendable, Equatable {
    package var group: FixedGroup
    package var items: [FixedItem]

    package init(group: FixedGroup, items: [FixedItem]) {
        self.group = group
        self.items = items
    }
}

package enum FixedSessionGroups {
    // The groups in FixedGroup order, leaving out the empty ones. The starts lead Working, or
    // Requires attention while they wait for the user's trust. Of the sessions that ask, the
    // longest wait comes first, in Finished a red box comes before a yellow one, and other than
    // that the rows keep the order they came in. A start whose row is already listed is left out,
    // so it never shows twice.
    package static func groups(_ rows: [SessionRow], starting: [StartingSession])
        -> [FixedSessionGroup]
    {
        let starts = StartingSession.shown(starting, rows: rows)
        let listed = Dictionary(grouping: rows, by: group)
        func items(_ group: FixedGroup) -> [FixedItem] {
            let rows = listed[group] ?? []
            switch group {
            case .needsYou:
                let asks = OverviewTop(rows: rows).asks.compactMap { ask in
                    rows.first { $0.sessionId == ask.id }
                }
                return starts.filter { $0.refused != nil }.map(FixedItem.starting)
                    + asks.map(FixedItem.row)
            case .finished:
                let red = rows.filter { !$0.alert.isYellow }
                return (red + rows.filter(\.alert.isYellow)).map(FixedItem.row)
            case .working:
                return starts.filter { $0.refused == nil }.map(FixedItem.starting)
                    + rows.map(FixedItem.row)
            case .error, .idle, .parked: return rows.map(FixedItem.row)
            }
        }
        return FixedGroup.allCases.map { FixedSessionGroup(group: $0, items: items($0)) }
            .filter { !$0.items.isEmpty }
    }

    // The header of a group, with how many lines it holds: "Working (3)".
    package static func title(_ group: FixedSessionGroup) -> String {
        FixedTexts.groupTitle(name(of: group.group), count: group.items.count)
    }

    // The line under a session's name: what it asks or does, in the words of the Overview, and its
    // project where the group's title already says that.
    package static func subtitle(_ row: SessionRow, now: Int) -> String {
        switch group(of: row) {
        case .needsYou, .working: ActivityWords.of(row, now: now).text
        case .error, .finished, .idle, .parked: OverviewFormat.projectLabel(row.cwd)
        }
    }

    private static func group(of row: SessionRow) -> FixedGroup {
        if row.asks { return .needsYou }
        switch (row.state, row.activity.state) {
        // A session that ended in the middle of a turn has its error in the activity only.
        case (.error, _), (_, .error?): return .error
        // It has a box as well, but it goes on by itself.
        case (.working, _), (_, .waitingForAgents?): return .working
        case (.needsYou, _): return .finished
        case (.idle, _): return .idle
        case (.parked, _): return .parked
        }
    }

    private static func name(of group: FixedGroup) -> String {
        switch group {
        case .needsYou: FixedTexts.needsYou
        case .error: FixedTexts.error
        case .finished: FixedTexts.finished
        case .working: FixedTexts.working
        case .idle: FixedTexts.idle
        case .parked: FixedTexts.parked
        }
    }
}

extension SessionAlert {
    fileprivate var isYellow: Bool { if case .yellow = self { true } else { false } }
}
