// What the comparison with your last review found (docs/behaviour/review-diff.md, "Since your
// review"): which step of the rule answered, what the head is compared with, and which paths are
// whose. How that's shown is for SinceReview.
import BifrostFoundation
import Foundation

// The version you reviewed, as it was saved with the review.
package struct ReviewedVersion: Sendable, Equatable {
    package var commit: CommitID
    // The target's name and every merge base of then. nil when nobody knows them, as with a review
    // from before Bifrost 2.0, and then it can't be compared.
    package var base: ReviewedBase?
    package var at: Date

    package init(commit: CommitID, base: ReviewedBase?, at: Date) {
        self.commit = commit
        self.base = base
        self.at = at
    }

    init?(_ value: JSONValue) {
        guard let fields = value.object, let commit = fields["commit"]?.commitID,
            let at = fields["at"]?.time
        else { return nil }
        self.init(commit: commit, base: fields["base"].flatMap(ReviewedBase.init), at: at)
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = ["commit": .string(commit.hex), "at": .time(at)]
        fields["base"] = base?.json
        return .object(fields)
    }
}

// Your last review of a PR. It's the newest one, also when it can't be compared. An older one never
// stands in for it: what the author took back since would then look as if nothing had happened.
package enum LastReview: Sendable, Equatable {
    case none
    // There is one, but Bifrost doesn't know its base or couldn't read it.
    case unknown
    case known(ReviewedVersion)

    // The same with your newest review on GitHub, which may be one that no poll has brought yet.
    func with(_ onGitHub: ViewerReview?) -> LastReview {
        guard let onGitHub else { return self }
        if case .known(let seen) = self, (onGitHub.submittedAt ?? .distantFuture) <= seen.at {
            return self
        }
        return .unknown
    }
}

extension SavedReview {
    // The newest of your reviews that can be read, from here or on GitHub, with or without a base.
    var newestReview: ReviewedVersion? {
        let sent = runs.filter(\.sent).map {
            ReviewedVersion(commit: $0.commit, base: $0.base, at: $0.at)
        }
        return (sent + [lastReview].compactMap(\.self)).max { $0.at < $1.at }
    }

    package var reviewed: LastReview {
        let newest = newestReview
        if let unreadReview, unreadReview > newest?.at ?? .distantPast { return .unknown }
        guard let newest else { return .none }
        return newest.base?.mergeBases.isEmpty == false ? .known(newest) : .unknown
    }
}

extension SavedReview {
    // What Huginn's last finished round read. An update of the findings keeps the commit and the
    // time of its run, so it doesn't move this one.
    package var lastRound: ReviewedVersion? {
        runs.max { $0.at < $1.at }.map {
            ReviewedVersion(commit: $0.commit, base: $0.base, at: $0.at)
        }
    }

    // From when Huginn knows what everybody said, or nil when it has never read this PR. A run that
    // doesn't say knows nothing of it.
    var discussionReadAt: Date? {
        runs.isEmpty ? nil : runs.compactMap(\.readAt).max() ?? .distantPast
    }

    // When you last reviewed it, whether or not that one can be compared.
    func lastReviewTime(with onGitHub: ViewerReview?) -> Date? {
        [newestReview?.at, unreadReview, onGitHub.map { $0.submittedAt ?? .distantFuture }]
            .compactMap(\.self).max()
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
