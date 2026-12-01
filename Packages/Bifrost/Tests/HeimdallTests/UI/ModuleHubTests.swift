import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The hub runs real runtimes on the fake host in the test sandbox. A manual clock keeps time
// still and a manual ticker keeps the screen still until a test moves them. The fake, the module
// folders and the store's support folder all live in the test's own temporary folder, and every
// module in a test shares the one fake, whose afterCode can look at the code line it got.

// The calls the hub makes to the app, and the Developer mode switch it reads.
@MainActor
final class HubCalls {
    var developerMode = true
    var opened: [PanelID] = []
    var closed: [PanelID] = []
}

// One hub on a fake host. The hub hears Developer mode at once, as the shell tells it when the
// settings open, unless a test asks for a hub that hasn't heard yet (told: false). host: false
// makes a hub with no host, as a build without one has.
@MainActor
struct HubRig {
    let folder: TemporaryFolder
    let fake: FakeModuleHost
    let clock: ManualClock
    let ticker: ManualTicker
    let calls: HubCalls
    let log: Recorder<String>
    let hub: ModuleHub

    init(
        afterCode: String = "", developerMode: Bool = true, told: Bool = true, host: Bool = true,
        limits: ModuleLimits = .standard
    ) throws {
        let folder = try TemporaryFolder()
        let fake = try FakeModuleHost(in: folder, afterCode: afterCode)
        let clock = ManualClock()
        let ticker = ManualTicker()
        let calls = HubCalls()
        let log = Recorder<String>()
        calls.developerMode = developerMode
        hub = Self.makeHub(
            fake: fake, folder: folder, clock: clock, ticker: ticker, calls: calls, log: log,
            told: told, host: host, limits: limits)
        self.folder = folder
        self.fake = fake
        self.clock = clock
        self.ticker = ticker
        self.calls = calls
        self.log = log
    }

    private static func makeHub(
        fake: FakeModuleHost, folder: TemporaryFolder, clock: ManualClock, ticker: ManualTicker,
        calls: HubCalls, log: Recorder<String>, told: Bool = true, host: Bool = true,
        limits: ModuleLimits = .standard
    ) -> ModuleHub {
        let config = ModuleHubConfig(
            hostPath: host ? fake.path : nil, storeFolder: support(of: folder), limits: limits,
            environment: { HostEnvironment(locale: "en-GB", timeZone: "Europe/London") })
        let hub = ModuleHub(
            config: config, developerMode: { calls.developerMode },
            open: { calls.opened.append($0) }, close: { calls.closed.append($0) }, clock: clock,
            ticker: ticker, log: { log.record($0) })
        if told { hub.setDeveloperMode(calls.developerMode) }
        return hub
    }

    static func support(of folder: TemporaryFolder) -> URL {
        URL(filePath: folder.appending("support"), directoryHint: .isDirectory)
    }

    // A second hub on the same fake and store, as Bifrost would make at its next launch. It has
    // its own ticker, and the test stops it.
    func anotherHub(told: Bool = true) -> ModuleHub {
        Self.makeHub(
            fake: fake, folder: folder, clock: clock, ticker: ManualTicker(), calls: calls,
            log: log, told: told)
    }

