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
    // The time zones the Mac has been in, the last one now, and London's until a test records one.
    let zones = Recorder<String>()
    var opened: [PanelID] = []
    var closed: [PanelID] = []
}

// One hub on a fake host, with Heimdall's core on fake links and a fake CLI for module jobs. The
// hub hears Developer mode at once, as the shell tells it when the settings open, unless a test
// asks for a hub that hasn't heard yet (told: false). host: false makes a hub with no host and no
// core, as a build without one has. A sleeping CLI holds every job until it's killed. installs
// gives the hub installed modules on its core, with a code host that only answers what a test
// scripts (ModuleHubInstalledTests), and watcher gives it a folder watcher, which the tests of
// the reload after a change pass a fake for (ModuleHubWatchTests). slack gives the core Slack's
// parts: an account connected to the example workspace from a slack.json with no token, once it
// has read that file, and a reader with fake tokens on a fake Slack (slackWeb), as the shell
// wires them, so nothing reaches Slack or a keychain (ModuleHubSignalTests). inventory is what the
// hub and its installed modules hold each module's requires to, this build's own unless a test
// plays another Bifrost.
@MainActor
struct HubRig {
    let folder: TemporaryFolder
    let fake: FakeModuleHost
    let clock: ManualClock
    let ticker: ManualTicker
    let calls: HubCalls
    let links: LinkCalls
    let claude: FakeJobClaude
    let log: Recorder<String>
    let installed: InstalledModules?
    let slackAccount: SlackAccount?
    let slackWeb: FakeSlackWeb?
    let hub: ModuleHub
    // The hubs anotherHub made, whose stores save into the same folder.
    let others = Recorder<ModuleHub>()

    init(
        afterCode: String = "", developerMode: Bool = true, told: Bool = true, host: Bool = true,
        limits: ModuleLimits = .standard, sleepingCLI: Bool = false, installs: Bool = false,
        watcher: (any FolderWatching)? = nil, slack: Bool = false,
        inventory: HostInventory = .current
    ) throws {
        let folder = try TemporaryFolder()
        let fake = try FakeModuleHost(in: folder, afterCode: afterCode)
        let clock = ManualClock()
        let ticker = ManualTicker()
        let calls = HubCalls()
        let links = LinkCalls()
        let claude = try FakeJobClaude(in: folder, sleeps: sleepingCLI)
        links.claude = claude.runner
        let log = Recorder<String>()
        links.log = log
        calls.developerMode = developerMode
        let parts = try slack ? Self.makeSlack(folder: folder, clock: clock) : nil
        slackAccount = parts?.parts.account
        slackWeb = parts?.web
        let core =
            host
            ? Self.makeCore(
                folder: folder, clock: clock, links: links, log: log, slack: parts?.parts)
            : nil
        let installed =
            installs
            ? core.map {
                Self.makeInstalled(
                    folder: folder, core: $0, clock: clock, log: log, inventory: inventory)
            }
            : nil
        hub = Self.makeHub(
            fake: fake, folder: folder, clock: clock, ticker: ticker, calls: calls, log: log,
            told: told, host: host, limits: limits, core: core, installed: installed,
            watcher: watcher, inventory: inventory)
        self.folder = folder
        self.fake = fake
        self.clock = clock
        self.ticker = ticker
        self.calls = calls
        self.links = links
        self.claude = claude
        self.log = log
        self.installed = installed
    }

    private static func makeCore(
        folder: TemporaryFolder, clock: ManualClock, links: LinkCalls, log: Recorder<String>,
        slack: SlackParts? = nil
    ) -> HeimdallCore {
        HeimdallCore(
            supportFolder: support(of: folder), jobsRoot: jobsRoot(of: folder),
            links: links.links, slack: slack, clock: clock, log: { log.record($0) })
    }

    private static func makeSlack(folder: TemporaryFolder, clock: ManualClock) throws
        -> (parts: SlackParts, web: FakeSlackWeb)
    {
        let slackFolder = folder.url.appending(path: "slack", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: slackFolder, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let connection = SlackConnection(
            teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
            teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: nil,
            connectedAt: now)
        try JSONFile.write(
            JSONFile.encode(SlackConnectionFile(connection: connection)),
            to: SlackConnectionFile.url(in: slackFolder))
        let account = SlackAccount(
            variant: .development, support: slackFolder, store: MemorySecretStore(),
            web: FakeSlackWeb(), openInBrowser: { _ in false }, clock: clock, now: { now },
            log: { _ in })
        let web = FakeSlackWeb(clock: clock)
        let reader = SlackReader(
            tokens: FakeTokens(), web: web, clock: clock, now: { now }, log: { _ in })
        account.onDisconnect = { [weak reader] in await reader?.forgetAll() }
        return (SlackParts(account: account, reader: reader), web)
    }

    private static func makeInstalled(
        folder: TemporaryFolder, core: HeimdallCore, clock: ManualClock, log: Recorder<String>,
        inventory: HostInventory
    ) -> InstalledModules {
        InstalledModules(
            support: support(of: folder),
            installer: ModuleInstaller(
                host: FakeCodeHost(), limits: .standard, moduleLimits: .standard,
                inventory: inventory),
            core: core, limits: .standard, clock: clock, log: { log.record($0) })
    }

    private static func makeHub(
        fake: FakeModuleHost, folder: TemporaryFolder, clock: ManualClock, ticker: ManualTicker,
        calls: HubCalls, log: Recorder<String>, told: Bool = true, host: Bool = true,
        limits: ModuleLimits = .standard, core: HeimdallCore? = nil,
        installed: InstalledModules? = nil, watcher: (any FolderWatching)? = nil,
        inventory: HostInventory = .current
    ) -> ModuleHub {
        let config = ModuleHubConfig(
            hostPath: host ? fake.path : nil, storeFolder: support(of: folder), limits: limits,
            environment: { [zones = calls.zones] in
                HostEnvironment(locale: "en-GB", timeZone: zones.values.last ?? "Europe/London")
            },
            inventory: inventory)
        let hub = ModuleHub(
            config: config, developerMode: { calls.developerMode },
            open: { calls.opened.append($0) }, close: { calls.closed.append($0) }, clock: clock,
            ticker: ticker, log: { log.record($0) }, core: core, installed: installed,
            watcher: watcher)
        if told { hub.setDeveloperMode(calls.developerMode) }
        return hub
    }

    static func support(of folder: TemporaryFolder) -> URL {
        URL(filePath: folder.appending("support"), directoryHint: .isDirectory)
    }

    static func jobsRoot(of folder: TemporaryFolder) -> URL {
        URL(filePath: folder.appending("jobs/bifrost-test"), directoryHint: .isDirectory)
    }

    // The hub's core, which every rig with a host has.
    var core: HeimdallCore {
        get throws { try #require(hub.core) }
    }

    // A second hub on the same fake and stores, as Bifrost would make at its next launch. It has
    // its own ticker, and no core unless it installs, when it gets a core and installed modules
    // of its own on the same support folder. Its inventory plays that launch's Bifrost. The test
    // stops it.
    func anotherHub(
        told: Bool = true, installs: Bool = false, inventory: HostInventory = .current
    ) -> ModuleHub {
        let core =
            installs ? Self.makeCore(folder: folder, clock: clock, links: links, log: log) : nil
        let made = Self.makeHub(
            fake: fake, folder: folder, clock: clock, ticker: ManualTicker(), calls: calls,
            log: log, told: told, core: core,
            installed: core.map {
                Self.makeInstalled(
                    folder: folder, core: $0, clock: clock, log: log, inventory: inventory)
            }, inventory: inventory)
        others.record(made)
        return made
    }

    // True once dev-modules.json holds the module, so a hub opened after this lists it.
    func saved(_ id: String) -> Bool {
        let file = DevModuleStore.file(in: Self.support(of: folder))
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false))
        else { return false }
        // The file is pretty-printed, and only the id is the whole of a string.
        return String(decoding: data, as: UTF8.self).contains("\"\(id)\"")
    }

