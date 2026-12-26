// What the end of a conflict round, a start of Bifrost, Discard and a damaged record change in the
// state (ConflictRoundEnd, PRState, ReviewsState), with no round. Each test starts from a round
// that merges base b into head a, and says all that's left of it afterwards.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let head = ciCommit("a"), base = ciCommit("b"), merge = ciCommit("f")
private let older = ciCommit("d")
private let pair = ConflictPair(head: head, base: base)
private let made = KeptMerge(commit: merge, files: ["src/app.ts"], target: "main")

private func mark(
    _ outcome: ConflictOutcome, kept: KeptMerge? = nil, on head: CommitID = head,
    at time: Date = Rows.now
) -> ConflictMark {
    ConflictMark(head: head, base: base, at: time, outcome: outcome, kept: kept)
}

private func asked(on head: CommitID = head) -> CIQuestion {
    CIQuestion(text: "Is it down?", head: head, jobs: ["test"], at: Rows.at(-9), byClaude: true)
}

// The state while a round of a click runs.
private func running(_ conflict: ConflictMark? = mark(.working, at: Rows.at(-5))) -> PRState {
    var state = PRState()
    state.round = ActiveRound(
        phase: .running, startedAt: Rows.now, at: Rows.now, headSHA: head, baseSHA: base,
        kind: .conflict)
    state.round?.sessionID = SessionID("33333333-4444-5555-6666-777777777777")
    state.resolveNow = true
    state.conflict = conflict
    state.ci = CIMark(chain: [head], fixes: 1, question: asked())
    return state
}

@Suite("what the end of a conflict round leaves", .testTimeLimit)
struct ConflictRoundEndTests {
    // Whatever the end, the round and its click are over, and the row's error is none of its own.
    private func ended(
        _ end: ConflictRoundEnd, from state: PRState = running(),
        pair: ConflictPair? = pair
    ) -> PRState {
        var state = state
        state.endConflictRound(end, pair: pair, at: Rows.now)
        #expect(state.round == nil, "\(end)")
        #expect(!state.resolveNow, "\(end)")
        #expect(state.lastError == nil, "\(end)")
        return state
    }

    // MARK: - A finished merge

    // The merge counts in the budget of the head it's on, and the branch has moved on from a
    // question about that head.
    @Test func aPushedMergeJoinsTheChainAndEndsTheQuestion() {
        let state = ended(.pushed(merge))
        expectEqual(state.conflict, mark(.pushed(merge)))
        expectEqual(state.ci, CIMark(chain: [head, merge], fixes: 1))
        // One that joined already, as after a quit, isn't in there twice.
        var joined = running()
        joined.ci?.chain = [head, merge]
        expectEqual(ended(.pushed(merge), from: joined).ci?.chain, [head, merge])
        // A chain and a question of another head aren't about this one.
        var other = running()
        other.ci = CIMark(chain: [older], question: asked(on: older))
        expectEqual(ended(.pushed(merge), from: other).ci, other.ci)
        #expect(ended(.pushed(merge), from: PRState()).ci == nil)
    }

    @Test func aMergeThatWaitsStaysInTheMark() {
        let state = ended(.resolved(made, why: "Not pushed yet."))
        expectEqual(state.conflict, mark(.resolved("Not pushed yet."), kept: made))
        expectEqual(state.ci, running().ci)
    }

    // A round with a session began on a clean copy. One without never looked at it.
    @Test func onlyARoundWithASessionClearsAnOldReason() {
        for end in [ConflictRoundEnd.pushed(merge), .resolved(made, why: "")] {
            var state = running()
            state.waiting = WaitsForYou(reason: "An old reason.")
            #expect(ended(end, from: state).waiting == nil, "\(end)")
            state.round?.sessionID = nil
            expectEqual(ended(end, from: state).waiting?.reason, "An old reason.", "\(end)")
        }
    }

    // MARK: - A failed round

