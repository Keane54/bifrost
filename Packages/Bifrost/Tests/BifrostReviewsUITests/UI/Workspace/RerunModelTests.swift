// Re-run failed as you use it in Checks, on the real RerunFlow and FakeGitHub: what the button
// says before a press, that a press goes to GitHub once, and what becomes of each workflow.
import AppKit
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite("Re-run failed in Checks", .testTimeLimit)
struct RerunModelTests {
    @MainActor
    final class Fixture {
        let workspace: Workspace
        let github = FakeGitHub()
        let turns = PRTurns()
        let flow: RerunFlow
        var page: ReviewPage { workspace.page }
        var model: RerunModel { workspace.page.rerun }

        // Two workflows with a failed job each: test (1011) and lint (1012).
        init() async throws {
            workspace = try Workspace()
            flow = RerunFlow(
                sends: true, github: GitHubClient(access: github), turns: turns,
                now: { Workspace.now })
            workspace.links.rerunner = { [flow] in flow }
            workspace.head.read.checks = HeadChecks(
                rollup: .failing,
                checks: [
                    try CheckLogsTests.check(11, "unit"), try CheckLogsTests.check(12, "style"),
                ], onHead: true)
            show(1011, "test")
            show(1012, "lint")
            showHead([11, 12])
            github.answers[FakeGitHub.rerunKey] = .success(Data())
            page.open(try Workspace.key(1))
            _ = try await page.facts.headRead?.value
        }

        func show(_ run: Int, _ name: String, attempt: Int = 1, isDone: Bool = true) {
            let status = isDone ? "completed" : "in_progress"
            let text = #"{"name":"\#(name)","run_attempt":\#(attempt),"status":"\#(status)"}"#
            github.answers["run \(run)"] = .success(Data(text.utf8))
        }

        // What GitHub says when it's read right before the write.
        func showHead(_ jobs: [Int], head: String = "a") {
            let head = String(repeating: head, count: 40)
            let nodes = jobs.map {
                #"{"__typename":"CheckRun","name":"job","status":"COMPLETED","databaseId":\#($0),"#
                    + #""conclusion":"FAILURE","checkSuite":{"app":{"slug":"github-actions"},"#
                    + #""workflowRun":{"databaseId":\#($0 + 1000)}}}"#
            }.joined(separator: ",")
            let text = #"{"data":{"repository":{"pullRequest":{"state":"OPEN","#
                + #""headRefOid":"\#(head)","isCrossRepository":false,"commits":{"nodes":[{"#
                + #""commit":{"oid":"\#(head)","statusCheckRollup":{"state":"FAILURE","contexts":{"#
                + #""pageInfo":{"hasNextPage":false},"nodes":[\#(nodes)]}}}}]}}}}}"#
            github.answers[HeadQueries.name] = .success(Data(text.utf8))
        }

        // How often GitHub was asked about a workflow.
        var looks: Int {
            github.calls.count {
                if case .fetch(let name) = $0 { name.hasPrefix("run ") } else { false }
            }
        }

        var sent: Int { github.calls.count { if case .write = $0 { true } else { false } } }

        func press() async { await model.press(click: UserClick()) }
    }

    // The button says which workflows it starts, and it's off until they're known.
    @Test func theWorkflowsAreNamedFirst() async throws {
        let f = try await Fixture()
        #expect(f.model.isOffered && !f.model.canPress && f.model.offer == nil)
        await f.press()
        expectEqual(f.sent, 0)
        await f.model.look()
        #expect(f.model.canPress)
        #expect(f.model.note?.contains("test and lint") == true)
        let reads = f.github.calls.count
        await f.model.look()
        expectEqual(f.github.calls.count, reads)
    }

    @Test func namesThatCouldNotBeRead() async throws {
        let f = try await Fixture()
        f.github.answers["run 1012"] = .failure(.timedOut)
        await f.model.look()
        #expect(f.model.couldntLoad && !f.model.canPress)
        f.show(1012, "lint")
        await f.model.look(again: true)
        #expect(!f.model.couldntLoad && f.model.canPress)
    }

