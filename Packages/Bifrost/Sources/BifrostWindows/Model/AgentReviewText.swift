// What the review window says about an agent's review, as plain values
// (docs/behaviour/review-window.md, "The agent's findings"). Nothing here names whose agent it is.
import BifrostFoundation
import BifrostReviews
import Foundation

// What the agent is doing about the pull request you have open.
package enum AgentReview: Sendable, Equatable {
    // Nothing now. There can be a review from before.
    case idle
    case waiting
    case working
    // It waits until you trust the repository.
    case notTrusted
    case failed(String)

    // row: the pull request among the ones to review, or nil when it isn't there.
    package init(_ row: ReviewRow?) {
        guard case .toReview(let state)? = row?.state else {
            self = .idle
            return
        }
        self =
            switch state {
            case .queued: .waiting
            case .reviewing: .working
            case .trustNeeded: .notTrusted
            case .failed(let reason): .failed(reason)
            default: .idle
            }
    }
}

package enum AgentReviewText {
    package static let isPrivate = "Private"
    package static let isAboutAll = "About the whole pull request"
    package static let agentsWords = "Written by the agent, not changed by you"
    package static let isInSummary = "In your draft\u{2019}s summary"
    package static let isSubmitting =
        "Your last review isn\u{2019}t fully sent, so its summary can\u{2019}t change."

    // For the sheet. nil when there are none.
    package static func agentsWords(_ comments: Int) -> String? {
        switch comments {
        case 0: nil
        case 1: "1 unedited agent comment"
        default: "\(comments) unedited agent comments"
        }
    }

    package static func verdict(_ run: ReviewRun) -> String {
        "The agent suggests: \(RowText.recommendation(run.verdict))"
            + RowText.sentenceEnd(run.reason)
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

    package static func kind(_ kind: FindingKind) -> String {
        switch kind {
        case .bug: "Bug"
        case .minor: "Minor"
        case .nit: "Nit"
        }
    }

    package static func status(_ agent: AgentReview) -> String? {
        switch agent {
        case .idle: nil
        case .waiting: "The agent\u{2019}s review is waiting for its turn."
        case .working: "The agent is reviewing this pull request."
        case .notTrusted: "The agent can\u{2019}t review this until you trust the repository."
        case .failed(let reason): "The agent\u{2019}s review failed. \(reason)"
        }
    }

    // What there is to say about a review that's done. head: the newest commit you know of.
    package static func about(_ run: ReviewRun, head: CommitID?) -> String? {
        let old = head != nil && run.commit != head ? run.commit.short : nil
        if run.findings.isEmpty {
            return old.map { "The agent found nothing in \($0), an older commit." }
                ?? "The agent found nothing."
        }
        return old.map { "The agent reviewed \($0), an older commit." }
    }
}
