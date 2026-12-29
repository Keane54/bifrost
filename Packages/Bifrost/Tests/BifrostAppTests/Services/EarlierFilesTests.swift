import BifrostFoundation
import BifrostReviews
import BifrostReviewsTestSupport
import BifrostReviewsUI
import BifrostSessions
import BifrostSettings
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostApp
@testable import BifrostDailyUpdate
@testable import BifrostLayout
@testable import BifrostWindows

// The files that earlier versions wrote, opened by this one. Fixtures/Releases has every file of a
// Mac in the form that 1.0.0, 1.7.0 and 2.1.0 gave it, with made-up content and a value in each
// field that isn't its default. Everybody's files look like one of them, so these tests stay: a
// field that's still in somebody's file has to be read, and nothing may start on GitHub because a
// mark in there isn't understood any more.

private enum Release: String, CaseIterable, CustomTestStringConvertible {
    case first = "1.0.0"
    case middle = "1.7.0"
    case later = "2.1.0"

    var testDescription: String { rawValue }
}

// The paths of the values of old that new doesn't have, or has another value for. What new has
// besides them is fine, also in an item of a list, as a later version writes more fields.
private func missing(_ old: JSONValue, in new: JSONValue?, at place: String = "") -> [String] {
    if case .array(let items) = old, case .array(let others)? = new, items.count == others.count {
        return zip(items, others).enumerated().flatMap { index, pair in
            missing(pair.0, in: pair.1, at: "\(place) > \(index)")
        }
    }
    guard let fields = old.fields, let others = new?.fields else {
        return old == new ? [] : [place]
    }
    return fields.keys.sorted().flatMap { key in
        let name = place.isEmpty ? key : "\(place) > \(key)"
        return missing(fields[key] ?? .null, in: others[key], at: name)
    }
}

// The files of one release, in a home of their own.
private struct Files {
    let folder = try! TemporaryFolder()
    let layout: ReviewsLayout
    let daily: DailyLayout

    init(_ release: Release) throws {
        let fixtures = try #require(Bundle.module.url(forResource: "Releases", withExtension: nil))
        for name in try names(fixtures.appending(path: release.rawValue)) {
            try FileManager.default.copyItem(
                at: fixtures.appending(path: "\(release.rawValue)/\(name)"),
                to: folder.url.appending(path: name))
        }
        layout = ReviewsLayout(
            folder: folder.url.appending(path: "reviews", directoryHint: .isDirectory))
        daily = DailyLayout(
            folder: folder.url.appending(path: "daily-update", directoryHint: .isDirectory))
        for file in copies { try Data("{\"version\":1}\n".utf8).write(to: file) }
    }

    // Take the copies away. Only a home that has been through 2.2 or older has them.
    func removeTheCopies() throws {
        for file in copies { try FileManager.default.removeItem(at: file) }
    }

    func expectNoCopies() {
        for file in copies {
            #expect(!FileManager.default.fileExists(atPath: path(file)), "\(path(file))")
        }
    }

    func support(_ name: String) -> URL { folder.url.appending(path: "support/\(name)") }

    // The copies that some version made beside the files. Nothing reads them, and nothing may
    // remove them.
    var copies: [URL] {
        [
            layout.folder.appending(path: "state.json.before-native"),
            daily.folder.appending(path: "state.json.before-native"),
            support("settings.json.before-import"), support("import.json"),
        ]
    }

    func expectTheCopies() throws {
        for file in copies {
            try expectEqual(
                String(contentsOf: file, encoding: .utf8), "{\"version\":1}\n", "\(path(file))")
        }
    }

    // Change the JSON of the Reviews state.
    func editReviews(_ change: (inout [String: JSONValue]) -> Void) throws {
        var fields = try #require(try readSaved(layout.stateFile).fields)
        change(&fields)
        try JSONFile.encode(JSONValue.object(fields)).write(to: layout.stateFile)
    }
}

