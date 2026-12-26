// A resolved merge for its page in the review window (docs/behaviour/review-window.md, "A resolved
// merge"): what the files that had conflicts look like in it against your branch. Nothing is
// pushed, and the merge is never made again here, so what you read is what goes.
import BifrostFoundation
import Foundation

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
