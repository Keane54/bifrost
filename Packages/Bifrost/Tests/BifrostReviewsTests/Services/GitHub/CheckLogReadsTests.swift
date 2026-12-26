// The reads behind the log of a failed check: the job, then the log of the step that failed. The
// fake GitHub answers by the name of the read, and the clone is a repository on this Mac.
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the log of a failed check", .testTimeLimit)
struct CheckLogReadsTests {
    private static let steps = """
        [{"name":"Set up job","number":1,"conclusion":"success"},
         {"name":"unit tests","number":4,"conclusion":"failure"},
         {"name":"Clean up","number":9,"conclusion":"skipped"}]
        """

    private func job(
        steps: String = steps, head: CommitID? = nil
    ) -> Result<Data, GitHubError> {
        let head = head?.hex ?? String(repeating: "a", count: 40)
        return .success(
            Data(
                """
                {"id":101,"workflow_name":"test","run_attempt":2,"head_sha":"\(head)",
                 "started_at":"2026-11-04T09:00:00Z","completed_at":"2026-11-04T09:01:12Z",
                 "steps":\(steps)}
                """.utf8))
    }

    private func reader(_ github: FakeGitHub, _ w: CIWorld) -> OpenPRReader {
        OpenPRReader(
            github: GitHubClient(access: github), repos: w.repos, files: w.store.files)
    }

    private func read(
        _ answers: [String: Result<Data, GitHubError>], _ github: FakeGitHub = FakeGitHub()
    ) async throws -> CheckLog {
        github.answers = answers
        let w = try await CIWorld(try await .fresh())
        let job = try #require(JobID(101))
        let answer: Result<CheckLog, any Error>
        do { answer = .success(try await reader(github, w).log(w.pr, job: job)) } catch {
            answer = .failure(error)
        }
        await w.end()
        return try answer.get()
    }

    @Test func theLogOfTheStepThatFailedIsRead() async throws {
        let github = FakeGitHub()
        let token = "npm_" + String(repeating: "a", count: 36)
        let log = try await read(
            ["job 101": job(), "step-log 101 4": .success(Data("one \(token)\n".utf8))], github)
        expectEqual(github.calls, [.fetch("job 101"), .fetch("step-log 101 4")])
        #expect(log.step == "unit tests" && log.job.workflow == "test" && log.job.time == 72)
        #expect(log.text?.lines == ["one ***"] && log.text?.hidden == 1)
        // The clone doesn't have the commit, so nobody can say which files there were.
        #expect(!log.knewFiles)
    }

    // The clone says which files the repository has, so the path of the log is known for one.
    @Test func aPathInTheLogIsPlacedInTheRepository() async throws {
        let w = try await CIWorld(try await .fresh())
        try await w.repos.clones.ensureClone(w.pr.repo)
        let text = "/home/runner/work/x/x/\(CIWorld.app)(3,14): error TS2304: No name 'rate'."
        let github = FakeGitHub(answers: [
            "job 101": job(head: w.head), "step-log 101 4": .success(Data(text.utf8)),
        ])
        let log = try await reader(github, w).log(w.pr, job: try #require(JobID(101)))
        #expect(log.knewFiles)
        #expect(log.text?.reason?.file == CIWorld.app && log.text?.reason?.line == 3)
        await w.end()
    }

    // With no step that says it failed it's the log of the whole job, and a job without steps
    // never had one.
    @Test func aJobWithNoFailedStep() async throws {
        let steps = #"[{"name":"build","number":1,"conclusion":"cancelled"}]"#
        let log = try await read(
            ["job 101": job(steps: steps), "job-log 101": .success(Data("cut off".utf8))])
        #expect(log.step == nil && log.text?.lines == ["cut off"])
        let none = try await read(["job 101": job(steps: "[]")])
        #expect(none.body == .none)
    }

    @Test(arguments: ["gh: Gone (HTTP 410)", "gh: Not Found (HTTP 404)"])
    func aLogThatGitHubHasNoMore(_ line: String) async throws {
        let log = try await read(["job 101": job(), "step-log 101 4": .failure(.refused(line))])
        #expect(log.body == .gone && log.step == "unit tests")
    }

    // Another refusal can be a limit, so it's one to try again.
    @Test func whatElseGoesWrongIsAnError() async throws {
        let limit = GitHubError.refused("gh: API rate limit exceeded (HTTP 403)")
        await #expect(throws: limit) {
            _ = try await read(["job 101": job(), "step-log 101 4": .failure(limit)])
        }
        await #expect(throws: GitHubError.badAnswer) {
            _ = try await read(["job 101": .success(Data("[]".utf8))])
        }
    }
}