    // Two presses in a row while the old checks are still up: one write for each workflow.
    @Test func aPressStartsEachWorkflowOnce() async throws {
        let f = try await Fixture()
        await f.model.look()
        f.github.onWrite = { [weak f] _ in
            guard let f else { return }
            #expect(!f.model.canPress)
            expectEqual(f.model.lines.last?.state, f.sent == 1 ? .waiting : .starting)
            await f.press()
        }
        await f.press()
        expectEqual(f.sent, 2)
        expectEqual(f.model.lines.map(\.state), [.started, .started])
        expectEqual(f.model.lines.map(\.name), ["test", "lint"])
        #expect(!f.model.canPress && f.model.note == nil)
        await f.press()
        expectEqual(f.sent, 2)
        // The new jobs say how it is from then on.
        f.workspace.head.read.checks.checks = [
            HeadCheck(
                name: "unit", outcome: .running,
                source: .actions(
                    job: try #require(JobID(21)), run: try #require(RunID(1011))))
        ]
        await f.workspace.poll()
        #expect(f.model.lines.isEmpty && !f.model.isOffered)
    }

    // One is refused. What GitHub says is there to read, and only that one can go again.
    @Test func eachWorkflowHasItsOwnResult() async throws {
        let f = try await Fixture()
        await f.model.look()
        let no = GitHubError.refused("Resource not accessible (HTTP 403)")
        f.github.queued[FakeGitHub.rerunKey] = [.failure(no)]
        await f.press()
        expectEqual(f.model.lines.map(\.state), [.notStarted, .started])
        expectEqual(f.model.lines.first?.detail, no.message)
        expectEqual(f.model.offer?.runs.map(\.name), ["test"])
        #expect(f.model.canPress)
    }

    // Nobody knows whether GitHub has it, so nothing can be pressed until that's clear.
    @Test func noAnswer() async throws {
        let f = try await Fixture()
        await f.model.look()
        f.github.answers[FakeGitHub.rerunKey] = .failure(.timedOut)
        await f.press()
        expectEqual(f.sent, 1)
        expectEqual(f.model.lines.map(\.state), [.unsure, .notStarted])
        #expect(!f.model.canPress && f.model.note == nil)
        f.show(1011, "test", attempt: 2, isDone: false)
        await f.flow.check()
        expectEqual(f.model.lines.map(\.state), [.started, .notStarted])
        expectEqual(f.model.offer?.runs.map(\.name), ["lint"])
        #expect(f.model.canPress && f.sent == 1)
    }

    // A commit came in between, which the window hasn't seen yet.
    @Test func aNewerCommit() async throws {
        let f = try await Fixture()
        await f.model.look()
        f.showHead([31], head: "b")
        let reads = Recorder<Int>()
        let head = f.workspace.links.head
        f.workspace.links.head = {
            reads.record(1)
            return try await head($0)
        }
        await f.press()
        #expect(f.sent == 0 && f.model.lines.isEmpty)
        expectEqual(f.model.hold, RerunResult.Hold.changed.message)
        // The window looks again by itself.
        _ = try await f.page.facts.headRead?.value
        expectEqual(reads.values.count, 1)
        f.workspace.head.read.head = try #require(CommitID(String(repeating: "b", count: 40)))
        await f.workspace.poll()
        #expect(f.model.hold == nil)
    }

    // GitHub closes a workflow a little after its last job, and nothing else says when.
    @Test func aWorkflowThatClosesLateIsReadAgain() async throws {
        let f = try await Fixture()
        let clock = f.workspace.clock
        let others = clock.sleeperCount
        f.show(1011, "test", isDone: false)
        await f.model.look()
        #expect(f.model.unsettled != nil && f.model.offer?.runs.map(\.name) == ["lint"])
        let settling = Task { await f.model.settle() }
        await clock.waitForSleepers(others + 1)
        // Only the one that's still open, and an answer that didn't come isn't the end of it.
        f.github.queued["run 1011"] = [.failure(.timedOut)]
        clock.advance(by: RerunModel.waits[0])
        await clock.waitForSleepers(others + 1)
        expectEqual(f.looks, 3)
        f.show(1011, "test")
        clock.advance(by: RerunModel.waits[1])
        await settling.value
        expectEqual(f.looks, 4)
        #expect(f.model.canPress && f.model.unsettled == nil)
        expectEqual(f.model.offer?.runs.map(\.name), ["test", "lint"])
    }

    // One that never closes is read a few times and then left alone.
    @Test func itStopsLooking() async throws {
        let f = try await Fixture()
        let clock = f.workspace.clock
        let others = clock.sleeperCount
        f.show(1011, "test", isDone: false)
        f.show(1012, "lint", isDone: false)
        await f.model.look()
        let settling = Task { await f.model.settle() }
        for wait in RerunModel.waits {
            await clock.waitForSleepers(others + 1)
            clock.advance(by: wait)
        }
        await settling.value
        expectEqual(f.looks, 2 + 2 * RerunModel.waits.count)
        #expect(!f.model.canPress && clock.sleeperCount == others)
    }

    // Checks is still there behind another view, and nothing is read for it then.
    @Test func itOnlyLooksWhileChecksShows() async throws {
        let f = try await Fixture()
        let clock = f.workspace.clock
        f.show(1011, "test", isDone: false)
        f.show(1012, "lint", isDone: false)
        let review = f.workspace.window()
        defer { review.window.close() }
        func pass(_ time: Duration) async {
            for _ in 0..<20 {
                review.window.layoutIfNeeded()
                await Task.yield()
                clock.advance(by: time)
            }
        }
        await review.settle { f.model.unsettled != nil && f.looks == 2 }
        await pass(.seconds(60))
        expectEqual(f.looks, 2)
        f.page.section = .checks
        await review.settle {
            clock.advance(by: RerunModel.waits[0])
            return f.looks >= 4
        }
        f.page.section = .overview
        await pass(.zero)
        let looks = f.looks
        await pass(.seconds(60))
        expectEqual(f.looks, looks)
        // It starts over when you come back.
        f.show(1011, "test")
        f.show(1012, "lint")
        f.page.section = .checks
        await review.settle {
            clock.advance(by: RerunModel.waits[0])
            return f.model.canPress
        }
    }

    // The checks say it themselves when one of those ends.
    @Test func aRunningJobIsNotWaitedFor() async throws {
        let f = try await Fixture()
        f.show(1011, "test", isDone: false)
        f.workspace.head.read.checks.checks.append(
            HeadCheck(
                name: "unit 2", outcome: .running,
                source: .actions(
                    job: try #require(JobID(13)), run: try #require(RunID(1011)))))
        await f.workspace.poll()
        await f.model.look()
        #expect(f.model.unsettled == nil && f.model.offer?.runs.map(\.name) == ["lint"])
    }

    // It was started again, and what was read of it is about the attempt before.
    @Test func anotherAttemptIsReadAgain() async throws {
        let f = try await Fixture()
        await f.model.look()
        expectEqual(f.model.offer?.runs.map(\.name), ["test", "lint"])
        let failed = f.workspace.head.read.checks.checks
        f.show(1011, "test", attempt: 2, isDone: false)
        f.workspace.head.read.checks.checks.append(
            HeadCheck(
                name: "unit 2", outcome: .running,
                source: .actions(
                    job: try #require(JobID(13)), run: try #require(RunID(1011)))))
        await f.workspace.poll()
        // Its button would only be refused, also before the workflow has been read again.
        expectEqual(f.model.offer?.runs.map(\.name), ["lint"])
        // It failed once more, and GitHub hasn't closed it yet.
        f.workspace.head.read.checks.checks = [
            HeadCheck(
                name: "unit", outcome: .failed("FAILURE"),
                source: .actions(
                    job: try #require(JobID(21)), run: try #require(RunID(1011)))), failed[1],
        ]
        await f.workspace.poll()
        await f.model.look()
        expectEqual(f.looks, 3)
        expectEqual(f.model.offer?.runs.map(\.name), ["lint"])
    }

    @Test func whileOtherJobsStillRun() async throws {
        let f = try await Fixture()
        f.show(1011, "test", isDone: false)
        f.show(1012, "lint", isDone: false)
        await f.model.look()
        #expect(!f.model.canPress && f.model.note != nil)
        f.workspace.links.rerunner = nil
        #expect(!f.model.isOffered && !f.model.canPress)
    }
}
