// Fix with Huginn from the click to the branch, on real git (docs/behaviour/reviews.md, "CI"). The
// table of what stops it is in CIAskRuleTests.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("Fix with Huginn from end to end", .timeLimit(.minutes(3)), .tags(.realProcess))
struct CIAskJourneyTests {
    private func click(_ w: CIWorld) async -> CIAskOff? {
        await w.rounds.askForCIFix(w.pr, head: w.head)
    }

    // The turn ends with a result that isn't allowed, which counts once the session has been idle
    // for the settle time and a newer list still says so.
    private func isRefused(_ w: CIWorld, _ limit: Duration?) async throws {
        try w.works(.reruns)
        await w.show(.idle)
        let due = w.deps.clock.now.offset + RoundEnd.settle
        await waitUntil { w.deps.clock.nextDeadline?.offset == due }
        w.deps.clock.advance(by: RoundEnd.settle)
        await waitUntil { w.deps.clock.nextDeadline?.offset == limit }
        await w.deps.poll()
    }

    // A fix of a test alone goes out by itself in an automatic round. This one waits, with the
    // setting on or off, and it goes when you apply it.
    @Test(arguments: [false, true])
    func theFixWaitsForYou(_ isOn: Bool) async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: isOn)
        if !isOn { #expect(await w.starts() == nil) }
        #expect(await click(w) == nil)
        let round = try await w.roundRuns()
        // No re-run either, as that's a button of its own.
        try expectEqual(w.input()["allowed"], ["fix"])
        try w.works(.fixesTest)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.pushes, 0)
        #expect(w.line?.contains("started with Fix with Huginn") == true)
        expectEqual(w.mark?.fixes, 1)
        #expect(await click(w) == .fixWaits)
        #expect(await w.starts() == nil)
        // The poll looks for a request of your own first, and an Apply doesn't go beside that.
        await w.rest()
        let fix = try #require(w.held).change.commit
        await expectEqual(w.apply(), .done(pushed: fix))
        expectEqual(w.pushes, 1)
        #expect(w.branch == fix && w.held == nil)
        // It was for that one time.
        w.later = Hub(jobs: [Hub.Job(id: 201, run: 9001)])
        if !isOn { #expect(await w.starts() == nil) }
        expectEqual(w.turns, 1)
        await w.end()
    }

    // The second click comes while the first one still reads, and the third while the round runs.
    @Test func twoClicksMakeOneRound() async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: false)
        async let first = click(w)
        async let second = click(w)
        let both = await [first, second]
        expectEqual(both.count { $0 == nil }, 1)
        #expect(both.contains(.queued) || both.contains(.fixing))
        let round = try await w.roundRuns()
        #expect(await click(w) == .fixing)
        try w.works(.fixesTest)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.turns, 1)
        expectEqual(w.mark?.fixes, 1)
        await w.end()
    }

    // Nothing starts when GitHub doesn't answer, says no, or has a newer commit.
    @Test func theClickGoesByAFreshRead() async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: false)
        w.hub.isDown = true
        #expect(await click(w) == .failed(.timedOut))
        w.hub.isDown = false
        w.hub.jobs = Hub.passed.jobs
        #expect(await click(w) == .changed)
        w.hub = Hub()
        w.land(w.commits.person)
        w.later = Hub()
        #expect(await click(w) == .changed)
        #expect(w.isAtRest && w.store.state.queue.isEmpty)
        #expect(w.mark?.asked == nil)
        expectEqual(w.turns, 0)
        await w.end()
    }

    // Somebody pushes between the click and the round, which then does nothing and says so.
    @Test func aCommitAfterTheClick() async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: false)
        w.later = Hub()
        let person = w.commits.person
        w.whenSaved({ $0.round?.phase == .preparing }) { [weak w] in w?.land(person) }
        #expect(await click(w) == nil)
        await w.rest()
        expectEqual(w.turns, 0)
        #expect(w.prState.round == nil && w.mark?.asked == nil)
        expectEqual(w.events.values.count { $0.contains("Fix with Huginn") }, 1)
        #expect(await w.starts() == nil)
        await w.end()
    }

    // A push during the turn: the fix is out of date, and it doesn't go anywhere.
    @Test func aCommitDuringTheTurn() async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: false)
        #expect(await click(w) == nil)
        let round = try await w.roundRuns()
        w.land(w.commits.person)
        try w.works(.fixesTest)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.pushes, 0)
        expectEqual(w.branch, w.commits.person)
        expectEqual(w.held?.question.outOfDate, true)
        await w.end()
    }

    // The agent asks, and with the setting off the question is there all the same. The answer
    // starts one more round, and its fix waits too.
    @Test func aQuestionIsThereWithTheSettingOff() async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: false)
        #expect(await click(w) == nil)
        try await w.round(.asks)
        expectEqual(w.rounds.ciQuestion(of: w.pr)?.question.text, "Is it down?")
        #expect(await click(w) == .question)
        #expect(await w.rounds.answerCI(w.pr, .text("No, the test is wrong.")))
        try await w.round(.fixesTest, typed: 1)
        #expect(w.held != nil)
        expectEqual(w.pushes, 0)
        await w.end()
    }

    // It says that the jobs are flaky, which it wasn't asked to do anything about, and it says so
    // again when Bifrost asks it for another result.
    @Test func itNeverRunsTheJobsAgain() async throws {
        let w = try await CIWorld(try await .fresh())
        #expect(await click(w) == nil)
        let round = try await w.roundRuns()
        let limit = w.deps.clock.nextDeadline?.offset
        try await isRefused(w, limit)
        await waitUntil { w.prompts.sends.count == 1 }
        await w.show(.busy)
        await waitUntil { w.deps.clock.nextDeadline?.offset == limit }
        try await isRefused(w, limit)
        await ended(round)
        expectEqual(w.reruns, [])
        #expect(w.rounds.ciQuestion(of: w.pr) != nil)
        await w.end()
    }

    // Bifrost quits while the agent works, and the fix still waits after the start.
    @Test func aRestartKeepsIt() async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: false)
        #expect(await click(w) == nil)
        _ = try await w.roundRuns()
        try w.works(.fixesTest)
        try await w.restart()
        await w.rest()
        #expect(w.held != nil && w.line?.contains("Fix with Huginn") == true)
        expectEqual(w.pushes, 0)
        await w.end()
    }

    // The third fix of a commit is never made by a click.
    @Test func theLimitIsTheOneOfTheAutomaticRounds() async throws {
        let w = try await CIWorld(try await .fresh(), fixesCI: false)
        let (pr, head) = (w.pr, w.head)
        await w.store.update {
            $0.prs[pr, default: PRState()].ci = CIMark(chain: [head], fixes: CIRule.maxFixes)
        }
        #expect(await click(w) == .limit)
        #expect(w.isAtRest && w.store.state.queue.isEmpty)
        await w.end()
    }
}
