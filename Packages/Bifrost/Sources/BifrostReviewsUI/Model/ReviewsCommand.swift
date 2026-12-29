// What the Reviews panel and the PR Workspace ask of the watcher and the rounds. Only pushMerge
// writes to GitHub, with the click of the user: a review round leaves only a pending review.
import BifrostReviews

package enum ReviewsCommand: Sendable, Equatable {
    case refresh
    case pause(PRKey)
    case endPause(PRKey)
    case remove(PRKey)
    // Review or Try again: queue a review round.
    case review(PRKey)
    // The same, but it reads everything again.
    case fullReview(PRKey)
    case cancelReview(PRKey)
    // Ask the session of the review for its findings again.
    case updateFindings(PRKey)
    case stopSession(PRKey)
    // A PR of the user: Address comments, Address Copilot comments, Try again and Cancel of the
    // queued request round.
    case handleNow(PRKey)
    case handleCopilot(PRKey)
    // Resolve conflicts: queue a conflict round.
    case resolveNow(PRKey)
    // Push the resolved merge that the row showed, or discard it.
    case pushMerge(PRKey, CommitID, click: UserClick)
    case discardMerge(PRKey, CommitID)
    // The answer to the question about pushing merges by itself.
    case answerPushes(Bool)
    case tryAgain(PRKey)
    case cancelRequest(PRKey)
    // Don't send the rest: the kept writes of a stopped request round go, and nothing is sent.
    case dropUpdates(PRKey, click: UserClick)
    // Clear these Reviewed or Closed rows from Bifrost. Nothing changes on GitHub.
    case clear([PRKey])
}
