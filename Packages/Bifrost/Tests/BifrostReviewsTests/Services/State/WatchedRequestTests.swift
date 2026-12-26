// What a poll of the watcher makes of the comments that wait on PR 7 of the user, from GitHub's
// answer to the row, on the rounds of RequestWorld: the work that somebody finished on GitHub, and
// the conversations that a poll leaves out.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the watcher and the comments that wait", .timeLimit(.minutes(3)), .tags(.realProcess))
struct WatchedRequestTests {
    // The watcher on the world's GitHub, once its first poll has ended.
    private func watches(_ w: CIWorld) async -> ReviewsWatcher {
        let watcher = ReviewsWatcher(
            github: GitHubClient(access: w.github), store: .success(w.store),
            notifier: FakeNotifier(), health: HealthReporter.make().0,
            log: Recorder<ReviewsLogEvent>(), clock: ManualClock(), now: { Rows.now },
            clicked: { _ in })
        let rounds = w.rounds
        rounds.answer = { [weak watcher] in watcher?.answer }
        watcher.answered = { [weak rounds] in rounds?.afterPoll($0) }
        watcher.apply(ReviewsConfig(watch: true))
        await isRead(watcher)
        return watcher
    }
    private func isRead(_ watcher: ReviewsWatcher) async {
        while let task = watcher.pollTask { await ended(task) }
    }
    private func polls(_ watcher: ReviewsWatcher) async {
        watcher.refresh()
        await isRead(watcher)
    }

    // A round left a proposal, the next one failed, and another session then finishes both
    // conversations on GitHub. GitHub's first answers fail, are cut or don't say whether a
    // conversation is resolved, so everything stays as it was. The first whole answer ends it:
    // nothing is pending, no failure shows and the PR can merge. The proposal is kept, and Bifrost
    // sent nothing and started nothing on the way.
    @Test func workFinishedOnGitHubAfterAFailedRoundLetsThePRMerge() async throws {
        let reason = RoundFailure.blocked.message(for: .request)
        let (one, three) = (try Rows.node("PRRT_1"), try Rows.node("PRRT_3"))
        let w = try await CIWorld.asked(
            try await .holding(), config: ReviewsConfig(autoFix: false)
        ) { w in
            let pr = w.pr
            await w.store.update {
                $0.prs[pr]?.lastError = reason
                $0.prs[pr]?.held = [three]
            }
        }
        await w.rest()
        let (failed, held) = (w.prState, try #require(w.change("PRRT_1")))
        func answer(_ resolved: Bool?, cut: Bool = false) throws -> Data {
            let threads = ["PRRT_1", "PRRT_3"].map { PollData.Thread(id: $0, resolved: resolved) }
            return try PollData.mine(head: w.head, threads: cut ? [] : threads, cut: cut)
        }
        w.github.queued["poll"] = [
            .failure(.timedOut), .success(try answer(true, cut: true)), .success(try answer(nil)),
        ]
        w.github.answers["poll"] = .success(try answer(true))
        let watcher = await watches(w)
        #expect(watcher.mine.isEmpty)
        expectEqual(w.prState, failed)
        for _ in 1...2 {
            await polls(watcher)
            let row = try #require(watcher.mine.first)
            expectEqual(
                row.mineState?.claude, .proposals(proposals: 1, questions: 0, reason: reason))
            expectEqual(w.prState, failed)
        }

        await polls(watcher)
        let row = try #require(watcher.mine.first)
        if case .readyToMerge(let offer)? = row.mineState?.claude {
            expectEqual(offer.head, w.head)
        } else {
            Issue.record("The row says \(row.status) and offers no Merge.")
        }
        await w.rest()
        #expect(!w.rounds.isBusy(w.pr))
        #expect(!watcher.attention)
        expectEqual(ProposalRules.openCounts(w.prState).proposals, 0)
        #expect(w.prState.lastError == nil)
        expectEqual(w.question("PRRT_1")?.ask, .change(held))
        await expectEqual(w.heldRefs(), [HeldRef(number: 7, commit: held.commit).name])
        expectEqual(w.branch, w.head)
        #expect(w.writes.isEmpty)
        expectEqual(w.turns, 0)
        #expect(w.notices.values.isEmpty)
        #expect(w.store.state.queue.isEmpty)
        #expect(w.prState.questions[one] != nil)
        watcher.stop()
        await w.end()
    }

    // A conversation that fell off the poll's newest ones is asked for by its ID, in one small
    // read, and only while something waits on it: not when the poll lists it, not with a whole list
    // and not once it's resolved. A read that fails changes nothing.
    @Test func aConversationThePollLeavesOutIsAskedForByItsID() async throws {
        let w = try await CIWorld.asked(
            try await .holding(), config: ReviewsConfig(autoFix: false))
        await w.rest()
        let other = PollData.Thread(id: "PRRT_9", resolved: true)
        func asked() -> Int { w.github.calls.count { $0 == .read(ThreadQueries.name) } }
        func says(_ node: JSONValue) {
            w.github.answers[ThreadQueries.name] = .success(
                ReviewData.json(["data": ["nodes": [node]]]))
        }
        let whole = try PollData.mine(head: w.head, threads: [other])
        let listed = try PollData.mine(
            head: w.head, threads: [other, PollData.Thread(id: "PRRT_1", resolved: false)],
            cut: true)
        w.github.queued["poll"] = [.success(whole), .success(listed)]
        w.github.answers["poll"] = .success(
            try PollData.mine(head: w.head, threads: [other], cut: true))
        let watcher = await watches(w)
        await polls(watcher)
        expectEqual(asked(), 0)
        // The read fails.
        await polls(watcher)
        expectEqual(asked(), 1)
        #expect(w.question("PRRT_1")?.thread == nil)
        says(["id": "PRRT_1", "isResolved": false])
        await polls(watcher)
        expectEqual(asked(), 2)
        #expect(w.question("PRRT_1")?.thread == nil)
        says(["id": "PRRT_1", "isResolved": true])
        for _ in 1...2 {
            await polls(watcher)
            expectEqual(asked(), 3)
            expectEqual(w.question("PRRT_1")?.isQuiet, true)
        }

        // A failed round held a PR comment. An answer that doesn't find it proves nothing, so it's
        // asked for again. Once GitHub says that it's no conversation, nothing asks any more.
        let (pr, comment) = (w.pr, try Rows.node("IC_9"))
        await w.store.update { state in
            state.prs[pr]?.lastError = "The session ended."
            state.prs[pr]?.held = [comment]
        }
        for (node, count) in [(.null, 4), ([:], 5), ([:], 5)] as [(JSONValue, Int)] {
            says(node)
            await polls(watcher)
            expectEqual(asked(), count)
            expectEqual(w.prState.held, [comment])
        }
        watcher.stop()
        await w.end()
    }
}
