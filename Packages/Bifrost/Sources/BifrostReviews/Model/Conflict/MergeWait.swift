// Why a resolved merge waits for you, although Bifrost may push merges by itself
// (docs/behaviour/reviews.md, "Pushing a resolved merge"). Each condition is a yes that Bifrost
// needs, so what GitHub didn't say makes the merge wait too.
import BifrostFoundation
import BifrostSessions
import Foundation

package enum MergeWait: Sendable, Equatable {
    // A file that had a conflict is exactly as on one side, so the other side's change may be gone.
    case oneSided(OneSided)
    // A push may dismiss the approval of these people.
    case approved([String])
    // The branch belongs to a stack, or takes no merge commits.
    case stack, noMerges
    // A submission of your draft isn't finished.
    case submission
    // The pull request isn't as it was when the merge was made.
    case changed
    // GitHub or git couldn't be asked.
    case notRead

    // Whether the pull request, read just now, takes the merge of the target into this head.
    package static func of(_ now: MergeNow, head: CommitID, target: String) -> MergeWait? {
        let pr = now.branch
        guard pr.state == .open, pr.isOwn, pr.head == head, pr.target == target,
            pr.conflicts != false
        else { return .changed }
        if pr.inStack { return .stack }
        if !now.takesMerges { return .noMerges }
        return pr.approvers.isEmpty ? nil : .approved(pr.approvers)
    }

    // The whole tip of the row, and what the page of the merge says.
    package var message: String {
        let why =
            switch self {
            case .oneSided(let file): file.message
            case .approved(let people):
                "\(people.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))) "
                    + "approved this pull request, and a push may dismiss that."
            case .stack: "This pull request is in a stack."
            case .noMerges: "This branch doesn't take merge commits."
            case .submission: "You have a submission that isn't finished."
            case .changed: "The pull request has changed since the conflicts were resolved."
            case .notRead: "Bifrost couldn't check whether it can go."
            }
        return "Not pushed yet. \(why)"
    }
}

// A file of the merge that came out exactly as one side had it.
package struct OneSided: Sendable, Equatable {
    package var path: String
    // nil: your branch. Else the branch that was merged into it.
    package var target: String?

    package init(path: String, target: String?) {
        self.path = path
        self.target = target
    }

    package var message: String {
        let side = target.map { "in \(withoutHiddenCharacters($0))" } ?? "on your branch"
        return "\(withoutHiddenCharacters(path)) is exactly as it was \(side)."
    }
}

// The pull request as it's read right before a merge goes by itself (BranchQueries.merging).
package struct MergeNow: Sendable, Equatable {
    package var branch: BranchNow
    // False when GitHub says that nobody may push a merge commit to the branch.
    package var takesMerges: Bool

    // No rule for the branch is an answer. One that can't be read isn't.
    package static func decode(_ data: Data) -> Result<MergeNow, GitHubError> {
        BranchNow.decode(data).flatMap { branch in
            ReviewAnswer.pullRequest(data).flatMap { node in
                guard let ref = node["headRef"]?.object, let rule = ref["refUpdateRule"] else {
                    return .failure(.badAnswer)
                }
                if rule == .null { return .success(MergeNow(branch: branch, takesMerges: true)) }
                guard case .bool(let isLinear)? = rule.object?["requiresLinearHistory"] else {
                    return .failure(.badAnswer)
                }
                return .success(MergeNow(branch: branch, takesMerges: !isLinear))
            }
        }
    }
}