    // Loads the folder, pressing Allow if an approval shows.
    func loadAllowing(_ folder: URL) async throws -> LoadRefusal? {
        let (hub, core) = (hub, try core)
        let load = Task { await hub.dev.load(folder: folder) }
        let end = TaskEnd(load)
        #expect(await waitUntil { end.ended || core.desk.current != nil })
        _ = answer(core, true)
        return await ended(load)
    }

    // Kills whatever still runs, then takes the folder away once every hub the rig made has
    // finished its stores' last saves, as a quit waits for them, so none lands after it's gone.
    func remove() {
        hub.stopAll()
        let hubs = [hub] + others.values
        folder.remove { for each in hubs { await each.waitForWrites() } }
    }

    // MARK: Module folders

    // Makes a module folder called name with a manifest of the id and panels (id and title) and
    // module.js holding the code, which the fake's afterCode can look for in its code line.
    func moduleFolder(
        _ name: String, id: String = "ideas", panels: [(String, String)] = [("main", "Ideas")],
        asks: [ModulePermission] = [], entries: [String] = [], requires: String? = nil,
        code: String
    ) throws -> URL {
        let folder = URL(filePath: self.folder.appending(name), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try writeManifest(
            id: id, panels: panels, asks: asks, entries: entries, requires: requires, in: folder)
        try writeCode(code, in: folder)
        return folder
    }

    // A requires goes in as given, and entries are permissions as JSON, after the ones in asks.
    func writeManifest(
        id: String, panels: [(String, String)] = [("main", "Ideas")],
        asks: [ModulePermission] = [], entries: [String] = [], requires: String? = nil,
        in folder: URL
    ) throws {
        let list = panels.map { #"{"id":"\#($0.0)","title":"\#($0.1)"}"# }.joined(separator: ",")
        let asked = asks.map { #"{"id":"\#($0.rawValue)","reason":"To try it."}"# }
        let permissions = (asked + entries).joined(separator: ",")
        let requiresField = requires.map { #""requires":\#($0),"# } ?? ""
        let manifest =
            #"{"framework":1,"id":"\#(id)","name":"Ideas","panels":[\#(list)],"#
            + #""permissions":[\#(permissions)],"# + requiresField + #""version":"1.0.0"}"#
        try Data(manifest.utf8).write(to: folder.appending(path: ModuleFolder.manifestName))
    }

    // Moves a folder in the test's folder to another name there.
    func move(_ name: String, to other: String) throws {
        try FileManager.default.moveItem(
            atPath: folder.appending(name), toPath: folder.appending(other))
    }

    // Rebuilds module.js.
    func writeCode(_ code: String, in folder: URL) throws {
        try Data(code.utf8).write(to: folder.appending(path: ModuleFolder.codeName))
    }

    // MARK: What the fake saw

    // The code lines the fake has had, one for each host that got as far as running a module.
    var runs: Int {
        ((try? fake.received()) ?? []).filter(FakeModuleHost.isCodeLine).count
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
    nonisolated static let badLine = #"{"ops":[["create",0,"Stack",{}]],"type":"batch"}"#
    // One this version of Bifrost doesn't have the block for.
    nonisolated static let unknownLine = #"{"ops":[["create",9,"Script",{}]],"type":"batch"}"#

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

// The approval Heimdall's panel shows, if it shows one.
@MainActor
private func approvalShown(_ core: HeimdallCore) -> ApprovalRequest? {
    guard case .approval(let approval)? = core.desk.current?.kind else { return nil }
    return approval
}

// Presses Allow or Don't allow on the approval that shows, or gives false when there's none.
@MainActor
private func answer(_ core: HeimdallCore, _ allow: Bool) -> Bool {
    guard let item = core.desk.current, case .approval = item.kind else { return false }
    core.desk.answer(allow, item: item.id)
    return true
}

// A module's call line, as the host sends it.
private func callLine(_ id: Int, _ name: String, _ args: String) -> String {
    #"{"args":\#(args),"id":\#(id),"name":"\#(name)","type":"call"}"#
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
@Suite("Module hub", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubTests {
    init() throws { try TestSandbox.require() }

    @Test func eachEndHasItsNotice() {
        let probes = SelfTestResult(
            fds: .closed, read: .allowed, socket: .denied, spawn: .denied, write: .denied,
            lookup: .denied)
        let cases: [(RuntimeEnd, ModuleNotice?)] = [
            (.stopped, nil), (.paused(.tooFast), .paused), (.paused(.badProp(3, "gap")), .paused),
            (.paused(.unknownBlock("Gauge")), .pausedOnUnknown),
            (.paused(.unknownProp(3, "footer")), .pausedOnUnknown),
            (.paused(.unknownValue(3, "tone")), .pausedOnUnknown),
            (.failedToStart(.codeChanged), .codeChanged),
            (.failedToStart(.selfTest(probes)), .unsafe), (.failedToStart(.sandbox), .unsafe),
            (.failedToStart(.spawn(ENOENT)), .couldntStart),
            (.failedToStart(.noHello), .couldntStart), (.failedToStart(.badHello), .couldntStart),
            (.failedToStart(.protocolMismatch(0)), .couldntStart),
            (.failedToStart(.engine), .couldntStart),
            (.failedToStart(.codeTooLarge), .couldntStart),
            (.crashed(.signalled(SIGSEGV)), .crashed), (.protocolFault("bad-reply"), .crashed),
            (.overMemory(300_000_000), .overMemory), (.hung, .hung), (.busy, .busy),
        ]
        for (end, notice) in cases { expectEqual(ModuleNotice.of(end), notice, "\(end)") }
        expectEqual(ModuleNotice.folderGone.text, LoadRefusal.folderGone.text)
        expectEqual(ModuleNotice.filesChanged.text, LoadRefusal.filesChanged.text)
        expectEqual(ModuleNotice.paused.action, .resume)
        expectEqual(ModuleNotice.pausedOnUnknown.action, .resume)
        let stuck: [ModuleNotice] = [
            .stoppedAgain, .stoppedOnUnknown, .notLoaded, .filesChanged,
        ]
        for notice in stuck {
            #expect(notice.action == nil)
        }
        // A start whose read was refused: a folder that's gone and an installed module's changed
        // files have notices of their own, and anything else couldn't start.
        let refusals: [LoadRefusal] = [.folderGone, .filesChanged, .noCode, .linked, .unreadable]
        expectEqual(
            refusals.map { ModuleNotice.of($0) },
            [.folderGone, .filesChanged, .couldntStart, .couldntStart, .couldntStart])
        let reloads: [ModuleNotice] = [
            .crashed, .overMemory, .hung, .busy, .codeChanged, .couldntStart, .unsafe, .folderGone,
        ]
        for notice in reloads { expectEqual(notice.action, .reload) }
        expectEqual([NoticeAction.resume, .reload].map(\.label), ["Resume", "Reload"])
    }

    // MARK: Panels and the module's life

    // A host only hears the time zone and the region with its code, so a running module starts
    // afresh when either changes, and goes on when neither has.
    @Test func aNewTimeZoneStartsARunningModuleAgain() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        let session = try #require(rig.hub.sessions["ideas"])
        let first = session.ticket
        rig.hub.environmentChanged()
        expectEqual(session.ticket, first)

        rig.calls.zones.record("America/New_York")
        rig.hub.environmentChanged()
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(await waitUntil { hostGone(rig.pids[0]) })
        expectEqual(session.environment?.timeZone, "America/New_York")
    }

    @Test func aPanelOpenStartsTheModule() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([HubRig.drawLine(text: "hi")]))
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        expectEqual(rig.hub.lists.modules.map(\.manifest.id), ["ideas"])
        #expect(!rig.fake.started)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "hi" })
        #expect(rig.fake.started)
        #expect(rig.hub.notice(of: "ideas") == nil)
        try expectEqual(rig.fake.received().first, FakeModuleHost.codeLine("draw()"))
    }

    // Review Focus 5: closing one of two panels keeps the module running, and closing both
    // stops it.
    @Test func theLastCloseStopsTheModule() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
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
        expectEqual(rig.pids.count, 1)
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
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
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
        expectEqual(rig.text(), "first")
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "later" })
    }

    // Review Focus 3: a panel restored while Developer mode is off, or of a module that was
    // never loaded, starts nothing and says the module isn't loaded.
    @Test func aPanelOfAModuleThatIsntLoadedStartsNothing() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        let stray = PanelID.module(id: "notes", panel: "main")
        rig.hub.panelOpened(stray)
        expectEqual(rig.hub.notice(of: "notes"), .notLoaded)
        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        rig.hub.panelOpened(mainPanel)
        expectEqual(rig.hub.notice(of: "ideas"), .notLoaded)
        expectEqual(rig.hub.lists.modules, [])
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
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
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
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(await waitUntil { rig.saved("ideas") })
        try rig.move("ideas", to: "moved")
        await rig.hub.dev.checkFolders()
        expectEqual(rig.hub.problem(of: "ideas"), .folderGone)
        try rig.move("moved", to: "ideas")
        await rig.hub.dev.checkFolders()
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

    // A folder whose requires this build can't meet is refused at Load before anything's asked or
    // saved, and a Reload that brings one keeps the version that was loaded running, with the
    // refusal on its row. The Event log says what each needs, and a Bifrost that has it reloads
    // the new version.
    @Test func aLoadOrReloadThisBuildCantRunIsRefused() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let hub = rig.hub
        let later = try rig.moduleFolder("later", requires: laterRequires, code: "draw()")
        let refusal = await hub.dev.load(folder: later)
        guard case .needsNewerBifrost(let incompatibility)? = refusal else {
            Issue.record("Not refused for its requires: \(String(describing: refusal))")
            return
        }
        expectEqual(refusal?.text, "Incompatible with this version of Bifrost.")
        #expect(try rig.core.desk.current == nil)
        #expect(hub.lists.modules.isEmpty && !rig.saved("ideas"))
        let line = "ideas 1.0.0 incompatible. \(needsLaterSlack)"
        expectEqual(rig.log.values.filter { $0 == line }.count, 1)

        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        let loaded = try #require(hub.entry("ideas"))
        try rig.writeManifest(id: "ideas", requires: laterRequires, in: folder)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        await expectEqual(hub.dev.reload("ideas"), .needsNewerBifrost(incompatibility))
        expectEqual(hub.entry("ideas"), loaded)
        expectEqual(hub.problem(of: "ideas"), .needsNewerBifrost(incompatibility))
        #expect(hub.notice(of: "ideas") == nil && hub.sessions["ideas"]?.runtime != nil)
        expectEqual(kill(try #require(rig.pids.first), 0), 0)
        expectEqual(rig.log.values.filter { $0 == line }.count, 2)
        hub.stopAll()

        let next = rig.anotherHub(inventory: laterInventory)
        defer { next.stopAll() }
        #expect(await next.dev.reload("ideas") == nil)
        expectEqual(next.entry("ideas")?.manifest.requires, ["slack": slackLater])
    }

    // Review Focus 3: a module whose folder moved or went says so, with Reload, and so does its
    // row in Settings.
    @Test func aMissingFolderShowsItsNotice() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let moved = URL(filePath: rig.folder.appending("moved"), directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: moved)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .folderGone })
        expectEqual(rig.hub.notice(of: "ideas")?.action, .reload)
        expectEqual(rig.hub.problem(of: "ideas"), .folderGone)
        #expect(!rig.fake.started)
    }

