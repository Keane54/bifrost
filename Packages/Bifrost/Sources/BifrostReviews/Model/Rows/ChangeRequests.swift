// Who still wants changes on a PR. The Reviews panel (MyPRRules) and the review window's list
// (PRQueueRules) both ask here, so they always say the same.
import Foundation

extension [PRReview] {
    // The latest decision of each human reviewer: an approval, a change request or a dismissal. A
    // comment doesn't change a decision, as on GitHub. You and the bots aren't reviewers.
    func decisions(besides viewer: String) -> [PRReview] {
        var latest: [String: PRReview] = [:]
        for review in self {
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

    // The newest review that asks for changes and still stands. Once its author was asked to look
    // again (asked), it's their move. head: only one about that commit counts.
    func changeRequest(
        besides viewer: String, asked: [String], head: String? = nil
    ) -> PRReview? {
        let asked = Set(asked.map { $0.lowercased() })
        return decisions(besides: viewer)
            .filter {
                $0.state == .changesRequested && !asked.contains($0.author.login.lowercased())
                    && (head == nil || $0.commit == head)
            }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
    }
}

extension PullRequest {
    func decisions(besides viewer: String) -> [PRReview] { decisions.decisions(besides: viewer) }

    func changeRequest(besides viewer: String) -> PRReview? {
        decisions.changeRequest(besides: viewer, asked: requestedUsers)
    }

    // On somebody else's, one that the author hasn't pushed anything for yet.
    func changeRequestOnHead(besides viewer: String) -> PRReview? {
        decisions.changeRequest(besides: viewer, asked: requestedUsers, head: headSHA)
    }

    // True while GitHub lists this person as asked for a review.
    func isAsked(_ login: String) -> Bool {
        requestedUsers.contains { $0.lowercased() == login.lowercased() }
    }
}
