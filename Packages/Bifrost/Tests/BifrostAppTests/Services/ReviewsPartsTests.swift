import BifrostDictation
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostReviewsTestSupport
import BifrostReviewsUI
import BifrostSessions
import BifrostSettings
import BifrostTestSupport
import BifrostWindows
import Foundation
import Observation
import Synchronization
import Testing

@testable import BifrostApp

// The Reviews part of the app (docs/behaviour/reviews.md, "The panel" and "Settings > Pull
// requests"): the open and the close of the store with Watch GitHub, the settings that reach the
// watcher, the consent of the automatic request rounds and the state of the test port. Each test
// uses a settings store and a Reviews folder in a temporary folder, and the FakeGitHub, so no test
// reaches GitHub or reads the real Reviews folder.

// The wall time of the tests. 2026-11-10 12:00:00 UTC.
@MainActor
private final class Wall {
    var date = Date(timeIntervalSince1970: 1_794_312_000)
}

// The poll answers of the tests: PRs with only the fields that the rows read.
private enum Poll {
    static let viewer = "viewer-a"

    // A PR of a list. requested is the time of the request for the viewer, or for a team with
    // team true. pending is the ID of the pending review of the viewer, or nil. CI has passed on
    // the head.
    static func pr(
        _ number: Int, owner: String = "owner-a", repo: String = "repo-a",
        requested: String = "2026-11-02T10:00:00Z", team: Bool = false, head: String = "aaaa",
        pending: String? = nil
    ) -> [String: Any] {
        let reviewer: [String: Any] =
            team
            ? ["__typename": "Team", "slug": "team-a"] : ["__typename": "User", "login": viewer]
        let contexts: [String: Any] = ["nodes": [Any](), "pageInfo": ["hasNextPage": false]]
        let passed: [String: Any] = ["state": "SUCCESS", "contexts": contexts]
        var pr: [String: Any] = [
            "number": number, "title": "Change \(number)", "isDraft": false, "additions": 3,
            "deletions": 1, "createdAt": "2026-11-01T09:00:00Z",
            "updatedAt": "2026-11-01T09:00:00Z",
            "repository": ["name": repo, "owner": ["login": owner]], "author": ["login": "user-b"],
            "headRefOid": head, "headRefName": "change-\(number)", "baseRefName": "main",
            "reviewRequests": ["nodes": [["requestedReviewer": reviewer]]],
            "timelineItems": ["nodes": [["createdAt": requested, "requestedReviewer": reviewer]]],
            "commits": ["nodes": [["commit": ["oid": head, "statusCheckRollup": passed]]]],
            "mergeable": "MERGEABLE",
            "potentialMergeCommit": ["oid": "cccc", "statusCheckRollup": NSNull()],
        ]
        if let pending { pr["pendingReviews"] = ["nodes": [["id": pending]]] }
        return pr
    }

    // A PR of the user that GitHub says has conflicts, with only the fields that the rows read.
    // resolved: the IDs of its review threads that are resolved.
    static func conflicting(_ number: Int, resolved: [String] = []) -> [String: Any] {
        let page = ["hasNextPage": false]
        let before = ["hasPreviousPage": false]
        return [
            "number": number, "title": "Change \(number)", "isDraft": false, "additions": 3,
            "deletions": 1, "createdAt": "2026-11-01T09:00:00Z",
            "updatedAt": "2026-11-01T09:00:00Z",
            "repository": ["name": "repo-a", "owner": ["login": "owner-a"]],
            "author": ["login": viewer], "headRefOid": String(repeating: "a", count: 40),
            "headRefName": "change-\(number)", "baseRefName": "main",
            "baseRefOid": String(repeating: "b", count: 40), "mergeable": "CONFLICTING",
            "isCrossRepository": false, "reviewDecision": NSNull(),
            "comments": ["nodes": [Any](), "pageInfo": before] as [String: Any],
            "reviews": ["nodes": [Any](), "pageInfo": page] as [String: Any],
            "reviewThreads": [
                "nodes": resolved.map { id -> [String: Any] in
                    [
                        "id": id, "isResolved": true, "path": "src/a.swift", "line": 3,
                        "comments": ["nodes": [Any](), "pageInfo": page] as [String: Any],
                    ]
                },
                "pageInfo": before,
            ] as [String: Any],
            "latestOpinionatedReviews": ["nodes": [Any](), "pageInfo": page] as [String: Any],
            "reviewRequests": ["nodes": [Any]()], "timelineItems": ["nodes": [Any]()],
            "pendingReviews": ["nodes": [Any]()],
            "commits": ["nodes": [Any]()],
        ]
    }

    // One of the user's that GitHub can merge now.
    static func ready(_ number: Int) -> [String: Any] {
        var pr = conflicting(number)
        pr["mergeable"] = "MERGEABLE"
        pr["mergeStateStatus"] = "CLEAN"
        pr["baseRepository"] = [
            "viewerDefaultMergeMethod": "SQUASH", "squashMergeAllowed": true,
            "mergeCommitAllowed": false, "rebaseMergeAllowed": false,
        ]
        return pr
    }

    // A PR you approved, for the reviewed search, with only the fields its row reads. Your
    // approval is on its head, by default a day before the wall time of the tests.
    static func reviewed(
        _ number: Int, at: String = "2026-11-09T12:00:00Z", head: String = "aaaa"
    ) -> [String: Any] {
        let approval: [String: Any] = [
            "author": ["login": viewer], "state": "APPROVED", "submittedAt": at,
            "commit": ["oid": head],
        ]
        return [
            "number": number, "title": "Change \(number)", "updatedAt": "2026-11-09T12:00:00Z",
            "state": "OPEN", "headRefOid": head,
            "repository": ["name": "repo-a", "owner": ["login": "owner-a"]],
            "author": ["login": "user-b"], "latestOpinionatedReviews": ["nodes": [approval]],
            "latestReviews": ["nodes": [approval]],
            "recentCommits": ["nodes": [["commit": ["oid": head]]]],
        ]
    }

    // Each of the four searches is a full page, so the answer is never cut, and the reviewed and
    // closed searches are always there, so every first poll starts the first run of Reviewed.
    static func answer(
        _ toReview: [[String: Any]], mine: [[String: Any]] = [],
        reviewed: [[String: Any]] = [], closed: [[String: Any]] = []
    ) throws -> Data {
        let page = ["hasNextPage": false]
        let data: [String: Any] = [
            "viewer": ["login": viewer],
            "toReview": ["nodes": toReview, "pageInfo": page] as [String: Any],
            "mine": ["nodes": mine, "pageInfo": page] as [String: Any],
            "reviewed": ["nodes": reviewed, "pageInfo": page] as [String: Any],
            "closed": ["nodes": closed, "pageInfo": page] as [String: Any],
        ]
        return try JSONSerialization.data(withJSONObject: ["data": data])
    }
}

// The steps of a safe write that pass until the test arms them. Then each write waits at the gate
// before its sync, until the test opens the gate.
private final class ArmedGate: Sendable {
    let gate = TestGate()
    private let armed = Mutex(false)

    func arm() { armed.withLock { $0 = true } }

    var steps: WriteSteps {
        let system = WriteSteps.system
        return WriteSteps(
            sync: { [self] handle in
                if armed.withLock({ $0 }) { gate.passBlocking() }
                try system.sync(handle)
            }, rename: system.rename)
    }
}

// The session input of the shell: the test checks only which rounds get it.
@MainActor
private final class ShellInput: PromptInput {
    func send(_ session: String, _ text: String) async throws(InputRefusal) {}
    func interrupt(_ session: String) async throws(InputRefusal) {}
    func hasUnsentText(_ session: String) -> Bool { false }
}

@MainActor
private final class Harness {
    let folder: TemporaryFolder
    let settings: SettingsStore
    let layout: ReviewsLayout
    let github: FakeGitHub
    let clock = ManualClock()
    let wall = Wall()
    let notifier = FakeNotifier()
    let health: HealthReporter
    let events: AsyncStream<HealthEvent>
    let log = Recorder<ReviewsLogEvent>()
    let parts: ReviewsParts
    // Each close of Reviews, which closes the trust panel in the app.
    let closes = Recorder<Void>()
    // The registry, the session commands and the fake claude of the PR sessions.
    let deps = FakeActionDeps()
    // The git that holds each clone, when the part has clones. Its runner runs the grace of a
    // stop on gitClock.
    let holding: HoldingGit?
    let gitClock = ManualClock()

    // state is the text of a state.json that is in the Reviews folder before the first open.
    // holding gives the part a repo store whose git holds each clone (HoldingGit), and the
    // folder of the test as the home of the trust read. sessions gives the part a repo store
    // with the real git (its sources are missing, so each clone fails) and the parts of the PR
    // sessions, so the review rounds run. board is the ticket board the app gives the part.
    init(
        _ toReview: [[String: Any]] = [Poll.pr(101)], mine: [[String: Any]] = [],
        state: String? = nil,
        steps: WriteSteps = .system, holding: Bool = false, sessions: Bool = false,
        board: (any TicketBoard)? = nil
    ) async throws {
        folder = try TemporaryFolder()
        let holding = holding ? try HoldingGit(in: folder) : nil
        self.holding = holding
        settings = await SettingsStore.open(
            file: folder.url.appending(path: "settings.json"), log: Recorder<StoreEvent>())
        layout = ReviewsLayout(
            folder: folder.url.appending(path: ".bifrost/reviews", directoryHint: .isDirectory))
        if let state {
            try FileManager.default.createDirectory(
                at: layout.folder, withIntermediateDirectories: true)
            try Data(state.utf8).write(to: layout.stateFile)
        }
        github = FakeGitHub(answers: ["poll": .success(try Poll.answer(toReview, mine: mine))])
        (health, events) = HealthReporter.make()
        let wall = wall
        var repos: RepoStore?
        if let holding {
            let env = [
                "PATH": "/usr/bin:/bin", "HOME": folder.path, "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null",
            ]
            let git = RepoGit(
                path: holding.path, environment: env, layout: layout,
                localRemotesForTestHome: true, runner: ProcessRunner(clock: gitClock))
            let sources = folder.path
            repos = RepoStore(
                layout: layout, git: git,
                cloneAddress: { URL(filePath: "\(sources)/\($0.key).git") }, clock: clock,
                log: log)
        }
        var sessionParts: SessionParts?
        if sessions {
            let env = [
                "PATH": "/usr/bin:/bin", "HOME": folder.path, "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null",
            ]
            let git = RepoGit(
                path: testGit, environment: env, layout: layout,
                localRemotesForTestHome: true, runner: ProcessRunner())
            let sources = folder.path
            repos =
                repos
                ?? RepoStore(
                    layout: layout, git: git,
                    cloneAddress: { URL(filePath: "\(sources)/\($0.key).git") }, clock: clock,
                    log: log)
            sessionParts = SessionParts(
                claude: deps.claudeRunner(), registry: deps.registry,
                actions: deps.makeActions(), skills: folder.url,
                userHome: folder.url,
                testPrefix: true)
        }
        parts = ReviewsParts(
            settings: settings, layout: layout, access: github, notifier: notifier,
            health: health, storeLog: Recorder<StoreEvent>(), log: log, clock: clock,
            now: { wall.date }, focused: { false }, refused: {}, clicked: { _ in }, steps: steps,
            repos: repos, trustHome: holding == nil && !sessions ? nil : folder.url,
            sessions: sessionParts, closed: { [closes] in closes.record(()) }, board: board)
        parts.start()
    }

    // Change the settings with no confirm: a settings file, an import or the Debug test port.
    func set(_ change: @escaping (inout BifrostSettings.Settings) -> Void) async throws {
        _ = try await settings.edit(change)
    }

    // Settings > Pull requests, with a confirm dialog that always confirms and the links of the
    // consents to the part, as the shell gives them (Shell.settingsLinks).
    lazy var section: ReviewsSection = {
        let parts = parts
        let model = SettingsModel(
            store: settings,
            links: SettingsLinks(
                confirm: { _ in true },
                reviews: ReviewsLinks(confirmed: { parts.confirmed($0) })))
        return ReviewsSection(model: model)
    }()

    // Turn on "Address comments on my PRs automatically" as Settings does: the confirm, the save,
    // then the consent. Wait for the edit of the part.
    func confirmAutoFix() async {
        await confirm(.autoFix)
    }

    // Turn on a setting as Settings does: the confirm, the save, then the consent of the setting.
    // Wait for the edit of the part.
    func confirm(_ setting: AutomaticSwitch) async {
        #expect(await section.change(.automatic(setting), to: true))
        await parts.settled()
    }

