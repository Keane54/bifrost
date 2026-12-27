// Where something in the review window leads. ReviewPage.go takes you there
// (docs/behaviour/review-window.md, "Overview" and "Feedback").
import BifrostReviews
import Foundation

package enum ReviewGoal: Sendable, Equatable {
    case review, sinceReview
    // One of the new ones by itself, and a file in it.
    case commit(CommitID)
    case commitFile(CommitID, String)
    case conversation(NodeID)
    case answer(NodeID)
    // A comment that isn't in a conversation.
    case comment(String)
    case fix(CardID)
    // A reply or a ticket edit of the agent's that waits for you.
    case held(CardID)
    // The first question or reply that waits for you (ReviewPage.goal), and what nobody needs
    // any more.
    case proposals, unused
    case finding(String)
    // rules opens them under the findings. notes are your own about the whole pull request.
    case findings, rules, notes
    // A comment of yours that isn't sent.
    case draft(UUID)
    case checks, merge, updateBranch, github
    // The sheet that merges the pull request, and the next one in the list. merge is the page
    // of the agent's resolved one.
    case mergePR, next
    // The first thing the agent asks, and its session beside the pull request.
    case questions, session
    // The sheet with everything that goes, and the same one to ask somebody to look again.
    case submit, requestReview
    // The sheet that makes your draft pull request ready for review.
    case makeReady
}
