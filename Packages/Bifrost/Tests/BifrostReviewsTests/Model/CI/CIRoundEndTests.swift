// What the end of a CI round, a poll and a click change in the state of a PR (CIRoundEnd, CIMark,
// CIHold), with no round. Each test starts from a round on head a that took the failure of the jobs
// 11 and 12, and says all that's left of it afterwards.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let head = ciCommit("a"), fix = ciCommit("f"), older = ciCommit("d")
private let key = [JobID(11)!, JobID(12)!]
private let taken = CISavedKey(head: head, key: key, before: (older, [JobID(9)!]))

private func change(_ commit: CommitID = fix) -> HeldChange {
    HeldChange(
        owner: CIHold.item, commit: commit, base: head, message: "fix: it", paths: ["src/app.ts"],
        stat: DiffStat(files: 1, added: 1, removed: 1))
}

private func question(
    _ answer: String? = nil, on asked: CommitID = head, fix: CommitID? = nil
) -> CIQuestion {
    CIQuestion(
        text: "Is it down?", head: asked, jobs: ["test"], at: Rows.at(-9), byClaude: true,
        answer: answer, fix: fix)
}

// The state while the round runs.
private func running(_ question: CIQuestion? = nil, fixes: Int = 0) -> PRState {
    var state = PRState()
    state.round = ActiveRound(
        phase: .running, startedAt: Rows.now, at: Rows.now, headSHA: head, kind: .ci, fixSHA: fix)
    state.ci = CIMark(
        chain: [head], fixes: fixes, handledHead: head, handled: key, question: question)
    return state
}

@Suite("what the end of a CI round leaves", .testTimeLimit)
struct CIRoundEndTests {
    private func ended(
        _ end: CIRoundEnd, from state: PRState = running(question("Yes."))
    ) -> PRState {
        var state = state
        state.endCIRound(end, head: head, jobs: ["test", "lint"], at: Rows.now)
        #expect(state.round == nil)
        return state
    }
    private func asks(
        _ text: String, byClaude: Bool = false, step: NextStep? = nil,
        answered: CIQuestion.Answered? = nil
    ) -> CIQuestion {
        CIQuestion(
            text: text, head: head, jobs: ["test", "lint"], at: Rows.now, byClaude: byClaude,
            step: step, answered: answered)
    }

    @Test func aPushedFixJoinsTheChainAndEndsTheAnsweredQuestion() {
        var state = running(question("Yes."), fixes: 1)
        state.waiting = WaitsForYou(reason: "An old reason.")
        let mark = CIMark(chain: [head, fix], fixes: 1, handledHead: head, handled: key)
        expectEqual(ended(.pushed(fix), from: state).ci, mark)
        #expect(ended(.pushed(fix), from: state).waiting == nil)
        // One that joined already, as after a restart, isn't in there twice.
        state.ci?.chain = [head, fix]
        expectEqual(ended(.pushed(fix), from: state).ci, mark)
        // A question that nobody answered stays.
        expectEqual(ended(.pushed(fix), from: running(question())).ci?.question, question())
    }

    @Test func aRerunEndsOnlyTheAnsweredQuestion() {
        expectEqual(ended(.retried).ci, running().ci)
        expectEqual(ended(.retried, from: running(question())).ci, running(question()).ci)
    }

    @Test func aQuestionTakesThePlaceOfTheOldOne() {
        var mark = running().ci
        mark?.question = asks("Is the disk full?", byClaude: true)
        expectEqual(ended(.asked("Is the disk full?")).ci, mark)
    }

    // With no session the failure still counts as taken, so Bifrost asks once.
    @Test func aRoundWithNoTurnAsksOnce() {
        let spent = CIMark(chain: [head], fixes: 2, retries: 1)
        let state = ended(.noTurn(spent, key: key, text: "Two fixes didn't do it."))
        expectEqual(
            state.ci,
            CIMark(
                chain: [head], fixes: 2, retries: 1, handledHead: head, handled: key,
                question: asks("Two fixes didn't do it.")))
    }

    // A failure that the agent didn't try is free again, with any answer still there for it.
    @Test func aQuietEndPutsTheOldKeyBack() {
        var mark = running(question("Yes.")).ci
        mark?.handledHead = older
        mark?.handled = [JobID(9)!]
        expectEqual(ended(.quiet(taken)).ci, mark)
        expectEqual(ended(.quiet(taken, begun: fix)).ci?.chain, [head, fix])
        let waits = WaitsForYou(reason: "Your changes.", files: ["a.txt"])
        expectEqual(ended(.forYou(taken, waits)).ci, mark)
        expectEqual(ended(.forYou(taken, waits)).waiting, waits)
        // Another round took another failure since, so its key stays.
        var later = running()
        later.ci?.handled = [JobID(21)!]
        expectEqual(ended(.quiet(taken), from: later).ci, later.ci)
        // A re-run that was saved and never went isn't one to wait for.
        var saved = running()
        saved.ci?.retrying = head
        #expect(ended(.quiet(taken, unsentRerun: head), from: saved).ci?.retrying == nil)
        expectEqual(ended(.quiet(taken), from: saved).ci?.retrying, head)
    }

