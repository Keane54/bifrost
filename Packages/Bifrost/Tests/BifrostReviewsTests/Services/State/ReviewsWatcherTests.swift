import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The Reviews watcher (docs/behaviour/reviews.md, "The watcher"): the polls on the manual clock,
// the marks of the first turn-on, the notifications, the pauses, the rows that an approval holds,
// the Reviewed and Closed rows and the health events. Each test uses the FakeGitHub, a Reviews
// folder in a temporary folder and a notifier that shows nothing. No test reaches GitHub.

// The wall time of the tests. It moves with the manual clock.
@MainActor
private final class Wall {
    // 2026-11-10 12:00:00 UTC, after the request times of the poll fixture.
    var date = Date(timeIntervalSince1970: 1_794_312_000)
}

private let viewerKey = "owner-a/repo-b#101"
private let approvedKey = "owner-a/repo-b#102"

// A poll answer where the viewer asked for a review of #101 again, after the first sight. ci is
// the state of the checks of its head commit, and pending is the ID of a pending review of the
// viewer on it.
private func againAnswer(
    ci: String = "SUCCESS", pending: String? = nil, draft: Bool = false
) throws -> Data {
    try FixtureFiles.edited("poll-basic") { root in
        editPR(&root, list: "toReview", number: 101) { pr in
            var events = (pr["timelineItems"] as? [String: Any]) ?? [:]
            var nodes = (events["nodes"] as? [[String: Any]]) ?? []
            nodes.append([
                "createdAt": "2026-11-10T12:30:00Z",
                "requestedReviewer": ["__typename": "User", "login": "viewer-a"],
            ])
            events["nodes"] = nodes
            pr["timelineItems"] = events
            pr["isDraft"] = draft
            var commits = pr["commits"] as? [String: Any] ?? [:]
            var items = commits["nodes"] as? [[String: Any]] ?? []
            var commit = items.first?["commit"] as? [String: Any] ?? [:]
            var rollup = commit["statusCheckRollup"] as? [String: Any] ?? [:]
            rollup["state"] = ci
            commit["statusCheckRollup"] = rollup
            items = [["commit": commit]]
            commits["nodes"] = items
            pr["commits"] = commits
            if let pending { pr["pendingReviews"] = ["nodes": [["id": pending]]] }
        }
    }
}

// A poll answer with no request for the PR of the number, as after a review of the viewer.
private func droppedAnswer(_ number: Int = 102) throws -> Data {
    try FixtureFiles.edited("poll-basic") { root in
        edit(&root, list: "toReview") { search in
            var nodes = search["nodes"] as? [[String: Any]] ?? []
            nodes.removeAll { $0["number"] as? Int == number }
            search["nodes"] = nodes
        }
    }
}

// The same after your review of PR 101, which GitHub then lists as reviewed by you.
private func reviewedAnswer(at time: Date) throws -> Data {
    let key = try #require(PRKey(text: viewerKey))
    var root = try #require(
        JSONSerialization.jsonObject(with: droppedAnswer(key.number)) as? [String: Any])
    let you = ["login": "viewer-a"]
    let commit = ["oid": String(repeating: "1", count: 40)]
    let review: [String: Any] = [
        "author": you, "commit": commit, "state": "COMMENTED",
        "submittedAt": time.formatted(.iso8601),
    ]
    let pull: [String: Any] = [
        "number": key.number, "title": "Fix the parser", "state": "OPEN",
        "author": ["login": "author-a"], "updatedAt": time.formatted(.iso8601),
        "repository": ["name": key.repo.name, "owner": ["login": key.repo.owner]],
        "headRefOid": commit["oid"] ?? "", "recentCommits": ["nodes": [["commit": commit]]],
        "latestOpinionatedReviews": ["nodes": []], "latestReviews": ["nodes": [review]],
    ]
    edit(&root, list: "reviewed") { $0["nodes"] = [pull] }
    return try JSONSerialization.data(withJSONObject: root)
}

// A PR of poll-reviewed.json, where every PR is in owner-a/repo-d: 301 to 306 are open and
// reviewed (306 also asks for your review again), 308 closed and 307 merged.
private func reviewedKey(_ number: Int) throws -> PRKey {
    try #require(PRKey(text: "owner-a/repo-d#\(number)"))
}

// The PRs that the approvals of a test hold.
@MainActor
private final class Held {
    var keys: Set<PRKey> = []
}

// GitHub of the tests that holds each read at a gate until the test opens it.
@MainActor
private final class HeldGitHub: GitHubAccess {
    let inner: FakeGitHub
    let gate = TestGate()

    init(_ inner: FakeGitHub, holding: Bool) {
        self.inner = inner
        if !holding { gate.openAll() }
    }

    @MainActor func read(_ query: GitHubQuery) async throws(GitHubError) -> Data {
        await gate.pass()
        return try await inner.read(query)
    }

    @MainActor func write(_ write: GitHubWrite) async throws(GitHubError) -> Data {
        try await inner.write(write)
    }

    @MainActor func fetch(_ read: GitHubRead) async throws(GitHubError) -> Data {
        throw .refused("No fetch in this test.")
    }

    @MainActor func scopes() async throws(GitHubError) -> GitHubScopes? {
        try await inner.scopes()
    }
}

@MainActor
private struct Harness {
    let folder: TemporaryFolder
    let store: ReviewsStore
    let github: FakeGitHub
    let held: HeldGitHub
    let writeGate = WriteGate()
    let clock = ManualClock()
    let wall = Wall()
    let notifier = FakeNotifier()
    let log = Recorder<ReviewsLogEvent>()
    let events: AsyncStream<HealthEvent>
    let watcher: ReviewsWatcher
    let clicked = Recorder<ReviewsNotice>()

    init(
        poll: Result<Data, GitHubError>? = nil, holdRead: Bool = false, holdWrite: Bool = false
    ) async throws {
        folder = try TemporaryFolder()
        let layout = ReviewsLayout(
            folder: folder.url.appending(path: ".bifrost/reviews", directoryHint: .isDirectory))
        let steps = writeGate.steps
        let storeLog = Recorder<StoreEvent>()
        if holdWrite {
            // The take-over of the open saves first: let that write through.
            let opening = Task {
                try await ReviewsStore.open(layout: layout, log: storeLog, steps: steps)
            }
            try #require(await writeGate.waitUntilWriting())
            writeGate.open()
            store = try await ended(opening)
        } else {
            writeGate.openAll()
            store = try await ReviewsStore.open(layout: layout, log: storeLog, steps: steps)
        }
        let opened = store
        let basic = try FixtureFiles.data("poll-basic")
        github = FakeGitHub(answers: ["poll": poll ?? .success(basic)])
        held = HeldGitHub(github, holding: holdRead)
        let (reporter, stream) = HealthReporter.make()
        events = stream
        let wall = wall
        let clicked = clicked
        watcher = ReviewsWatcher(
            github: GitHubClient(access: held), store: .success(opened), notifier: notifier,
            health: reporter, log: log, clock: clock, now: { wall.date },
            clicked: { clicked.record($0) })
    }

    // Close the store and remove the folder.
    func end() async {
        watcher.stop()
        held.gate.openAll()
        writeGate.openAll()
        await ended(store.close())
        folder.remove()
    }

