// What a finished CI fix meets on GitHub when it isn't plainly still needed (docs/behaviour/
// reviews.md, "CI"). The fix is real work, so it's only dropped when the PR closed or the user
// turned the fixes off. Each way gets one line in the Event log, since no card or question says it.
import Foundation

// Why a finished fix is kept as out of date rather than pushed: the failure it was for is over.
package enum CIUnused: Sendable, Equatable {
    // The commit passed.
    case passed
    // The PR has a newer commit.
    case moved

    package func eventLine(for pr: PRKey) -> String {
        let why =
            switch self {
            case .passed: "CI on \(pr.text) passed before its fix was ready"
            case .moved: "\(pr.text) has new commits"
            }
        return "Reviews: \(why), so Bifrost kept the CI fix and didn't push it."
    }
}

// Why a finished fix is dropped.
package enum CIDropped: Sendable, Equatable {
    case closed
    // "Fix failing CI automatically" went off while the round ran.
    case turnedOff
    // The PR isn't the user's any more, or comes from a fork.
    case notYours
    // The PR isn't open and its branch is gone from GitHub, so nobody can say whether the fix of a
    // round that was pushing when Bifrost quit was on it.
    case branchGone

    package func eventLine(for pr: PRKey) -> String {
        let why =
            switch self {
            case .closed: "the pull request isn't open"
            case .turnedOff: "\"Fix failing CI automatically\" is off"
            case .notYours: "Bifrost can't push to its branch"
            case .branchGone: "its branch isn't on GitHub any more"
            }
        return "Reviews: Bifrost dropped the CI fix for \(pr.text) because \(why)."
    }
}
