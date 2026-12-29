// What a choice of the row menu asks for, for the Reviews panel and the PR Workspace. It's here and
// not with the rules in Model, as only the interface makes the click of the user (user-click in
// scripts/check_forbidden.py).
import BifrostFoundation
import BifrostReviews

extension ReviewsMenu {
    // What the item asks of the watcher and the rounds for the row, or nil for one that only opens
    // something. The PR Workspace runs the agent's items through here too. The choice is the click
    // of the user.
    package static func command(_ item: ReviewsMenuItem, _ row: ReviewRow) -> ReviewsCommand? {
        let pr = row.id
        return switch item {
        case .review: .review(pr)
        case .fullReview: .fullReview(pr)
        case .tryAgain: row.tab == .mine ? .tryAgain(pr) : .review(pr)
        case .remove: .remove(pr)
        case .cancelReview: .cancelReview(pr)
        case .stopSession: .stopSession(pr)
        case .pause: .pause(pr)
        case .endPause: .endPause(pr)
        case .handleNow: .handleNow(pr)
        case .handleCopilot: .handleCopilot(pr)
        case .resolveNow: .resolveNow(pr)
        case .pushMerge: row.merge.map { .pushMerge(pr, $0.commit, click: UserClick()) }
        case .discardMerge: row.merge.map { .discardMerge(pr, $0.commit) }
        case .cancel: .cancelRequest(pr)
        case .dropUpdates: .dropUpdates(pr, click: UserClick())
        case .clear: .clear([pr])
        case .openInBifrost, .openOnGitHub, .showInLog, .openSession, .approve, .comment,
            .requestChanges, .seeReview, .seeText, .answerClaude, .discardChanges:
            nil
        }
    }
}
