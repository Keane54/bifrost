// Whether a write into a conversation may still go (docs/behaviour/reviews.md, "Finished on
// GitHub").
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("whether a write may still go", .testTimeLimit)
struct MayGoTests {
    // A reviewer's comment PRRT_1c two hours ago, then a comment for each ID, one minute apart.
    private static func thread(
        _ later: [String] = [], resolved: Bool? = false, cut: Bool = false
    ) throws -> PRThread {
        var thread = try Rows.thread(
            "PRRT_1", by: Rows.person("user-b"), resolved: resolved,
            replies: later.enumerated().map {
                try Rows.comment($0.element, by: Rows.person("user-c"),
                    at: Rows.at(-60 + Double($0.offset)))
            })
        thread.commentsCut = cut
        return thread
    }

    private static func ask(
        _ thread: PRThread, now ids: [String]? = nil, resolved: Bool?? = .none,
        known: [String] = [], reply: String? = nil, back: Bool = false
    ) throws -> MayGo {
        let small = resolved.map { now in
            MayGo.Newest(resolved: now, ids: ids.map { $0.compactMap(NodeID.init) })
        }
        return MayGo.of(
            thread, now: small, seen: Rows.at(-120),
            known: Dictionary(
                uniqueKeysWithValues: try known.map { (try Rows.node($0), Date.distantFuture) }),
            reply: try reply.map(Rows.node), isBroughtBack: back)
    }

    // Only a read that says all of it is a yes.
    @Test func whatGitHubDoesntSayIsNeverAYes() throws {
        try expectEqual(Self.ask(Self.thread()), .yes)
        try expectEqual(Self.ask(Self.thread(resolved: nil)), .notKnown)
        try expectEqual(Self.ask(Self.thread(cut: true)), .notKnown)
        let id = try Self.thread().comments[0].id.text
        try expectEqual(Self.ask(Self.thread(), now: [id], resolved: false), .yes)
        try expectEqual(Self.ask(Self.thread(), now: [id], resolved: .some(nil)), .notKnown)
        try expectEqual(Self.ask(Self.thread(), now: nil, resolved: false), .notKnown)
        try expectEqual(Self.ask(Self.thread(), now: [], resolved: false), .notKnown)
    }

    // The newest read wins, and one the user brought back counts as open.
    @Test func aResolvedConversationTakesNothing() throws {
        let id = try Self.thread().comments[0].id.text
        try expectEqual(Self.ask(Self.thread(resolved: true)), .resolved)
        try expectEqual(Self.ask(Self.thread(), now: [id], resolved: true), .resolved)
        try expectEqual(Self.ask(Self.thread(resolved: true), back: true), .yes)
        try expectEqual(Self.ask(Self.thread(resolved: true), now: [id], resolved: false), .yes)
    }

    // Anybody's comment counts, unless Bifrost made it or the user was shown it.
    @Test func aNewCommentIsSeenWhereverItComes() throws {
        let asked = try Self.thread(["PRRC_Q"])
        try expectEqual(Self.ask(asked), .newComment(asked.comments[1]))
        try expectEqual(Self.ask(asked, known: ["PRRC_Q"]), .yes)
        let id = try Self.thread().comments[0].id.text
        try expectEqual(
            Self.ask(Self.thread(), now: [id, "PRRC_Q"], resolved: false), .newComment(nil))
        // Before a resolve, the last has to be the reply, and the one before it known.
        func after(_ ids: [String]) throws -> MayGo {
            try Self.ask(
                Self.thread(), now: ids, resolved: false, known: ["PRRC_R"], reply: "PRRC_R")
        }
        try expectEqual(after([id, "PRRC_R"]), .yes)
        try expectEqual(after(["PRRC_Q", "PRRC_R"]), .newComment(nil))
        try expectEqual(after(["PRRC_R", "PRRC_Q"]), .newComment(nil))
        // Another reply of Bifrost's in between could hide a question before it.
        try expectEqual(
            Self.ask(
                Self.thread(), now: ["PRRC_P", "PRRC_R"], resolved: false,
                known: ["PRRC_P", "PRRC_R"], reply: "PRRC_R"), .newComment(nil))
        try expectEqual(after(["PRRC_R"]), .notKnown)
        try expectEqual(after([id]), .notKnown)
    }

    // An edit since the round read the comment, or since the user was shown it, is new. One of
    // Bifrost's own replies never is.
    @Test func anEditIsNewUntilSomebodyHasSeenIt() throws {
        var thread = try Self.thread()
        thread.comments[0].editedAt = Rows.at(-30)
        let comment = thread.comments[0]
        func ask(seen: Double = -120, _ known: [NodeID: Date] = [:]) -> MayGo {
            MayGo.of(thread, seen: Rows.at(seen), known: known)
        }
        expectEqual(ask(), .newComment(comment))
        expectEqual(ask(seen: -30), .yes)
        expectEqual(ask([comment.id: Rows.at(-40)]), .newComment(comment))
        expectEqual(ask([comment.id: Rows.at(-30)]), .yes)
        expectEqual(ask([comment.id: .distantFuture]), .yes)
    }

    // The reply is in the full read already, with a comment after it that the user was shown.
    @Test func aShownCommentAfterTheReplyIsNoSurprise() throws {
        let thread = try Self.thread(["PRRC_R", "PRRC_Q"])
        try expectEqual(
            Self.ask(
                thread, now: ["PRRC_R", "PRRC_Q"], resolved: false, known: ["PRRC_R", "PRRC_Q"],
                reply: "PRRC_R"), .yes)
    }
}
