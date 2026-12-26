// What a conflict round writes, cut off at every step and started again (docs/behaviour/reviews.md,
// "Merge conflicts"), the way CIRoundCutTests does it for a CI round. Each story is told once
// whole, which finds its steps, and then once for each way to cut each of them (Steps.cuts):
// Bifrost ends just before it, you quit it just after it, or its answer gets lost. Then Bifrost
// starts again, and the tests look before anybody has clicked, and once more after the click.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("a conflict round that's cut off", .timeLimit(.minutes(3)), .tags(.realProcess))
struct ConflictRoundCutTests {
    // needs: the steps that make the story worth telling, so it never passes by doing nothing.
    // after: the last step that another story has cut already.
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
        // A step that's gone or that moved would leave cuts out, or all of them.
        if let shared {
            #expect(steps.names.contains(shared), "No step \(shared) in \(steps.names)")
        }
        let cuts = steps.cuts(after: shared)
        #expect(!cuts.isEmpty, "No cuts after \(shared ?? "the start") in \(steps.names)")
        var found: Set<[String: String]> = []
        for (name, plan) in cuts {
            let w = try await begin(plan)
            w.told = name
            try await story(w)
            if w.steps.isDead || w.steps.isStopped {
                await w.quit()
                // Many cuts leave the same behind, and then the next start does the same as well.
                guard found.insert(await w.leftOnDisk()).inserted else {
                    await w.end()
                    continue
                }
                try await w.restart()
            }
            try await promises(w, plan.cut)
            await w.end()
        }
        #expect(!found.isEmpty)
    }

    // However the story was cut, the merge ends up on the branch once, with no more than a click on
    // it, and nothing's left behind.
    private func theMergeGetsThereOnce(_ w: CIWorld, _ cut: Steps.Cut?) async throws {
        let told = Comment(rawValue: w.told)
        await w.pollEnds()
        #expect(w.prState.round == nil, told)
        #expect(!w.prState.resolveNow, told)
        #expect(w.store.state.queue.isEmpty, told)
        #expect(w.unsaved.values.isEmpty, told)
        // Nothing has clicked since the cut, so one that may have gone hasn't gone again, and when
        // it isn't there the row says so and offers it.
        #expect(w.pushes <= 1, told)
        if w.branch == w.head { await w.push(try await theRowSaysWhy(w, cut)) }
        if cut == nil { expectEqual(w.pushes, 1, told) }
        try await theMergeIsThere(w, exactly: cut == nil)
    }

    // The merge isn't on the branch, and the row has it for you to push, also when GitHub couldn't
    // be read after the turn.
    private func theRowSaysWhy(_ w: CIWorld, _ cut: Steps.Cut?) async throws -> CommitID {
        let told = Comment(rawValue: w.told)
        #expect(cut != nil, told)
        expectEqual(w.conflict?.head, w.head, told)
        let kept = try #require(w.kept, told)
        expectEqual(w.row?.merge?.commit, kept.commit, told)
        await expectEqual(w.text(of: kept.commit, in: .clone), CIWorld.lines("both"), told)
        // Once it's saved that the push begins, nobody can tell after a quit whether it did, so the
        // merge is in the chain. One that GitHub never got isn't.
        let mayHaveGone = w.conflict?.outcome == .failed(ConflictFailure.notOnBranch.message)
        expectEqual(w.mark?.chain, (mayHaveGone ? [w.head, kept.commit] : [w.head]), told)
        if w.pushes == 1 {
            expectEqual(mayHaveGone, cut == .quit, told)
            guard case .failed? = w.conflict?.outcome else {
                Issue.record("The row doesn't say that the push didn't go. \(w.told)")
                return kept.commit
            }
        }
        try await nothingIsLeft(w, at: w.head, exactly: false)
        return kept.commit
    }

    // One merge of the head and the base with what the agent wrote, and the state knows it.
    private func theMergeIsThere(_ w: CIWorld, exactly: Bool) async throws {
        let told = Comment(rawValue: w.told)
        await expectEqual(
            w.ask(["log", "--first-parent", "--format=%P %s", "\(w.head.hex)..feat"]),
            "\(w.head.hex) \(w.commits.base.hex) Merge main into feat", told)
        await expectEqual(w.text(of: w.branch), CIWorld.lines("both"), told)
        expectEqual(w.conflict?.outcome, .pushed(w.branch), told)
        #expect(w.kept == nil, told)
        expectEqual(w.mark?.chain, [w.head, w.branch], told)
        #expect(w.prState.round == nil, told)
        #expect(!w.prState.resolveNow, told)
        #expect(w.unsaved.values.isEmpty, told)
        try await nothingIsLeft(w, at: w.branch, exactly: exactly)
    }

    // The copy is at the commit with no change in it, and never left on the merge with the markers.
    // The clone keeps the merge that waits and no other, though after a cut the ref of one that
    // went may stay (not exactly).
    private func nothingIsLeft(
        _ w: CIWorld, at commit: CommitID, exactly: Bool = true
    ) async throws {
        let told = Comment(rawValue: w.told)
        let copy = await w.ask(["status", "--porcelain=v2", "--branch"], in: .copy)
            .split(separator: "\n").map(String.init)
        #expect(copy.contains("# branch.oid \(commit.hex)"), told)
        expectEqual(copy.filter { !$0.hasPrefix("#") }, [], told)
        let refs = await w.refs()
        if let kept = w.kept { #expect(refs.contains(kept.commit), told) }
        let count = w.kept == nil ? 0 : 1
        #expect(refs.count == count || (!exactly && refs.count == count + 1), told)
    }

    // MARK: - The stories

    @Test func aMergeGetsToTheBranchOnce() async throws {
        let seed = try await Seed.resolving()
        try await tell(
            needs: ["git add", "git commit-tree", "git update-ref", "save state.json", "git push"],
            from: { try await .conflicting(seed, .both, plan: $0) }, { await $0.rest() },
            then: { try await theMergeGetsThereOnce($0, $1) })
    }

    @Test func aClickOnAMergeGetsItToTheBranchOnce() async throws {
        let seed = try await Seed.merged()
        try await tell(
            needs: ["save state.json", "git push"],
            from: { try await .conflicting(seed, pushes: false, plan: $0) },
            { await $0.push(try #require($0.kept).commit) },
            then: { try await theMergeGetsThereOnce($0, $1) })
    }

    // A merge that waits for you is there once, in the clone and on the row, and never goes by
    // itself. Up to where the round saves its merge it's the same as aMergeGetsToTheBranchOnce.
    @Test func aMergeThatWaitsIsKeptOnce() async throws {
        let seed = try await Seed.resolving()
        try await tell(
            needs: ["git commit-tree", "git update-ref", "save state.json", "git checkout"],
            after: "save state.json",
            from: { try await .conflicting(seed, .both, pushes: false, plan: $0) },
            { await $0.rest() }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            await w.pollEnds()
            expectEqual(w.pushes, 0, told)
            expectEqual(w.branch, w.head, told)
            #expect(w.prState.round == nil, told)
            #expect(w.store.state.queue.isEmpty, told)
            let kept = try #require(w.kept, told)
            expectEqual(w.conflict?.outcome, .resolved(""), told)
            expectEqual(kept.files, [CIWorld.app], told)
            expectEqual(kept.target, "main", told)
            expectEqual(w.row?.merge?.commit, kept.commit, told)
            await expectEqual(w.text(of: kept.commit, in: .clone), CIWorld.lines("both"), told)
            expectEqual(w.mark?.chain, [w.head], told)
            try await nothingIsLeft(w, at: w.head, exactly: cut == nil)
        }
    }

    // Discard takes the merge and nothing makes it again. Cut off before it's saved, the merge is
    // still there whole.
    @Test func aDiscardedMergeStaysGone() async throws {
        let seed = try await Seed.merged()
        try await tell(
            needs: ["save state.json", "git update-ref"],
            from: { try await .conflicting(seed, plan: $0) },
            { w in
                await w.rest()
                await w.rounds.discardMerge(w.pr, try #require(w.kept).commit)
            }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            #expect(await w.nextPollStarts() == nil, told)
            await w.rest()
            if let kept = w.kept {
                #expect(cut != nil, told)
                await expectEqual(w.refs(), [kept.commit], told)
                await w.rounds.discardMerge(w.pr, kept.commit)
            }
            expectEqual(w.conflict?.outcome, .discarded, told)
            #expect(w.kept == nil, told)
            #expect(await w.nextPollStarts() == nil, told)
            #expect(w.pushes == 0 && w.branch == w.head, told)
            expectEqual(w.row?.resolvable, true, told)
            await w.rest()
            try await nothingIsLeft(w, at: w.head, exactly: cut == nil)
        }
    }

    // A round that never got its turn starts over on the same pair. The clone and the first fetch
    // are cut in CIRoundCutTests, so this begins with the merge.
    @Test func aRoundCutOffBeforeItsTurnStartsOver() async throws {
        let seed = try await Seed.conflict()
        try await tell(
            needs: ["git merge-tree", "git commit-tree", "git worktree", "save state.json"],
            after: "git fetch", from: { try await .conflicting(seed, plan: $0) },
            { await $0.agentStarts() }
        ) { w, cut in
            let told = Comment(rawValue: w.told)
            #expect(w.pushes == 0, told)
            // A line that dropped only ends the round with its reason.
            if case .lost = cut { return }
            if cut != nil { await w.agentStarts() }
            let round = try #require(w.prState.round, told)
            expectEqual(round.phase, .running, told)
            expectEqual(round.headSHA, w.head, told)
            expectEqual(round.baseSHA, w.commits.base, told)
            expectEqual(w.conflict?.outcome, .working, told)
            await expectEqual(w.copyIsAt(), round.startSHA, told)
            expectEqual(w.read(CIWorld.app)?.contains("<<<<<<<"), true, told)
        }
    }
}
