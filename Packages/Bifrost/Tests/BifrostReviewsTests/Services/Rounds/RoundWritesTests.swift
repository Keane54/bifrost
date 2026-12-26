// The writes of a request round (docs/behaviour/reviews.md, "The push and the writes"): a Reviews
// store in a temporary folder and the fake GitHub, with outboxes of replies, resolves and review
// requests. No test here makes a commit or a push.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the writes of a request round", .serialized, .testTimeLimit)
struct RoundWritesTests {
    // A member answered thread 1 after the round read it. The agent wrote its reply without that,
    // so the reply doesn't go, the thread stays open and its item waits in held for a round that
    // has read it. Thread 2 gets its reply, with the mentions broken, and its resolve. The writes
    // wait one second between two writes.
    @Test func aThreadThatATrustedAuthorAnsweredIsNotResolved() async throws {
        let newer = WritesData.Comment(
            id: "PRRC_N", login: "user-c", body: "And this too.", at: Rows.at(-30))
        let clock = GapClock()
        let f = try await WritesFixture(clock: clock) {
            WritesData.github(
                head: $0,
                threads: [
                    WritesData.thread("PRRT_1", replies: [newer]), WritesData.thread("PRRT_2"),
                ])
        }
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let seen = [first: Rows.at(-120), second: Rows.at(-120)]
        await f.save(
            f.outbox(
                [
                    try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1"),
                    try Posts.reply("PRRT_2", "Thanks @user-b, no change needed."),
                    try Posts.resolve("PRRT_2"), Posts.rerequest(),
                ], seen: seen))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(
            f.written,
            [
                .replyToThread(thread: second, body: "Thanks @\u{200B}user-b, no change needed."),
                .resolveThread(second),
            ])
        expectEqual(clock.spans, [RoundWrites.postGap])
        let state = try #require(f.state)
        #expect(state.outbox == nil && state.held == [first])
        expectEqual(state.handled[second], Handled(at: Rows.now, lastReplyAt: Rows.at(-120)))
        #expect(state.handled[first] == nil)
        let posted = f.store.state.posted
        expectEqual(posted.map(\.id), [try ReviewData.node("PRRC_R1")])
        expectEqual(posted.first?.body, "Thanks @\u{200B}user-b, no change needed.")
        await f.end()
    }

    // Your own submission still has a reply for thread 1, so the round leaves that one out and its
    // item waits. The rest goes once the submission has given back the PR's turn. An Apply is your
    // own click, so it leaves nothing out.
    @Test(arguments: [false, true])
    func aRoundLeavesOutWhatYourSubmissionHolds(isApply: Bool) async throws {
        let f = try await WritesFixture {
            WritesData.github(
                head: $0, threads: [WritesData.thread("PRRT_1"), WritesData.thread("PRRT_2")])
        }
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        var draft = ReviewDraft()
        draft.replies = [
            DraftReply(
                conversation: first, lastSeen: Rows.at(-120), text: "Later.", finished: true)
        ]
        let list = try Submission.list(
            draft, nil, on: PRNow(key: f.pr, head: f.head, target: "main", tip: f.head),
            mergeBases: [], account: WritesData.viewer, isOwn: true, known: [], at: Rows.now,
            shows: { _ in true }
        ).get()
        #expect(await f.store.files.save(f.pr) { _ = $0.start(list) })
        var made = f.outbox(
            [
                try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1"),
                try Posts.reply("PRRT_2", "No change needed."), try Posts.resolve("PRRT_2"),
            ], seen: [first: Rows.at(-120), second: Rows.at(-120)])
        made.applying = isApply
        await f.save(made)
        let outbox = try #require(f.state?.outbox)

        await f.turns.take(f.pr)
        let run = Task { try await f.writes.run(outbox, for: f.pr) }
        for _ in 1...20 { await Task.yield() }
        #expect(f.github.calls.isEmpty)
        f.turns.give(f.pr)
        _ = try await run.value
        expectEqual(
            f.written,
            (isApply
                ? [.replyToThread(thread: first, body: "We keep it."), .resolveThread(first)] : [])
                + [
                    .replyToThread(thread: second, body: "No change needed."),
                    .resolveThread(second),
                ])
        #expect(f.state?.outbox == nil)
        expectEqual(f.state?.held, isApply ? [] : [first])
        await f.end()
    }

