// What the agent's result of a review offers, and what a read of your own reviews gives
// (docs/behaviour/reviews.md, "Approve" and "Opening a review").
import BifrostFoundation
import Foundation

// Why nothing can go while a review may be on GitHub already, or while Bifrost can't read the
// result. Approve says these (ApproveRefusal).
package enum FindingsRefusal: Sendable, Equatable {
    // The saved file of the PR has a result Bifrost can't read, which may be the one of the row
    // (SavedReview.run). The rest of the file still works, so a new review can go.
    case resultUnread
    // GitHub can have saved the review. Bifrost never sends it again by itself.
    case unknown
    // No answer came for a review, and GitHub has a new one of the user's that isn't what was sent.
    // It can be the same one, changed since, so only the user can end the wait.
    case unclear

    package var message: String {
        switch self {
        case .resultUnread:
            "Bifrost can't read this review, so it can't show or send it. Nothing you typed on it "
                + "is deleted. Start a new review, or review on GitHub."
        case .unknown:
            "Bifrost can't tell whether GitHub saved your review, so click Refresh to check."
        case .unclear:
            "GitHub has a new review of yours that isn't the same as the one you sent, so Bifrost "
                + "can't tell whether yours went. Look on GitHub, then say whether it's there."
        }
    }
}

package enum FindingsPlan {
    // True when the mark offers its findings: any result Bifrost keeps on this Mac. Not one with a
    // draft on GitHub, which only an older Bifrost left, nor one whose draft the user deleted.
    package static func offers(_ mark: RecommendationMark) -> Bool {
        mark.reviewID == nil && !mark.deleted
    }

    // The answer of the read of your own reviews on a PR (DraftQueries.ownReviews). An answer
    // with errors fails, so a part of it never looks like the whole list.
    package static func ownReviews(_ data: Data) -> Result<[OwnReview], GitHubError> {
        ReviewAnswer.pullRequest(data).flatMap { node in
            let nodes = node["reviews"].nodes
            let reviews = nodes.compactMap(OwnReview.init)
            return reviews.count == nodes.count ? .success(reviews) : .failure(.badAnswer)
        }
    }
}
