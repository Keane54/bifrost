// The checks of the head commit (docs/behaviour/reviews.md, "The GitHub data"): when they are
// settled, and which failures a CI round can act on.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private func job(_ name: String, _ id: Int, _ outcome: CheckOutcome) throws -> HeadCheck {
    HeadCheck(
        name: name, outcome: outcome,
        source: .actions(job: try #require(JobID(id)), run: try #require(RunID(9001))))
}

// One row of the table of answers: what GitHub says about the head, the verdict, and whether the
// failure of job 101 still stands.
struct VerdictCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let checks: HeadChecks
    let verdict: HeadVerdict
    let need: CINeed

    // A job of GitHub Actions with its ID, which is never 0 here.
    private static func job(_ id: Int, _ outcome: CheckOutcome) -> HeadCheck {
        guard let job = JobID(id), let run = RunID(9001) else { preconditionFailure("a bad ID") }
        return HeadCheck(name: "job \(id)", outcome: outcome, source: .actions(job: job, run: run))
    }

    private init(
        _ name: String, _ rollup: Rollup, _ checks: [HeadCheck], cut: Bool = false,
        onHead: Bool = true, _ verdict: HeadVerdict, _ need: CINeed
    ) {
        testDescription = name
        self.checks = HeadChecks(rollup: rollup, checks: checks, cut: cut, onHead: onHead)
        self.verdict = verdict
        self.need = need
    }

    static let all: [VerdictCase] = {
        let old = job(101, .failed("FAILURE"))
        let other = job(103, .failed("TIMED_OUT"))
        let cancelled = job(104, .failed("CANCELLED"))
        let (passed, going) = (job(201, .passed), job(202, .running))
        let service = HeadCheck(name: "ci/legacy", outcome: .failed("ERROR"), source: .status)
        return [
            VerdictCase("passed", .passed, [passed], .passed, .over),
            VerdictCase("passed, old failure listed", .passed, [old, passed], .passed, .over),
            VerdictCase("passed, list cut", .passed, [passed], cut: true, .passed, .over),
            VerdictCase("passed, nothing listed", .passed, [], .passed, .over),
            VerdictCase("passed, one running", .passed, [passed, going], .running, .unsettled),
            VerdictCase("failing", .failing, [old, passed], .failing([old]), .needed),
            VerdictCase(
                "failing, with another job", .failing, [other, old], .failing([old, other]),
                .needed),
            VerdictCase("failing, one running", .failing, [old, going], .running, .needed),
            VerdictCase("failing, list cut", .failing, [old], cut: true, .unread, .needed),
            VerdictCase(
                "only another job failing", .failing, [other, passed], .failing([other]),
                .otherFailure),
            VerdictCase(
                "another job failing, one running", .failing, [other, going], .running,
                .unsettled),
            VerdictCase(
                "another job failing, list cut", .failing, [other], cut: true, .unread, .unknown),
            VerdictCase(
                "only a cancelled job", .failing, [cancelled, passed], .failing([]),
                .otherFailure),
            VerdictCase(
                "only another service failing", .failing, [service], .failing([]), .otherFailure),
            VerdictCase("failing, nothing listed", .failing, [], .failing([]), .otherFailure),
            VerdictCase("running", .running, [going], .running, .unsettled),
            VerdictCase(
                "running, old failure listed", .running, [old, going], .running, .unsettled),
            VerdictCase("no checks", .absent, [], .noChecks, .unknown),
            VerdictCase("unread", .unread, [passed], .unread, .unknown),
            VerdictCase("unread, old failure listed", .unread, [old], .unread, .unknown),
            VerdictCase(
                "passed on another commit", .passed, [passed], onHead: false, .unread, .unknown),
            VerdictCase(
                "failing on another commit", .failing, [old], onHead: false, .unread, .unknown),
        ]
    }()
}

@Suite("the head checks", .testTimeLimit)
struct HeadChecksTests {
    // Each answer of GitHub gives one verdict and one need, and only an explicit pass of the head
    // is ever passed.
    @Test(arguments: VerdictCase.all)
    func theVerdictOfEachAnswer(_ answer: VerdictCase) throws {
        #expect(answer.checks.verdict == answer.verdict)
        #expect(CIRule.need(answer.checks, for: [try #require(JobID(101))]) == answer.need)
    }

    // A round that doesn't know which jobs it was for never finds its failure still there.
    @Test func aFailureWithNoJobsIsNeverNeeded() throws {
        let failing = HeadChecks(
            rollup: .failing, checks: [try job("test", 101, .failed("FAILURE"))], onHead: true)
        #expect(CIRule.need(failing, for: []) == .otherFailure)
    }

    @Test func onlySuccessReadsAsPassed() {
        #expect(Rollup(state: "SUCCESS") == .passed)
        for state in ["FAILURE", "ERROR"] { #expect(Rollup(state: state) == .failing) }
        for state in ["PENDING", "EXPECTED"] { #expect(Rollup(state: state) == .running) }
        for state in ["NEWWORD", "success", "", nil] { #expect(Rollup(state: state) == .unread) }
        // Checks made with no combined result never pass.
        #expect(HeadChecks(onHead: true).verdict == .unread)
    }

    @Test func settledNeedsEveryCheckDoneAFullPageAndTheHead() throws {
        let done = [
            try job("build", 1, .passed), try job("test", 2, .failed("FAILURE")),
            HeadCheck(name: "ci/legacy", outcome: .other, source: .status),
        ]
        #expect(HeadChecks(checks: done, cut: false, onHead: true).settled)
        // No checks on the head is settled too.
        #expect(HeadChecks(checks: [], cut: false, onHead: true).settled)

        let running = done + [HeadCheck(name: "lint", outcome: .running, source: .app("app-a"))]
        #expect(!HeadChecks(checks: running, cut: false, onHead: true).settled)
        #expect(!HeadChecks(checks: done, cut: true, onHead: true).settled)
        #expect(!HeadChecks(checks: done, cut: false, onHead: false).settled)
    }

    @Test func theFailedJobsAreTheActionsFailuresInTheOrderOfTheirIDs() throws {
        let checks = HeadChecks(
            checks: [
                try job("test", 30, .failed("TIMED_OUT")), try job("build", 10, .failed("FAILURE")),
                try job("deploy", 20, .failed("CANCELLED")), try job("lint", 5, .passed),
                try job("setup", 40, .failed("STARTUP_FAILURE")),
                try job("test again", 30, .failed("FAILURE")),
                HeadCheck(name: "preview", outcome: .failed("FAILURE"), source: .app("app-a")),
                HeadCheck(name: "ci/legacy", outcome: .failed("ERROR"), source: .status),
                HeadCheck(name: "docs", outcome: .running, source: .status),
            ],
            cut: false, onHead: true)
        #expect(checks.failedJobs.map(\.name) == ["build", "test", "setup"])
        #expect(checks.jobKey == [10, 30, 40].compactMap(JobID.init))
        // A failure of another app or of a status is shown only. A cancelled job is neither.
        #expect(checks.others.map(\.name) == ["preview", "ci/legacy"])
    }
}
