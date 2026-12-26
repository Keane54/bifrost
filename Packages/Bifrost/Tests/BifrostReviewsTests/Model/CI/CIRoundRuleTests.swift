// What a CI round decides between its steps (CIRoundRule) and what a held fix does (CIApplyRule),
// with no git, no GitHub and no session. Each table starts from the plain case, where the round
// goes on, and changes one thing in each row.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias Rule = CIRoundRule
typealias CIJobRow = (id: Int, run: Int, name: String, outcome: CheckOutcome)

func ciJob(
    _ id: Int, _ outcome: CheckOutcome = .failed("FAILURE"), run: Int = 9001, name: String = "test"
) -> CIJobRow { (id, run, name, outcome) }

func ciChecks(_ rollup: Rollup, _ jobs: CIJobRow...) -> HeadChecks {
    HeadChecks(
        rollup: rollup,
        checks: jobs.map { row in
            HeadCheck(
                name: row.name, outcome: row.outcome,
                source: .actions(job: JobID(row.id)!, run: RunID(row.run)!))
        }, onHead: true)
}

// The read of the user's PR at head a, where the jobs 11 (test) and 12 (lint) failed.
func ciRead(
    _ checks: HeadChecks = ciChecks(.failing, ciJob(11), ciJob(12, run: 9002, name: "lint")),
    _ change: (inout HeadRead) -> Void = { _ in }
) -> HeadRead {
    var read = HeadRead(
        author: Rows.viewer, head: ciCommit("a"), base: ciCommit("b"), mergeable: .mergeable,
        checks: checks)
    change(&read)
    return read
}

func ciCommit(_ character: Character) -> CommitID {
    CommitID(String(repeating: character, count: 40))!
}

// What the checks can say that isn't plainly the same failure, and what a fix waits for then.
let ciUnclear: [(String, HeadChecks, CIHoldReason)] = [
    ("a new attempt runs", ciChecks(.running, ciJob(11), ciJob(21, .running)), .running),
    ("no checks", HeadChecks(rollup: .absent, onHead: true), .cantTell),
    ("a result Bifrost doesn't know", ciChecks(.unread, ciJob(11)), .cantTell),
    ("the checks of another commit", HeadChecks(rollup: .failing), .cantTell),
    ("the list of checks is cut", HeadChecks(rollup: .failing, cut: true, onHead: true), .cantTell),
    ("another job fails", ciChecks(.failing, ciJob(13, name: "e2e")), .otherFailure),
    ("the same job failed again", ciChecks(.failing, ciJob(21)), .ranAgain),
]

@Suite("what a CI round decides", .testTimeLimit)
struct CIRoundRuleTests {
    private let head = ciCommit("a"), fix = ciCommit("f")
    private var failure: Rule.Failure {
        Rule.Failure(head: head, key: [JobID(11)!, JobID(12)!], names: ["test", "lint"])
    }

    // MARK: - The start

    @Test func aRoundStartsOnAFailureItCanActOn() {
        let read = ciRead()
        expectEqual(
            Rule.opening(read, mark: nil, viewer: "Viewer-A", allowed: true),
            .turn(CIMark(chain: [head]), allowed: [.fix, .retry], answered: false))
        let quiet: [(String, HeadRead)] = [
            ("closed", ciRead { $0.state = .closed }), ("merged", ciRead { $0.state = .merged }),
            ("somebody else's", ciRead { $0.author = "user-b" }),
            ("a fork", ciRead { $0.isFork = true }),
            ("conflicts, whose round goes first", ciRead { $0.mergeable = .conflicting }),
            ("passed", ciRead(ciChecks(.passed, ciJob(11)))),
            ("still running", ciRead(ciChecks(.running, ciJob(11)))),
            ("a job still runs", ciRead(ciChecks(.failing, ciJob(11), ciJob(12, .running)))),
            ("no job of GitHub Actions failed", ciRead(ciChecks(.failing, ciJob(11, .passed)))),
        ]
        for (name, read) in quiet {
            let opening = Rule.opening(read, mark: nil, viewer: Rows.viewer, allowed: true)
            expectEqual(opening, .quiet, "\(name)")
        }
        expectEqual(Rule.opening(read, mark: nil, viewer: Rows.viewer, allowed: false), .quiet)
    }

