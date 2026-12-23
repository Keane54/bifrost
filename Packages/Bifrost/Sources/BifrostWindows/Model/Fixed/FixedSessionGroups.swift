import BifrostSessions

// The groups of the sessions column, so the sessions that need you are always first. Parked is
// the plan's addition to the mockup and waits for the user's approval, as do the group rules.

package enum FixedGroup: Sendable, CaseIterable {
    case needsYou, working, idle, parked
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
    // The groups in FixedGroup order, leaving out the empty ones. Needs you holds the error rows
    // as well, the starts lead Working, or Needs you while they wait for the user's trust, and the
    // rows keep the order they came in. A start whose row is already listed is left out, so it
    // never shows twice.
    package static func groups(_ rows: [SessionRow], starting: [StartingSession])
        -> [FixedSessionGroup]
    {
        let starts = StartingSession.shown(starting, rows: rows)
        var items: [FixedGroup: [FixedItem]] = [
            .needsYou: starts.filter { $0.refused != nil }.map(FixedItem.starting),
            .working: starts.filter { $0.refused == nil }.map(FixedItem.starting),
        ]
        for row in rows { items[group(of: row.state), default: []].append(.row(row)) }
        return FixedGroup.allCases.compactMap { group in
            guard let list = items[group], !list.isEmpty else { return nil }
            return FixedSessionGroup(group: group, items: list)
        }
    }

    // The header of a group, with how many lines it holds: "Working · 3".
    package static func title(_ group: FixedSessionGroup) -> String {
        FixedTexts.groupTitle(name(of: group.group), count: group.items.count)
    }

    // The line under a session's name: what it's waiting for when it needs you or has an error,
    // else its project.
    package static func subtitle(_ row: SessionRow) -> String {
        if group(of: row.state) == .needsYou, let waiting = row.waitingFor, !waiting.isEmpty {
            return waiting
        }
        return OverviewFormat.projectLabel(row.cwd)
    }

    private static func group(of state: SessionState) -> FixedGroup {
        switch state {
        case .needsYou, .error: .needsYou
        case .working: .working
        case .idle: .idle
        case .parked: .parked
        }
    }

    private static func name(of group: FixedGroup) -> String {
        switch group {
        case .needsYou: FixedTexts.needsYou
        case .working: FixedTexts.working
        case .idle: FixedTexts.idle
        case .parked: FixedTexts.parked
        }
    }
}
