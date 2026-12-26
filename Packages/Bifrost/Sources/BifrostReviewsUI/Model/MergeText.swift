// The words about a resolved merge that waits (docs/behaviour/reviews.md, "Pushing a resolved
// merge"), in My PRs and in the review window.
import BifrostFoundation
import BifrostReviews
import Foundation

// Why the page can't show the merge that would go.
package enum MergePageProblem: Equatable {
    case newCommit(CommitID)
    case gone
    // Trying again can help.
    case notRead(String?)
}

package enum MergeText {
    package static let question = "Keep pushing resolved merges automatically?"

    package static func answer(_ yes: Bool) -> String {
        yes
            ? "From the next merge on."
            : "Each merge waits for a push. Can be changed in Settings > Pull requests."
    }

    package static func title(_ merge: WaitingMerge) -> String {
        "\(merge.target) into \(merge.branch)"
    }

    // What the code under it is, and what it leaves out.
    package static func files(_ merge: WaitingMerge, _ shown: MergeShown) -> String {
        if merge.files.isEmpty { return "Every file that the merge changes on your branch." }
        let count = merge.files.count
        let had = count == 1 ? "1 file had conflicts." : "\(count) files had conflicts."
        return switch shown.others {
        case 0: had
        case 1: "\(had) 1 other file came in without any and isn\u{2019}t shown."
        default: "\(had) \(shown.others) other files came in without any and aren\u{2019}t shown."
        }
    }

    // reason: with another commit on the branch it says nothing that still matters.
    package static func waits(_ merge: WaitingMerge) -> String {
        merge.reason ?? "This merge is ready on this Mac and hasn\u{2019}t been pushed."
    }

    package static func pushes(_ merge: WaitingMerge) -> String {
        "Goes to \(merge.branch) on top of \(merge.head.short)."
    }

    package static let discardTitle = "Discard this merge?"
    package static let discards =
        "Deletes this merge. No automatic retry before the next commit on the branch."

    package static func problem(_ problem: MergePageProblem) -> String {
        switch problem {
        case .newCommit(let commit):
            "New commit \(commit.short). This merge is out of date and can\u{2019}t be pushed."
        case .gone: "This merge isn\u{2019}t waiting any more."
        case .notRead(let why): why ?? "Couldn\u{2019}t load this merge"
        }
    }
}