@MainActor
@Suite("the files of earlier versions", .testTimeLimit)
struct EarlierFilesTests {
    // Each store of the support folder opens its file, changes one value and saves. The file then
    // still has everything else.
    @Test(arguments: Release.allCases)
    fileprivate func theSupportFolderKeepsEverything(_ release: Release) async throws {
        let files = try Files(release)
        defer { files.folder.remove() }
        let log = Recorder<StoreEvent>()
        let all = [
            "settings.json", "registry.json", "ui-state.json", "window-state.json",
            "usage-alerts.json", "release-notes.json",
        ]
        let before = try all.map { try readSaved(files.support($0)) }

        let settings = await SettingsStore.open(file: files.support("settings.json"), log: log)
        expectEqual(settings.settings.keys?.fields?["new-session"], "Mod+Shift+N")
        #expect(settings.settings.dailyUpdate?.areas.count == 2)
        try await settings.edit { $0.rowFlash = true }

        let (registry, saver) = StoreFile.open(
            path: path(files.support("registry.json")), log: log)
        expectEqual(registry.watch.count, 2)
        var changed = registry
        changed.prNames.insert("app-8-review")
        try saver.save(changed)

        let ui = await UIStateStore.open(
            file: files.support("ui-state.json"), clock: ManualClock(), log: log)
        let overview = try #require(PanelID("overview:1"))
        // The tabs of an Overview do nothing any more, and they're still there after a change.
        let tabs = try #require(ui.state.overviews[overview]?.object?["tabs"])
        expectEqual(ui.state.dialogHistory.recentDirs.count, 2)
        ui.change {
            _ = $0.saveLayout("Later", LayoutSnapshot(frames: [], memory: [:]))
            $0.updateOverview(overview) { $0.showsDetails.toggle() }
        }
        expectEqual(ui.state.overviews[overview]?.object?["tabs"], tabs)
        await ui.saveNow()

        let window = await WindowStateStore.open(
            file: files.support("window-state.json"), log: log)
        await window.update(mode: .window)

        // Both periods are open at this time, so neither has an alert left to give.
        let now = Date(timeIntervalSince1970: 1_793_800_000)
        let alerts = await UsageAlertStore.open(
            file: files.support("usage-alerts.json"), now: now, log: log)
        expectEqual(
            alerts.periods, UsageAlertRules.parse(before[4], now: now.millisecondsSince1970))
        #expect(alerts.periods != UsageAlertRules.parse(.null, now: now.millisecondsSince1970))

        let notes = await ReleaseNotesStore.open(
            file: files.support("release-notes.json"), log: log)
        expectEqual(notes.state.lastSeenVersion, release.rawValue)

        let lost = try zip(all, before).flatMap { name, old in
            try missing(old, in: readSaved(files.support(name)), at: name)
        }
        // Only what the test changed: one more name, one more layout, and two values.
        expectEqual(
            lost,
            [
                "settings.json > rowFlash", "registry.json > prNames", "ui-state.json > layouts",
                "window-state.json > mode",
            ])
        expectEqual(log.values, [])
        try files.expectTheCopies()
    }

    // The Reviews state opens with no field dropped, and a save writes every one again. It's the
    // same with and without the copies, so nothing takes a missing one for a sign to change
    // anything.
    @Test(arguments: Release.allCases, [true, false])
    fileprivate func theReviewsStateKeepsEverything(_ release: Release, copies: Bool) async throws {
        let files = try Files(release)
        defer { files.folder.remove() }
        if !copies { try files.removeTheCopies() }
        let before = try readSaved(files.layout.stateFile)
        let log = Recorder<StoreEvent>()
        let pr = try #require(PRKey(text: "owner-a/repo-a#104"))

        let store = try await ReviewsStore.open(layout: files.layout, log: log)
        #expect(await store.update { $0.pauses[pr] = Date(timeIntervalSince1970: 1_794_400_000) })
        await store.close().value

        try expectEqual(missing(before, in: readSaved(files.layout.stateFile)), [])
        expectEqual(log.values, [])
        let typed = try #require(PRKey(text: "owner-a/repo-a#101"))
        expectEqual(
            store.review(typed).draft.summary,
            release == .later ? "Looks good, one thing below." : "")
        if copies { try files.expectTheCopies() } else { files.expectNoCopies() }
    }

    @Test(arguments: Release.allCases, [true, false])
    fileprivate func theDailyUpdateKeepsEverything(_ release: Release, copies: Bool) async throws {
        let files = try Files(release)
        defer { files.folder.remove() }
        if !copies { try files.removeTheCopies() }
        let before = try readSaved(files.daily.stateFile)
        let log = Recorder<StoreEvent>()

        let store = try await DailyStateStore.open(layout: files.daily, log: log)
        expectEqual(store.state.areas["a1"]?.draft, "**Daily update**\nDone: the search fix")
        expectEqual(store.state.lastSent.count, 2)
        var next = store.state
        next.marks.secondShown = true
        store.keep(next)
        await store.close()

        try expectEqual(
            missing(before, in: readSaved(files.daily.stateFile)), ["marks > secondShown"])
        expectEqual(log.values, [])
        if copies { try files.expectTheCopies() } else { files.expectNoCopies() }
    }

