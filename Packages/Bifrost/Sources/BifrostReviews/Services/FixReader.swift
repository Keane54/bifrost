// A fix for its page in the review window (docs/behaviour/review-window.md, "A fix"): the commit
// that would be pushed right now, and its comparison for the code. It's put on the head by the
// rules of a submission (FixWork.putTogether), so what you read is what goes. Nothing is pushed.
import BifrostFoundation
import Foundation

package struct FixShown: Sendable, Equatable {
    package var push: SentPush
    package var comparison: Comparison

    package init(push: SentPush, comparison: Comparison) {
        self.push = push
        self.comparison = comparison
    }
}

extension OpenPRReader {
    // Only another head than the fix was made on has to come from GitHub first. Without a clone
    // there's no fix either, so none is made for it.
    package func fix(
        _ held: HeldChange, on head: PRHead, of pr: PRKey, by work: any FixWork
    ) async throws -> Result<FixShown, FixProblem> {
        if held.base != head.read.head, await hasCopy(pr) { _ = try await now(pr, head) }
        let fix = DraftFix(id: held.owner, commit: held.commit)
        switch await work.putTogether([fix], on: head.read.head, of: pr) {
        case .failure(let problem): return .failure(problem)
        case .success(let made):
            let comparison = try await reader(pr).compare(
                from: made.push.from, to: made.push.to)
            return .success(FixShown(push: made.push, comparison: comparison))
        }
    }
}
