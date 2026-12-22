// Whether a write into a conversation may still go (docs/behaviour/reviews.md, "Finished on
// GitHub"). Every Apply and every round asks this before a push that's for the conversation, a
// reply and a resolve. "Not known" is never a yes.
import Foundation

package enum MayGo: Sendable, Equatable {
    case yes
    // It's resolved, so there's nothing left to say there.
    case resolved
    // Somebody wrote there after the answer was written. nil when only the comment's ID is known.
    case newComment(PRComment?)
    // GitHub doesn't say how the conversation is, or what's newest in it.
    case notKnown

    // What the small read right before a write says (RequestQueries.state).
    package struct Newest: Sendable, Equatable {
        package var resolved: Bool?
        // The IDs of its newest two comments, oldest first, or nil when one is missing.
        package var ids: [NodeID]?
    }

    // thread: the conversation by the last full read. now: the small read since, if there was one.
    // seen: the time of the newest comment the answer was written for. known: Bifrost's own
    // replies, and the comments the user was shown. reply: the reply this run made there, which
    // has to be the last one, with nothing unknown just before it. An edit of an older comment
    // isn't new, since its ID stays the same.
    package static func of(
        _ thread: PRThread, now: Newest? = nil, seen: Date?, known: Set<NodeID>,
        reply: NodeID? = nil, isBroughtBack: Bool = false
    ) -> MayGo {
        guard let resolved = now.map(\.resolved) ?? thread.resolved else { return .notKnown }
        if resolved && !isBroughtBack { return .resolved }
        guard let last = thread.comments.last, !thread.commentsCut else { return .notKnown }
        let new = thread.comments.last {
            $0.createdAt > seen ?? .distantPast && !known.contains($0.id)
        }
        if let new { return .newComment(new) }
        guard let now else { return .yes }
        guard let ids = now.ids else { return .notKnown }
        // One of Bifrost's own that the full read didn't have counts too: with that and the reply
        // as the newest two, a question before them wouldn't show.
        let read = Set(thread.comments.map(\.id))
        if ids.contains(where: { !read.contains($0) && $0 != reply }) {
            return .newComment(nil)
        }
        let isAdded = reply.map { !read.contains($0) } ?? false
        let count = min(2, thread.comments.count + (isAdded ? 1 : 0))
        let newest = isAdded ? reply : last.id
        return ids.count == count && ids.last == newest ? .yes : .notKnown
    }
}
