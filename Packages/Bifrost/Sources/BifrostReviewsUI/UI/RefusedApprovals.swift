// The approvals that didn't go (docs/behaviour/reviews.md, "Approve"). The links of the Reviews
// panel keep them, as the panel's model goes with the panel, and what you clicked on still isn't
// approved.
import BifrostLook
import BifrostReviews
import Observation

package struct RefusedApproval: Sendable, Equatable, Identifiable {
    // Where its line leads: the pull request on GitHub, or its entry in the Event log.
    package enum Link: Sendable { case github, log }

    package let id: PRKey
    package let text: String
    package let link: Link?

    init(_ pr: PRKey, _ refusal: ApproveRefusal) {
        id = pr
        text = "\(pr.text): \(refusal.message)"
        link =
            refusal.linksToGitHub ? .github : ErrorLink.namesLog(refusal.message) ? .log : nil
    }
}

@MainActor
@Observable
package final class RefusedApprovals {
    // One for each pull request, the newest last.
    package private(set) var all: [RefusedApproval] = []

    package subscript(pr: PRKey) -> RefusedApproval? { all.first { $0.id == pr } }

    func add(_ pr: PRKey, _ refusal: ApproveRefusal) {
        clear(pr)
        all.append(RefusedApproval(pr, refusal))
    }

    package func clear(_ pr: PRKey) { all.removeAll { $0.id == pr } }
}
