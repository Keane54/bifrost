import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The hub reloading a dev module when its files change. A fake watcher stands in for FSEvents,
// so a test says when a file changed, and the rig's manual clock says when the files have been
// quiet for long enough. FolderWatcherTests try the real watcher.

// The hub's watcher in a test. It keeps what it was last asked to watch, and change(_:in:) calls
// the hub back as FolderWatcher would for that file. The callback stays after a stop, so a test
// can send a report the real watcher had on its way as the watch stopped.
@MainActor
final class FakeFolderWatcher: FolderWatching {
    private(set) var folders: Set<String> = []
    private(set) var names: Set<String> = []
    private(set) var watches = 0
    private var onChange: (@MainActor (String, String) -> Void)?

    func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        self.folders = folders
        self.names = names
        self.onChange = onChange
        watches += 1
    }

    func stop() {
        folders = []
        names = []
    }

    // The file called name in the folder changed.
    func change(_ name: String, in folder: URL) {
        onChange?(ModuleFolder.path(of: folder), name)
    }
}

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let reloaded = "ideas: Reloaded after its files changed."

private func hash(_ code: String) -> String {
    ModuleCode.sha256(of: Data(code.utf8))
}

// The code line a host gets for the source.
private func codeLine(_ source: String) -> String {
    FakeModuleHost.codeLine(source)
}

extension HubRig {
    // How many times the Event log says the module reloaded after a change.
    fileprivate var reloads: Int {
        log.values.filter { $0 == reloaded }.count
    }

    // Counts the hub's folder reads at the gate, which lets every read through.
    fileprivate func countReads() -> TestGate {
        let reads = TestGate()
        reads.openAll()
        hub.dev.folderRead = { folder, limits, inventory in
            await reads.pass()
            return await DevFolder.read(folder, limits: limits, inventory: inventory)
        }
        return reads
    }
}

@MainActor
@Suite(
    "Module hub, reloading after a change", .testTimeLimit, .waitsForCleanup,
    .tags(.realProcess))
struct ModuleHubWatchTests {
    init() throws { try TestSandbox.require() }