    // Move the wall time and the manual clock together.
    func advance(_ span: Duration) {
        wall.date = wall.date.addingTimeInterval(
            Double(span.components.seconds))
        clock.advance(by: span)
    }

    // Turn Watch GitHub on and wait for the first poll and the start of the wait that follows.
    func start(_ config: ReviewsConfig = ReviewsConfig(watch: true)) async {
        watcher.apply(config)
        await settle()
    }

    // Turn Watch GitHub on with poll-reviewed.json on 2026-12-07 12:00 UTC, a day after its newest
    // update. The first run of the reviewed search was on 2026-12-01, so the PRs that merged or
    // closed after it show in Closed.
    func startReviewed() async throws {
        wall.date = Date(timeIntervalSince1970: 1_796_644_800)
        await store.update { $0.reviewedFrom = Date(timeIntervalSince1970: 1_796_126_400) }
        github.answers["poll"] = .success(try FixtureFiles.data("poll-reviewed"))
        await start()
    }

    // Wait for the poll that runs and the timer of the next poll.
    func settle() async {
        while let task = watcher.pollTask { await ended(task) }
        await clock.waitForSleepers(1)
    }

    // Poll now with the answer, and wait for the poll and the timer of the next poll.
    func poll(_ answer: Data) async {
        github.answers["poll"] = .success(answer)
        watcher.refresh()
        await settle()
    }

    // Move the clock to the end of the wait and wait for the poll that follows.
    func tick(_ span: Duration) async {
        let timer = watcher.pollTimerTask
        advance(span)
        await ended(timer)
        await settle()
    }

    func nextHealth() async -> HealthEvent? {
        var iterator = events.makeAsyncIterator()
        return await iterator.next()
    }
}

@MainActor
@Suite("the Reviews watcher", .testTimeLimit)
struct ReviewsWatcherTests {
    // The scopes of the gh login are read in their own task: once at the first start of Reviews
    // in the run of the app, and at each refresh of the user, never at a poll of the timer. A login
    // with no workflow scope makes lacksWorkflowScope true.
    @Test func theScopesAreReadAtTheFirstStartAndAtEachRefresh() async throws {
        let harness = try await Harness()
        harness.github.scopes = .success(GitHubScopes(names: ["repo", "gist"]))
        #expect(!harness.watcher.lacksWorkflowScope)
        await harness.start()
        await ended(harness.watcher.scopesReadTask)
        #expect(harness.github.scopeReads == 1 && harness.watcher.lacksWorkflowScope)
        // A turn-off and a new turn-on of Watch GitHub do not read again in this run.
        harness.watcher.apply(ReviewsConfig(watch: false))
        await harness.start()
        await ended(harness.watcher.scopesReadTask)
        expectEqual(harness.github.scopeReads, 1)
        // A poll of the timer reads no scopes.
        await harness.tick(.seconds(120))
        expectEqual(harness.github.scopeReads, 1)
        // A refresh reads them again, and the new answer replaces the old one.
        harness.github.scopes = .success(GitHubScopes(names: ["repo", "workflow"]))
        harness.watcher.refresh()
        await ended(harness.watcher.scopesReadTask)
        await harness.settle()
        #expect(harness.github.scopeReads == 2 && !harness.watcher.lacksWorkflowScope)
        await harness.end()
    }

    // A read that fails keeps the last answer that Bifrost knew, so the warning stays. A login
    // with no scope header gives an unknown answer, which replaces it.
    @Test func aFailedScopesReadKeepsTheLastAnswer() async throws {
        let harness = try await Harness()
        harness.github.scopes = .success(GitHubScopes(names: ["repo"]))
        await harness.start()
        await ended(harness.watcher.scopesReadTask)
        #expect(harness.watcher.lacksWorkflowScope)
        harness.github.scopes = .failure(.timedOut)
        harness.watcher.refresh()
        await ended(harness.watcher.scopesReadTask)
        await harness.settle()
        #expect(harness.github.scopeReads == 2 && harness.watcher.lacksWorkflowScope)
        harness.github.scopes = .success(nil)
        harness.watcher.refresh()
        await ended(harness.watcher.scopesReadTask)
        await harness.settle()
        #expect(harness.watcher.scopes == nil)
        await harness.end()
    }

    // Bifrost started before the network was up. The scopes are read again with the first poll that
    // works, and with no other one after that.
    @Test func scopesThatNobodyCouldReadAreReadWithTheNextGoodPoll() async throws {
        let harness = try await Harness(poll: .failure(.timedOut))
        harness.github.scopes = .failure(.timedOut)
        await harness.start()
        await ended(harness.watcher.scopesReadTask)
        await harness.tick(.seconds(120))
        #expect(harness.github.scopeReads == 1 && !harness.watcher.lacksWorkflowScope)
        harness.github.scopes = .success(GitHubScopes(names: ["repo"]))
        harness.github.answers["poll"] = .success(try FixtureFiles.data("poll-basic"))
        await harness.tick(.seconds(120))
        await ended(harness.watcher.scopesReadTask)
        #expect(harness.github.scopeReads == 2 && harness.watcher.lacksWorkflowScope)
        await harness.tick(.seconds(120))
        expectEqual(harness.github.scopeReads, 2)
        await harness.end()
    }

    // A login with no scope header and a read that fails both leave the scopes unknown, so no
    // warning shows.
    @Test func unknownScopesGiveNoWarning() async throws {
        let harness = try await Harness()
        harness.github.scopes = .success(nil)
        await harness.start()
        await ended(harness.watcher.scopesReadTask)
        #expect(harness.watcher.scopes == nil && !harness.watcher.lacksWorkflowScope)
        harness.github.scopes = .failure(.timedOut)
        harness.watcher.refresh()
        await ended(harness.watcher.scopesReadTask)
        await harness.settle()
        #expect(harness.watcher.scopes == nil && !harness.watcher.lacksWorkflowScope)
        await harness.end()
    }

    @Test func thePollRunsAtTheIntervalAndOnRefresh() async throws {
        let harness = try await Harness()
        await harness.start()
        expectEqual(harness.github.calls, [.read("poll")])
        harness.advance(.seconds(119))
        #expect(harness.github.calls.count == 1 && harness.clock.sleeperCount == 1)
        await harness.tick(.seconds(1))
        expectEqual(harness.github.calls.count, 2)
        harness.watcher.refresh()
        await harness.settle()
        expectEqual(harness.github.calls.count, 3)
        await harness.end()
    }

    @Test func aRefreshDuringASleepPollsAtOnceAndOnce() async throws {
        let harness = try await Harness()
        await harness.start()
        harness.watcher.refresh()
        // The second click meets the poll that runs: one more poll follows it, and no more.
        harness.watcher.refresh()
        await harness.settle()
        await harness.clock.waitForSleepers(exactly: 1)
        expectEqual(harness.github.calls.count, 3)
        // The wait counts from the end of the last poll.
        harness.advance(.seconds(119))
        expectEqual(harness.github.calls.count, 3)
        await harness.tick(.seconds(1))
        expectEqual(harness.github.calls.count, 4)
        await harness.end()
    }

