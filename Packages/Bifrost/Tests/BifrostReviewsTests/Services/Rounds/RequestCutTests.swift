// What a round on the review comments writes, and what your own clicks write, cut off at every step
// and started again (docs/behaviour/reviews.md, "A restart"). Each story is told once whole, and
// then once for each way to cut each of its steps (CIWorld.tell): Bifrost ends just before it, you
// quit it just after it, its answer gets lost, or the line stays down after a write as well. Then
// Bifrost starts again and a poll comes. What must hold by then, before anybody clicks, is looked
// at first, and after that you click what waits.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("a request round that's cut off", .timeLimit(.minutes(3)), .tags(.realProcess))
struct RequestCutTests {
    private static let test = CIWorld.test, mine = CIWorld.lines("mine")
    private static let answer = "It's fine as it is."

    // MARK: - What always holds

    // Nothing went twice, and nothing went that the disk didn't know of. A second commit on the
    // branch would still be there at the end (theFixIsThereOnce).
    private func nothingIsDoneTwice(_ w: CIWorld) {
        let told = Comment(rawValue: w.told)
        #expect(w.unsaved.values.isEmpty, told)
        #expect(w.replies("PRRT_1").count <= 1, told)
        #expect(w.replies("PRRT_2").count <= 1, told)
        #expect(w.notices.values.count <= 1, told)
    }

