// Whether an answer or a fix may still go, by what GitHub has right before it does
// (docs/behaviour/reviews.md, "The push and the writes"). ProposalApply and RoundWrites ask before
// they write anything.
import BifrostFoundation
import Foundation

package enum ApplyNeed {
    // Why the writes for the items must not go, by a fresh read (MayGo): GitHub doesn't say how one
    // of their conversations is, every one of them is resolved or gone, or one that isn't has a new
    // comment. nil: they may. One the user brought back counts as open (ThreadMark), also a change
    // whose comment is gone, but not a reply, which has nowhere to go. A comment outside a
    // conversation only has an edit that can be new. isNeeded: another conversation, which isn't
    // among the items, still waits for them.
    package static func refusal(
        _ items: some Collection<NodeID>, full: FullPR, questions: [NodeID: Question],
        seen: [NodeID: Date], known: [NodeID: Date], viewer: String, isNeeded: Bool = false
    ) -> RoundFailure? {
        var isNeeded = isNeeded || items.isEmpty
        var isGone = true
        var new: RoundFailure?
        for item in items {
            let isBroughtBack = questions[item]?.thread == .broughtBack
            guard let thread = full.prThreads.first(where: { $0.id == item }) else {
                let request = full.request(of: item)?.comment
                if request != nil || item == CIHold.item {
                    isNeeded = true
                } else if isBroughtBack, case .change? = questions[item]?.ask {
                    isNeeded = true
                }
                if let request, request.editedAt != nil,
                    MayGo.isNew(request, seen: seen[item], known: known)
                {
                    new = new
                        ?? newComment(request, seen: seen[item], known: known, viewer: viewer)
                }
                continue
            }
            isGone = false
            switch MayGo.of(
                thread, seen: seen[item], known: known, isBroughtBack: isBroughtBack)
            {
            case .notKnown, .newComment(nil): return .notChecked
            case .resolved: break
            case .newComment(let comment?):
                new = new ?? newComment(comment, seen: seen[item], known: known, viewer: viewer)
                isNeeded = true
            case .yes: isNeeded = true
            }
        }
        if let new { return new }
        return isNeeded ? nil : isGone ? .commentGone : .alreadyResolved
    }

    // The stop that shows a new comment. One that was there before, by when it was made or because
    // the user was shown it, can only be new by an edit.
    package static func newComment(
        _ comment: PRComment, seen: Date?, known: [NodeID: Date], viewer: String
    ) -> RoundFailure {
        .newComment(
            comment, isYours: comment.author.login.lowercased() == viewer.lowercased(),
            isEdit: known[comment.id] != nil || comment.createdAt <= seen ?? .distantPast)
    }

    // Whether nobody waits for a round's fix any more, by a fresh read: every item it's for is
    // resolved or deleted, or the user had the last word there since the round read it. Such a fix
    // goes on a card and never by itself. nil: GitHub doesn't say for one of them.
    package static func isOver(
        _ items: [NodeID], full: FullPR, viewer: String, posted: Set<NodeID>, seen: [NodeID: Date]
    ) -> Bool? {
        var isOver = !items.isEmpty
        for item in items {
            guard let thread = full.prThreads.first(where: { $0.id == item }) else {
                if full.request(of: item) != nil {
                    isOver = false
                } else if full.truncated {
                    return nil
                }
                continue
            }
            switch ThreadNeed.of(thread, viewer: viewer, posted: posted, since: seen[item]) {
            case .unknown: return nil
            case .open where thread.commentsCut: return nil
            case .open: isOver = false
            case .resolved, .answered: break
            }
        }
        return isOver
    }
}
