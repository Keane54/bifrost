// One pull request as a poll reads it from GitHub (docs/behaviour/reviews.md, "The GitHub data").
// A For review PR carries no reviews, decisions, threads or comments: those lists are empty.
import BifrostFoundation
import Foundation

package enum ReviewState: String, Sendable, Equatable {
    case approved = "APPROVED", changesRequested = "CHANGES_REQUESTED", commented = "COMMENTED"
    case dismissed = "DISMISSED", pending = "PENDING"
}

package enum ReviewDecision: String, Sendable, Equatable {
    case approved = "APPROVED", changesRequested = "CHANGES_REQUESTED"
    case reviewRequired = "REVIEW_REQUIRED"
}

// Whether the PR merges into its base branch with no conflict, as GitHub tells it. GitHub works
// this out in the background, so a new head or base gives UNKNOWN for a short time.
package enum Mergeable: String, Sendable {
    case mergeable = "MERGEABLE", conflicting = "CONFLICTING", unknown = "UNKNOWN"
}

// What GitHub says about merging the PR now (mergeStateStatus). Only clean lets the Merge button
// show: the PR is approved under the branch rules, its required checks passed and it has no
// conflicts. GitHub works the others out too: behind (the base moved on), blocked (a review or a
// check the rules need), dirty (conflicts), draft (deprecated, a draft PR), hasHooks (clean, with
// pre-receive hooks, on GitHub Enterprise Server), unknown (not worked out yet) and unstable
// (checks that didn't pass).
package enum MergeStatus: String, Sendable {
    case behind = "BEHIND", blocked = "BLOCKED", clean = "CLEAN", dirty = "DIRTY"
    case draft = "DRAFT", hasHooks = "HAS_HOOKS", unknown = "UNKNOWN", unstable = "UNSTABLE"
}

// How GitHub merges a PR, in the order of GitHub's own merge menu. The raw value is GitHub's
// PullRequestMergeMethod.
package enum MergeMethod: String, Sendable, CaseIterable {
    case merge = "MERGE", squash = "SQUASH", rebase = "REBASE"
}

// The merge settings of a repository as the viewer sees them: the methods it allows, in GitHub's
// order, and the method GitHub's own button picks for the viewer (the last one they used, or the
// repository's default).
package struct MergeSettings: Sendable, Equatable {
    package var allowed: [MergeMethod]
    package var viewerDefault: MergeMethod

    package init(allowed: [MergeMethod], viewerDefault: MergeMethod) {
        self.allowed = allowed
        self.viewerDefault = viewerDefault
    }
}

// The combined result of the checks of the latest commit. A PR with no checks has no value.
package enum CIState: Sendable, Equatable {
    // FAILURE or ERROR, also for an optional check.
    case failing
    // PENDING or EXPECTED, or a result for another commit than the head.
    case running
    case passed

    // The state of the head from the combined result of the checks of the latest commit (state)
    // and the ID of that commit. A result of another commit than the head says nothing about the
    // head, so it counts as running. A missing result or an unknown state gives no value, as for
    // a PR with no checks.
    package init?(rollup state: String?, commit: String?, head: String) {
        self.init(Rollup(state: state), onHead: head.isEmpty || commit == head)
    }

    // The same from the checks as they were read. The page of a PR asks this one, so it can't say
    // something else than its row.
    package init?(_ checks: HeadChecks) {
        guard let state = CIState(checks.rollup, onHead: checks.onHead) else { return nil }
        self = state.with(checks.testMerge)
    }

    private init?(_ rollup: Rollup, onHead: Bool) {
        switch rollup {
        case .failing: self = .failing
        case .running: self = .running
        case .passed: self = .passed
        case .absent, .unread: return nil
        }
        if !onHead { self = .running }
    }

    // The state with GitHub's test merge: a pass of the head isn't one while the test merge failed
    // or still runs, just as for an approval (ApproveGuard.refusal(of:)). Any other test merge
    // changes nothing here.
    func with(_ testMerge: TestMerge) -> CIState {
        guard self == .passed, case .made(let rollup) = testMerge else { return self }
        return switch rollup {
        case .failing: .failing
        case .running: .running
        case .passed, .absent, .unread: self
        }
    }
}

package struct PRComment: Sendable, Equatable {
    package var id: NodeID
    package var databaseID: Int
    package var author: Author
    package var body: String
    package var createdAt: Date
    package var url: URL?
    // When somebody last edited it, which only the full read asks for.
    package var editedAt: Date?

    // When it came to say what it says now.
    package var changedAt: Date { max(createdAt, editedAt ?? createdAt) }
}

