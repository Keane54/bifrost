// What the agent looks at when you've reviewed the PR before (docs/behaviour/reviews.md, "Review
// rounds"). It's worked out by what the review window asks too (CloneReader.compare), so the agent
// never gets less than you'd see. When that can't be told, it gets the full diff and is told so.

package enum ReviewKind: String, Sendable, Equatable {
    case first
    case reReview = "re-review"
}

package enum BaselineNote: String, Sendable, Equatable {
    case unchanged
    // Bifrost can't tell what changed since the last review.
    case notCompared = "not-compared"
}

package struct Baseline: Sendable, Equatable {
    package var kind: ReviewKind
    // The commit you reviewed, for a re-review, else nil.
    package var since: CommitID?
    package var note: BaselineNote?

    package init(kind: ReviewKind, since: CommitID? = nil, note: BaselineNote? = nil) {
        self.kind = kind
        self.since = since
        self.note = note
    }

    // last is your newest review on GitHub, and saved the one the comparison was made with.
    package static func of(
        last: ViewerReview?, saved: ReviewedVersion?, head: CommitID, isCompared: Bool
    ) -> Baseline {
        guard last != nil || saved != nil else { return Baseline(kind: .first) }
        if last?.commit == head || saved?.commit == head {
            return Baseline(kind: .first, note: .unchanged)
        }
        guard isCompared, let saved else { return Baseline(kind: .first, note: .notCompared) }
        return Baseline(kind: .reReview, since: saved.commit)
    }

    // True when the review checks the earlier threads and summaries of the user.
    package var checksEarlier: Bool { kind == .reReview || note == .notCompared }
}