    @Test func aRefreshDuringARunningPollRunsOneMorePollAtItsEnd() async throws {
        let harness = try await Harness(holdRead: true)
        harness.watcher.apply(ReviewsConfig(watch: true))
        await harness.held.gate.waitUntilHolding()
        harness.watcher.refresh()
        harness.watcher.refresh()
        harness.watcher.refresh()
        harness.held.gate.open()
        // The second poll waits at the gate too: the first one has ended.
        await harness.held.gate.waitUntilHolding()
        expectEqual(harness.github.calls.count, 1)
        harness.held.gate.openAll()
        await harness.settle()
        expectEqual(harness.github.calls.count, 2)
        await harness.end()
    }

    // The watcher counts the polls that start, and gives the number of the poll of the last good
    // answer. A refresh during a poll gives one more poll, and a poll that fails answers nothing.
    @Test func thePollCountGivesThePollOfTheLastGoodAnswer() async throws {
        let harness = try await Harness(holdRead: true)
        expectEqual(harness.watcher.polls, PollCount())
        harness.watcher.apply(ReviewsConfig(watch: true))
        await harness.held.gate.waitUntilHolding()
        expectEqual(harness.watcher.polls, PollCount(started: 1, answered: 0))
        harness.watcher.refresh()
        harness.github.answers["poll"] = .failure(.notLoggedIn)
        harness.held.gate.open()
        await harness.held.gate.waitUntilHolding()
        expectEqual(harness.watcher.polls, PollCount(started: 2, answered: 0))
        harness.github.answers["poll"] = .success(try FixtureFiles.data("poll-basic"))
        harness.held.gate.open()
        await harness.settle()
        expectEqual(harness.watcher.polls, PollCount(started: 2, answered: 2))
        harness.github.answers["poll"] = .failure(.notLoggedIn)
        harness.held.gate.openAll()
        harness.watcher.refresh()
        await harness.settle()
        expectEqual(harness.watcher.polls, PollCount(started: 3, answered: 2))
        await harness.end()
    }

    // The flag of a refresh that the user asked for: true from the click until the poll that the
    // click asked for ends, also when it fails. The first poll and a poll of the timer leave it
    // false. A click during a poll of the timer keeps it true until the next poll ends.
    @Test func theRefreshFlagFollowsTheClickAndNotTheTimer() async throws {
        let harness = try await Harness(holdRead: true)
        let gate = harness.held.gate
        harness.watcher.apply(ReviewsConfig(watch: true))
        await gate.waitUntilHolding()
        #expect(!harness.watcher.refreshing)
        gate.open()
        await harness.settle()
        #expect(!harness.watcher.refreshing)
        // A click in the wait: true during its poll, false after it.
        harness.watcher.refresh()
        await gate.waitUntilHolding()
        #expect(harness.watcher.refreshing)
        gate.open()
        await harness.settle()
        #expect(!harness.watcher.refreshing)
        // A poll of the timer leaves it false.
        let timer = harness.watcher.pollTimerTask
        harness.advance(.seconds(120))
        await ended(timer)
        await gate.waitUntilHolding()
        #expect(!harness.watcher.refreshing)
        // A click during that poll asks for one more poll: true until that one ends.
        harness.watcher.refresh()
        #expect(harness.watcher.refreshing)
        gate.open()
        await gate.waitUntilHolding()
        #expect(harness.watcher.refreshing)
        gate.open()
        await harness.settle()
        #expect(!harness.watcher.refreshing)
        await harness.end()
    }

    // A poll that fails ends the refresh too, and a stop clears the flag.
    @Test func aFailedPollEndsTheRefreshAndAStopClearsIt() async throws {
        let harness = try await Harness(holdRead: true)
        let gate = harness.held.gate
        harness.watcher.apply(ReviewsConfig(watch: true))
        await gate.waitUntilHolding()
        gate.open()
        await harness.settle()
        harness.github.answers["poll"] = .failure(.timedOut)
        harness.watcher.refresh()
        await gate.waitUntilHolding()
        #expect(harness.watcher.refreshing)
        gate.open()
        await harness.settle()
        #expect(harness.watcher.problem == .timedOut && !harness.watcher.refreshing)
        harness.watcher.refresh()
        await gate.waitUntilHolding()
        #expect(harness.watcher.refreshing)
        harness.watcher.stop()
        #expect(!harness.watcher.refreshing)
        await harness.end()
    }

    // Polls that fail in a row for the same reason are one record with their count. A good poll
    // ends them all, so the next failure is a record of its own.
    @Test func tenFailedPollsAreOneRecordForEachReason() async throws {
        let harness = try await Harness()
        var log = EventLog()
        harness.watcher.events = LogWriter(
            record: { _ = log.record($0, at: 1) }, worked: { _ = log.worked($0, at: 2) })
        await harness.start()
        #expect(log.entries.isEmpty)
        for index in 1...10 {
            harness.github.answers["poll"] = .failure(index < 10 ? .timedOut : .notLoggedIn)
            harness.watcher.refresh()
            await harness.settle()
        }
        expectEqual(log.entries.map { $0.run?.count }, [9, 1])
        expectEqual(log.entries.first?.record?.why, GitHubError.timedOut.message)
        expectEqual(log.entries.last?.record?.next?.contains("gh auth login"), true)
        #expect(log.entries.allSatisfy { $0.run?.worked == nil })
        await harness.poll(try FixtureFiles.data("poll-basic"))
        harness.github.answers["poll"] = .failure(.timedOut)
        harness.watcher.refresh()
        await harness.settle()
        expectEqual(log.entries.map { $0.run?.worked }, [2, 2, nil])
        expectEqual(log.entries.last?.run?.count, 1)
        await harness.end()
    }

    @Test func aStopDuringTheGhReadChangesNothing() async throws {
        let harness = try await Harness(holdRead: true)
        harness.watcher.apply(ReviewsConfig(watch: true))
        await harness.held.gate.waitUntilHolding()
        let poll = harness.watcher.pollTask
        harness.watcher.stop()
        harness.held.gate.openAll()
        await ended(poll)
        #expect(harness.watcher.answer == nil && harness.watcher.toReview.isEmpty)
        #expect(harness.store.state.turnedOnAt == nil && harness.notifier.shown.isEmpty)
        expectEqual(harness.clock.sleeperCount, 0)
        var iterator = harness.events.makeAsyncIterator()
        await expectEqual(iterator.next(), .stopped(.reviews))
        await harness.end()
    }

    // A poll changes the state at once and does not wait for the write of its marks: the rows
    // show while the store writes. A stop then clears the rows, and the write still ends.
    @Test func thePollDoesNotWaitForTheWriteOfItsMarks() async throws {
        let harness = try await Harness(holdWrite: true)
        harness.watcher.apply(ReviewsConfig(watch: true))
        let poll = harness.watcher.pollTask
        try #require(await harness.writeGate.waitUntilWriting())
        await ended(poll)
        #expect(harness.watcher.lastPoll != nil && harness.store.state.turnedOnAt != nil)
        harness.watcher.stop()
        harness.writeGate.openAll()
        #expect(harness.watcher.answer == nil && harness.watcher.toReview.isEmpty)
        expectEqual(harness.clock.sleeperCount, 0)
        var iterator = harness.events.makeAsyncIterator()
        await expectEqual(iterator.next(), .poll(.reviews, .ok))
        await expectEqual(iterator.next(), .stopped(.reviews))
        #expect(await harness.store.saved(harness.store.change { _ in }))
        await harness.end()
    }

