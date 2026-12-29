// A PR you've reviewed, as the reviewed and closed searches of a poll read it
// (docs/behaviour/reviews.md, "The GitHub data"). It carries only what the Reviewed and Closed tabs
// need: your newest verdict, how many commits landed after your review, and whether it's merged or
// closed.
import Foundation

package enum PRClosure: String, Sendable, Equatable {
    case merged, closed
}

// The commits that landed after your review. It's none when there's no review of yours or your
// review is on the head, and unknown when the newest commits don't hold your review's commit,
// after a rewrite or when more than recentCommitsLimit came after it. A review with no readable
// commit is unknown too, even when the head is known, as there's nothing to count from.
package enum CommitsSince: Sendable, Equatable {
    case none, count(Int), unknown
}

package struct YourReview: Sendable, Equatable {
    package var verdict: ReviewVerdict
    // The newest of your submitted reviews in the two lists.
    package var at: Date
    // That review's commit.
    package var commit: String?
    // True when your newest approval or change request was dismissed, so none of them stands.
    package var isDismissed = false
}

// Somebody besides you who has asked for changes in the newest commit.
package struct ChangesWanted: Sendable, Equatable {
    package var by: String
    package var at: Date
}

package struct ReviewedPR: Sendable, Equatable {
    package var key: PRKey
    package var title: String, author: String
    package var updatedAt: Date
    // nil while the PR is open.
    package var closure: PRClosure?
    // When it merged, else when it closed, and nil while it's open.
    package var closedAt: Date?
    // nil when neither list holds a submitted review of yours.
    package var yours: YourReview?
    package var since: CommitsSince
    // nil when GitHub gave none.
    package var target: PRTarget?
    // The head and the newest commits, oldest first, to count again from another review.
    var head: String?
    var recentCommits: [String?]?
    var changes: ChangesWanted?
    // True while yours may only be a reply or a single remark (OutsideReviews.told).
    var isUnsure = false
}

extension ReviewedPR {
    // The same with the review you really gave last, as the poll's was only a reply or a single
    // remark. The verdict stays, as neither gives one.
    func with(_ last: ReviewedVersion) -> ReviewedPR {
        guard let yours else { return self }
        var pr = self
        let real = YourReview(
            verdict: yours.verdict, at: last.at, commit: last.commit.hex,
            isDismissed: yours.isDismissed)
        pr.yours = real
        pr.since = CommitsSince(after: real, head: head, commits: recentCommits)
        return pr
    }
}

// The branch a PR goes into, and the commit it was on.
package struct PRTarget: Sendable, Equatable {
    package var name: BranchName
    package var tip: CommitID

    package init(name: BranchName, tip: CommitID) {
        self.name = name
        self.tip = tip
    }

    init?(_ name: String?, _ tip: String?) {
        guard let name = name.flatMap(BranchName.init), let tip = tip.flatMap(CommitID.init) else {
            return nil
        }
        self.init(name: name, tip: tip)
    }
}

extension PullRequest {
    var target: PRTarget? { PRTarget(baseRef, baseSHA) }
}

extension YourReview {
    // Your review from your reviews in both lists: your opinion (latestOpinionatedReviews) and
    // your latest review (latestReviews). A comment-only review only shows in the second, and a
    // comment after an approval hides the approval there, so it takes both. The verdict is your
    // newest approval or change request. When that was dismissed, or there's none, it's a comment,
    // and isDismissed tells the two apart. So a comment after an approval keeps the approval, as on
    // For review, while the time and the commit are the comment's, so the commits since count from
    // the last time you looked. A pending review isn't submitted, so it doesn't count.
    init?(_ reviews: [ViewerOpinion]) {
        let submitted = reviews.filter { $0.state != .pending && $0.submittedAt != nil }
        guard let newest = Self.newest(submitted), let at = newest.submittedAt else { return nil }
        let decided = Self.newest(submitted.filter { $0.state != .commented })
        verdict =
            switch decided?.state {
            case .approved: .approve
            case .changesRequested: .requestChanges
            default: .comment
            }
        self.at = at
        commit = newest.commit
        isDismissed = decided?.state == .dismissed
    }

    private static func newest(_ reviews: [ViewerOpinion]) -> ViewerOpinion? {
        reviews.max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
    }
}

extension CommitsSince {
    // The commits after your review's commit. commits holds the IDs of the newest commits of the
    // PR, oldest first, and is nil when Bifrost can't read the list. A commit with no readable ID
    // still counts, as it's still a commit.
    init(after yours: YourReview?, head: String?, commits: [String?]?) {
        guard let yours else {
            self = .none
            return
        }
        guard let commit = yours.commit else {
            self = .unknown
            return
        }
        if commit == head {
            self = .none
            return
        }
        guard let commits, let index = commits.lastIndex(of: commit) else {
            self = .unknown
            return
        }
        let after = commits.count - 1 - index
        self = after == 0 ? .none : .count(after)
    }
}
