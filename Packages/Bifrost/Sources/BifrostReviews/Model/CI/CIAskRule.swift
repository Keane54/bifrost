// Whether Fix with Huginn in Checks can start a CI round now (docs/behaviour/reviews.md, "CI").
// It's the round that a poll starts by itself (CIRule.startsRound), with the same guards and
// limits, for one time and whether or not "Fix failed checks automatically" is on.
import BifrostFoundation
import Foundation

// Why Fix with Huginn can't start a round, or why a click started none.
package enum CIAskOff: Sendable, Equatable {
    case ignored, fork
    // GitHub has more checks than it gives in one page, so nobody knows what else failed.
    case tooMany
    // A round for the checks waits for its turn, or runs.
    case queued, fixing
    // The agent or Bifrost is at something else with the pull request.
    case busy
    case unsent, conflicts, unpushed
    case fixWaits, question
    case running
    case limit
    // What only the fresh read after a click finds.
    case changed
    case failed(GitHubError)

    package var message: String {
        switch self {
        case .ignored: "This repository is ignored in Settings"
        case .fork: "Not available for a pull request from a fork"
        case .tooMany: "Too many checks to read"
        case .queued: "Queued"
        case .fixing: "Fixing failed checks\u{2026}"
        case .busy: "Huginn is working on this pull request"
        case .unsent: "Replies or fixes for this pull request aren\u{2019}t sent yet"
        case .conflicts: "Resolve the conflicts first"
        case .unpushed: "Huginn\u{2019}s copy has changes that aren\u{2019}t on GitHub"
        case .fixWaits: "Review the fix that\u{2019}s ready first"
        case .question: "Answer Huginn\u{2019}s question first"
        case .running: "Checks are still running"
        case .limit: "Huginn has already made \(CIRule.maxFixes) fixes for this commit"
        case .changed: "The checks have changed. Check them again first."
        case .failed(let error): "Couldn\u{2019}t load the checks. \(error.message)"
        }
    }
}

package enum CIAskRule {
    // It's there for your own open pull request with a failed job of GitHub Actions on the commit
    // that's up.
    package static func isOffered(_ read: HeadRead, account: String?) -> Bool {
        guard let account, PullRequestWire.same(read.author, account) else { return false }
        guard read.state == .open, read.checks.onHead, !read.checks.failedJobs.isEmpty else {
            return false
        }
        if read.checks.hasTooMany { return read.checks.rollup == .failing }
        return switch read.checks.verdict {
        case .failing, .running: true
        case .passed, .noChecks, .unread: false
        }
    }

    // nil: a round can start. allowed: the setting is on and you agreed to it. busy is as for
    // CIRule.startsRound.
    package static func off(
        _ pr: PRKey, _ read: HeadRead, state: ReviewsState, config: ReviewsConfig, busy: Bool
    ) -> CIAskOff? {
        if IgnoreRule.matches(config.ignore, pr.repo) { return .ignored }
        if read.isFork { return .fork }
        if read.checks.hasTooMany { return .tooMany }
        let prState = state.prs[pr] ?? PRState()
        let queued = state.queue.filter { $0.pr == pr }
        if prState.round?.kind == .ci { return .fixing }
        if queued.contains(where: { $0.kind == .ci }) { return .queued }
        if prState.round != nil || !queued.isEmpty || busy { return .busy }
        if prState.outbox != nil { return .unsent }
        if read.mergeable == .conflicting { return .conflicts }
        if prState.waiting != nil { return .unpushed }
        if CIHold.blocks(prState, head: read.head) { return .fixWaits }
        if let question = prState.ci?.question, question.answer == nil, question.head == read.head {
            // Also one that keeps a finished fix that git couldn't read yet.
            if question.fix != nil { return .fixWaits }
            // One that nobody can see, as the setting went off, is in nobody's way.
            if state.allowsCIFix(config.fixCI) || prState.ci?.asked == read.head {
                return .question
            }
        }
        guard case .failing(let failed) = read.checks.verdict, !failed.isEmpty else {
            return .running
        }
        let mark = CIRule.chainMark(prState.ci, head: read.head)
        return mark.fixes < CIRule.maxFixes ? nil : .limit
    }
}
