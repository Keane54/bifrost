// How a pull request stands on GitHub, for its badge (docs/behaviour/review-window.md, "Open,
// draft, merged or closed").
import BifrostReviews

package enum PRBadge: Hashable, Sendable, CaseIterable {
    case open, draft, merged, closed

    package init(_ state: PRLifecycle, isDraft: Bool) {
        self =
            switch state {
            case .open: isDraft ? .draft : .open
            case .merged: .merged
            case .closed: .closed
            }
    }

    package var title: String {
        switch self {
        case .open: "Open"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }
}