    // With each automatic setting on, and with or without your yes to it, nothing of what's in the
    // state starts anything: not a comment that Bifrost handled, asked about or holds, not one from
    // before the start of new work, not a click that a stopped round left behind, not the writes
    // that wait for Try again, and not a conflict or a failed job that had its turn. A round that
    // ran, and a click that waited for its turn, go on as after any quit, so they aren't in here.
    @Test(arguments: Release.allCases, [true, false])
    fileprivate func nothingStartsByItself(_ release: Release, agreed: Bool) async throws {
        let files = try Files(release)
        try files.editReviews { fields in
            fields["queue"] = []
            var prs = fields["prs"]?.fields ?? [:]
            prs["owner-a/repo-b#9"] = nil
            fields["prs"] = .object(prs)
            for name in ["autoFixConsent", "conflictConsent", "ciConsent"] {
                fields[name] = .bool(agreed)
            }
        }
        let rig = try await Rig(files)
        let store = try #require(rig.parts.store)
        let before = store.state
        // As many polls as it takes for one to find what the one before it left.
        for _ in 0..<2 { await rig.poll() }

        expectEqual(rig.writes, [])
        expectEqual(rig.deps.calls.claudeRuns, [])
        expectEqual(store.state.queue, [])
        for (pr, old) in before.prs {
            let new = try #require(store.state.prs[pr])
            #expect(new.round == nil, "\(pr.text)")
            expectEqual(new.outbox, old.outbox, "\(pr.text)")
            expectEqual(new.held, old.held, "\(pr.text)")
            expectEqual(new.handled, old.handled, "\(pr.text)")
            expectEqual(new.questions, old.questions, "\(pr.text)")
            expectEqual(new.conflict, old.conflict, "\(pr.text)")
            expectEqual(new.ci, old.ci, "\(pr.text)")
        }
        let settings = rig.settings.settings
        expectEqual(settings.reviewsAutoFix, agreed)
        expectEqual(settings.reviewsResolveConflicts, agreed && release != .first)
        expectEqual(settings.reviewsFixCI, agreed && release != .first)
        #expect(!settings.reviewsPushMerges)

        // A comment that comes now is work, but only with your yes.
        rig.github.answers["poll"] = .success(try Answer.poll(newComment: true))
        await rig.poll()
        let seven = try #require(PRKey(text: "owner-a/repo-b#7"))
        if agreed {
            // No clone is there to be had, so the round fails, and holds what it took.
            let old = before.prs[seven]?.lastError
            #expect(await waitUntil { store.state.prs[seven]?.lastError != old })
        } else {
            expectEqual(store.state.queue, [])
            #expect(store.state.prs[seven]?.round == nil)
        }
        expectEqual(rig.writes, [])
        await rig.end()
        try files.expectTheCopies()
        files.folder.remove()
    }
}

// Reviews as the app runs it, on the files of a release: the real rounds and the real git, a claude
// that only records, and a GitHub with an answer for the poll and for nothing else. No clone can be
// made, as the folders they'd come from aren't there.
@MainActor
private final class Rig {
    let files: Files
    let settings: SettingsStore
    let github: FakeGitHub
    let parts: ReviewsParts
    let deps = FakeActionDeps()
    let clock = ManualClock()

    init(_ files: Files) async throws {
        self.files = files
        settings = await SettingsStore.open(
            file: files.support("settings.json"), log: Recorder<StoreEvent>())
        github = FakeGitHub(answers: ["poll": .success(try Answer.poll())])
        let home = files.folder.path
        let git = RepoGit(
            path: testGit,
            environment: [
                "PATH": "/usr/bin:/bin", "HOME": home, "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null",
            ],
            layout: files.layout, localRemotesForTestHome: true, runner: ProcessRunner())
        let log = Recorder<ReviewsLogEvent>()
        parts = ReviewsParts(
            settings: settings, layout: files.layout, access: github, notifier: FakeNotifier(),
            health: HealthReporter.make().0, storeLog: Recorder<StoreEvent>(), log: log,
            clock: clock, now: { Date(timeIntervalSince1970: 1_794_312_000) }, focused: { false },
            refused: {}, clicked: { _ in }, steps: .unflushed,
            repos: RepoStore(
                layout: files.layout, git: git,
                cloneAddress: { URL(filePath: "\(home)/\($0.key).git") }, clock: clock, log: log),
            trustHome: files.folder.url,
            sessions: SessionParts(
                claude: deps.claudeRunner(), registry: deps.registry, actions: deps.makeActions(),
                skills: files.folder.url, userHome: files.folder.url, testPrefix: true),
            closed: {}, board: nil)
        // The settings of each release have Watch GitHub on, so this opens the store and polls.
        parts.start()
        #expect(await waitUntil { self.parts.watcher != nil })
        await settle()
    }

    var writes: [FakeGitHub.Call] {
        github.calls.filter { if case .write = $0 { true } else { false } }
    }

    func poll() async {
        parts.run(.refresh)
        await settle()
    }

    private func settle() async {
        await parts.settled()
        while let task = parts.watcher?.pollTask { await task.value }
        await clock.waitForSleepers(1)
        await parts.settled()
    }