    // The clone that opening a PR starts.
    func openRepo() throws {
        let repos = try #require(parts.repos)
        let repo = try #require(RepoName("owner-a/repo-a"))
        Task { try? await repos.clones.ensureClone(repo) }
    }

    // Turn Watch GitHub on and wait for the open, the edits of the open and the first poll.
    func watch() async throws {
        try await set { $0.reviewsWatch = true }
        #expect(await waitUntil { self.parts.watcher != nil })
        await parts.settled()
        await settle()
    }

    // Wait for the poll that runs and the timer of the next poll.
    func settle() async {
        while let task = parts.watcher?.pollTask { await task.value }
        await clock.waitForSleepers(1)
    }

    // True when the clock of git sleeps to the end of the grace of a stop: the SIGTERM went, and
    // the held git, which ignores it, still runs.
    func graceSleeps() -> Bool {
        gitClock.nextDeadline == gitClock.now.advanced(by: RepoGit.stopGrace)
    }

    // Turn Watch GitHub off and wait for the close of the store.
    func unwatch() async throws {
        try await set { $0.reviewsWatch = false }
        #expect(await waitUntil { self.parts.watcher == nil })
        await parts.settled()
    }

    // What the panel shows, with claude found.
    func snapshot() -> ReviewsSnapshot {
        ReviewsParts.snapshot(settings: settings.settings, parts: parts, claudeMissing: false)
    }

    func toReview() -> [String] {
        parts.watcher?.toReview.map(\.id.text) ?? []
    }

    func end() async {
        parts.stop()
        await parts.settled()
        folder.remove()
    }
}

// GitHub has your Request changes on PR 101 from a submission, while each poll still lists the
// request without it. The result is the PR.
@MainActor
private func sendRequestChanges(_ h: Harness) async throws -> PRKey {
    let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
    let head = try #require(CommitID(String(repeating: "a", count: 40)))
    let store = try #require(h.parts.store)
    let at = h.wall.date
    await store.update { state in
        var prState = state.prs[pr] ?? PRState()
        prState.recommendation = RecommendationMark(
            value: .requestChanges, why: "Two small bugs.", headSHA: head, reviewID: nil, at: at)
        state.prs[pr] = prState
    }
    h.github.answers["poll"] = .success(try Poll.answer([Poll.pr(101, head: head.hex)]))
    h.parts.run(.refresh)
    await h.settle()
    expectEqual(h.parts.watcher?.toReview.first?.draft, .requestChanges)
    let writes = try #require(h.parts.writes)
    writes.mayBeReviewed(pr)
    writes.reviewedFromDraft(
        pr,
        ConfirmedReview(
            .requestChanges, head: head.hex, at: Date(timeIntervalSince1970: 1_794_312_005)),
        on: head)
    await h.settle()
    return pr
}

// A Comment of a submission on the commit that may have reached GitHub, with its record on disk.
@MainActor
private func unsureComment(_ h: Harness, _ pr: PRKey, on head: CommitID) async throws {
    let store = try #require(h.parts.store)
    let writes = try #require(h.parts.writes)
    // As a submission keeps the request before it goes.
    writes.mayBeReviewed(pr)
    let sent = Submission(
        SentReview(.comment, run: nil, findings: [], body: "A point.", comments: []),
        account: Poll.viewer, commit: head, before: [], at: h.wall.date)
    #expect(await store.files.save(pr) { $0.submission = sent })
    #expect(writes.waitsForPoll(pr))
}

// What Reviews does after a poll, in the order it does it: each question that it asks GitHub, with
// its PR, from the last poll on.
@MainActor
private final class AfterPoll {
    var asked: [String] = []
    // Whether the clones had heard of the poll when the rounds first changed the state for it.
    // nil: the rounds changed nothing.
    var clonesWereFirst: Bool?

    init(_ h: Harness) {
        h.github.onRead = { [weak self] name in
            if name == PollQuery.name { self?.asked = [] }
            if name.hasPrefix("run ") { self?.asked.append(name) }
        }
        h.github.onQuery = { [weak self] query in
            if case .int(let pr)? = query.variables["number"] {
                self?.asked.append("\(query.name) \(pr)")
            }
            return nil
        }
    }

    // Watch the next change of the state. A poll that says the same as the one before it changes
    // nothing itself, so that's the rounds.
    func watchState(_ h: Harness) throws {
        let (store, parts, last) = (try #require(h.parts.store), h.parts, h.parts.setupTask)
        withObservationTracking {
            _ = store.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated { self?.clonesWereFirst = parts.setupTask != last }
        }
    }
}

// The check of it after a good poll, which reads your own reviews. count: how many of those reads
// there have been by then.
@MainActor
private func checked(_ h: Harness, _ pr: PRKey, _ count: Int) async throws {
    let submitter = try #require(h.parts.submitter)
    #expect(
        await waitUntil {
            let reads = h.github.calls.filter { $0 == .read(DraftQueries.ownReviewsName) }
            return reads.count == count && submitter.steps[pr] == nil
        })
}

// The same Comment as GitHub lists it once it's there.
private func savedComment(on head: CommitID, at: Date) -> Data {
    DraftAnswers.ownReviews([
        OwnReview(
            id: "PRR_1", state: .commented, commit: head.hex, submittedAt: at, body: "A point.",
            comments: [])
    ])
}

// Put a question of the ask on the PR's item, a minute old, and build the rows again with no
// poll. The result is the item.
@MainActor
private func ask(_ h: Harness, _ pr: PRKey, _ ask: Ask, item: String = "PRRT_1") async throws
    -> NodeID
{
    let store = try #require(h.parts.store)
    let thread = try #require(NodeID(item))
    let at = h.wall.date
    await store.update { state in
        var prState = state.prs[pr] ?? PRState()
        prState.questions[thread] = Question(
            text: "The reviewer wants the reply shorter.", ask: ask, line: "It's a fair point.",
            place: "src/a.swift line 3", author: "user-b", body: "Shorten it.",
            url: URL(string: "https://github.com/owner-a/repo-a/pull/55#discussion_r1"),
            kind: .thread, at: at.addingTimeInterval(-60), seenUntil: at)
        state.prs[pr] = prState
    }
    h.parts.watcher?.refreshTimes()
    return thread
}

@MainActor
@Suite("the Reviews part", .serialized, .testTimeLimit)
struct ReviewsPartsTests {
    @Test func watchGitHubOnOpensTheStoreAndStartsTheWatcher() async throws {
        let h = try await Harness()
        #expect(h.parts.watcher == nil && h.parts.store == nil)
        let off = h.snapshot()
        expectEqual(off.phase, .off)
        try await h.watch()
        #expect(h.parts.store != nil && h.parts.storeProblem == nil)
        expectEqual(h.github.calls, [.read("poll")])
        #expect(FileManager.default.fileExists(atPath: h.layout.lockFile.path))
        let on = h.snapshot()
        #expect(on.phase == .on && on.lastPoll == h.wall.date)
        expectEqual(on.toReview.map(\.id.text), ["owner-a/repo-a#101"])
        expectEqual(h.log.values.first, .started(interval: .seconds(120)))
        await h.end()
    }

    // The snapshot of the panel carries the flag of a refresh that the user asked for.
    @Test func theSnapshotShowsARefreshOfTheUser() async throws {
        let h = try await Harness()
        try await h.watch()
        #expect(!h.snapshot().refreshing)
        let watcher = try #require(h.parts.watcher)
        watcher.refresh()
        #expect(h.snapshot().refreshing)
        await watcher.pollTask?.value
        #expect(!h.snapshot().refreshing)
        await h.end()
    }

    // The links of Settings to the scopes of the gh login: the warning follows the watcher, and a
    // read asked for by Settings replaces the answer. The Shell gives these two calls to Settings
    // (Shell.settingsLinks). A test of the Shell can't set the scopes, because the Shell makes
    // its own gh access, so this test covers the part that the links call.
    @Test func theScopeLinksFollowTheWatcher() async throws {
        let h = try await Harness()
        #expect(!h.parts.workflowScopeMissing)
        h.github.scopes = .success(GitHubScopes(names: ["repo"]))
        try await h.watch()
        await h.parts.watcher?.scopesReadTask?.value
        #expect(h.parts.workflowScopeMissing)
        h.github.scopes = .success(GitHubScopes(names: ["repo", "workflow"]))
        await h.parts.readScopes()
        #expect(!h.parts.workflowScopeMissing)
        await h.end()
    }

    // A turn-off stops the watcher and the polls, closes the store and frees its lock, so a new
    // open takes it. A second turn-on opens the store again.
    @Test func watchGitHubOffStopsAndFreesTheLock() async throws {
        let h = try await Harness()
        try await h.watch()
        try await h.unwatch()
        #expect(h.parts.store == nil && h.parts.consents[.autoFix] == nil)
        await h.clock.waitUntilNoSleepers()
        let again = try await ReviewsStore.open(layout: h.layout, log: Recorder<StoreEvent>())
        await again.close().value
        try await h.watch()
        #expect(h.parts.store != nil && h.github.calls.count == 2)
        await h.end()
    }

    // The health log gets the poll, then the stop of Reviews at the turn-off.
    // A turn-off closes the trust panel (its claude ends), once.
    @Test func aTurnOffClosesTheTrustPanel() async throws {
        let h = try await Harness()
        try await h.watch()
        #expect(h.closes.values.isEmpty)
        try await h.unwatch()
        expectEqual(h.closes.values.count, 1)
        await h.end()
        expectEqual(h.closes.values.count, 1)
    }

    // A turn-off during a clone ends its git, and the close of the store waits for
    // it. The git ignores SIGTERM, so it ends at the SIGKILL of the end of the grace: when the
    // close ends, no git runs and its temporary folder went.
    @Test(.tags(.realProcess)) func aTurnOffDuringACloneEndsItsGit() async throws {
        let h = try await Harness(holding: true)
        let holding = try #require(h.holding)
        try await h.watch()
        try h.openRepo()
        try #require(await waitUntil { holding.clones.count == 1 })
        let clone = try #require(holding.clones.first)
        expectEqual(kill(clone.pid, 0), 0)
        try await h.set { $0.reviewsWatch = false }
        try #require(await waitUntil { h.graceSleeps() })
        expectEqual(kill(clone.pid, 0), 0)
        h.gitClock.advance(by: RepoGit.stopGrace)
        #expect(await waitUntil { h.parts.watcher == nil })
        await h.parts.settled()
        #expect(kill(clone.pid, 0) != 0)
        #expect(!FileManager.default.fileExists(atPath: clone.folder))
        await h.end()
    }

    // The quit stops the clones at once, and the store closes while they stop. A git that
    // ignores SIGTERM gets SIGKILL at the end of the grace, which is shorter than the wait of the
    // quit, and the quit waits for its end, so no git outlives the app.
    @Test(.tags(.realProcess)) func theQuitDuringACloneEndsItsGit() async throws {
        #expect(RepoGit.stopGrace < QuitWait.limit)
        let h = try await Harness(holding: true)
        let holding = try #require(h.holding)
        try await h.watch()
        try h.openRepo()
        try #require(await waitUntil { holding.clones.count == 1 })
        let clone = try #require(holding.clones.first)
        let quit = h.parts.closeForQuit()
        let ended = Recorder<Void>()
        let watching = Task {
            await quit.value
            ended.record(())
        }
        try #require(await waitUntil { h.graceSleeps() })
        // The store closed while git still runs: its lock is free.
        let freed = await waitUntil {
            guard let lock = try? ReviewsStore.takeLock(h.layout) else { return false }
            lock.release()
            return true
        }
        #expect(freed)
        #expect(ended.values.isEmpty)
        expectEqual(kill(clone.pid, 0), 0)
        h.gitClock.advance(by: RepoGit.stopGrace)
        await watching.value
        #expect(kill(clone.pid, 0) != 0)
        #expect(!FileManager.default.fileExists(atPath: clone.folder))
        await h.end()
    }

    @Test func watchGitHubOffRecordsStopped() async throws {
        let h = try await Harness()
        try await h.watch()
        try await h.unwatch()
        var seen: [HealthEvent] = []
        for await event in h.events {
            seen.append(event)
            if event == .stopped(.reviews) { break }
        }
        expectEqual(seen, [.poll(.reviews, .ok), .stopped(.reviews)])
        expectEqual(h.log.values.last, .stopped)
        await h.end()
    }

