// A resolved merge for its page in the review window (docs/behaviour/review-window.md, "A resolved
// merge"): what the files that had conflicts look like in it against your branch. Nothing is
// pushed, and the merge is never made again here, so what you read is what goes.
import BifrostFoundation
import Foundation

package struct MergeShown: Sendable, Equatable {
    // Only the files that had conflicts. Of a merge from before 2.0 nobody knows which those were,
    // so it has them all.
    package var comparison: Comparison
    // The files that came in from the other branch with no conflict.
    package var others: Int
    // The files that are exactly as one side had them.
    package var oneSided: [OneSided]

    package init(comparison: Comparison, others: Int = 0, oneSided: [OneSided] = []) {
        self.comparison = comparison
        self.others = others
        self.oneSided = oneSided
    }
}

extension OpenPRReader {
    package func merge(_ merge: WaitingMerge, of pr: PRKey) async throws -> MergeShown {
        var comparison = try await reader(pr).compare(from: merge.head, to: merge.commit)
        let kept = KeptMerge(commit: merge.commit, files: merge.files, target: merge.target)
        let sides = try await ConflictMerge.oneSided(
            kept, head: merge.head, base: merge.base, pr: pr, git: repos.git)
        let all = comparison.files.count
        if !merge.files.isEmpty {
            let files = Set(merge.files)
            comparison.files.removeAll {
                !files.contains($0.path) && !($0.oldPath.map(files.contains) ?? false)
            }
        }
        return MergeShown(
            comparison: comparison, others: all - comparison.files.count, oneSided: sides)
    }
}
