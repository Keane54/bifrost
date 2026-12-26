// The Applies that stopped and wait for a click, and the ones that couldn't start
// (docs/behaviour/reviews.md, "The push and the writes"), with real git.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("an Apply that stopped or can't start", .timeLimit(.minutes(3)), .tags(.realProcess))
struct ProposalStopTests {
    private static let read = RequestQueries.contextName
    private static let reply = "write addPullRequestReviewThreadReply"

    // MARK: - It stopped, or a quit cut it off

    // The conversation was resolved before the rest could go. Nothing goes, whoever goes on with
    // it, and the card stays, quiet.
    @Test(arguments: ["poll", "try again", "card"], [false, true])
    func nothingGoesOnOnceTheConversationIsOver(_ how: String, begun: Bool) async throws {
        let p =
            how == "poll"
            ? try await ProposalWorld.quit(begun: begun)
            : try await ProposalWorld.stopped(begun: begun)
        let pushes = p.pushes, held = try #require(p.held(Card.lone))
        p.resolve(Card.lone)
        switch how {
        case "poll": await p.pollEnds()
        case "try again": await p.tryAgain()
        default: await p.didntGo(p.click(Card.lone))
        }
        p.nothingWent()
        #expect(p.pushes == pushes && p.w.branch == p.w.head)
        #expect(p.card(Card.lone)?.isQuiet == true && p.state.lastError == nil)
        await #expect(p.refs().contains(held.commit.hex))
        await p.end()
    }

    // Clear on a quiet card ends its Apply for good, also when the conversation opens again. The
    // other card of the change keeps it.
    @Test(arguments: [false, true])
    func clearEndsAnApplyForGood(begun: Bool) async throws {
        let p = try await ProposalWorld.stopped(begun: begun)
        let pushes = p.pushes, held = try #require(p.held(Card.lone))
        // Another conversation that waits for the same change.
        await p.change(Card.reply) { $0.ask = .change(held) }
        await p.change(Card.lone) { $0.thread = .resolved }
        let item = try Rows.node(Card.lone)
        #expect(await p.w.rounds.answerQuestions(p.w.pr, [item: .handleMyself]))
        #expect(p.card(Card.lone) == nil && p.card(Card.reply) != nil)
        #expect(p.state.outbox == nil && p.state.lastError == nil)
        #expect(!p.w.rounds.tryApplyAgain(p.w.pr))
        try await p.restart()
        await p.pollEnds()
        #expect(p.pushes == pushes && p.posts.isEmpty && p.w.branch == p.w.head)
        await #expect(p.refs().contains(held.commit.hex))
        await expectEqual(p.click(Card.reply), .done(pushed: held.commit))
        expectEqual(Array(p.posts.prefix(2)), p.answers(Card.reply, held.commit))
        await p.end()
    }

    // Somebody wrote there while Bifrost was off, or you did. It doesn't go on by itself, and the
    // log says why without saying who or what. The first click shows what somebody else wrote and
    // the next one goes, and a card that says you've replied goes at once.
    @Test(arguments: [Card.lone, Card.reply])
    func aQuitApplyWaitsForWhatIsNew(_ card: String) async throws {
        let p = try await ProposalWorld.quit(card, begun: false)
        let log = TestLog(), lines = p.w.events.values.count
        p.w.rounds.log = log.writer
        p.say("And the old rows?", in: card, by: card == Card.lone ? "user-z" : Rows.viewer)
        await p.pollEnds()
        p.nothingWent()
        #expect(p.pushes == 0 && p.card(card)?.outOfDate == false)
        #expect(log.records.count == 1 && p.w.events.values.count == lines)
        var kept = log.log
        let saved = String(decoding: try JSONEncoder().encode(kept.saved(at: 1)), as: UTF8.self)
        #expect(!saved.contains("user-z") && !saved.contains("old rows"), "\(saved)")
        if card == Card.lone {
            await p.didntGo(p.click(card))
            p.nothingWent()
        }
        await p.went(p.click(card))
        expectEqual(p.posts.filter { $0.contains(card) }.count, 2)
        await p.end()
    }

