import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation
@testable import Heimdall

// The hub with the real FolderWatcher, rather than ModuleHubWatchTests' fake: polling follows
// Developer mode and the dev modules, and a real publication by the SDK's writer reaches the hub
// through the real reconciler as one reload. The watcher has its own poll, so a test can tell when
// it runs.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")

// The real watcher, keeping each name it reports.
@MainActor
private final class ReportingWatcher: FolderWatching {
    let inner: FolderWatcher
    private(set) var names: [String] = []

    init(_ inner: FolderWatcher) {
        self.inner = inner
    }

    func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        inner.watch(folders, names: names) { [weak self] folder, name in
            self?.names.append(name)
            onChange(folder, name)
        }
    }

    func stop() {
        inner.stop()
    }

    func count(_ name: String) -> Int {
        names.count { $0 == name }
    }

    // Looks at the folders once more and waits until every report so far is in. After the writer
    // has ended that's all there is to report, however many times it was seen.
    func catchUp() async -> Bool {
        inner.hint()
        inner.drain()
        return await waitUntil { inner.deliveries == inner.counts.sent }
    }
}

@MainActor
@Suite(
    "Module hub, the real folder watcher", .testTimeLimit, .waitsForCleanup,
    .tags(.realProcess, .timing))
struct ModuleHubFolderWatchTests {
    init() throws { try TestSandbox.require() }

    // The hub only watches its dev modules' folders while Developer mode is on, so the poll's
    // timer runs only while Developer mode is on and a dev module is loaded.
    @Test func pollingFollowsDeveloperModeAndTheDevModules() async throws {
        let poll = FolderPoll()
        let watcher = FolderWatcher(poll: poll)
        let rig = try HubRig(watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        #expect(!poll.isRunning)

        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(poll.isRunning)
        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        #expect(!poll.isRunning)
        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        #expect(poll.isRunning)

        hub.remove("ideas")
        #expect(hub.entry("ideas") == nil)
        #expect(!poll.isRunning)
    }

    // Three builds in a row, each published by the SDK's own writer: each one's changes reach the
    // hub through kqueue at once, and each build is one reload, with nothing more from the poll's
    // later looks.
    @Test(
        .enabled(
            if: RealWriter.node != nil || ProcessInfo.processInfo.environment["CI"] != nil,
            "Node isn't on the PATH, and the real writer runs in it."))
    func eachPublicationIsOneReload() async throws {
        guard let node = RealWriter.node else {
            Issue.record("Node isn't on the PATH, and the real writer runs in it.")
            return
        }
        let poll = FolderPoll()
        let watcher = ReportingWatcher(FolderWatcher(poll: poll))
        let rig = try HubRig(afterCode: publishedUsageEachRun, watcher: watcher)
        defer { rig.remove() }
        let folder = URL(filePath: rig.folder.appending("dist"), directoryHint: .isDirectory)
        let scratch = URL(filePath: rig.folder.appending("inputs"), directoryHint: .isDirectory)
        let usage = { (n: Int) in
            #"{"fiveHour":null,"sevenDay":null,"source":"session","updatedAt":\#(n)}"#
        }
        let builds = (1...4).map {
            PublishedBuild(code: "draw(\($0))", version: "1.0.\($0)", usage: usage($0))
        }
        let publish = { (build: PublishedBuild) in
            let writer = try RealWriter(
                node: node, into: folder, build: build, scratch: scratch, flags: [])
            #expect(await writer.ended() == (0, false))
        }

        try await publish(builds[0])
        #expect(try await rig.loadAllowing(folder) == nil)
        rig.hub.panelOpened(mainPanel)
        let watch = PublicationWatch(rig: rig, builds: builds, sampleMode: false)
        await watch.settle()

        let record = PublicationRecord.fileName
        for (number, build) in builds.dropFirst().enumerated() {
            let records = watcher.count(record)
            try await publish(build)
            // The watcher finds the build by itself, the record being the last name to change. A
            // look that runs as a file is renamed over another can catch the old one with its last
            // link just gone, and then the next look reports the same name again for the new one.
            // So the count can go past one, and the reloads are only counted once both are in.
            #expect(await waitUntil { watcher.count(record) > records })
            #expect(await watcher.catchUp())
            await watch.settle()
            expectEqual(watch.reloads, number + 1)
            expectEqual(watch.lastCode, FakeModuleHost.codeLine(build.code))
        }

        let (ticks, names) = (poll.ticks, watcher.names.count)
        #expect(await waitUntil { poll.ticks >= ticks + 2 })
        expectEqual(watcher.names.count, names)
        #expect(rig.hub.dev.reloadTimers["ideas"]?.isPending != true)
        expectEqual(watch.outcome, PublicationOutcome(reloads: 3, mixed: 0, refused: 0))
    }
}