    // Nobody has clicked yet. A push that may have gone hasn't gone again, no "Fixed by" is there
    // without its fix, and what didn't go is somewhere that you can see.
    private func theFirstLook(_ w: CIWorld) async {
        let told = Comment(rawValue: w.told)
        await w.pollEnds()
        w.steps.isDown = false
        nothingIsDoneTwice(w)
        #expect(w.pushes <= 1, told)
        #expect(w.prState.round == nil, told)
        if w.branch == w.head { #expect(w.replies("PRRT_1").isEmpty, told) }
        for item in ["PRRT_1", "PRRT_2"] where w.replies(item).isEmpty {
            let isHeld = w.heldItems.contains(item) || w.question(item) != nil
            let waits = w.prState.outbox != nil && w.prState.lastError != nil
            #expect(isHeld || waits, "\(w.told): \(item) got lost")
        }
    }

    private func theFixIsThereOnce(_ w: CIWorld) async {
        await expectEqual(
            w.ask(["log", "--format=%s", "--name-only", "\(w.head.hex)..feat"]),
            "\(CIWorld.message)\n\n\(Self.test)", Comment(rawValue: w.told))
    }

    // Each conversation has its one answer and is resolved. A resolve that may have gone never goes
    // again, as somebody may have opened the conversation since, so that one can stay open.
    private func bothAreAnswered(_ w: CIWorld) {
        let told = Comment(rawValue: w.told)
        expectEqual(w.replies("PRRT_1"), [w.fixedBy], told)
        expectEqual(w.replies("PRRT_2"), [Self.answer], told)
        guard !w.told.contains("resolveReviewThread") else { return }
        #expect(w.isResolved("PRRT_1"), told)
        #expect(w.isResolved("PRRT_2"), told)
    }

    // The copy has no change in it, and the clone keeps the change of each card and no other. After
    // a cut the ref of one that got to the branch may stay until the next Apply.
    private func nothingIsLeft(_ w: CIWorld, _ cut: Steps.Cut?) async {
        let told = Comment(rawValue: w.told)
        #expect(w.prState.round == nil, told)
        #expect(w.prState.outbox == nil, told)
        await expectEqual(w.changesInCopy(), "", told)
        let (refs, held) = (await w.heldRefs().count, w.prState.heldCommits.count)
        #expect(refs == held || (cut != nil && refs == held + 1), told)
    }

    // You click what the row and the cards offer, until nothing's left to click.
    private func clicks(_ w: CIWorld, _ turn: AgentTurn) async throws {
        for _ in 1...3 {
            if w.prState.outbox != nil || !w.prState.held.isEmpty { try await w.triesAgain(turn) }
            let one = try Rows.node("PRRT_1")
            if w.prState.outbox == nil, w.change("PRRT_1") != nil {
                _ = await w.rounds.applyProposals(w.pr, items: [one])
                await w.rest()
            }
        }
    }

    // MARK: - A round

    // The fix is on the branch once, and each conversation has its one answer. It's by far the
    // longest story, so its cuts come in slices.
    @Test(arguments: [false, true], Slice.of(5))
    func aFixAndAReplyGetThereOnce(signed: Bool, slice: Slice) async throws {
        let seed = try await Seed.answering()
        let config = ReviewsConfig(autoFix: true, signedCommits: signed)
        try await CIWorld.tell(
            slice, of: "a fix and a reply, \(signed ? "signed" : "unsigned")",
            needs: [
                "git commit", "save state.json", signed ? "write createCommitOnBranch" : "git push",
                "write addPullRequestReviewThreadReply", "write resolveReviewThread",
            ], after: signed ? "git commit" : nil,
            until: signed ? "write addPullRequestReviewThreadReply" : nil, down: true,
            clicks: true, copies: true,
            from: { try await CIWorld.asked(seed, .fixes, config: config, plan: $0) },
            { await $0.rest() }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            await theFirstLook(w)
            // With no cut it's nobody's job to click any more.
            if cut == nil { expectEqual(w.handled, ["PRRT_1", "PRRT_2"]) }
            try await clicks(w, .fixes)
            await w.pollEnds()
            nothingIsDoneTwice(w)
            await theFixIsThereOnce(w)
            bothAreAnswered(w)
            #expect(w.prState.questions.isEmpty, told)
            #expect(w.prState.lastError == nil, told)
            await nothingIsLeft(w, cut)
        }
    }

    // The stories below stop their cuts at the first reply, as what follows is the same as above.

    // A change that waits is on one card and in the clone, and never on GitHub.
    @Test func aChangeThatWaitsIsHeldOnce() async throws {
        let seed = try await Seed.answering()
        try await CIWorld.tell(
            needs: ["git commit-tree", "git update-ref", "save state.json"],
            after: "git commit-tree", until: "write addPullRequestReviewThreadReply",
            clicks: true, copies: true,
            from: { try await CIWorld.asked(seed, .holds, plan: $0) }, { await $0.rest() }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            await theFirstLook(w)
            #expect(w.replies("PRRT_1").isEmpty, told)
            if cut == nil { #expect(w.change("PRRT_1") != nil) }
            for _ in 1...2 where w.prState.outbox != nil || !w.prState.held.isEmpty {
                try await w.triesAgain(.holds)
            }
            let held = try #require(w.change("PRRT_1"), told)
            await expectEqual(
                w.ask(["show", "--format=", "--name-only", held.commit.hex], in: .clone),
                AgentTurn.workflow, told)
            #expect(!w.steps.names.contains("git push"), told)
            expectEqual(w.branch, w.head, told)
            expectEqual(w.replies("PRRT_2"), [Self.answer], told)
            nothingIsDoneTwice(w)
            await nothingIsLeft(w, cut)
        }
    }

    // A round that never got its turn starts over, and the items are still there for it.
    @Test func aRoundCutOffBeforeItsTurnStartsOver() async throws {
        let seed = try await Seed.commented()
        try await CIWorld.tell(
            needs: ["git clone", "git fetch", "git worktree", "save state.json"],
            copies: true,
            from: { try await CIWorld.asked(seed, plan: $0) }, { await $0.agentStarts() }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            #expect(w.writes.isEmpty, told)
            #expect(w.handled.isEmpty, told)
            if cut != nil, w.prState.round == nil {
                // A line that dropped ends the round with its reason, and a click takes it up.
                if case .lost = cut { await w.rounds.tryAgain(w.pr) }
            }
            if cut != nil { await w.agentStarts() }
            expectEqual(w.prState.round?.phase, .running, told)
            expectEqual(
                Set(w.prState.round?.items.keys.map(\.text) ?? []), ["PRRT_1", "PRRT_2"], told)
            await expectEqual(w.changesInCopy(), "", told)
        }
    }

    // MARK: - Your clicks

    // Try again on what a round couldn't send, whether its push had got there or not.
    @Test(arguments: [false, true])
    func tryAgainSendsTheRestOnce(landed: Bool) async throws {
        let seed = try await Seed.kept(landed: landed)
        try await CIWorld.tell(
            needs: ["save state.json", "write addPullRequestReviewThreadReply"],
            until: "write addPullRequestReviewThreadReply", down: true, clicks: true, copies: true,
            from: { try await CIWorld.asked(seed, plan: $0) }
        ) { w in
            try await w.triesAgain(.fixes)
        } then: { w, cut in
            // The click waits in the state, so it still counts after a start.
            if [.quit, .stop].contains(cut) { try await w.goesOn(.fixes) }
            await theFirstLook(w)
            try await clicks(w, .fixes)
            nothingIsDoneTwice(w)
            bothAreAnswered(w)
            await theFixIsThereOnce(w)
            // The story begins after a quit, which leaves the ref of the look at the fix.
            await nothingIsLeft(w, cut ?? .quit)
        }
    }

    // A change that you asked for is in the copy or on the branch at any moment, and it gets there
    // once.
    @Test func aChangeThatYouAskForGetsThereOnce() async throws {
        let seed = try await Seed.idle()
        try await CIWorld.tell(
            needs: ["git commit", "save state.json", "git push"], down: true,
            clicks: true, copies: true,
            from: { try await CIWorld.asked(seed, plan: $0) }
        ) { w in
            try await w.yourTurn {
                try w.asksForChange([Self.test: Self.mine], paths: [Self.test])
            }
        } then: { w, cut in
            let told = Comment(rawValue: w.told)
            await w.pollEnds()
            w.steps.isDown = false
            #expect(w.pushes <= 1, told)
            expectEqual(w.read(Self.test), Self.mine, told)
            // It went, or the row says that it's still here. When Bifrost ends as it takes the
            // request, nothing says so until the next round stops for the files.
            let isTold = w.prState.waiting != nil || w.prState.lastError != nil
            if w.branch == w.head, !isTold {
                expectEqual(cut, .quit, told)
                #expect(w.told.contains("step 0, save"), told)
                try await w.yourTurn { try w.asksForChange([:], paths: [Self.test]) }
            }
            if cut == nil { #expect(w.branch != w.head) }
            for _ in 1...2 where w.prState.outbox != nil {
                await w.rounds.tryAgain(w.pr)
                await w.rest()
            }
            await w.pollEnds()
            #expect(w.unsaved.values.isEmpty, told)
            await expectEqual(
                w.ask(["log", "--format=%s", "--name-only", "\(w.head.hex)..feat"]),
                "refactor: rename it\n\n\(Self.test)", told)
            await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", Self.mine, told)
            #expect(w.prState.waiting == nil, told)
            #expect(w.writes.isEmpty || w.config.signedCommits, told)
            await nothingIsLeft(w, cut)
        }
    }

    // Discard takes only what it named. A file that came later stays, however it was cut.
    @Test func aDiscardTakesOnlyWhatItNamed() async throws {
        let seed = try await Seed.idle()
        try await CIWorld.tell(
            needs: ["git reset", "save state.json"], clicks: true,
            from: { plan in
                try await CIWorld.asked(
                    seed, threads: CIWorld.two + [WritesData.thread("PRRT_3")], plan: plan
                ) {
                    try $0.save(Self.mine, at: Self.test)
                    try $0.save("mine\n", at: "notes.txt")
                }
            }
        ) { w in
            await w.pollEnds()
            _ = await w.rounds.changesToDiscard(w.pr)
            try w.save("later\n", at: "later.txt")
            _ = await w.rounds.discardChanges(w.pr, click: UserClick())
        } then: { w, _ in
            let told = Comment(rawValue: w.told)
            expectEqual(w.read("later.txt"), "later\n", told)
            #expect(
                w.read(Self.test) == Self.mine || w.read(Self.test) == CIWorld.lines("feat"), told)
            await w.pollEnds()
            expectEqual(w.read("later.txt"), "later\n", told)
            expectEqual(w.turns, 0, told)
            // A line that dropped in the read stopped the round before it could look.
            if w.prState.waiting == nil { try await w.triesAgain(.fixes) }
            #expect(w.prState.waiting != nil, told)
            guard case .files(let files) = await w.rounds.changesToDiscard(w.pr) else {
                Issue.record("\(w.told): nothing to discard")
                return
            }
            #expect(files.contains("later.txt"), told)
            await expectEqual(
                w.rounds.discardChanges(w.pr, click: UserClick()), .discarded, told)
            await expectEqual(w.changesInCopy(), "", told)
            expectEqual(w.pushes, 0, told)
        }
    }

    // MARK: - A PR that merged

    // Your file is in the copy or with the saved ones, and it's saved once.
    @Test func aMergeSavesYourWorkOnce() async throws {
        let seed = try await Seed.idle()
        try await CIWorld.tell(
            needs: ["save state.json", "read \(RequestQueries.stateName)"], copies: true,
            from: { plan in
                try await CIWorld.asked(seed, plan: plan) {
                    try $0.save("mine\n", at: "mine.txt")
                    $0.hub.state = "MERGED"
                }
            }, { await $0.pollWithoutThePR() }
        ) { w, _ in
            let told = Comment(rawValue: w.told)
            func places() async -> [String] {
                await w.saved().compactMap(\.folder?.plainPath) + [w.worktree]
            }
            func holds(_ folder: String) -> Bool {
                (try? String(contentsOfFile: folder + "/mine.txt", encoding: .utf8)) == "mine\n"
            }
            expectEqual(await places().count(where: holds), 1, told)
            try await w.pass(WorkRule.readRetry)
            await w.pollWithoutThePR()
            expectEqual(await w.saved().count, 1, told)
            expectEqual(await places().count(where: holds), 1, told)
            #expect(!holds(w.worktree), told)
        }
    }
}