    // Up to three new requests of one poll give one notification each. More give one summary
    // with their count, as the alert rules do.
    @Test(arguments: [3, 4])
    func moreThanThreeNewRequestsGiveOneSummary(count: Int) async throws {
        let harness = try await Harness()
        await harness.start()
        let more = try FixtureFiles.edited("poll-basic") { root in
            edit(&root, list: "toReview") { search in
                var nodes = (search["nodes"] as? [[String: Any]]) ?? []
                let template = nodes[0]
                for number in 201..<(201 + count) {
                    var pr = template
                    pr["number"] = number
                    pr["title"] = "Change \(number)"
                    pr["url"] = "https://github.com/owner-a/repo-b/pull/\(number)"
                    pr["timelineItems"] = [
                        "nodes": [
                            [
                                "createdAt": "2026-11-10T12:30:00Z",
                                "requestedReviewer": ["__typename": "User", "login": "viewer-a"],
                            ]
                        ]
                    ]
                    nodes.append(pr)
                }
                search["nodes"] = nodes
            }
        }
        harness.github.answers["poll"] = .success(more)
        harness.watcher.refresh()
        await harness.settle()
        let shown = harness.notifier.shown
        #expect(shown.allSatisfy { $0.source == .reviews })
        if count <= 3 {
            expectEqual(shown.count, count)
            #expect(!shown.contains { $0.title == "New review requests" })
        } else {
            expectEqual(shown.count, 1)
            expectEqual(shown.first?.title, "New review requests")
            expectEqual(shown.first?.body, "\(count) pull requests wait for your review.")
        }
        await harness.end()
    }

    @Test func aNewIntervalAppliesToTheNextSleep() async throws {
        let harness = try await Harness()
        await harness.start()
        harness.advance(.seconds(30))
        // The wait that runs counts from its start: 30 seconds of 60 have passed.
        harness.watcher.apply(ReviewsConfig(watch: true, pollInterval: .seconds(60)))
        await harness.clock.waitForSleepers(exactly: 1)
        harness.advance(.seconds(29))
        expectEqual(harness.github.calls.count, 1)
        await harness.tick(.seconds(1))
        expectEqual(harness.github.calls.count, 2)
        // The next wait is 60 seconds.
        harness.advance(.seconds(59))
        expectEqual(harness.github.calls.count, 2)
        await harness.tick(.seconds(1))
        expectEqual(harness.github.calls.count, 3)
        // A shorter interval than the time that passed polls at once.
        harness.advance(.seconds(40))
        harness.watcher.apply(ReviewsConfig(watch: true, pollInterval: .seconds(30)))
        await harness.settle()
        expectEqual(harness.github.calls.count, 4)
        await harness.end()
    }

    @Test func theFirstTurnOnMarksTheOpenItems() async throws {
        let harness = try await Harness()
        await harness.start()
        let state = harness.store.state
        expectEqual(state.turnedOnAt, harness.wall.date)
        #expect(state.requests.count == 3 && state.requests.values.allSatisfy(\.baseline))
        // The start of new request work and the open items are set, and no automatic round has
        // the consent of the user.
        #expect(state.fixFrom != nil && !state.baseline.isEmpty)
        expectEqual(state.autoFixConsent, false)
        expectEqual(harness.watcher.toReview.count, 3)
        // Nothing flashes, nothing notifies and nothing waits for the user.
        #expect(harness.watcher.toReview.allSatisfy { !$0.flash })
        #expect(!harness.watcher.attention)
        #expect(harness.notifier.shown.isEmpty)
        // A later request flashes.
        harness.github.answers["poll"] = .success(try againAnswer())
        harness.watcher.refresh()
        await harness.settle()
        let key = try #require(PRKey(text: viewerKey))
        let row = try #require(harness.watcher.toReview.first { $0.id == key })
        #expect(row.state == .toReview(.newRequest) && row.flash && harness.watcher.attention)
        await harness.end()
    }

    @Test func aNewDirectRequestNotifiesOnce() async throws {
        let harness = try await Harness()
        await harness.start()
        harness.github.answers["poll"] = .success(try againAnswer())
        harness.watcher.refresh()
        await harness.settle()
        expectEqual(harness.notifier.shown.map(\.source), [.reviews])
        expectEqual(harness.notifier.shown.first?.sound, false)
        harness.watcher.refresh()
        await harness.settle()
        expectEqual(harness.notifier.shown.count, 1)
        harness.notifier.click(0)
        guard case .newRequest? = harness.clicked.values.first else {
            Issue.record("The click doesn't say which pull request it's about.")
            return await harness.end()
        }
        let refused = Recorder<Void>()
        harness.watcher.refused = { refused.record(()) }
        harness.notifier.refuse(0)
        expectEqual(refused.values.count, 1)
        expectEqual(harness.log.values, [.started(interval: .seconds(120))])
        await harness.end()
    }

    // A new request whose CI fails does not need the user now (user decision, 2026-11-19): it
    // does not flash, sets no attention dot and does not notify, over more polls too. Its notice
    // waits in the state. The first poll where CI passes makes it flash and notify one time, and
    // a later fail and pass of CI never notifies again.
    @Test func aRequestWithFailingCINotifiesOnceWhenCIPasses() async throws {
        let harness = try await Harness()
        await harness.start()
        let key = try #require(PRKey(text: viewerKey))
        func row() -> ReviewRow? { harness.watcher.toReview.first { $0.id == key } }
        func waits() -> Bool? { harness.store.state.requests[key]?.noticeWaitsForCI }
        for _ in 0..<2 {
            await harness.poll(try againAnswer(ci: "FAILURE"))
            #expect(row()?.toReviewState == .newRequest && row()?.flash == false)
            #expect(row()?.status.text == "Checks failed" && row()?.reviewable == false)
            #expect(!harness.watcher.attention && harness.notifier.shown.isEmpty)
            expectEqual(waits(), true)
        }
        await harness.poll(try againAnswer())
        #expect(row()?.toReviewState == .newRequest && row()?.flash == true)
        #expect(harness.watcher.attention && harness.notifier.shown.count == 1)
        expectEqual(waits(), false)
        for ci in ["SUCCESS", "FAILURE", "PENDING", "SUCCESS"] {
            await harness.poll(try againAnswer(ci: ci))
        }
        expectEqual(harness.notifier.shown.count, 1)
        await harness.end()
    }