    // The reason goes to the card, never to the row's error, and what the user typed isn't lost.
    @Test func aFailedRoundAsksWithItsReason() {
        let stop = CIStop.session(.timeout)
        let typed = CIQuestion.Answered(text: "Is it down?", byClaude: true, answer: "Yes.")
        let state = ended(.failed(stop, mayBeThere: nil, unread: nil))
        expectEqual(state.ci?.question, asks(stop.question, step: stop.step, answered: typed))
        #expect(state.ci?.handled == key && state.lastError == nil)
        expectEqual(ended(.failed(stop, mayBeThere: fix, unread: nil)).ci?.chain, [head, fix])
        // The row waits for no re-run that didn't go.
        var saved = running()
        saved.ci?.retrying = head
        let rerun = CIStop.rerun(.refused("No."))
        let refused = ended(.failed(rerun, mayBeThere: nil, unread: nil), from: saved).ci
        #expect(refused?.retrying == nil && refused?.question != nil)
        // A branch that moved asks nothing.
        let moved = CIStop.push(.moved)
        #expect(ended(.failed(moved, mayBeThere: nil, unread: nil)).ci?.question == nil)
        let open = running(question())
        expectEqual(
            ended(.failed(moved, mayBeThere: nil, unread: nil), from: open).ci?.question,
            question())
    }

    // The question keeps a finished fix that git can't read, until a round has it in hand.
    @Test func aFixGitCantReadStaysInTheQuestion() {
        let state = ended(.failed(.unread("bad object"), mayBeThere: nil, unread: fix))
        #expect(state.ci?.question?.fix == fix && state.ci?.question?.step == nil)
        expectEqual(state.ci?.chain, [head, fix])
        let kept = question(fix: fix)
        expectEqual(ended(.stillUnread(kept), from: running(kept)).ci?.question, kept)
        #expect(ended(.retried, from: running(kept)).ci?.question == nil)
    }

    // MARK: - A fix that's kept

    private func kept(
        _ way: CIRoundRule.Kept, from state: PRState = running(question("Yes.")),
        counted: Bool = false
    ) -> PRState {
        var state = state
        let made = CIRoundRule.MadeFix(
            commit: fix, head: head, message: "fix: it", paths: ["src/app.ts"], summary: "Why.",
            checks: .passed, counted: counted)
        let keeps = state.keepCIFix(
            change(), made, as: way, jobs: ["test"], taken: taken, at: Rows.now)
        #expect(keeps)
        #expect(state.round == nil && state.waiting == nil)
        return state
    }

    @Test func aKeptFixCountsOnceAndGoesOnOneCard() {
        let app = CIHoldReason.notTestsOnly(first: "src/app.ts", others: 0)
        var state = running(question("Yes."))
        state.waiting = WaitsForYou(reason: "An old reason.")
        state = kept(.waiting(app), from: state)
        expectEqual(state.ci, CIMark(chain: [head], fixes: 1, handledHead: head, handled: key))
        let card = state.questions[CIHold.item]
        #expect(card?.ask == .change(change()) && card?.checks == .passed && card?.text == "Why.")
        #expect(card?.line == ProposalTexts.ciHeld(app, and: nil) && card?.outOfDate == false)
        expectEqual(kept(.waiting(app), from: running(fixes: 1), counted: true).ci?.fixes, 1)
        // The newest fix takes the card, which says that another one went.
        var before = running()
        before.questions[CIHold.item] = CIHold.unused(change(older), summary: "Old.", at: Rows.now)
        let replaced = kept(.waiting(app), from: before).questions[CIHold.item]
        expectEqual(replaced?.ask, .change(change()))
        expectEqual(replaced?.line, ProposalTexts.replacingUnused(card?.line))
        // No round, so nothing to keep it for.
        var none = PRState()
        let made = CIRoundRule.MadeFix(
            commit: fix, head: head, message: "", paths: [], summary: "")
        let keeps = none.keepCIFix(
            change(), made, as: .unused(.passed), jobs: [], taken: nil, at: Rows.now)
        #expect(!keeps)
        expectEqual(none, PRState())
    }

