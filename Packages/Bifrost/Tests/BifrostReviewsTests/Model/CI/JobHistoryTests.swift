// What a CI round tells the agent of a failed job beyond the failure itself (docs/behaviour/
// reviews.md, "CI").
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("what's known of a failed job", .testTimeLimit)
struct JobHistoryTests {
    private static let failed = CheckOutcome.failed("FAILURE")

    private static func check(
        _ outcome: CheckOutcome = failed, _ name: String = "test", job: Int = 1,
        as passedAs: PassedAs? = nil, workflow: String? = "CI"
    ) throws -> HeadCheck {
        HeadCheck(
            name: name, outcome: outcome,
            source: .actions(job: try #require(JobID(job)), run: try #require(RunID(1))),
            passedAs: passedAs, workflow: workflow)
    }

    // The commits before the head, oldest first and named 1, 2 and so on. The job fails on the
    // head, c. A nil list is one that Bifrost couldn't read to its end.
    private func history(
        _ before: [[HeadCheck]?], target: [HeadCheck]? = nil, isWhole: Bool = true
    ) throws -> JobHistory {
        let head = try Rows.commit("c")
        var commits = try before.enumerated().map { at, checks in
            CommitChecks(
                commit: try Rows.commit(Character("\(at + 1)")), checks: checks ?? [],
                isWhole: checks != nil)
        }
        commits.append(CommitChecks(commit: head, checks: [try Self.check()]))
        let onTarget = try target.map {
            CommitChecks(commit: try Rows.commit("d"), checks: $0, isWhole: isWhole)
        }
        return JobHistory(of: try Self.check(), in: commits, target: onTarget, head: head)
    }

    @Test func itNamesTheNewestCommitWhereTheJobPassed() throws {
        let failed = [try Self.check()], passed = [try Self.check(.passed)]
        let one = try Rows.commit("1"), two = try Rows.commit("2")
        try expectEqual(history([passed]), JobHistory(passedAt: one, failedCommits: 1))
        try expectEqual(
            history([passed, passed, failed]), JobHistory(passedAt: two, failedCommits: 2))
        try expectEqual(history([failed, failed]), JobHistory(failedCommits: 3))
        // Pushed together with the next one, so the job never ran there.
        try expectEqual(
            history([passed, [], failed]), JobHistory(passedAt: one, failedCommits: 2))
    }

    @Test func whatOnlyLooksLikeAPassIsNone() throws {
        for check in [
            try Self.check(.passed, as: .skipped), try Self.check(.passed, as: .neutral),
            try Self.check(.running), try Self.check(.passed, "lint"),
            try Self.check(.passed, workflow: "Nightly"),
        ] {
            try expectEqual(history([[check]]).passedAt, nil)
            try expectEqual(history([], target: [check]).onTarget, nil)
        }
        // There can be another one in the part that GitHub left out.
        try expectEqual(history([nil]).passedAt, nil)
        let passed = [try Self.check(.passed)]
        try expectEqual(history([], target: passed, isWhole: false).onTarget, nil)
    }

    // The same workflow can run twice for a commit, and another one can have a job of that name.
    @Test func jobsOfOneNameGoByTheirWorkflow() throws {
        let passed = try Self.check(.passed), other = try Self.check(.failed("FAILURE"), job: 2)
        try expectEqual(history([[passed, other]]).passedAt, nil)
        try expectEqual(history([], target: [passed, other]).onTarget, nil)
        let nightly = try Self.check(job: 2, workflow: "Nightly")
        let one = try Rows.commit("1")
        try expectEqual(
            history([[passed, nightly]]), JobHistory(passedAt: one, failedCommits: 1))
        // GitHub didn't say which workflow it was.
        let unnamed = try Self.check(.passed, workflow: nil)
        try expectEqual(history([[unnamed]]).passedAt, one)
    }

    @Test func itSaysHowTheTargetDoes() throws {
        let failed = try Self.check(), passed = try Self.check(.passed)
        try expectEqual(history([], target: [failed]).onTarget, .failed)
        try expectEqual(history([], target: [passed]).onTarget, .passed)
        try expectEqual(history([], target: []).onTarget, nil)
        try expectEqual(history([], target: [try Self.check(.failed("CANCELLED"))]).onTarget, nil)
    }

    // Somebody pushed since, so the list is about another head.
    @Test func commitsThatEndAtAnotherHeadOnlySayHowTheTargetDoes() throws {
        let passed = CommitChecks(
            commit: try Rows.commit("1"), checks: [try Self.check(.passed)])
        expectEqual(
            JobHistory(
                of: try Self.check(), in: [passed], target: passed, head: try Rows.commit("c")),
            JobHistory(onTarget: .passed))
    }
}