    // GitHub is asked once whether the checks that failed have to pass, and again for a new
    // failure or when you refresh. The row still says that they failed.
    @Test func onlyAFailedRequiredCheckStopsAReview() async throws {
        let harness = try await Harness()
        await harness.start()
        let key = try #require(PRKey(text: viewerKey))
        let name = FailedChecksQuery.name
        func row() -> ReviewRow? { harness.watcher.toReview.first { $0.id == key } }
        func asked() -> Int { harness.github.calls.count { $0 == .read(name) } }
        func said(_ isRequired: Bool, failed: String = "lint") -> Data {
            ReviewData.json([
                "data": [
                    "pr0": [
                        "pullRequest": [
                            "headRefOid": "aaaa111",
                            "commits": [
                                "nodes": [
                                    [
                                        "commit": [
                                            "oid": "aaaa111",
                                            "statusCheckRollup": [
                                                "state": "FAILURE",
                                                "contexts": [
                                                    "nodes": [
                                                        [
                                                            "__typename": "StatusContext",
                                                            "context": .string(failed),
                                                            "state": "FAILURE",
                                                            "isRequired": .bool(isRequired),
                                                        ]
                                                    ],
                                                    "pageInfo": ["hasNextPage": false],
                                                ],
                                            ],
                                        ]
                                    ]
                                ]
                            ],
                        ]
                    ]
                ]
            ])
        }
        expectEqual(asked(), 0)
        // No answer: it's asked for again at the next poll.
        await harness.poll(try againAnswer(ci: "FAILURE"))
        #expect(row()?.reviewable == false && row()?.isStoppedByChecks == true && asked() == 1)
        #expect(harness.notifier.shown.isEmpty && !harness.watcher.attention)
        harness.github.answers[name] = .success(said(false))
        await harness.tick(.seconds(120))
        #expect(row()?.reviewable == true && row()?.isStoppedByChecks == false && asked() == 2)
        #expect(row()?.status.text == "Checks failed" && row()?.approve == nil)
        // Somebody can review it now, so it notifies, and nothing later does that again.
        #expect(harness.notifier.shown.count == 1 && harness.watcher.attention)
        await harness.tick(.seconds(120))
        #expect(row()?.reviewable == true && asked() == 2)
        harness.github.answers[name] = .success(said(true))
        await harness.poll(try againAnswer(ci: "FAILURE"))
        #expect(row()?.reviewable == false && asked() == 3)
        await harness.poll(try againAnswer())
        #expect(row()?.reviewable == true && asked() == 3)
        expectEqual(harness.notifier.shown.count, 1)
        await harness.end()
    }

    // Somebody else's draft waits for its author, also with something of yours on it.
    @Test func aDraftIsQuietUntilItIsReady() async throws {
        let harness = try await Harness()
        await harness.start()
        await harness.poll(try againAnswer(draft: true))
        #expect(!harness.watcher.attention && harness.notifier.shown.isEmpty)
        await harness.poll(try againAnswer(pending: "PRR_pending1", draft: true))
        #expect(harness.watcher.toReview.contains { $0.toReviewState == .draftReady })
        #expect(!harness.watcher.attention)
        await harness.poll(try againAnswer(draft: true))
        await harness.poll(try againAnswer())
        #expect(harness.watcher.attention && harness.notifier.shown.count == 1)
        await harness.end()
    }

    // A review of the user ends a notice that waits for CI: a pending review on GitHub, and then
    // its submit, which ends the request. No notification comes, also after CI passes.
    @Test func aReviewEndsANoticeThatWaitsForCI() async throws {
        let harness = try await Harness()
        await harness.start()
        let key = try #require(PRKey(text: viewerKey))
        func waits() -> Bool? { harness.store.state.requests[key]?.noticeWaitsForCI }
        await harness.poll(try againAnswer(ci: "FAILURE"))
        expectEqual(waits(), true)
        await harness.poll(try againAnswer(ci: "FAILURE", pending: "PRR_pending1"))
        expectEqual(waits(), false)
        await harness.poll(try againAnswer(pending: "PRR_pending1"))
        let row = harness.watcher.toReview.first { $0.id == key }
        expectEqual(row?.toReviewState, .draftReady)
        // The request is from 12:30, half an hour on from the clock of the tests.
        await harness.poll(try reviewedAnswer(at: harness.wall.date.addingTimeInterval(3_600)))
        #expect(harness.store.state.requests[key] == nil)
        #expect(harness.notifier.shown.isEmpty)
        await harness.end()
    }

    // A pause is an act of the user on the request, so it ends a notice that waits for CI. After
    // the pause, the row flashes when CI passes, with no notification.
    @Test func aPauseEndsANoticeThatWaitsForCI() async throws {
        let harness = try await Harness()
        await harness.start()
        let key = try #require(PRKey(text: viewerKey))
        await harness.poll(try againAnswer(ci: "FAILURE"))
        expectEqual(harness.store.state.requests[key]?.noticeWaitsForCI, true)
        harness.watcher.pause(key)
        expectEqual(harness.store.state.requests[key]?.noticeWaitsForCI, false)
        harness.watcher.endPause(key)
        await harness.poll(try againAnswer())
        expectEqual(harness.watcher.toReview.first { $0.id == key }?.flash, true)
        #expect(harness.notifier.shown.isEmpty)
        await harness.end()
    }

