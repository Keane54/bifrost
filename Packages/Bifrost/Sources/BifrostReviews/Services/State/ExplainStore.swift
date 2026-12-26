// What Bifrost remembers about Explain on this Mac (docs/behaviour/review-window.md, "Explain").
// The card and Settings > Pull requests share the one store, so a repository you take off the list
// there asks again at once, with the review window open too.
import BifrostFoundation
import Observation

package struct ExplainChoices: Codable, Sendable, Equatable {
    // Where you've said Always.
    package var always: Set<RepoName> = []
    // The version that didn't run safely.
    package var refused: String?

    package init() {}
}

@MainActor
@Observable
package final class ExplainStore {
    package var choices: ExplainChoices {
        didSet { if choices != oldValue { keep(choices) } }
    }
    @ObservationIgnored private let keep: @MainActor (ExplainChoices) -> Void

    package init(
        _ choices: ExplainChoices = ExplainChoices(),
        keep: @escaping @MainActor (ExplainChoices) -> Void = { _ in }
    ) {
        self.choices = choices
        self.keep = keep
    }
}
