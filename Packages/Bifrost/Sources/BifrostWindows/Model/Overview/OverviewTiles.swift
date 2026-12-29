// What the tiles of an Overview hold, as plain values (docs/behaviour/overview.md, "The tiles"):
// every session once, in the tile that says what it needs. TileLayout gives each tile its place,
// and OverviewListView shows them.
import BifrostSessions
import Foundation

// A place in the tiles.
package enum OverviewSpot: Hashable, Sendable {
    // The New session start that waits for the user to trust its folder.
    case trust
    // Any other start, until the session list has its session. It can't be selected.
    case start(Int)
    case row(String)
    case pulls(PullsWaiting.Need)

    // The row ID of the session it's about, or nil.
    package var session: String? {
        if case .row(let id) = self { id } else { nil }
    }

    fileprivate var canSelect: Bool {
        if case .start = self { false } else { true }
    }
}

// The pull requests that need the user, by what they need.
package struct PullsWaiting: Sendable, Equatable {
    package enum Need: Sendable, CaseIterable {
        case review, failedChecks

        package var title: String {
            switch self {
            case .review: "Awaiting review"
            case .failedChecks: "Failed checks"
            }
        }
    }

    package var toReview: Set<String>
    package var failedChecks: Set<String>

    package init(toReview: Set<String> = [], failedChecks: Set<String> = []) {
        self.toReview = toReview
        self.failedChecks = failedChecks
    }

    package func count(_ need: Need) -> Int {
        switch need {
        case .review: toReview.count
        case .failedChecks: failedChecks.count
        }
    }

    package var needs: [Need] { Need.allCases.filter { count($0) > 0 } }
    package var count: Int { toReview.count + failedChecks.count }

    // True when one of them wasn't there before.
    package func hasNews(since old: PullsWaiting) -> Bool {
        !toReview.isSubset(of: old.toReview) || !failedChecks.isSubset(of: old.failedChecks)
    }
}

package struct OverviewTiles: Sendable, Equatable {
    package struct Tile: Sendable, Equatable {
        package let kind: TileKind
        // From top to bottom.
        package var spots: [OverviewSpot]
        // The number in its heading.
        package var count: Int
    }

    // In the order of TileKind, without the empty ones.
    package private(set) var tiles: [Tile]

    // The rows keep their order in a tile, but for two. Of the ones that need attention, the
    // longest wait comes first, so a new one never pushes another down, and the newest response
    // is on top. A start leads its tile, as the user has just made it.
    package init(
        rows: [SessionRow], starting: [StartingSession] = [], pulls: PullsWaiting? = nil,
        arePullsDismissed: Bool = false
    ) {
        var spots = Dictionary(grouping: rows) { TileKind($0.group) }.mapValues { rows in
            rows.map { OverviewSpot.row($0.sessionId) }
        }
        func spotsByTime(_ kind: TileKind, _ sorted: ([SessionRow]) -> [SessionRow]) {
            let rows = sorted(rows.filter { TileKind($0.group) == kind })
            if !rows.isEmpty { spots[kind] = rows.map { .row($0.sessionId) } }
        }
        spotsByTime(.attention, \.longestWaitFirst)
        spotsByTime(.newResponse, \.newestFirst)
        let starts = StartingSession.shown(starting, rows: rows)
        spots[.working, default: []].insert(
            contentsOf: starts.filter { $0.refused == nil }.map { .start($0.id) }, at: 0)
        // There's only ever one.
        if starts.contains(where: { $0.refused != nil }) {
            spots[.attention, default: []].insert(.trust, at: 0)
        }
        let needs = (pulls?.needs ?? []).map(OverviewSpot.pulls)
        spots[arePullsDismissed ? .dismissed : .pulls, default: []].append(contentsOf: needs)
        tiles = TileKind.allCases.compactMap { kind in
            guard let spots = spots[kind], !spots.isEmpty else { return nil }
            return Tile(
                kind: kind, spots: spots,
                count: kind == .pulls ? pulls?.count ?? 0 : spots.count)
        }
    }

    // These tiles as they are, with what has come into Needs attention in new. That goes under what
    // waits there already and is gone from the tile it was in. The numbers are those of new.
    package func taking(attentionOf new: OverviewTiles) -> OverviewTiles {
        let waiting = self[.attention]?.spots ?? []
        let arrived = (new[.attention]?.spots ?? []).filter { !waiting.contains($0) }
        guard !arrived.isEmpty else { return self }
        var result = self
        result.tiles = TileKind.allCases.compactMap { kind in
            let spots =
                kind == .attention
                ? waiting + arrived
                : (self[kind]?.spots ?? []).filter { !arrived.contains($0) }
            return spots.isEmpty
                ? nil : Tile(kind: kind, spots: spots, count: new[kind]?.count ?? 0)
        }
        return result
    }

    package subscript(_ kind: TileKind) -> Tile? { tiles.first { $0.kind == kind } }

    // What the arrow keys go through.
    package var spots: [OverviewSpot] { tiles.flatMap(\.spots).filter(\.canSelect) }

    // What the keys for the next alert go through.
    package var alerts: [OverviewSpot] {
        [.attention, .newResponse, .pulls].flatMap { self[$0]?.spots ?? [] }
    }

    package func kind(of spot: OverviewSpot) -> TileKind? {
        tiles.first { $0.spots.contains(spot) }?.kind
    }

    // Where the selection goes when spot leaves its tile: the next one there, or the one before
    // when it was the last. nil when it was the only one, and for the pull requests, which all go
    // at once.
    package func neighbour(of spot: OverviewSpot) -> OverviewSpot? {
        if case .pulls = spot { return nil }
        guard let spots = tiles.first(where: { $0.spots.contains(spot) })?.spots,
            let place = spots.firstIndex(of: spot)
        else { return nil }
        let others = spots[(place + 1)...] + spots[..<place].reversed()
        return others.first { $0.session != nil || $0 == .trust }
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

    // By the time their age counts from. Those of the same time keep their order, and one without
    // a time comes last.
    package var longestWaitFirst: [SessionRow] { byTime { $0 } }
    package var newestFirst: [SessionRow] { byTime { -$0 } }

    private func byTime(_ order: (Int) -> Int) -> [SessionRow] {
        enumerated()
            .map { (time: $1.waitsSince.map(order) ?? .max, place: $0, row: $1) }
            .sorted { ($0.time, $0.place) < ($1.time, $1.place) }
            .map(\.row)
    }
}

extension SessionRow {
    // Since when it waits for the user, as far as that's known.
    fileprivate var waitsSince: Int? { activity.since ?? alert.since }

    // True when Bifrost has a chat for the session, or knows the terminal it runs in.
    package var canOpen: Bool {
        kind == .external ? terminalApp?.isEmpty == false : isOwnedAndNotParked
    }
}