    @Test func theNotificationRulesHold() async throws {
        let harness = try await Harness()
        await harness.start(ReviewsConfig(watch: true, notifications: false))
        harness.github.answers["poll"] = .success(try againAnswer())
        harness.watcher.refresh()
        await harness.settle()
        #expect(harness.notifier.shown.isEmpty)
        // A notice of the rounds follows the same rules.
        harness.watcher.apply(ReviewsConfig(watch: true))
        harness.watcher.focused = { true }
        harness.watcher.notify(.draftReady(try #require(PRKey(text: viewerKey))))
        #expect(harness.notifier.shown.isEmpty)
        harness.watcher.focused = { false }
        let key = try #require(PRKey(text: viewerKey))
        harness.watcher.notify(.draftReady(key))
        harness.watcher.notify(.needsYou(key, questions: 1))
        harness.watcher.notify(.trustNeeded(try #require(RepoName("owner-a/repo-b"))))
        expectEqual(harness.notifier.shown.count, 3)
        #expect(harness.notifier.shown.allSatisfy { $0.source == .reviews })
        // The notice of a review that waits says that nothing has gone yet.
        let review = harness.notifier.shown[0]
        expectEqual(review.title, "Review ready")
        expectEqual(
            review.body,
            "\(key.text). Not sent to GitHub yet.")
        // The notice of comments that need you counts them, with the PR.
        let one = harness.notifier.shown[1]
        expectEqual(one.title, "Comments require attention")
        expectEqual(one.body, "1 comment on \(key.text)")
        harness.watcher.notify(.needsYou(key, questions: 3))
        expectEqual(harness.notifier.shown.last?.body, "3 comments on \(key.text)")
        // A CI fix that Bifrost held for the user says so, with the PR the same way.
        harness.watcher.notify(.ciFixHeld(key))
        expectEqual(harness.notifier.shown.last?.title, "Fix ready")
        expectEqual(harness.notifier.shown.last?.body, "\(key.text)")
        await harness.end()
    }

    // The notification of a round that suggests Approve says what Claude found: nothing, or the
    // count of each kind of finding as line 2 of the row gives it, so it never says "nothing to
    // flag" for a round with findings.
    @Test func theLooksGoodNotificationSaysWhatClaudeFound() async throws {
        let harness = try await Harness()
        await harness.start()
        harness.watcher.focused = { false }
        let key = try #require(PRKey(text: viewerKey))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let store = harness.store
        func found(_ kinds: [FindingKind]) async {
            let findings = kinds.map {
                Finding(kind: $0, place: nil, body: "A point.", onDiff: false)
            }
            await store.update { state in
                var prState = state.prs[key] ?? PRState()
                prState.recommendation = RecommendationMark(
                    value: .approve, why: "the change is small", headSHA: head, reviewID: nil,
                    at: Date(timeIntervalSince1970: 1_794_312_000), findings: findings)
                state.prs[key] = prState
            }
            harness.watcher.notify(.reviewed(key))
        }
        await found([])
        await found([.nit, .minor, .minor])
        await found([.nit, .nit])
        expectEqual(
            harness.notifier.shown.map(\.body),
            [
                "owner-a/repo-b#101, no findings. Nothing was posted.",
                "owner-a/repo-b#101, 2 minor points and 1 nit to check.",
                "owner-a/repo-b#101, 2 nits to check.",
            ])
        #expect(harness.notifier.shown.allSatisfy { $0.title == "Suggests: Approve" })
        await harness.end()
    }

    @Test func aPauseEndsAtItsTimeWithNoTick() async throws {
        let harness = try await Harness()
        let config = ReviewsConfig(
            watch: true, pause: .seconds(600), pollInterval: .seconds(100_000))
        await harness.start(config)
        harness.github.answers["poll"] = .success(try againAnswer())
        harness.watcher.refresh()
        await harness.settle()
        let key = try #require(PRKey(text: viewerKey))
        harness.watcher.pause(key)
        expectEqual(harness.watcher.toReview.first { $0.id == key }?.flash, false)
        if case .paused? = harness.watcher.toReview.first(where: { $0.id == key })?.toReviewState {
        } else {
            Issue.record("The row is not paused.")
        }
        // The poll timer and the timer of the pause are the only sleepers: no tick.
        await harness.clock.waitForSleepers(exactly: 2)
        #expect(harness.watcher.pauseTimerTask != nil)
        harness.advance(.seconds(599))
        expectEqual(harness.watcher.toReview.first { $0.id == key }?.flash, false)
        let timer = harness.watcher.pauseTimerTask
        harness.advance(.seconds(1))
        await ended(timer)
        expectEqual(harness.watcher.toReview.first { $0.id == key }?.flash, true)
        #expect(harness.watcher.pauseTimerTask == nil && harness.clock.sleeperCount == 1)
        await harness.end()
    }

    // The review window reads its list many times for one change. It's only made once, and whatever
    // it's made from makes it again at once.
    @Test func theListIsMadeOnceForEachChange() async throws {
        let harness = try await Harness()
        let watcher = harness.watcher
        let key = try #require(PRKey(text: viewerKey))
        var last = PRQueue()
        func expectNewList(after change: Comment) {
            let count = watcher.keptQueue.count
            let queue = watcher.queue
            for _ in 0..<20 { _ = watcher.queue }
            #expect(watcher.keptQueue.count == count + 1, change)
            let made = PRQueue.make(
                PRQueueFacts(
                    toReview: watcher.toReview, mine: watcher.mine, reviewed: watcher.reviewed,
                    closed: watcher.closed, answer: watcher.answer, state: harness.store.state))
            #expect(queue == made && queue != last, change)
            last = queue
        }
        await harness.start()
        expectNewList(after: "the first poll")
        await harness.poll(try againAnswer())
        expectNewList(after: "a poll")
        watcher.pause(key)
        expectNewList(after: "a snooze")
        watcher.endPause(key)
        expectNewList(after: "the end of a snooze")
        watcher.noteOpened(key, at: harness.wall.date)
        expectNewList(after: "a look at it")
        await harness.store.update {
            $0.prs[key, default: PRState()].round = ActiveRound(
                phase: .running, startedAt: harness.wall.date, at: harness.wall.date,
                kind: .review)
        }
        watcher.refreshTimes()
        expectNewList(after: "an agent's review")
        watcher.held = { [key] }
        await harness.poll(try droppedAnswer(101))
        expectNewList(after: "a poll without a held one")
        #expect(watcher.queue[key] != nil)
        let ignored = try #require(IgnoreEntry("\(key.repo)"))
        watcher.apply(ReviewsConfig(watch: true, ignore: [ignored]))
        expectNewList(after: "a setting")
        watcher.stop()
        expectNewList(after: "a stop")
        await harness.end()
    }

    // The display clock of the panel makes the time texts new between two polls: the minutes
    // left of a pause and the age of a request move, and GitHub gets no call.
    @Test func theTimeTextsFollowTheDisplayClockWithNoPoll() async throws {
        let harness = try await Harness()
        let config = ReviewsConfig(
            watch: true, pause: .seconds(2 * 86_400), pollInterval: .seconds(1_000_000))
        await harness.start(config)
        harness.github.answers["poll"] = .success(try againAnswer())
        harness.watcher.refresh()
        await harness.settle()
        let key = try #require(PRKey(text: viewerKey))
        harness.watcher.pause(key)
        let calls = harness.github.calls.count
        func status() -> String? { harness.watcher.toReview.first { $0.id == key }?.status.text }
        func notes() -> [[String]] { harness.watcher.toReview.map(\.notes) }
        expectEqual(status(), "Snoozed 2880m")
        let ages = notes()
        #expect(ages.contains(["user-b", "+10 \u{2212}2", "6d ago"]))
        // The wall time moves one day, and the manual clock does not: no timer ends.
        harness.wall.date += 86_400
        expectEqual(status(), "Snoozed 2880m")
        harness.watcher.refreshTimes()
        expectEqual(status(), "Snoozed 1440m")
        #expect(notes().contains(["user-b", "+10 \u{2212}2", "7d ago"]))
        expectEqual(harness.github.calls.count, calls)
        await harness.end()
    }

    @Test func endingAPauseWakesTheRowAtOnce() async throws {
        let harness = try await Harness()
        await harness.start()
        harness.github.answers["poll"] = .success(try againAnswer())
        harness.watcher.refresh()
        await harness.settle()
        let key = try #require(PRKey(text: viewerKey))
        harness.watcher.pause(key)
        #expect(harness.store.state.pauses[key] != nil)
        harness.watcher.endPause(key)
        #expect(harness.store.state.pauses[key] == nil)
        expectEqual(harness.watcher.toReview.first { $0.id == key }?.flash, true)
        #expect(harness.watcher.pauseTimerTask == nil)
        // Only a new request pauses.
        let approved = try #require(PRKey(text: approvedKey))
        harness.watcher.pause(approved)
        #expect(harness.store.state.pauses[approved] == nil)
        await harness.end()
    }

    // While an approval holds a PR, a poll that drops the PR keeps its row at its place, and a
    // build of the rows at the end of the hold removes it.
    @Test func aHeldRowStaysWhenAPollDropsItsPR() async throws {
        let harness = try await Harness()
        let held = Held()
        harness.watcher.held = { held.keys }
        await harness.start()
        let key = try #require(PRKey(text: approvedKey))
        let rows = harness.watcher.toReview
        #expect(rows.count == 3 && rows[1].id == key)
        held.keys = [key]
        harness.github.answers["poll"] = .success(try droppedAnswer())
        harness.watcher.refresh()
        await harness.settle()
        expectEqual(harness.watcher.answer?.toReview.contains { $0.key == key }, false)
        expectEqual(harness.watcher.toReview.map(\.id), rows.map(\.id))
        expectEqual(harness.watcher.toReview[1], rows[1])
        held.keys = []
        harness.watcher.refreshTimes()
        expectEqual(harness.watcher.toReview.map(\.id), [rows[0].id, rows[2].id])
        await harness.end()
    }

    @Test func removeHidesOnlyARowThatOthersApproved() async throws {
        let harness = try await Harness()
        await harness.start()
        let waiting = try #require(PRKey(text: viewerKey))
        harness.watcher.remove(waiting)
        expectEqual(harness.watcher.toReview.count, 3)
        let approved = try #require(PRKey(text: approvedKey))
        harness.watcher.remove(approved)
        expectEqual(harness.watcher.toReview.count, 2)
        #expect(harness.store.state.hidden[approved] != nil)
        await harness.end()
    }

    @Test func aLoggedOutGhShowsTheGhLineAndRecordsNoData() async throws {
        let harness = try await Harness(poll: .failure(.notLoggedIn))
        await harness.start()
        expectEqual(harness.watcher.problem, .notLoggedIn)
        #expect(harness.watcher.answer == nil && harness.watcher.toReview.isEmpty)
        await expectEqual(harness.nextHealth(), .poll(.reviews, .noData))
        // The same failure logs one line only, and a good poll ends the problem.
        harness.watcher.refresh()
        await harness.settle()
        let failures = harness.log.values.filter { $0 == .pollFailed(.notLoggedIn) }
        expectEqual(failures.count, 1)
        harness.github.answers["poll"] = .success(try FixtureFiles.data("poll-basic"))
        harness.watcher.refresh()
        await harness.settle()
        #expect(harness.watcher.problem == nil && harness.watcher.toReview.count == 3)
        expectEqual(harness.watcher.lastPoll, harness.wall.date)
        await harness.end()
    }

    @Test func aFailedPollKeepsTheLastRows() async throws {
        let harness = try await Harness()
        await harness.start()
        harness.github.answers["poll"] = .failure(.timedOut)
        harness.watcher.refresh()
        await harness.settle()
        expectEqual(harness.watcher.problem, .timedOut)
        #expect(harness.watcher.toReview.count == 3 && harness.watcher.mine.count == 2)
        #expect(harness.watcher.answer != nil)
        await harness.end()
    }

    @Test func eachPollReachesTheHealthStream() async throws {
        let harness = try await Harness()
        await harness.start()
        harness.github.answers["poll"] = .failure(.notInstalled)
        harness.watcher.refresh()
        await harness.settle()
        harness.github.answers["poll"] = .failure(.timedOut)
        harness.watcher.refresh()
        await harness.settle()
        var iterator = harness.events.makeAsyncIterator()
        await expectEqual(iterator.next(), .poll(.reviews, .ok))
        await expectEqual(iterator.next(), .poll(.reviews, .noData))
        await expectEqual(iterator.next(), .poll(.reviews, .failed))
        await harness.end()
    }

    @Test func watchOffStopsThePollsAndKeepsTheState() async throws {
        let harness = try await Harness()
        await harness.start()
        let kept = harness.store.state
        harness.watcher.apply(ReviewsConfig(watch: false))
        #expect(harness.watcher.toReview.isEmpty && harness.watcher.mine.isEmpty)
        #expect(harness.watcher.answer == nil && harness.watcher.lastPoll == nil)
        #expect(harness.clock.sleeperCount == 0 && !harness.watcher.attention)
        expectEqual(harness.store.state, kept)
        expectEqual(harness.log.values.last, .stopped)
        harness.watcher.refresh()
        expectEqual(harness.github.calls.count, 1)
        var iterator = harness.events.makeAsyncIterator()
        await expectEqual(iterator.next(), .poll(.reviews, .ok))
        await expectEqual(iterator.next(), .stopped(.reviews))
        // A new turn-on polls again, and nothing flashes: the first turn-on stays.
        await harness.start()
        expectEqual(harness.github.calls.count, 2)
        #expect(harness.watcher.toReview.allSatisfy { !$0.flash })
        await harness.end()
    }

    // MARK: - Reviewed and Closed

    // A poll fills Reviewed with the open PRs you've reviewed, in their groups (Changes
    // requested, Commented, Approved) with the newest update first, and Closed with the ones that
    // merged or closed after the first run, the newest close first. The re-requested 306 has a
    // mark but shows only in For review.
    @Test func aPollFillsReviewedAndClosed() async throws {
        let harness = try await Harness()
        try await harness.startReviewed()
        let watcher = harness.watcher
        expectEqual(watcher.reviewed.map(\.id.number), [302, 303, 305, 301, 304])
        let groups: [RowState] = [
            RowState.reviewed(.requestChanges), RowState.reviewed(.comment),
            RowState.reviewed(.comment), RowState.reviewed(.approve), RowState.reviewed(.approve),
        ]
        expectEqual(watcher.reviewed.map(\.state), groups)
        expectEqual(watcher.closed.map(\.id.number), [308, 307])
        let closures: [RowState] = [.closed(.closed, .comment), .closed(.merged, .approve)]
        expectEqual(watcher.closed.map(\.state), closures)
        expectEqual(harness.store.state.reviewed.keys.map(\.number).sorted(), Array(301...308))
        await harness.end()
    }

    // Bifrost starts with no network. Reviewed and Closed are on this Mac, so they're there.
    @Test func reviewedAndClosedNeedNoAnswer() async throws {
        let harness = try await Harness()
        try await harness.startReviewed()
        let watcher = harness.watcher
        let closed = watcher.closed
        watcher.stop()
        #expect(watcher.reviewed.isEmpty && watcher.closed.isEmpty)
        harness.github.answers["poll"] = .failure(.timedOut)
        await harness.start()
        #expect(watcher.answer == nil && watcher.toReview.isEmpty && watcher.mine.isEmpty)
        expectEqual(watcher.reviewed.map(\.id.number).sorted(), Array(301...306))
        expectEqual(watcher.closed, closed)
        watcher.stop()
        watcher.refreshTimes()
        #expect(watcher.reviewed.isEmpty)
        await harness.end()
    }

    // A PR you reviewed that asks for your review again shows only in For review. Once the request
    // goes, it's back in Reviewed with your verdict.
    @Test func aRequestedPRShowsOnlyInToReview() async throws {
        let harness = try await Harness()
        try await harness.startReviewed()
        let watcher = harness.watcher
        let key = try reviewedKey(306)
        expectEqual(watcher.toReview.map(\.id), [key])
        #expect(!(watcher.reviewed + watcher.closed).contains { $0.id == key })
        expectEqual(harness.store.state.reviewed[key]?.verdict, .requestChanges)
        await harness.poll(
            try FixtureFiles.edited("poll-reviewed") { root in
                edit(&root, list: "toReview") { $0["nodes"] = [Any]() }
            })
        #expect(watcher.toReview.isEmpty)
        expectEqual(watcher.reviewed.map(\.id.number), [306, 302, 303, 305, 301, 304])
        expectEqual(watcher.reviewed.first?.state, RowState.reviewed(.requestChanges))
        await harness.end()
    }

    // Clear takes only the PRs with a Reviewed or Closed row now. A PR with a For review row or an
    // unknown key changes no state, and a later poll that still lists the cleared PRs doesn't
    // bring them back.
    @Test func clearTakesOnlyRowsThatShowNow() async throws {
        let harness = try await Harness()
        try await harness.startReviewed()
        let watcher = harness.watcher
        let approved = try reviewedKey(301)
        let shut = try reviewedKey(308)
        let requested = try reviewedKey(306)
        let unknown = try reviewedKey(399)
        let before = harness.store.state
        watcher.clear([requested, unknown])
        expectEqual(harness.store.state, before)
        watcher.clear([approved, shut, requested, unknown])
        let state = harness.store.state
        expectEqual(state.cleared, [approved: harness.wall.date, shut: harness.wall.date])
        #expect(state.reviewed[approved] == nil && state.reviewed[shut] == nil)
        #expect(state.reviewed[requested] != nil)
        expectEqual(watcher.reviewed.map(\.id.number), [302, 303, 305, 304])
        expectEqual(watcher.closed.map(\.id.number), [307])
        await harness.poll(try FixtureFiles.data("poll-reviewed"))
        expectEqual(watcher.reviewed.map(\.id.number), [302, 303, 305, 304])
        expectEqual(watcher.closed.map(\.id.number), [307])
        await harness.end()
    }

    // An approval given here makes its mark as soon as GitHub confirms it, from the For review PR
    // it went on, and with this computer's time when GitHub gave none. While the answer still
    // lists the request, the For review row says You approved and the PR stays out of Reviewed. A
    // poll that has dropped the request but whose reviewed search doesn't list the review yet
    // takes the For review row away, and the PR is in Reviewed at once (R22).
    @Test func aReviewConfirmedHereLandsInReviewedBeforeTheSearchListsIt() async throws {
        let harness = try await Harness()
        let key = try #require(PRKey(text: approvedKey))
        let review = ConfirmedReview(.approve, head: "aaaa111")
        harness.watcher.reviewedHere = { answer in
            answer.toReview.contains { $0.key == key } ? [key: review] : [:]
        }
        await harness.start()
        let watcher = harness.watcher
        let request = try #require(watcher.answer?.toReview.first { $0.key == key })
        watcher.noteReview(request, review)
        expectEqual(harness.store.state.reviewed[key]?.verdict, .approve)
        expectEqual(harness.store.state.reviewed[key]?.reviewedAt, harness.wall.date)
        let row = watcher.toReview.first { $0.id == key }
        #expect(row?.status.text == "You approved" && watcher.reviewed.isEmpty)
        await harness.poll(try droppedAnswer())
        expectEqual(harness.watcher.answer?.reviewed.isEmpty, true)
        #expect(!watcher.toReview.contains { $0.id == key })
        expectEqual(watcher.reviewed.map(\.id), [key])
        expectEqual(watcher.reviewed.first?.state, RowState.reviewed(.approve))
        expectEqual(watcher.reviewed.first?.notes.last, "reviewed just now")
        await harness.end()
    }

    // The Reviewed and Closed rows come from the state, so a poll that fails keeps them, and so
    // does a poll whose reviewed search faulted: the rest of its answer still counts, so the
    // re-requested 306 moves back to Reviewed, but the marks stay as they were.
    @Test func aFailedOrPartPollKeepsTheReviewedAndClosedRows() async throws {
        let harness = try await Harness()
        try await harness.startReviewed()
        let watcher = harness.watcher
        let marks = harness.store.state.reviewed
        harness.github.answers["poll"] = .failure(.timedOut)
        watcher.refresh()
        await harness.settle()
        expectEqual(watcher.problem, .timedOut)
        expectEqual(watcher.reviewed.map(\.id.number), [302, 303, 305, 301, 304])
        expectEqual(watcher.closed.map(\.id.number), [308, 307])
        await harness.poll(
            try FixtureFiles.edited("poll-reviewed") { root in
                edit(&root, list: "toReview") { $0["nodes"] = [Any]() }
                var data = root["data"] as? [String: Any] ?? [:]
                data["reviewed"] = "unreadable"
                root["data"] = data
            })
        expectEqual(watcher.answer?.faults.contains(.reviewed), true)
        #expect(watcher.toReview.isEmpty)
        expectEqual(watcher.reviewed.map(\.id.number), [306, 302, 303, 305, 301, 304])
        expectEqual(watcher.closed.map(\.id.number), [308, 307])
        expectEqual(harness.store.state.reviewed, marks)
        await harness.end()
    }

    // Reviewed and Closed stay quiet: their rows never flash and never light the attention dot.
    @Test func theNewTabsNeverLightTheAttentionDot() async throws {
        let harness = try await Harness()
        try await harness.startReviewed()
        let watcher = harness.watcher
        #expect(!watcher.reviewed.isEmpty && !watcher.closed.isEmpty)
        #expect((watcher.reviewed + watcher.closed).allSatisfy { !$0.flash })
        #expect(!watcher.attention)
        await harness.end()
    }

    // A stop empties Reviewed and Closed and keeps the marks, so a new turn-on shows them again.
    @Test func aStopEmptiesTheNewTabs() async throws {
        let harness = try await Harness()
        try await harness.startReviewed()
        let kept = harness.store.state
        harness.watcher.stop()
        #expect(harness.watcher.reviewed.isEmpty && harness.watcher.closed.isEmpty)
        #expect(harness.store.state == kept && kept.reviewed.count == 8)
        await harness.start()
        #expect(harness.watcher.reviewed.count == 5 && harness.watcher.closed.count == 2)
        await harness.end()
    }

    // The first poll that has the reviewed search starts the first run (reviewedFrom) in the
    // same save as the first turn-on, and a second poll that brings nothing new saves nothing.
    @Test func aSecondPollWithNothingNewSavesNothing() async throws {
        let harness = try await Harness(poll: .success(try FixtureFiles.data("poll-reviewed")))
        await harness.start()
        let state = harness.store.state
        #expect(state.reviewedFrom == harness.wall.date && state.turnedOnAt == harness.wall.date)
        #expect(!state.reviewed.isEmpty)
        #expect(await harness.store.saved(harness.store.change { _ in }))
        let saves = harness.writeGate.writes
        await harness.tick(.seconds(120))
        expectEqual(harness.github.calls.count, 2)
        #expect(await harness.store.saved(harness.store.change { _ in }))
        #expect(harness.writeGate.writes == saves && harness.store.state == state)
        await harness.end()
    }

    @Test func aStoreThatDidNotOpenGivesAWatcherThatDoesNothing() async throws {
        let github = FakeGitHub()
        let log = Recorder<ReviewsLogEvent>()
        let notifier = FakeNotifier()
        let watcher = ReviewsWatcher(
            github: GitHubClient(access: github), store: .failure(.otherCopy), notifier: notifier,
            health: .none, log: log, clock: ManualClock(), now: { .now }, clicked: { _ in })
        watcher.apply(ReviewsConfig(watch: true))
        watcher.refresh()
        #expect(github.calls.isEmpty && watcher.pollTask == nil)
        #expect(watcher.refusal == .otherCopy && watcher.toReview.isEmpty)
        expectEqual(log.values, [.notStarted(.otherCopy)])
    }
}
