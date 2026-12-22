// What a pull request changes, as the review window shows it (docs/behaviour/review-diff.md):
// every file once, with the lines GitHub takes a comment on, and what the whole was worked out
// from. CloneReader makes it from Git alone, so there's one set of line numbers.
import Foundation

// The pull request at the moment somebody asked, so an answer that comes late says which commit
// it's for.
package struct PRNow: Sendable, Equatable {
    package enum Merged: Sendable, Equatable {
        case no
        // The first parent of the merge commit, which is what the target was just before.
        case into(CommitID)
        case unknown
    }

    package let key: PRKey
    package let head: CommitID
    // The name of the target branch, and its newest commit.
    package let target: String
    package let tip: CommitID
    package let merged: Merged

    package init(
        key: PRKey, head: CommitID, target: String, tip: CommitID, merged: Merged = .no
    ) {
        self.key = key
        self.head = head
        self.target = target
        self.tip = tip
        self.merged = merged
    }
}

// What a comparison was worked out from. The tip of a merged pull request is the merge commit's
// first parent, as the head is already in the target itself.
package struct FullBases: Sendable, Equatable {
    package let head: CommitID
    package let tip: CommitID
    // The target's name and every merge base. The first is where the diff starts.
    package let base: ReviewedBase

    package init(head: CommitID, tip: CommitID, base: ReviewedBase) {
        self.head = head
        self.tip = tip
        self.base = base
    }
}