    @Test func aFailedRoundSaysWhyAndKeepsItsMerge() {
        let failure = ConflictFailure.session(.timeout)
        expectEqual(ended(.failed(failure)).conflict, mark(.failed(failure.message)))
        // With no pair to go by, the working mark has it.
        expectEqual(ended(.failed(failure), pair: nil).conflict, mark(.failed(failure.message)))
        #expect(ended(.failed(failure), from: running(nil), pair: nil).conflict == nil)

        let refused = ConflictFailure.push(.git("fatal: no route"))
        let kept = mark(.failed(refused.message(kept: true)), kept: made)
        expectEqual(ended(.failed(refused, kept: made)).conflict, kept)
        // A merge that waited before this round, too, but only on its own head.
        let waited = running(mark(.resolved(""), kept: made))
        expectEqual(ended(.failed(refused), from: waited).conflict, kept)
        let elsewhere = running(mark(.resolved(""), kept: made, on: older))
        #expect(ended(.failed(refused), from: elsewhere).conflict?.kept == nil)
    }

    // One that may be on the branch is in the chain, so a failure on it keeps the budget, and
    // nothing starts afresh when somebody has taken it off.
    @Test func onlyAMergeThatMayHaveGoneJoinsTheChain() {
        let rows: [(ConflictFailure, joins: Bool)] = [
            (.notOnBranch, true), (.maybePushed, true), (.push(.unknown("")), true),
            (.push(.deleted(madeAgain: true)), true), (.push(.deleted(madeAgain: false)), false),
            (.push(.refused("protected")), false), (.push(.git("fatal: no route")), false),
        ]
        for (failure, joins) in rows {
            let state = ended(.failed(failure, kept: made))
            expectEqual(state.ci?.chain, (joins ? [head, merge] : [head]), "\(failure)")
            expectEqual(state.conflict?.kept, made, "\(failure)")
            expectEqual(state.ci?.question, asked(), "\(failure)")
        }
    }

    // The branch moved before the push, so the merge fits nothing any more and no row says a word.
    @Test func aBranchThatMovedLeavesNothingBehind() {
        for refusal in [PushRefusal.moved, .rewritten] {
            let waited = running(mark(.resolved(""), kept: made))
            for state in [running(), waited] {
                let left = ended(.failed(.push(refusal), kept: made), from: state)
                #expect(left.conflict == nil, "\(refusal)")
                expectEqual(left.ci?.chain, [head], "\(refusal)")
            }
        }
    }

    // MARK: - A pair that nobody tried

    @Test func aQuietEndLeavesThePairUntried() {
        #expect(ended(.quiet).conflict == nil)
        // The mark of an earlier attempt isn't this round's.
        let before = mark(.failed("It failed."), kept: made, on: older)
        expectEqual(ended(.quiet, from: running(before)).conflict, before)
    }

    @Test func theWorkOfAPersonIsOnTheRow() {
        let waits = WaitsForYou(reason: "Your changes.", files: ["a.txt"], kind: .unpushed)
        let state = ended(.forYou(waits))
        #expect(state.conflict == nil)
        expectEqual(state.waiting, waits)
        // An own request that didn't go says more, so its reason stays.
        var refused = running()
        refused.waiting = WaitsForYou(reason: "Ask again.", files: ["b.txt"], kind: .askAgain)
        expectEqual(ended(.forYou(nil), from: refused).waiting, refused.waiting)
        expectEqual(ended(.forYou(waits), from: refused).waiting?.reason, "Ask again.")
        expectEqual(ended(.forYou(waits), from: refused).waiting?.files, ["a.txt"])
    }

    // MARK: - A start, Discard and a damaged record

    @Test func whatAStartMakesOfARoundThatWasCutOff() {
        func start(_ phase: RoundPhase, stopped: Bool = false) -> (PRState.TakeOver, PRState) {
            var state = running()
            let round = ActiveRound(
                phase: phase, startedAt: Rows.now, at: Rows.now, headSHA: head, baseSHA: base,
                stoppedByUser: stopped, kind: .conflict, fixSHA: phase == .posting ? merge : nil)
            state.round = round
            return (state.takeOverConflict(round), state)
        }
        for phase in [RoundPhase.running, .posting] {
            let (next, state) = start(phase)
            #expect(next == .goesOn && state.round?.phase == phase)
        }
        // Its click is there for the round that starts over.
        let (again, preparing) = start(.preparing)
        #expect(again == .startsAgain && preparing.resolveNow)
        let (over, stopped) = start(.preparing, stopped: true)
        #expect(over == .over && stopped.round == nil && !stopped.resolveNow)
        let text = ConflictFailure.session(.stopped).message
        expectEqual(stopped.conflict, mark(.failed(text), at: Rows.at(-5)))
    }

