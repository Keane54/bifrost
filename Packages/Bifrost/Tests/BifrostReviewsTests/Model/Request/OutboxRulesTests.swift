import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the rules of the outbox", .testTimeLimit)
struct OutboxRulesTests {
    private static func full(_ head: CommitID) throws -> FullPR {
        let member = Rows.person("user-b")
        return FullPR(
            key: try ReviewData.pr(), author: Rows.viewer, headSHA: head,
            threads: [
                FullThread(
                    thread: try Rows.thread("PRRT_1", by: member), isOutdated: false, diffHunk: "",
                    viewerCanReply: true),
                FullThread(
                    thread: try Rows.thread("PRRT_2", by: member), isOutdated: false, diffHunk: "",
                    viewerCanReply: true),
            ],
            comments: [try Rows.comment("IC_1", by: member, body: "Can @user-c look?\nLine 2.")])
    }

    // The plan: the fix commit and its push, then for each item in the order of the round its
    // reply and resolve (a thread) or its PR comment with the quote (a top-level comment), then
    // the review requests. No action, Needs you and a deleted item get no write.
    @Test func thePlanHasTheFixThenEachItemThenTheReviewRequests() throws {
        let head = try ReviewData.commit()
        let ids = try ["PRRT_1", "PRRT_2", "IC_1", "PRRT_9", "PRRT_8"].map(ReviewData.node)
        let outcome = RequestOutcome(
            items: [
                ItemResult(id: ids[2], outcome: .noFix(reply: "It stays.")),
                ItemResult(id: ids[0], outcome: .fixed(by: nil)),
                ItemResult(id: ids[1], outcome: .noAction),
                ItemResult(id: ids[3], outcome: .fixed(by: nil)),
                ItemResult(id: ids[4], outcome: .needsYou(question: "Why?")),
            ],
            commit: CommitPlan(message: "fix: it", paths: ["src/a.swift"]), checks: .passed)
        let outbox = OutboxRules.plan(
            outcome, order: ids, full: try Self.full(head), seen: [:], head: head,
            mergeBase: head, startedAt: Rows.now, signed: true)
        expectEqual(
            outbox.posts.map(\.id),
            [
                "commit", "push", "reply:PRRT_1", "resolve:PRRT_1", "comment:IC_1", "rerequest",
            ])
        #expect(outbox.posts.allSatisfy { $0.state == .todo })
        expectEqual(outbox.posts[1].write, .push(commit: nil, signed: true))
        expectEqual(
            outbox.posts[4].write,
            .comment(
                item: ids[2], quote: "> Can @\u{200B}user-c look?\n> Line 2.",
                text: "It stays.", by: nil, comment: nil))
    }

