// What Bifrost does on your pull requests without a click, in one sentence, so nobody has to add
// it up from four check boxes. It reads the settings alone: an automatic setting that's on without
// your yes is turned off when Reviews opens (ReviewsConsents.settle).
package enum AutomaticWork {
    package static let nothing = "All off."

    package static func line(_ settings: Settings) -> String {
        guard settings.reviewsWatch else {
            return "Off, requires \(ReviewsSettingsRow.watch.rawValue)."
        }
        var work: [String] = []
        if settings.reviewsAutoFix { work.append("addresses new review comments") }
        if settings.reviewsResolveConflicts {
            work.append("resolves merge conflicts")
            if settings.reviewsPushMerges { work.append("pushes the resolved merges") }
        }
        if settings.reviewsFixCI { work.append("fixes failed checks") }
        guard let last = work.popLast() else { return nothing }
        let list = work.isEmpty ? last : work.joined(separator: ", ") + " and " + last
        return "On your own pull requests, Bifrost \(list) without asking."
    }
}
