// The words about the new commits since your review (docs/behaviour/review-window.md).
import BifrostReviews
import Foundation

package enum CommitText {
    // Under the heading when a force-push took your reviewed commit out of the branch.
    package static let replaced =
        "This branch was force-pushed, so its commits were replaced. You can still see what "
        + "changed since your review."
    // For a comment, a viewed mark or anything else that belongs to the whole comparison.
    package static let refused =
        "One commit is only for reading. You comment and mark files as viewed in All."
    // Beside those in the menu.
    package static let isOpen = "one commit is open"

    package static func name(_ commits: NewCommits) -> String {
        if commits.isReplaced { return "Commits replaced since your review" }
        return switch commits.count {
        case 1: "1 new commit"
        case let count?: "\(count) new commits"
        case nil: "New commits since your review"
        }
    }

    // The button that shows all of them at once.
    package static func button(_ commits: NewCommits) -> String {
        if commits.isReplaced { return "What\u{2019}s different" }
        guard let count = commits.count, count > 1 else { return "View" }
        return "Review all \(count)"
    }

    package static func range(_ commits: NewCommits) -> String? {
        guard let from = commits.from, let to = commits.to else { return nil }
        return "\(from.short) \u{2192} \(to.short)"
    }

    package static func differ(_ files: Int) -> String {
        files == 1 ? "1 file differs" : "\(files) files differ"
    }

    // "e90c377 \u{00b7} user-a \u{00b7} 3h ago"
    package static func about(_ commit: NewCommit, now: Date, zone: TimeZone) -> String {
        [
            commit.id.short, commit.author,
            commit.at.map { ShortTime.text($0, now: now, zone: zone) },
            commit.isMerge ? "Merge, with everything it brought in" : nil,
        ].compactMap(\.self).joined(separator: " \u{00b7} ")
    }
}
