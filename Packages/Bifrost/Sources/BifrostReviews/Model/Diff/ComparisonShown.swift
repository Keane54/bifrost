// That a comparison was on the screen, with what it was worked out from. An approval needs one.
// Only the review window makes it, once the comparison that's up now has drawn, and it's never
// saved.

package struct ComparisonShown: Sendable, Equatable {
    package let bases: FullBases

    // nil when what was drawn can't stand for the whole pull request: with several merge bases the
    // diff leaves something out, and since a review it does too unless the target's the same.
    package init?(_ drawn: Comparison) {
        guard drawn.bases.base.mergeBases.count == 1,
            drawn.scope == .all || drawn.target == .same
        else { return nil }
        bases = drawn.bases
    }
}
