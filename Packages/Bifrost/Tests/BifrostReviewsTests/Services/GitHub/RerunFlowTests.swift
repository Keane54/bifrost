// The click on Re-run failed (docs/behaviour/reviews.md, "Re-running failed checks") on
// FakeGitHub: what's read before a write, a refusal, a write without an answer, a commit in
// between and two clicks. No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
private final class World {
    var busy = false
    var now = Rows.now
    // Every run as GitHub has it: how often it has gone, and whether it's done.
    var runs: [Int: (attempt: Int, isDone: Bool)] = [21: (1, true), 22: (1, true), 23: (1, true)]
}

@MainActor
private struct Fixture {
    let github = FakeGitHub()
    let world = World()
    let polls = Recorder<Int>()
    let pauses = Recorder<Int>()
    let lines = Recorder<String>()
    let log = TestLog()
    let turns = PRTurns()
    let flow: RerunFlow
    let pr: PRKey

    init(sends: Bool = true) throws {
        let (world, polls, pauses, lines) = (world, polls, pauses, lines)
        flow = RerunFlow(
            sends: sends, github: GitHubClient(access: github), turns: turns,
            busy: { _ in world.busy }, pause: { pauses.record(1) }, ended: { polls.record(1) },
            eventLine: { lines.record($0) }, log: log.writer, now: { world.now })
        pr = try Rows.key("Owner-A/Repo-A#7")
        show()
        // GitHub takes each one, and its run goes again.
        github.answers[FakeGitHub.rerunKey] = .success(Data())
        github.onWrite = { [world, github, self] write in
            guard case .rerunFailedJobs(_, let run, _) = write,
                case .success? = github.answers[FakeGitHub.rerunKey]
            else { return }
            world.runs[run.value] = (2, false)
            showRuns()
        }
    }

    // What the fresh read shows: the failed jobs 11, 12 and 13 of the runs 21, 22 and 23.
    func show(head: Character = "a", jobs: [Int] = [11, 12, 13]) {
        let hub = Hub(jobs: jobs.map { Hub.Job(id: $0, run: $0 % 10 + 20) })
        if let head = CommitID(String(repeating: head, count: 40)) {
            github.answers[HeadQueries.name] = .success(hub.answer(head, base: head))
        }
        showRuns()
    }

    func showRuns() {
        for (id, run) in world.runs {
            let status = run.isDone ? "completed" : "queued"
            let text = #"{"name":"w\#(id)","run_attempt":\#(run.attempt),"status":"\#(status)"}"#
            github.answers["run \(id)"] = .success(Data(text.utf8))
        }
    }