package struct PRThread: Sendable, Equatable {
    package var id: NodeID
    // What GitHub says about the conversation, or nil when the answer doesn't say.
    package var resolved: Bool?
    package var path: String
    package var line: Int?
    // The review of the first comment of the thread.
    package var reviewID: NodeID?
    package var comments: [PRComment]
    // True when the thread has comments that comments doesn't hold.
    package var commentsCut = false
    // True when the missing ones came first, so nobody knows who opened the thread or in which
    // review. reviewID is nil then.
    package var lacksFirst = false

    // A thread is open until GitHub says otherwise.
    package var isResolved: Bool { resolved ?? false }
}

package struct PRReview: Sendable, Equatable {
    package var id: NodeID
    package var databaseID: Int
    package var author: Author
    package var state: ReviewState
    package var body: String
    package var submittedAt: Date?
    package var commit: String?
    package var url: URL?
    // As PRComment.editedAt.
    package var editedAt: Date?

    // It only says something, about the whole pull request, and gives no opinion.
    package var isComment: Bool { state == .commented && !body.trimmed().isEmpty }
}

// A review of the viewer, for the Approve button: its state, its commit and its time.
package struct ViewerOpinion: Sendable, Equatable {
    package var state: ReviewState
    package var commit: String?
    package var submittedAt: Date?
}

package struct PullRequest: Sendable, Equatable {
    package var key: PRKey
    package var title: String
    package var author: String
    package var isDraft: Bool
    package var additions: Int
    package var deletions: Int
    package var createdAt: Date
    package var updatedAt: Date
    package var reviewDecision: ReviewDecision?
    // The logins of the users and the slugs of the teams with an open review request.
    package var requestedUsers: [String]
    package var requestedTeams: [String]
    // True when the viewer is one of the requested users, so the request is not only a team one.
    package var isDirectRequest: Bool
    // The newest request event for the viewer (a direct request) or for any team (a team request),
    // or the creation time when GitHub gave no event.
    package var requestedAt: Date
    // The newest 30 reviews.
    package var reviews: [PRReview]
    // The latest opinionated review of each reviewer, so a busy PR keeps its newest decisions.
    package var decisions: [PRReview]
    // The newest 20 threads.
    package var threads: [PRThread]
    package var comments: [PRComment]
    package var failedChecks: Int
    package var ci: CIState?
    // The checks of the newest commit: the first 20 on For review, the first 100 on My PRs.
    package var checks: HeadChecks
    package var headRef: String
    package var headSHA: String
    package var baseRef: String
    // The commit of the base branch, or empty when GitHub gave none.
    package var baseSHA: String
    // The merge state. Only a PR of the user reads it; it is nil on For review and when GitHub gave
    // no known state.
    package var mergeable: Mergeable?
    package var isCrossRepository: Bool
    package var viewerPendingReviewID: NodeID?
    // The latest opinion of the viewer: 0 or 1 review. Only a For review PR reads it.
    package var viewerReviews: [ViewerOpinion]
    // The count of the other reviewers whose latest opinion approves the PR. Only a For review PR
    // reads it.
    package var approvals: Int
    // Each flag is true when the list can lack items: GitHub has more items than the query reads,
    // or Bifrost can't read the list (its nodes or its page info). The threads flag also covers
    // the comments of each thread, and the reviews flag covers the decisions. The checks flag is
    // HeadChecks.cut, so it also covers a rollup or a check node that Bifrost can't read.
    package var truncatedThreads: Bool
    package var truncatedReviews: Bool
    package var truncatedComments: Bool
    package var truncatedChecks: Bool
    // What the Merge button needs: what GitHub says about merging the PR now, and the merge
    // settings of its repository. Only a PR of the user reads them, and each is nil when GitHub
    // didn't give it in a form Bifrost can read.
    package var mergeStatus: MergeStatus? = nil
    package var mergeSettings: MergeSettings? = nil
    // You can write to the repository, so you can merge there. Only a PR of the user reads it.
    package var canWrite = false
    // GitHub has older conversations than threads. truncatedThreads is also about the comments of
    // a long one.
    package var hasMoreThreads = false
    // Whether GitHub says that none of the failed checks has to pass (FailedChecksQuery). nil: it
    // isn't known. Only a For review PR has it.
    package var failsOnlyOptional: Bool?
    // GitHub's own ID, which a rename or a move of the repository doesn't change.
    package var id: NodeID?
    package var changedFiles: Int?

    // A failed check stops an agent's review, unless it's known not to be a required one. A failure
    // of the test merge isn't about any single check, so that stops it too.
    package var checksStopReview: Bool { ci == .failing && failsOnlyOptional != true }

    package var url: URL { key.webURL }
}