    // The folders that rounds may read reach the config of the rounds.
    @Test func theFoldersReachTheRounds() async throws {
        let h = try await Harness([Poll.pr(101)])
        try await h.watch()
        try await h.set { $0.reviewsFolders = ["~/.foo"] }
        #expect(await waitUntil { h.parts.config?.folders == ["~/.foo"] })
        await h.end()
    }

    // Show team requests, the ignore list and the poll interval reach the watcher.
    @Test func theSettingsReachTheWatcher() async throws {
        let h = try await Harness([
            Poll.pr(101), Poll.pr(7, owner: "owner-b", repo: "repo-c", team: true),
        ])
        try await h.watch()
        expectEqual(h.toReview(), ["owner-a/repo-a#101", "owner-b/repo-c#7"])
        try await h.set { $0.reviewsTeamRequests = false }
        #expect(await waitUntil { h.toReview() == ["owner-a/repo-a#101"] })
        try await h.set {
            $0.reviewsTeamRequests = true
            $0.reviewsIgnore = ["owner-a/*"]
        }
        #expect(await waitUntil { h.toReview() == ["owner-b/repo-c#7"] })
        // A new interval counts from the start of the wait that runs.
        try await h.set { $0.reviewsPollMinutes = 5 }
        #expect(await waitUntil { h.clock.sleeperCount == 1 })
        h.clock.advance(by: .seconds(299))
        expectEqual(h.github.calls.count, 1)
        let timer = h.parts.watcher?.pollTimerTask
        h.clock.advance(by: .seconds(1))
        await timer?.value
        await h.settle()
        expectEqual(h.github.calls.count, 2)
        await h.end()
    }

    // The take-over of an Electron state with "Address comments on my PRs automatically" on turns
    // the setting off with one edit, so no automatic round can start. Only the turn-on that
    // Settings makes after its confirm gives the consent and moves the start of new work.
    @Test func anImportedAutoFixWaitsForTheConfirm() async throws {
        let h = try await Harness()
        try await h.set { $0.reviewsAutoFix = true }
        try await h.watch()
        let store = try #require(h.parts.store)
        #expect(store.tookOver)
        #expect(!h.settings.settings.reviewsAutoFix)
        #expect(h.parts.consents[.autoFix] == false && store.state.autoFixConsent == false)
        #expect(!store.state.allowsAutoFix(true))
        let takeOver = store.state.fixFrom
        // The confirmed turn-on.
        h.wall.date += 600
        await h.confirmAutoFix()
        #expect(h.parts.consents[.autoFix] == true && h.settings.settings.reviewsAutoFix)
        #expect(store.state.autoFixConsent == true && store.state.fixFrom == h.wall.date)
        #expect(store.state.fixFrom != takeOver)
        #expect(store.state.allowsAutoFix(h.settings.settings.reviewsAutoFix))
        // The consent changed the state at once. Wait for the write of the current state.
        #expect(await store.saved(store.change { _ in }))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: h.layout.stateFile))
        expectEqual((saved as? [String: Any])?["autoFixConsent"] as? Bool, true)
        // A turn-off keeps the consent and stops the automatic rounds.
        try await h.set { $0.reviewsAutoFix = false }
        #expect(!store.state.allowsAutoFix(h.settings.settings.reviewsAutoFix))
        expectEqual(store.state.autoFixConsent, true)
        await h.end()
    }

    // A confirmed turn-on while Watch GitHub is off gives the consent at the next open of this
    // run, and the setting stays on. The next run finds the consent in the store, so the setting
    // stays on there too.
    @Test func aTurnOnWhileTheStoreIsClosedWaitsForTheNextOpen() async throws {
        let h = try await Harness()
        try await h.watch()
        try await h.unwatch()
        await h.confirmAutoFix()
        #expect(h.parts.consents[.autoFix] == nil && h.settings.settings.reviewsAutoFix)
        try await h.watch()
        #expect(h.parts.consents[.autoFix] == true && h.settings.settings.reviewsAutoFix)
        // The next run: the store keeps the consent, so the setting stays on.
        h.parts.stop()
        await h.parts.settled()
        let next = ReviewsParts(
            settings: h.settings, layout: h.layout, access: h.github, notifier: h.notifier,
            health: h.health, storeLog: Recorder<StoreEvent>(), log: h.log, clock: h.clock,
            now: { Date(timeIntervalSince1970: 1_794_312_000) }, focused: { false },
            refused: {}, clicked: { _ in })
        next.start()
        #expect(await waitUntil { next.store != nil })
        await next.settled()
                #expect(next.consents[.autoFix] == true && h.settings.settings.reviewsAutoFix)
        next.stop()
        await next.settled()
        h.folder.remove()
    }

    // A confirm that waited for a store ends with its run, so the next one turns the switch off,
    // and the Event log says which.
    @Test func aSwitchThatGoesOffForWantOfAConsentIsInTheEventLog() async throws {
        let h = try await Harness()
        try await h.watch()
        try await h.unwatch()
        await h.confirm(.fixCI)
        h.parts.stop()
        await h.parts.settled()
        #expect(h.settings.settings.reviewsFixCI)
        var lines: [String] = []
        let next = ReviewsParts(
            settings: h.settings, layout: h.layout, access: h.github, notifier: h.notifier,
            health: h.health, storeLog: Recorder<StoreEvent>(), log: h.log, clock: h.clock,
            now: { Date(timeIntervalSince1970: 1_794_312_000) }, focused: { false },
            refused: {}, clicked: { _ in }, eventLine: { lines.append($0) })
        next.start()
        try await h.set { $0.reviewsWatch = true }
        #expect(await waitUntil { next.store != nil })
        await next.settled()
        #expect(!h.settings.settings.reviewsFixCI)
        #expect(lines.count == 1 && lines[0].contains(ReviewsSettingsRow.fixCI.rawValue))
        next.stop()
        await next.settled()
        h.folder.remove()
    }

    // The hint of My PRs shows while the store has no consent, and goes at the consent.
    @Test func theHintShowsUntilTheConsent() async throws {
        let h = try await Harness()
        #expect(h.snapshot().phase == .off && !h.snapshot().needsConsent)
        try await h.watch()
        #expect(h.snapshot().needsConsent)
        await h.confirmAutoFix()
        #expect(!h.snapshot().needsConsent)
        try await h.set { $0.reviewsAutoFix = false }
        #expect(!h.snapshot().needsConsent)
        await h.end()
    }

    // A write of true with no confirm (the Debug test port, an import, a settings file) records
    // no consent, so no automatic round can start, and the next open turns the setting off.
    @Test func aWriteOfTrueWithNoConfirmRecordsNoConsent() async throws {
        let h = try await Harness()
        try await h.watch()
        let store = try #require(h.parts.store)
        try await h.set { $0.reviewsAutoFix = true }
        #expect(await waitUntil { h.parts.config?.autoFix == true })
        await h.parts.settled()
        #expect(h.parts.consents[.autoFix] == false && store.state.autoFixConsent == false)
        #expect(!store.state.allowsAutoFix(h.settings.settings.reviewsAutoFix))
        try await h.unwatch()
        try await h.watch()
        #expect(!h.settings.settings.reviewsAutoFix && h.parts.consents[.autoFix] == false)
        await h.end()
    }

    // A turn-off and a confirmed turn-on in quick succession, with no wait for the part to see
    // the settings, keep the consent and move the start of new work to the confirm.
    @Test func twoQuickChangesKeepAConfirmedConsent() async throws {
        let h = try await Harness()
        try await h.watch()
        let store = try #require(h.parts.store)
        await h.confirmAutoFix()
        #expect(await waitUntil { h.parts.config?.autoFix == true })
        h.wall.date += 600
        try await h.set { $0.reviewsAutoFix = false }
        await h.confirmAutoFix()
        #expect(store.state.autoFixConsent == true && store.state.fixFrom == h.wall.date)
        #expect(await waitUntil { h.parts.config?.autoFix == true })
        #expect(h.parts.consents[.autoFix] == true && h.settings.settings.reviewsAutoFix)
        await h.end()
    }

    // A settings file, an import or the Debug test port that turns on the settings of merge
    // conflicts and of failing CI gives no consent. The open of the store turns them off with the
    // automatic comment handling (one settings edit), and a later write of true while the store is
    // open records nothing, so the next open turns it off again.
    @Test func aSettingsFileThatTurnsOnConflictsGivesNoConsent() async throws {
        let h = try await Harness()
        try await h.set {
            $0.reviewsResolveConflicts = true
            $0.reviewsFixCI = true
        }
        try await h.watch()
        let store = try #require(h.parts.store)
        let settings = { h.settings.settings }
        #expect(!settings().reviewsResolveConflicts && !settings().reviewsFixCI)
        #expect(!settings().reviewsAutoFix)
        #expect(h.parts.consents[.resolveConflicts] == nil && h.parts.consents[.fixCI] == nil)
        #expect(store.state.conflictConsent == nil && store.state.ciConsent == nil)
        #expect(!store.state.allowsConflictFix(true) && store.state.ciConsent(true) == nil)
        try await h.set { $0.reviewsResolveConflicts = true }
        #expect(await waitUntil { h.parts.config?.resolveConflicts == true })
        await h.parts.settled()
        #expect(h.parts.consents[.resolveConflicts] == nil && store.state.conflictConsent == nil)
        #expect(settings().reviewsResolveConflicts)
        try await h.unwatch()
        try await h.watch()
        #expect(!settings().reviewsResolveConflicts && h.parts.consents[.resolveConflicts] == nil)
        await h.end()
    }

    // The confirmed turn-on of each setting records its own consent in the open store at once,
    // and moves no start of new work. The saved state holds both consents. A turn-off keeps the
    // consents and stops the work.
    @Test func theConfirmedTurnOnRecordsTheConsent() async throws {
        let h = try await Harness()
        try await h.watch()
        let store = try #require(h.parts.store)
        let fixFrom = store.state.fixFrom
        h.wall.date += 600
        await h.confirm(.resolveConflicts)
        #expect(h.parts.consents[.resolveConflicts] == true && h.parts.consents[.fixCI] == nil)
        #expect(store.state.conflictConsent == true && store.state.ciConsent == nil)
        #expect(store.state.allowsConflictFix(h.settings.settings.reviewsResolveConflicts))
        // The confirm says that the merges wait, so there's nothing to ask any more.
        #expect(h.parts.consents[.pushMerges] == false && !h.parts.asksAboutPushes)
        await h.confirm(.pushMerges)
        #expect(h.parts.consents[.pushMerges] == true && store.state.allowsMergePush(true))
        await h.confirm(.fixCI)
        #expect(h.parts.consents[.fixCI] == true && store.state.ciConsent == true)
        #expect(store.state.ciConsent(h.settings.settings.reviewsFixCI) != nil)
        #expect(store.state.fixFrom == fixFrom && store.state.autoFixConsent == false)
        expectEqual(h.parts.consents[.autoFix], false)
        // The consents changed the state at once. Wait for the write of the current state.
        #expect(await store.saved(store.change { _ in }))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: h.layout.stateFile))
        let fields = saved as? [String: Any]
        expectEqual(fields?["conflictConsent"] as? Bool, true)
        expectEqual(fields?["ciConsent"] as? Bool, true)
        try await h.set {
            $0.reviewsResolveConflicts = false
            $0.reviewsFixCI = false
        }
        #expect(!store.state.allowsConflictFix(h.settings.settings.reviewsResolveConflicts))
        #expect(store.state.ciConsent(h.settings.settings.reviewsFixCI) == nil)
        #expect(store.state.conflictConsent == true && store.state.ciConsent == true)
        await h.end()
    }

    // The old setting is on with its consent, so the user is asked once about the push, and until
    // the yes nothing is on. A yes turns the setting on with its consent, and a no leaves it off.
    // Neither is asked again, and a setting that a file turned on goes off at the open.
    @Test(arguments: [true, false])
    func theQuestionAboutPushingMergesIsAskedOnce(_ yes: Bool) async throws {
        let h = try await Harness()
        try await h.watch()
        try await h.unwatch()
        let data = try Data(contentsOf: h.layout.stateFile)
        var fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["conflictConsent"] = true
        try JSONSerialization.data(withJSONObject: fields).write(to: h.layout.stateFile)
        try await h.set {
            $0.reviewsResolveConflicts = true
            $0.reviewsPushMerges = true
        }
        try await h.watch()
        let store = try #require(h.parts.store)
        let settings = { h.settings.settings }
        #expect(settings().reviewsResolveConflicts && !settings().reviewsPushMerges)
        #expect(h.parts.asksAboutPushes && h.parts.consents[.pushMerges] == nil)
        #expect(!store.state.allowsMergePush(true))
        h.parts.run(.answerPushes(yes))
        #expect(!h.parts.asksAboutPushes && store.state.mergePushConsent == yes)
        await h.parts.settled()
        #expect(await waitUntil { settings().reviewsPushMerges == yes })
        #expect(await waitUntil { h.parts.config?.pushMerges == yes })
        // A second answer changes nothing.
        h.parts.run(.answerPushes(!yes))
        expectEqual(store.state.mergePushConsent, yes)
        try await h.unwatch()
        try await h.watch()
        #expect(!h.parts.asksAboutPushes && settings().reviewsPushMerges == yes)
        await h.end()
    }

