// Who still wants changes on one of your PRs. The Reviews panel (MyPRRules) and the review window's
// list (PRQueueRules) both ask here, so they always say the same.
import Foundation

extension PullRequest {
    // The latest decision of each human reviewer: an approval, a change request or a dismissal. A
    // comment doesn't change a decision, as on GitHub. You and the bots aren't reviewers.
    func decisions(besides viewer: String) -> [PRReview] {
        var latest: [String: PRReview] = [:]
        for review in decisions {
            let login = review.author.login.lowercased()
            guard !review.author.isBot, login != viewer.lowercased(),
                review.state != .commented, review.state != .pending,
                let time = review.submittedAt
            else { continue }
            if let before = latest[login]?.submittedAt, before > time { continue }
            latest[login] = review
        }
        return Array(latest.values)
    }

    // The newest review that asks for changes and still stands. Once you've asked its author to
    // look again, it's their move.
    func changeRequest(besides viewer: String) -> PRReview? {
        decisions(besides: viewer)
            .filter { $0.state == .changesRequested && !isAsked($0.author.login) }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
    }

    // True while GitHub lists this person as asked for a review.
    func isAsked(_ login: String) -> Bool {
        requestedUsers.contains { $0.lowercased() == login.lowercased() }
    }
}
