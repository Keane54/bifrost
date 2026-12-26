import BifrostReviews

// A change Bifrost has ready for you, with the card it came on.
package struct ReadyFix: Identifiable, Equatable {
    package let card: ProposalCard
    package let change: HeldChange

    init?(_ card: ProposalCard) {
        guard case .change(let change)? = card.ask else { return nil }
        self.card = card
        self.change = change
    }

    package var id: CardID { card.id }
    // Nobody waits for it any more, so it counts nowhere.
    package var isUnused: Bool { card.isQuiet || card.isUnusedFix }

    // Why the page can't show the commit that would go.
    package enum Problem: Equatable {
        // It doesn't come out the same on this one.
        case newCommit(CommitID)
        case gone
        // Trying again can help.
        case notRead(String?)
    }

    // What your draft says in a conversation the fix is for, or would say once the fix is in it.
    package struct Answer: Equatable {
        package var conversation: NodeID
        // nil: nothing is said there.
        package var text: String?
        // Your own that's still unfinished stays behind, and so does the tick then.
        package var isFinished: Bool
        package var resolves: Bool
    }
}
