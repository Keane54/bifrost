// The summary and the line comments of a Request changes or Comment result, as a review of it would
// start (docs/behaviour/reviews.md, "Review rounds"): the check of the result (ReviewResult) looks
// at their size before the round keeps it. Nothing here goes to GitHub.
// - It holds the summary and each bug and minor finding, not a nit.
// - GitHub refuses a whole review when one comment is on a line that the diff does not show, so a
//   finding off the diff (Finding.onDiff) moves into the summary, with its path and its line,
//   after the summary of the session (user decision, 2026-11-11). A finding on the whole PR moves
//   into the summary as its body.
import BifrostFoundation

package struct PlacedReview: Sendable, Equatable {
    package var summary: String
    package var comments: [DraftComment]

    // The summary of the session stays first.
    package init(_ outcome: ReviewOutcome) {
        let findings = outcome.draftFindings
        let summary = outcome.summary.trimmed().isEmpty ? [] : [outcome.summary]
        let moved = findings.filter { $0.comment == nil }.map(\.paragraph)
        self.summary = (summary + moved).joined(separator: "\n\n")
        comments = findings.compactMap(\.comment)
    }
}

extension Finding {
    // A code span for a path, which the author of the PR chose. The fence is one backtick longer
    // than the longest run of backticks in the path, so the path cannot end the span. A line
    // break becomes a space.
    static func codeSpan(_ path: String) -> String {
        let flat = path.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .joined(separator: " ")
        var longest = 0
        var run = 0
        for character in flat {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: longest + 1)
        let pad = flat.hasPrefix("`") || flat.hasSuffix("`") ? " " : ""
        return fence + pad + flat + pad + fence
    }
}