    // A reason that another round left on the row neither holds the Apply up nor goes with it.
    @Test func anotherReasonOnTheRowStaysThere() async throws {
        let p = try await ProposalWorld(plan: .init(step: .first("git push"), cut: .stop))
        await expectEqual(p.click(Card.lone), .notNow(.notReady))
        #expect(p.state.lastError == nil)
        let reason = RoundFailure.commitFailed.message(for: .request)
        await p.update { $0.lastError = reason }
        try await p.restart()
        await p.pollEnds()
        expectEqual(p.posts.count, 3)
        #expect(p.state.outbox == nil && p.state.lastError == reason)
        await p.end()
    }

    // Nobody can say whether a push arrived, as the look for it fails as well. Nothing goes until
    // the click after git works again, and that finds it there.
    @Test func aPushThatCantBeLookedForWaits() async throws {
        let p = try await ProposalWorld(
            plan: .init(step: .first("git push"), cut: .lost(landed: true)))
        let held = try #require(p.held(Card.lone))
        p.w.breakGit("fetch", after: "push")
        await p.didntGo(p.click(Card.lone))
        #expect(p.posts.isEmpty && p.state.outbox?.stopped == true && p.state.lastError != nil)
        await p.pollEnds()
        #expect(p.pushes == 1 && p.posts.isEmpty)
        p.w.breakGit(nil)
        await expectEqual(p.click(Card.lone), .done(pushed: held.commit))
        #expect(p.pushes == 1 && p.w.branch == held.commit && p.state.lastError == nil)
        expectEqual(p.posts, p.answers(Card.lone, held.commit) + ["ask U_user-c"])
        await p.end()
    }

    // The answer to a shared change's first reply got lost. The other card goes on with the rest,
    // finds the reply there and answers its own.
    @Test func eitherCardGoesOnWithASharedChange() async throws {
        let p = try await ProposalWorld(
            plan: .init(step: .first(Self.reply), cut: .lost(landed: true)))
        let held = try #require(p.held(Card.shared))
        await p.didntGo(p.click(Card.shared))
        let end = ApplyEnd.done(pushed: held.commit)
        await expectEqual(p.apply(Card.sharedToo), [Card.shared: end, Card.sharedToo: end])
        expectEqual(
            p.posts,
            p.answers(Card.shared, held.commit) + p.answers(Card.sharedToo, held.commit)
                + ["ask U_user-b"])
        expectEqual(p.pushes, 1)
        await p.end()
    }

    // You drop the rest of an Apply whose reply may have gone. The card remembers when, so the next
    // one looks for it first and posts it only when it isn't there.
    @Test(arguments: [false, true])
    func aDroppedReplyIsLookedForFirst(landed: Bool) async throws {
        let p = try await ProposalWorld(
            plan: .init(step: .first(Self.reply), cut: .lost(landed: landed)))
        await p.didntGo(p.click(Card.reply))
        expectEqual(p.state.outbox?.posts.first?.state, .sending)
        await p.w.rounds.dropOutbox(p.w.pr, click: UserClick())
        #expect(p.state.outbox == nil && p.state.held.isEmpty && p.state.lastError == nil)
        expectEqual(p.card(Card.reply)?.sentFrom, Rows.now)
        try await p.restart()
        await expectEqual(p.click(Card.reply), .done(pushed: nil))
        expectEqual(
            p.posts,
            [
                "\(Card.reply): We keep it, as @\u{200B}user-z asked.", "resolve \(Card.reply)",
                "ask U_user-e",
            ])
        #expect(p.card(Card.reply) == nil && p.handled(Card.reply) != nil)
        await p.end()
    }

