// The categories of an Overview, in the order of their places (docs/behaviour/overview.md, "The
// tiles").
import BifrostSessions

package enum TileKind: String, Sendable, CaseIterable {
    case attention, newResponse, working, pulls, idle, parked, dismissed

    // The ones that are beside each other, from top to bottom.
    static let bands: [[TileKind]] = [
        [.attention], [.newResponse, .working], [.pulls, .idle, .parked, .dismissed],
    ]
    // As folder tabs they're in one row, with what may need you before what doesn't.
    static let tabs: [TileKind] = [
        .attention, .newResponse, .pulls, .working, .idle, .parked, .dismissed,
    ]

    package init(_ group: SessionGroup) {
        self =
            switch group {
            case .attention, .error: .attention
            case .newResponse: .newResponse
            case .working: .working
            case .idle: .idle
            case .parked: .parked
            case .dismissed: .dismissed
            }
    }

    package var title: String {
        switch self {
        case .attention: SessionGroup.attention.title
        case .newResponse: SessionGroup.newResponse.title
        case .working: SessionGroup.working.title
        case .pulls: "Pull requests"
        case .idle: SessionGroup.idle.title
        case .parked: SessionGroup.parked.title
        case .dismissed: SessionGroup.dismissed.title
        }
    }

    // Reading all responses at once, or dismissing all pull requests.
    package var hasButtonForAll: Bool { self == .newResponse || self == .pulls }
    package var textForAll: String { self == .pulls ? "Dismiss all" : "Mark all as read" }
}
