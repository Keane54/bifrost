// What the review window says about an agent's review, as plain values
// (docs/behaviour/review-window.md, "Huginn's findings"). Nothing here names whose agent it is.
import BifrostFoundation
import BifrostReviews
import Foundation

// Whose words a comment in your draft has. Only you see it.
package enum DraftAuthor: String, Sendable {
    case agent = "Huginn"
    case edited = "Huginn, edited"
    case you = "You"
}

package enum AgentReviewText {
    package static let isPrivate = "Private"
    // It's only still there as you've edited it or have it in your draft.
    package static let withdrawn = "Withdrawn"
    package static func raised(_ login: String) -> String { "Raised by \(login)" }
    package static let isAboutAll = "Whole pull request"
    package static let isSubmitting =
        "Your last review isn\u{2019}t fully sent, so its summary can\u{2019}t change."

    // For the sheet. nil when there are none.
    package static func agentsWords(_ comments: Int) -> String? {
        switch comments {
        case 0: nil
        case 1: "1 unedited comment from Huginn"
        default: "\(comments) unedited comments from Huginn"
        }
    }

    // Over what it found, with what it suggests once it has reviewed it.
    static func heading(_ run: ReviewRun?) -> String {
        run.map { "\(AgentText.huginn): \(RowText.recommendation($0.verdict))" } ?? AgentText.huginn
    }

    // In the place of the findings once none is left to look at.
    static func done(areInDraft: Bool) -> String {
        areInDraft ? "All in your draft" : "All findings checked"
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    package static func verdict(_ run: ReviewRun) -> String {
        "Huginn suggests: \(RowText.recommendation(run.verdict))"
            + RowText.sentenceEnd(run.reason)
    }

    // Why it suggests that, for under the suggestion.
    package static func reason(_ run: ReviewRun) -> String? {
        let reason = run.reason.trimmed()
        guard let first = reason.first else { return nil }
        let isEnded = [".", "!", "?"].contains { reason.hasSuffix($0) }
        return first.uppercased() + reason.dropFirst() + (isEnded ? "" : ".")
    }

    // The summary with the text after what's in it, and what was put in for that.
    package static func adding(_ text: String, to summary: String) -> (all: String, added: String) {
        if summary.trimmed().isEmpty { return (text, text) }
        let gap = summary.hasSuffix("\n\n") ? "" : summary.hasSuffix("\n") ? "\n" : "\n\n"
        return (summary + gap + text, gap + text)
    }

    // The summary without what was put in. That has to be a paragraph of its own still, and the
    // only place with those words. Otherwise it's nil: you've written on in it, or nobody can tell
    // which of two it was, and then all of it is yours.
    package static func taking(_ added: String, outOf summary: String) -> String? {
        let text = added.trimmingCharacters(in: .newlines)
        guard let range = summary.range(of: added, options: .literal),
            let words = summary.range(of: text, options: .literal),
            summary.range(
                of: text, options: .literal,
                range: summary.index(after: words.lowerBound)..<summary.endIndex) == nil
        else { return nil }
        let (before, after) = (summary[..<words.lowerBound], summary[words.upperBound...])
        guard before.allSatisfy(\.isWhitespace) || before.hasSuffix("\n\n"),
            after.allSatisfy(\.isWhitespace) || after.hasPrefix("\n\n")
        else { return nil }
        var left = summary
        left.removeSubrange(range)
        return range.lowerBound == summary.startIndex
            ? String(left.drop(while: \.isNewline)) : left
    }

    // A finding as a title and what's under it. Only one that begins with a line of its own has a
    // title, as the agent's words are never cut in another place.
    package static func parts(_ body: String) -> (title: String?, text: String) {
        let body = body.trimmed()
        guard let end = body.firstIndex(where: \.isNewline) else { return (nil, body) }
        let first = body[..<end].trimmingCharacters(in: CharacterSet(charactersIn: "#* "))
        let rest = String(body[end...]).trimmed()
        return first.isEmpty || first.count > 120 ? (nil, body) : (first, rest)
    }

    // "FilesPage.swift:12". nil: it's about no line.
    package static func place(_ place: FindingPlace?) -> String {
        place.map(WritingText.place) ?? isAboutAll
    }

    package static func kind(_ kind: FindingKind) -> String {
        switch kind {
        case .bug: "Bug"
        case .minor: "Minor"
        case .nit: "Nit"
        }
    }

    // What there is to say about a review that's done. head: the newest commit you know of.
    package static func about(_ run: ReviewRun, head: CommitID?) -> String? {
        let old = head != nil && run.commit != head ? run.commit.short : nil
        if run.findings.isEmpty {
            return old.map { "No findings in \($0), an older commit." } ?? "No findings."
        }
        return old.map { "Huginn reviewed \($0), an older commit." }
    }
}