    // Something else runs, or a failed round left comments behind: the click isn't lost, as a round
    // waits that sends the rest first.
    @Test func tryAgainQueuesARoundWhenTheresMoreToDo() async throws {
        let p = try await ProposalWorld.stopped(begun: false)
        let pr = p.w.pr
        p.w.rounds.queue.isReady = { _ in false }
        let own = p.w.rounds.sideWork.hold(.ownRequest, on: pr)
        await p.w.rounds.tryAgain(pr)
        #expect(!p.w.rounds.sideWork.runs(.apply, on: pr) && p.state.outbox != nil)
        expectEqual(p.w.store.state.queue.map(\.pr), [pr])
        expectEqual(p.w.rounds.queue.waiting, [pr])
        await own.end()
        await p.w.rounds.cancelRequest(pr)
        #expect(p.w.store.state.queue.isEmpty)

        await p.update { $0.held = NodeID("PRRT_9").map { [$0] } ?? [] }
        await p.w.rounds.tryAgain(pr)
        #expect(p.w.store.state.queue.map(\.pr) == [pr] && p.state.handleOlder)
        await p.w.rounds.sideWork.waitForEnd(of: .apply, on: pr)
        #expect(p.w.branch != p.w.head && p.state.outbox == nil)
        expectEqual(p.w.rounds.queue.waiting, [pr])
        await p.end()
    }

    // A round sends the rest of a stopped Apply before its own work. A quit in the middle of that
    // leaves what's left for the next poll, as the click has been made.
    @Test func aRoundThatSendsTheRestTakesItsMarkOff() async throws {
        let p = try await ProposalWorld.stopped(begun: false)
        let held = try #require(p.held(Card.lone))
        try await p.restart(.init(step: .first(Self.reply), cut: .quit))
        let outbox = try #require(p.state.outbox)
        #expect(outbox.stopped)
        _ = try? await p.w.rounds.writes.run(outbox, for: p.w.pr)
        try await p.restart()
        expectEqual(p.state.outbox?.stopped, false)
        expectEqual(p.state.outbox?.posts.map(\.state), [.done, .done, .sending, .todo, .todo])
        await p.pollEnds()
        expectEqual(p.posts, p.answers(Card.lone, held.commit) + ["ask U_user-c"])
        #expect(p.state.outbox == nil && p.pushes == 1)
        await p.end()
    }

    // MARK: - Whom it asks again

    // Whom the question before a push names is whom the Apply asks, and nobody who came later.
    // By then somebody else asks for changes, and one of the people has approved.
    @Test(
        arguments: [
            (["user-c", "user-x"], "U_user-c"), (["user-x"], nil), ([], nil),
            (nil, "U_user-c, U_user-y"),
        ] as [([String]?, String?)])
    func onlyThePeopleYouSawAreAsked(_ named: [String]?, _ asked: String?) async throws {
        let p = try await ProposalWorld()
        p.decisions += [
            .init(login: "user-x"), .init(login: "ci-bot", typename: "Bot"),
            .init(login: "user-w", state: "APPROVED"),
        ]
        let held = try #require(p.held(Card.lone))
        let full = try await RequestQueries.full(
            p.w.pr, client: GitHubClient(access: p.w.github))
        let question = ReviewerRules.reviewersToAsk(
            after: held, full, of: p.w.pr, viewer: Rows.viewer, in: p.w.store.state)
        expectEqual(question.map(\.login), ["user-c", "user-x"])
        p.before("resolveReviewThread") {
            p.decisions.removeAll { $0.login == "user-x" }
            p.decisions += [.init(login: "user-x", state: "APPROVED"), .init(login: "user-y")]
        }
        await expectEqual(p.click(Card.lone, asking: named), .done(pushed: held.commit))
        expectEqual(p.posts.filter { $0.hasPrefix("ask") }, asked.map { ["ask \($0)"] } ?? [])
        #expect(p.state.outbox == nil)
        // Somebody was meant to be asked and nobody was, so the log says so.
        let line = ProposalTexts.nobodyToAskEvent(p.w.pr)
        expectEqual(p.w.events.values.contains(line), named == ["user-x"])
        await p.end()
    }