    // A "Fixed by" text waits for the push: it names the fix commit, or the commit that GitHub
    // made for a signed fix. A fix that did not go drops its commit, its push, its "Fixed by"
    // replies and their resolves; the other writes stay.
    @Test func aFixThatDidNotGoDropsItsReplies() throws {
        let (head, fix, made) = (
            try ReviewData.commit(), try ReviewData.commit(ReviewData.oldHex),
            try ReviewData.commit(ReviewData.baseHex)
        )
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        var outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.now, seen: [:],
            posts: [
                OutboxPost(
                    id: "commit", state: .done,
                    write: .commit(paths: ["a"], message: "m", commit: fix)),
                OutboxPost(id: "push", state: .todo, write: .push(commit: nil, signed: false)),
                try Posts.reply("PRRT_1", nil), try Posts.resolve("PRRT_1"),
                try Posts.reply("PRRT_2", "No."), try Posts.resolve("PRRT_2"),
            ])
        #expect(OutboxRules.body(of: outbox.posts[2], in: outbox) == nil)
        outbox.posts[1].state = .done
        expectEqual(OutboxRules.body(of: outbox.posts[2], in: outbox), "Fixed by \(fix.short)")
        outbox.posts[1].write = .push(commit: made, signed: true)
        expectEqual(OutboxRules.body(of: outbox.posts[2], in: outbox), "Fixed by \(made.short)")
        outbox.posts[1].state = .sending
        OutboxRules.dropFix(&outbox)
        expectEqual(
            outbox.posts.map(\.state), [.dropped, .dropped, .dropped, .dropped, .todo, .todo])
        #expect(OutboxRules.counts(outbox) == (0, 2))
        expectEqual(OutboxRules.openItems(outbox), [one, two])
    }

    // A sent reply is the comment of the viewer with the same text, made at most five minutes
    // before the start of the outbox.
    @Test func aSentReplyIsFoundByItsTextAndTime() throws {
        let viewer = Rows.person(Rows.viewer)
        let start = Rows.at(-10)
        let comments = [
            try Rows.comment("C_OLD", by: viewer, at: Rows.at(-20), body: "We keep it."),
            try Rows.comment(
                "C_OTHER", by: Rows.person("user-b"), at: Rows.at(-9), body: "We keep it."),
            try Rows.comment("C_NEW", by: viewer, at: Rows.at(-14), body: "We keep it.\r\n"),
        ]
        let found = OutboxRules.sentComment(
            "We keep it.", in: comments, viewer: Rows.viewer.uppercased(), since: start)
        expectEqual(found?.id, (try ReviewData.node("C_NEW")))
    }

    // A reply sends its text without AI credit, and one that was nothing but credit sends
    // nothing. A cut-off reply is looked for in both forms, since an earlier version sent the
    // stored text with its credit (docs/behaviour/reviews.md, "AI credit").
    @Test func aReplyLosesItsCreditAndIsLookedForInBothForms() throws {
        let head = try ReviewData.commit()
        let stored = "We keep it.\n\nCo-Authored-By: Claude <noreply@anthropic.com>"
        let posts = [
            try Posts.reply("PRRT_1", stored, .sending), try Posts.reply("PRRT_2", "Plain."),
            try Posts.reply("PRRT_3", "Generated with Claude Code"),
        ]
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [:], posts: posts)
        expectEqual(OutboxRules.body(of: posts[0], in: outbox), "We keep it.")
        expectEqual(OutboxRules.sentForms(of: posts[0], in: outbox), ["We keep it.", stored])
        expectEqual(OutboxRules.sentForms(of: posts[1], in: outbox), ["Plain."])
        #expect(OutboxRules.body(of: posts[2], in: outbox) == nil)
    }

    // A refusal of GitHub drops the outbox, because it would come again in each run, but not a
    // refusal for the rate limit. A failure of the network or of the login keeps the outbox.
    @Test func onlyARefusalThatComesAgainDropsTheOutbox() {
        #expect(OutboxRules.lasts(.refused("Could not resolve to a User")))
        #expect(OutboxRules.lasts(.refused("")))
        #expect(!OutboxRules.lasts(.refused("You have exceeded a secondary rate limit")))
        #expect(!OutboxRules.lasts(.refused("API rate limit exceeded")))
        #expect(!OutboxRules.lasts(.refused("was submitted too quickly")))
        let kept: [GitHubError] = [
            .unknownOutcome("connection reset"), .timedOut, .badAnswer, .notLoggedIn,
            .notInstalled,
        ]
        for error in kept { #expect(!OutboxRules.lasts(error), "\(error)") }
    }

    // The end of the writes: an item whose writes all went is handled; an item with a dropped
    // write (a resolve that a newer trusted comment dropped) and no write that waits is held;
    // an item with a write that waits stays in the outbox. The open commit keeps the worktree.
    @Test func theEndHandlesTheDoneItemsAndHoldsTheDroppedOnes() throws {
        let head = try ReviewData.commit()
        let ids = try ["PRRT_1", "PRRT_2", "PRRT_3"].map(ReviewData.node)
        func reply(_ index: Int, _ state: PostState) -> OutboxPost {
            OutboxPost(
                id: "reply:\(ids[index].text)", state: state,
                write: .reply(item: ids[index], text: "Ok.", by: nil, comment: nil))
        }
        func resolve(_ index: Int, _ state: PostState) -> OutboxPost {
            OutboxPost(
                id: "resolve:\(ids[index].text)", state: state, write: .resolve(item: ids[index]))
        }
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [ids[0]: Rows.at(-60)],
            posts: [
                reply(0, .done), resolve(0, .done), reply(1, .done), resolve(1, .dropped),
                reply(2, .done), resolve(2, .todo),
            ])
        var state = PRState()
        let handled = OutboxRules.settle(&state, outbox, now: Rows.now)
        expectEqual(handled, [ids[0]])
        expectEqual(state.handled[ids[0]], Handled(at: Rows.now, lastReplyAt: Rows.at(-60)))
        expectEqual(state.held, [ids[1]])
        #expect(!OutboxRules.commitOpen(outbox))
        var committing = outbox
        committing.posts.insert(
            OutboxPost(
                id: OutboxRules.commitID, state: .sending,
                write: .commit(paths: ["a.txt"], message: "fix", commit: nil)), at: 0)
        #expect(OutboxRules.commitOpen(committing))
    }

    // The pushed head is the commit the done push names: the fix, a merge with the branch, or
    // the commit GitHub made for a signed fix. A push that isn't done, or no push, gives none.
    @Test func thePushedHeadIsTheCommitOfTheDonePush() throws {
        let (head, fix, merged) = (
            try ReviewData.commit(), try ReviewData.commit(ReviewData.oldHex),
            try ReviewData.commit(ReviewData.baseHex)
        )
        var outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.now, seen: [:],
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .done,
                    write: .commit(paths: ["a.txt"], message: "fix", commit: fix)),
                OutboxPost(
                    id: OutboxRules.pushID, state: .sending,
                    write: .push(commit: nil, signed: false)),
            ])
        #expect(OutboxRules.pushedHead(outbox) == nil)
        outbox.posts[1] = OutboxPost(
            id: OutboxRules.pushID, state: .done, write: .push(commit: merged, signed: false))
        expectEqual(OutboxRules.pushedHead(outbox), merged)
        outbox.posts[1].state = .dropped
        #expect(OutboxRules.pushedHead(outbox) == nil)
        outbox.posts.removeLast()
        #expect(OutboxRules.pushedHead(outbox) == nil)
    }

    // An Apply of a held change starts with its commit made already, then its push, so no fix
    // commit runs. Each item gets a "Fixed by" reply and a resolve, or a PR comment with the
    // quote, and the outbox sits on the change's base. A held reply gets its own text and no
    // commit or push, on the head of the read. The flag survives the file.
    @Test func anApplyPlanStartsWithTheHeldCommitMade() throws {
        let (head, base, held) = (
            try ReviewData.commit(), try ReviewData.commit(ReviewData.baseHex),
            try ReviewData.commit(ReviewData.oldHex)
        )
        let ids = try ["PRRT_1", "IC_1", "PRRT_9"].map(ReviewData.node)
        let change = HeldChange(
            owner: ids[0], commit: held, base: base, message: "ci: read-only",
            paths: [".github/workflows/ci.yml"], stat: DiffStat(files: 1, added: 1, removed: 1))
        let seen = [ids[0]: Rows.at(-120), ids[1]: Rows.at(-90), ids[2]: Rows.at(-60)]
        let outbox = OutboxRules.planApply(
            items: ids, change: change, reply: "Not used.", full: try Self.full(head), seen: seen,
            startedAt: Rows.now, signed: true)
        #expect(outbox.applying && !outbox.own && outbox.seen == seen)
        #expect(outbox.headSHA == base && outbox.mergeBase == base)
        expectEqual(
            outbox.posts.map(\.id),
            [
                "commit", "push", "reply:PRRT_1", "resolve:PRRT_1", "comment:IC_1", "rerequest",
            ])
        expectEqual(outbox.posts.map(\.state), [.done, .todo, .todo, .todo, .todo, .todo])
        expectEqual(
            outbox.posts[0].write,
            .commit(paths: change.paths, message: change.message, commit: held))
        expectEqual(outbox.posts[1].write, .push(commit: nil, signed: true))
        expectEqual(outbox.posts[2].write, .reply(item: ids[0], text: nil, by: nil, comment: nil))
        expectEqual(
            outbox.posts[4].write,
            .comment(
                item: ids[1], quote: "> Can @\u{200B}user-c look?\n> Line 2.", text: nil,
                by: nil, comment: nil))
        #expect(!OutboxRules.commitOpen(outbox))
        // The "Fixed by" text waits for the push, then names the held commit.
        #expect(OutboxRules.body(of: outbox.posts[2], in: outbox) == nil)
        var pushed = outbox
        pushed.posts[1] = OutboxPost(
            id: OutboxRules.pushID, state: .done, write: .push(commit: held, signed: false))
        expectEqual(OutboxRules.body(of: pushed.posts[2], in: pushed), "Fixed by \(held.short)")

        let reply = OutboxRules.planApply(
            items: [ids[0]], change: nil, reply: "Thanks @user-b, it stays.",
            full: try Self.full(head), seen: [ids[0]: Rows.at(-120)], startedAt: Rows.now,
            signed: true)
        #expect(reply.applying && reply.headSHA == head && reply.mergeBase == head)
        expectEqual(reply.posts.map(\.id), ["reply:PRRT_1", "resolve:PRRT_1", "rerequest"])
        expectEqual(
            OutboxRules.body(of: reply.posts[0], in: reply), "Thanks @\u{200B}user-b, it stays.")

        var dropped = DroppedFields()
        expectEqual(Outbox(stored: outbox.stored, dropped: &dropped), outbox)
        expectEqual(outbox.stored.object?["applying"], .bool(true))
        var plain = outbox
        plain.applying = false
        #expect(plain.stored.object?["applying"] == nil)
        #expect(plain.stored.object?["stopped"] == nil)
        var stopped = outbox
        stopped.stopped = true
        expectEqual(Outbox(stored: stopped.stored, dropped: &dropped), stopped)
        var damaged = outbox.stored.object ?? [:]
        damaged["applying"] = "yes"
        #expect(Outbox(stored: .object(damaged), dropped: &dropped) == nil)
        // The people the user confirmed are in the file, and so is that no names were shown.
        for confirmed in [["user-b"], [], nil] as [[String]?] {
            stopped.confirmed = confirmed
            let read = Outbox(stored: stopped.stored, dropped: &dropped)
            #expect(read == stopped && read?.confirmed == confirmed)
        }

        // An answer that may be on GitHub from an earlier Apply starts as sending, and the outbox
        // from that Apply's start, so the writes look for it before they post.
        let again = OutboxRules.planApply(
            items: ids, change: change, reply: nil, full: try Self.full(head), seen: seen,
            startedAt: Rows.now, signed: false,
            sent: [ids[1]: Rows.at(-20), try ReviewData.node("PRRT_7"): Rows.at(-90)])
        expectEqual(again.startedAt, Rows.at(-20))
        expectEqual(
            again.posts.map(\.state), [.done, .todo, .todo, .todo, .sending, .todo])
    }

    // An Apply of a held CI fix alone has the commit and the push and nothing else: it answers no
    // comment, so it asks nobody for a new review, as the round's own push wouldn't.
    @Test func anApplyOfAHeldCIFixAsksForNoReview() throws {
        let (head, held) = (try ReviewData.commit(), try ReviewData.commit(ReviewData.oldHex))
        let change = HeldChange(
            owner: CIHold.item, commit: held, base: head, message: "fix: the limit",
            paths: ["src/limit.ts"], stat: DiffStat(files: 1, added: 1, removed: 1))
        let outbox = OutboxRules.planApply(
            items: [CIHold.item], change: change, reply: nil, full: try Self.full(head),
            seen: [CIHold.item: Rows.at(-5)], startedAt: Rows.now, signed: false)
        #expect(outbox.posts.map(\.id) == ["commit", "push"] && outbox.headSHA == head)
        #expect(OutboxRules.applied(outbox).isEmpty)
        var pushed = outbox
        pushed.posts[1].state = .done
        expectEqual(OutboxRules.applied(pushed), [CIHold.item])
    }

    // An applying outbox that drops holds no item. An item whose writes all went is handled, an
    // item whose reply went loses its proposal so it's never posted twice, an item whose reply
    // may have gone (sending) keeps it with the outbox's start so the next Apply looks for the
    // reply first, and an item whose reply never went keeps its proposal as it is. A round's
    // outbox holds its open items as before.
    @Test func anApplyOutboxThatDropsHoldsNoItem() throws {
        let head = try ReviewData.commit()
        let ids = try ["PRRT_1", "PRRT_2", "PRRT_3", "PRRT_4"].map(ReviewData.node)
        let posts = [
            try Posts.reply("PRRT_1", "Ok.", .done), try Posts.resolve("PRRT_1", .done),
            try Posts.reply("PRRT_2", "Ok.", .done), try Posts.resolve("PRRT_2", .todo),
            try Posts.reply("PRRT_3", "Ok.", .todo), try Posts.resolve("PRRT_3", .todo),
            try Posts.reply("PRRT_4", "Ok.", .sending), try Posts.resolve("PRRT_4", .todo),
            Posts.rerequest(),
        ]
        var state = PRState()
        for id in ids {
            state.questions[id] = Question(
                text: "Keep it?", ask: .reply("Ok."), place: "src/a.swift", at: Rows.at(-30),
                seenUntil: Rows.at(-60))
        }
        state.outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
            seen: Dictionary(uniqueKeysWithValues: ids.map { ($0, Rows.at(-60)) }), posts: posts,
            applying: true)
        expectEqual(OutboxRules.applied(try #require(state.outbox)), [ids[0], ids[1]])
        expectEqual(OutboxRules.maybeSent(try #require(state.outbox)), [ids[3]])
        var round = state
        round.outbox?.applying = false

        expectEqual(state.dropOutbox(now: Rows.now, hold: false), [ids[0]])
        #expect(state.outbox == nil && state.held.isEmpty)
        expectEqual(state.handled[ids[0]], Handled(at: Rows.now, lastReplyAt: Rows.at(-60)))
        expectEqual(Set(state.questions.keys), [ids[2], ids[3]])
        #expect(state.questions[ids[2]]?.sentFrom == nil)
        expectEqual(state.questions[ids[3]]?.sentFrom, Rows.at(-10))
        // The stamp survives the file. A damaged one falls back to the question's own time, so
        // the next Apply still looks on GitHub before it posts, and the log names the field.
        let stamped = try #require(state.questions[ids[3]])
        var dropped = DroppedFields()
        expectEqual(Question(stored: stamped.stored, dropped: &dropped), stamped)
        #expect(dropped.sorted.isEmpty)
        var fields = stamped.stored.object ?? [:]
        fields["sentFrom"] = "soon"
        let read = try #require(Question(stored: .object(fields), dropped: &dropped))
        #expect(read.sentFrom == stamped.at && read.ask == stamped.ask)
        expectEqual(dropped.sorted, ["prs.questions.sentFrom"])

        expectEqual(round.dropOutbox(now: Rows.now, hold: true), [ids[0]])
        #expect(round.held == [ids[1], ids[2], ids[3]] && round.questions.count == 4)
    }
}