    @Test func developerModeOffClosesPanelsStopsHostsAndKeepsTheFolders() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        let loaded = rig.hub.lists.modules
        rig.hub.openPanels(of: "ideas")
        expectEqual(rig.calls.opened, [mainPanel, sidePanel])
        // The canvas makes a body for each panel it opens.
        for panel in rig.calls.opened { rig.hub.panelOpened(panel) }
        #expect(await waitUntil { rig.pids.count == 1 })
        let pid = try #require(rig.pids.first)

        rig.calls.developerMode = false
        rig.hub.setDeveloperMode(false)
        expectEqual(rig.calls.closed, [mainPanel, sidePanel])
        for panel in rig.calls.closed { rig.hub.panelClosed(panel) }
        #expect(await waitUntil { hostGone(pid) })
        expectEqual(rig.hub.lists.modules, [])
        expectEqual(rig.hub.notice(of: "ideas"), .notLoaded)

        rig.calls.developerMode = true
        rig.hub.setDeveloperMode(true)
        expectEqual(rig.hub.lists.modules, loaded)
        expectEqual(rig.pids.count, 1)
    }

    // MARK: Notices

    // A refused batch pauses the module with Resume, and the last good tree stays.
    @Test func aPauseShowsResume() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid
                + FakeModuleHost.lines([HubRig.drawLine(text: "hi"), HubRig.badLine]))
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .paused })
        expectEqual(rig.hub.notice(of: "ideas")?.action, .resume)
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
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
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
        expectEqual(rig.hub.notice(of: "ideas"), .stoppedAgain)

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

    // A module that draws something this version doesn't have says so, and Resume and the 2 minutes
    // work as they do for any other pause.
    @Test func aPauseOnSomethingUnknownSaysSo() async throws {
        let rig = try HubRig(afterCode: HubRig.onCue(FakeModuleHost.lines([HubRig.unknownLine])))
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.runs == 1 })
        #expect(rig.make("go-1"))
        #expect(await waitUntil { rig.hub.notice(of: "ideas") != nil })
        expectEqual(rig.hub.notice(of: "ideas"), .pausedOnUnknown)

        rig.hub.resume("ideas")
        #expect(await waitUntil { rig.runs == 2 })
        #expect(rig.hub.notice(of: "ideas") == nil)
        rig.clock.advance(by: .seconds(60))
        #expect(rig.make("go-2"))
        #expect(await waitUntil { rig.hub.notice(of: "ideas") != nil })
        expectEqual(rig.hub.notice(of: "ideas"), .stoppedOnUnknown)
        rig.hub.resume("ideas")
        expectEqual(rig.hub.notice(of: "ideas"), .stoppedOnUnknown)
    }

    @Test func aCrashShowsReloadAndReloadReadsTheFolderAgain() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid + "if (index($line, 'CRASH') >= 0) { exit 1; } "
                + FakeModuleHost.lines([HubRig.drawLine(text: "hi")]))
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "CRASH()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .crashed })
        expectEqual(rig.hub.notice(of: "ideas")?.action, .reload)

        try rig.writeCode("draw()", in: folder)
        #expect(await rig.hub.dev.reload("ideas") == nil)
        expectEqual(
            rig.hub.lists.modules.first?.codeSha256, ModuleCode.sha256(of: Data("draw()".utf8)))
        #expect(await rig.frames { rig.text() == "hi" })
        #expect(rig.hub.notice(of: "ideas") == nil)
        expectEqual(rig.pids.count, 2)
    }

    // A folder with no publication record, as an SDK before the record writes, is read as it
    // always has been: a start after a rebuild the hub hasn't reloaded says the code has changed.
    @Test func aRebuildWithoutReloadShowsCodeChanged() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        try rig.writeCode("draw(2)", in: folder)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.hub.notice(of: "ideas") == .codeChanged })
        expectEqual(rig.hub.notice(of: "ideas")?.action, .reload)
        #expect(!rig.fake.started)
    }

    // With a publication record, a rebuild the hub hasn't reloaded leaves the build it loaded to
    // run, as the hub keeps it (user decision, 2026-12-20), and after a relaunch, with nothing
    // kept, a complete newer build says the code has changed, as a legacy folder's always does.
    @Test func aRebuildWithoutReloadRunsTheKeptBuild() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = URL(filePath: rig.folder.appending("ideas"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let writer = RecordPublish(folder: folder, watcher: FakeFolderWatcher())
        try writer.publish(publishedA)
        #expect(try await rig.loadAllowing(folder) == nil)
        try writer.publish(PublishedChange.everything.build)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(rig.received(FakeModuleHost.codeLine(publishedA.code)))
        #expect(rig.hub.notice(of: "ideas") == nil)

        await rig.hub.waitForWrites()
        rig.hub.stopAll()
        let next = rig.anotherHub()
        defer { next.stopAll() }
        next.panelOpened(mainPanel)
        #expect(await waitUntil { next.notice(of: "ideas") == .codeChanged })
        expectEqual(rig.pids.count, 1)
    }

    // MARK: The whole hub

    // stopAll is synchronous, so the app can call it as it quits.
    @Test func stopAllKillsEveryHostAtOnce() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "a()")) == nil)
        let notes = try rig.moduleFolder("notes", id: "notes", code: "b()")
        #expect(await rig.hub.dev.load(folder: notes) == nil)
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
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        let first = try #require(rig.pids.first)
        let notesPanel = PanelID.module(id: "notes", panel: "main")
        rig.hub.panelOpened(notesPanel)
        expectEqual(rig.hub.notice(of: "notes"), .notLoaded)

        try rig.writeManifest(id: "notes", in: folder)
        #expect(await rig.hub.dev.reload("ideas") == nil)
        expectEqual(rig.hub.lists.modules.map(\.manifest.id), ["notes"])
        expectEqual(rig.calls.closed, [mainPanel])
        expectEqual(rig.hub.notice(of: "ideas"), .notLoaded)
        #expect(await waitUntil { hostGone(first) })
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(rig.hub.notice(of: "notes") == nil)
        // The old id has nothing left to read.
        await expectEqual(rig.hub.dev.reload("ideas"), .folderGone)
    }

    // A build with no host never opens dev-modules.json and has no Heimdall core, so it never
    // makes the Modules folder, which in the Release app is in the shared support folder. A
    // restored module panel still says the module isn't loaded, and Load and Reload refuse.
    @Test func aBuildWithNoHostOpensNoStore() async throws {
        let rig = try HubRig(host: false)
        defer { rig.remove() }
        #expect(!rig.hub.isAvailable)
        #expect(rig.hub.core == nil)
        rig.hub.panelOpened(mainPanel)
        expectEqual(rig.hub.notice(of: "ideas"), .notLoaded)
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        await expectEqual(rig.hub.dev.load(folder: folder), .unreadable)
        await expectEqual(rig.hub.dev.reload("ideas"), .folderGone)
        await rig.hub.dev.checkFolders()
        await rig.hub.waitForWrites()
        expectEqual(rig.hub.lists.modules, [])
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
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        #expect(await waitUntil { rig.saved("ideas") })
        rig.calls.developerMode = false
        let next = rig.anotherHub(told: false)
        defer { next.stopAll() }
        next.panelOpened(mainPanel)
        next.panelOpened(.module(id: "notes", panel: "main"))
        // A Reload waits for the list to open, so the notices below are read with it open.
        await expectEqual(next.dev.reload("absent"), .folderGone)
        #expect(next.notice(of: "ideas") == nil && next.notice(of: "notes") == nil)
        #expect(next.sessions["ideas"]?.run == nil)
        next.setDeveloperMode(false)
        #expect(await waitUntil { next.notice(of: "ideas") == .notLoaded })
        expectEqual(next.notice(of: "notes"), .notLoaded)
        expectEqual(rig.calls.closed, [])
        rig.calls.developerMode = true
        next.setDeveloperMode(true)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(next.notice(of: "ideas") == nil)
    }

    // A folder check that a newer Reload overtook while it looked leaves the Reload's answer.
    @Test func aStaleFolderCheckLeavesANewerAnswer() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        let gate = TestGate()
        defer { gate.openAll() }
        let mark = ReloadMark()
        // A check that starts before the Reload is held, then answers that the folder has gone,
        // as it would have a moment ago. One that starts after it looks for real.
        rig.hub.dev.folderCheck = { folders in
            guard mark.isBefore else { return await DevFolder.gone(folders) }
            await gate.pass()
            return Set(folders)
        }
        let check = Task { await rig.hub.dev.checkFolders() }
        #expect(await gate.waitUntilHolding(1))
        #expect(await rig.hub.dev.reload("ideas") == nil)
        mark.end()
        gate.openAll()
        await check.value
        #expect(rig.hub.problem(of: "ideas") == nil)
        // A check that nothing overtook still writes its answer.
        try rig.move("ideas", to: "moved")
        await rig.hub.dev.checkFolders()
        expectEqual(rig.hub.problem(of: "ideas"), .folderGone)
    }

    // A Remove right before a quit is in dev-modules.json once waitForWrites ends.
    @Test func waitForWritesEndsWithTheNewestListSaved() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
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
            #expect(await rig.hub.dev.load(folder: folder) == nil)
        }
        await rig.hub.waitForWrites()
        rig.hub.remove("ideas")
        rig.hub.remove("notes")
        await rig.hub.waitForWrites()
        #expect(!rig.saved("ideas") && !rig.saved("notes") && rig.saved("plans"))
        let next = rig.anotherHub()
        defer { next.stopAll() }
        // A Reload waits for the list to open, so the list below is read with it open.
        await expectEqual(next.dev.reload("absent"), .folderGone)
        expectEqual(next.lists.modules.map(\.manifest.id), ["plans"])
    }

    @Test func loadRefusesADuplicateID() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        #expect(await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "a()")) == nil)
        let copy = try rig.moduleFolder("ideas-copy", code: "b()")
        await expectEqual(rig.hub.dev.load(folder: copy), .duplicate("ideas"))
        expectEqual(rig.hub.lists.modules.map(\.folder), [rig.folder.appending("ideas")])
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
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "first" })
        let session = try #require(rig.hub.sessions["ideas"])
        expectEqual(session.mirror.generation, 1)
        // No frame fires while the batches come, so they wait in the relay until they're over.
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.log.values.contains("ideas: sent") })
        #expect(await rig.frames { rig.text() == "step 20" })
        expectEqual(session.mirror.generation, 2)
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
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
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
        expectEqual(rig.text(), "first")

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
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        try rig.writeManifest(id: "ideas", panels: [("main", "Ideas")], in: folder)
        #expect(await rig.hub.dev.reload("ideas") == nil)
        expectEqual(rig.calls.closed, [sidePanel])
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(rig.hub.notice(of: "ideas") == nil)
    }

    // MARK: Heimdall

    // A Load of a module that asks for permissions waits for the user's answer. Allow lists it
    // with what it asked for, and Don't allow lists nothing and grants nothing.
    @Test func aLoadAsksForApprovalFirst() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        let load = Task { await hub.dev.load(folder: folder) }
        #expect(await waitUntil { core.desk.current != nil })
        let approval = try #require(approvalShown(core))
        #expect(approval.module == "ideas" && approval.name == "Ideas" && approval.kind == .load)
        expectEqual(approval.new, [.notify])
        expectEqual(hub.lists.modules, [])
        #expect(answer(core, true))
        #expect(await ended(load) == nil)
        expectEqual(hub.lists.modules.map(\.manifest.id), ["ideas"])
        expectEqual(core.record("ideas").grants.allowed, [.notify])

        let notes = try rig.moduleFolder("notes", id: "notes", asks: [.readUsage], code: "b()")
        let refused = Task { await hub.dev.load(folder: notes) }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(answer(core, false))
        await expectEqual(ended(refused), .notAllowed)
        expectEqual(hub.lists.modules.map(\.manifest.id), ["ideas"])
        expectEqual(core.record("notes"), ModuleRecord())
    }

    // User decision 6: a module that asks for nothing loads and reloads with no approval.
    @Test func aModuleThatAsksForNothingStartsAtOnce() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        for step in 0..<2 {
            let run = Task {
                if step == 0 { return await hub.dev.load(folder: folder) }
                return await hub.dev.reload("ideas")
            }
            let end = TaskEnd(run)
            #expect(await waitUntil { end.ended || core.desk.current != nil })
            #expect(core.desk.current == nil)
            #expect(await ended(run) == nil)
        }
        expectEqual(hub.lists.modules.map(\.manifest.id), ["ideas"])
    }

    // R20: the list is checked again once the user answers, so a module that took the id while
    // the approval showed keeps it, and nothing is granted to the id for the refused one.
    @Test func aDuplicateLoadedWhileTheApprovalShowsWins() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let asking = try rig.moduleFolder("ideas", asks: [.notify], code: "a()")
        let quiet = try rig.moduleFolder("ideas-copy", code: "b()")
        let load = Task { await hub.dev.load(folder: asking) }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(await hub.dev.load(folder: quiet) == nil)
        #expect(answer(core, true))
        await expectEqual(ended(load), .duplicate("ideas"))
        expectEqual(hub.lists.modules.map(\.folder), [rig.folder.appending("ideas-copy")])
        expectEqual(core.record("ideas").grants.allowed, [])
    }

    // Only the permission the new version adds is marked. Don't allow keeps the module as it
    // was, running, and Allow takes the new version.
    @Test func aReloadThatAsksForMoreNeedsAllow() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        try rig.writeManifest(id: "ideas", asks: [.notify, .readUsage], in: folder)

        let denied = Task { await hub.dev.reload("ideas") }
        #expect(await waitUntil { core.desk.current != nil })
        let approval = try #require(approvalShown(core))
        expectEqual(approval.kind, .reload)
        expectEqual(approval.new, [.readUsage])
        expectEqual(approval.permissions.map(\.permission), [.notify, .readUsage])
        #expect(answer(core, false))
        await expectEqual(ended(denied), .moreNotAllowed)
        expectEqual(hub.problem(of: "ideas"), .moreNotAllowed)
        expectEqual(hub.lists.modules.first?.manifest.permissions.map(\.permission), [.notify])
        expectEqual(core.record("ideas").grants.allowed, [.notify])
        #expect(hub.notice(of: "ideas") == nil)
        expectEqual(rig.pids.count, 1)

        let allowed = Task { await hub.dev.reload("ideas") }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(answer(core, true))
        #expect(await ended(allowed) == nil)
        expectEqual(core.record("ideas").grants.allowed, [.notify, .readUsage])
        #expect(hub.problem(of: "ideas") == nil)
        #expect(await waitUntil { rig.pids.count == 2 })
    }

    @Test func aReloadWithTheSamePermissionsDoesntAsk() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        let reload = Task { await hub.dev.reload("ideas") }
        let end = TaskEnd(reload)
        #expect(await waitUntil { end.ended || core.desk.current != nil })
        #expect(core.desk.current == nil)
        #expect(await ended(reload) == nil)
        expectEqual(core.record("ideas").grants.allowed, [.notify])
    }

    // Remove forgets the grants, the storage and the jobs, so the same id from another folder
    // asks again and starts with empty storage.
    @Test func removeForgetsGrantsStorageAndJobs() async throws {
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([
                callLine(1, "storage.set", #"{"key":"k","value":1}"#),
                callLine(2, "llm.job", #"{"prompt":"Sum up"}"#),
            ]))
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.jobs], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(#"{"id":1,"type":"result","value":null}"#) })
        #expect(await waitUntil { hub.waiting("ideas") == 1 })
        await hub.waitForWrites()
        let storage = try #require(
            ModuleStorage.folder(for: "ideas", in: HubRig.support(of: rig.folder)))
        #expect(fileExists(storage.appending(path: "storage.json").path(percentEncoded: false)))

        hub.remove("ideas")
        expectEqual(hub.waiting("ideas"), 0)
        await hub.waitForWrites()
        expectEqual(core.record("ideas"), ModuleRecord())
        #expect(!fileExists(storage.path(percentEncoded: false)))

        let copy = try rig.moduleFolder("ideas-copy", asks: [.jobs], code: "draw()")
        let load = Task { await hub.dev.load(folder: copy) }
        #expect(await waitUntil { core.desk.current != nil })
        #expect(answer(core, true))
        #expect(await ended(load) == nil)
        let module = try #require(hub.lists.modules.first)
        let router = core.router(for: module, isOn: { true })
        let get = await router.answer(name: "storage.get", args: .object(["key": .string("k")]))
        expectEqual(get, .value(.null))
    }

    @Test func refreshSendsTheSignalAndRunsWaitingJobs() async throws {
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([callLine(1, "llm.job", #"{"prompt":"Sum up"}"#)]))
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.jobs], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.waiting("ideas") == 1 })
        #expect(rig.claude.pid == nil)
        hub.refresh("ideas")
        expectEqual(hub.waiting("ideas"), 0)
        let signal = #"{"name":"refresh","type":"signal","value":null}"#
        let result = #"{"id":1,"type":"result","value":{"text":"hi"}}"#
        #expect(await waitUntil { rig.received(signal) })
        #expect(await waitUntil { rig.received(result) })
    }

    // Two overflows of the screen backlog within overflowAgain pause the module, and two further
    // apart each draw it again from a snapshot.
    @Test(arguments: [2, 6])
    func aSecondOverflowWithinFiveSecondsPauses(seconds: Int) async throws {
        var limits = ModuleLimits.standard
        limits.screenBacklog = 400
        let first = (1...20).map { #"{"ops":[["setText",3,"step \#($0)"]],"type":"batch"}"# }
        let second = (1...20).map { #"{"ops":[["setText",3,"again \#($0)"]],"type":"batch"}"# }
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([HubRig.drawLine(text: "first")])
                + FakeModuleHost.waitForFile("go-1")
                + FakeModuleHost.lines(first + [FakeModuleHost.logLine("sent 1")])
                + FakeModuleHost.waitForFile("go-2")
                + FakeModuleHost.lines(second + [FakeModuleHost.logLine("sent 2")]),
            limits: limits)
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(await rig.frames { rig.text() == "first" })
        let session = try #require(rig.hub.sessions["ideas"])
        // No frame fires while each burst comes, so it waits in the relay until it's over.
        #expect(rig.make("go-1"))
        #expect(await waitUntil { rig.log.values.contains("ideas: sent 1") })
        #expect(await rig.frames { rig.text() == "step 20" })
        expectEqual(session.mirror.generation, 2)
        rig.clock.advance(by: .seconds(seconds))
        #expect(rig.make("go-2"))
        #expect(await waitUntil { rig.log.values.contains("ideas: sent 2") })
        if seconds < 5 {
            #expect(await rig.frames { rig.hub.notice(of: "ideas") == .paused })
            #expect(rig.log.values.contains { $0.contains("screen-backlog") })
            expectEqual(rig.text(), "step 20")
        } else {
            #expect(await rig.frames { rig.text() == "again 20" })
            expectEqual(session.mirror.generation, 3)
            #expect(rig.hub.notice(of: "ideas") == nil)
        }
    }

    // User decision 2: what the user types into a field reaches the module as typed, tokens
    // and all, as handing it over is what the field is for.
    @Test func aFieldEventIsNotFiltered() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        #expect(
            await rig.hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        rig.hub.panelOpened(mainPanel)
        let token = "ghp_" + String(repeating: "A", count: 36)
        let event = ModuleEvent(handler: 4, value: .string(token))
        #expect(
            await waitUntil {
                rig.hub.send(event, to: "ideas")
                return rig.received(#"{"handler":4,"type":"event","value":"\#(token)"}"#)
            })
    }

    // R13: closing a module's last panel ends its running job, killing the CLI, and its waiting
    // one.
    @Test func closingTheLastPanelEndsItsJobs() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, sleepingCLI: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.jobs], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        let jobs = core.jobsService.queue
        let request = JobRequest(prompt: "Sum up", input: "", json: false)
        let running = Task { await jobs.submit(request, module: "ideas") }
        #expect(await waitUntil { hub.waiting("ideas") == 1 })
        hub.refresh("ideas")
        #expect(await waitUntil { rig.claude.pid != nil })
        let cli = try #require(rig.claude.pid)
        let waiting = Task { await jobs.submit(request, module: "ideas") }
        #expect(await waitUntil { hub.waiting("ideas") == 1 })

        hub.panelClosed(mainPanel)
        expectEqual(hub.waiting("ideas"), 0)
        await expectEqual(ended(waiting), .failure(.jobCancelled))
        await expectEqual(ended(running), .failure(.jobCancelled))
        #expect(await waitUntil { hostGone(cli) })
    }

    // Developer mode off ends the module's run, its running job and its Discuss request.
    @Test func turningDeveloperModeOffEndsCallsAndJobs() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid
                + FakeModuleHost.lines([
                    callLine(1, "discuss.request", #"{"title":"Look"}"#),
                    callLine(2, "llm.job", #"{"prompt":"Sum up"}"#),
                ]),
            sleepingCLI: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.jobs, .discuss], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { core.desk.current != nil && hub.waiting("ideas") == 1 })
        guard case .discuss(let ask)? = core.desk.current?.kind else {
            Issue.record("The desk shows \(String(describing: core.desk.current))")
            return
        }
        #expect(ask.module == "ideas" && ask.request.title == "Look")
        hub.refresh("ideas")
        #expect(await waitUntil { rig.claude.pid != nil })
        let (cli, host) = (try #require(rig.claude.pid), try #require(rig.pids.first))

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        #expect(core.desk.current == nil)
        expectEqual(hub.waiting("ideas"), 0)
        #expect(await waitUntil { hostGone(cli) && hostGone(host) })
    }

    // Quitting ends a running job with the hosts, and every job after it is refused.
    @Test func stopAllStopsJobsAtOnce() async throws {
        let rig = try HubRig(
            afterCode: FakeModuleHost.lines([callLine(1, "llm.job", #"{"prompt":"Sum up"}"#)]),
            sleepingCLI: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.jobs, .jobsAuto], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.claude.pid != nil })
        let cli = try #require(rig.claude.pid)
        hub.stopAll()
        #expect(await waitUntil { hostGone(cli) })
        let later = await core.jobsService.queue.submit(
            JobRequest(prompt: "Again", input: "", json: false), module: "ideas")
        expectEqual(later, .failure(.jobCancelled))
    }

    // MARK: Fix round 1

    // A record and storage left for an id that isn't listed, as a Remove that didn't finish or a
    // list that lost its entry leaves them, are forgotten at the next Load: it asks again and the
    // module starts with empty storage.
    @Test func aLoadForgetsWhatWasLeftForItsID() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let left = DevModule(
            manifest: ModuleManifest(
                id: "ideas", name: "Ideas", framework: 1,
                panels: [ModulePanel(id: "main", title: "Ideas")],
                permissions: [PermissionRequest(permission: .notify, reason: "To try it.")]),
            folder: rig.folder.appending("gone"), sha256: "")
        core.allow(left.entry)
        let seed = core.router(for: left.entry, isOn: { true })
        let set = await seed.answer(
            name: "storage.set", args: .object(["key": .string("k"), "value": .number(1)]))
        expectEqual(set, .value(.null))
        await hub.waitForWrites()
        expectEqual(core.record("ideas").grants.allowed, [.notify])
        let storage = try #require(
            ModuleStorage.folder(for: "ideas", in: HubRig.support(of: rig.folder)))
        #expect(fileExists(storage.path(percentEncoded: false)))

        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        let load = Task { await hub.dev.load(folder: folder) }
        #expect(await waitUntil { core.desk.current != nil })
        expectEqual(approvalShown(core)?.new, [.notify])
        #expect(!fileExists(storage.path(percentEncoded: false)))
        #expect(answer(core, true))
        #expect(await ended(load) == nil)
        let module = try #require(hub.lists.modules.first)
        let router = core.router(for: module, isOn: { true })
        let get = await router.answer(name: "storage.get", args: .object(["key": .string("k")]))
        expectEqual(get, .value(.null))
    }

    // The list is checked again once a Reload's approval is answered: a module removed
    // meanwhile has gone, and an id another module took meanwhile is a duplicate.
    @Test func aReloadChecksTheListAgainAfterItsAnswer() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let ideas = try rig.moduleFolder("ideas", asks: [.notify], code: "a()")
        #expect(try await rig.loadAllowing(ideas) == nil)
        try rig.writeManifest(id: "ideas", asks: [.notify, .readUsage], in: ideas)
        let removed = Task { await hub.dev.reload("ideas") }
        #expect(await waitUntil { core.desk.current != nil })
        hub.remove("ideas")
        await expectEqual(ended(removed), .folderGone)
        #expect(core.desk.current == nil)
        await hub.waitForWrites()
        expectEqual(hub.lists.modules, [])
        expectEqual(core.record("ideas"), ModuleRecord())

        let plans = try rig.moduleFolder("plans", id: "plans", code: "b()")
        #expect(await hub.dev.load(folder: plans) == nil)
        try rig.writeManifest(id: "notes", asks: [.notify], in: plans)
        let taken = Task { await hub.dev.reload("plans") }
        #expect(await waitUntil { core.desk.current != nil })
        expectEqual(approvalShown(core)?.kind, .load)
        let notes = try rig.moduleFolder("notes", id: "notes", code: "c()")
        #expect(await hub.dev.load(folder: notes) == nil)
        #expect(answer(core, true))
        await expectEqual(ended(taken), .duplicate("notes"))
        expectEqual(hub.lists.modules.map(\.manifest.id), ["plans", "notes"])
        expectEqual(core.record("notes").grants.allowed, [])
    }

    // A Reload whose folder now holds another id forgets the old one, as Remove would.
    @Test func aReloadToANewIDForgetsTheOldOne() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        let old = try #require(hub.lists.modules.first)
        let router = core.router(for: old, isOn: { true })
        let set = await router.answer(
            name: "storage.set", args: .object(["key": .string("k"), "value": .number(1)]))
        expectEqual(set, .value(.null))
        await hub.waitForWrites()
        let storage = try #require(
            ModuleStorage.folder(for: "ideas", in: HubRig.support(of: rig.folder)))
        #expect(fileExists(storage.path(percentEncoded: false)))

        try rig.writeManifest(id: "notes", in: folder)
        #expect(await hub.dev.reload("ideas") == nil)
        await hub.waitForWrites()
        expectEqual(hub.lists.modules.map(\.manifest.id), ["notes"])
        expectEqual(core.record("ideas"), ModuleRecord())
        #expect(!fileExists(storage.path(percentEncoded: false)))
    }

    // MARK: Final fix

    // I1: a listed module's own folder, and any folder inside it, is refused like module data,
    // as its author wrote it and a CLAUDE.md or hook there would steer the session. Once the
    // module's removed its folder is just a folder again.
    @Test func discussRefusesAListedModulesFolder() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        let inside = folder.appending(path: ".claude", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: false)
        let ask = DiscussAsk(
            module: "other", moduleName: "Other", source: "/nonexistent/other",
            request: DiscussRequest(title: "Look", cards: []))
        guard case .success = core.desk.discuss(ask), let item = core.desk.current else {
            Issue.record("The desk refused the request.")
            return
        }
        for refused in [folder, inside] {
            let start = await core.desk.startDiscuss(prompt: "Look", folder: refused, item: item.id)
            expectEqual(start, .folderRefused, "\(refused)")
        }
        expectEqual(core.desk.current, item)

        hub.remove("ideas")
        await hub.waitForWrites()
        let start = await core.desk.startDiscuss(prompt: "Look", folder: folder, item: item.id)
        expectEqual(start, .started("row-new"))
    }

    // M7, R23: turning Developer mode off takes a dev module's approvals and every Load's off the
    // desk unanswered, which cancels the Load and leaves the switch off, and a dev module's
    // permission switched back on while it's off asks nothing. An installed module's approvals
    // stay (developerModeOffKeepsAnInstallApproval).
    @Test func developerModeOffCancelsDevApprovalsAndLoads() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let ideas = try rig.moduleFolder("ideas", asks: [.notify], code: "a()")
        #expect(try await rig.loadAllowing(ideas) == nil)
        core.setPermission(.notify, on: false, module: "ideas")
        let switched = core.setPermission(.notify, on: true, module: "ideas")
        #expect(await waitUntil { core.desk.current != nil })
        let plans = try rig.moduleFolder("plans", id: "plans", asks: [.readUsage], code: "b()")
        let load = Task { await hub.dev.load(folder: plans) }
        #expect(await waitUntil { core.desk.held == 2 })

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        #expect(core.desk.current == nil && core.desk.held == 0)
        await expectEqual(ended(load), .cancelled)
        await ended(switched)
        expectEqual(core.record("ideas").grants.removed, [.notify])

        let again = core.setPermission(.notify, on: true, module: "ideas")
        await ended(again)
        #expect(core.desk.current == nil)
        expectEqual(core.record("ideas").grants.removed, [.notify])
    }

    // F4: a Reload whose folder now holds another id forgets what was left for that id first,
    // so it asks as a Load would and the module starts with empty storage.
    @Test func aReloadToANewIDForgetsWhatWasLeftForIt() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let left = DevModule(
            manifest: ModuleManifest(
                id: "notes", name: "Notes", framework: 1,
                panels: [ModulePanel(id: "main", title: "Notes")],
                permissions: [PermissionRequest(permission: .notify, reason: "To try it.")]),
            folder: rig.folder.appending("gone"), sha256: "")
        core.allow(left.entry)
        let seed = core.router(for: left.entry, isOn: { true })
        let set = await seed.answer(
            name: "storage.set", args: .object(["key": .string("k"), "value": .number(1)]))
        expectEqual(set, .value(.null))
        await hub.waitForWrites()
        expectEqual(core.record("notes").grants.allowed, [.notify])

        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        try rig.writeManifest(id: "notes", asks: [.notify], in: folder)
        let reload = Task { await hub.dev.reload("ideas") }
        #expect(await waitUntil { core.desk.current != nil })
        expectEqual(approvalShown(core)?.kind, .load)
        expectEqual(approvalShown(core)?.new, [.notify])
        #expect(answer(core, true))
        #expect(await ended(reload) == nil)
        let module = try #require(hub.lists.modules.first)
        expectEqual(module.manifest.id, "notes")
        let router = core.router(for: module, isOn: { true })
        let get = await router.answer(name: "storage.get", args: .object(["key": .string("k")]))
        expectEqual(get, .value(.null))
    }

    // MARK: Residual fix

    // R3: Developer mode going off while a Load and a Reload still read their folders puts no
    // approval up after its clear. Both end cancelled, as the user denied nothing: the Load adds
    // nothing, and the Reload keeps the module as it was with nothing on its row.
    @Test func developerModeOffDuringAFolderReadAsksNothing() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let ideas = try rig.moduleFolder("ideas", asks: [.notify], code: "a()")
        #expect(try await rig.loadAllowing(ideas) == nil)
        try rig.writeManifest(id: "ideas", asks: [.notify, .readUsage], in: ideas)
        let plans = try rig.moduleFolder("plans", id: "plans", asks: [.readUsage], code: "b()")
        let gate = TestGate()
        defer { gate.openAll() }
        hub.dev.folderRead = { folder, limits, inventory in
            await gate.pass()
            return await DevFolder.read(folder, limits: limits, inventory: inventory)
        }
        let reload = Task { await hub.dev.reload("ideas") }
        let load = Task { await hub.dev.load(folder: plans) }
        #expect(await gate.waitUntilHolding(2))

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        gate.openAll()
        await expectEqual(ended(load), .cancelled)
        await expectEqual(ended(reload), .cancelled)
        #expect(core.desk.current == nil && core.desk.held == 0)
        #expect(hub.problem(of: "ideas") == nil)

        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        expectEqual(hub.lists.modules.map(\.manifest.id), ["ideas"])
        expectEqual(hub.lists.modules.first?.manifest.permissions.map(\.permission), [.notify])
        expectEqual(core.record("ideas").grants.allowed, [.notify])
        expectEqual(core.record("plans"), ModuleRecord())
    }

    // R5: Developer mode going off while a Reload's approval shows cancels it rather than
    // denying it, so the Reload ends cancelled, which Settings shows nothing for, the module
    // keeps its old version and its row shows no refusal, where the user's own Don't allow puts
    // one there (aReloadThatAsksForMoreNeedsAllow).
    @Test func aCancelledReloadSaysNothing() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let ideas = try rig.moduleFolder("ideas", asks: [.notify], code: "a()")
        #expect(try await rig.loadAllowing(ideas) == nil)
        try rig.writeManifest(id: "ideas", asks: [.notify, .readUsage], in: ideas)
        let reload = Task { await hub.dev.reload("ideas") }
        #expect(await waitUntil { core.desk.current != nil })
        expectEqual(approvalShown(core)?.kind, .reload)

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        await expectEqual(ended(reload), .cancelled)
        #expect(hub.problem(of: "ideas") == nil)
        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        expectEqual(hub.lists.modules.first?.manifest.permissions.map(\.permission), [.notify])
        expectEqual(core.record("ideas").grants.allowed, [.notify])
        #expect(hub.problem(of: "ideas") == nil)
    }

    // A Load of a module that asks for nothing, and a Reload whose new version asks for nothing
    // new, whose folder reads end after Developer mode went off, are cancelled like ones that
    // ask (R10), so nothing's added or replaced once Developer mode is back on.
    @Test func aLoadWhoseReadEndsAfterDeveloperModeOffAddsNothing() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let ideas = try rig.moduleFolder("ideas", asks: [.notify], code: "a()")
        #expect(try await rig.loadAllowing(ideas) == nil)
        try rig.writeManifest(id: "ideas", panels: twoPanels, asks: [.notify], in: ideas)
        let plans = try rig.moduleFolder("plans", id: "plans", code: "b()")
        let gate = TestGate()
        defer { gate.openAll() }
        hub.dev.folderRead = { folder, limits, inventory in
            await gate.pass()
            return await DevFolder.read(folder, limits: limits, inventory: inventory)
        }
        let reload = Task { await hub.dev.reload("ideas") }
        let load = Task { await hub.dev.load(folder: plans) }
        #expect(await gate.waitUntilHolding(2))

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        gate.openAll()
        await expectEqual(ended(load), .cancelled)
        await expectEqual(ended(reload), .cancelled)
        #expect(core.desk.current == nil)

        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        await hub.waitForWrites()
        expectEqual(hub.lists.modules.map(\.id), ["ideas"])
        expectEqual(hub.lists.modules.first?.manifest.panels.map(\.id), ["main"])
        #expect(hub.problem(of: "ideas") == nil)
        #expect(!rig.saved("plans"))
    }
}
