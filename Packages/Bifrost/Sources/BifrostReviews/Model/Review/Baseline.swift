// What a round reads of a PR (docs/behaviour/reviews.md, "Review rounds"). There are two marks, the
// last version you reviewed and the last one Huginn read, and neither ever moves the other. A round
// reads what changed since the newer one, worked out by what the review window asks too
// (CloneReader.compare). When that can't be told it reads everything, and is told why.
import Foundation

package enum ReviewKind: String, Sendable, Equatable {
    // Nobody here has reviewed it before.
    case first
    case reReview = "re-review"
    // Everything, although there was a review or a round before. The note says why.
    case full
    // The findings of the last round again, about the same commit.
    case update
}

package enum BaselineNote: String, Sendable, Equatable {
    // Huginn has read this very version, so only its findings and the discussion are left.
    case unchanged
    // Bifrost can't tell what changed since the last time.
    case notCompared = "not-compared"
    // You've reviewed this version and Huginn never has.
    case notRead = "not-read"
    // You asked for all of it.
    case asked
}

package struct Baseline: Sendable, Equatable {
    package var kind: ReviewKind
    // The commit that a re-review starts from, else nil.
    package var since: CommitID?
    package var note: BaselineNote?

    package init(kind: ReviewKind, since: CommitID? = nil, note: BaselineNote? = nil) {
        self.kind = kind
        self.since = since
        self.note = note
    }

    // The version a round starts from, or nil when it reads everything. Only the newest one will
    // do, as an older one hides what was changed since and then taken back. time is that of your
    // last review, also when nobody knows its base.
    package static func start(
        _ yours: LastReview, at time: Date?, huginns: ReviewedVersion?, head: CommitID
    ) -> ReviewedVersion? {
        let seen: ReviewedVersion? = if case .known(let seen) = yours { seen } else { nil }
        // You've read all there is, which says nothing about what Huginn has.
        let isRead = seen?.commit == head
        if let huginns, isRead || huginns.at >= time ?? .distantPast { return huginns }
        return isRead ? nil : seen
    }

    // Everything, as there's nothing to start from or it couldn't be compared.
    package static func whole(
        _ yours: LastReview, huginns: ReviewedVersion?, head: CommitID
    ) -> Baseline {
        switch yours {
        case .none where huginns == nil: Baseline(kind: .first)
        case .known(let seen) where huginns == nil && seen.commit == head:
            Baseline(kind: .full, note: .notRead)
        default: Baseline(kind: .full, note: .notCompared)
        }
    }
}
