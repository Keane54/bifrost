// The read of the logs of the failed Actions jobs of a CI round. The fake GitHub answers by the
// name of the read, so no gh runs.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private func check(_ job: Int, run: Int = 9) throws -> HeadCheck {
    HeadCheck(
        name: "job \(job)", outcome: .failed("FAILURE"),
        source: .actions(job: try #require(JobID(job)), run: try #require(RunID(run))))
}

private func logs(for jobs: [Int]) -> [String: Result<Data, GitHubError>] {
    Dictionary(
        uniqueKeysWithValues: jobs.map {
            ("job-log \($0)", .success(Data("\u{1B}[31mlog \($0)\u{1B}[0m\n".utf8)))
        })
}

// The job first, for the step that failed, and with no answer to that the log of all of it.
private func reads(_ jobs: ClosedRange<Int>) -> [FakeGitHub.Call] {
    jobs.flatMap { [.fetch("job \($0)"), .fetch("job-log \($0)")] }
}

// A job whose step with the number failed, or none of its steps. One always runs after it.
private func job(failed number: Int?) -> Result<Data, GitHubError> {
    var steps = [#"{"name":"Clean up","number":9,"conclusion":"success"}"#]
    if let number {
        steps.insert(#"{"name":"tests","number":\#(number),"conclusion":"failure"}"#, at: 0)
    }
    let head = String(repeating: "a", count: 40)
    let text = #"{"id":101,"head_sha":"\#(head)","steps":[\#(steps.joined(separator: ","))]}"#
    return .success(Data(text.utf8))
}

@MainActor
@Suite("the logs of the failed jobs", .testTimeLimit)
struct CILogsTests {
    // No clone is there, so no path in a log is known for a file.
    private func read(
        _ jobs: [HeadCheck], _ fake: FakeGitHub, keep: Int = CILog.keptBytes
    ) async throws -> [JobLog] {
        let repos = try RepoFixture()
        defer { repos.folder.remove() }
        let reader = CheckLogReader(github: GitHubClient(access: fake), repos: repos.store)
        return await CILogs.read(
            jobs, pr: try #require(PRKey(text: "Owner-A/Repo-A#7")), reader: reader, keep: keep)
    }

    @Test func atMostFiveJobsAreRead() async throws {
        let ids = [107, 101, 105, 103, 102, 106, 104]
        let fake = FakeGitHub(answers: logs(for: ids))
        let result = try await read(
            try ids.map { try check($0) }
                + [HeadCheck(name: "lint", outcome: .failed("x"), source: .status)], fake)
        expectEqual(result.map(\.check.job?.value), [101, 102, 103, 104, 105, 106, 107])
        expectEqual(fake.calls, reads(101...105))
        expectEqual(result.prefix(5).map(\.text), (101...105).map { "log \($0)\n" })
        #expect(result.prefix(5).allSatisfy { $0.missing == nil && !$0.cut })
        let late = result.suffix(2)
        expectEqual(late.map(\.missing), ["not read", "not read"])
        #expect(late.allSatisfy { $0.text == nil && !$0.cut })
        expectEqual(CILogs.maxJobs, 5)
    }

    @Test func eachJobIsReadOnce() async throws {
        let fake = FakeGitHub(answers: logs(for: [101]))
        let result = try await read([try check(101), try check(101, run: 10)], fake)
        expectEqual(result.count, 1)
        expectEqual(fake.calls, reads(101...101))
    }

    @Test func aRefusedReadGivesGone() async throws {
        var answers = logs(for: [104])
        answers["job-log 101"] = .failure(.refused("gh: Not Found (HTTP 404)"))
        answers["job-log 102"] = .failure(.badAnswer)
        answers["job-log 103"] = .failure(.timedOut)
        let fake = FakeGitHub(answers: answers)
        let result = try await read(try [101, 102, 103, 104].map { try check($0) }, fake)
        expectEqual(result.map(\.missing), ["gone", "too large", "unreadable", nil])
        expectEqual(result.map(\.text), [nil, nil, nil, "log 104\n"])
        expectEqual(result.map(\.later), [nil, nil, .timedOut, nil])
        expectEqual(fake.calls, reads(101...104))
        let other = FakeGitHub(answers: ["job-log 101": .failure(.notLoggedIn)])
        let one = try await read([try check(101)], other)
        #expect(one.first?.missing == "unreadable" && one.first?.later == nil)
    }

    // Only a job that GitHub doesn't have any more is gone. A limit passes and no rights don't, so
    // a round can wait for the first one.
    @Test func aRefusalSaysWhetherALaterReadCanWork() async throws {
        let limit = GitHubError.refused("gh: API rate limit exceeded (HTTP 403)")
        let fake = FakeGitHub(answers: [
            "job-log 101": .failure(limit),
            "job-log 102": .failure(.refused("gh: Must have admin rights (HTTP 403)")),
            "job-log 103": .failure(.refused("gh: Gone (HTTP 410)")),
        ])
        let result = try await read(try [101, 102, 103].map { try check($0) }, fake)
        expectEqual(result.map(\.missing), ["unreadable", "unreadable", "gone"])
        expectEqual(result.map(\.later), [limit, nil, nil])
    }

    // The agent starts from what the step that failed printed, without the times, and from the
    // reason in it. A step that names neither a reason nor another file gets the log of the whole
    // job beside its own, as an earlier step can be why.
    @Test func theLogOfTheStepSaysWhy() async throws {
        let time = "2026-11-04T09:00:00.1234567Z "
        let why = "\(time)Run the tests\n\(time) FAIL  a.test.ts > adds the tax\n"
            + "\(time)AssertionError: expected 1 to be 2\n"
        let fake = FakeGitHub(
            answers: logs(for: [103, 104]).merging([
                "job 101": job(failed: 4), "step-log 101 4": .success(Data(why.utf8)),
                "job 102": job(failed: 4),
                "step-log 102 4": .success(Data("2 tests failed, report: out/unit.xml".utf8)),
                "job 103": job(failed: 4), "step-log 103 4": .success(Data("it broke\n".utf8)),
                "job 104": job(failed: nil),
            ]) { $1 })
        let result = try await read(try [101, 102, 103, 104].map { try check($0) }, fake)
        expectEqual(
            fake.calls,
            [
                "job 101", "step-log 101 4", "job 102", "step-log 102 4", "job 103",
                "step-log 103 4", "job-log 103", "job 104", "job-log 104",
            ].map(FakeGitHub.Call.fetch))
        expectEqual(result.map(\.step), ["tests", "tests", "tests", nil])
        expectEqual(result.map(\.jobText), [nil, nil, "log 103\n", nil])
        expectEqual(result.map(\.pointsTo), [nil, "out/unit.xml", nil, nil])
        let reason = try #require(result.first?.reason)
        #expect(reason.test == "adds the tax" && reason.lines.lowerBound == 1)
        expectEqual(reason.message, "AssertionError: expected 1 to be 2")
        #expect(result.dropFirst().allSatisfy { $0.reason == nil })
        expectEqual(
            result.map(\.text),
            [
                why.replacing(time, with: ""), "2 tests failed, report: out/unit.xml\n",
                "it broke\n", "log 104\n",
            ])
    }

    // With no answer about the job, or none for the step, it's the log of all of it. When GitHub
    // didn't answer at all it isn't asked again, and a whole log that's gone takes nothing from
    // the one of the step.
    @Test func aStepWithoutALogGetsTheWholeOne() async throws {
        let gone = Result<Data, GitHubError>.failure(.refused("gh: Not Found (HTTP 404)"))
        let fake = FakeGitHub(
            answers: logs(for: [101, 102, 103, 104]).merging([
                "job 101": .success(Data("[]".utf8)), "job 102": job(failed: 4),
                "step-log 102 4": gone, "job 103": job(failed: 4),
                "step-log 103 4": .failure(.timedOut), "job 104": .failure(.notLoggedIn),
                "job 105": job(failed: 4), "step-log 105 4": .success(Data("it broke".utf8)),
                "job-log 105": gone,
            ]) { $1 })
        let result = try await read(try (101...105).map { try check($0) }, fake)
        expectEqual(result.map(\.text), ["log 101\n", "log 102\n", nil, nil, "it broke\n"])
        expectEqual(result.map(\.missing), [nil, nil, "unreadable", "unreadable", nil])
        expectEqual(result.map(\.later), [nil, nil, .timedOut, nil, nil])
        #expect(result.allSatisfy { $0.step == ($0.check.job?.value == 105 ? "tests" : nil) })
        for job in [103, 104] { #expect(!fake.calls.contains(.fetch("job-log \(job)"))) }
    }

    // A cancel in the fifth read leaves no entry for the jobs after it, also no "not read" one.
    @Test func aCancelStopsTheReads() async throws {
        let ids = Array(101...107)
        let fake = FakeGitHub(answers: logs(for: ids))
        let jobs = try ids.map { try check($0) }
        let task = Task { try await read(jobs, fake) }
        fake.onRead = { name in if name == "job-log 105" { task.cancel() } }
        let result = try await ended(task)
        expectEqual(result.map(\.check.job?.value), Array(101...105))
        #expect(result.allSatisfy { $0.missing == nil })
        expectEqual(fake.calls, reads(101...105))
    }

    @Test func aCutLogKeepsItsFlag() async throws {
        let big = Data(String(repeating: "line\n", count: 100).utf8)
        let fake = FakeGitHub(answers: ["job-log 101": .success(big)])
        let result = try await read([try check(101)], fake, keep: 100)
        expectEqual(result.first?.cut, true)
        expectEqual(result.first?.text?.hasPrefix(CILog.cutNote), true)
    }

    // A token that the job made itself, so GitHub doesn't know it. Here a colour starts in the
    // middle of it, it's where a long log is cut, and it's in the reason of a failed step.
    @Test func theAgentNeverGetsASecret() async throws {
        let token = "npm_" + String(repeating: "a", count: 36)
        let coloured = "npm_\u{1B}[31m" + String(repeating: "a", count: 36) + "\u{1B}[0m"
        let half = "x " + token + String(repeating: " ", count: 480)
        let step = "--- FAIL: TestPush (0.10s)\n    push failed with \(coloured)\n"
        let fake = FakeGitHub(answers: [
            "job-log 101": .success(Data("key \(coloured)\npush https://u:hunter2@h.test\n".utf8)),
            "job-log 102": .success(Data(half.utf8)),
            "job 103": job(failed: 4), "step-log 103 4": .success(Data(step.utf8)),
        ])
        let result = try await read(try [101, 102, 103].map { try check($0) }, fake, keep: 500)
        expectEqual(result.first?.text, "key ***\npush https://u:***@h.test\n")
        #expect(result[1].cut == false && result[1].text?.hasPrefix("x ***") == true)
        expectEqual(result[2].reason?.message, "push failed with ***")
        expectEqual(result[2].text, "--- FAIL: TestPush (0.10s)\n    push failed with ***\n")
    }
}