    // True once dev-modules.json holds the module, so a hub opened after this lists it.
    func saved(_ id: String) -> Bool {
        let file = DevModuleStore.file(in: Self.support(of: folder))
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false))
        else { return false }
        // The file is pretty-printed, and only the id is the whole of a string.
        return String(decoding: data, as: UTF8.self).contains("\"\(id)\"")
    }

    // Kills whatever still runs, then takes the folder away.
    func remove() {
        hub.stopAll()
        folder.remove()
    }

    // MARK: Module folders

    // Makes a module folder called name with a manifest of the id and panels (id and title) and
    // module.js holding the code, which the fake's afterCode can look for in its code line.
    func moduleFolder(
        _ name: String, id: String = "ideas", panels: [(String, String)] = [("main", "Ideas")],
        code: String
    ) throws -> URL {
        let folder = URL(filePath: self.folder.appending(name), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try writeManifest(id: id, panels: panels, in: folder)
        try writeCode(code, in: folder)
        return folder
    }

    func writeManifest(
        id: String, panels: [(String, String)] = [("main", "Ideas")], in folder: URL
    ) throws {
        let list = panels.map { #"{"id":"\#($0.0)","title":"\#($0.1)"}"# }.joined(separator: ",")
        let manifest = #"{"framework":1,"id":"\#(id)","name":"Ideas","panels":[\#(list)]}"#
        try Data(manifest.utf8).write(to: folder.appending(path: DevFolder.manifestName))
    }

    // Moves a folder in the test's folder to another name there.
    func move(_ name: String, to other: String) throws {
        try FileManager.default.moveItem(
            atPath: folder.appending(name), toPath: folder.appending(other))
    }

    // Rebuilds module.js.
    func writeCode(_ code: String, in folder: URL) throws {
        try Data(code.utf8).write(to: folder.appending(path: DevFolder.codeName))
    }

    // MARK: What the fake saw

    // The code lines the fake has had, one for each host that got as far as running a module.
    var runs: Int {
        ((try? fake.received()) ?? []).filter { $0.hasPrefix(#"{"locale":"#) }.count
    }

    // The pids recordPid wrote, one for each host in the order they ran.
    var pids: [pid_t] {
        guard let data = FileManager.default.contents(atPath: folder.appending("pids")) else {
            return []
        }
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .compactMap { pid_t($0) }
    }

    func received(_ line: String) -> Bool {
        (try? fake.received().contains(line)) == true
    }

    // Makes the file a cue of onCue(_:) waits for.
    func make(_ name: String) -> Bool {
        FileManager.default.createFile(atPath: folder.appending(name), contents: Data())
    }

    // MARK: The screen

    // The text of the Panel's first Text block, as drawLine(_:text:) draws it.
    func text(of id: String = "ideas", panel: String = "main") -> String? {
        hub.mirror(of: id)?.panel(panel)?.children.first?.children.first?.text
    }

    // Fires a frame on each check, the way the display link would while a batch waits.
    func frames(
        sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        await waitUntil(sourceLocation: sourceLocation) {
            ticker.fire()
            return condition()
        }
    }

    // MARK: afterCode steps

    // Appends the host's pid to the pids file.
    nonisolated static let recordPid =
        #"open(my $pids, '>>', "$folder/pids") or die "pids: $!"; print $pids "$$\n"; "#
        + #"close($pids);"#

    // A batch that draws the panel with one Text block that shows the text.
    nonisolated static func drawLine(_ panel: String = "main", text: String) -> String {
        #"{"ops":[["create",1,"Panel",{"id":"\#(panel)"}],["create",2,"Text",{}],"#
            + #"["text",3,"\#(text)"],["append",2,3],["append",1,2],["append",0,1]],"#
            + #""type":"batch"}"#
    }

    // A batch the shadow tree refuses, as no block is called Script, which pauses the module.
    nonisolated static let badLine = #"{"ops":[["create",9,"Script",{}]],"type":"batch"}"#

    // Counts the host's run in the runs file, then waits for the file go-<run> before the step,
    // so the test says when each run gets there.
    nonisolated static func onCue(_ step: String) -> String {
        """
        my $run = 1;
        if (open(my $count, '<', "$folder/runs")) { $run = <$count> + 1; close($count); }
        open(my $next, '>', "$folder/runs") or die "runs: $!";
        print $next $run;
        close($next);
        \(FakeModuleHost.waitForFile("go-$run"))
        \(step)
        """
    }
}

// True when the pid is gone, reaped as well as ended.
func hostGone(_ pid: pid_t) -> Bool {
    let result = kill(pid, 0)
    let code = errno
    return result == -1 && code == ESRCH
}

// SZOMB in <sys/proc.h>: the process has ended and waits for its reap.
private let zombie: UInt32 = 5

// True when the process has ended, as a zombie or reaped.
private func hostEnded(_ pid: pid_t) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
        return hostGone(pid)
    }
    return info.pbi_status == zombie
}

// Waits for every process to end by spinning on this thread with no await, so on the main actor
// nothing else runs there meanwhile, and only a kill that already went out can end them.
@MainActor
private func endWithoutAwait(_ pids: [pid_t], within limit: Duration) -> Bool {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if pids.allSatisfy(hostEnded) { return true }
        usleep(1_000)
    }
    return pids.allSatisfy(hostEnded)
}

// Whether the Reload of aStaleFolderCheckLeavesANewerAnswer has happened yet.
private final class ReloadMark: Sendable {
    private let before = Mutex(true)

    var isBefore: Bool { before.withLock { $0 } }

