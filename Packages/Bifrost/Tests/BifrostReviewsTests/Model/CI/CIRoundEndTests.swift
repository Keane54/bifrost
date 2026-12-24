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
private let taken: CIRound.SavedKey = (head: head, key: key, before: (older, [JobID(9)!]))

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
        #expect(ended(.pushed(fix), from: state).ci == mark)
        #expect(ended(.pushed(fix), from: state).waiting == nil)
        // One that joined already, as after a restart, isn't in there twice.
        state.ci?.chain = [head, fix]
        #expect(ended(.pushed(fix), from: state).ci == mark)
        // A question that nobody answered stays.
        #expect(ended(.pushed(fix), from: running(question())).ci?.question == question())
    }

    @Test func aRerunEndsOnlyTheAnsweredQuestion() {
        #expect(ended(.retried).ci == running().ci)
        #expect(ended(.retried, from: running(question())).ci == running(question()).ci)
    }

    @Test func aQuestionTakesThePlaceOfTheOldOne() {
        var mark = running().ci
        mark?.question = asks("Is the disk full?", byClaude: true)
        #expect(ended(.asked("Is the disk full?")).ci == mark)
    }

    // With no session the failure still counts as taken, so Bifrost asks once.
    @Test func aRoundWithNoTurnAsksOnce() {
        let spent = CIMark(chain: [head], fixes: 2, retries: 1)
        let state = ended(.noTurn(spent, key: key, text: "Two fixes didn't do it."))
        #expect(
            state.ci == CIMark(
                chain: [head], fixes: 2, retries: 1, handledHead: head, handled: key,
                question: asks("Two fixes didn't do it.")))
    }

    // A failure that the agent didn't try is free again, with any answer still there for it.
    @Test func aQuietEndPutsTheOldKeyBack() {
        var mark = running(question("Yes.")).ci
        mark?.handledHead = older
        mark?.handled = [JobID(9)!]
        #expect(ended(.quiet(taken)).ci == mark)
        #expect(ended(.quiet(taken, begun: fix)).ci?.chain == [head, fix])
        let waits = WaitsForYou(reason: "Your changes.", files: ["a.txt"])
        #expect(ended(.forYou(taken, waits)).ci == mark)
        #expect(ended(.forYou(taken, waits)).waiting == waits)
        // Another round took another failure since, so its key stays.
        var later = running()
        later.ci?.handled = [JobID(21)!]
        #expect(ended(.quiet(taken), from: later).ci == later.ci)
        // A re-run that was saved and never went isn't one to wait for.
        var saved = running()
        saved.ci?.retrying = head
        #expect(ended(.quiet(taken, unsentRerun: head), from: saved).ci?.retrying == nil)
        #expect(ended(.quiet(taken), from: saved).ci?.retrying == head)
    }

    // The reason goes to the card, never to the row's error, and what the user typed isn't lost.
    @Test func aFailedRoundAsksWithItsReason() {
        let stop = CIStop.session(.timeout)
        let typed = CIQuestion.Answered(text: "Is it down?", byClaude: true, answer: "Yes.")
        let state = ended(.failed(stop, mayBeThere: nil, unread: nil))
        #expect(state.ci?.question == asks(stop.question, step: stop.step, answered: typed))
        #expect(state.ci?.handled == key && state.lastError == nil)
        #expect(ended(.failed(stop, mayBeThere: fix, unread: nil)).ci?.chain == [head, fix])
        // A branch that moved asks nothing.
        let moved = CIStop.push(.moved)
        #expect(ended(.failed(moved, mayBeThere: nil, unread: nil)).ci?.question == nil)
        let open = running(question())
        #expect(
            ended(.failed(moved, mayBeThere: nil, unread: nil), from: open).ci?.question
                == question())
    }

    // The question keeps a finished fix that git can't read, until a round has it in hand.
    @Test func aFixGitCantReadStaysInTheQuestion() {
        let state = ended(.failed(.unread("bad object"), mayBeThere: nil, unread: fix))
        #expect(state.ci?.question?.fix == fix && state.ci?.question?.step == nil)
        #expect(state.ci?.chain == [head, fix])
        let kept = question(fix: fix)
        #expect(ended(.stillUnread(kept), from: running(kept)).ci?.question == kept)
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
        #expect(state.ci == CIMark(chain: [head], fixes: 1, handledHead: head, handled: key))
        let card = state.questions[CIHold.item]
        #expect(card?.ask == .change(change()) && card?.checks == .passed && card?.text == "Why.")
        #expect(card?.line == ProposalTexts.ciHeld(app, and: nil) && card?.outOfDate == false)
        #expect(kept(.waiting(app), from: running(fixes: 1), counted: true).ci?.fixes == 1)
        // The newest fix takes the card, which says that another one went.
        var before = running()
        before.questions[CIHold.item] = CIHold.unused(change(older), summary: "Old.", at: Rows.now)
        let replaced = kept(.waiting(app), from: before).questions[CIHold.item]
        #expect(replaced?.ask == .change(change()) && replaced?.line != card?.line)
        // No round, so nothing to keep it for.
        var none = PRState()
        let made = CIRoundRule.MadeFix(
            commit: fix, head: head, message: "", paths: [], summary: "")
        let keeps = none.keepCIFix(
            change(), made, as: .unused(.passed), jobs: [], taken: nil, at: Rows.now)
        #expect(!keeps)
        #expect(none == PRState())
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
            #expect(state.ci?.chain == (joins ? [head, fix] : [head]), "\(way)")
            #expect(state.questions[CIHold.item]?.outOfDate == (way == .unused(.moved)), "\(way)")
            #expect(state.ci?.question == nil && state.ci?.handled == key, "\(way)")
        }
        let asked = kept(.maybePushed(question: "Bifrost can't read it."), counted: true)
        #expect(asked.ci?.question?.text == "Bifrost can't read it.")
        // A closed PR can open again with the same failure, which gets a round then.
        #expect(kept(.unused(.closed)).ci?.handledHead == older)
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
        #expect(after(question()) == CIMark(chain: [head], fixes: 1))
        #expect(after(question("Yes.")).question == nil)
        #expect(after(question("Yes."), roundWaits: true).question?.answer == "Yes.")
        #expect(after(question(fix: fix)).question?.fix == fix)
        let elsewhere = CIMark(chain: [head], retrying: older, question: question(on: older))
        #expect(elsewhere.afterPass(on: head.hex, roundWaits: false) == elsewhere)
    }

    @Test func whatAStartMakesOfARoundThatWasCutOff() {
        func start(
            _ phase: RoundPhase, fix: CommitID? = nil, stopped: Bool = false,
            at head: CommitID? = head
        ) -> (PRState.CITakeOver, PRState) {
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
        #expect(posting.ci?.question?.text == CIStop.unknownRerun.question)
        for phase in [RoundPhase.preparing, .running] {
            let (over, stopped) = start(phase, stopped: true)
            #expect(over == .over && stopped.round == nil && stopped.lastError == nil)
            #expect(stopped.ci?.question?.text == CIStop.session(.stopped).question)
            #expect(stopped.ci?.question?.answered?.answer == "Yes.")
        }
        #expect(start(.preparing, stopped: true, at: nil).1.ci?.question == question("Yes."))
    }

    // MARK: - The held fix at a poll and at Ask for changes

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
        #expect(try polled(at: other) == .outOfDate)
        #expect(try polled(at: other, mayBeThere: true) == .look)
        #expect(try polled(passed, mayBeThere: true) == .outOfDate)
        #expect(try polled(at: fix) == .landed(fix) && polled(at: fix, old: true) == .landed(fix))
        #expect(try polled(passed, old: true) == .nothing)
        for now in [fix, other] {
            #expect(try polled(passed, at: now, applying: [CIHold.item]) == .nothing)
        }
        let pull = try Rows.pull("owner-a/repo-a#1")
        #expect(CIHold.polled(pull, PRState(), applying: []) == .nothing)
    }

    @Test func aFixIsOnlyRedoneWhileItsHeadFails() {
        func answer(_ read: HeadRead?) -> CIHold.SendBack { CIHold.sendBack(read, base: head) }
        #expect(answer(ciRead()) == .redo && answer(nil) == .say(.cantTell))
        #expect(answer(ciRead(ciChecks(.failing, ciJob(21)))) == .redo)
        #expect(answer(ciRead { $0.head = older }) == .outOfDate)
        #expect(answer(ciRead(ciChecks(.passed, ciJob(11)))) == .outOfDate)
        #expect(answer(ciRead(ciChecks(.running, ciJob(11)))) == .say(.running))
        #expect(answer(ciRead(ciChecks(.unread, ciJob(11)))) == .say(.cantTell))
        #expect(answer(ciRead(ciChecks(.failing, ciJob(11, .passed)))) == .say(.cantTell))
    }
}