    // Two fixes and one re-run for each chain. An answer of the user on this head buys one more
    // fix, and a new push of theirs starts afresh.
    @Test func theBudgetOfTheChainSaysWhatARoundMayDo() {
        func opens(_ mark: CIMark) -> Rule.Opening {
            Rule.opening(ciRead(), mark: mark, viewer: Rows.viewer, allowed: true)
        }
        func asked(_ on: CommitID, answer: String?) -> CIQuestion {
            CIQuestion(
                text: "Why?", head: on, jobs: [], at: Rows.now, byClaude: true, answer: answer)
        }
        var mark = CIMark(chain: [head], fixes: 1, retries: 1)
        expectEqual(opens(mark), .turn(mark, allowed: [.fix], answered: false))
        mark.fixes = 2
        expectEqual(opens(mark), .limits(mark))
        mark.question = asked(head, answer: nil)
        expectEqual(opens(mark), .limits(mark))
        mark.question = asked(head, answer: "The clock.")
        expectEqual(opens(mark), .turn(mark, allowed: [.fix], answered: true))
        mark.question = asked(ciCommit("c"), answer: "For another head.")
        expectEqual(opens(mark), .limits(mark))
        mark.chain = [ciCommit("c")]
        let afresh = CIMark(chain: [head])
        expectEqual(opens(mark), .turn(afresh, allowed: [.fix, .retry], answered: false))
        // The PR is back below a commit of Bifrost's, so only an answer starts a round there.
        mark = CIMark(chain: [head, fix], fixes: 1)
        expectEqual(opens(mark), .takenOff(mark))
        mark.question = asked(head, answer: "Try once more.")
        expectEqual(opens(mark), .turn(mark, allowed: [.fix, .retry], answered: true))
    }

    // MARK: - The re-run

    @Test func onlyTheSameFailureRunsAgain() {
        func runs(_ read: HeadRead, allowed: Bool = true) -> [Int]? {
            Rule.reruns(read, for: failure, allowed: allowed)?.map(\.value)
        }
        expectEqual(runs(ciRead()), [9001, 9002])
        let shared = ciChecks(.failing, ciJob(11, run: 9005), ciJob(12, run: 9005))
        expectEqual(runs(ciRead(shared)), [9005])
        #expect(runs(ciRead(), allowed: false) == nil)
        let others: [(String, HeadRead)] = [
            ("closed", ciRead { $0.state = .closed }),
            ("a new commit", ciRead { $0.head = ciCommit("c") }),
            ("passed since", ciRead(ciChecks(.passed, ciJob(11), ciJob(12)))),
            ("somebody ran it again", ciRead(ciChecks(.running, ciJob(11), ciJob(12)))),
            ("one of the jobs is over", ciRead(ciChecks(.failing, ciJob(11)))),
            ("another attempt", ciRead(ciChecks(.failing, ciJob(21), ciJob(22)))),
        ]
        for (name, read) in others { #expect(runs(read) == nil, "\(name)") }
    }

    // MARK: - The fix

    @Test func aFixIsNeededWhileTheSameFailureStands() throws {
        func need(
            _ read: HeadRead?, _ viewer: String? = "Viewer-A"
        ) throws(CIDropped) -> Rule.FixNeed {
            try Rule.need(read, for: failure, viewer: viewer, allowed: true)
        }
        // One of its jobs is enough, also while others run again.
        let one = ciRead(ciChecks(.failing, ciJob(12), ciJob(13, .running)))
        for read in [ciRead(), one] { try expectEqual(need(read), .needed(read)) }
        for (name, checks, why) in ciUnclear {
            try expectEqual(need(ciRead(checks)), .unclear(why), "\(name)")
        }
        try expectEqual(need(nil), .unclear(.cantTell))
        try expectEqual(need(ciRead(), nil), .unclear(.cantTell))
        try expectEqual(need(ciRead(ciChecks(.passed, ciJob(11)))), .over(.passed))
        try expectEqual(need(ciRead { $0.head = ciCommit("c") }), .over(.moved))
        try expectEqual(need(ciRead { $0.state = .closed }), .over(.closed))
        #expect(throws: CIDropped.merged) { try need(ciRead { $0.state = .merged }) }
        #expect(throws: CIDropped.notYours) { try need(ciRead { $0.author = "user-b" }) }
        #expect(throws: CIDropped.notYours) { try need(ciRead { $0.isFork = true }) }
        // The setting comes before anything that GitHub says, or doesn't.
        for read in [ciRead(), nil] {
            #expect(throws: CIDropped.turnedOff) {
                try Rule.need(read, for: failure, viewer: Rows.viewer, allowed: false)
            }
        }
    }