    func end() { before.withLock { $0 = false } }
}

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let sidePanel = PanelID.module(id: "ideas", panel: "side")
private let twoPanels = [("main", "Ideas"), ("side", "Side")]

@MainActor
@Suite("Module hub", .testTimeLimit, .tags(.realProcess))
struct ModuleHubTests {
    init() throws { try TestSandbox.require() }

    @Test func eachEndHasItsNotice() {
        let probes = SelfTestResult(fds: .closed, read: .allowed, socket: .denied, spawn: .denied)
        let cases: [(RuntimeEnd, ModuleNotice?)] = [
            (.stopped, nil), (.paused(.tooFast), .paused),
            (.failedToStart(.codeChanged), .codeChanged),
            (.failedToStart(.selfTest(probes)), .unsafe), (.failedToStart(.sandbox), .unsafe),
            (.failedToStart(.spawn(ENOENT)), .couldntStart),
            (.failedToStart(.noHello), .couldntStart), (.failedToStart(.badHello), .couldntStart),
            (.failedToStart(.protocolMismatch(0)), .couldntStart),
            (.failedToStart(.engine), .couldntStart),
            (.failedToStart(.codeTooLarge), .couldntStart),
            (.crashed(.signalled(SIGSEGV)), .crashed), (.protocolFault("bad-reply"), .crashed),
            (.overMemory(300_000_000), .overMemory), (.hung, .hung),
        ]
        for (end, notice) in cases { #expect(ModuleNotice.of(end) == notice, "\(end)") }
        #expect(ModuleNotice.folderGone.text == LoadRefusal.folderGone.text)
        #expect(ModuleNotice.paused.action == .resume)
        for notice in [ModuleNotice.stoppedAgain, .notLoaded] { #expect(notice.action == nil) }
        let reloads: [ModuleNotice] = [
            .crashed, .overMemory, .hung, .codeChanged, .couldntStart, .unsafe, .folderGone,
        ]
        for notice in reloads { #expect(notice.action == .reload) }
        #expect([NoticeAction.resume, .reload].map(\.label) == ["Resume", "Reload"])
    }

    // MARK: Panels and the module's life

    @Test func aPanelOpenStartsTheModule() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([HubRig.drawLine(text: "hi")]))
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(rig.hub.devModules.map(\.manifest.id) == ["ideas"])
        #expect(!rig.fake.started)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "hi" })
        #expect(rig.fake.started)
        #expect(rig.hub.notice(of: "ideas") == nil)
        let codeLine =
            #"{"locale":"en-GB","source":"draw()","timeZone":"Europe/London","type":"code"}"#
        #expect(try rig.fake.received().first == codeLine)
    }

    // Review Focus 5: closing one of two panels keeps the module running, and closing both
    // stops it.
    @Test func theLastCloseStopsTheModule() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        let pid = try #require(rig.pids.first)
        rig.hub.panelClosed(mainPanel)
        // An event still reaches the host, so it runs on for the side panel.
        let event = ModuleEvent(handler: 4, value: .null)
        #expect(
            await waitUntil {
                rig.hub.send(event, to: "ideas")
                return rig.received(#"{"handler":4,"type":"event","value":null}"#)
            })
        rig.hub.panelClosed(sidePanel)
        #expect(await waitUntil { hostGone(pid) })
        #expect(rig.hub.mirror(of: "ideas") == nil)
        #expect(rig.pids.count == 1)
    }