    // Only the merge that was on the screen goes, and only while nothing began with it.
    @Test func discardTakesOnlyThatMerge() {
        var waits = PRState()
        waits.conflict = mark(.resolved(""), kept: made, at: Rows.at(-5))
        func after(_ commit: CommitID, _ change: (inout PRState) -> Void = { _ in }) -> Bool {
            var state = waits
            change(&state)
            let before = state
            state.discardMerge(commit, at: Rows.now)
            if state != before { expectEqual(state.conflict, mark(.discarded)) }
            return state != before
        }
        #expect(after(merge))
        #expect(!after(older))
        #expect(!after(merge) { $0.resolveNow = true })
        #expect(!after(merge) { $0.round = running().round })
        #expect(!after(merge) { $0.conflict?.kept = nil })
    }

    // Bifrost couldn't read all it had written down, so it may have tried this pair and spent this
    // budget before, and takes it that it has.
    @Test func aRecordInDoubtCountsAsTriedAndSpent() throws {
        var pull = try Rows.pull("owner-a/repo-a#1", mergeable: .conflicting, base: base.hex)
        pull.headSHA = head.hex
        func settled(
            _ change: (inout ReviewsState, inout PullRequest, inout PollAnswer) -> Void
        ) -> (state: ReviewsState, tried: Int, spent: Int) {
            var (state, pull, poll) = (ReviewsState(), pull, Rows.answer())
            state.prs[pull.key] = PRState()
            change(&state, &pull, &poll)
            poll.mine = [pull]
            let (tried, spent) = state.settleMarksInDoubt(poll, at: Rows.now)
            return (state, tried.count, spent.count)
        }
        let key = pull.key
        let spent = CIMark(chain: [head], fixes: CIRule.maxFixes, retries: CIRule.maxRetries)
        let one = settled { state, _, _ in state.prs[key]?.markInDoubt = true }
        expectEqual(one.state.prs[key]?.conflict, mark(.failed("")))
        expectEqual(one.state.prs[key]?.ci, spent)
        #expect(one.state.prs[key]?.markInDoubt == false && one.tried == 1 && one.spent == 1)
        // What is known already stays.
        let known = settled { state, _, _ in
            state.prs[key]?.markInDoubt = true
            state.prs[key]?.conflict = mark(.failed("It failed."))
            state.prs[key]?.ci = CIMark(chain: [head])
        }
        expectEqual(known.state.prs[key]?.conflict, mark(.failed("It failed.")))
        #expect(known.tried == 0 && known.spent == 0)
        // Without the base there's no pair to count, so the doubt waits for a poll that has it.
        let half = settled { state, pull, _ in
            state.prs[key]?.markInDoubt = true
            pull.baseSHA = ""
        }
        #expect(half.state.prs[key]?.markInDoubt == true)
        #expect(half.state.prs[key]?.conflict == nil && half.spent == 1)

        // Records that the file lost altogether: every PR of a poll is in doubt, until one poll has
        // them all.
        let lost = settled { state, _, _ in state.marksInDoubt = true }
        #expect(!lost.state.marksInDoubt && lost.tried == 1)
        let cut = settled { state, _, poll in
            state.marksInDoubt = true
            poll.mineCut = true
        }
        #expect(cut.state.marksInDoubt && cut.tried == 1)
        let failed = settled { state, _, poll in
            state.marksInDoubt = true
            poll.errors = ["Something went wrong."]
        }
        #expect(failed.state.marksInDoubt)
        let sure = settled { _, _, _ in }
        #expect(sure.tried == 0 && sure.state.prs[key] == PRState())
    }
}
