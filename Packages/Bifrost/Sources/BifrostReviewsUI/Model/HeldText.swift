// The words about a reply or a ticket edit the agent has ready, in the PR Workspace
// (docs/behaviour/review-window.md, "A reply that's ready" and "A ticket edit"). What a card
// says in any case is in ProposalTexts.
import BifrostReviews
import Foundation

package enum HeldText {
    static let written = "Written by Huginn"
    static let posting = "Posting the reply\u{2026}"
    // Nobody knows who that is before the conversations are loaded.
    static let asksSomebody = "Re-requests a review once the conversations are resolved."

    static let tooLongToMark = "Too long to mark what changes, so this is all of the new text."

    // "Reply to user-b ready". The line under it says which ticket.
    static func title(_ card: ProposalCard) -> String {
        state(card, card.tag == .ticket ? nil : card.author)
    }

    // How it stands, for a line that leads to it.
    package static func state(_ card: ProposalCard, _ author: String? = nil) -> String {
        let what =
            card.tag == .ticket ? "Ticket edit" : author.map { "Reply to \($0)" } ?? "Reply"
        return switch card.phase {
        // It may be in the ticket already.
        case .ready, .blocked, .noWorkflowScope:
            card.canApply && !card.onlyReplies && !card.isQuiet ? "\(what) ready" : what
        case .outOfDate: "\(what) out of date"
        case .applying, .done, .reworking, .working, .gone, .lost: what
        }
    }

    // Who a reply is to, or the ticket and the field that an edit is of.
    static func about(_ card: ProposalCard) -> String {
        if case .ticket(let edit)? = card.ask {
            return ProposalTexts.ticketPlace(key: edit.key, field: edit.field)
        }
        return card.author.map { "To \($0)" } ?? card.place
    }

    // The button that sends it. The text of one that only replies names its button
    // (ProposalTexts.doubtful).
    package static func apply(_ card: ProposalCard) -> String {
        if card.tag == .ticket, !card.onlyReplies {
            return card.isComment ? "Apply and reply" : ProposalTexts.applyAndResolve
        }
        return card.isComment ? ProposalTexts.postReply : ProposalTexts.replyAndResolve
    }

    // A ticket that couldn't be read is only read again, and anything else is made again.
    static func redo(_ card: ProposalCard) -> String {
        card.canReadAgain ? ProposalTexts.tryAgain : ProposalTexts.redoIt
    }

    // What that button does. asked: who gets asked for another review, or nil when it isn't known.
    package static func goes(_ card: ProposalCard, asked: [String]?) -> String {
        var does = ["Posts this reply on GitHub"]
        if let key = key(card) { does = ["Updates \(key)", "posts the reply on GitHub"] }
        if !card.isComment { does.append("resolves the conversation") }
        if let asked, !asked.isEmpty {
            does.append("asks \(MergeNeed.joined(asked)) for another review")
        }
        let all = MergeNeed.joined(does) + "."
        return asked == nil ? "\(all) \(asksSomebody)" : all
    }

    // How it went, or what's going on. Outside a conversation there was nothing to resolve.
    package static func says(_ card: ProposalCard) -> String? {
        if case .applying = card.phase {
            return key(card).map { "Updating \($0)\u{2026}" } ?? posting
        }
        let text = card.phase.text
        guard card.isComment else { return text }
        if text == ProposalTexts.replied { return "Replied." }
        guard let key = key(card), text == ProposalTexts.updated(key) else { return text }
        return "Updated \(key) and replied."
    }

    // The changes with a little of what's around them, as a change far down a long text wouldn't
    // show while that's folded.
    package static func changes(in pieces: [TextPiece], around: Int = 120) -> [TextPiece] {
        guard pieces.count > 1 else { return pieces }
        return pieces.enumerated().map { index, piece in
            guard piece.mark == .kept, piece.text.count > around * 2 else { return piece }
            let start = index == 0 ? "" : whole(piece.text.prefix(around))
            let end =
                index == pieces.count - 1
                ? "" : String(whole(String(piece.text.suffix(around).reversed())[...]).reversed())
            return TextPiece("\(start)\u{2026}\(end)", .kept)
        }
    }

    // As far as the last line that's whole, or the last word.
    private static func whole(_ text: Substring) -> String {
        guard let end = text.lastIndex(of: "\n") ?? text.lastIndex(of: " ") else {
            return String(text)
        }
        return String(text[...end])
    }

    // The ticket it writes to. nil: only the reply is left to send.
    private static func key(_ card: ProposalCard) -> String? {
        guard case .ticket(let edit)? = card.ask, !edit.doubtful else { return nil }
        return edit.key
    }
}
