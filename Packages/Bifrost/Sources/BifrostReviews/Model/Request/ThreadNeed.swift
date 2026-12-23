// What one read of a PR says about a conversation: whether it still needs an answer. Bifrost keeps
// no list of finished conversations of its own, since GitHub knows, so this only reads GitHub's
// answer. Whoever is about to write in a conversation asks it first (docs/behaviour/reviews.md,
// "Finished on GitHub").
import Foundation

package enum ThreadNeed: Sendable, Equatable {
    // GitHub says it's open, and nobody has answered it for the user.
    case open
    // GitHub says it's resolved, whoever had the last word.
    case resolved
    // GitHub says it's open, and the user had the last word, in a comment Bifrost didn't post.
    case answered
    // The read doesn't list the conversation or doesn't say, which is never a reason to stop or to
    // call it finished.
    case unknown

    // posted: the comments Bifrost posted itself, which are never the user's word. since: only a
    // comment of the user after it counts, for a write that was made ready then. A thread with
    // comments the read left out isn't answered, as a reviewer's may be among them, unless they're
    // the first ones, since those came before the last word.
    package static func of(
        _ thread: PRThread?, viewer: String, posted: Set<NodeID>, since: Date? = nil
    ) -> ThreadNeed {
        guard let thread, let resolved = thread.resolved else { return .unknown }
        if resolved { return .resolved }
        let asked = thread.comments.filter { Authors.isTrusted($0.author, viewer: viewer) }
            .map(\.createdAt).max()
        let said = thread.comments.filter {
            $0.author.login.lowercased() == viewer.lowercased() && !posted.contains($0.id)
        }.map(\.createdAt).max()
        guard !thread.commentsCut || thread.lacksFirst, let asked, let said,
            said > max(asked, since ?? asked)
        else { return .open }
        return .answered
    }
}