    func end() async {
        parts.stop()
        await parts.settled()
    }
}

// What GitHub says about the pull requests of the files. Each of yours is on the commit that the
// state knows, with its comments from the times that the state has for them.
private enum Answer {
    private static func at(_ seconds: Double) -> String {
        Date(timeIntervalSince1970: 1_794_000_000 + seconds).formatted(.iso8601)
    }

    private static func comment(
        _ id: String, _ seconds: Double, by login: String
    ) -> [String: Any] {
        [
            "id": id, "authorAssociation": "MEMBER",
            "author": [
                "login": login, "__typename": login.hasPrefix("copilot") ? "Bot" : "User",
            ],
            "body": "Can you change this?", "createdAt": at(seconds),
            "url": "https://github.com/owner-a/repo-b/pull/7#\(id)",
        ]
    }

    // A conversation that's open, with a comment at each time.
    private static func thread(
        _ id: String, _ times: Double..., by login: String = "user-b"
    ) -> [String: Any] {
        [
            "id": id, "isResolved": false, "path": "src/a.swift", "line": 3,
            "comments": [
                "nodes": times.map { comment("\(id)-\(Int($0))", $0, by: login) },
                "pageInfo": ["hasNextPage": false, "hasPreviousPage": false],
            ] as [String: Any],
        ]
    }

    private static func mine(
        _ number: Int, head: Character, base: Character = "2", conflicts: Bool = false,
        threads: [[String: Any]] = [], comments: [[String: Any]] = [], failedJob: Int? = nil
    ) -> [String: Any] {
        let page = ["hasNextPage": false, "hasPreviousPage": false]
        func list(_ nodes: [[String: Any]]) -> [String: Any] { ["nodes": nodes, "pageInfo": page] }
        let commit = String(repeating: head, count: 40)
        let checks = failedJob.map { job -> [String: Any] in
            [
                "__typename": "CheckRun", "name": "build", "status": "COMPLETED",
                "conclusion": "FAILURE", "databaseId": job,
                "detailsUrl": "https://github.com/owner-a/repo-b/actions/runs/1/job/\(job)",
                "checkSuite": [
                    "app": ["slug": "github-actions"], "workflowRun": ["databaseId": 1],
                ] as [String: Any],
            ]
        }
        let rollup: [String: Any] = [
            "state": failedJob == nil ? "SUCCESS" : "FAILURE",
            "contexts": list(checks.map { [$0] } ?? []),
        ]
        return [
            "number": number, "title": "Change \(number)", "isDraft": false, "additions": 3,
            "deletions": 1, "createdAt": at(-90_000), "updatedAt": at(1_000),
            "repository": ["name": "repo-b", "owner": ["login": "owner-a"]],
            "author": ["login": "viewer-a"], "headRefOid": commit,
            "headRefName": "change-\(number)", "baseRefName": "main",
            "baseRefOid": String(repeating: base, count: 40),
            "mergeable": conflicts ? "CONFLICTING" : "MERGEABLE",
            "isCrossRepository": false, "reviewDecision": NSNull(),
            "comments": list(comments), "reviews": list([]), "reviewThreads": list(threads),
            "latestOpinionatedReviews": list([]), "reviewRequests": ["nodes": [Any]()],
            "timelineItems": ["nodes": [Any]()], "pendingReviews": ["nodes": [Any]()],
            "commits": ["nodes": [["commit": ["oid": commit, "statusCheckRollup": rollup]]]],
        ]
    }

    static func poll(newComment: Bool = false) throws -> Data {
        var threads = [
            thread("PRRT_handled", 45), thread("PRRT_first", 30, 70), thread("PRRT_held", 80),
            thread("PRRT_question", 85), thread("PRRT_before", -5),
            thread("PRRT_copilot", 60, by: "copilot-pull-request-reviewer"),
        ]
        if newComment { threads.append(thread("PRRT_new", 300_000)) }
        let mine = [
            mine(7, head: "a", threads: threads),
            mine(
                8, head: "1", threads: [thread("PRRT_a", 190)],
                comments: [comment("IC_b", 191, by: "user-b")]),
            mine(10, head: "4", base: "5", conflicts: true),
            mine(11, head: "6", failedJob: 7001),
        ]
        let page = ["hasNextPage": false]
        func search(_ nodes: [[String: Any]]) -> [String: Any] {
            ["nodes": nodes, "pageInfo": page]
        }
        let data: [String: Any] = [
            "viewer": ["login": "viewer-a"], "toReview": search([]), "mine": search(mine),
            "reviewed": search([]), "closed": search([]),
        ]
        return try JSONSerialization.data(withJSONObject: ["data": data])
    }
}
