// What a CI round writes, cut off at every step and started again (docs/behaviour/reviews.md, "A
// restart"). Each story is told once whole, which finds its steps, and then once for each way to
// cut each of them (Steps.cuts): Bifrost quits just before it, or its answer gets lost. Then
// Bifrost starts again, a poll comes, and the user clicks what waits, and the same promises hold as
// in the whole story. A step that somebody adds later is cut with the rest.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("a CI round that's cut off", .timeLimit(.minutes(3)), .tags(.realProcess))
struct CIRoundCutTests {
    // needs: the steps that make the story worth telling, so it never passes by doing nothing.
    // after: the last step that this story shares with aFixGetsToTheBranchOnce. The ones up to
    // there are cut in that story, and what's after them isn't known yet at that time.
    private func tell(
        needs: [String], after shared: String? = nil,
        from begin: (Steps.Plan?) async throws -> CIWorld,
        _ story: (CIWorld) async throws -> Void,
        then promises: (CIWorld, Steps.Cut?) async throws -> Void
    ) async throws {
        let whole = try await begin(nil)
        try await story(whole)
        let steps = whole.steps
        for name in needs { #expect(steps.names.contains(name), "\(steps.names)") }
        try await promises(whole, nil)
        await whole.end()
        for (name, plan) in steps.cuts(after: shared) {
            let w = try await begin(plan)
            w.told = name
            try await story(w)
            if w.steps.isDead { try await w.restart() }
            try await promises(w, plan.cut)
            await w.end()
        }
    }

    // However the story was cut, the finished fix ends up on the branch once, with no more than a
    // click on its card, and nothing's left behind.
    private func theFixGetsThereOnce(
        _ w: CIWorld, _ cut: Steps.Cut?, file: String = CIWorld.test
    ) async throws {
        let told = Comment(rawValue: w.told)
        await w.pollEnds()
        #expect(w.prState.round == nil && w.prState.outbox?.stopped != false, told)
        // With no cut it's nobody's job to click any more.
        if cut == nil { #expect(w.held == nil && w.prState.outbox == nil, told) }
        if case .lost(landed: false) = cut, w.held == nil, w.branch == w.head {
            return try await theUserHearsOfIt(w)
        }
        for _ in 1...2 where w.held != nil {
            if w.prState.outbox == nil { _ = await w.apply() } else {
                await w.rounds.tryAgain(w.pr)
                await w.rest()
            }
        }
        await w.pollEnds()
        #expect(w.unsaved.values.isEmpty, told)
        #expect(w.held == nil && w.prState.round == nil && w.prState.outbox == nil, told)
        let landed = await w.ask(["log", "--format=%s", "--name-only", "\(w.head.hex)..feat"])
        #expect(landed == "\(CIWorld.message)\n\n\(file)", told)
        // GitHub makes its own commit of a signed fix, and then Bifrost's is in the chain too when
        // it may have been on the branch.
        let own = w.config.signedCommits ? w.mark?.chain.dropFirst().dropLast().count ?? 0 : 0
        #expect(own <= 1 && w.mark?.chain.count == own + 2, told)
        #expect(w.mark?.chain.first == w.head && w.mark?.chain.last == w.branch, told)
        #expect(w.mark?.fixes == 1 && w.mark?.question == nil, told)
        try await nothingIsLeft(w, exactly: cut == nil)
    }

    // The push of a round failed with nobody there to click, so the card of the head says so. The
    // finished commit stays in the clone, and nothing goes a second time by itself.
    private func theUserHearsOfIt(_ w: CIWorld) async throws {
        let told = Comment(rawValue: w.told)
        #expect(w.mark?.question?.byClaude == false && w.mark?.fixes == 1, told)
        #expect(w.unsaved.values.isEmpty && w.branch == w.head, told)
        #expect(await w.starts() == nil, told)
        let kept = await w.ask(["log", "--all", "--format=%an %s"], in: .clone)
        #expect(kept.contains("\(GitTestRepo.identity?.name ?? "-") \(CIWorld.message)"), told)
        try await nothingIsLeft(w)
    }

    // The copy has no change in it, and the clone keeps the fix of each card and no other. After a
    // cut the ref of a fix that got to the branch may stay until the next Apply (not exactly).
    private func nothingIsLeft(_ w: CIWorld, exactly: Bool = true) async throws {
        let told = Comment(rawValue: w.told)
        #expect(await w.ask(["status", "--porcelain"], in: .copy) == "", told)
        let refs = await w.ask(
            ["for-each-ref", "--format=%(refname)", "refs/bifrost/held"], in: .clone)
        let (count, held) = (refs.split(separator: "\n").count, w.prState.heldCommits.count)
        #expect(count == held || (!exactly && count == held + 1), told)
        #expect(w.notices.values.count <= 1, told)
    }

    @Test(arguments: [false, true])
    func aFixGetsToTheBranchOnce(signed: Bool) async throws {
        let seed = try await Seed.running()
        try await tell(
            needs: [
                "git commit", "save state.json", signed ? "write createCommitOnBranch" : "git push",
            ], after: signed ? "git commit" : nil,
            from: { try await CIWorld(seed, turn: .fixesTest, signed: signed, plan: $0) },
            { await $0.rest() }, then: { try await theFixGetsThereOnce($0, $1) })
    }

    @Test func aClickOnAHeldFixGetsItToTheBranchOnce() async throws {
        let seed = try await Seed.held()
        try await tell(
            needs: ["save state.json", "git push"],
            from: { try await CIWorld(seed, plan: $0) }, { _ = await $0.apply() },
            then: { try await theFixGetsThereOnce($0, $1, file: CIWorld.app) })
    }

    // A fix that waits is on one card, and in the clone, and nowhere else. It has a token in it,
    // which the card still says when a start is the first to look the fix through.
    @Test func aFixThatWaitsIsHeldOnce() async throws {
        let seed = try await Seed.running()
        let key = "key = ghp_" + String(repeating: "a", count: 36)
        let turn = CIWorld.Turn.fixes([CIWorld.app: Data((key + "\n").utf8)])
        try await tell(
            needs: ["git commit", "git update-ref", "save state.json"], after: "git commit",
            from: { try await CIWorld(seed, turn: turn, plan: $0) }, { await $0.rest() }
        ) { w, _ in
            let told = Comment(rawValue: w.told)
            await w.pollEnds()
            let held = try #require(w.held, told)
            #expect(!held.question.outOfDate && held.change.base == w.head, told)
            #expect(held.question.mayHold == .token, told)
            let patch = await w.ask(["show", "--format=", held.change.commit.hex], in: .clone)
            #expect(patch.contains("+" + key), told)
            #expect(w.branch == w.head && !w.steps.names.contains("git push"), told)
            #expect(w.mark?.fixes == 1 && w.mark?.chain == [w.head], told)
            #expect(w.prState.round == nil && w.store.state.queue.isEmpty, told)
            try await nothingIsLeft(w)
        }
    }

    // A re-run that may have gone never goes again, and then the user hears of it.
    @Test func theFailedRunsRunAgainOnce() async throws {
        let seed = try await Seed.running()
        try await tell(
            needs: ["save state.json", "write \(FakeGitHub.rerunKey)"],
            from: { try await CIWorld(seed, turn: .reruns, plan: $0) }, { await $0.rest() }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            await w.pollEnds()
            #expect(w.unsaved.values.isEmpty, told)
            #expect(Set(w.reruns).count == w.reruns.count, told)
            // There's a gap between two writes, and none after the last.
            if cut == nil { #expect(w.clock.spans == [RoundWrites.postGap]) }
            #expect(w.reruns == [9001, 9002] || (cut != nil && w.mark?.question != nil), told)
            // Nothing's spent when GitHub couldn't be read before the first one.
            #expect(w.mark?.retries == 1 || (cut != nil && w.reruns.isEmpty), told)
            #expect(w.mark?.fixes == 0, told)
            #expect(w.prState.round == nil && w.store.state.queue.isEmpty, told)
            try await nothingIsLeft(w)
        }
    }

    // A round that never got its turn starts over, with its budget as it was.
    @Test func aRoundCutOffBeforeItsTurnStartsOver() async throws {
        let seed = try await Seed.fresh()
        try await tell(
            needs: ["git clone", "git fetch", "git worktree", "save state.json"],
            from: { try await CIWorld(seed, plan: $0) },
            { await $0.agentStarts() }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            #expect(w.mark?.fixes ?? 0 == 0 && w.mark?.retries ?? 0 == 0, told)
            // A line that dropped only ends the round with its reason.
            if case .lost = cut { return }
            if cut != nil { await w.agentStarts() }
            #expect(w.prState.round?.phase == .running, told)
            #expect(w.mark?.handledHead == w.head, told)
            #expect(w.mark?.handled.map(\.value) == [101, 102], told)
            #expect(w.read(CIWorld.test) == CIWorld.lines("feat"), told)
        }
    }
}