    // A fix that may have been on the branch is in the chain, so nothing makes it again when
    // somebody has taken it off.
    @Test func onlyAFixThatMayHaveGoneJoinsTheChain() {
        let ways: [(CIRoundRule.Kept, Bool, Bool)] = [
            (.waiting(.running), false, false), (.unused(.moved), false, false),
            (.unused(.moved), true, true), (.waiting(.notOnBranch), true, true),
            (.waiting(.notOnBranch, and: .running), true, true),
            (.maybePushed(question: nil), true, true),
        ]
        for (way, counted, joins) in ways {
            let state = kept(way, counted: counted)
            expectEqual(state.ci?.chain, (joins ? [head, fix] : [head]), "\(way)")
            expectEqual(state.questions[CIHold.item]?.outOfDate, (way == .unused(.moved)), "\(way)")
            #expect(state.ci?.question == nil && state.ci?.handled == key, "\(way)")
        }
        let asked = kept(.maybePushed(question: "Bifrost can't read it."), counted: true)
        expectEqual(asked.ci?.question?.text, "Bifrost can't read it.")
        // A closed PR can open again with the same failure, which gets a round then.
        expectEqual(kept(.unused(.closed)).ci?.handledHead, older)
    }

    // MARK: - The clicks

    @Test func anAnswerFreesTheFailureForOneRound() {
        var mark = CIMark(
            chain: [head], handledHead: head, handled: key, question: question(), userHandles: head)
        let first = mark.answer("Yes.", on: head)
        #expect(first && mark == CIMark(chain: [head], question: question("Yes.")))
        let second = mark.answer("No.", on: head)
        #expect(!second && mark.question?.answer == "Yes.")
        mark.question = question()
        let elsewhere = mark.answer("Yes.", on: older)
        #expect(!elsewhere && mark.question?.answer == nil)
    }

    @Test func tryAgainBringsTheAnsweredQuestionBack() {
        let failed = ended(.failed(.session(.timeout), mayBeThere: nil, unread: nil)).ci
        guard var mark = failed, let asked = mark.question else {
            Issue.record("The failed round asks nothing.")
            return
        }
        let another = mark.tryAgain(question())
        #expect(!another && mark == failed)
        let same = mark.tryAgain(asked)
        #expect(same && mark.handledHead == nil && mark.handled.isEmpty)
        #expect(mark.question?.answer == "Yes." && mark.question?.text == "Is it down?")
        mark = CIMark(chain: [head], question: question())
        let unanswered = mark.tryAgain(question())
        #expect(unanswered && mark.question == nil)
    }

    // MARK: - A pass and a start

    // A pass ends what was open about its head, but not what somebody still has to read.
    @Test func aPassEndsTheQuestionAndTheRerun() {
        func after(_ question: CIQuestion?, roundWaits: Bool = false) -> CIMark {
            CIMark(chain: [head], fixes: 1, retrying: head, question: question)
                .afterPass(on: head.hex, roundWaits: roundWaits)
        }
        expectEqual(after(question()), CIMark(chain: [head], fixes: 1))
        #expect(after(question("Yes.")).question == nil)
        expectEqual(after(question("Yes."), roundWaits: true).question?.answer, "Yes.")
        expectEqual(after(question(fix: fix)).question?.fix, fix)
        let elsewhere = CIMark(chain: [head], retrying: older, question: question(on: older))
        expectEqual(elsewhere.afterPass(on: head.hex, roundWaits: false), elsewhere)
    }

    @Test func whatAStartMakesOfARoundThatWasCutOff() {
        func start(
            _ phase: RoundPhase, fix: CommitID? = nil, stopped: Bool = false,
            at head: CommitID? = head
        ) -> (PRState.TakeOver, PRState) {
            var state = running(question("Yes."))
            state.ci?.retrying = head
            let round = ActiveRound(
                phase: phase, startedAt: Rows.now, at: Rows.now, headSHA: head,
                stoppedByUser: stopped, kind: .ci, fixSHA: fix)
            state.round = round
            return (state.takeOverCI(round, at: Rows.now), state)
        }
        #expect(start(.running).0 == .goesOn && start(.posting, fix: fix).0 == .goesOn)
        // The failure is free again, so the round can take it once more.
        let (again, preparing) = start(.preparing)
        #expect(again == .startsAgain && preparing.ci?.handled == [])
        // A re-run that may have gone never goes again.
        let (over, posting) = start(.posting)
        #expect(over == .over && posting.round == nil && posting.ci?.retrying == nil)
        expectEqual(posting.ci?.question?.text, CIStop.unknownRerun.question)
        for phase in [RoundPhase.preparing, .running] {
            let (over, stopped) = start(phase, stopped: true)
            #expect(over == .over && stopped.round == nil && stopped.lastError == nil)
            expectEqual(stopped.ci?.question?.text, CIStop.session(.stopped).question)
            expectEqual(stopped.ci?.question?.answered?.answer, "Yes.")
        }
        expectEqual(start(.preparing, stopped: true, at: nil).1.ci?.question, question("Yes."))
    }

