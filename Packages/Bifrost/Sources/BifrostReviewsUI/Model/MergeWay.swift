// Where a pull request that's ready is merged: in the sheet of the review window, or on GitHub when
// the target has a merge queue or nobody knows whether it has one (docs/behaviour/
// review-window.md, "Merging"). The sheet asks GitHub itself, so this only decides what's offered.
import BifrostFoundation
import BifrostReviews

package enum MergeWay: Sendable, Equatable {
    // Each with what to say about it, if anything.
    case here(String?)
    case onGitHub(String?)

    static let open = "Merge\u{2026}"

    var note: String? {
        switch self {
        case .here(let note), .onGitHub(let note): note
        }
    }

    var button: String {
        switch self {
        case .here: Self.open
        case .onGitHub: "Open on GitHub"
        }
    }

    var goal: OverviewPoint.Goal {
        switch self {
        case .here: .mergePR
        case .onGitHub: .github
        }
    }
}

enum MergeWords {
    static func queue(_ base: String) -> String {
        "\(withoutHiddenCharacters(base)) has a merge queue"
    }
    static let queueUnknown = "Merge queue status unavailable"

    // As the choice in the sheet, and on the button that does it.
    static func method(_ method: MergeMethod) -> String {
        switch method {
        case .merge: "Merge commit"
        case .squash: "Squash and merge"
        case .rebase: "Rebase and merge"
        }
    }

    static func button(_ method: MergeMethod?) -> String {
        switch method {
        case .merge, nil: "Merge"
        case .squash: "Squash and merge"
        case .rebase: "Rebase and merge"
        }
    }
}
