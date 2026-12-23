import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias R = Rows

// When Checks says that an agent could try to fix failing CI (docs/behaviour/review-window.md,
// "Checks").
@Suite("the line about failing CI", .testTimeLimit)
struct CITipTests {
    private static func check(
        _ name: String = "test", _ outcome: CheckOutcome = .failed("FAILURE"),
        need: CheckNeed = .required, job: Int = 1
    ) throws -> HeadCheck {
        HeadCheck(
            name: name, outcome: outcome,
            source: .actions(job: try #require(JobID(job)), run: try #require(RunID(1))),
            need: need)
    }

    private static func head(
        _ checks: [HeadCheck], rollup: Rollup = .failing, author: String = "user-a"
    ) throws -> HeadRead {
        HeadRead(
            author: author, head: try R.commit("c"), mergeable: .mergeable,
            checks: HeadChecks(rollup: rollup, checks: checks, onHead: true))
    }

    private func jobs(_ head: HeadRead) -> Set<String> { CITip.jobs(head, account: "User-A") }

    // MARK: - The pull request

    @Test func aFailedJobOfYoursCounts() throws {
        #expect(jobs(try Self.head([try Self.check()])) == ["test"])
        #expect(CITip.jobs(try Self.head([try Self.check()]), account: nil).isEmpty)
        #expect(jobs(try Self.head([try Self.check()], author: "user-b")).isEmpty)
    }

    @Test func whatIsntAFailureDoesNotCount() throws {
        let passed = try Self.check("build", .passed, job: 2)
        #expect(jobs(try Self.head([passed], rollup: .passed)).isEmpty)
        // One failed, and another still runs.
        let running = try Self.check("build", .running, job: 2)
        #expect(jobs(try Self.head([try Self.check(), running])).isEmpty)
        #expect(jobs(try Self.head([try Self.check()], rollup: .unread)).isEmpty)
        #expect(jobs(try Self.head([try Self.check("test", .failed("CANCELLED"))])).isEmpty)
        // A round can only read the logs of GitHub Actions.
        let other = HeadCheck(
            name: "ci", outcome: .failed("FAILURE"), source: .status, need: .required)
        #expect(jobs(try Self.head([other])).isEmpty)
    }

    // With no check that has to pass, there's nothing the failed one is optional next to.
    @Test func anOptionalJobDoesNotCount() throws {
        let optional = try Self.check("lint", need: .notRequired)
        let required = try Self.check("test", .passed, job: 2)
        #expect(jobs(try Self.head([optional, required])).isEmpty)
        #expect(jobs(try Self.head([optional])) == ["lint"])
        #expect(jobs(try Self.head([try Self.check(need: .notKnown)])).isEmpty)
    }

    @Test func aPullRequestBifrostWouldNotFixHasNone() throws {
        let whole = try Self.head([try Self.check()])
        var other = whole
        other.isFork = true
        #expect(jobs(other).isEmpty)
        other = whole
        other.mergeable = .conflicting
        #expect(jobs(other).isEmpty)
        other = whole
        other.state = .merged
        #expect(jobs(other).isEmpty)
    }

    @Test func theSettingAndTheIgnoreListTurnItOff() throws {
        let repo = try R.key("owner-a/repo-a#1").repo
        var config = ReviewsConfig()
        #expect(CITip.isOffered(repo, config))
        config.fixCI = true
        #expect(!CITip.isOffered(repo, config))
        config.fixCI = false
        config.ignore = [try #require(IgnoreEntry("owner-a/*"))]
        #expect(!CITip.isOffered(repo, config))
    }

    // MARK: - The commits before

    private func count(_ commits: [[HeadCheck]?]) throws -> Int {
        let ids = try ["1", "2", "3", "4", "c"].suffix(commits.count).map(R.commit)
        return CITip.failures(
            of: ["test"],
            in: zip(ids, commits).map { id, checks in
                CommitChecks(commit: id, checks: checks ?? [], isWhole: checks != nil)
            }, head: try R.commit("c"))
    }

    @Test func itCountsTheFailuresInARow() throws {
        let failed = [try Self.check()]
        let passed = [try Self.check("test", .passed)]
        #expect(try count([failed]) == 1)
        #expect(try count([failed, failed, failed]) == 3)
        #expect(try count([failed, failed, passed, failed, failed]) == 2)
        #expect(try count([failed, [try Self.check("test", .running)], failed]) == 1)
        #expect(try count([failed, [try Self.check("test", .failed("CANCELLED"))], failed]) == 1)
        // Pushed together with the next one, so nothing ran on it, or only another job.
        #expect(try count([failed, [], failed, [try Self.check("lint")], failed]) == 3)
        // Bifrost couldn't read what ran there.
        #expect(try count([failed, nil, failed]) == 1)
    }

    @Test func commitsThatEndAtAnotherHeadSayNothing() throws {
        let commits = try ["1", "2", "3"].map {
            CommitChecks(commit: try R.commit($0), checks: [try Self.check()])
        }
        #expect(CITip.failures(of: ["test"], in: commits, head: try R.commit("c")) == 0)
        #expect(CITip.failures(of: ["test"], in: [], head: try R.commit("c")) == 0)
    }

    // MARK: - The read

    private func commit(_ digit: String, _ nodes: [Any]?, more: Bool = false) -> [String: Any] {
        let contexts: [String: Any] = [
            "nodes": nodes ?? [], "pageInfo": ["hasNextPage": more],
        ]
        let rollup: Any = nodes == nil ? NSNull() : ["state": "FAILURE", "contexts": contexts]
        return [
            "commit": ["oid": String(repeating: digit, count: 40), "statusCheckRollup": rollup]
        ]
    }

    private func answer(
        _ commits: [[String: Any]], errors: [[String: Any]] = []
    ) throws -> Result<[CommitChecks], GitHubError> {
        let pull: [String: Any] = ["commits": ["nodes": commits]]
        return CommitChecksQuery.decode(
            try JSONSerialization.data(withJSONObject: [
                "data": ["repository": ["pullRequest": pull]], "errors": errors,
            ]))
    }

    @MainActor
    @Test func theReadGivesTheJobsOfEachCommit() throws {
        #expect(CommitChecksQuery.query(try R.key("owner-a/repo-a#1")).isRead)
        let run: [String: Any] = [
            "__typename": "CheckRun", "name": "test", "status": "COMPLETED",
            "conclusion": "FAILURE", "databaseId": 11,
            "checkSuite": ["app": ["slug": "github-actions"], "workflowRun": ["databaseId": 5]],
        ]
        let commits = try answer([
            commit("1", [run, ["__typename": "StatusContext"]]), commit("2", nil),
            commit("3", [run], more: true), commit("4", [["__typename": "CheckRun"], 7]),
        ]).get()
        #expect(commits.map(\.isWhole) == [true, true, false, false])
        #expect(commits[0].checks.map(\.name) == ["test"] && commits[1].checks.isEmpty)
        #expect(HeadChecks(checks: commits[0].checks).failedJobs.count == 1)
    }

    @Test func anAnswerWithAnErrorIsNone() throws {
        #expect(throws: GitHubError.badAnswer) {
            try answer([commit("1", [])], errors: [["message": "Not now"]]).get()
        }
        #expect(throws: GitHubError.badAnswer) { try answer([[:]]).get() }
        #expect(throws: GitHubError.badAnswer) { try CommitChecksQuery.decode(Data()).get() }
    }
}