    // For a reply as well, by the panel's own question.
    @Test(arguments: [nil, [], ["user-e"]] as [[String]?])
    func aReplyAsksWhomYouSaw(_ named: [String]?) async throws {
        let p = try await ProposalWorld()
        let full = try await RequestQueries.full(
            p.w.pr, client: GitHubClient(access: p.w.github))
        expectEqual(
            p.flow().asksAgain(
                afterReplyTo: try Rows.node(Card.reply), full, viewer: Rows.viewer), ["user-e"])
        await expectEqual(p.click(Card.reply, asking: named), .done(pushed: nil))
        expectEqual(p.posts.filter { $0.hasPrefix("ask") }, (named == [] ? [] : ["ask U_user-e"]))
        await p.end()
    }

    // GitHub never answered the request, and somebody else has asked for changes by the next start.
    // Only a click with other names changes them. An Apply saved by an earlier version doesn't say
    // whether you saw any, so it asks nobody.
    @Test(arguments: ["try again", "a click with no names", "a click with others", "an old file"])
    func theNamesStayUntilANewYes(_ how: String) async throws {
        let p = try await ProposalWorld(
            plan: .init(step: .first("write requestReviews"), cut: .lost(landed: false)))
        await p.didntGo(p.click(Card.lone, asking: ["user-c"]))
        #expect(p.state.outbox?.stopped == true)
        if how == "an old file" {
            var file = try #require(p.state.outbox?.stored.object)
            file["posts"] = .array(
                (file["posts"]?.array ?? []).map { post in
                    var fields = post.object ?? [:]
                    fields["confirmed"] = nil
                    return .object(fields)
                })
            var dropped = DroppedFields()
            let old = try #require(Outbox(stored: .object(file), dropped: &dropped))
            await p.update { $0.outbox = old }
        }
        try await p.restart()
        p.decisions.append(.init(login: "user-y"))
        switch how {
        case "a click with no names": await p.went(p.click(Card.lone))
        case "a click with others": await p.went(p.click(Card.lone, asking: ["user-y"]))
        default: await p.tryAgain()
        }
        let asked =
            switch how {
            case "an old file": [] as [String]
            case "a click with others": ["ask U_user-y"]
            default: ["ask U_user-c"]
            }
        expectEqual(p.posts.filter { $0.hasPrefix("ask") }, asked)
        #expect(p.state.outbox == nil && p.pushes == 1)
        await p.end()
    }

    // MARK: - It can't start

    // While one runs, nothing else of the PR starts: no other click, no round and no merge.
    @Test func aSecondApplyWhileOneRunsSendsNothing() async throws {
        let p = try await ProposalWorld()
        let job = QueuedJob(pr: p.w.pr, kind: .request, since: Rows.now)
        #expect(p.w.rounds.queue.isReady(job) && !p.w.rounds.isBusy(p.w.pr))
        var second: [String: ApplyEnd] = [:]
        p.before(Self.read) {
            expectEqual(p.w.rounds.applying(p.w.pr).map(\.text), [Card.lone])
            second = await p.apply(Card.lone, Card.reply)
            #expect(!p.w.rounds.queue.isReady(job) && p.w.rounds.isBusy(p.w.pr))
        }
        await p.went(p.click(Card.lone))
        expectEqual(second, [Card.lone: .notNow(.otherRuns), Card.reply: .notNow(.otherRuns)])
        #expect(p.pushes == 1 && p.posts.count == 3)
        #expect(p.w.rounds.applying(p.w.pr).isEmpty && !p.w.rounds.sideWork.isBusy(p.w.pr))
        #expect(p.w.rounds.queue.isReady(job) && !p.w.rounds.isBusy(p.w.pr))
        await p.end()
    }

    // The panel and the review window each show the card. Whichever way two clicks come, also from
    // a card that was drawn before the other click, the reply goes once.
    @Test(arguments: [false, true])
    func aReplyIsPostedOnceFromTwoPlaces(together: Bool) async throws {
        let p = try await ProposalWorld()
        let id = CardID.item(try Rows.node(Card.reply))
        let (panel, window) = (p.flow(), p.flow())
        let seen = try #require(window.card(id))
        if together {
            p.before(Self.read) {
                expectEqual(window.card(id)?.phase, .applying)
                await window.apply(id, shown: seen)
            }
        }
        await panel.apply(id)
        await window.apply(id, shown: seen)
        expectEqual(panel.card(id)?.phase, .done(ProposalTexts.replied))
        expectEqual(window.card(id)?.phase, .gone)
        expectEqual(p.posts.count, 3)
        await p.end()
    }

