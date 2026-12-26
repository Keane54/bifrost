// The state of Reviews and the rows of now, for the Reviews panel and the PR Workspace. The shell
// makes it from the settings and the Reviews services.
import BifrostFoundation
import BifrostReviews
import Foundation

package struct ReviewsSnapshot: Sendable, Equatable {
    package enum Phase: Sendable, Equatable {
        // Watch GitHub is off.
        case off
        // Watch GitHub is on, and the watcher does not run yet: the store opens, or Bifrost
        // still looks for claude.
        case starting
        // Watch GitHub is on, and Bifrost found no claude, so Reviews does not start in this run.
        case noClaude
        // The store did not open: another copy of Bifrost runs Reviews, or the saved state has
        // another version. Reviews does nothing on GitHub.
        case refused(ReviewsStoreError)
        // The watcher runs.
        case on
    }

    package static let checkingText = "Checking GitHub\u{2026}"
    package static let noClaudeText =
        "Reviews needs Claude Code, and Bifrost can't find it. Install it, then open Bifrost again."

    package var phase: Phase
    package var toReview: [ReviewRow]
    package var mine: [ReviewRow]
    // The PRs you've reviewed, kept until you clear them: the open ones, and the ones that merged
    // or closed (ReviewsWatcher.reviewed and closed).
    package var reviewed: [ReviewRow]
    package var closed: [ReviewRow]
    // The reason of the last poll, when it failed.
    package var problem: GitHubError?
    // The time of the last good poll, or nil before the first one.
    package var lastPoll: Date?
    // What the last good poll's answer lacks.
    package var gaps: PollAnswer.Gaps
    // True while the user has to say whether Bifrost goes on pushing merges by itself
    // (ReviewsState.asksAboutPushes).
    package var asksAboutPushes: Bool
    // True until the user turns on "Address comments on my PRs automatically" in this app with its
    // confirm.
    package var needsConsent: Bool
    // The Row flash setting.
    package var rowFlash: Bool
    // The repositories whose clone needs the trust of the user, with the count of their PRs
    // (RepoSetup.needsTrust).
    package var needsTrust: [RepoName: Int]
    // True while a refresh that the user asked for with a click runs (ReviewsWatcher.refreshing).
    package var refreshing: Bool

    package init(
        phase: Phase, toReview: [ReviewRow] = [], mine: [ReviewRow] = [],
        reviewed: [ReviewRow] = [], closed: [ReviewRow] = [], problem: GitHubError? = nil,
        lastPoll: Date? = nil, gaps: PollAnswer.Gaps = PollAnswer.Gaps(),
        needsConsent: Bool = false, rowFlash: Bool = true, needsTrust: [RepoName: Int] = [:],
        refreshing: Bool = false, asksAboutPushes: Bool = false
    ) {
        self.phase = phase
        self.toReview = toReview
        self.mine = mine
        self.reviewed = reviewed
        self.closed = closed
        self.problem = problem
        self.lastPoll = lastPoll
        self.gaps = gaps
        self.needsConsent = needsConsent
        self.rowFlash = rowFlash
        self.needsTrust = needsTrust
        self.refreshing = refreshing
        self.asksAboutPushes = asksAboutPushes
    }
}
