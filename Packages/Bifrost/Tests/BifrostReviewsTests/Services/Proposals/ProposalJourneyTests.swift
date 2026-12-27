// The ways an Apply can end (docs/behaviour/reviews.md, "The push and the writes"), each told with
// real git: it goes, it waits for the user to know something, or it goes out of date.
// ProposalStopTests has the ones that stopped and the ones that never started, ProposalCutTests has
// what happens when it's cut off, and ApplyRuleTests and ApplyOutboxTests have the decisions.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("how an Apply ends", .timeLimit(.minutes(3)), .tags(.realProcess))
struct ProposalJourneyTests {
    private static let read = RequestQueries.contextName
    private static let look = RequestQueries.stateName

    // MARK: - It goes

    // Each one goes on top of the last, and the board and GitHub get them in the order given.
    @Test func applyAllTakesTheCardsInOrder() async throws {
        let p = try await ProposalWorld()
        let shared = try #require(p.held(Card.shared)), lone = try #require(p.held(Card.lone))
        let ends = await p.apply(Card.shared, Card.lone, Card.ticket, Card.reply)
        let top = p.w.branch
        expectEqual(
            ends,
            [
                Card.shared: .done(pushed: shared.commit),
                Card.sharedToo: .done(pushed: shared.commit), Card.lone: .done(pushed: top),
                Card.ticket: .done(pushed: nil), Card.reply: .done(pushed: nil),
            ])
        #expect(top != lone.commit)
        await expectEqual(p.landed(), [top.hex, shared.commit.hex])
        await expectEqual(p.patch(shared.commit, top), p.patch(lone.base, lone.commit))
        expectEqual(
            p.posts.filter { !$0.hasPrefix("ask") },
            p.answers(Card.shared, shared.commit) + p.answers(Card.sharedToo, shared.commit)
                + p.answers(Card.lone, top) + [
                    "\(Card.ticket): \(ProposalWorld.edit.reply)", "resolve \(Card.ticket)",
                    "\(Card.reply): We keep it, as @\u{200B}user-z asked.", "resolve \(Card.reply)",
                ])
        expectEqual(p.cards, [Card.workflow, Card.comment])
        await p.end()
    }