    // A round sends its writes. Its job goes on for a moment after the round has cleared, when it
    // moves and drops held changes, so an Apply waits for that too.
    @Test func anApplyWaitsForAllOfARound() async throws {
        let p = try await ProposalWorld()
        let pr = p.w.pr, head = p.w.head, other = try Rows.node(Card.comment)
        let lone = try Rows.node(Card.lone)
        let quote = OutboxPost(
            id: "comment:\(Card.comment)", state: .todo,
            write: .comment(item: other, quote: "> Why?", text: "It stays.", by: nil, comment: nil))
        await p.update { state in
            state.questions[other] = nil
            state.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
                seen: [other: Rows.at(-120)], posts: [quote])
            state.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-20), at: Rows.at(-30), headSHA: head,
                baseSHA: head, kind: .request, items: [other: Rows.at(-120)])
        }
        try await p.restart()
        var early: ApplyEnd?
        p.before(Self.read) { early = await p.click(Card.lone) }
        let late = Recorder<[Bool]>()
        let rounds = p.w.rounds
        rounds.ended = { [weak p] in
            guard let p else { return }
            late.record([
                p.state.round == nil, rounds.mayApply(pr, items: [lone]), rounds.isBusy(pr),
            ])
        }
        await p.pollEnds()
        expectEqual(early, .notNow(.roundRuns))
        expectEqual(late.values, [[true, false, true]])
        expectEqual(p.posts, ["comment: > Why?\n\nIt stays."])
        await p.went(p.click(Card.lone))
        await p.end()
    }

    // The Merge button waits for whatever Bifrost still has to do on the PR.
    @Test func aPRWithWorkOnItIsBusy() async throws {
        let p = try await ProposalWorld()
        let (rounds, pr) = (p.w.rounds, p.w.pr)
        for work in SideWork.allCases {
            let held = rounds.sideWork.hold(work, on: pr)
            #expect(rounds.isBusy(pr), "\(work)")
            await held.end()
            #expect(!rounds.isBusy(pr), "\(work)")
        }
        let entry = QueueEntry(pr: pr, kind: .conflict, at: Rows.now)
        await p.w.store.update { $0.queue = [entry] }
        #expect(rounds.isBusy(pr))
        await p.w.store.update { $0.queue = [] }
        await p.end()
        let waiting = try await ProposalWorld.quit(begun: false)
        #expect(waiting.w.rounds.isBusy(pr))
        await waiting.end()
    }

    // Nothing is read or sent, every card gets the reason, and the log gets one line for the click.
    @Test func whatStopsAnApplyIsSaidOnce() async throws {
        let p = try await ProposalWorld()
        let (rounds, pr, head) = (p.w.rounds, p.w.pr, p.w.head)
        let before = p.w.events.values.count
        func refused(_ why: NotNowReason) async {
            let end = ApplyEnd.notNow(why), lines = p.w.events.values.count
            await expectEqual(
                p.apply(Card.reply, Card.comment), [Card.reply: end, Card.comment: end])
            expectEqual(
                Array(p.w.events.values.dropFirst(lines)), [ProposalTexts.notNowEvent(pr, why)])
        }
        rounds.answer = { nil }
        await refused(.notReady)
        rounds.answer = { [weak p] in p?.poll }
        let own = rounds.sideWork.hold(.ownRequest, on: pr)
        await refused(.otherRuns)
        await own.end()
        await p.update {
            $0.round = ActiveRound(
                phase: .running, startedAt: Rows.now, at: Rows.now, kind: .request)
        }
        await refused(.roundRuns)
        // The panel shows it on each card, which can be clicked again.
        let flow = p.flow()
        await flow.applyAll()
        let blocked = flow.cards.filter {
            $0.phase == .blocked(ProposalTexts.notNow(.roundRuns)) && $0.actions.first == .apply
        }
        expectEqual(blocked.count, flow.applyAllCount)
        expectEqual(p.w.events.values.count, before + 4)
        await p.update {
            $0.round = nil
            $0.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.now, seen: [:], posts: [])
        }
        await refused(.unsentWrites)
        await p.update {
            $0.outbox = nil
            $0.questions = [:]
        }
        await refused(.changed)
        // A stop is its own reason, so it gets no line.
        let lines = p.w.events.values
        rounds.stop()
        await expectEqual(p.click(Card.reply), .notNow(.notReady))
        expectEqual(p.w.events.values.count, lines.count + 1)
        #expect(p.w.github.calls.isEmpty && !p.w.steps.names.contains { $0.hasPrefix("git ") })
        await p.end()
    }

    // MARK: - A ticket

    // A ticket that's written can't be taken back, so whatever would keep the reply from following
    // stops it before the board is asked, and so does a card that changed.
    @Test func theBoardIsOnlyAskedWhenTheReplyCanFollow() async throws {
        let p = try await ProposalWorld()
        let board = p.board.board, before = p.card(Card.ticket)
        func refused(_ end: ApplyEnd, _ told: Comment) async {
            await expectEqual(p.click(Card.ticket), end, told)
            #expect(board.calls.isEmpty && p.posts.isEmpty && p.state.outbox == nil, told)
        }
        func refused(_ why: RoundFailure) async {
            await refused(.failed(why.message(for: .request)), "\(why)")
        }
        board.fields = [.description]
        await refused(.notNow(.changed), "the field isn't set up")
        board.fields = Set(TicketField.allCases)
        p.w.rounds.board = nil
        await refused(.notNow(.changed), "there's no board")
        p.w.rounds.board = p.board
        await p.change(Card.ticket) {
            var edit = ProposalWorld.edit
            edit.texts = nil
            $0.ask = .ticket(edit)
        }
        await refused(.notNow(.changed), "its texts aren't there yet")
        #expect(p.w.github.calls.isEmpty)
        await p.change(Card.ticket) { $0.ask = .ticket(ProposalWorld.edit) }

        p.isPending = true
        await refused(.ownPending)
        p.isPending = false
        p.w.hub.author = "user-b"
        await refused(.notYours)
        p.w.hub.author = Rows.viewer
        p.w.hub.state = "MERGED"
        await refused(.prClosed)
        p.w.hub.state = "OPEN"
        p.w.hub.isFork = true
        await refused(.fork)
        p.w.hub.isFork = false
        p.isCut = true
        await refused(.tooManyComments)
        p.isCut = false
        expectEqual(p.card(Card.ticket), before)
        p.before(Self.read) { await p.change(Card.ticket) { $0.answer = "Shorter." } }
        await refused(.notNow(.changed), "you answered it while GitHub was read")
        await p.end()
    }

    // Somebody changed the field since, or the job failed. Nothing is posted, and only a failed
    // job is asked again.
    @Test(arguments: [false, true])
    func aTicketThatWasntWrittenGetsNoReply(changed: Bool) async throws {
        let p = try await ProposalWorld()
        let board = p.board.board
        if changed { board.fieldTexts = [ProposalWorld.edit.key: "Something else."] } else {
            board.fieldTexts = [:]
            board.write = nil
        }
        let before = p.card(Card.ticket), end = ApplyEnd.outOfDate
        await expectEqual(p.click(Card.ticket), (changed ? end : .ticketFailed))
        #expect(p.posts.isEmpty && p.state.outbox == nil && board.writes.isEmpty)
        expectEqual(p.card(Card.ticket)?.ask, before?.ask)
        expectEqual(p.card(Card.ticket)?.outOfDate, changed)
        board.write = .written
        await expectEqual(p.click(Card.ticket), (changed ? end : .done(pushed: nil)))
        expectEqual(board.calls.count, (changed ? 1 : 2))
        expectEqual(p.posts.isEmpty, changed)
        await p.end()
    }

    // Something may have gone to the board that nobody could confirm. The card keeps that, no poll
    // and no Apply all goes on with it, and a click only sends the reply.
    @Test func aDoubtfulWriteNeverGoesAgain() async throws {
        let p = try await ProposalWorld()
        let board = p.board.board
        board.write = .doubtful
        await expectEqual(p.click(Card.ticket), .ticketDoubtful)
        #expect(p.posts.isEmpty && p.state.outbox == nil)
        try await p.restart()
        await p.pollEnds()
        #expect(p.posts.isEmpty)
        var edit = ProposalWorld.edit
        edit.doubtful = true
        expectEqual(p.card(Card.ticket)?.ask, .ticket(edit))
        let all = ProposalRules.applicable(p.state) { _ in true }
        #expect(!all.map(\.text).contains(Card.ticket))
        await expectEqual(p.click(Card.ticket), .done(pushed: nil))
        expectEqual(board.calls.count, 1)
        expectEqual(p.posts.first, "\(Card.ticket): \(ProposalWorld.edit.reply)")
        expectEqual(p.posts.count, 3)
        await p.end()
    }

    // Two edits of one field were read before either went. Apply all writes the first, and the
    // other one is read again, so its card shows its change on top of that before it can go.
    @Test func anotherEditOfTheFieldIsReadAgain() async throws {
        let p = try await ProposalWorld()
        let board = p.board.board
        var second = ProposalWorld.edit
        second.change = "add that it runs on forks too"
        second.texts?.new = ProposalWorld.ticketWas + "\n- on forks too"
        var elsewhere = ProposalWorld.edit
        elsewhere.field = .description
        await p.change(Card.reply) { [second] in $0.ask = .ticket(second) }
        await p.change(Card.comment) { [elsewhere] in $0.ask = .ticket(elsewhere) }
        let onTop = TicketTexts(
            current: ProposalWorld.ticketNow, new: ProposalWorld.ticketNow + "\n- on forks too")
        board.texts[second.key] = onTop
        await expectEqual(
            p.apply(Card.ticket, Card.reply),
            [Card.ticket: .done(pushed: nil), Card.reply: .outOfDate])
        expectEqual(board.writes, [ProposalWorld.ticketNow])
        await ended(p.w.rounds.ticketPreps[p.w.pr])
        second.texts = onTop
        #expect(p.card(Card.reply)?.ask == .ticket(second))
        expectEqual(p.card(Card.reply)?.outOfDate, false)
        expectEqual(p.card(Card.comment)?.ask, .ticket(elsewhere))
        await expectEqual(p.click(Card.reply), .done(pushed: nil))
        expectEqual(board.writes, [ProposalWorld.ticketNow, onTop.new])
        await p.end()
    }

    // The ticket is written by the time you say that you'll handle it, so the reply still goes.
    @Test func aWrittenTicketIsAnsweredWhateverYouClick() async throws {
        let p = try await ProposalWorld()
        let item = try Rows.node(Card.ticket)
        p.board.during = {
            #expect(await p.w.rounds.answerQuestions(p.w.pr, [item: .handleMyself]))
        }
        await expectEqual(p.click(Card.ticket), .done(pushed: nil))
        expectEqual(p.posts.count, 3)
        expectEqual(
            p.handled(Card.ticket), Handled(at: Rows.now, lastReplyAt: Rows.at(-120)))
        await p.end()
    }

    // Watch GitHub goes off while the job runs, and it writes nothing. That's no failure.
    @Test func aStopDuringTheTicketJobSaysNothing() async throws {
        let p = try await ProposalWorld()
        p.board.board.fieldTexts = [:]
        p.board.board.write = nil
        let before = p.card(Card.ticket), lines = p.w.events.values.count
        p.board.during = { p.w.rounds.stop() }
        await expectEqual(p.click(Card.ticket), .notNow(.notReady))
        #expect(p.posts.isEmpty && p.state.outbox == nil)
        expectEqual(p.card(Card.ticket), before)
        expectEqual(p.w.events.values.count, lines)
        await p.end()
    }
}