    // A restart forgets the names of the jobs, so a new job ID can't be told from another job.
    @Test func afterARestartANewFailureIsUnclear() throws {
        var failure = failure
        failure.names = nil
        for checks in [ciChecks(.failing, ciJob(21)), ciChecks(.failing, ciJob(13, name: "e2e"))] {
            let need = try Rule.need(
                ciRead(checks), for: failure, viewer: Rows.viewer, allowed: true)
            expectEqual(need, .unclear(.cantTell))
        }
    }

    // A fix goes by itself only when it's needed and nothing about it wants the user's eyes.
    @Test func onlyANeededTestFixGoesByItself() {
        let read = ciRead(), app = CIHoldReason.notTestsOnly(first: "src/app.ts", others: 0)
        expectEqual(Rule.way(.needed(read), .push), .push(read))
        expectEqual(Rule.way(.needed(read), .hold(app)), .keep(.waiting(app)))
        expectEqual(Rule.way(.unclear(.running), .push), .keep(.waiting(.running)))
        expectEqual(Rule.way(.unclear(.running), .hold(app)), .keep(.waiting(app, and: .running)))
        for route in [CIFixRoute.push, .hold(app)] {
            expectEqual(Rule.way(.over(.passed), route), .keep(.unused(.passed)))
        }
    }

    // MARK: - The push

    @Test func aPushThatDidntGoSaysWhatBecomesOfTheFix() {
        for refusal in [PushRefusal.moved, .rewritten] {
            expectEqual(Rule.refused(refusal, signed: false), .keep(.unused(.moved)))
        }
        // Only an unsigned push knows which commit GitHub may have by now. A signed one keeps the
        // fix, for the next poll to find GitHub's commit by.
        expectEqual(Rule.refused(.unknown("timed out"), signed: false), .fail(mayBeThere: true))
        expectEqual(
            Rule.refused(.unknown("timed out"), signed: true), .keep(.maybePushed(question: nil)))
        for refusal in [PushRefusal.refused("no"), .workflowScope("no"), .git("no"), .conflict] {
            expectEqual(Rule.refused(refusal, signed: false), .fail(mayBeThere: false))
        }
    }

    // After a quit in the push the branch decides, and nothing goes a second time by itself.
    @Test func afterAQuitTheBranchDecides() {
        expectEqual(Rule.posted(.yes(fix), state: .closed), .landed(fix))
        expectEqual(Rule.posted(.branchGone, state: .merged), .drop(.branchGone))
        expectEqual(Rule.posted(.branchGone, state: .closed), .keep(.unused(.closed)))
        expectEqual(Rule.posted(.unknown, state: .open), .keep(.maybePushed(question: nil)))
        expectEqual(Rule.posted(.no, state: .open), .missing)
        expectEqual(Rule.missing(.needed(ciRead())), .waiting(.notOnBranch))
        expectEqual(Rule.missing(.unclear(.running)), .waiting(.notOnBranch, and: .running))
        expectEqual(Rule.missing(.over(.moved)), .unused(.moved))
    }
}

@Suite("what a held CI fix does", .testTimeLimit)
struct CIApplyRuleTests {
    private let fix = ciCommit("f"), signed = ciCommit("e"), base = ciCommit("a")
    private let mark = CIMark(
        chain: [ciCommit("a")], handledHead: ciCommit("a"), handled: [JobID(11)!, JobID(12)!])
    private let lost = PushRefusal.git("no route")

