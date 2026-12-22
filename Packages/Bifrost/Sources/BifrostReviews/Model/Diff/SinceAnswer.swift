// What the comparison with your last review found (docs/behaviour/review-diff.md, "Since last
// review"): which step of the rule answered, what the head is compared with, and which paths are
// whose. How that's shown is for SinceReview.
import BifrostFoundation
import Foundation

// The version you reviewed, as it was saved with the review.
package struct ReviewedVersion: Sendable, Equatable {
    package var commit: CommitID
    // The target's name and every merge base of then. nil for a review from before Bifrost 2.0,
    // which can't be compared.
    package var base: ReviewedBase?
    package var at: Date

    package init(commit: CommitID, base: ReviewedBase?, at: Date) {
        self.commit = commit
        self.base = base
        self.at = at
    }

    init?(_ value: JSONValue) {
        guard let fields = value.object, let commit = fields["commit"]?.commitID,
            let base = fields["base"].flatMap(ReviewedBase.init), let at = fields["at"]?.time
        else { return nil }
        self.init(commit: commit, base: base, at: at)
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = ["commit": .string(commit.hex), "at": .time(at)]
        fields["base"] = base?.json
        return .object(fields)
    }
}

extension SavedReview {
    // The newest version of the PR you've reviewed, from here or on GitHub. One without its base
    // can't be compared, so it only counts when there's no other. An older one shows you more and
    // never less.
    package var reviewed: ReviewedVersion? {
        let sent = runs.filter(\.sent).map {
            ReviewedVersion(commit: $0.commit, base: $0.base, at: $0.at)
        }
        let all = sent + [lastReview].compactMap(\.self)
        let known = all.filter { $0.base != nil }
        return (known.isEmpty ? all : known).max { $0.at < $1.at }
    }
}

struct SinceAnswer: Equatable {
    // The step of the rule that answered, 1 to 6. The seventh is about single files (notSeparated).
    var step: Int
    // The commit or tree the head is compared with. nil: it couldn't be compared, so everything's
    // shown.
    var from: String?
    // The paths the author changed.
    var files: Set<String> = []
    // The paths where the author's changes and the target's can't be told apart.
    var notSeparated: Set<String> = []
    // nil: there's nothing to say about the target.
    var target: TargetNote?
}

// What the target did to the diff, which a comparison of two heads can't show.
struct TargetNote: Equatable {
    enum Diff {
        // Only ever said when nothing was pushed.
        case same
        case changed, notCompared, unknown
    }

    // The pull request has another target now.
    var renamed: Bool
    var diff: Diff
    // The files whose diff is another one although the author did nothing to them.
    var files: Set<String> = []
}