    @Test func aChangeReloadsTheModule() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: HubRig.recordPid, watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        expectEqual(watcher.folders, [ModuleFolder.path(of: folder)])
        expectEqual(
            watcher.names,
            [
                "bifrost-module.json", "module.js", "sample-data.json", "bifrost-publication.json",
            ])
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })

        // The module isn't in sample mode, so sample-data.json alone reloads nothing
        // (aSampleFileChangeReloadsOnlyInSampleMode).
        watcher.change("sample-data.json", in: folder)
        #expect(hub.dev.reloadTimers["ideas"] == nil)

        try rig.writeCode("draw(2)", in: folder)
        watcher.change("module.js", in: folder)
        rig.clock.advance(by: .milliseconds(299))
        // Let the debounce's task run if its time has come, so a debounce that's too short fires.
        #expect(await waitUntil { hub.dev.reloadTimers["ideas"]?.isDue != true })
        expectEqual(hub.dev.reloadTimers["ideas"]?.isPending, true)
        rig.clock.advance(by: .milliseconds(1))
        #expect(await waitUntil { rig.reloads == 1 })
        expectEqual(hub.entry("ideas")?.codeSha256, hash("draw(2)"))
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(rig.received(codeLine("draw(2)")))
        #expect(hub.notice(of: "ideas") == nil)
        // The reload kept the folder, so the watch didn't start again.
        expectEqual(watcher.watches, 1)
    }

    // Changes to both files, each before the last has been quiet for 300 ms, give one reload
    // 300 ms after the last of them.
    @Test func aBurstOfChangesReloadsOnce() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        let reads = rig.countReads()
        for step in 0..<3 {
            try rig.writeCode("draw(\(step))", in: folder)
            watcher.change("module.js", in: folder)
            watcher.change("bifrost-module.json", in: folder)
            rig.clock.advance(by: .milliseconds(200))
            #expect(await waitUntil { hub.dev.reloadTimers["ideas"]?.isDue != true })
        }
        expectEqual(hub.dev.reloadTimers["ideas"]?.isPending, true)
        expectEqual(reads.arrivals, 0)

        rig.clock.advance(by: .milliseconds(100))
        #expect(await waitUntil { rig.reloads == 1 })
        #expect(await waitUntil { hub.dev.reloadingAfterChange.isEmpty })
        expectEqual(reads.arrivals, 1)
        expectEqual(rig.reloads, 1)
        expectEqual(hub.entry("ideas")?.codeSha256, hash("draw(2)"))
    }

    // The real watcher may report one change twice (FolderReconciler). Twice before the files go
    // quiet is one reload, and once more after that reload finds the build the module already runs,
    // so the hub reads the folder and leaves the module running.
    @Test func theSameReportAgainReloadsNothing() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: HubRig.recordPid, watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        let reads = rig.countReads()
        // Lets the wait after a report run out, and the hub finish what it does then.
        let quiet = { (read: Int) async in
            rig.clock.advance(by: .milliseconds(300))
            #expect(
                await waitUntil {
                    reads.arrivals == read && hub.dev.reloadingAfterChange.isEmpty
                        && hub.dev.reloadTimers["ideas"]?.isPending != true
                })
        }

        try rig.writeCode("draw(2)", in: folder)
        watcher.change("module.js", in: folder)
        watcher.change("module.js", in: folder)
        await quiet(1)
        expectEqual(rig.reloads, 1)
        #expect(await waitUntil { rig.pids.count == 2 })

        watcher.change("module.js", in: folder)
        await quiet(2)
        expectEqual(rig.reloads, 1)
        #expect(rig.received(codeLine("draw(2)")))
        expectEqual(rig.pids.count, 2)
        #expect(hub.notice(of: "ideas") == nil)
    }

    // A change while a reload has read the folder but not finished doesn't start a second reload
    // beside it. The first one goes round once more as it ends, and takes the newest code.
    @Test func aChangeDuringAReloadReloadsOnceMore() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        let gate = TestGate()
        defer { gate.openAll() }
        hub.dev.folderRead = { folder, limits, inventory in
            let read = await DevFolder.read(folder, limits: limits, inventory: inventory)
            await gate.pass()
            return read
        }
        try rig.writeCode("draw(2)", in: folder)
        watcher.change("module.js", in: folder)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await gate.waitUntilHolding(1))

        try rig.writeCode("draw(3)", in: folder)
        watcher.change("module.js", in: folder)
        let wait = try #require(hub.dev.reloadTimers["ideas"]).task
        rig.clock.advance(by: .milliseconds(300))
        await ended(wait)
        expectEqual(gate.arrivals, 1)
        expectEqual(hub.dev.reloadingAfterChange, ["ideas"])

        gate.openAll()
        #expect(await waitUntil { hub.dev.reloadingAfterChange.isEmpty })
        expectEqual(gate.arrivals, 2)
        expectEqual(rig.reloads, 2)
        expectEqual(hub.entry("ideas")?.codeSha256, hash("draw(3)"))
    }

    // A reload with no panel open records the new code's hash, so the next open runs it rather
    // than saying the code has changed (aRebuildWithoutReloadShowsCodeChanged).
    @Test func aChangeWithNoPanelOpenRecordsTheNewHash() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: HubRig.recordPid, watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        try rig.writeCode("draw(2)", in: folder)
        watcher.change("module.js", in: folder)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { rig.reloads == 1 })
        expectEqual(hub.entry("ideas")?.codeSha256, hash("draw(2)"))
        #expect(!rig.fake.started)

        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(rig.received(codeLine("draw(2)")))
        #expect(hub.notice(of: "ideas") == nil)
    }

    // A manifest that asks for more waits for the user's Allow on Heimdall's panel, as a Reload
    // does, and the module runs on as it was until then.
    @Test func aChangeThatAsksForMoreShowsTheApproval() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: HubRig.recordPid, watcher: watcher)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })

        try rig.writeManifest(id: "ideas", asks: [.notify, .readUsage], in: folder)
        watcher.change("bifrost-module.json", in: folder)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { core.desk.current != nil })
        let item = try #require(core.desk.current)
        guard case .approval(let approval) = item.kind else {
            Issue.record("Heimdall's panel shows something other than an approval.")
            return
        }
        expectEqual(approval.kind, .reload)
        expectEqual(approval.new, [.readUsage])
        expectEqual(rig.pids.count, 1)
        expectEqual(rig.reloads, 0)

        core.desk.answer(true, item: item.id)
        #expect(await waitUntil { rig.reloads == 1 })
        expectEqual(core.record("ideas").grants.allowed, [.notify, .readUsage])
        #expect(await waitUntil { rig.pids.count == 2 })
    }

    // The note on development grants goes in the Event log once, when a folder's module is first
    // loaded, and not at a Reload, a reload after a change or the next launch, which all keep the
    // module's grants. A Reload that finds another module in the folder loads a new one, so that
    // one gets the note too, once.
    @Test func theGrantsNoteShowsOnceWhenAFoldersModuleIsLoaded() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let told = { (id: String) in
            rig.log.values.filter { $0 == "\(id): \(DevModules.grantsNote)" }.count
        }
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        expectEqual(told("ideas"), 1)

        try rig.writeCode("draw(2)", in: folder)
        #expect(await hub.dev.reload("ideas") == nil)
        try rig.writeCode("draw(3)", in: folder)
        watcher.change("module.js", in: folder)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { rig.reloads == 1 })
        let next = rig.anotherHub()
        defer { next.stopAll() }
        await next.waitForOpen()
        expectEqual(next.lists.modules.map(\.id), ["ideas"])
        expectEqual(told("ideas"), 1)

        try rig.writeManifest(id: "notes", in: folder)
        #expect(await hub.dev.reload("ideas") == nil)
        expectEqual(hub.lists.modules.map(\.id), ["notes"])
        expectEqual(told("notes"), 1)
        expectEqual(told("ideas"), 1)
    }

    // Developer mode going off stops the watch and drops a change still waiting for its files
    // to go quiet, and a report already on its way does nothing. Turning it on watches again.
    @Test func developerModeOffStopsWatching() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        let reads = rig.countReads()
        let path = ModuleFolder.path(of: folder)
        expectEqual(watcher.folders, [path])
        watcher.change("module.js", in: folder)
        let wait = hub.dev.reloadTimers["ideas"]?.task
        #expect(wait != nil)

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        #expect(watcher.folders.isEmpty)
        #expect(hub.dev.reloadTimers.isEmpty)
        rig.clock.advance(by: .milliseconds(300))
        await ended(wait)
        watcher.change("module.js", in: folder)
        #expect(hub.dev.reloadTimers.isEmpty)
        expectEqual(reads.arrivals, 0)
        expectEqual(rig.reloads, 0)

        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        expectEqual(watcher.folders, [path])
        expectEqual(watcher.watches, 2)
    }

    // Neither an installed module's own copy nor the folder it was installed from is watched,
    // with Developer mode off or on, and a report for either reloads nothing.
    @Test func installedModulesAreNeverWatched() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(developerMode: false, installs: true, watcher: watcher)
        defer { rig.remove() }
        let (hub, installed) = (rig.hub, try rig.installs)
        let source = try installFolder("demo-source", in: rig.folder, bytes: moduleBytes())
        #expect(try await rig.answering { await installed.installFromFolder(source) } == nil)
        expectEqual(hub.lists.modules.map(\.id), ["demo"])
        expectEqual(watcher.watches, 0)

        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        expectEqual(watcher.watches, 0)
        let ideas = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: ideas) == nil)
        expectEqual(watcher.folders, [ModuleFolder.path(of: ideas)])
        watcher.change("module.js", in: try rig.versionFolder("demo"))
        watcher.change("module.js", in: source)
        #expect(hub.dev.reloadTimers.isEmpty)
    }
}