    func offer(_ jobs: [Int] = [11, 12, 13]) throws -> RerunOffer {
        RerunOffer(
            head: try Rows.commit("a"),
            runs: try jobs.map {
                RerunOffer.Run(
                    id: try #require(RunID($0 % 10 + 20)), name: "w\($0 % 10 + 20)",
                    jobs: [try #require(JobID($0))])
            })
    }

    func click(_ jobs: [Int] = [11, 12, 13]) async throws {
        await flow.rerun(pr, try offer(jobs), click: UserClick())
    }

    // The runs that a write went for.
    var sent: [Int] {
        github.calls.compactMap {
            if case .write(.rerunFailedJobs(_, let run, _)) = $0 { run.value } else { nil }
        }
    }

    func state(_ run: Int) throws -> RerunResult.State? {
        flow.results[pr]?.states[try #require(RunID(run))]
    }
}

@MainActor
@Suite("the write of Re-run failed", .testTimeLimit)
struct RerunFlowTests {
    // The head first, then each run and its one write, with a pause between two writes.
    @Test func eachWorkflowIsStartedOnce() async throws {
        let f = try Fixture()
        try await f.click()
        expectEqual(f.sent, [21, 22, 23])
        expectEqual(
            f.github.calls.prefix(3),
            [
                .read(HeadQueries.name), .fetch("run 21"),
                .write(
                    .rerunFailedJobs(
                        f.pr.repo, try #require(RunID(21)), by: .click(UserClick()))),
            ])
        for run in [21, 22, 23] { try expectEqual(f.state(run), .started) }
        #expect(f.pauses.values.count == 2 && f.polls.values.count == 1)
        expectEqual(f.lines.values.count, 3)
        #expect(f.flow.running.isEmpty && !f.turns.isTaken(f.pr) && f.log.problems.isEmpty)
    }

    // GitHub says no to one. That's its own result, and the others go on.
    @Test func aRefusalIsOnlyForThatWorkflow() async throws {
        let f = try Fixture()
        let no = GitHubError.refused("Must have admin rights to Repository. (HTTP 403)")
        f.github.queued[FakeGitHub.rerunKey] = [.success(Data()), .failure(no), .success(Data())]
        try await f.click()
        expectEqual(f.sent, [21, 22, 23])
        try expectEqual(f.state(21), .started)
        try expectEqual(f.state(22), .notStarted(.failed(no)))
        try expectEqual(f.state(23), .started)
        #expect(f.lines.values.count == 2 && f.log.problems.count <= 1)
    }

    // No answer, but the run has gone again, so it did get there and the next one goes.
    @Test func aWriteWithoutAnAnswerThatLanded() async throws {
        let f = try Fixture()
        f.github.queued[FakeGitHub.rerunKey] = [.failure(.timedOut)]
        try await f.click([11, 12])
        expectEqual(f.sent, [21, 22])
        try expectEqual(f.state(21), .started)
        #expect(!f.flow.isInDoubt(f.pr))
    }

    // No answer and nothing to see of it: nothing goes after it, and it's never sent again. Polls
    // and clicks only look, until one of them finds it or half a minute has passed.
    @Test(arguments: [true, false]) func aWriteInDoubtIsNeverSentAgain(lands: Bool) async throws {
        let f = try Fixture()
        f.github.onWrite = nil
        f.github.answers[FakeGitHub.rerunKey] = .failure(.timedOut)
        try await f.click()
        expectEqual(f.sent, [21])
        try expectEqual(f.state(21), .unsure)
        try expectEqual(f.state(22), .notStarted(.stopped))
        try expectEqual(f.state(23), .notStarted(.stopped))
        #expect(f.flow.isInDoubt(f.pr) && f.log.problems.count == 1)
        f.github.answers[FakeGitHub.rerunKey] = .success(Data())
        try await f.click()
        await f.flow.check()
        try #expect(f.sent == [21] && f.state(21) == .unsure)
        // Somebody deleted the run, say, and then no answer about it ever comes.
        f.github.answers["run 21"] = .failure(.refused("gh: Not Found (HTTP 404)"))
        await f.flow.check()
        #expect(f.flow.isInDoubt(f.pr))
        if lands {
            f.world.runs[21] = (2, true)
            f.showRuns()
        }
        f.world.now += Submission.settleTime
        await f.flow.check()
        #expect(!f.flow.isInDoubt(f.pr))
        try expectEqual(f.state(21), lands ? .started : .notStarted(.failed(.timedOut)))
        #expect(f.sent == [21] && f.lines.values.count == (lands ? 1 : 0))
    }

    // A commit came in between, or one of the jobs has run again already.
    @Test func otherChecksThanTheOnesOnTheScreenSendNothing() async throws {
        let f = try Fixture()
        f.show(head: "b")
        try await f.click()
        expectEqual(f.flow.results[f.pr]?.hold, .changed)
        f.show(jobs: [11, 12, 33])
        try await f.click()
        expectEqual(f.flow.results[f.pr]?.hold, .changed)
        f.github.answers[HeadQueries.name] = .failure(.timedOut)
        try await f.click()
        expectEqual(f.flow.results[f.pr]?.hold, .failed(.timedOut))
        #expect(f.sent.isEmpty && f.polls.values.isEmpty)
    }

    // The second click comes while the first one's write is on its way, and another right after,
    // when the checks on the screen are still the old ones.
    @Test func twoClicksStartItOnce() async throws {
        let f = try Fixture()
        let onWrite = f.github.onWrite
        f.github.onWrite = { write in
            await onWrite?(write)
            try? await f.click([11])
        }
        try await f.click([11])
        expectEqual(f.sent, [21])
        // The one in between took nothing away from what became of the first.
        #expect(f.flow.results[f.pr]?.hold == nil)
        try expectEqual(f.state(21), .started)
        try await f.click([11])
        expectEqual(f.sent, [21])
        try expectEqual(f.state(21), .notStarted(.running))
    }

    // An agent fixes CI, a review of yours goes out, or either starts during the read.
    @Test func otherWorkOnThePullRequestSendsNothing() async throws {
        let f = try Fixture()
        f.world.busy = true
        try await f.click()
        expectEqual(f.flow.results[f.pr]?.hold, .busy)
        f.world.busy = false
        await f.turns.take(f.pr)
        try await f.click()
        f.turns.give(f.pr)
        expectEqual(f.flow.results[f.pr]?.hold, .busy)
        #expect(f.github.calls.isEmpty)
        f.github.onRead = { [world = f.world] _ in world.busy = true }
        try await f.click()
        expectEqual(f.flow.results[f.pr]?.hold, .busy)
        #expect(f.sent.isEmpty)
    }

    @Test func aRunThatStillGoesIsLeftAlone() async throws {
        let f = try Fixture()
        f.world.runs[21] = (1, false)
        f.showRuns()
        f.github.answers["run 22"] = .failure(.timedOut)
        try await f.click()
        expectEqual(f.sent, [23])
        try expectEqual(f.state(21), .notStarted(.running))
        try expectEqual(f.state(22), .notStarted(.failed(.timedOut)))
    }

    @Test func aBuildThatOnlyReadsSendsNothing() async throws {
        let f = try Fixture(sends: false)
        try await f.click()
        #expect(f.github.calls.isEmpty && f.flow.results[f.pr]?.hold == .switchedOff)
    }

    // The jobs of one workflow go together, and what an agent can't re-run isn't offered.
    @Test func whatIsOffered() throws {
        func check(_ job: Int, _ run: Int, _ end: String = "FAILURE") throws -> HeadCheck {
            HeadCheck(
                name: "job", outcome: .failed(end),
                source: .actions(job: try #require(JobID(job)), run: try #require(RunID(run))))
        }
        let checks = HeadChecks(checks: [
            try check(13, 22), try check(12, 21), try check(11, 21),
            try check(14, 23, "ACTION_REQUIRED"),
            HeadCheck(name: "other", outcome: .failed("ERROR"), source: .status),
        ])
        let jobs = RerunOffer.jobs(checks)
        expectEqual(jobs.map(\.run.value), [21, 22])
        expectEqual(jobs.map { $0.jobs.map(\.value) }, [[11, 12], [13]])
    }
}