    // A reviewer whose latest review requests changes and whose threads are all resolved gets a
    // new review request, once for each head commit. A bot, Copilot, a reviewer with an open
    // thread and a reviewer who approved get none.
    @Test func aReviewerIsAskedOncePerHeadAndNeverABot() async throws {
        let resolved = WritesData.thread("PRRT_1", resolved: true)
        var open = WritesData.thread("PRRT_2")
        open.comments[0].login = "user-c"
        let f = try await WritesFixture {
            WritesData.github(
                head: $0, threads: [resolved, open],
                decisions: [
                    .init(login: "user-b"), .init(login: "user-c"),
                    .init(login: "ci-bot", typename: "Bot"),
                    .init(login: Authors.copilotLogin, typename: "Bot"),
                    .init(login: "user-d", state: "APPROVED"),
                ])
        }
        await f.save(f.outbox([Posts.rerequest()]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        let node = try #require(NodeID(WritesData.prNode))
        let userB = try ReviewData.node("U_user-b")
        expectEqual(f.written, [.requestReviews(pr: node, users: [userB])])
        expectEqual(f.state?.askedReviewers, ["user-b": f.head])
        // A later round on the same head asks nobody again.
        await f.save(f.outbox([Posts.rerequest()]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(f.written.count, 1)
        await f.end()
    }

    // Bifrost quits during the gap after the first reply: the next start sends only the writes
    // that were not done, and the first reply goes once in all.
    @Test func aQuitMidRoundResumesOnlyTheUnsentWrites() async throws {
        let manual = ManualClock()
        let f = try await WritesFixture(clock: manual) {
            WritesData.github(
                head: $0, threads: [WritesData.thread("PRRT_1"), WritesData.thread("PRRT_2")])
        }
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let seen = [first: Rows.at(-120), second: Rows.at(-120)]
        await f.save(
            f.outbox(
                [
                    try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1"),
                    try Posts.reply("PRRT_2", "No change needed."), try Posts.resolve("PRRT_2"),
                    Posts.rerequest(),
                ], seen: seen),
            posting: true, items: seen)
        let quit = Task { await f.resume(clock: manual) }
        await waitUntil { manual.sleeperCount == 1 }
        quit.cancel()
        await ended(quit)
        expectEqual(f.written, [.replyToThread(thread: first, body: "We keep it.")])
        expectEqual(f.state?.round?.phase, .posting)
        expectEqual(f.state?.outbox?.posts.map(\.state), [.done, .todo, .todo, .todo, .todo])

        // The next start, on a clock that does not wait.
        await f.resume()
        expectEqual(
            f.written,
            [
                .replyToThread(thread: first, body: "We keep it."), .resolveThread(first),
                .replyToThread(thread: second, body: "No change needed."), .resolveThread(second),
            ])
        let state = try #require(f.state)
        #expect(state.round == nil && state.lastError == nil && state.outbox == nil)
        #expect(state.handled[first] != nil && state.handled[second] != nil)
        await f.end()
    }

    // The list of writes was damaged, so the read of the file left it out, and the round was
    // posting when Bifrost quit. The next start ends the round and says so, sends nothing, and the
    // round's items wait for another one.
    @Test func aPostingRoundWithNoWritesEndsAtTheStart() async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        await f.save(f.outbox([]), posting: true, items: [item: Rows.at(-120)])
        await f.store.update { $0.prs[pr]?.outbox = nil }
        await f.resume()
        #expect(f.github.calls.isEmpty)
        #expect(f.state?.round == nil && f.state?.held == [item])
        expectEqual(f.state?.lastError, RoundFailure.endFailed.message(for: .request))
        await f.end()
    }

    // The PR's work is dropped while a reply goes, for example because the PR merged. The writes
    // stop there, and saving how far they got doesn't bring the dropped ones back.
    @Test func writesThatWereDroppedStayDropped() async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        let (store, pr, item) = (f.store, f.pr, try ReviewData.node("PRRT_1"))
        f.github.onWrite = { _ in await store.update { $0.prs[pr]?.outbox = nil } }
        await f.save(
            f.outbox(
                [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")],
                seen: [item: Rows.at(-120)]))
        await #expect(throws: RoundFailure.endFailed) {
            try await f.writes.run(try #require(f.state?.outbox), for: pr)
        }
        expectEqual(f.written, [.replyToThread(thread: item, body: "We keep it.")])
        #expect(f.state?.outbox == nil)
        await f.end()
    }

    // A quit cut off the reply of an Apply. It isn't on GitHub, and somebody has written there
    // since. The Apply ends and shows the new comment, and its card keeps the reply for the next
    // click, so your words don't go quietly.
    @Test func aCutOffReplyOfAnApplyShowsTheNewComment() async throws {
        let new = WritesData.Comment(
            id: "PRRC_Q", login: "user-b", body: "What about the old rows?", at: Rows.at(-3))
        let f = try await WritesFixture {
            WritesData.github(
                head: $0, threads: [WritesData.thread("PRRT_1", replies: [new])])
        }
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        var outbox = f.outbox(
            [try Posts.reply("PRRT_1", "It stays.", .sending), try Posts.resolve("PRRT_1")],
            seen: [item: Rows.at(-120)])
        outbox.applying = true
        await f.save(outbox)
        await f.store.update { state in
            state.prs[pr]?.questions[item] = Question(
                text: "Keep the rows.", ask: .reply("It stays."), line: "It's accurate.",
                place: "src/a.swift line 12", at: Rows.at(-30), seenUntil: Rows.at(-120))
        }
        do throws(RoundFailure) {
            try await f.writes.run(outbox, for: pr, byItself: true)
            Issue.record("The Apply didn't stop.")
        } catch {
            guard case .newComment(let shown, isYours: false, isEdit: false) = error else {
                Issue.record("The Apply stopped for something else: \(error)")
                return await f.end()
            }
            expectEqual(shown.id.text, "PRRC_Q")
        }
        #expect(f.written.isEmpty && f.state?.outbox == nil)
        expectEqual(f.state?.questions[item]?.ask, .reply("It stays."))
        await f.end()
    }

    // A round's writes meet an answer that doesn't say whether the conversation is resolved, one
    // with a part left out, and a read that fails. What's left waits for Try again, nothing counts
    // as handled, and each write goes once.
    @Test(arguments: [nil] + WritesData.Lacking.allCases.map(Optional.some))
    func aRoundWaitsWhileItsConversationCantBeChecked(_ lacking: WritesData.Lacking?) async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads(
                [WritesData.thread("PRRT_1", resolved: lacking == nil ? nil : false)],
                lacking: lacking))
        let item = try ReviewData.node("PRRT_1")
        let seen = [item: Rows.at(-120)]
        await f.save(
            f.outbox(
                [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")],
                seen: seen),
            posting: true, items: seen)
        await f.resume()
        #expect(f.written.isEmpty && f.state?.round == nil)
        expectEqual(f.state?.outbox?.posts.map(\.state), [.todo, .todo])
        #expect(f.state?.handled.isEmpty == true && f.state?.lastError != nil)
        if lacking == nil {
            expectEqual(f.state?.lastError, RoundFailure.notChecked.message(for: .request))
        }
        f.github.answers[RequestQueries.threadsName] = .success(
            WritesData.threads([WritesData.thread("PRRT_1")]))
        f.github.answers[RequestQueries.stateName] = .failure(.timedOut)
        await #expect(throws: RoundFailure.writesStopped(done: 1, total: 2, .timedOut)) {
            try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        }
        f.github.answers[RequestQueries.stateName] = nil
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(
            f.written,
            [
                .replyToThread(thread: item, body: "We keep it."), .resolveThread(item),
            ])
        #expect(f.state?.outbox == nil && f.state?.handled[item] != nil)
        await f.end()
    }

    // Somebody writes between a round's reply and its resolve, just before the reply or after it.
    // The conversation stays open and waits as an older comment.
    @Test(arguments: [["PRRC_Q", "PRRC_R1"], ["PRRC_R1", "PRRC_Q"]])
    func aCommentDuringARoundsWritesKeepsTheConversationOpen(_ newest: [String]) async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        f.github.answers[RequestQueries.stateName] = .success(WritesData.lifecycle(newest: newest))
        let item = try ReviewData.node("PRRT_1")
        await f.save(
            f.outbox(
                [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")],
                seen: [item: Rows.at(-120)]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(f.written, [.replyToThread(thread: item, body: "We keep it.")])
        #expect(f.state?.outbox == nil && f.state?.held == [item])
        await f.end()
    }

    // Another session answers with the same GitHub login while the round's reply goes. It isn't one
    // of Bifrost's own replies, so the conversation stays open.
    @Test func anotherSessionsReplyKeepsTheConversationOpen() async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        let other = WritesData.Comment(
            id: "PRRC_X", login: WritesData.viewer, body: "I've moved it.", at: Rows.now)
        f.github.onWrite = { [weak github = f.github] _ in
            github?.answers[RequestQueries.threadsName] = .success(
                WritesData.threads([WritesData.thread("PRRT_1", replies: [other])]))
        }
        let item = try ReviewData.node("PRRT_1")
        await f.save(
            f.outbox(
                [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")],
                seen: [item: Rows.at(-120)]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(f.written, [.replyToThread(thread: item, body: "We keep it.")])
        #expect(f.state?.outbox == nil && f.state?.held == [item])
        await f.end()
    }

    // The full read shows a new question from an outsider or Copilot, or the user's own comment
    // after Bifrost's reply. None of them is resolved over, also after a restart, since the small
    // read of the first run would have left it open too. Of the replies, only one that names a
    // commit goes under the question: the agent's own words were written without it.
    @Test(arguments: ["outsider", "copilot", "you"], [false, true])
    func aQuestionFromAnyoneKeepsTheConversationOpen(_ who: String, _ names: Bool) async throws {
        let ours = WritesData.Comment(
            id: "PRRC_R1", login: WritesData.viewer, body: "We keep it.", at: Rows.at(-9))
        let new = WritesData.Comment(
            id: "PRRC_Q",
            login: who == "you"
                ? WritesData.viewer : who == "copilot" ? Authors.copilotLogin : "user-q",
            typename: who == "copilot" ? "Bot" : "User",
            association: who == "you" ? "MEMBER" : "NONE", body: "And the old rows?",
            at: Rows.at(-5))
        let isReplied = who == "you"
        let f = try await WritesFixture {
            WritesData.github(
                head: $0,
                threads: [WritesData.thread("PRRT_1", replies: isReplied ? [ours, new] : [new])])
        }
        let item = try ReviewData.node("PRRT_1")
        var reply = try Posts.reply("PRRT_1", "We keep it.")
        if names { reply.write = .reply(item: item, text: nil, by: f.head, comment: nil) }
        if isReplied {
            reply.state = .done
            reply.write = .reply(
                item: item, text: "We keep it.", by: nil, comment: try ReviewData.node("PRRC_R1"))
        }
        await f.save(
            f.outbox([reply, try Posts.resolve("PRRT_1")], seen: [item: Rows.at(-120)]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(
            f.written,
            (isReplied || !names
                ? [] : [.replyToThread(thread: item, body: "Fixed by \(f.head.short)")]))
        #expect(f.state?.outbox == nil && f.state?.held == [item])
        await f.end()
    }

    // While the round's first conversation gets its writes, the user answers the second one on
    // GitHub. Only the small read shows that something is new, so one more full read says who, and
    // the round's reply doesn't go under theirs.
    @Test func anAnswerOfTheUserDuringTheWritesStopsTheReply() async throws {
        let f = try await WritesFixture {
            WritesData.github(
                head: $0, threads: [WritesData.thread("PRRT_1"), WritesData.thread("PRRT_2")])
        }
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let mine = WritesData.Comment(
            id: "PRRC_M", login: WritesData.viewer, body: "I'll do it.", at: Rows.now)
        let answered = WritesData.threads([
            WritesData.thread("PRRT_1", resolved: true),
            WritesData.thread("PRRT_2", replies: [mine]),
        ])
        f.github.onWrite = { [weak github = f.github] write in
            guard case .resolveThread = write else { return }
            github?.answers[RequestQueries.threadsName] = .success(answered)
        }
        await f.save(
            f.outbox(
                [
                    try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1"),
                    try Posts.reply("PRRT_2", "No change needed."), try Posts.resolve("PRRT_2"),
                ], seen: [first: Rows.at(-120), second: Rows.at(-120)]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(
            f.written,
            [
                .replyToThread(thread: first, body: "We keep it."), .resolveThread(first),
            ])
        expectEqual(f.github.calls.count { $0 == .read(RequestQueries.threadsName) }, 2)
        #expect(f.state?.held == [second] && f.state?.handled[first] != nil)
        await f.end()
    }

    // The answer to a resolve never came. If the conversation is open now, the resolve may have
    // gone and somebody opened it again, so it's left as it is. The reply is there, so the round is
    // done with it, and no Try again resolves it after all.
    @Test(arguments: [false, true])
    func aResolveThatMayHaveGoneIsNotRepeated(_ resolved: Bool) async throws {
        let ours = WritesData.Comment(
            id: "PRRC_R1", login: WritesData.viewer, body: "We keep it.", at: Rows.at(-9))
        let f = try await WritesFixture {
            WritesData.github(
                head: $0,
                threads: [WritesData.thread("PRRT_1", replies: [ours], resolved: resolved)])
        }
        let item = try ReviewData.node("PRRT_1")
        let reply = OutboxPost(
            id: "reply:PRRT_1", state: .done,
            write: .reply(
                item: item, text: "We keep it.", by: nil, comment: try ReviewData.node("PRRC_R1")))
        await f.save(
            f.outbox([reply, try Posts.resolve("PRRT_1", .sending)], seen: [item: Rows.at(-120)]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        #expect(f.written.isEmpty && f.state?.outbox == nil)
        expectEqual(f.state?.held, [])
        #expect(f.state?.handled[item] != nil)
        await f.end()
    }

    // Two people wrote the same outside a conversation, and both get the same answer. The first is
    // on GitHub and a quit cut the second off, so the first isn't taken for it.
    @Test func theSameAnswerGoesToEach() async throws {
        let sent = WritesData.Comment(
            id: "IC_S", login: WritesData.viewer, body: "> Fix this.\n\nWe keep it.",
            at: Rows.at(-9))
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [], comments: Self.asks + [sent])
        }
        let ids = [try ReviewData.node("IC_1"), try ReviewData.node("IC_2")]
        await f.save(
            f.outbox(
                [
                    try Posts.comment("IC_1", "We keep it.", .done, made: "IC_S"),
                    try Posts.comment("IC_2", "We keep it.", .sending),
                ], seen: [ids[0]: Rows.at(-120), ids[1]: Rows.at(-120)]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        let node = try #require(NodeID(WritesData.prNode))
        expectEqual(f.written, [.addPRComment(pr: node, body: "> Fix this.\n\nWe keep it.")])
        expectEqual(Set(f.state?.handled.keys.map(\.self) ?? []), Set(ids))
        await f.end()
    }

    // The user has commented on the PR since the round read it, which can be their own answer. So
    // the agent's words don't go, and "Fixed by" does, as that's only what's there. A comment that
    // Bifrost wrote stops nothing.
    @Test(arguments: ["words", "a fix", "Bifrost's own"])
    func aNewCommentOfTheUserStopsAnAnswer(_ how: String) async throws {
        let mine = WritesData.Comment(
            id: "IC_M", login: WritesData.viewer, body: "Leave it.", at: Rows.at(-9))
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [], comments: Self.asks + [mine])
        }
        let (pr, item) = (f.pr, try ReviewData.node("IC_1"))
        var posts = [try Posts.comment("IC_1", "We keep it.")]
        if how == "a fix" {
            posts = [
                OutboxPost(
                    id: "comment:IC_1", state: .todo,
                    write: .comment(
                        item: item, quote: "> Fix this.", text: nil, by: f.head, comment: nil))
            ]
        }
        await f.save(f.outbox(posts, seen: [item: Rows.at(-120)]))
        let known = PostedComment(
            id: try ReviewData.node("IC_M"), pr: pr, body: "Leave it.", at: Rows.at(-9))
        await f.store.update { state in
            state.prs[pr]?.checkedAt = Rows.at(-20)
            if how == "Bifrost's own" { state.posted.append(known) }
        }
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        let goes = how != "words"
        expectEqual(f.written.count, goes ? 1 : 0)
        expectEqual(f.state?.held, goes ? [] : [item])
        expectEqual(f.state?.handled[item] != nil, goes)
        #expect(f.state?.outbox == nil)
        await f.end()
    }
    private static let asks = ["user-b", "user-c"].enumerated().map { index, login in
        WritesData.Comment(
            id: "IC_\(index + 1)", login: login, body: "Fix this.", at: Rows.at(-120))
    }

    // A reply that a quit cut off is on GitHub already (GitHub changed its line ends and dropped
    // the mention break): it is not sent again, and its thread gets the resolve. A write that
    // GitHub may have made stops the writes and is never sent again by itself; the reason of gh
    // goes to the Event log with each token hidden.
    @Test func aReplyFoundOnGitHubIsNotSentAgain() async throws {
        let sent = WritesData.Comment(
            id: "PRRC_S", login: WritesData.viewer, body: "Thanks @user-b,\r\nwe keep it.",
            at: Rows.at(-9))
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1", replies: [sent])])
        }
        let item = try ReviewData.node("PRRT_1")
        await f.save(
            f.outbox(
                [
                    try Posts.reply("PRRT_1", "Thanks @user-b,\nwe keep it.", .sending),
                    try Posts.resolve("PRRT_1"), Posts.rerequest(),
                ], seen: [item: Rows.at(-120)]))
        try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        expectEqual(f.written, [.resolveThread(item)])
        expectEqual(f.store.state.posted.map(\.id), [try ReviewData.node("PRRC_S")])
        #expect(f.state?.handled[item] != nil)

        let g = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        g.github.answers["addPullRequestReviewThreadReply"] = .failure(
            .unknownOutcome("connection reset, token ghp_abcdefghijklmnopqrstuvwxyz0123"))
        await g.save(
            g.outbox(
                [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")],
                seen: [item: Rows.at(-120)]))
        await #expect(
            throws: RoundFailure.writesStopped(
                done: 0, total: 2,
                .unknownOutcome("connection reset, token ghp_abcdefghijklmnopqrstuvwxyz0123"))
        ) {
            try await g.writes.run(try #require(g.state?.outbox), for: g.pr)
        }
        expectEqual(g.written.count, 1)
        expectEqual(g.state?.outbox?.posts.map(\.state), [.sending, .todo])
        // The Event log hides the token in it.
        var log = EventLog()
        let kept = log.record(try #require(g.records.values.first), at: 0).record
        #expect(kept?.detail?.contains("***") == true && kept?.detail?.contains("ghp_") == false)
        #expect(kept?.next == "Choose Try again." && g.records.values.count == 1)
        await f.end()
        await g.end()
    }

    // GitHub took a reply or a resolve, but its answer has no ID or says it's still open. The row
    // says that GitHub stopped, so the Event log has it too.
    @Test(arguments: [false, true])
    func anAnswerThatIsNoUseLeavesOneRecord(_ isResolve: Bool) async throws {
        let item = try ReviewData.node("PRRT_1")
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        if isResolve {
            f.github.answers["resolveReviewThread"] = .success(
                WritesData.resolved("PRRT_1", isResolved: false))
        } else {
            f.github.answers["addPullRequestReviewThreadReply"] = .success(WritesData.replied(""))
        }
        await f.save(
            f.outbox(
                [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")],
                seen: [item: Rows.at(-120)]))
        await #expect(
            throws: RoundFailure.writesStopped(done: isResolve ? 1 : 0, total: 2, .badAnswer)
        ) {
            try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        }
        expectEqual(f.records.values.map(\.text), ["GitHub stopped the updates of \(f.pr.text)."])
        expectEqual(f.written.count, (isResolve ? 2 : 1))
        await f.end()
    }

    // GitHub refuses a reply, and it would refuse it again in each run (a locked thread, for
    // example): the outbox goes, so it never blocks the PR, and the item waits in held. A refusal
    // for the rate limit keeps the outbox for Try again.
    @Test func aRefusalThatComesAgainDropsTheOutboxAndARateLimitKeepsIt() async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        let item = try ReviewData.node("PRRT_1")
        f.github.answers["addPullRequestReviewThreadReply"] = .failure(
            .refused("Thread is locked"))
        let posts = [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")]
        await f.save(f.outbox(posts, seen: [item: Rows.at(-120)]))
        await #expect(
            throws: RoundFailure.writesRefused(done: 0, total: 2, .refused("Thread is locked"))
        ) {
            try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        }
        expectEqual(f.written.count, 1)
        #expect(f.state?.outbox == nil && f.state?.held == [item])

        f.github.answers["addPullRequestReviewThreadReply"] = .failure(
            .refused("API rate limit exceeded for user"))
        await f.save(f.outbox(posts, seen: [item: Rows.at(-120)]))
        await #expect(
            throws: RoundFailure.writesStopped(
                done: 0, total: 2, .refused("API rate limit exceeded for user"))
        ) {
            try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        }
        expectEqual(f.state?.outbox?.posts.map(\.state), [.todo, .todo])
        await f.end()
    }

    // The PR merges while the writes run: the read of its state before the next write stops the
    // rest, the outbox goes, the item whose writes went is handled, and the other item waits.
    @Test func aPRThatMergesDuringTheWritesStopsTheRest() async throws {
        let f = try await WritesFixture {
            WritesData.github(
                head: $0, threads: [WritesData.thread("PRRT_1"), WritesData.thread("PRRT_2")])
        }
        f.github.queued[RequestQueries.stateName] = [
            .success(WritesData.lifecycle(newest: ["PRRT_1c", "PRRC_R1"])),
            .success(WritesData.lifecycle("MERGED")),
        ]
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let seen = [first: Rows.at(-120), second: Rows.at(-120)]
        await f.save(
            f.outbox(
                [
                    try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1"),
                    try Posts.reply("PRRT_2", "No change needed."), try Posts.resolve("PRRT_2"),
                ], seen: seen))
        await #expect(throws: RoundFailure.prClosed) {
            try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        }
        expectEqual(
            f.written,
            [
                .replyToThread(thread: first, body: "We keep it."), .resolveThread(first),
            ])
        let state = try #require(f.state)
        #expect(state.outbox == nil && state.handled[first] != nil && state.held == [second])
        await f.end()
    }

    // The PR merged before the writes: nothing goes, the outbox goes, and its items wait.
    @Test func aClosedPRStopsTheWrites() async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")], state: "MERGED")
        }
        let item = try ReviewData.node("PRRT_1")
        await f.save(
            f.outbox([try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")]))
        await #expect(throws: RoundFailure.prClosed) {
            try await f.writes.run(try #require(f.state?.outbox), for: f.pr)
        }
        #expect(f.written.isEmpty)
        #expect(f.state?.outbox == nil && f.state?.held == [item])
        expectEqual(
            RoundFailure.prClosed.message(for: .request),
            "This pull request was closed, so Bifrost stopped posting.")
        await f.end()
    }
}

extension RoundWritesTests {
    // A round that was posting when Bifrost quit saved its outcome already, so an item of it the
    // user sent back after that is a click it never took: the end of its writes keeps the rework
    // click, so the rework's own round still takes only that item after a restart.
    @Test func aResumedPostingRoundKeepsALaterReworkClick() async throws {
        let f = try await WritesFixture {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_2")])
        }
        let (sent, other) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let seen = [sent: Rows.at(-120), other: Rows.at(-120)]
        await f.save(
            f.outbox(
                [try Posts.reply("PRRT_2", "No change needed."), try Posts.resolve("PRRT_2")],
                seen: [other: Rows.at(-120)]),
            posting: true, items: seen)
        let pr = f.pr
        await f.store.update { state in
            state.prs[pr]?.questions[sent] = Question(
                text: "Keep it?", ask: .reply("Ok."), place: "src/a.swift", at: Rows.at(-30),
                answer: "Shorter, please.", seenUntil: Rows.at(-60))
            state.prs[pr]?.reworkOnly = true
        }
        await f.resume()
        let state = try #require(f.state)
        #expect(state.round == nil && state.outbox == nil && state.handled[other] != nil)
        #expect(state.reworkOnly && state.questions[sent]?.answer == "Shorter, please.")
        await f.end()
    }
}

extension RoundWritesTests {
    // A round that a quit cut off while it posted ends as any good round does: it says how many of
    // its questions wait for you, and an old reason to wait goes from the row.
    @Test func aRoundCutOffWhilePostingSaysWhatNeedsYou() async throws {
        let (sent, asked, over) = (
            try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"),
            try ReviewData.node("PRRT_3")
        )
        let time = Rows.at(-120)
        let posts = [try Posts.reply("PRRT_1", "We keep it."), try Posts.resolve("PRRT_1")]
        let threads = ["PRRT_1", "PRRT_2", "PRRT_3"].map { WritesData.thread($0) }
        let w = try await CIWorld.asked(try await .commented(), threads: threads) { w in
            let (pr, head) = (w.pr, w.head)
            var prState = PRState()
            prState.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30), headSHA: head,
                baseSHA: head, kind: .request, items: [sent: time, asked: time, over: time])
            prState.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10), seen: [sent: time],
                posts: posts)
            prState.questions = [
                asked: Question(
                    text: "Keep it?", place: "a.txt", at: Rows.at(-20), seenUntil: time),
                over: Question(
                    text: "And this?", place: "a.txt", at: Rows.at(-20), seenUntil: time,
                    thread: .resolved),
            ]
            prState.waiting = WaitsForYou(reason: "An old reason.")
            await w.store.update { [prState] in $0.prs[pr] = prState }
        }
        await waitUntil { !w.polls.values.isEmpty }
        expectEqual(w.notices.values, [.needsYou(w.pr, questions: 1)])
        #expect(w.prState.round == nil)
        #expect(w.prState.outbox == nil)
        #expect(w.prState.handled[sent] != nil)
        #expect(w.prState.waiting == nil)
        #expect(w.prState.lastError == nil)
        await w.end()
    }

    // When the rest of the writes stops for you, a reason that's on the row already says more, so
    // it stays, with the files of now.
    @Test func aRoundCutOffWhilePostingKeepsTheRowsReason() async throws {
        let repo = try await PushTestRepo.make()
        defer { repo.remove() }
        let path = ".github/workflows/ci.yml"
        try repo.repo.write(path, "permissions: read-all\n", in: repo.repo.worktree)
        let f = try await WritesFixture(repo: repo) {
            WritesData.github(head: $0, threads: [WritesData.thread("PRRT_1")])
        }
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let seen = [item: Rows.at(-120)]
        await f.save(
            f.outbox(
                [
                    Posts.commit([path]), Posts.push(), try Posts.reply("PRRT_1", nil),
                    try Posts.resolve("PRRT_1"),
                ], seen: seen), posting: true, items: seen)
        await f.store.update {
            $0.prs[pr]?.waiting = WaitsForYou(
                reason: "An old reason.", files: ["b.txt"], kind: .unpushedRequest)
        }
        await f.resume()
        #expect(f.state?.round == nil && f.state?.held == [item] && f.written.isEmpty)
        expectEqual(
            f.state?.waiting,
            WaitsForYou(reason: "An old reason.", files: [path], kind: .unpushedRequest))
        await f.end()
    }
}
