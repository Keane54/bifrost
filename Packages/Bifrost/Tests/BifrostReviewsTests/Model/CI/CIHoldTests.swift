// The CI fix that Bifrost holds for the user (docs/behaviour/reviews.md, "CI"): the question it
// stores, when it blocks a CI round, when a poll sends it out of date, the CI question it turns
// into when the user sends it back, and how an Apply of it joins the chain.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias R = Rows

// A held fix of src/limit.ts on the head (a).
private func change() throws -> HeldChange {
    HeldChange(
        owner: CIHold.item, commit: try R.commit("f"), base: try R.commit("a"),
        message: "fix: use the new limit", paths: ["src/limit.ts"],
        stat: DiffStat(files: 1, added: 1, removed: 1))
}

// A job of GitHub Actions on the head with the outcome.
private func job(_ outcome: CheckOutcome, id: Int = 11) throws -> HeadCheck {
    HeadCheck(
        name: "test", outcome: outcome,
        source: .actions(job: try #require(JobID(id)), run: try #require(RunID(9001))))
}

// The PR at the head (a) with the checks.
private func pull(_ rollup: Rollup, _ checks: [HeadCheck], onHead: Bool = true) throws
    -> PullRequest
{
    try R.pull(
        "owner-a/repo-a#1", mergeable: .mergeable,
        checks: HeadChecks(rollup: rollup, checks: checks, onHead: onHead))
}

@Suite("the CI fix held for the user", .testTimeLimit)
struct CIHoldTests {
    // The item is its own word, never a GitHub ID, and it reads back from the file.
    @Test func theItemIsReserved() throws {
        expectEqual(CIHold.item.text, "bifrost-ci-fix")
        expectEqual(NodeID("bifrost-ci-fix"), CIHold.item)
    }

    // The question keeps the session's reason as its summary, why it waits as its line and the
    // failed checks of the head as its place, each cut to its limit, so it always reads back.
    @Test func theQuestionSaysWhyTheFixWaits() throws {
        let held = try change()
        let question = CIHold.question(
            held, why: .notTestsOnly(first: "src/limit.ts", others: 0),
            summary: "The test expects the new limit.", at: R.at(-5))
        #expect(question.text == "The test expects the new limit." && question.ask == .change(held))
        expectEqual(
            question.line, "Pending review - changes src/limit.ts")
        expectEqual(question.place, "Failed checks on aaaaaaa")
        #expect(question.at == R.at(-5) && question.answer == nil && !question.outOfDate)
        var prState = PRState()
        prState.questions[CIHold.item] = question
        var dropped = DroppedFields()
        expectEqual(PRState(stored: prState.stored, dropped: &dropped).questions, prState.questions)
        let long = CIHold.question(
            held, why: .weakensTests(String(repeating: "d/", count: 200) + "a.test.ts"),
            summary: String(repeating: "s", count: 600), at: R.at(-5))
        expectEqual(long.text.utf16.count, Question.maxText)
        let start = "Pending review - removes or skips tests in \u{2026}"
        expectEqual(long.line?.hasPrefix(start), true)
        #expect((long.line?.utf16.count ?? 0) <= Question.maxLine)
    }

    // While it waits and it's current, no CI round starts on its head. Another head, a fix that's
    // gone out of date, or one the user sent back, blocks nothing.
    @Test func aHeldFixBlocksItsHead() throws {
        let held = try change()
        var prState = PRState()
        prState.questions[CIHold.item] = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: R.at(-5))
        #expect(CIHold.blocks(prState, head: try R.commit("a")))
        #expect(!CIHold.blocks(prState, head: try R.commit("e")))
        prState.questions[CIHold.item]?.outOfDate = true
        #expect(!CIHold.blocks(prState, head: try R.commit("a")))
        #expect(CIHold.waiting(in: prState) != nil)
        prState.questions[CIHold.item]?.outOfDate = false
        prState.questions[CIHold.item]?.answer = "Fix only the test."
        #expect(!CIHold.blocks(prState, head: try R.commit("a")))
        #expect(CIHold.waiting(in: prState) == nil)
    }

    // A poll sends it out of date once the head moves or passes, even while GitHub still lists the
    // old failure. Running checks, a failed one, no checks, a result Bifrost can't read and a pass
    // of another commit all keep it, since none of them says the head passed.
    @Test func aPollSendsItOutOfDateWhenTheHeadMovesOrCIPasses() throws {
        let held = try change()
        let failed = try job(.failed("FAILURE"))
        let other = HeadCheck(name: "ci/legacy", outcome: .failed("ERROR"), source: .status)
        for (rollup, checks) in [
            (Rollup.failing, [failed]), (.running, [try job(.running)]),
            (.failing, [try job(.passed), other]), (.absent, []), (.unread, [try job(.passed)]),
        ] {
            #expect(!CIHold.isStale(try pull(rollup, checks), held), "\(rollup)")
        }
        #expect(!CIHold.isStale(try pull(.passed, [try job(.passed)], onHead: false), held))
        #expect(CIHold.isStale(try pull(.passed, [try job(.passed)]), held))
        #expect(CIHold.isStale(try pull(.passed, [failed, try job(.passed, id: 12)]), held))
        var moved = try pull(.failing, [failed])
        moved.headSHA = String(repeating: "e", count: 40)
        #expect(CIHold.isStale(moved, held))
    }

    // What CI does now goes at the end of the card's line, in place of what it did before, and the
    // reason the fix was held for stays. A line that says it already is left alone, and it never
    // runs past the limit.
    @Test func theLineSaysWhatCIDoesNow() throws {
        let line = ProposalTexts.ciHeld(.changesBehaviour)
        let running = ProposalTexts.ciHeld(line, now: .running)
        expectEqual(
            running,
            "Pending review - marked as a behaviour change, and CI is running again")
        #expect(ProposalTexts.ciSays(running, .running) && !ProposalTexts.ciSays(line, .running))
        #expect(!ProposalTexts.ciSays(running, .cantTell))
        expectEqual(
            ProposalTexts.ciHeld(running, now: .cantTell),
            ProposalTexts.ciHeld(.changesBehaviour, and: .cantTell))
        expectEqual(
            ProposalTexts.ciHeld(ProposalTexts.ciHeld(.running), now: .cantTell),
            ProposalTexts.ciHeld(.cantTell))
        expectEqual(
            ProposalTexts.ciHeld(ProposalTexts.replacingUnused(line), now: .running),
            ProposalTexts.replacingUnused(running))
        expectEqual(ProposalTexts.ciHeld(nil, now: .running), ProposalTexts.ciHeld(.running))
        // An Apply can't name the jobs, so each way of not knowing counts for the others. A line
        // about the push says nothing of CI.
        for why in [CIHoldReason.ranAgain, .otherFailure, .cantTell] {
            #expect(ProposalTexts.ciSays(ProposalTexts.ciHeld(why), .cantTell))
        }
        let pushed = ProposalTexts.ciHeld(.maybePushed)
        #expect(!ProposalTexts.ciSays(pushed, .cantTell))
        #expect(!ProposalTexts.ciSays(pushed, .running))
        let long = ProposalTexts.ciHeld(String(repeating: "a", count: 400), now: .running)
        #expect(long.utf16.count <= Question.maxLine && ProposalTexts.ciSays(long, .running))
    }

    // Sent back, it becomes an answered CI question about its head, which only the session reads.
    @Test func sentBackItBecomesAnAnsweredCIQuestion() throws {
        let held = try change()
        let question = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: R.at(-5))
        let asked = CIHold.sentBack(question, change: held, answer: "Keep 10.", at: R.at(-1))
        #expect(asked.head == held.base && asked.answer == "Keep 10." && asked.at == R.at(-1))
        #expect(asked.text.hasSuffix("The test expects 20.") && !asked.byClaude)
        #expect(asked.text.utf16.count <= Question.maxText)
    }

    // Bifrost stopped after the push was saved as done and before the outbox closed. The fix is on
    // GitHub, so taking the Apply back settles it: the card goes and the commit joins its chain.
    @Test func anApplyWhosePushIsDoneIsSettled() throws {
        let held = try change()
        var prState = PRState()
        prState.ci = CIMark(chain: [held.base], fixes: 1)
        prState.questions[CIHold.item] = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: R.at(-5))
        prState.outbox = Outbox(
            headSHA: held.base, mergeBase: held.base, startedAt: R.at(-2),
            seen: [CIHold.item: R.at(-5)],
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .done,
                    write: .commit(paths: held.paths, message: held.message, commit: held.commit)),
                OutboxPost(
                    id: OutboxRules.pushID, state: .done,
                    write: .push(commit: held.commit, signed: false)),
            ], applying: true)
        for why in [nil, CIHoldReason.running] {
            var taken = prState
            #expect(CIHold.takeBack(&taken, why: why).isEmpty)
            #expect(taken.outbox == nil && taken.questions.isEmpty)
            #expect(taken.ci?.chain == [held.base, held.commit] && taken.ci?.fixes == 1)
        }
    }

    // An Apply cut off in its push, whose fix isn't on the branch: the card says that and what CI
    // does, one of each, however often it goes round.
    @Test func aCardSaysWhatsKnownOfThePushAndOfCI() throws {
        let off = "this isn't on the branch now, and Bifrost can't tell whether it was removed or "
            + "never got there"
        let pushed = "Pending review - Bifrost couldn't tell whether this reached GitHub"
        expectEqual(ProposalTexts.ciHeld(.maybePushed), pushed)
        expectEqual(
            ProposalTexts.ciHeld(pushed, now: .cantTell),
            pushed + ", and Bifrost couldn't tell whether this is still needed")
        let line = ProposalTexts.ciHeld(ProposalTexts.ciHeld(.maybePushed), now: .running)
        let looked = ProposalTexts.ciHeld(line, now: .notOnBranch)
        expectEqual(looked, "Pending review - CI is running again, and " + off)
        expectEqual(ProposalTexts.ciHeld(looked, now: .notOnBranch), looked)
        let other = ProposalTexts.ciHeld(ProposalTexts.ciHeld(.notOnBranch), now: .running)
        expectEqual(other, "Pending review - " + off + ", and CI is running again")
        expectEqual(other, ProposalTexts.ciHeld(.notOnBranch, and: .running))
        #expect(!ProposalTexts.ciSays(ProposalTexts.ciHeld(.notOnBranch), .cantTell))
    }

    // The first click on Apply only says what CI does now, and that the next one pushes all the
    // same.
    @Test func theFirstClickSaysThatTheNextOnePushes() {
        expectEqual(
            ProposalTexts.ciUnclear(.running),
            "CI is running again. Apply again to push it anyway.")
        expectEqual(
            ProposalTexts.ciUnclear(.cantTell),
            "Bifrost couldn't tell whether this is still needed. Apply again to push it anyway.")
    }

    // An Apply that sent the held fix takes its question away and adds the commit on the branch to
    // the chain it was made in. Once the chain has moved on, or for a comment's change, the chain
    // stays as it is.
    @Test func anAppliedFixJoinsItsChain() throws {
        let held = try change()
        let pushed = try R.commit("9")
        let outbox = Outbox(
            headSHA: held.base, mergeBase: held.base, startedAt: R.at(-2),
            seen: [CIHold.item: R.at(-5)],
            posts: [
                OutboxPost(
                    id: OutboxRules.commitID, state: .done,
                    write: .commit(paths: held.paths, message: held.message, commit: held.commit)),
                OutboxPost(
                    id: OutboxRules.pushID, state: .done,
                    write: .push(commit: pushed, signed: false)),
            ], applying: true)
        var prState = PRState()
        prState.ci = CIMark(chain: [held.base], fixes: 1)
        prState.questions[CIHold.item] = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: R.at(-5))
        var applied = prState
        applied.dropApplied(outbox)
        #expect(applied.questions.isEmpty && applied.ci?.chain == [held.base, pushed])
        expectEqual(applied.ci?.fixes, 1)
        var moved = prState
        let mine = try R.commit("e")
        moved.ci = CIMark(chain: [mine])
        moved.dropApplied(outbox)
        #expect(moved.questions.isEmpty && moved.ci?.chain == [mine])
        var comment = prState
        var other = outbox
        other.seen = [try R.node("PRRT_1"): R.at(-5)]
        comment.dropApplied(other)
        expectEqual(comment.ci?.chain, [held.base])
    }
}
