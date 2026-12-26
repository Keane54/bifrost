// That a comparison was on the screen, with what it was worked out from. An approval needs one.
// Only the review window makes it, once the comparison that's up now has drawn, and it's never
// saved.

package struct ComparisonShown: Sendable, Equatable {
    package let bases: FullBases
    // The files Git was too slow for that nobody has opened since. They don't stop an approval, but
    // it can't look as if you'd seen them, so the sheet names them beside it.
    package let notRead: [String]

    // opened: the files whose lines are here. nil when what was drawn can't stand for the whole
    // pull request: with several merge bases the diff leaves something out, and since a review it
    // does too unless the target's the same.
    package init?(_ drawn: Comparison, opened: Set<String> = []) {
        guard drawn.bases.base.mergeBases.count == 1,
            drawn.scope == .all || drawn.target == .same
        else { return nil }
        bases = drawn.bases
        notRead = drawn.notShown.subtracting(opened).sorted()
    }
}