    private func now(_ read: HeadRead, looks: Bool = false) -> CIApplyRule.Now? {
        CIApplyRule.now(read, base: base, mark: mark, looks: looks)
    }
    private func now(_ read: HeadRead, look: CIApplyRule.Look) -> CIApplyRule.Now {
        CIApplyRule.now(read, base: base, mark: mark, look: look)
    }

    // The same failure needs no look on the branch, unless the push of the fix may have begun.
    @Test func theBranchIsLookedAtUnlessTheSameFailureStands() {
        let read = ciRead()
        #expect(now(read) == .needed(read) && now(read, looks: true) == nil)
        #expect(now(ciRead(ciChecks(.passed, ciJob(11)))) == nil)
        for read in [ciRead { $0.state = .closed }, ciRead { $0.headRef = "" }] {
            expectEqual(now(read, looks: true), .goes(read))
        }
        // The failure of another head isn't this fix's.
        let other = CIMark(chain: [base], handledHead: fix, handled: mark.handled)
        #expect(CIApplyRule.now(read, base: base, mark: other, looks: false) == nil)
    }

    @Test func aLookSaysWhetherTheFixIsThere() {
        let read = ciRead(), passed = ciRead(ciChecks(.passed, ciJob(11)))
        let moved = ciRead { $0.head = ciCommit("c") }
        for read in [read, passed, moved] {
            expectEqual(now(read, look: .success(signed)), .landed(read, signed))
        }
        expectEqual(now(read, look: .success(nil)), .needed(read))
        for read in [passed, moved] { expectEqual(now(read, look: .success(nil)), .over) }
        expectEqual(now(passed, look: .failure(lost)), .unseen(lost, .cantTell, passed, over: true))
        for (name, checks, why) in ciUnclear {
            // An Apply only has the IDs of the failed jobs, so it can't tell which job it is.
            let (read, why) = (ciRead(checks), why == .running ? CIHoldReason.running : .cantTell)
            expectEqual(now(read, look: .success(nil)), .unclear(why, read), "\(name)")
            let unseen = CIApplyRule.Now.unseen(lost, why, read, over: false)
            expectEqual(now(read, look: .failure(lost)), unseen, "\(name)")
        }
    }

    // A click says first what CI does when that isn't plain, and never pushes what nobody needs.
    @Test func whatAClickDoes() {
        let read = ciRead()
        for now in [CIApplyRule.Now.needed(read), .goes(read), .landed(read, fix)] {
            expectEqual(CIApplyRule.click(now), .go(read))
        }
        expectEqual(CIApplyRule.click(.over), .outOfDate)
        expectEqual(CIApplyRule.click(.unclear(.running, read)), .say(.running, read))
        expectEqual(CIApplyRule.click(.unread), .say(.cantTell, nil))
        let unseen = { CIApplyRule.Now.unseen(self.lost, .running, read, over: $0) }
        expectEqual(CIApplyRule.click(unseen(false)), .say(.running, read))
        expectEqual(CIApplyRule.click(unseen(true)), .fail(lost))
    }

    // An Apply that goes on by itself only sends what plainly never went and is plainly needed.
    @Test func whatAKeptApplyDoesByItself() {
        let read = ciRead()
        expectEqual(CIApplyRule.kept(.needed(read), began: false), .go(read))
        expectEqual(CIApplyRule.kept(.needed(read), began: true), .takeBack(nil))
        for began in [false, true] {
            expectEqual(CIApplyRule.kept(.goes(read), began: began), .go(read))
            expectEqual(CIApplyRule.kept(.landed(read, fix), began: began), .go(read))
            expectEqual(CIApplyRule.kept(.over, began: began), .outOfDate)
            expectEqual(
                CIApplyRule.kept(.unclear(.running, read), began: began), .takeBack(.running))
            expectEqual(CIApplyRule.kept(.unread, began: began), .wait)
            expectEqual(
                CIApplyRule.kept(.unseen(lost, .cantTell, read, over: true), began: began), .wait)
        }
    }
}
