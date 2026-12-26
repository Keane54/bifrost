// An Apply, cut off at every step and started again (docs/behaviour/reviews.md, "The push and the
// writes"), told as CIRoundCutTests tells its stories: once whole, which finds the steps, and then
// once for each way to cut each of them. The user looks before they click anything and clicks what
// waits, and however it was cut, the same is on GitHub in the end, and each part of it once.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("an Apply that's cut off", .timeLimit(.minutes(3)), .tags(.realProcess))
struct ProposalCutTests {
    // A telling of a story. open: the conversation that Bifrost may have resolved before it was cut
    // off and that's open now, so it stays open, since somebody may have opened it again.
    private struct Telling {
        var cut: Steps.Cut?
        var open: String?

        // What GitHub took, less what an open conversation holds back: its resolve, and the request
        // for another look by whoever has it open.
        func took(_ posts: [String]) -> [String] {
            guard let open else { return posts }
            return posts.filter { $0 != "resolve \(open)" && !$0.hasPrefix("ask") }
        }
    }

    // needs: the steps that make the story worth telling. after: the last step that another story
    // has cut already.
    private func tell(
        _ cards: [String], needs: [String], after shared: String? = nil, signed: Bool = false,
        from: (ApplyWorld) -> Void = { _ in }, then promises: (ProposalWorld, Telling) async -> Void
    ) async throws {
        let whole = try await ProposalWorld(signed: signed) { from($0) }
        await whole.apply(cards[0])
        let steps = whole.w.steps
        for name in needs { #expect(steps.names.contains(name), "\(steps.names)") }
        await itAllWentOnce(whole, cards, Telling())
        await promises(whole, Telling())
        await expectEqual(whole.refs(), Set(whole.state.heldCommits.map(\.hex)))
        await whole.end()
        // What each quit left behind, once told. A new Bifrost knows only what's on the disk, on
        // GitHub and on the board, so when all of that is the same as after an earlier cut, down to
        // the byte, and so is what went out and what's expected, the rest is the same story again.
        var told: Set<String> = []
        for (name, plan) in steps.cuts(after: shared) {
            let p = try await ProposalWorld(plan: plan, signed: signed) { from($0) }
            p.w.told = name
            await p.apply(cards[0])
            let telling = Telling(cut: plan.cut, open: open(plan, in: steps.names, cards))
            if p.w.steps.isDead || p.w.steps.isStopped {
                await p.w.quit()
                guard told.insert("\(telling.open ?? "") \(p.left())").inserted else {
                    await p.end()
                    continue
                }
                try await p.restart()
            }
            await itAllWentOnce(p, cards, telling)
            await promises(p, telling)
            await itsTidy(p)
            await p.end()
        }
    }

    private func open(_ plan: Steps.Plan, in names: [String], _ cards: [String]) -> String? {
        let resolve = "write resolveReviewThread"
        guard case .number(let index) = plan.step, names[index] == resolve,
            [.quit, .lost(landed: false)].contains(plan.cut)
        else { return nil }
        return cards[names[..<index].count { $0 == resolve }]
    }

    // The clone keeps the changes of the cards that are left. A quit in the middle of the tidy-up
    // can leave one more there, which goes with the next Apply.
    private func itsTidy(_ p: ProposalWorld) async {
        let told = Comment(rawValue: p.w.told)
        let kept = Set(p.state.heldCommits.map(\.hex)), refs = await p.refs()
        #expect(refs.isSuperset(of: kept), told)
        if refs == kept { return }
        await p.went(p.click(p.card(Card.comment) == nil ? Card.reply : Card.comment))
        await expectEqual(p.refs(), kept, told)
    }

    private func itAllWentOnce(
        _ p: ProposalWorld, _ cards: [String], _ telling: Telling
    ) async {
        let told = Comment(rawValue: p.w.told)
        let cut = telling.cut
        let others = Set(Card.people.keys).subtracting(cards)
        if cut != nil { await p.pollEnds() }
        // Before any click: nothing goes on, and what may have gone hasn't gone again.
        #expect(p.state.outbox?.stopped != false, told)
        #expect(p.pushes <= 1, told)
        expectEqual(Set(p.posts).count, p.posts.count, told)
        let first = p.card(cards[0])
        // With no cut, or once all of it went, no click is left to do.
        if cut == nil { #expect(first == nil && p.state.outbox == nil, told) }
        if let first, p.state.outbox == nil {
            #expect(!first.outOfDate, told)
            #expect(p.posts.isEmpty, told)
            // A push that may have gone and isn't there says so.
            if p.pushes == 1, p.w.branch == p.w.head {
                expectEqual(first.line, ProposalTexts.notOnBranch(first.line), told)
            }
        }
        // What stopped has a reason on the row.
        if p.state.outbox != nil { #expect(p.state.lastError != nil, told) }
        // What stopped waits for a click, so no poll goes on with it.
        let posts = p.posts, waits = p.state.outbox != nil
        await p.pollEnds()
        #expect(p.pushes <= 1, told)
        if waits { expectEqual(p.posts, posts, told) }

        for _ in 1...2 where p.card(cards[0]) != nil || p.state.outbox != nil {
            if p.state.outbox == nil { await p.apply(cards[0]) } else { await p.tryAgain() }
        }
        await p.pollEnds()
        #expect(p.state.outbox == nil, told)
        #expect(p.state.lastError == nil, told)
        #expect(p.w.unsaved.values.isEmpty, told)
        expectEqual(p.cards, others, told)
        expectEqual(p.state.held.map(\.text), telling.open.map { [$0] } ?? [], told)
        #expect(p.w.store.state.queue.isEmpty, told)
        for card in cards where card != telling.open {
            expectEqual(
                p.handled(card), Handled(at: Rows.now, lastReplyAt: Rows.at(-120)), told)
        }
        // Everything Bifrost wrote is known as its own, so no round takes it for a comment.
        let mine = p.threads.flatMap(\.comments) + p.comments
        expectEqual(
            Set(p.w.store.state.posted.map(\.id.text)),
            Set(mine.filter { $0.login == Rows.viewer }.map(\.id)), told)
    }

    // The change on the branch, by its commit, and what GitHub took for it in order.
    private func went(
        _ p: ProposalWorld, _ telling: Telling, _ commit: CommitID?, _ cards: [String],
        ask: String
    ) {
        let told = Comment(rawValue: p.w.told)
        expectEqual(p.w.branch, commit, told)
        let answers = cards.flatMap {
            ["\($0): Fixed by \(p.w.branch.short)", "resolve \($0)"]
        }
        expectEqual(p.posts, telling.took(answers + ["ask U_\(ask)"]), told)
    }

    // The held commit itself goes, or with signed commits the one that GitHub makes of it.
    @Test(arguments: [false, true])
    func aSharedChangeGetsToTheBranchOnce(signed: Bool) async throws {
        let cards = [Card.shared, Card.sharedToo]
        let push = signed ? "write createCommitOnBranch" : "git push"
        var held: CommitID?
        try await tell(
            cards, needs: ["git fetch", "save state.json", push],
            after: signed ? "git fetch" : nil, signed: signed,
            from: { held = SeedCards.held(Card.shared, in: $0)?.commit }
        ) { p, telling in
            went(p, telling, signed ? p.w.commits.signed : held, cards, ask: "user-b")
            if telling.cut == nil {
                expectEqual(p.tries("git push"), signed ? 0 : 1)
                expectEqual(p.w.clock.spans.count, 5)
            }
        }
    }

    // Somebody pushed something else since, so the change is made again on that.
    @Test func aChangeOnAMovedBranchGetsThereOnce() async throws {
        var held: HeldChange?
        try await tell(
            [Card.lone], needs: ["git merge-tree", "git update-ref", "git push"],
            after: "git fetch",
            from: {
                held = SeedCards.held(Card.lone, in: $0)
                $0.land($0.commits.person)
            }
        ) { p, telling in
            let told = Comment(rawValue: p.w.told)
            went(p, telling, p.w.branch, [Card.lone], ask: "user-c")
            await expectEqual(
                p.landed("%P %s").first, "\(p.w.commits.person.hex) fix: a higher limit", told)
            if let held {
                await expectEqual(
                    p.patch(p.w.commits.person, p.w.branch), p.patch(held.base, held.commit), told)
            }
        }
    }

    @Test(arguments: [Card.reply, Card.comment])
    func aReplyIsPostedOnce(_ card: String) async throws {
        let text = "We keep it, as @\u{200B}user-z asked."
        let quote = "> Why, @\u{200B}user-z?\n> It's odd."
        let isComment = card == Card.comment
        try await tell(
            [card], needs: [isComment ? "write addComment" : "write resolveReviewThread"],
            after: isComment ? "read \(RequestQueries.contextName)" : nil
        ) { p, telling in
            let told = Comment(rawValue: p.w.told)
            expectEqual(
                p.posts,
                telling.took(
                    isComment
                        ? ["comment: \(quote)\n\n\(text)", "ask U_user-f"]
                        : ["\(card): \(text)", "resolve \(card)", "ask U_user-e"]), told)
            expectEqual(p.pushes, 0, told)
            expectEqual(p.w.branch, p.w.head, told)
        }
    }

    // The board is written once, after the read that says it may be and before the reply.
    @Test func aTicketIsWrittenOnceAndThenAnswered() async throws {
        try await tell([Card.ticket], needs: ["ticket job"]) { p, telling in
            let told = Comment(rawValue: p.w.told)
            expectEqual(p.board.board.writes, [ProposalWorld.ticketNow], told)
            expectEqual(
                p.posts,
                telling.took([
                    "\(Card.ticket): \(ProposalWorld.edit.reply)", "resolve \(Card.ticket)",
                    "ask U_user-g",
                ]), told)
            expectEqual(p.pushes, 0, told)
            if telling.cut == nil {
                let steps = p.w.steps.names
                let job = steps.firstIndex(of: "ticket job") ?? 0
                #expect(steps[..<job].contains("read \(RequestQueries.threadsName)"), "\(steps)")
                #expect(!steps[..<job].contains { $0.hasPrefix("write") }, "\(steps)")
            }
        }
    }
}

// The held change of a card in a world that's still being set up.
@MainActor
enum SeedCards {
    static func held(_ id: String, in w: ApplyWorld) -> HeldChange? {
        guard let item = NodeID(id), case .change(let held)? = w.prState.questions[item]?.ask
        else { return nil }
        return held
    }
}
