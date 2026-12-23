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

    // isCompared: what changed since that review could be told.
    package static func of(_ last: LastReview, head: CommitID, isCompared: Bool) -> Baseline {
        switch last {
        case .none: Baseline(kind: .first)
        case .known(let seen) where seen.commit == head: Baseline(kind: .first, note: .unchanged)
        case .known(let seen) where isCompared: Baseline(kind: .reReview, since: seen.commit)
        case .known, .unknown: Baseline(kind: .first, note: .notCompared)
        }
    }

    // True when the review checks the earlier threads and summaries of the user.
    package var checksEarlier: Bool { kind == .reReview || note == .notCompared }
}
