// When Fix with Huginn can start a CI round, and what the click changes in the CI record
// (docs/behaviour/reviews.md, "CI"). Each case starts from a pull request of the user with one
// failed job and the setting off, and changes one thing.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias R = Rows

private struct Inputs {
    var pr: PRKey
    var read: HeadRead
    var state = R.turnedOn()
    var prState = PRState()
    var config = ReviewsConfig(fixCI: false)
    var busy = false

    init() throws {
        pr = try R.key("owner-a/repo-a#1")
        read = HeadRead(author: R.viewer, head: try R.commit("a"), mergeable: .mergeable)
        read.checks = HeadChecks(
            rollup: .failing, checks: [try Self.job(11, .failed("FAILURE"))], onHead: true)
    }

    static func job(_ id: Int, _ outcome: CheckOutcome) throws -> HeadCheck {
        HeadCheck(
            name: "job \(id)", outcome: outcome,
            source: .actions(job: try #require(JobID(id)), run: try #require(RunID(9001))))
    }

    var off: CIAskOff? {
        var state = state
        state.prs[pr] = prState
        return CIAskRule.off(pr, read, state: state, config: config, busy: busy)
    }
}

extension HeadChecks {
    // As many as one read gives, and GitHub has more.
    fileprivate mutating func fill() throws {
        for id in checks.count..<PollQuery.mineChecksLimit {
            checks.append(try Inputs.job(100 + id, .passed))
        }
        cut = true
    }
}

struct CIAskCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let off: CIAskOff?
    fileprivate let change: @Sendable (inout Inputs) throws -> Void

    fileprivate init(
        _ name: String, _ off: CIAskOff?,
        _ change: @escaping @Sendable (inout Inputs) throws -> Void
    ) {
        (testDescription, self.off, self.change) = (name, off, change)
    }

    private static func round(_ kind: PRSessionKind) -> ActiveRound {
        ActiveRound(phase: .running, startedAt: R.at(-1), at: R.at(-1), kind: kind)
    }
    private static func question(answer: String? = nil, fix: CommitID? = nil) throws -> CIQuestion {
        CIQuestion(
            text: "Is it down?", head: try R.commit("a"), jobs: [], at: R.at(-1), byClaude: true,
            answer: answer, fix: fix)
    }

    static let all: [CIAskCase] = [
        CIAskCase("a failed job with the setting off", nil) { _ in },
        CIAskCase("the setting on", nil) {
            $0.config.fixCI = true
            $0.state.consentToCIFix()
        },
        CIAskCase("an ignored repository", .ignored) {
            $0.config.ignore = [try #require(IgnoreEntry("Owner-A/*"))]
        },
        CIAskCase("a fork", .fork) { $0.read.isFork = true },
        CIAskCase("more checks than GitHub gives in one page", .tooMany) {
            try $0.read.checks.fill()
        },
        CIAskCase("conflicts", .conflicts) { $0.read.mergeable = .conflicting },
        CIAskCase("a CI round", .fixing) { $0.prState.round = round(.ci) },
        CIAskCase("a request round", .busy) { $0.prState.round = round(.request) },
        CIAskCase("a CI round in the queue", .queued) {
            $0.state.queue = [QueueEntry(pr: $0.pr, kind: .ci, at: R.at(-1))]
        },
        CIAskCase("a request round in the queue", .busy) {
            $0.state.queue = [QueueEntry(pr: $0.pr, kind: .request, at: R.at(-1))]
        },
        CIAskCase("the round of another pull request", nil) {
            $0.state.queue = [
                QueueEntry(pr: try R.key("owner-a/repo-a#2"), kind: .ci, at: R.at(-1))
            ]
        },
        CIAskCase("an agent at work", .busy) { $0.busy = true },
        CIAskCase("unsent updates", .unsent) {
            $0.prState.outbox = Outbox(
                headSHA: try R.commit("a"), mergeBase: try R.commit("b"), startedAt: R.at(-20),
                seen: [:], posts: [])
        },
        CIAskCase("changes that aren't on GitHub", .unpushed) {
            $0.prState.waiting = WaitsForYou(
                reason: "One file isn't on GitHub.", files: ["src/a.ts"], kind: .unpushedCI)
        },
        CIAskCase("other checks still run", .running) {
            $0.read.checks.checks.append(try Inputs.job(12, .running))
            $0.read.checks.rollup = .running
        },
        CIAskCase("a question from Fix with Huginn", .question) {
            $0.prState.ci = CIMark(
                chain: [$0.read.head], question: try question(), asked: $0.read.head)
        },
        CIAskCase("a question with the setting on", .question) {
            $0.config.fixCI = true
            $0.state.consentToCIFix()
            $0.prState.ci = CIMark(chain: [$0.read.head], question: try question())
        },
        CIAskCase("a question that went away with the setting", nil) {
            $0.prState.ci = CIMark(chain: [$0.read.head], question: try question())
        },
        CIAskCase("an answer that no round has read", nil) {
            $0.prState.ci = CIMark(
                chain: [$0.read.head], question: try question(answer: "No"), asked: $0.read.head)
        },
        CIAskCase("a finished fix that git couldn't read", .fixWaits) {
            $0.prState.ci = CIMark(
                chain: [$0.read.head], question: try question(fix: try R.commit("c")))
        },
        CIAskCase("a finished fix that waits for you", .fixWaits) {
            let held = HeldChange(
                owner: CIHold.item, commit: try R.commit("f"), base: $0.read.head,
                message: "fix: use the new limit", paths: ["src/limit.ts"],
                stat: DiffStat(files: 1, added: 1, removed: 1))
            $0.prState.questions[CIHold.item] = CIHold.question(
                held, why: .asked, summary: "The test expects 20.", at: R.at(-5))
        },
        CIAskCase("a fix less than the limit", nil) {
            $0.prState.ci = CIMark(chain: [$0.read.head], fixes: CIRule.maxFixes - 1)
        },
        CIAskCase("no fix left", .limit) {
            $0.prState.ci = CIMark(chain: [$0.read.head], fixes: CIRule.maxFixes)
        },
        CIAskCase("no fix left on Bifrost's own commit", .limit) {
            $0.prState.ci = CIMark(
                chain: [try R.commit("b"), $0.read.head], fixes: CIRule.maxFixes)
        },
        CIAskCase("a new push after that", nil) {
            $0.prState.ci = CIMark(chain: [try R.commit("b")], fixes: CIRule.maxFixes)
        },
        CIAskCase("a failure that a round took, and I'll handle it", nil) {
            $0.prState.ci = CIMark(
                chain: [$0.read.head], handledHead: $0.read.head,
                handled: $0.read.checks.jobKey, userHandles: $0.read.head)
        },
    ]
}

@Suite("when Fix with Huginn can start")
struct CIAskRuleTests {
    @Test(arguments: CIAskCase.all)
    func theGate(_ one: CIAskCase) throws {
        var inputs = try Inputs()
        try one.change(&inputs)
        expectEqual(inputs.off, one.off)
    }

    @Test func itsOnlyOnYourOwnOpenPullRequestThatFails() throws {
        let read = try Inputs().read
        #expect(CIAskRule.isOffered(read, account: R.viewer.uppercased()))
        #expect(!CIAskRule.isOffered(read, account: nil))
        let changes: [(inout HeadRead) throws -> Void] = [
            { $0.author = "somebody" }, { $0.state = .merged }, { $0.state = .closed },
            { $0.checks.onHead = false }, { $0.checks.rollup = .passed },
            {
                $0.checks.checks = [
                    HeadCheck(name: "ci", outcome: .failed("ERROR"), source: .status)
                ]
            },
        ]
        for change in changes {
            var other = read
            try change(&other)
            #expect(!CIAskRule.isOffered(other, account: R.viewer))
        }
    }

    // Fix with Huginn is there with its reason, and not when the list is cut for another reason.
    @Test func itSaysThatThereAreTooManyChecks() throws {
        var read = try Inputs().read
        read.checks.cut = true
        #expect(!CIAskRule.isOffered(read, account: R.viewer))
        try read.checks.fill()
        #expect(CIAskRule.isOffered(read, account: R.viewer))
    }

    // The record keeps which commit it was, so a restart knows, and another commit gets nothing.
    @Test func theRecordKeepsTheCommit() throws {
        let head = try R.commit("a")
        var mark = CIMark(
            chain: [head], handledHead: head, handled: [try #require(JobID(11))],
            userHandles: head)
        mark.ask(on: head)
        #expect(mark.asked == head && mark.userHandles == nil && mark.handledHead == nil)
        var dropped = DroppedFields()
        #expect(CIMark(stored: mark.stored, dropped: &dropped) == mark)
        #expect(dropped.names.isEmpty)
        #expect(CIRule.chainMark(mark, head: try R.commit("b")).asked == nil)
        expectEqual(CIRule.allowed(mark, answered: false, asked: true), [.fix])
        mark.fixes = CIRule.maxFixes
        expectEqual(CIRule.step(mark, answered: false, asked: true), .limits)
    }
}