    // Only the ticked ones go, each says so as soon as it has, and a stop halfway keeps the rest.
    @Test func aStopHalfwayThroughApplyAllKeepsTheRest() async throws {
        let p = try await ProposalWorld()
        let lone = try #require(p.held(Card.lone))
        let patch = await p.patch(lone.base, lone.commit)
        let flow = p.flow(patch: .text(patch + "\n"))
        let ids = try [Card.lone, Card.comment, Card.reply].map { try #require(NodeID($0)) }
        await flow.loadPatches()
        var ticked = flow.allTicked.filter { ids.contains($0.key) }
        #expect(ticked.count == 3)
        ticked[ids[1]] = nil
        let phase = { (at: Int) in flow.card(.item(ids[at]))?.phase }
        let isDone = { () -> Bool in if case .done? = phase(0) { true } else { false } }
        var other: CardPhase?
        // The first read once the first one is over is for the second one.
        for read in 2...8 {
            p.before(Self.read, read) {
                guard other == nil, isDone() else { return }
                other = phase(2)
                p.w.rounds.stop()
            }
        }
        await flow.applyAll(ticked)
        #expect(other == .applying && isDone())
        #expect(p.card(Card.lone) == nil)
        #expect(p.card(Card.comment) != nil && p.card(Card.reply) != nil)
        #expect(p.posts.contains { $0.contains(Card.lone) })
        #expect(!p.posts.contains { $0.contains(ProposalWorld.text) || $0.contains(Card.reply) })
        await p.end()
    }

    // Texts from before Bifrost took AI credit out go without it, and a commit gets Bifrost's own
    // trailer only when you want one.
    @Test(arguments: [false, true])
    func storedCreditStaysHere(coAuthor: Bool) async throws {
        let credit = "\n\n" + AttributionTests.ours
        let seed = try await Seed.shared("credit") {
            try await .holding(
                from: try await .fresh(),
                [(Card.lone, [CIWorld.app: "limit = 20\n"], "fix: a higher limit" + credit)]
            ) { asks in
                var edit = ProposalWorld.edit
                edit.reply += credit
                edit.texts?.new += credit
                asks[Card.ticket] = .ticket(edit)
                asks[Card.reply] = .reply("It stays." + credit)
            }
        }
        let p = try await ProposalWorld(seed, coAuthor: coAuthor)
        let held = try #require(p.held(Card.lone))
        #expect(held.message.hasSuffix(credit))
        let end = await p.click(Card.lone)
        expectEqual(end, .done(pushed: p.w.branch))
        let message = await p.w.ask(["log", "-1", "--format=%B", "feat"])
        let trailer = coAuthor ? "\n\n" + CoAuthor(.standard).trailer : ""
        expectEqual(message, "fix: a higher limit" + trailer)
        await expectEqual(p.w.ask(["rev-parse", "feat^"]), held.base.hex)
        await expectEqual(p.patch(held.base, p.w.branch), p.patch(held.base, held.commit))
        expectEqual(p.posts.first, "\(Card.lone): Fixed by \(p.w.branch.short)")
        await p.apply(Card.ticket, Card.reply)
        expectEqual(p.board.board.writes, [ProposalWorld.ticketNow])
        #expect(p.posts.contains("\(Card.ticket): \(ProposalWorld.edit.reply)"), "\(p.posts)")
        #expect(p.posts.contains("\(Card.reply): It stays."), "\(p.posts)")
        await p.end()
    }

    // It's made again on a branch that moved, once, whether that's seen in the same click or by the
    // next one on an Apply that stopped. It asks the people of the first click.
    @Test(arguments: ["in between", "card", "card, begun", "try again", "try again, begun"])
    func aChangeIsMadeAgainOnAMovedBranch(_ how: String) async throws {
        let p =
            how == "in between"
            ? try await ProposalWorld()
            : try await .stopped(begun: how.hasSuffix("begun"), asking: ["user-c"])
        // Somebody else that the rules would ask as well.
        p.decisions.append(.init(login: "user-x"))
        let moved = p.w.commits.person, pushes = p.pushes
        var end: ApplyEnd?
        if how == "in between" {
            p.before(Self.read, 2) { p.w.land(moved) }
            end = await p.click(Card.lone, asking: ["user-c"])
        } else {
            p.w.land(moved)
            await p.pollEnds()
            #expect(p.w.branch == moved && p.pushes == pushes)
            if how.hasPrefix("card") { end = await p.click(Card.lone) } else { await p.tryAgain() }
        }
        if !how.hasPrefix("try") { expectEqual(end, .done(pushed: p.w.branch)) }
        await expectEqual(p.landed("%P"), [moved.hex, p.w.head.hex])
        expectEqual(p.tries("git merge-tree"), 1)
        expectEqual(p.pushes, pushes + 1)
        expectEqual(p.posts, p.answers(Card.lone, p.w.branch) + ["ask U_user-c"])
        #expect(p.state.outbox == nil && p.state.lastError == nil)
        #expect(p.w.store.state.queue.isEmpty && p.card(Card.lone) == nil)
        await p.end()
    }

    // It never goes through the merge of a round's fix, whose check would refuse the file.
    @Test func aWorkflowChangeIsMadeAgainToo() async throws {
        let p = try await ProposalWorld()
        p.w.land(p.w.commits.person)
        let end = await p.click(Card.workflow)
        expectEqual(end, .done(pushed: p.w.branch))
        await expectEqual(p.landed("%P").first, p.w.commits.person.hex)
        await expectEqual(
            p.w.ask(["diff", "--name-only", "feat^", "feat"]), ".github/workflows/ci.yml")
        await p.end()
    }

    // GitHub refused the reply for good after the push, so the Apply is over with the change on the
    // branch. The next one finds it there, signed or not, and only answers.
    @Test(arguments: [false, true])
    func aPushedChangeWhoseReplyWasRefusedOnlyNeedsTheReply(signed: Bool) async throws {
        let p = try await ProposalWorld(signed: signed)
        p.refuses = "Thread is locked"
        await p.didntGo(p.click(Card.shared))
        p.refuses = nil
        let there = p.w.branch
        #expect(there != p.w.head && p.state.outbox == nil && p.card(Card.shared) != nil)
        let before = p.posts.count
        await expectEqual(p.click(Card.shared), .done(pushed: there))
        #expect(p.pushes == 1 && p.w.branch == there && p.tries("git merge-tree") == 0)
        expectEqual(
            Array(p.posts.dropFirst(before)),
            p.answers(Card.shared, there) + p.answers(Card.sharedToo, there) + ["ask U_user-b"])
        await p.end()
    }

    // MARK: - It goes out of date

    @Test(arguments: [
        "other lines around it", "the same change by somebody else", "a rewritten branch",
        "a branch that keeps moving", "git can't put it there", "its commit is gone",
    ])
    func aChangeThatDoesntFitGoesOutOfDate(_ why: String) async throws {
        let p = try await ProposalWorld()
        let isTest = ["other lines around it", "the same change by somebody else"].contains(why)
        let card = isTest ? Card.shared : Card.lone
        let held = try #require(p.held(card))
        // How often git has to put it on another commit to know.
        var merges = 1
        switch why {
        case "other lines around it":
            // It merges cleanly, but nobody has seen those lines.
            let text = CIWorld.lines("feat").replacing("line 9\n", with: "line 9 \n")
            _ = await p.push([CIWorld.test: text])
        case "the same change by somebody else": p.w.land(p.w.commits.signed)
        case "a rewritten branch":
            p.w.land(p.w.commits.base)
            merges = 0
        case "a branch that keeps moving":
            p.before(Self.read, 2) { p.w.land(p.w.commits.person) }
            p.before(Self.read, 4) { _ = await p.push(["docs.md": "Hello.\n"]) }
        case "git can't put it there":
            p.w.land(p.w.commits.person)
            p.w.breakGit("merge-tree")
            merges = 0
        default:
            let ref = HeldRef(number: 7, commit: held.commit).name
            _ = await p.w.ask(["update-ref", "-d", ref], in: .clone)
            _ = await p.w.ask(["reflog", "expire", "--expire=now", "--all"], in: .clone)
            _ = await p.w.ask(["gc", "-q", "--prune=now"], in: .clone)
            merges = 0
        }
        await expectEqual(p.click(card), .outOfDate)
        p.nothingWent()
        await #expect(!p.landed("%an").contains(GitTestRepo.identity?.name ?? "-"))
        expectEqual(p.pushes, 0)
        expectEqual(p.tries("git merge-tree"), merges)
        expectEqual(p.card(card)?.outOfDate, true)
        if why == "its commit is gone" { #expect(p.w.github.calls.isEmpty) }
        // Another click has nothing to try.
        await expectEqual(p.click(card), .outOfDate)
        expectEqual(p.pushes, 0)
        await p.end()
    }

    // Only a click makes a change again, so one that a quit cut off goes back.
    @Test func aPollNeverMakesAChangeAgain() async throws {
        let p = try await ProposalWorld.quit(begun: false)
        p.w.land(p.w.commits.person)
        await p.pollEnds()
        expectEqual(p.card(Card.lone)?.outOfDate, true)
        #expect(p.tries("git merge-tree") == 0 && p.pushes == 0)
        p.nothingWent()
        await p.end()
    }

    // MARK: - The workflow scope

    // The login can't push workflows, by its scopes read once more or by GitHub's own word. The
    // card keeps its change, and once the scope is there it goes.
    @Test(arguments: [false, true])
    func aWorkflowChangeWaitsForTheScope(byGitHub: Bool) async throws {
        let p = try await ProposalWorld()
        let held = p.held(Card.workflow)
        let reads = Recorder<Bool>()
        let hook = "\(p.w.root)/sources/\(p.w.pr.repo.key).git/hooks/pre-receive"
        if byGitHub {
            try FileManager.default.createDirectory(
                atPath: (hook as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try "#!/bin/sh\necho 'without workflow scope' >&2\nexit 1\n".write(
                toFile: hook, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
            p.w.touched()
        } else {
            p.w.rounds.lacksWorkflowScope = { reads.values.count < 2 }
            p.w.rounds.readScopes = { reads.record(true) }
        }
        await expectEqual(p.click(Card.workflow), .noWorkflowScope)
        p.nothingWent()
        expectEqual(p.w.branch, p.w.head)
        expectEqual(p.state.lastError, ProposalTexts.noWorkflowScope)
        #expect(p.held(Card.workflow) == held && p.card(Card.workflow)?.outOfDate == false)
        if byGitHub {
            try FileManager.default.removeItem(atPath: hook)
            p.w.touched()
        } else {
            expectEqual(reads.values.count, 1)
            #expect(p.w.github.calls.isEmpty)
            #expect(!p.w.steps.names.contains { $0.hasPrefix("git ") }, "\(p.w.steps.names)")
        }
        await expectEqual(p.click(Card.workflow), .done(pushed: held?.commit))
        expectEqual(p.w.branch, held?.commit)
        #expect(p.state.lastError == nil)
        await p.end()
    }

    // MARK: - The conversation

    // Whatever the card is for, nothing goes that nobody needs or that the user doesn't know enough
    // about. Once they do, or once GitHub answers, the next click goes.
    @Test(
        arguments: [Card.lone, Card.reply, Card.ticket],
        ["resolved", "deleted", "unsaid", "down", "new", "yours", "edited"])
    func aClickSendsNothingThatTheUserDoesntKnowOf(_ card: String, _ what: String) async throws {
        let p = try await ProposalWorld()
        let before = p.card(card)
        let index = try #require(p.threads.firstIndex { $0.id == card })
        let why: RoundFailure
        switch what {
        case "resolved":
            p.resolve(card)
            why = .alreadyResolved
        case "deleted":
            p.delete(card)
            why = .commentGone
        case "unsaid":
            p.resolve(card, nil)
            why = .notChecked
        case "down":
            p.down = [RequestQueries.contextName]
            why = .readFailed(.timedOut)
        case "new", "yours":
            let login = what == "yours" ? Rows.viewer : "user-z"
            p.say("And the old rows?", in: card, by: login, at: -10)
            let new = try Rows.comment(
                "PRRC_NEW", by: Rows.person(login), at: Rows.at(-10), body: "And the old rows?")
            why = .newComment(new, isYours: what == "yours", isEdit: false)
        default:
            p.threads[index].comments[0].edited = Rows.at(-10)
            var comment = try Rows.comment(
                "\(card)c", by: Rows.person(p.threads[index].comments[0].login), body: "Fix.")
            comment.editedAt = Rows.at(-10)
            why = .newComment(comment, isYours: false, isEdit: true)
        }
        await expectEqual(p.click(card), .failed(why.message(for: .request)))
        p.nothingWent()
        #expect(p.state.lastError == nil)
        #expect(!p.w.steps.names.contains { $0.hasPrefix("git ") }, "\(p.w.steps.names)")
        var now = p.card(card)
        expectEqual(now?.thread, (what == "resolved" ? .resolved : nil))
        now?.thread = nil
        expectEqual(now, before)

        switch what {
        case "resolved", "deleted":
            await p.didntGo(p.click(card))
            p.nothingWent()
            return await p.end()
        case "edited":
            // It changed again before the next click.
            p.threads[index].comments[0].edited = Rows.at(-5)
            await p.didntGo(p.click(card))
            p.nothingWent()
        default:
            p.down = []
            p.resolve(card, false)
        }
        await p.went(p.click(card))
        expectEqual(p.posts.filter { $0.contains(card) }.count, 2)
        await p.end()
    }

    // Each part that GitHub can leave out without an error is a bad answer and never a yes.
    @Test(arguments: WritesData.Lacking.allCases)
    func aPageWithAPartMissingHoldsTheApply(_ lacking: WritesData.Lacking) async throws {
        let p = try await ProposalWorld()
        p.lacking = lacking
        let why = RoundFailure.readFailed(.badAnswer).message(for: .request)
        await expectEqual(p.click(Card.reply), .failed(why))
        p.nothingWent()
        p.lacking = nil
        await expectEqual(p.click(Card.reply), .done(pushed: nil))
        await p.end()
    }

    // A comment outside of a conversation can only be edited or deleted.
    @Test func anEditedCommentOnThePRIsShownFirst() async throws {
        let p = try await ProposalWorld()
        for minutes in [-10.0, -5] {
            p.comments[0].edited = Rows.at(minutes)
            await p.didntGo(p.click(Card.comment))
            p.nothingWent()
        }
        await expectEqual(p.click(Card.comment), .done(pushed: nil))
        expectEqual(p.posts.count, 2)
        await p.end()
    }

    // The first read had nothing new, and the one right before the writes does.
    @Test func aCommentJustBeforeTheReplyIsShownFirst() async throws {
        let p = try await ProposalWorld()
        p.before(RequestQueries.contextName, 2) { p.say("Wait.", in: Card.reply, by: "user-z") }
        await p.didntGo(p.click(Card.reply))
        p.nothingWent()
        #expect(p.state.lastError == nil && p.card(Card.reply)?.outOfDate == false)
        await expectEqual(p.click(Card.reply), .done(pushed: nil))
        await p.end()
    }

    // One conversation of a shared change is over or gone. The change goes for the other one, and
    // the user hears which one got no reply.
    @Test(arguments: [false, true])
    func aSharedChangeOnlyAnswersWhatsOpen(deleted: Bool) async throws {
        let p = try await ProposalWorld()
        let held = try #require(p.held(Card.shared))
        if deleted { p.delete(Card.shared) } else { p.resolve(Card.shared) }
        let end = ApplyEnd.done(pushed: held.commit, unanswered: [try Rows.node(Card.shared)])
        await expectEqual(p.apply(Card.sharedToo), [Card.shared: end, Card.sharedToo: end])
        expectEqual(p.w.branch, held.commit)
        expectEqual(p.posts, p.answers(Card.sharedToo, held.commit) + ["ask U_user-b"])
        #expect(p.card(Card.shared) == nil && p.card(Card.sharedToo) == nil)
        #expect(p.handled(Card.sharedToo) != nil && (deleted || p.handled(Card.shared) != nil))
        await p.end()
    }

    // What you brought back goes although it's over: a reply goes there and nothing is resolved
    // again, and a change goes with nobody to tell. A reply to a deleted comment has nowhere to go.
    @Test func whatYouBroughtBackGoes() async throws {
        let p = try await ProposalWorld()
        p.resolve(Card.reply)
        p.delete(Card.lone)
        p.delete(Card.ticket)
        for card in [Card.reply, Card.lone, Card.ticket] {
            await p.change(card) { $0.thread = .broughtBack }
        }
        await expectEqual(p.click(Card.reply, asking: []), .done(pushed: nil))
        expectEqual(p.posts, ["\(Card.reply): We keep it, as @\u{200B}user-z asked."])
        let held = p.held(Card.lone)
        await expectEqual(
            p.click(Card.lone),
            .done(pushed: held?.commit, unanswered: [try Rows.node(Card.lone)]))
        expectEqual(p.w.branch, held?.commit)
        #expect(!p.posts.contains { $0.contains(Card.lone) }, "\(p.posts)")
        await p.didntGo(p.click(Card.ticket))
        #expect(p.board.board.calls.isEmpty && p.card(Card.ticket) != nil)
        await p.end()
    }

    // MARK: - The conversation, once something went

    // It's resolved while the push goes. The change is there, and no reply goes into it. A quit
    // right after the push makes no difference.
    @Test(arguments: [false, true])
    func noReplyGoesIntoAConversationThatIsOver(quits: Bool) async throws {
        let plan = Steps.Plan(step: .first("git push"), cut: .stop)
        let p = try await ProposalWorld(plan: quits ? plan : nil)
        let held = p.held(Card.lone)
        if quits {
            await expectEqual(p.click(Card.lone), .notNow(.notReady))
            expectEqual(p.state.outbox?.posts.suffix(3).map(\.state), [.todo, .todo, .todo])
            p.resolve(Card.lone)
            try await p.restart()
            await p.pollEnds()
        } else {
            p.before(Self.look) { p.resolve(Card.lone) }
            await expectEqual(
                p.click(Card.lone),
                .done(pushed: held?.commit, unanswered: [try Rows.node(Card.lone)]))
        }
        #expect(p.w.branch == held?.commit && p.pushes == 1)
        #expect(!p.posts.contains { $0.contains(Card.lone) }, "\(p.posts)")
        #expect(p.state.outbox == nil && p.card(Card.lone) == nil)
        #expect(p.handled(Card.lone) != nil)
        await p.end()
    }

    // The change is there, and then GitHub doesn't say how the conversation is. The rest waits for
    // a click, over a restart as well, and then it goes once.
    @Test(arguments: [false, true])
    func theReplyWaitsWhileItsConversationCantBeChecked(restarts: Bool) async throws {
        let p = try await ProposalWorld()
        let held = p.held(Card.lone)
        let why = RoundFailure.notChecked.message(for: .request)
        p.before(Self.look) { p.resolve(Card.lone, nil) }
        await expectEqual(p.click(Card.lone), .failed(why))
        #expect(p.w.branch == held?.commit && p.posts.isEmpty)
        #expect(p.state.outbox?.stopped == true && p.state.lastError == why)
        #expect(p.card(Card.lone) != nil)
        p.resolve(Card.lone, false)
        if restarts { try await p.restart() }
        await p.pollEnds()
        #expect(p.posts.isEmpty)
        await expectEqual(p.click(Card.lone), .done(pushed: held?.commit))
        expectEqual(p.posts, p.answers(Card.lone, p.w.branch) + ["ask U_user-c"])
        #expect(p.pushes == 1 && p.state.outbox == nil && p.state.lastError == nil)
        await p.end()
    }

    @Test func theResolveWaitsWhileItsConversationCantBeChecked() async throws {
        let p = try await ProposalWorld()
        p.before(Self.look) { p.resolve(Card.reply, nil) }
        for _ in 1...2 {
            await p.didntGo(p.click(Card.reply))
            #expect(p.posts.count == 1 && p.state.outbox?.stopped == true)
        }
        p.resolve(Card.reply, false)
        await expectEqual(p.click(Card.reply), .done(pushed: nil))
        expectEqual(Array(p.posts.dropFirst()), ["resolve \(Card.reply)", "ask U_user-e"])
        await p.end()
    }

    // Somebody writes between the reply and the resolve, before Bifrost's own reply in the
    // conversation or after it. It stays open for them.
    @Test(arguments: [false, true])
    func aNewCommentKeepsTheConversationOpen(afterOurs: Bool) async throws {
        let p = try await ProposalWorld()
        p.before(afterOurs ? Self.look : "addPullRequestReviewThreadReply") {
            p.say("And the old rows?", in: Card.reply, by: "user-z")
        }
        let item = try Rows.node(Card.reply)
        await expectEqual(p.click(Card.reply), .done(pushed: nil, leftOpen: [item]))
        expectEqual(p.posts, ["\(Card.reply): We keep it, as @\u{200B}user-z asked."])
        #expect(p.state.held == [item] && p.state.outbox == nil)
        await p.end()
    }

    // GitHub says it's open right after the resolve. It's never resolved a second time.
    @Test func aConversationReopenedDuringTheResolveStaysOpen() async throws {
        let p = try await ProposalWorld()
        p.reopens = true
        await p.didntGo(p.click(Card.reply))
        let posts = p.posts
        #expect(posts.count == 2 && p.state.outbox?.stopped == true)
        p.reopens = false
        await expectEqual(
            p.click(Card.reply), .done(pushed: nil, leftOpen: [try Rows.node(Card.reply)]))
        #expect(p.posts == posts && p.state.outbox == nil)
        await p.end()
    }
}