    // Review Focus 5: a minimised panel's module sends nothing to the screen, and when it shows
    // again it draws the tree as the shadow holds it, batches it missed included.
    @Test func aRestoredPanelRedrawsFromTheShadow() async throws {
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([HubRig.drawLine(text: "first")])
                + FakeModuleHost.waitForFile("go")
                + FakeModuleHost.lines([
                    #"{"ops":[["setText",3,"later"]],"type":"batch"}"#,
                    FakeModuleHost.logLine("sent"),
                ]))
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "first" })
        #expect(!rig.ticker.isRunning)
        rig.hub.panelShown(mainPanel, false)
        // The detach reaches the runtime in a task, so the batch is only sent once it has.
        await rig.hub.sessions["ideas"]?.screen?.value
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.log.values.contains("ideas: sent") })
        // Every line the run logs says which module it came from.
        #expect(rig.log.values.allSatisfy { $0.hasPrefix("ideas: ") })
        // The batch went to the shadow tree only, so no frame brings it to the screen.
        for _ in 0..<10 {
            rig.ticker.fire()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rig.text() == "first")
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "later" })
    }

    // Review Focus 3: a panel restored while Developer mode is off, or of a module that was
    // never loaded, starts nothing and says the module isn't loaded.
    @Test func aPanelOfAModuleThatIsntLoadedStartsNothing() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        let stray = PanelID.module(id: "notes", panel: "main")
        rig.hub.panelOpened(stray)
        #expect(rig.hub.notice(of: "notes") == .notLoaded)
        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        rig.hub.panelOpened(mainPanel)
        #expect(rig.hub.notice(of: "ideas") == .notLoaded)
        #expect(rig.hub.devModules == [])
        // A start decides at once whether to go ahead, so with no run task nothing will spawn.
        for id in ["ideas", "notes"] {
            let session = try #require(rig.hub.sessions[id])
            #expect(session.run == nil)
            #expect(session.runtime == nil)
        }
        #expect(!rig.fake.started)
        #expect(rig.hub.mirror(of: "ideas")?.panel("main") == nil)
    }

    // Review Focus 3: a layout restored at launch opens its module panels before
    // dev-modules.json has been read. They wait for the list, then start their module if
    // Developer mode is on, and say it isn't loaded until it's turned on if it's off.
    @Test func aPanelRestoredAtLaunchWaitsForTheList() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(await waitUntil { rig.saved("ideas") })

        rig.calls.developerMode = false
        let off = rig.anotherHub()
        defer { off.stopAll() }
        off.panelOpened(mainPanel)
        #expect(off.notice(of: "ideas") == nil)
        #expect(off.sessions["ideas"]?.run == nil)
        #expect(await waitUntil { off.notice(of: "ideas") == .notLoaded })
        #expect(off.sessions["ideas"]?.run == nil)
        #expect(!rig.fake.started)
        rig.calls.developerMode = true
        off.setDeveloperMode(true)
        #expect(off.sessions["ideas"]?.run != nil)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(off.notice(of: "ideas") == nil)

        let on = rig.anotherHub()
        defer { on.stopAll() }
        on.panelOpened(mainPanel)
        #expect(on.notice(of: "ideas") == nil)
        #expect(on.sessions["ideas"]?.run == nil)
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(on.notice(of: "ideas") == nil)
    }

    // Mockup section 3: a module's row says its folder has gone, with no start, and stops once
    // it's back. The hub checks when the list opens, when Developer mode comes on, and whenever
    // Settings asks.
    @Test func aGoneFolderShowsOnItsRowWithNoStart() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(await waitUntil { rig.saved("ideas") })
        try rig.move("ideas", to: "moved")
        await rig.hub.checkFolders()
        #expect(rig.hub.problem(of: "ideas") == .folderGone)
        try rig.move("moved", to: "ideas")
        await rig.hub.checkFolders()
        #expect(rig.hub.problem(of: "ideas") == nil)

        try rig.move("ideas", to: "moved")
        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        rig.calls.developerMode = true
        rig.hub.setDeveloperMode(true)
        #expect(await waitUntil { rig.hub.problem(of: "ideas") == .folderGone })
        let next = rig.anotherHub()
        defer { next.stopAll() }
        #expect(await waitUntil { next.problem(of: "ideas") == .folderGone })
        #expect(rig.hub.sessions.isEmpty && next.sessions.isEmpty)
        #expect(!rig.fake.started)
    }

    // Review Focus 3: a module whose folder moved or went says so, with Reload, and so does its
    // row in Settings.
    @Test func aMissingFolderShowsItsNotice() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        let moved = URL(filePath: rig.folder.appending("moved"), directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: moved)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .folderGone })
        #expect(rig.hub.notice(of: "ideas")?.action == .reload)
        #expect(rig.hub.problem(of: "ideas") == .folderGone)
        #expect(!rig.fake.started)
    }

    @Test func developerModeOffClosesPanelsStopsHostsAndKeepsTheFolders() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        let loaded = rig.hub.devModules
        rig.hub.openPanels(of: "ideas")
        #expect(rig.calls.opened == [mainPanel, sidePanel])
        // The canvas makes a body for each panel it opens.
        for panel in rig.calls.opened { rig.hub.panelOpened(panel) }
        #expect(await waitUntil { rig.pids.count == 1 })
        let pid = try #require(rig.pids.first)

        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        #expect(rig.calls.closed == [mainPanel, sidePanel])
        for panel in rig.calls.closed { rig.hub.panelClosed(panel) }
        #expect(await waitUntil { hostGone(pid) })
        #expect(rig.hub.devModules == [])
        #expect(rig.hub.notice(of: "ideas") == .notLoaded)

        rig.calls.developerMode = true
        rig.hub.setDeveloperMode(true)
        #expect(rig.hub.devModules == loaded)
        #expect(rig.pids.count == 1)
    }

    // MARK: Notices

    // A refused batch pauses the module with Resume, and the last good tree stays.
    @Test func aPauseShowsResume() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid
                + FakeModuleHost.lines([HubRig.drawLine(text: "hi"), HubRig.badLine]))
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .paused })
        #expect(rig.hub.notice(of: "ideas")?.action == .resume)
        #expect(await rig.frames { rig.text() == "hi" })
        let pid = try #require(rig.pids.first)
        #expect(await waitUntil { hostGone(pid) })
        // A paused module takes no events.
        #expect(!rig.hub.send(ModuleEvent(handler: 4, value: .null), to: "ideas"))
    }

    // A second pause a minute after a Resume stops the module until its panel opens again. Three
    // minutes after a Resume, a pause offers Resume again.
    @Test func aSecondPauseWithinTwoMinutesStops() async throws {
        let rig = try HubRig(afterCode: HubRig.onCue(FakeModuleHost.lines([HubRig.badLine])))
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.runs == 1 })
        #expect(rig.make("go-1"))
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .paused })

        rig.hub.resume("ideas")
        #expect(await waitUntil { rig.runs == 2 })
        #expect(rig.hub.notice(of: "ideas") == nil)
        rig.clock.advance(by: .seconds(60))
        #expect(rig.make("go-2"))
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .stoppedAgain })
        #expect(rig.hub.notice(of: "ideas")?.action == nil)
        rig.hub.resume("ideas")
        #expect(rig.hub.notice(of: "ideas") == .stoppedAgain)

        // Closing the panel and opening it again starts the module afresh.
        rig.hub.panelClosed(mainPanel)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.runs == 3 })
        #expect(rig.make("go-3"))
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .paused })
        rig.hub.resume("ideas")
        #expect(await waitUntil { rig.runs == 4 })
        #expect(rig.hub.notice(of: "ideas") == nil)
        rig.clock.advance(by: .seconds(180))
        #expect(rig.make("go-4"))
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .paused })
    }

    @Test func aCrashShowsReloadAndReloadReadsTheFolderAgain() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid + "if (index($line, 'CRASH') >= 0) { exit 1; } "
                + FakeModuleHost.lines([HubRig.drawLine(text: "hi")]))
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "CRASH()")
        #expect(await rig.hub.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .crashed })
        #expect(rig.hub.notice(of: "ideas")?.action == .reload)

        try rig.writeCode("draw()", in: folder)
        #expect(await rig.hub.reload("ideas") == nil)
        #expect(rig.hub.devModules.first?.sha256 == ModuleCode.sha256(of: Data("draw()".utf8)))
        #expect(await rig.frames { rig.text() == "hi" })
        #expect(rig.hub.notice(of: "ideas") == nil)
        #expect(rig.pids.count == 2)
    }

    @Test func aRebuildWithoutReloadShowsCodeChanged() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        try rig.writeCode("draw(2)", in: folder)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .codeChanged })
        #expect(rig.hub.notice(of: "ideas")?.action == .reload)
        #expect(!rig.fake.started)
    }

    // MARK: The whole hub

    // stopAll is synchronous, so the app can call it as it quits.
    @Test func stopAllKillsEveryHostAtOnce() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "a()")) == nil)
        let notes = try rig.moduleFolder("notes", id: "notes", code: "b()")
        #expect(await rig.hub.load(folder: notes) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelOpened(.module(id: "notes", panel: "main"))
        #expect(await waitUntil { rig.runs == 2 && rig.pids.count == 2 })
        let pids = rig.pids
        rig.hub.stopAll()
        #expect(endWithoutAwait(pids, within: .seconds(5)))
        for pid in pids { #expect(await waitUntil { hostGone(pid) }) }
        #expect(rig.hub.notice(of: "ideas") == nil)
        #expect(rig.hub.notice(of: "notes") == nil)
        // Nothing starts once Bifrost is quitting.
        rig.hub.panelClosed(mainPanel)
        rig.hub.panelOpened(mainPanel)
        #expect(rig.hub.sessions["ideas"]?.run == nil)
    }

    // A folder that now holds a module with another id takes the old one's place: the old
    // module's panels close and a waiting panel of the new one starts it.
    @Test func aReloadToANewIDTakesItsPlace() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        let first = try #require(rig.pids.first)
        let notesPanel = PanelID.module(id: "notes", panel: "main")
        rig.hub.panelOpened(notesPanel)
        #expect(rig.hub.notice(of: "notes") == .notLoaded)

        try rig.writeManifest(id: "notes", in: folder)
        #expect(await rig.hub.reload("ideas") == nil)
        #expect(rig.hub.devModules.map(\.manifest.id) == ["notes"])
        #expect(rig.calls.closed == [mainPanel])
        #expect(rig.hub.notice(of: "ideas") == .notLoaded)
        #expect(await waitUntil { hostGone(first) })
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(rig.hub.notice(of: "notes") == nil)
        // The old id has nothing left to read.
        #expect(await rig.hub.reload("ideas") == .folderGone)
    }

    // A build with no host never opens dev-modules.json, so it never makes the Modules folder,
    // which in the Release app is in the shared support folder. A restored module panel still
    // says the module isn't loaded, and Load and Reload refuse.
    @Test func aHubWithNoHostNeverOpensTheStore() async throws {
        let rig = try HubRig(host: false)
        defer { rig.remove() }
        #expect(!rig.hub.isAvailable)
        rig.hub.panelOpened(mainPanel)
        #expect(rig.hub.notice(of: "ideas") == .notLoaded)
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.load(folder: folder) == .unreadable)
        #expect(await rig.hub.reload("ideas") == .folderGone)
        await rig.hub.checkFolders()
        await rig.hub.waitForWrites()
        #expect(rig.hub.devModules == [])
        #expect(rig.hub.sessions["ideas"]?.run == nil)
        let modules = HubRig.support(of: rig.folder).appending(path: "Modules")
        #expect(!FileManager.default.fileExists(atPath: modules.path(percentEncoded: false)))
        #expect(!rig.fake.started)
    }

    // Until the app says what Developer mode is, a restored panel shows no notice, so it doesn't
    // say "isn't loaded" for a moment at launch. Hearing that it's off then shows the notice and
    // keeps the panel open, and hearing that it's on starts the module.
    @Test func aPanelShowsNoNoticeUntilDeveloperModeIsKnown() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(await waitUntil { rig.saved("ideas") })
        rig.calls.developerMode = false
        let next = rig.anotherHub(told: false)
        defer { next.stopAll() }
        next.panelOpened(mainPanel)
        next.panelOpened(.module(id: "notes", panel: "main"))
        // A Reload waits for the list to open, so the notices below are read with it open.
        #expect(await next.reload("absent") == .folderGone)
        #expect(next.notice(of: "ideas") == nil && next.notice(of: "notes") == nil)
        #expect(next.sessions["ideas"]?.run == nil)
        next.setDeveloperMode(false)
        #expect(await waitUntil { next.notice(of: "ideas") == .notLoaded })
        #expect(next.notice(of: "notes") == .notLoaded)
        #expect(rig.calls.closed == [])
        rig.calls.developerMode = true
        next.setDeveloperMode(true)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(next.notice(of: "ideas") == nil)
    }

    // A folder check that a newer Reload overtook while it looked leaves the Reload's answer.
    @Test func aStaleFolderCheckLeavesANewerAnswer() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        let gate = TestGate()
        defer { gate.openAll() }
        let mark = ReloadMark()
        // A check that starts before the Reload is held, then answers that the folder has gone,
        // as it would have a moment ago. One that starts after it looks for real.
        rig.hub.folderCheck = { folders in
            guard mark.isBefore else { return await DevFolder.gone(folders) }
            await gate.pass()
            return Set(folders)
        }
        let check = Task { await rig.hub.checkFolders() }
        #expect(await gate.waitUntilHolding(1))
        #expect(await rig.hub.reload("ideas") == nil)
        mark.end()
        gate.openAll()
        await check.value
        #expect(rig.hub.problem(of: "ideas") == nil)
        // A check that nothing overtook still writes its answer.
        try rig.move("ideas", to: "moved")
        await rig.hub.checkFolders()
        #expect(rig.hub.problem(of: "ideas") == .folderGone)
    }

    // A Remove right before a quit is in dev-modules.json once waitForWrites ends.
    @Test func waitForWritesEndsWithTheNewestListSaved() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        await rig.hub.waitForWrites()
        #expect(rig.saved("ideas"))
        rig.hub.remove("ideas")
        await rig.hub.waitForWrites()
        #expect(!rig.saved("ideas"))
    }

    // Two saves straight after each other, with no wait between them, leave the second list on
    // disk once waitForWrites ends, so a hub opened next lists only what the second one kept.
    @Test func waitForWritesEndsWithTheSecondOfTwoQuickSaves() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        for id in ["ideas", "notes", "plans"] {
            let folder = try rig.moduleFolder(id, id: id, code: "draw()")
            #expect(await rig.hub.load(folder: folder) == nil)
        }
        await rig.hub.waitForWrites()
        rig.hub.remove("ideas")
        rig.hub.remove("notes")
        await rig.hub.waitForWrites()
        #expect(!rig.saved("ideas") && !rig.saved("notes") && rig.saved("plans"))
        let next = rig.anotherHub()
        defer { next.stopAll() }
        // A Reload waits for the list to open, so the list below is read with it open.
        #expect(await next.reload("absent") == .folderGone)
        #expect(next.devModules.map(\.manifest.id) == ["plans"])
    }

    @Test func loadRefusesADuplicateID() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "a()")) == nil)
        let copy = try rig.moduleFolder("ideas-copy", code: "b()")
        #expect(await rig.hub.load(folder: copy) == .duplicate("ideas"))
        #expect(rig.hub.devModules.map(\.folder) == [rig.folder.appending("ideas")])
    }

    // MARK: Final review

    // Frames that stop coming, as they can for a window that isn't drawing, would let a module's
    // batches pile up. Past the bound the relay drops them, and the next frame draws the module
    // again from a new attach's snapshot, which holds every change.
    @Test func aBacklogOverItsBoundRedrawsFromTheShadow() async throws {
        var limits = ModuleLimits.standard
        limits.screenBacklog = 400
        let steps = (1...20).map { #"{"ops":[["setText",3,"step \#($0)"]],"type":"batch"}"# }
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([HubRig.drawLine(text: "first")])
                + FakeModuleHost.waitForFile("go")
                + FakeModuleHost.lines(steps + [FakeModuleHost.logLine("sent")]),
            limits: limits)
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "first" })
        let session = try #require(rig.hub.sessions["ideas"])
        #expect(session.mirror.generation == 1)
        // No frame fires while the batches come, so they wait in the relay until they're over.
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.log.values.contains("ideas: sent") })
        #expect(await rig.frames { rig.text() == "step 20" })
        #expect(session.mirror.generation == 2)
    }

    // A window that's closed, minimised or covered counts as not showing any module panel, so
    // every module detaches, and each draws again from its snapshot when the window shows.
    @Test func aHiddenWindowDetachesEveryPanel() async throws {
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([HubRig.drawLine(text: "first")])
                + FakeModuleHost.waitForFile("go")
                + FakeModuleHost.lines([
                    #"{"ops":[["setText",3,"later"]],"type":"batch"}"#,
                    FakeModuleHost.logLine("sent"),
                ]))
        defer { rig.remove() }
        #expect(await rig.hub.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "first" })
        let session = try #require(rig.hub.sessions["ideas"])
        #expect(session.attached)

        rig.hub.setWindowShown(false)
        #expect(!session.attached)
        // A panel that shows in a window that doesn't still counts as hidden.
        rig.hub.panelShown(mainPanel, false)
        rig.hub.panelShown(mainPanel, true)
        #expect(!session.attached)
        // The detach reaches the runtime in a task, so the batch is only sent once it has.
        await session.screen?.value
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.log.values.contains("ideas: sent") })
        for _ in 0..<10 {
            rig.ticker.fire()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rig.text() == "first")

        rig.hub.setWindowShown(true)
        #expect(session.attached)
        #expect(await rig.frames { rig.text() == "later" })
    }

    // A Reload whose manifest no longer names a panel closes that panel, and the module starts
    // afresh in the panels it still has.
    @Test func aReloadClosesAPanelItsManifestDropped() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await rig.hub.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        try rig.writeManifest(id: "ideas", panels: [("main", "Ideas")], in: folder)
        #expect(await rig.hub.reload("ideas") == nil)
        #expect(rig.calls.closed == [sidePanel])
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(rig.hub.notice(of: "ideas") == nil)
    }
}
