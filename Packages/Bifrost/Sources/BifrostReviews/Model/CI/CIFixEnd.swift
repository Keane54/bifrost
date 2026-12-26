// What a finished CI fix meets on GitHub when it isn't plainly still needed (docs/behaviour/
// reviews.md, "CI"). The fix is real work, so it's only dropped when the PR merged or the user
// turned the fixes off. Each way gets one line in the Event log, since no card or question says it.
import Foundation

// Why a finished fix is kept as out of date rather than pushed: the failure it was for is over, or
// the PR closed.
package enum CIUnused: Sendable, Equatable {
    // The commit passed.
    case passed
    // The PR has a newer commit.
    case moved
    // The PR closed without a merge. It can open again, so the fix stays as its other cards do.
    case closed

    package func eventLine(for pr: PRKey) -> String {
        switch self {
        case .passed:
            "Reviews: CI on \(pr.text) passed before its fix was ready, so Bifrost kept the CI fix "
                + "and didn't push it."
        case .moved:
            "Reviews: \(pr.text) has new commits, so Bifrost kept the CI fix and didn't push it."
        // A quit may have cut off its push, so this doesn't say that none went.
        case .closed: "Reviews: \(pr.text) was closed, so Bifrost kept its CI fix."
        }
    }
}

// Why a finished fix is dropped.
package enum CIDropped: Error, Sendable, Equatable {
    case merged
    // "Fix failed checks automatically" went off while the round ran.
    case turnedOff
    // The PR isn't the user's any more, or comes from a fork.
    case notYours
    // The PR merged and its branch is gone from GitHub, so nobody can say whether the fix of a
    // round that was pushing when Bifrost quit was on it.
    case branchGone

    package func eventLine(for pr: PRKey) -> String {
        let why =
            switch self {
            case .merged: "the pull request was merged"
            case .turnedOff: "\"Fix failed checks automatically\" is off"
            case .notYours: "Bifrost can't push to its branch"
            case .branchGone: "its branch isn't on GitHub any more"
            }
        return "Reviews: Bifrost dropped the CI fix for \(pr.text) because \(why)."
    }
}