    // A confirmed turn-on while Watch GitHub is off gives the consent at the next open of this
    // run, and the setting stays on. A turn-off before that open ends the wait of that setting
    // only, so a later write of true with no confirm goes off at the open.
    @Test func aConfirmWithNoStoreGivesTheConsentAtTheNextOpen() async throws {
        let h = try await Harness()
        try await h.watch()
        try await h.unwatch()
        await h.confirm(.resolveConflicts)
        await h.confirm(.fixCI)
        let settings = { h.settings.settings }
        #expect(h.parts.consents[.resolveConflicts] == nil && h.parts.consents[.fixCI] == nil)
        #expect(settings().reviewsResolveConflicts && settings().reviewsFixCI)
        try await h.set { $0.reviewsFixCI = false }
        #expect(await waitUntil { h.parts.config?.fixCI == false })
        try await h.set { $0.reviewsFixCI = true }
        #expect(await waitUntil { h.parts.config?.fixCI == true })
        try await h.watch()
        let store = try #require(h.parts.store)
        #expect(h.parts.consents[.resolveConflicts] == true && settings().reviewsResolveConflicts)
        expectEqual(store.state.conflictConsent, true)
        #expect(h.parts.consents[.fixCI] == nil && store.state.ciConsent == nil)
        #expect(!settings().reviewsFixCI)
        await h.end()
    }

    // A store that already holds the recorded consents of merge conflicts and of failing CI
    // keeps both settings on at its next open, also when a settings file turned them on.
    @Test func recordedConsentsKeepTheNewSettingsOnAtTheOpen() async throws {
        let h = try await Harness()
        try await h.watch()
        try await h.unwatch()
        // The file holds both consents, as after a confirmed turn-on of each in an earlier run.
        let data = try Data(contentsOf: h.layout.stateFile)
        var fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["conflictConsent"] = true
        fields["ciConsent"] = true
        try JSONSerialization.data(withJSONObject: fields).write(to: h.layout.stateFile)
        try await h.set {
            $0.reviewsResolveConflicts = true
            $0.reviewsFixCI = true
        }
        try await h.watch()
        let store = try #require(h.parts.store)
        let settings = { h.settings.settings }
        #expect(settings().reviewsResolveConflicts && settings().reviewsFixCI)
        #expect(h.parts.consents[.resolveConflicts] == true && h.parts.consents[.fixCI] == true)
        #expect(store.state.allowsConflictFix(settings().reviewsResolveConflicts))
        #expect(store.state.ciConsent(settings().reviewsFixCI) != nil)
        await h.end()
    }