    // MARK: - An Apply that Bifrost ended in the middle of

    // The fix goes back to its card, which says what's known now, and one whose push had begun is
    // in the chain, as GitHub may have it.
    @Test func aKeptApplyThatComesBackSaysWhatsKnown() {
        let app = CIHoldReason.notTestsOnly(first: "src/app.ts", others: 0)
        let rows: [(PostState, CIHoldReason?, looked: Bool, says: [CIHoldReason], joins: Bool)] = [
            (.todo, .running, true, [.running], false), (.todo, nil, false, [.cantTell], false),
            (.sending, nil, true, [.notOnBranch], true),
            (.sending, nil, false, [.maybePushed], true),
            (.sending, .running, true, [.notOnBranch, .running], true),
        ]
        for (push, why, looked, says, joins) in rows {
            let name: Comment = "\(push), \(says)"
            var state = PRState()
            state.ci = CIMark(chain: [head], fixes: 1)
            let card = CIHold.question(change(), why: app, summary: "Why.", at: Rows.at(-5))
            state.questions[CIHold.item] = card
            state.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.at(-2),
                seen: [CIHold.item: Rows.at(-5)],
                posts: [
                    OutboxPost(
                        id: OutboxRules.pushID, state: push,
                        write: .push(commit: fix, signed: false))
                ], applying: true)
            let said = CIHold.takeBack(&state, why: why, looked: looked)
            expectEqual(said, says, name)
            #expect(state.outbox == nil, name)
            let line = says.reduce(card.line) { ProposalTexts.ciHeld($0, now: $1) }
            #expect(line != card.line, name)
            expectEqual(state.questions[CIHold.item]?.line, line, name)
            expectEqual(state.ci, CIMark(chain: joins ? [head, fix] : [head], fixes: 1), name)
        }
    }

    // MARK: - The held fix at a poll and at Revise

    @Test func whatAPollMeansForAHeldFix() throws {
        func polled(
            _ checks: HeadChecks = ciChecks(.failing, ciJob(11)), at now: CommitID = head,
            mayBeThere: Bool = false, applying: Set<NodeID> = [], old: Bool = false
        ) throws -> CIHold.Polled {
            var pull = try Rows.pull("owner-a/repo-a#1", checks: checks)
            pull.headSHA = now.hex
            var state = PRState()
            state.ci = CIMark(chain: mayBeThere ? [head, fix] : [head])
            state.questions[CIHold.item] = CIHold.unused(change(), summary: "", at: Rows.now)
            state.questions[CIHold.item]?.outOfDate = old
            return CIHold.polled(pull, state, applying: applying)
        }
        let passed = ciChecks(.passed, ciJob(11)), other = ciCommit("c")
        #expect(try polled() == .nothing && polled(passed) == .outOfDate)
        try expectEqual(polled(at: other), .outOfDate)
        try expectEqual(polled(at: other, mayBeThere: true), .look)
        try expectEqual(polled(passed, mayBeThere: true), .outOfDate)
        #expect(try polled(at: fix) == .landed(fix) && polled(at: fix, old: true) == .landed(fix))
        try expectEqual(polled(passed, old: true), .nothing)
        for now in [fix, other] {
            try expectEqual(polled(passed, at: now, applying: [CIHold.item]), .nothing)
        }
        let pull = try Rows.pull("owner-a/repo-a#1")
        expectEqual(CIHold.polled(pull, PRState(), applying: []), .nothing)
    }

    @Test func aFixIsOnlyRedoneWhileItsHeadFails() {
        func answer(_ read: HeadRead?) -> CIHold.SendBack { CIHold.sendBack(read, base: head) }
        #expect(answer(ciRead()) == .redo && answer(nil) == .say(.cantTell))
        expectEqual(answer(ciRead(ciChecks(.failing, ciJob(21)))), .redo)
        expectEqual(answer(ciRead { $0.head = older }), .outOfDate)
        expectEqual(answer(ciRead(ciChecks(.passed, ciJob(11)))), .outOfDate)
        expectEqual(answer(ciRead(ciChecks(.running, ciJob(11)))), .say(.running))
        expectEqual(answer(ciRead(ciChecks(.unread, ciJob(11)))), .say(.cantTell))
        expectEqual(answer(ciRead(ciChecks(.failing, ciJob(11, .passed)))), .say(.cantTell))
    }
}
