// The words of the sheet of Apply all (docs/behaviour/review-window.md, "Apply all"). What a card
// says in any case is in ProposalTexts.
import BifrostReviews
import Foundation

// How an item of the sheet stands.
package enum ApplyAllState: Sendable, Equatable {
    case ready
    // It isn't what it was when the sheet opened, or when you ticked it.
    case changed
    case applying
    // The agent is on it.
    case working
    // How it went, or why it didn't.
    case applied(String)
    case failed(String)
    // Something else took it away.
    case removed
    // It can't go with the others, and why.
    case waits(String)

    package var isApplied: Bool { if case .applied = self { true } else { false } }
    package var isFailed: Bool { if case .failed = self { true } else { false } }
}

package enum ApplyAllText {
    static let title = "Apply all"
    static let comment = "Comment"
    static let conversation = "Conversation"
    static let change = "Change"
    static let reply = "Reply"
    static let question = "Question"
    static let applying = "Applying\u{2026}"
    static let askOrChange = "Ask or change"
    static let unsaved = "Unsaved edit"
    static let unsent = "Unsent message"

    package static func open(_ count: Int) -> String { "Apply all (\(count))" }
    package static func apply(_ count: Int) -> String { "Apply (\(count))" }

    // "Reply to user-b", "Edit PTF-0808", "Fix for user-b".
    package static func title(_ card: ProposalCard) -> String {
        if card.asks { return card.author.map { "Question about \($0)" } ?? question }
        if case .ticket(let edit)? = card.ask { return "Edit \(edit.key)" }
        if card.isFix {
            if card.isCI { return "Fix for failed checks" }
            return card.author.map { "Fix for \($0)" } ?? "Fix"
        }
        return card.author.map { "Reply to \($0)" } ?? "Reply"
    }

    // How it stands, in a word or two. nil: it's ready.
    package static func state(_ state: ApplyAllState) -> String? {
        switch state {
        case .ready: nil
        case .changed: "Changed"
        case .applying: "Applying"
        case .working: "Working"
        case .applied: "Applied"
        case .failed: "Failed"
        case .removed: "Removed"
        case .waits(let why): why
        }
    }

    // Why it can't go with the others.
    static func waits(_ card: ProposalCard, isInDraft: Bool) -> String {
        switch card.phase {
        case .outOfDate: return "Out of date"
        case .blocked(ProposalTexts.notNow(.inSubmission)): return "In a submission"
        default: break
        }
        if card.asks { return "Requires an answer" }
        if isInDraft { return "In your draft" }
        if card.reading != nil { return "Reading ticket" }
        // It goes by itself, once you've looked at what it says.
        if card.canApply { return "Requires a check" }
        if card.isFix, card.phase == .ready { return "Loading" }
        return "Can\u{2019}t apply"
    }

    // "Pushes 1 commit, posts the reply and resolves the conversation". cards: everything that goes
    // with it.
    package static func does(_ cards: [ProposalCard]) -> String {
        guard let first = cards.first else { return "" }
        var does: [String] = []
        if first.isFix { does.append("pushes 1 commit") }
        if case .ticket(let edit)? = first.ask { does.append("updates \(edit.key)") }
        let replies = cards.filter { !$0.isCI }
        let resolves = replies.count { !$0.isComment }
        if !replies.isEmpty {
            does.append(replies.count == 1 ? "posts the reply" : "posts \(replies.count) replies")
        }
        if resolves > 0 {
            does.append(
                resolves == 1 ? "resolves the conversation" : "resolves \(resolves) conversations")
        }
        let all = MergeNeed.joined(does)
        return all.prefix(1).uppercased() + all.dropFirst()
    }

    // Who gets a notification of it, once every conversation of theirs is resolved.
    static func asks(_ people: [String]?) -> String? {
        guard let people else { return FixText.asksSomebody }
        return people.isEmpty ? nil : "Re-requests a review from \(MergeNeed.joined(people))"
    }

    // "2 applied, 1 failed", once something didn't go.
    static func ended(applied: Int, failed: Int) -> String {
        [applied > 0 ? "\(applied) applied" : nil, "\(failed) failed"].compactMap(\.self)
            .joined(separator: ", ")
    }

    static func showAll(_ lines: Int) -> String { "Show all \(lines.formatted()) lines" }
}
