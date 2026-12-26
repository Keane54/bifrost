// What one read says about a conversation (docs/behaviour/reviews.md, "Finished on GitHub").
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("whether a conversation still needs an answer", .testTimeLimit)
struct ThreadNeedTests {
    // A reviewer's comment two hours ago, then the given ones, each with its minutes before now.
    private static func thread(
        _ later: [(author: Author, minutes: Double)] = [], resolved: Bool? = false,
        cut: Bool = false
    ) throws -> PRThread {
        var thread = try Rows.thread(
            "PRRT_1", by: Rows.person("user-b"), resolved: resolved,
            replies: later.enumerated().map {
                try Rows.comment("PRRC_\($0.offset)", by: $0.element.author,
                    at: Rows.at($0.element.minutes))
            })
        thread.commentsCut = cut
        return thread
    }

    private static func need(
        _ thread: PRThread?, posted: Set<NodeID> = [], since: Date? = nil
    ) -> ThreadNeed {
        ThreadNeed.of(thread, viewer: Rows.viewer, posted: posted, since: since)
    }

    // GitHub's word wins over who spoke last, and a read that doesn't say is never a reason.
    @Test func onlyGitHubSaysAConversationIsResolved() throws {
        let you = Rows.person(Rows.viewer)
        expectEqual(Self.need(try Self.thread([(you, -60)], resolved: true)), .resolved)
        expectEqual(Self.need(try Self.thread(resolved: true, cut: true)), .resolved)
        expectEqual(Self.need(try Self.thread([(you, -60)], resolved: nil)), .unknown)
        expectEqual(Self.need(nil), .unknown)
        expectEqual(Self.need(try Self.thread()), .open)
    }

    // The user's own last word answers it, but not one Bifrost posted, one before the time that
    // counts, one a reviewer or Copilot answered, or one in a thread with comments left out. An
    // outsider's comment after it changes nothing.
    @Test func theUsersLastWordAnswersIt() throws {
        let (you, reviewer) = (Rows.person(Rows.viewer.uppercased()), Rows.person("user-c"))
        let answered = try Self.thread([(you, -60)])
        expectEqual(Self.need(answered), .answered)
        expectEqual(Self.need(answered, since: Rows.at(-90)), .answered)
        expectEqual(Self.need(answered, since: Rows.at(-30)), .open)
        expectEqual(Self.need(answered, posted: [try Rows.node("PRRC_0")]), .open)
        expectEqual(Self.need(try Self.thread([(you, -60)], cut: true)), .open)
        expectEqual(Self.need(try Self.thread([(you, -60), (reviewer, -50)])), .open)
        expectEqual(Self.need(try Self.thread([(you, -60), (Rows.copilot, -50)])), .open)
        expectEqual(
            Self.need(try Self.thread([(you, -60), (reviewer, -50), (you, -40)])), .answered)
        let outsider = Rows.person("user-d", .none)
        expectEqual(Self.need(try Self.thread([(you, -60), (outsider, -50)])), .answered)
    }
}