    // The close of the quit ends only when the last save of the store is on the disk and the lock
    // is free: a consent that saves just before the quit is not lost, and nor is what you typed in
    // the last second. A stop after it does nothing more.
    @Test func theCloseOfTheQuitEndsAfterTheLastSave() async throws {
        let writes = ArmedGate()
        let h = try await Harness(steps: writes.steps)
        try await h.watch()
        writes.arm()
        #expect(await h.section.change(.automatic(.autoFix), to: true))
        #expect(await writes.gate.waitUntilHolding())
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        try #require(h.parts.store).files.type(pr) { $0.draft.summary = "Two points." }
        let quit = h.parts.closeForQuit()
        // The save waits at the gate, so the store keeps its lock.
        await #expect(throws: ReviewsStoreError.otherCopy) {
            try await ReviewsStore.open(layout: h.layout, log: Recorder<StoreEvent>())
        }
        writes.gate.openAll()
        await quit.value
        #expect(h.parts.store == nil && h.parts.watcher == nil)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: h.layout.stateFile))
        expectEqual((saved as? [String: Any])?["autoFixConsent"] as? Bool, true)
        let again = try await ReviewsStore.open(layout: h.layout, log: Recorder<StoreEvent>())
        expectEqual(again.state.autoFixConsent, true)
        expectEqual(again.files[pr].draft.summary, "Two points.")
        await again.close().value
        h.parts.stop()
        await h.end()
    }

    // A quit gives up after a while (QuitWait), and work that's still ending can take all of it. So
    // what you typed is on the disk before that ends. The work here reads a PR that left the list.
    @Test func aQuitSavesWhatYouTypedBeforeItWaitsForTheRounds() async throws {
        let head = String(repeating: "a", count: 40)
        let state = """
            {"version": 1, "prs": {"owner-a/repo-a#55": {"ci": {
            "chain": ["\(head)"], "fixes": 0, "retries": 0, "handled": [],
            "question": {"text": "CI still fails. What next?", "head": "\(head)",
            "jobs": ["test"], "at": 1794300000000, "byClaude": true}}}}}
            """
        let h = try await Harness([], state: state, sessions: true)
        let release = TestSignal()
        h.github.onRead = { name in
            if name != "poll" { await release.wait(for: "end of the read") }
        }
        try await h.watch()
        try #require(await waitUntil { h.github.calls.count > 1 })
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        try #require(h.parts.store).files.type(pr) { $0.draft.summary = "Two points." }
        let file = h.layout.reviewFile(pr)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let quit = h.parts.closeForQuit()
        #expect(
            await waitUntil {
                (try? String(contentsOf: file, encoding: .utf8))?.contains("Two points.") == true
            })
        // The read hasn't ended, so the store is still open.
        await #expect(throws: ReviewsStoreError.otherCopy) {
            try await ReviewsStore.open(layout: h.layout, log: Recorder<StoreEvent>())
        }
        release.send()
        await quit.value
        await h.end()
    }

    // With no claude there is no part: Watch GitHub on says that Claude Code is missing, while
    // the services still look for claude it says that Reviews starts, and Watch GitHub off says
    // that Reviews is off.
    @Test func withNoClaudeThePanelSaysWhy() {
        var settings = BifrostSettings.Settings()
        expectEqual(
            ReviewsParts.snapshot(settings: settings, parts: nil, claudeMissing: true).phase,
            .off)
        settings.reviewsWatch = true
        let missing = ReviewsParts.snapshot(settings: settings, parts: nil, claudeMissing: true)
        #expect(missing.phase == .noClaude && missing.toReview.isEmpty)
        let looking = ReviewsParts.snapshot(settings: settings, parts: nil, claudeMissing: false)
        expectEqual(looking.phase, .starting)
        expectEqual(
            ReviewsParts.snapshot(settings: nil, parts: nil, claudeMissing: true).phase, .off)
    }

    // A store of another copy of Bifrost: the panel shows why, and nothing polls.
    @Test func aRefusedStoreShowsWhyAndNeverPolls() async throws {
        let h = try await Harness()
        let other = try await ReviewsStore.open(layout: h.layout, log: Recorder<StoreEvent>())
        try await h.set { $0.reviewsWatch = true }
        #expect(await waitUntil { h.parts.watcher != nil })
        await h.parts.settled()
        #expect(h.parts.storeProblem == .otherCopy && h.parts.store == nil)
        expectEqual(h.parts.watcher?.refusal, .otherCopy)
        let snapshot = h.snapshot()
        expectEqual(snapshot.phase, .refused(.otherCopy))
        #expect(h.github.calls.isEmpty)
        // The settings do not start a poll.
        try await h.set { $0.reviewsPollMinutes = 1 }
        await h.parts.settled()
        #expect(h.github.calls.isEmpty)
        await other.close().value
        await h.end()
    }

    // The other copy quits. The next look finds that, at the pace of the polls or with a Refresh,
    // and Reviews starts here with no turn-off and on.
    @Test(arguments: [false, true])
    func reviewsStartsOnceTheOtherCopyHasQuit(byRefresh: Bool) async throws {
        let h = try await Harness()
        let other = try await ReviewsStore.open(layout: h.layout, log: Recorder<StoreEvent>())
        try await h.set { $0.reviewsWatch = true }
        #expect(await waitUntil { h.parts.watcher != nil })
        func look() async {
            if byRefresh { return h.parts.run(.refresh) }
            await h.clock.waitForSleepers(1)
            h.clock.advance(by: .seconds(h.settings.settings.reviewsPollMinutes * 60))
        }
        await look()
        await h.parts.settled()
        #expect(h.parts.storeProblem == .otherCopy && h.github.calls.isEmpty)
        await other.close().value
        await look()
        #expect(await waitUntil { h.parts.store != nil })
        await h.settle()
        expectEqual(h.toReview(), ["owner-a/repo-a#101"])
        await h.end()
    }

    // With Watch GitHub off nothing stops a session. Remove all copies leaves the copy it runs in,
    // and names it.
    @Test(.tags(.realProcess)) func removeAllCopiesLeavesOneThatASessionRunsIn() async throws {
        let h = try await Harness(sessions: true)
        let repo = try #require(RepoName("owner-a/repo-a"))
        let copy = h.layout.worktree(repo, number: 101)
        let inside = copy.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let file = copy.appending(path: "a.txt")
        try Data("mine".utf8).write(to: file)
        h.deps.lists.active = [
            AgentEntry(
                sessionId: "0b2c9a52-7a0e-4b57-9a0c-1d7f4a2f9f10",
                cwd: inside.path(percentEncoded: false), isBackground: true, startedAt: 1,
                name: "bifrost-test-s", status: .busy, pid: 4242, id: "0b2c9a52")
        ]
        await h.deps.start()
        await expectEqual(h.parts.removeAllClones(), CopyTexts.kept([repo]))
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        await h.end()
    }

    // A clone that git can't read stays, and Settings gets its folder to show in Finder. It's gone
    // from there once a removal finds nothing like it.
    @Test(.tags(.realProcess)) func aRemovalKeepsTheFolderOfADamagedClone() async throws {
        let h = try await Harness(sessions: true)
        let clone = h.layout.clone(try #require(RepoName("owner-a/repo-a")))
        let git = clone.appending(path: ".git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        try Data("ref: refs/heads/main\n".utf8).write(to: git.appending(path: "HEAD"))
        await h.deps.start()
        #expect(await h.parts.removeAllClones() != nil)
        expectEqual(h.parts.damagedClones, [clone])
        try FileManager.default.removeItem(at: clone)
        #expect(await h.parts.removeAllClones() == nil && h.parts.damagedClones.isEmpty)
        await h.end()
    }

    // Remove all copies while the store opens. The lock is Bifrost's own then.
    @Test func aRemovalWhileTheStoreOpensIsntRefused() async throws {
        let writes = ArmedGate()
        let h = try await Harness(steps: writes.steps, sessions: true)
        writes.arm()
        try await h.set { $0.reviewsWatch = true }
        // The first save of the open waits at the gate.
        #expect(await writes.gate.waitUntilHolding())
        let removal = Task { await h.parts.removeAllClones() }
        let deletion = Task { await h.parts.deleteSavedCopy("none") }
        await Task.yield()
        writes.gate.openAll()
        #expect(await removal.value == nil)
        #expect(await deletion.value != ReviewsStoreError.otherCopy.message)
        #expect(h.parts.store != nil)
        await h.settle()
        await h.end()
    }

    // The state of the test port: each row with its tab, its flash, its pause, the text at the
    // right and the step of its round, the consent and the problem line.
    // While the store is open, the review rounds run: at the open, a round of an earlier run that
    // was posting fails with its reason and posts nothing again. A turn-off stops the rounds.
    @Test func theRoundsRunWhileTheStoreIsOpen() async throws {
        let started = 1_794_300_000_000
        let file = """
            {"version": 1, "prs": {"owner-a/repo-a#101": {"round": {"phase": "posting",
            "startedAt": \(started), "at": \(started), "kind": "review"}}}}
            """
        let h = try await Harness(state: file, sessions: true)
        try await h.watch()
        let rounds = try #require(h.parts.rounds)
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        #expect(h.parts.store?.state.prs[pr]?.round == nil)
        expectEqual(
            h.parts.store?.state.prs[pr]?.lastError, RoundFailure.closedWhilePosting.message)
        #expect(h.github.calls.allSatisfy { if case .write = $0 { false } else { true } })
        expectEqual(h.toReview(), ["owner-a/repo-a#101"])
        expectEqual(
            h.parts.watcher?.toReview.first?.state,
            .toReview(
                .failed(
                    RoundFailure.closedWhilePosting.message)))
        try await h.unwatch()
        #expect(h.parts.rounds == nil)
        #expect(rounds.queue.running.isEmpty)
        await h.parts.setupTask?.value
        await h.end()
    }

    // Resolve conflicts queues a conflict round for a PR of the user with conflicts, with the
    // setting "Resolve merge conflicts automatically" off: the round runs and its clone fails here,
    // which the conflict mark of the pair shows.
    @Test func resolveNowQueuesAConflictRound() async throws {
        let h = try await Harness([], mine: [Poll.conflicting(55)], sessions: true)
        let pr = try #require(PRKey(text: "owner-a/repo-a#55"))
        try await h.watch()
        let store = try #require(h.parts.store)
        #expect(store.state.prs[pr]?.conflict == nil && store.state.queue.isEmpty)
        h.parts.run(.resolveNow(pr))
        #expect(await waitUntil { store.state.prs[pr]?.conflict != nil })
        try await h.unwatch()
        await h.end()
    }

    // The flow of a PR with a question about failed CI: Send with a text answer
    // queues one CI round, with the jobs waiting in the queue, and "Dismiss" marks the head
    // as the head of the user and queues nothing.
    @Test func aCIAnswerQueuesACIRound() async throws {
        let head = String(repeating: "a", count: 40)
        let file = """
            {"version": 1, "ciConsent": true, "prs": {"owner-a/repo-a#55": {"ci": {
            "chain": ["\(head)"], "fixes": 0, "retries": 0, "handled": [],
            "question": {"text": "CI still fails. What next?", "head": "\(head)",
            "jobs": ["test"], "at": 1794300000000, "byClaude": true}}}}}
            """
        let h = try await Harness([], mine: [Poll.conflicting(55)], state: file, sessions: true)
        let pr = try #require(PRKey(text: "owner-a/repo-a#55"))
        try await h.set { $0.reviewsFixCI = true }
        try await h.watch()
        let store = try #require(h.parts.store)
        let rounds = try #require(h.parts.rounds)
        rounds.queue.isReady = { _ in false }
        let flow = try #require(h.parts.proposalsFlow(for: pr))
        expectEqual(flow.card(.ci)?.summary, "CI still fails. What next?")
        flow.setDraft(.ci, "Try the other job.")
        await flow.send(.ci)
        expectEqual(store.state.prs[pr]?.ci?.question?.answer, "Try the other job.")
        expectEqual(store.state.queue.filter { $0.pr == pr && $0.kind == .ci }.count, 1)
        expectEqual(flow.card(.ci)?.phase, .working)
        // The panel and the PR Workspace have a flow each, and both say it's on its way.
        expectEqual(h.parts.proposalsFlow(for: pr)?.card(.ci)?.phase, .working)
        // With the round called off nothing works on it, so no card says so.
        await rounds.cancelRequest(pr)
        #expect(store.state.queue.isEmpty && flow.card(.ci) == nil)
        #expect(h.parts.proposalsFlow(for: pr)?.card(.ci) == nil)
        // A round that can't start gives the card back with Try again, which takes the answer
        // along.
        await store.update { $0.prs[pr]?.ci?.question?.answer = nil }
        flow.setDraft(.ci, "Try the other job.")
        rounds.queue.isReady = { _ in true }
        await flow.send(.ci)
        #expect(
            await waitUntil {
                store.state.prs[pr]?.round == nil && store.state.queue.isEmpty
            })
        #expect(flow.card(.ci)?.phase == .ready && flow.card(.ci)?.step == .again)
        expectEqual(
            store.state.prs[pr]?.ci?.question?.answered?.answer, "Try the other job.")
        rounds.queue.isReady = { _ in false }
        let commit = try #require(CommitID(head))
        await store.update { state in
            state.queue = []
            state.prs[pr]?.ci?.question = CIQuestion(
                text: "CI still fails. What next?", head: commit, jobs: ["test"],
                at: Date(timeIntervalSince1970: 1_794_300_000), byClaude: true)
        }
        let again = try #require(h.parts.proposalsFlow(for: pr))
        await again.handleMyself(.ci)
        expectEqual(store.state.prs[pr]?.ci?.userHandles?.hex, head)
        #expect(store.state.prs[pr]?.ci?.question == nil)
        #expect(store.state.queue.isEmpty)
        try await h.unwatch()
        await setupEnded(h.parts)
        await h.end()
    }

    // While the store is open, the Approve button has its flow, and the PR Workspace gets one
    // while the rounds run. A turn-off drops them.
    @Test func thePanelsThatWriteFollowTheStore() async throws {
        let h = try await Harness(sessions: true)
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        #expect(h.parts.approver == nil)
        try await h.watch()
        #expect(h.parts.approver != nil)
        // A merge knows of an update of the same PR. Both that and your small changes ask GitHub,
        // which has no answer here.
        let updater = try #require(h.parts.updater)
        #expect(h.parts.merger?.updates === updater)
        await updater.update(pr, try FakeBranch().read(), click: UserClick())
        expectEqual(updater.results[pr].map { $0 != .switchedOff }, true)
        let own = try #require(h.parts.ownChanges)
        await own.make(.ready(asked: []), on: pr, click: UserClick())
        expectEqual(own.results[OwnChanges.Place(pr)].map { $0 != .switchedOff }, true)
        expectEqual(h.parts.proposalsFlow(for: pr)?.pr, pr)
        try await h.unwatch()
        #expect(h.parts.approver == nil)
        #expect(h.parts.updater == nil && h.parts.proposalsFlow(for: pr) == nil)
        #expect(h.parts.ownChanges == nil)
        await h.parts.setupTask?.value
        await h.end()
    }

    // With the links to the open store, a click on a My PRs row with a proposal opens the PR
    // Workspace at it, and the flow of the store (ReviewsParts.proposalsFlow) has the proposal's
    // card with its three actions.
    @Test func aRowWithProposalsOpensThePRWorkspace() async throws {
        let h = try await Harness([], mine: [Poll.conflicting(55)], sessions: true)
        let pr = try #require(PRKey(text: "owner-a/repo-a#55"))
        try await h.watch()
        let rounds = try #require(h.parts.rounds)
        rounds.queue.isReady = { _ in false }
        let thread = try await ask(h, pr, .reply("Thanks, I've shortened it."))
        expectEqual(h.parts.watcher?.mine.first?.questions, 1)
        let (parts, settings) = (h.parts, h.settings)
        let links = ReviewsPanelLinks()
        links.snapshot = {
            ReviewsParts.snapshot(
                settings: settings.settings, parts: parts, claudeMissing: false)
        }
        let opened = Recorder<PRKey>()
        links.openReview = { if $1 == .proposals { opened.record($0) } }
        let model = ReviewsPanelModel(
            links: links, opener: FakeOpener(), look: PanelLook(), menu: { nil },
            clock: ManualClock(), now: { Date() })
        model.click(pr, command: false)
        expectEqual(opened.values, [pr])
        let card = try #require(parts.proposalsFlow(for: pr)?.cards.first)
        #expect(card.id == .item(thread) && card.tag == .reply)
        expectEqual(card.actions, [.apply, .askForChanges, .handleMyself])
        try await h.unwatch()
        await h.parts.setupTask?.value
        await h.end()
    }

    // Apply on a card goes to the rounds (ReviewRounds.applyProposals), which read the PR fresh
    // before anything else: with no answer from GitHub, nothing is written and the card says why.
    // The rounds and the cards read the workflow scope that the watcher knows, so a workflow
    // change says what to run.
    @Test func applyGoesThroughTheRounds() async throws {
        let h = try await Harness([], mine: [Poll.conflicting(55)], sessions: true)
        let pr = try #require(PRKey(text: "owner-a/repo-a#55"))
        h.github.scopes = .success(GitHubScopes(names: ["repo"]))
        try await h.watch()
        await h.parts.watcher?.scopesReadTask?.value
        let rounds = try #require(h.parts.rounds)
        rounds.queue.isReady = { _ in false }
        #expect(rounds.lacksWorkflowScope())
        let reply = try await ask(h, pr, .reply("Thanks, I've shortened it."))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let workflow = try await ask(
            h, pr,
            .change(
                HeldChange(
                    owner: try #require(NodeID("PRRT_2")), commit: head, base: head,
                    message: "ci: read-only jobs", paths: [".github/workflows/ci.yml"],
                    stat: DiffStat(files: 1, added: 1, removed: 1))),
            item: "PRRT_2")
        let flow = try #require(h.parts.proposalsFlow(for: pr))
        expectEqual(flow.card(.item(workflow))?.phase, .noWorkflowScope)
        expectEqual(flow.card(.item(reply))?.actions.contains(.apply), true)
        await flow.apply(.item(reply))
        let card = try #require(flow.card(.item(reply)))
        guard case .blocked(let reason) = card.phase else {
            Issue.record("The card shows \(card.phase), not why Apply stopped.")
            return
        }
        #expect(
            reason.hasPrefix(
                "Bifrost couldn't load this pull request from GitHub, so nothing was posted."))
        #expect(h.github.calls.allSatisfy { if case .write = $0 { false } else { true } })
        let store = try #require(h.parts.store)
        #expect(store.state.prs[pr]?.questions[reply]?.answer == nil)
        #expect(store.state.prs[pr]?.outbox == nil)
        try await h.unwatch()
        await h.parts.setupTask?.value
        await h.end()
    }

    // The panel reads the threads the last poll shows resolved from the rounds, so a card on one
    // offers no Revise, which no round would take.
    @Test func aCardOnAResolvedThreadOffersNoAskForChanges() async throws {
        let h = try await Harness(
            [], mine: [Poll.conflicting(55, resolved: ["PRRT_1"])], sessions: true)
        let pr = try #require(PRKey(text: "owner-a/repo-a#55"))
        try await h.watch()
        let rounds = try #require(h.parts.rounds)
        rounds.queue.isReady = { _ in false }
        let thread = try #require(NodeID("PRRT_1"))
        expectEqual(rounds.resolvedThreads(pr), [thread])
        let resolved = try await ask(h, pr, .reply("Thanks, I've shortened it."))
        let open = try await ask(h, pr, .reply("Thanks, I've shortened it."), item: "PRRT_2")
        let flow = try #require(h.parts.proposalsFlow(for: pr))
        expectEqual(flow.card(.item(resolved))?.actions, [.apply, .handleMyself])
        expectEqual(flow.card(.item(open))?.actions, [.apply, .askForChanges, .handleMyself])
        try await h.unwatch()
        await h.parts.setupTask?.value
        await h.end()
    }

    // The rounds type their prompts through the session input that the shell gives the part.
    // They read it at the time of each turn, so an input that comes after the open of the store
    // counts, and the rounds of a later open get it too.
    @Test func theRoundsGetTheSessionInputOfTheShell() async throws {
        let h = try await Harness(sessions: true)
        try await h.watch()
        let rounds = try #require(h.parts.rounds)
        #expect(rounds.sessions.currentInput == nil)
        let input = ShellInput()
        h.parts.input = input
        #expect(rounds.sessions.currentInput === input)
        try await h.unwatch()
        await h.parts.setupTask?.value
        try await h.watch()
        #expect(h.parts.rounds !== rounds)
        #expect(h.parts.rounds?.sessions.currentInput === input)
        await h.parts.setupTask?.value
        await h.end()
    }

    // The rounds read the texts of ticket proposals through the board the app gives the part,
    // and the rounds of a later open get the same board.
    @Test func theRoundsGetTheTicketBoard() async throws {
        let board = FakeTicketBoard()
        let h = try await Harness(sessions: true, board: board)
        try await h.watch()
        let rounds = try #require(h.parts.rounds)
        #expect(rounds.board === board)
        try await h.unwatch()
        await h.parts.setupTask?.value
        try await h.watch()
        #expect(h.parts.rounds !== rounds)
        #expect(h.parts.rounds?.board === board)
        await h.parts.setupTask?.value
        await h.end()
    }

    // The cards read from the board why it can't read a ticket for now, and go back to reading
    // once it can.
    @Test func aTicketCardSaysWhatTheBoardWaitsFor() async throws {
        let board = FakeTicketBoard()
        let h = try await Harness(
            [], mine: [Poll.conflicting(55)], sessions: true, board: board)
        let pr = try #require(PRKey(text: "owner-a/repo-a#55"))
        try await h.watch()
        let rounds = try #require(h.parts.rounds)
        rounds.queue.isReady = { _ in false }
        board.wait = .oldVersion
        let edit = TicketEdit(
            key: "PTF-0808", field: .criteria, change: "Leave bots out.", reply: "Done.")
        let thread = try await ask(h, pr, .ticket(edit))
        let flow = try #require(h.parts.proposalsFlow(for: pr))
        expectEqual(
            flow.card(.item(thread))?.phase,
            .blocked(ProposalTexts.waiting(.oldVersion, key: "PTF-0808")))
        board.wait = nil
        let card = try #require(flow.card(.item(thread)))
        expectEqual(card.phase, .ready)
        expectEqual(card.reading, ProposalTexts.readingTicket(key: "PTF-0808", board: "board"))
        try await h.unwatch()
        await h.parts.setupTask?.value
        await h.end()
    }

    // The watcher keeps the row of a PR whose approval GitHub confirmed until the end of the
    // hold, also when the poll that follows the approval drops the PR. Then the row goes, with
    // no other poll.
    @Test func anApprovedRowStaysUntilTheEndOfTheHold() async throws {
        let h = try await Harness()
        try await h.watch()
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let store = try #require(h.parts.store)
        let at = h.wall.date
        let mark = RecommendationMark(
            value: .approve, why: "Nothing to change.", headSHA: head, reviewID: nil, at: at,
            target: "main")
        #expect(await store.files.save(pr) { $0.keepResult(of: mark) })
        await store.update { $0.prs[pr, default: PRState()].recommendation = mark }
        h.github.answers[DraftQueries.freshName] = .success(DraftAnswers.fresh(pr, head: head))
        let write = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: head, click: UserClick())
        h.github.answers[FakeGitHub.key(write)] = .success(
            DraftAnswers.written(write, state: "APPROVED"))
        // The poll after the approval has no request for the viewer any more.
        h.github.answers["poll"] = .success(try Poll.answer([]))
        let approver = try #require(h.parts.approver)
        let writes = try #require(h.parts.writes)
        try await approver.approve(pr, click: UserClick())
        await h.settle()
        expectEqual(h.github.calls.filter { $0 == .read("poll") }.count, 2)
        expectEqual(writes.progress(pr), .confirmed(.approve))
        expectEqual(h.toReview(), ["owner-a/repo-a#101"])
        // The confirmed approval made its Reviewed mark at once, and the held row keeps the PR
        // out of Reviewed until the hold ends. Then it's there, though no poll listed the review.
        expectEqual(store.state.reviewed[pr]?.verdict, .approve)
        expectEqual(h.parts.watcher?.reviewed.isEmpty, true)
        let hold = try #require(writes.holdTask(pr))
        h.clock.advance(by: ReviewWrites.hold)
        await hold.value
        #expect(writes.progress(pr) == nil && h.toReview().isEmpty)
        expectEqual(h.parts.watcher?.reviewed.map(\.id), [pr])
        expectEqual(h.github.calls.filter { $0 == .read("poll") }.count, 2)
        await h.end()
    }

    // GitHub can still list the request for a moment after it confirmed the approval. After the
    // hold, the row then says You approved and offers no Approve: it never goes back to the
    // state before the click.
    @Test func aConfirmedApprovalShowsYouApprovedWhileThePollIsBehind() async throws {
        let h = try await Harness()
        try await h.watch()
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let store = try #require(h.parts.store)
        let at = h.wall.date
        let mark = RecommendationMark(
            value: .approve, why: "Nothing to change.", headSHA: head, reviewID: nil, at: at,
            target: "main")
        #expect(await store.files.save(pr) { $0.keepResult(of: mark) })
        await store.update { $0.prs[pr, default: PRState()].recommendation = mark }
        h.github.answers[DraftQueries.freshName] = .success(DraftAnswers.fresh(pr, head: head))
        let write = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: head, click: UserClick())
        h.github.answers[FakeGitHub.key(write)] = .success(
            DraftAnswers.written(write, state: "APPROVED"))
        // The poll after the approval still lists the request, with no review of the viewer.
        h.github.answers["poll"] = .success(try Poll.answer([Poll.pr(101, head: head.hex)]))
        let approver = try #require(h.parts.approver)
        let writes = try #require(h.parts.writes)
        try await approver.approve(pr, click: UserClick())
        await h.settle()
        expectEqual(writes.progress(pr), .confirmed(.approve))
        let hold = try #require(writes.holdTask(pr))
        h.clock.advance(by: ReviewWrites.hold)
        await hold.value
        #expect(writes.progress(pr) == nil)
        let row = try #require(h.parts.watcher?.toReview.first)
        #expect(row.id == pr && row.status.text == "You approved" && row.approve == nil)
        await h.end()
    }

    // GitHub can still list the request for a moment after it confirmed a review of a submission.
    // The row then says You requested changes and offers neither the review nor a new one: it never
    // goes back to the state before the click.
    @Test func aConfirmedSendShowsYouRequestedChangesWhileThePollIsBehind() async throws {
        let h = try await Harness()
        try await h.watch()
        let pr = try await sendRequestChanges(h)
        let row = try #require(h.parts.watcher?.toReview.first)
        #expect(row.id == pr && row.status.text == "You requested changes")
        #expect(row.draft == nil && row.approve == nil && ReviewsMenu.buttons(row).isEmpty)
        // The send made its Reviewed mark at GitHub's time for the review, and the For review row
        // keeps the PR out of Reviewed.
        let mark = try #require(h.parts.store?.state.reviewed[pr])
        expectEqual(mark.verdict, .requestChanges)
        expectEqual(mark.reviewedAt, Date(timeIntervalSince1970: 1_794_312_005))
        expectEqual(h.parts.watcher?.reviewed.isEmpty, true)
        await h.end()
    }

    // The start of a new review round of the PR ends the review that Bifrost kept for it, so the
    // row follows the round and the polls again (ReviewRounds.reviewStarted).
    @Test func aNewRoundEndsAKeptReviewResult() async throws {
        let h = try await Harness(sessions: true)
        try await h.watch()
        let pr = try await sendRequestChanges(h)
        let writes = try #require(h.parts.writes)
        let answer = try #require(h.parts.watcher?.answer)
        expectEqual(writes.reviewedHere(answer).count, 1)
        expectEqual(h.parts.watcher?.toReview.first?.state, .toReview(.youRequestedChanges))
        h.parts.run(.review(pr))
        await h.parts.commandTask?.value
        let round = try #require(h.parts.rounds?.queue.task(of: pr))
        await round.value
        #expect(writes.reviewedHere(answer).isEmpty)
        let row = try #require(h.parts.watcher?.toReview.first)
        #expect(row.id == pr && row.state != .toReview(.youRequestedChanges))
        await h.parts.setupTask?.value
        await h.end()
    }

    // The snapshot carries the Reviewed and Closed rows of the watcher, and the Clear command of
    // the panel reaches it: the row goes, the state records the clear, and nothing goes to
    // GitHub.
    @Test func theClearCommandReachesTheWatcher() async throws {
        let h = try await Harness()
        h.github.answers["poll"] = .success(try Poll.answer([], reviewed: [Poll.reviewed(201)]))
        try await h.watch()
        let pr = try #require(PRKey(text: "owner-a/repo-a#201"))
        let shown = h.snapshot()
        #expect(shown.reviewed.map(\.id) == [pr] && shown.closed.isEmpty)
        expectEqual(shown.reviewed.first?.state, RowState.reviewed(.approve))
        h.parts.run(.clear([pr]))
        #expect(h.snapshot().reviewed.isEmpty)
        expectEqual(h.parts.store?.state.cleared[pr], h.wall.date)
        #expect(!h.github.calls.contains { if case .write = $0 { true } else { false } })
        await h.end()
    }

    // You approved a commit, the author pushed, and then you only replied, which GitHub lists as a
    // review of the new commit. The row counts from the approval as soon as your reviews are read.
    @Test func aReplyDoesNotHideNewCommitsInReviewed() async throws {
        let h = try await Harness(sessions: true)
        let pr = try #require(PRKey(text: "owner-a/repo-a#201"))
        let (old, head) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
        let (first, second) = ("2026-11-09T12:00:00Z", "2026-11-10T11:00:00Z")
        func at(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }
        var listed = Poll.reviewed(201, at: first, head: old)
        listed["headRefOid"] = head
        listed["recentCommits"] = [
            "nodes": [["commit": ["oid": old]], ["commit": ["oid": head]]]
        ]
        listed["latestReviews"] = [
            "nodes": [
                [
                    "author": ["login": Poll.viewer], "state": "COMMENTED", "submittedAt": second,
                    "commit": ["oid": head],
                ] as [String: Any]
            ]
        ]
        h.github.answers["poll"] = .success(try Poll.answer([], reviewed: [listed]))
        h.github.answers[DraftQueries.ownReviewsName] = .success(
            DraftAnswers.ownReviews([
                OwnReview(
                    id: "PRR_1", state: .approved, commit: old, submittedAt: try at(first),
                    body: "", comments: []),
                OwnReview(
                    id: "PRR_2", state: .commented, commit: head, submittedAt: try at(second),
                    body: "", comments: [.init(path: "a.txt", line: 1, body: "Thanks")],
                    isReply: true),
            ]))
        try await h.watch()
        await waitUntil { h.parts.store?.state.reviewed[pr]?.since == .count(1) }
        let mark = try #require(h.parts.store?.state.reviewed[pr])
        let approved = try at(first)
        #expect(mark.verdict == .approve && mark.reviewedAt == approved)
        expectEqual(h.parts.watcher?.reviewed.map(\.id), [pr])
        await h.end()
    }

    // ui-state.json keeps the folded groups of Reviewed and Closed by name. Only the names Bifrost
    // knows give folded groups, so an unknown name, from a newer copy say, reads as nothing.
    @Test func theFoldNamesReadAsTheGroupsBifrostKnows() {
        expectEqual(
            Shell.reviewsFolded(["approve", "comment", "merged", "closed"]),
            [
                .verdict(.approve), .verdict(.comment), .closure(.merged), .closure(.closed),
            ])
        let mixed = Shell.reviewsFolded(["requestChanges", "sideways", "APPROVED"])
        expectEqual(mixed, [.verdict(.requestChanges)])
        #expect(Shell.reviewsFolded(["sideways"]).isEmpty && Shell.reviewsFolded([]).isEmpty)
    }

    // The shell's links carry the folds between the panel and ui-state.json: a fold kept there
    // starts the panel with that group folded, and each fold in the panel is written back by
    // name. The services never start, so they only open their ui-state.json in the test's folder.
    @Test func theFoldsOfReviewedGoThroughUIState() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let identity = try #require(AppIdentity(bundleID: "com.example.app.native-dev"))
        let folders = DataFolders(identity: identity, home: folder.url)
        try folders.create()
        let plan = StartPlan(
            identity: identity, home: folder.url, realHome: folder.url.appending(path: "real"),
            testHome: true, folders: folders)
        let services = AppServices(
            plan: plan, home: folder.url, environment: ["PATH": "/nonexistent-bifrost-test"],
            processes: FakeProcessInspector(), clock: ManualClock(),
            speechEngine: { _ in FakeSpeechEngine() })
        await services.openUIStores()
        let uiState = try #require(services.uiState)
        uiState.change { $0.reviewsFolded = ["comment"] }
        let model = ReviewsPanelModel(
            links: Shell.reviewsLinks(services), opener: FakeOpener(), look: PanelLook(),
            menu: { nil }, clock: ManualClock(), now: { Date() })
        #expect(model.isFolded(.verdict(.comment)) && !model.isFolded(.verdict(.approve)))
        model.toggleGroup(.verdict(.approve))
        expectEqual(uiState.state.reviewsFolded, ["approve", "comment"])
        model.toggleGroup(.verdict(.comment))
        expectEqual(uiState.state.reviewsFolded, ["approve"])
        model.toggleGroup(.closure(.merged))
        expectEqual(uiState.state.reviewsFolded, ["approve", "merged"])
        await uiState.saveNow()
    }

    // A review of a submission that may have gone waits until the checks after two good polls of
    // the watcher, half a minute apart, didn't find it among your own.
    @Test func aWriteThatMayHaveGoneWaitsForThePollsOfTheWatcher() async throws {
        let h = try await Harness()
        try await h.watch()
        let writes = try #require(h.parts.writes)
        let watcher = try #require(h.parts.watcher)
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        h.github.answers[DraftQueries.ownReviewsName] = .success(DraftAnswers.ownReviews([]))
        try await unsureComment(h, pr, on: head)
        for (count, waits) in [(1, true), (2, false)] {
            #expect(writes.waitsForPoll(pr))
            h.wall.date += Submission.settleTime
            watcher.refresh()
            await h.settle()
            try await checked(h, pr, count)
            expectEqual(writes.waitsForPoll(pr), waits)
        }
        await h.end()
    }

    // An unsure Comment on the open store is checked against your own reviews after the next
    // good poll of the watcher: GitHub has it, so the row says You commented, the wait ends and
    // nothing can go again for that head.
    @Test func anUnsureCommentIsCheckedAfterTheNextPoll() async throws {
        let h = try await Harness()
        try await h.watch()
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let store = try #require(h.parts.store)
        let at = h.wall.date
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.recommendation = RecommendationMark(
                value: .approve, why: "the retry works", headSHA: head, reviewID: nil, at: at,
                findings: [Finding(kind: .minor, place: nil, body: "A point.", onDiff: false)])
            state.prs[pr] = prState
        }
        h.github.answers["poll"] = .success(try Poll.answer([Poll.pr(101, head: head.hex)]))
        h.github.answers[DraftQueries.ownReviewsName] = .success(
            savedComment(on: head, at: h.wall.date))
        let writes = try #require(h.parts.writes)
        try await unsureComment(h, pr, on: head)
        h.parts.run(.refresh)
        await h.settle()
        try await checked(h, pr, 1)
        #expect(!writes.waitsForPoll(pr) && store.files[pr].submission?.next == .done)
        #expect(h.github.calls.contains(.read(DraftQueries.ownReviewsName)))
        await h.settle()
        let row = try #require(h.parts.watcher?.toReview.first)
        #expect(row.id == pr && row.status.text == "You commented" && row.approve == nil)
        await h.end()
    }

    // What's saved of a PR goes 30 days after the PR closed or left every list, but never a text
    // you haven't sent or a review that may be on its way. An answer that GitHub cut can't tell
    // whether a PR is gone, and one that's listed again starts the 30 days again.
    @Test func whatIsSavedOfAPRGoesThirtyDaysAfterThePR() async throws {
        let h = try await Harness()
        try await h.watch()
        let files = try #require(h.parts.store).files
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let mark = RecommendationMark(
            value: .approve, why: "", headSHA: head, reviewID: nil, at: h.wall.date)
        let result = ReviewRun(mark)
        var edited = result
        edited.editedSummary = "Two points."
        func pr(_ number: Int) throws -> PRKey {
            try #require(PRKey(text: "owner-a/repo-a#\(number)"))
        }
        let (listed, gone, closed) = (try pr(101), try pr(102), try pr(103))
        let (typed, unsure) = (try pr(104), try pr(105))
        for pr in [listed, gone, closed] {
            #expect(await files.save(pr) { $0.keep(result) })
        }
        #expect(await files.save(typed) { $0.keep(edited) })
        #expect(
            await files.save(unsure) {
                $0.submission = Submission(
                    SentReview(.comment, run: nil, findings: [], body: "S", comments: []),
                    account: Poll.viewer, commit: head, before: [], at: h.wall.date)
            })
        h.github.answers[DraftQueries.ownReviewsName] = .failure(.timedOut)
        var merged = Poll.reviewed(103)
        merged["state"] = "MERGED"
        func poll(_ toReview: [Int], after days: Double, cut: Bool = false) async throws {
            h.wall.date += days * 86_400
            var answer = try Poll.answer(
                toReview.map { Poll.pr($0, head: head.hex) }, closed: [merged])
            if cut {
                answer = Data(
                    String(decoding: answer, as: UTF8.self)
                        .replacing("\"hasNextPage\":false", with: "\"hasNextPage\":true").utf8)
            }
            h.github.answers["poll"] = .success(answer)
            h.parts.run(.refresh)
            await h.settle()
        }
        // The first answer starts the 30 days of the closed one only, as it's cut.
        try await poll([101], after: 0, cut: true)
        try await poll([101], after: 29)
        expectEqual(Set(files.prs.filter { !files[$0].isEmpty }).count, 5)
        try await poll([101], after: 1)
        #expect(files[closed].isEmpty && !files[gone].isEmpty)
        // Back in a list, then gone again: 30 days from there.
        try await poll([101, 102], after: 27)
        try await poll([101], after: 1)
        try await poll([101], after: 29.5)
        #expect(!files[gone].isEmpty)
        try await poll([101], after: 1)
        #expect(files[gone].isEmpty && !files[listed].isEmpty)
        try await poll([101], after: 400)
        #expect(files[typed].runs == [edited] && files[unsure].submission != nil)
        await h.end()
    }

    // Everything that hears of a good poll does its part, in this order: the clones, the rounds,
    // your submissions, merges, branch updates, re-runs and small changes, the reviews you wrote
    // on github.com, and what's saved of PRs that have gone. Each has something here that it only
    // does after a poll, so one that's lost or moved changes what GitHub gets asked. That the last
    // two haven't swapped shows on 108: once what's saved of it has gone, its review looks like a
    // new one and gets read. The one move it can't see is the reviews from github.com among the
    // five before them, as those only start once the poll is through, so nothing changes then.
    @Test func eachPollReachesEveryListenerInOrder() async throws {
        let own = [Poll.ready(102)]
        let late = "2026-11-10T13:00:00Z"
        let h = try await Harness(mine: own, sessions: true)
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let keys = try (101...109).map { try #require(PRKey(text: "owner-a/repo-a#\($0)")) }
        func pr(_ number: Int) -> PRKey { keys[number - 101] }
        func answer(_ name: String, _ text: String) {
            h.github.answers[name] = .success(Data(text.utf8))
        }
        let closed = [108, 107].map { number in
            Poll.reviewed(number, at: late, head: head.hex).merging(["state": "MERGED"]) { $1 }
        }
        h.github.answers["poll"] = .success(
            try Poll.answer([Poll.pr(101, head: head.hex)], mine: own, closed: closed))
        try await h.watch()
        let store = try #require(h.parts.store)
        let seen = ReviewedVersion(
            commit: head, base: ReviewedBase(branch: "main", mergeBases: [head]),
            at: try Date(late, strategy: .iso8601))
        #expect(await store.files.save(pr(108)) { $0.lastReview = seen })

        // One write of each kind that GitHub never answered, so the next poll has to look for it.
        // Your submission is one too.
        try await unsureComment(h, pr(101), on: head)
        for write in [
            "updatePullRequestBranch", FakeGitHub.rerunKey, "markPullRequestReadyForReview",
            "mergePullRequest",
        ] {
            h.github.answers[write] = .failure(.timedOut)
        }
        h.github.answers[BranchQueries.nowName] = .success(try FakeBranch().answer())
        let updater = try #require(h.parts.updater)
        await updater.update(pr(104), try FakeBranch().read(), click: UserClick())
        #expect(updater.isInDoubt(pr(104)))

        answer(
            HeadQueries.name,
            """
            {"data":{"repository":{"pullRequest":{"state":"OPEN","headRefOid":"\(head.hex)",
            "isCrossRepository":false,"commits":{"nodes":[{"commit":{"oid":"\(head.hex)",
            "statusCheckRollup":{"state":"FAILURE","contexts":{"nodes":[],
            "pageInfo":{"hasNextPage":false}}}}}]}}}}}
            """)
        answer("run 21", #"{"name":"test","run_attempt":1,"status":"completed"}"#)
        let rerunner = try #require(h.parts.rerunner)
        let run = RerunOffer.Run(id: try #require(RunID(21)), name: "test", jobs: [])
        await rerunner.rerun(
            pr(105), RerunOffer(head: head, runs: [run]), click: UserClick())
        #expect(rerunner.isInDoubt(pr(105)))

        answer(
            OwnQueries.draftName,
            """
            {"data":{"repository":{"pullRequest":{"id":"PR_1","state":"OPEN","isDraft":true,
            "viewerCanUpdate":true,"reviewRequests":{"totalCount":0,"nodes":[]}}}}}
            """)
        let changes = try #require(h.parts.ownChanges)
        await changes.make(.ready(asked: []), on: pr(106), click: UserClick())
        #expect(changes.isInDoubt(OwnChanges.Place(pr(106))))
        await h.settle()

        // The rounds: 102 is listed again, and 109, with a card, isn't.
        let away = h.wall.date.addingTimeInterval(-60)
        let (listed, unlisted) = (pr(102), pr(109))
        _ = try await ask(h, unlisted, .reply("Thanks, I've shortened it."))
        await store.update { $0.prs[listed, default: PRState()].leftOutSince = away }
        let gone = h.wall.date.addingTimeInterval(-31 * 86_400)
        #expect(await store.files.save(pr(108)) { $0.goneSince = gone })

        // The merge asks for the poll itself.
        answer(
            MergeQueries.freshName,
            """
            {"data":{"repository":{"squashMergeAllowed":true,"mergeCommitAllowed":true,
            "rebaseMergeAllowed":false,"pullRequest":{"id":"PR_1","state":"OPEN","isDraft":false,
            "headRefOid":"\(head.hex)","baseRefName":"main","mergeStateStatus":"CLEAN",
            "isMergeQueueEnabled":false}}}}
            """)
        let after = AfterPoll(h)
        try after.watchState(h)
        let merger = try #require(h.parts.merger)
        let offer = MergeOffer(head: head, base: "main", method: .squash, methods: [.squash])
        await #expect(throws: MergeRefusal.failed(.timedOut)) {
            try await merger.merge(pr(103), offer, method: .squash, click: UserClick())
        }
        await h.settle()
        #expect(await waitUntil { after.asked.last == "\(DraftQueries.ownReviewsName) 107" })
        expectEqual(after.clonesWereFirst, true)
        expectEqual(
            after.asked,
            [
                "\(RequestQueries.stateName) 109", "\(DraftQueries.ownReviewsName) 101",
                "\(MergeQueries.freshName) 103", "\(BranchQueries.nowName) 104", "run 21",
                "\(OwnQueries.draftName) 106", "\(DraftQueries.ownReviewsName) 107",
            ])
        #expect(store.files[pr(108)].isEmpty)
        await setupEnded(h.parts)
        await h.end()
    }

    // Each start drops the refs of the commits you reviewed on a PR with nothing saved any more. A
    // PR whose file is there, was moved aside or is a later Bifrost's keeps its own.
    @Test(.tags(.realProcess)) func aStartDropsTheRefsOfPRsWithNothingSaved() async throws {
        let h = try await Harness(sessions: true)
        let repo = try #require(RepoName("owner-a/repo-a"))
        let clone = h.layout.clone(repo).path(percentEncoded: false)
        try FileManager.default.createDirectory(atPath: clone, withIntermediateDirectories: true)
        func git(_ args: String...) async -> String {
            let command = Command(
                testGit,
                ["-C", clone, "-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
                    + args,
                environment: [
                    "PATH": "/usr/bin:/bin", "HOME": h.folder.path, "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CONFIG_GLOBAL": "/dev/null",
                ], timeout: .seconds(30))
            return await ProcessRunner().run(command).stdout.trimmed()
        }
        _ = await git("init", "-q")
        let tree = await git("write-tree")
        let head = try #require(CommitID(await git("commit-tree", tree, "-m", "one")))
        let files: [(Int, String?)] = [
            (101, #"{"version": 1, "earlier": ["Mine."]}"#), (102, nil), (103, "{"),
            (104, #"{"version": 99}"#), (105, #"{"version": 1}"#),
        ]
        for (number, text) in files {
            _ = await git("update-ref", SeenRef(number: number, commit: head).name, head.hex)
            guard let text else { continue }
            let file = h.layout.reviewFile(try #require(PRKey(repo: repo, number: number)))
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try await h.watch()
        await h.parts.writes?.seen?.idle()
        let left = await git("for-each-ref", "--format=%(refname)", "refs/bifrost/seen/")
        let expected = [101, 103, 104].map { SeenRef(number: $0, commit: head).name }
        expectEqual(left.split(separator: "\n").map(String.init), expected)
        await h.end()
    }

    // The check usually finds an unsure Comment after the poll that dropped its request. The
    // comment still makes its Reviewed mark, from the For review PR of the answer before and at
    // GitHub's time for it, so the PR is in Reviewed though GitHub's search doesn't list the
    // review yet (R8).
    @Test func anUnsureCommentFoundAfterItsRequestWentLandsInReviewed() async throws {
        let h = try await Harness()
        try await h.watch()
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let at = h.wall.date.addingTimeInterval(5)
        h.github.answers[DraftQueries.ownReviewsName] = .success(savedComment(on: head, at: at))
        let writes = try #require(h.parts.writes)
        let store = try #require(h.parts.store)
        try await unsureComment(h, pr, on: head)
        h.github.answers["poll"] = .success(try Poll.answer([]))
        h.parts.run(.refresh)
        await h.settle()
        try await checked(h, pr, 1)
        #expect(!writes.waitsForPoll(pr) && store.files[pr].submission?.next == .done)
        let mark = try #require(h.parts.store?.state.reviewed[pr])
        #expect(mark.verdict == .comment && mark.reviewedAt == at && mark.title == "Change 101")
        await h.settle()
        expectEqual(h.parts.watcher?.toReview.isEmpty, true)
        expectEqual(h.parts.watcher?.reviewed.map(\.id), [pr])
        await h.end()
    }

    // This computer's clock can be behind GitHub's. An approval given here makes its mark at
    // GitHub's time for it, so a clear right after it holds against the poll that then lists the
    // same review, and the PR doesn't come back.
    @Test func aClearRightAfterAnApprovalHereHoldsWithThisClockBehind() async throws {
        let h = try await Harness()
        try await h.watch()
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let store = try #require(h.parts.store)
        let now = h.wall.date
        let mark = RecommendationMark(
            value: .approve, why: "Nothing to change.", headSHA: head, reviewID: nil, at: now,
            target: "main")
        #expect(await store.files.save(pr) { $0.keepResult(of: mark) })
        await store.update { $0.prs[pr, default: PRState()].recommendation = mark }
        h.github.answers[DraftQueries.freshName] = .success(DraftAnswers.fresh(pr, head: head))
        let write = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: head, click: UserClick())
        // GitHub's clock is five seconds ahead of this computer's.
        let github = "2026-11-10T12:00:05Z"
        let at = now.addingTimeInterval(5)
        h.github.answers[FakeGitHub.key(write)] = .success(
            DraftAnswers.written(write, state: "APPROVED", submittedAt: github))
        h.github.answers["poll"] = .success(try Poll.answer([]))
        let approver = try #require(h.parts.approver)
        let writes = try #require(h.parts.writes)
        try await approver.approve(pr, click: UserClick())
        await h.settle()
        let hold = try #require(writes.holdTask(pr))
        h.clock.advance(by: ReviewWrites.hold)
        await hold.value
        expectEqual(h.parts.watcher?.reviewed.map(\.id), [pr])
        expectEqual(store.state.reviewed[pr]?.reviewedAt, at)
        h.parts.run(.clear([pr]))
        expectEqual(store.state.cleared[pr], at)
        h.github.answers["poll"] = .success(
            try Poll.answer([], reviewed: [Poll.reviewed(101, at: github, head: head.hex)]))
        h.parts.run(.refresh)
        await h.settle()
        expectEqual(h.parts.watcher?.answer?.reviewed.map(\.key), [pr])
        #expect(h.parts.watcher?.reviewed.isEmpty == true && store.state.reviewed[pr] == nil)
        await h.end()
    }

    // With the links to the open store, Approve on a row where Claude found something above a nit
    // opens the review at the findings, and nothing goes.
    @Test func approveOnAFindingsRowOpensTheReview() async throws {
        let h = try await Harness()
        try await h.watch()
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let store = try #require(h.parts.store)
        let minor = Finding(
            kind: .minor, place: FindingPlace(path: "src/a.swift", line: 4, side: .right),
            body: "The retry has no limit.", onDiff: true)
        let mark = RecommendationMark(
            value: .approve, why: "the retry works", headSHA: head, reviewID: nil, at: h.wall.date,
            note: "What the change does.", findings: [minor], target: "main")
        await store.update { $0.prs[pr, default: PRState()].recommendation = mark }
        h.github.answers["poll"] = .success(try Poll.answer([Poll.pr(101, head: head.hex)]))
        h.parts.run(.refresh)
        await h.settle()
        expectEqual(h.parts.watcher?.toReview.first?.approveCheck, .findings)
        let (parts, settings) = (h.parts, h.settings)
        let links = ReviewsPanelLinks()
        links.snapshot = {
            ReviewsParts.snapshot(
                settings: settings.settings, parts: parts, claudeMissing: false)
        }
        links.approver = { parts.approver }
        links.writes = { parts.writes }
        let opened = Recorder<PRKey>()
        links.openReview = {
            expectEqual($1, .findings)
            opened.record($0)
        }
        let model = ReviewsPanelModel(
            links: links, opener: FakeOpener(), look: PanelLook(), menu: { nil },
            clock: ManualClock(), now: { Date() })
        model.approve(pr, click: UserClick())
        #expect(opened.values == [pr] && model.approval == nil)
        #expect(!h.github.calls.contains { if case .write = $0 { true } else { false } })
        await h.end()
    }

    @Test func theStateShowsTheFlashThePauseAndTheRoundOfEachRow() async throws {
        let started = 1_794_300_000_000
        let file = """
            {"version": 1, "prs": {"owner-a/repo-a#101": {"round": {"phase": "running",
            "startedAt": \(started), "at": \(started), "kind": "review"}}}}
            """
        let h = try await Harness(state: file)
        try await h.watch()
        // A new direct request after the first turn-on flashes.
        h.github.answers["poll"] = .success(
            try Poll.answer([Poll.pr(101), Poll.pr(102, requested: "2026-11-10T12:05:00Z")]))
        h.wall.date += 600
        h.parts.run(.refresh)
        await h.settle()
        func state() -> JSONValue {
            let parts = h.parts
            return TestPortMessage.reviews(
                ReviewsParts.snapshot(
                    settings: h.settings.settings, parts: parts, claudeMissing: false),
                consent: parts.consents[.autoFix], round: { parts.round(of: $0) })
        }
        let flashing: JSONValue = [
            "pr": "owner-a/repo-a#102", "tab": "toReview", "flash": true, "paused": false,
            "state": "",
        ]
        let reviewing: JSONValue = [
            "pr": "owner-a/repo-a#101", "tab": "toReview", "flash": false, "paused": false,
            "state": "Reviewing", "round": "running",
        ]
        expectEqual(
            state(),
            [
                "rows": [flashing, reviewing], "autoFixConsent": false, "problem": .null,
            ])
        let new = try #require(PRKey(text: "owner-a/repo-a#102"))
        h.parts.run(.pause(new))
        let paused: JSONValue = [
            "pr": "owner-a/repo-a#102", "tab": "toReview", "flash": false, "paused": true,
            "state": "Snoozed 60m",
        ]
        expectEqual(state().object?["rows"], [reviewing, paused])
        // A failed poll gives the gh line.
        h.github.answers["poll"] = .failure(.notLoggedIn)
        h.parts.run(.refresh)
        await h.settle()
        expectEqual(state().object?["problem"], .string(GitHubError.notLoggedIn.message))
        await h.end()
    }
}

// The end of the set-up task of the part, for at most the wait limit. A cancel of the test (its
// time limit) cancels the task too, so a set-up that never ends cannot hold the test.
@MainActor
private func setupEnded(
    _ parts: ReviewsParts, sourceLocation: SourceLocation = #_sourceLocation
) async {
    guard let task = parts.setupTask else { return }
    let done = TestSignal()
    Task {
        await task.value
        done.send()
    }
    _ = await withTaskCancellationHandler {
        await done.wait(for: "the end of the set-up", sourceLocation: sourceLocation)
    } onCancel: {
        task.cancel()
    }
}

// The Reviews settings reach the config of the rounds, the AI co-author line included.
@Suite("the Reviews config of the settings", .testTimeLimit)
struct ReviewsConfigOfSettingsTests {
    @Test func theCoAuthorSettingReachesTheConfig() {
        var settings = Settings()
        #expect(!ReviewsConfig(settings).aiCoAuthor && ReviewsConfig(settings).coAuthor == nil)
        settings.reviewsAICoAuthor = true
        settings.reviewsRequestModel = .opus
        expectEqual(ReviewsConfig(settings).coAuthor, CoAuthor(.opus))
    }
}

// The builds that only read, and the trial build among them, which writes to its one pull request
// and pushes nothing. What its filter lets through is in TrialWritesTests.
@MainActor
@Suite("the trial build", .testTimeLimit)
struct TrialBuildTests {
    // Both know of a pull request, and it only means something in one of them.
    @Test(arguments: [("trial", true), ("inside", false)])
    func theTrialBuildSendsAndInsideDoesNot(kind: String, isTrial: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let identity = try #require(AppIdentity(bundleID: "com.example.app.\(kind).native-dev"))
        let folders = DataFolders(identity: identity, home: folder.url)
        try folders.create()
        let poll = String(
            decoding: try Poll.answer(
                [Poll.pr(101), Poll.pr(102)], mine: isTrial ? [] : [Poll.ready(103)]),
            as: UTF8.self)
        let base = FakeRunner { command in
            let input = String(decoding: command.input ?? Data(), as: UTF8.self)
            return input.contains("query Poll(")
                ? ExecResult(.exited(0), stdout: poll) : ExecResult(.exited(1))
        }
        let pr = try #require(PRKey(text: "owner-a/repo-a#101"))
        let services = AppServices(
            plan: StartPlan(
                identity: identity, home: folder.url, realHome: URL(filePath: "/Users/someone"),
                testHome: true, folders: folders, trial: pr.text),
            home: folder.url, environment: ["PATH": "/nonexistent-bifrost-test"], runner: base,
            processes: FakeProcessInspector(), speechEngine: { _ in FakeSpeechEngine() },
            notifier: FakeNotifier())
        await services.start()
        let parts = try #require(services.reviews)
        #expect(await waitUntil { parts.watcher?.answer != nil })
        let links = Shell.reviewPageLinks(
            services, clipboard: FakeClipboard(), openOnGitHub: { _ in }, openSettings: {},
            explain: nil)
        // Neither starts an agent, so there's no Explain, though it's on in the app.
        #expect(services.readsOnly && services.claudeRunner == nil)
        let explain = Shell.makeExplainModel(
            services, store: ExplainStore(), folder: folder.url.appending(path: "explain"),
            isOn: true)
        #expect(!explain.isOffered)
        expectEqual(
            links.list().queue.rows.map(\.id.number).sorted(),
            (isTrial ? [101] : [101, 102, 103]))
        // Neither merges, though a row that's ready offers it.
        let ready = try #require(PRKey(text: "owner-a/repo-a#103"))
        #expect(links.merger == nil && links.mergeOffer(pr) == nil)
        expectEqual(links.mergeOffer(ready)?.offer.methods, isTrial ? nil : [.squash])
        #expect((links.updater?() != nil) == isTrial && (links.ownChanges?() != nil) == isTrial)
        #expect(!links.sendsFixes && !links.asksAboutPushes())
        // Neither runs a job again, and no agent could fix a check.
        #expect(links.rerunner == nil && links.fixer() == nil)
        // The agent's button is there, and off.
        #expect(links.readsOnly && links.agent(pr)?.row?.id == pr)
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        let facts = SubmitFacts(
            now: PRNow(key: pr, head: commit, target: "main", tip: commit), mergeBases: [commit],
            account: "viewer-a", isOwn: false, known: [], shows: { _ in true })
        let sheet = try #require(links.submission?(pr, facts, nil))
        #expect(sheet.onlyComments == isTrial && sheet.canChoose(.requestChanges) == !isTrial)

        let own = try #require(parts.ownChanges)
        await own.make(.ready(asked: []), on: pr, click: UserClick())
        expectEqual((own.results[.init(pr)] == .switchedOff), !isTrial)
        let submitter = try #require(parts.submitter)
        await submitter.postRemaining(pr, click: UserClick())
        expectEqual((submitter.stop(pr) == .switchedOff), !isTrial)
        let shown = try await BranchQueries.now(
            pr,
            on: GitHubClient(
                access: FakeGitHub(
                    answers: [BranchQueries.nowName: .success(try FakeBranch().answer())])))
        let updater = try #require(parts.updater)
        await updater.update(pr, shown, click: UserClick())
        expectEqual((updater.results[pr] == .switchedOff), !isTrial)

        services.stop()
        await parts.settled()
    }
}
