// The switches that let Bifrost work on your own pull requests without a click (docs/behaviour/
// reviews.md, "Settings > Pull requests"). Each turn-on asks first, and Reviews keeps what you said
// to it (ReviewsConsents).
package enum AutomaticSwitch: Sendable, CaseIterable {
    // The request rounds.
    case autoFix
    // The conflict rounds, and the push of what they made.
    case resolveConflicts, pushMerges
    // The CI rounds.
    case fixCI

    package var row: ReviewsSettingsRow {
        switch self {
        case .autoFix: .autoFix
        case .resolveConflicts: .resolveConflicts
        case .pushMerges: .pushMerges
        case .fixCI: .fixCI
        }
    }

    package var setting: WritableKeyPath<Settings, Bool> {
        switch self {
        case .autoFix: \.reviewsAutoFix
        case .resolveConflicts: \.reviewsResolveConflicts
        case .pushMerges: \.reviewsPushMerges
        case .fixCI: \.reviewsFixCI
        }
    }
}
