import BifrostFoundation
import BifrostLayout
import Foundation
import Observation

// What the hub needs from the app to run modules.
package struct ModuleHubConfig: Sendable {
    // The module host, or nil in a build that has none, where no module can run.
    package var hostPath: String?
    // Why there's no host, which a module's panel says in place of its own notices, or nil when
    // nobody gave a reason.
    package var hostProblem: String?
    // The support folder that holds Modules/dev-modules.json.
    package var storeFolder: URL
    package var limits: ModuleLimits
    // The locale and time zone each start hands its module.
    package var environment: @Sendable () -> HostEnvironment
    // Bifrost's health log, which hears of each host the watchdog stops.
    package var health: @Sendable (HealthEvent) -> Void
    // What this build implements, which every Load, Reload and start holds a module's requires to.
    // A test hands in a smaller one to play an older Bifrost.
    package var inventory: HostInventory
    // Hears of what dev-modules.json couldn't save.
    package var storeLog: any StoreLog

    package init(
        hostPath: String?, hostProblem: String? = nil, storeFolder: URL,
        limits: ModuleLimits = .standard,
        environment: @escaping @Sendable () -> HostEnvironment = { .current },
        health: @escaping @Sendable (HealthEvent) -> Void = { _ in },
        inventory: HostInventory = .current, storeLog: any StoreLog = SystemStoreLog()
    ) {
        self.hostPath = hostPath
        self.hostProblem = hostProblem
        self.storeFolder = storeFolder
        self.limits = limits
        self.environment = environment
        self.health = health
        self.inventory = inventory
        self.storeLog = storeLog
    }
}

// Runs the installed modules and the ones loaded from a folder in Developer mode, each in its own
// host while one of its panels is open. ModuleLists says which there are. Nothing starts unless
// Bifrost has a host, a dev module also needs Developer mode on, and every start checks again.
// Installed modules run whatever Developer mode is, as it's only for authors now (user decision,
// 2026-12-07). A module's code only ever reaches its sandboxed host, and the only way back in
// from a panel is the runtime's send.
//
// dev-modules.json and installed.json open in the background, so each list is empty until its
// file has, and any panel opened meanwhile starts its module then. A panel of an id on neither
// list shows no notice until both have opened, and a build with no host never opens either, so it
// never makes the Modules folder, and its list is empty from the start. Developer mode is unknown
// until the app first sets it, and no panel of an unlisted id shows a notice before that either,
// so a panel restored at launch doesn't say "isn't loaded" while the settings are still opening.
//
// Heimdall's core answers each run's calls and holds the approvals. A build with no host has no
// core and no installed modules. InstalledModules and DevModules each keep a list of their own and
// tell the hub what changed on it, and the hub starts, restarts or stops the module. A dev module
// with Use sample data on runs on its sample file's answers rather than the core's services, so
// nothing it gets can come from a real service.
@MainActor
@Observable
package final class ModuleHub {
    // Which modules exist, installed or loaded from a folder, the core's own lists when there's a
    // core.
    package let lists: ModuleLists
    // The modules loaded from a folder: their Load, Reload and watch.
    package let dev: DevModules
    let problems = ModuleProblems()
    private(set) var sessions: [String: ModuleSession] = [:]
    // False until installed.json has opened, and true from the start with no installed modules.
    private var installedOpen: Bool
    // Set by stopAll, as Bifrost quits, so nothing starts in the time it waits to end.
    private(set) var stopped = false
    // False while the main window doesn't show (setWindowShown), when no panel counts as shown.
    @ObservationIgnored private(set) var windowShown = true
    // The panel with the focus as the shell last said (panelFocused), and whether the main window
    // is key (windowKey), which it's taken to be until the shell says otherwise.
    @ObservationIgnored private(set) var focusedPanel: PanelID?
    @ObservationIgnored private(set) var windowIsKey = true

    let config: ModuleHubConfig
    package let core: HeimdallCore?
    // The installed modules, or nil in a build with no host.
    let installed: InstalledModules?
    let developerMode: @MainActor () -> Bool
    private let open: @MainActor (PanelID) -> Void
    let close: @MainActor (PanelID) -> Void
    let clock: any Clock<Duration>
    let timeline: Timeline
    let frames: FrameClock
    let log: @Sendable (String) -> Void
    @ObservationIgnored private var following: [Task<Void, Never>] = []
    // Reads an installed module's code for a start, once its requires has passed. A test can count
    // it, to show that a start this build can't run never reads module.js. A dev module's start
    // reads its folder through DevFolder.start.
    @ObservationIgnored var codeRead:
        @Sendable (ModuleEntry, ModuleLimits) async -> Result<ModuleCode, LoadRefusal> = {
            await ModuleFolder.code(of: $0, limits: $1)
        }

    // open and close open or close a panel in the layout, and the canvas then makes or releases
    // its body. The clock drives every runtime's watchdog, the time since a Resume and the wait
    // before a dev module reloads after a change. core, installed and watcher are nil in a build
    // with no host, and the hub hears each change to either list from the half that keeps it.
    package init(
        config: ModuleHubConfig, developerMode: @escaping @MainActor () -> Bool,
        open: @escaping @MainActor (PanelID) -> Void,
        close: @escaping @MainActor (PanelID) -> Void, clock: any Clock<Duration>,
        ticker: any FrameTicker, log: @escaping @Sendable (String) -> Void,
        core: HeimdallCore? = nil, installed: InstalledModules? = nil,
        watcher: (any FolderWatching)? = nil
    ) {
        self.config = config
        self.core = core
        self.developerMode = developerMode
        self.open = open
        self.close = close
        self.clock = clock
        self.log = log
        timeline = Timeline(clock)
        frames = FrameClock(ticker: ticker)
        lists = core?.lists ?? ModuleLists(support: config.storeFolder)
        dev = DevModules(
            config: config, core: core, lists: lists, problems: problems, watcher: watcher,
            clock: clock, log: log)
        guard config.hostPath != nil else {
            self.installed = nil
            installedOpen = true
            return
        }
        self.installed = installed
        installedOpen = installed == nil
        dev.changed = { [weak self] in self?.devChanged($0) }
        following = followEnvironment()
        core?.slackService.onUpdate = { [weak self] in self?.slackUpdated($0) }
        core?.slackService.onConnection = { [weak self] in self?.slackConnection($0) }
        core?.onChannelsChanged = { [weak self] id, channels in
            self?.tellSlack(id, channels, chosen: true)
        }
        core?.onClearing = { [weak self] in self?.endForClear($0) ?? false }
        core?.onCleared = { [weak self] id, ran in self?.startAfterClear(id, ran: ran) }
        guard let installed else { return }
        installed.changed = { [weak self] in self?.installedChanged($0) }
        Task { [weak self] in
            await installed.waitForOpen()
            self?.installedOpened()
        }
    }

    package var isAvailable: Bool { config.hostPath != nil }

    var limits: ModuleLimits { config.limits }

    // The caps on a module's calls, the core's, which a sample mode run keeps as well.
    var callLimits: CallLimits { core?.limits ?? .standard }

    // MARK: The list

    // Why the module's folder couldn't be read: the last time a start or a Reload tried, or
    // folderGone when checkFolders found the folder has gone.
    package func problem(of id: String) -> LoadRefusal? {
        problems[id]
    }

    // The same as the module's row says it, which depends on whether a build is still running.
    package func problemText(of id: String) -> String? {
        let session = sessions[id]
        // The run isn't observed, but its notice is, and that changes as a run ends.
        _ = session?.notice
        return problems[id]?.rowText(running: session?.run != nil)
    }

    // Waits until dev-modules.json and installed.json hold the newest lists, a removed module's
    // data and version folders have gone and Heimdall's records and each module's storage are on
    // disk, so a quit right after a Remove, a Load or a storage set keeps them.
    package func waitForWrites() async {
        await dev.waitForWrites()
        await installed?.waitForWrites()
        await core?.waitForWrites()
    }

    // Waits until dev-modules.json, installed.json and Heimdall's store have opened, which makes
    // the Modules folder. A build with no host opens none of them, so it returns at once.
    package func waitForOpen() async {
        await dev.waitForOpen()
        await openedInstalled()
        await core?.waitForOpen()
    }

    // The Reload on an installed module's notice: the run ends and the module starts afresh from
    // its files, which the start checks against its record again. A dev module's Reload reads its
    // folder again instead (DevModules.reload).
    package func restart(_ id: String) {
        guard let module = entry(id), !module.isDev, let session = sessions[id] else { return }
        end(session)
        start(session)
    }

    // The user's Clear data in Heimdall's panel is about to clear the module's storage, so a run
    // that's going, or still starting, ends now, the first half of a Reload's restart: from this
    // turn its calls are off and it can't write back what it holds in memory. True when one was.
    func endForClear(_ id: String) -> Bool {
        guard let session = sessions[id], session.run != nil else { return false }
        end(session)
        return true
    }

    // The data has gone, so a module whose run ended for the clear starts again, the second half
    // of the restart, as long as a panel of it is still open and nothing has started it since.
    func startAfterClear(_ id: String, ran: Bool) {
        guard ran, let session = sessions[id] else { return }
        startIfIdle(session)
    }

    // Takes the module off its list, stops it, closes its panels and forgets everything Bifrost
    // kept for it: its grants, settings, storage and jobs, so loading or installing the id again
    // asks again. An installed module's record and version folders go as well, and
    // InstalledModules does its forget once installed.json no longer names it, so it's forgotten
    // once. Its Remove does nothing while a new record of the module is still saving, and then
    // nothing closes here either. Either kind's problem goes with it, so the row of a module
    // installed again doesn't still say its files changed.
    package func remove(_ id: String) {
        if let installed,
            lists.installedEntry(id) != nil || lists.heldInstalled.contains(where: { $0.id == id })
        {
            guard installed.remove(id) else { return }
            problems.set(id, nil)
            if let session = sessions[id] { closeAll(session) }
            return
        }
        dev.remove(id)
    }

    // Opens every panel the module's manifest names.
    package func openPanels(of id: String) {
        guard let module = entry(id) else { return }
        for panel in module.manifest.panels { self.open(.module(id: id, panel: panel.id)) }
    }

    // Turning Developer mode off stops every dev module, ends its jobs, takes its approvals and
    // every Load's off Heimdall's panel unanswered, which cancels a Load or a Reload, takes its
    // Discuss request off it and closes its panels and those of ids on neither list, but keeps
    // the list, so the modules come back when it's turned on again (user decision, 2026-11-30).
    // Installed modules run on, and an install's or an update's approval stays (user decision,
    // 2026-12-07). The first call, as the settings open, only says what it is, so a panel
    // restored while it's off stays open and says the module isn't loaded.
    package func setDeveloperMode(_ on: Bool) {
        let was = lists.developerOn
        guard on != was else { return }
        dev.setDeveloperMode(on)
        let all = sessions.values.sorted { $0.id < $1.id }
        if on {
            for session in all { startIfIdle(session) }
            Task { await dev.checkFolders() }
        } else if was == true {
            // An installed module this Bifrost can't run isn't on the list and still keeps its
            // panels.
            let held = Set(lists.heldInstalled.map(\.id))
            for session in all where entry(session.id) == nil && !held.contains(session.id) {
                closeAll(session)
            }
            core?.desk.clear(modules: Set(lists.devStore?.modules.map(\.manifest.id) ?? []))
            dev.forgetBuilds()
        }
    }

    // Kills every host and ends every module job at once, with nothing to wait for, so quitting
    // Bifrost never leaves one running. Starts that haven't spawned yet are dropped, and nothing
    // starts after it, as it's only for quitting.
    package func stopAll() {
        core?.stopAll()
        stopped = true
        for task in following { task.cancel() }
        for session in sessions.values { halt(session) }
        dev.stopAll()
    }

    // MARK: Heimdall

    // The title bar's Refresh: the module hears the refresh signal while it runs, and its jobs
    // that wait for Refresh can start.
    package func refresh(_ id: String) {
        if let session = sessions[id], session.notice == nil, let runtime = session.runtime {
            _ = runtime.send(.refresh)
        }
        core?.jobsService.refresh(id)
    }

    // Slack's messages in these channels have changed, or a read a module was answered pending for
    // has ended. Each running module that holds slack-read hears an update with the channels it
    // reads among them, and one that reads none of them hears nothing.
    package func slackUpdated(_ channels: [String]) {
        guard let core else { return }
        for id in slackReaders {
            let changed = core.channels(of: id).filter { channels.contains($0) }
            if !changed.isEmpty { tellSlack(id, changed) }
        }
    }

    // Slack has connected to the workspace, or gone from it. Each running module that holds
    // slack-read hears so, with the channels it has in this one. A module with none there, or none
    // anywhere, hears it with none named, as its calls get another answer now, and never the ids of
    // a workspace that isn't the one that came or went.
    package func slackConnection(_ workspace: String?) {
        guard let core else { return }
        for id in slackReaders {
            tellSlack(id, core.record(id).channels(in: workspace), connection: true)
        }
    }

    // The modules with a session that hold slack-read, in order. A module in sample mode reads only
    // its file, so it isn't one.
    private var slackReaders: [String] {
        sessions.keys.sorted().filter { id in
            guard let core, let module = entry(id), !module.sampleData else { return false }
            return core.record(id).grants.has(.slackRead, in: module.manifest)
        }
    }

    // Sends the module an update naming the channels, {"slack": [ids]}, while it runs with no
    // notice and isn't in sample mode, with "connection": true when Slack has connected or gone
    // and "chosen": true when the user has changed its channels or slack-read, as either changes
    // what it can read, so the framework's hooks ask again even after a read that failed. One
    // that a full outbox turns away isn't sent again. The framework asks again by itself while a
    // page is pending, and anything else its hooks hold stays until they next ask, at a Refresh, a
    // reload or the next change. What the module may read has changed by then all the same.
    private func tellSlack(
        _ id: String, _ channels: [String], connection: Bool = false, chosen: Bool = false
    ) {
        guard let session = sessions[id], session.notice == nil,
            let runtime = session.runtime, entry(id)?.sampleData == false
        else { return }
        _ = runtime.send(.update(slack: channels, connection: connection, chosen: chosen))
    }

    // The module's jobs that wait for Refresh, which the title bar shows.
    package func waiting(_ id: String) -> Int {
        core?.jobsService.waiting(id) ?? 0
    }

    // The badge of a listed module.
    package func tier(of id: String) -> ModuleTier? {
        entry(id)?.manifest.tier
    }

    // The version an installed module's waiting update offers, which puts Update in its title
    // bar, or nil while none waits. A version that asks for permissions the user hasn't allowed
    // still waits after Not now, so Update stays until they review it, and so does one whose
    // update failed for a reason that says nothing against it, or that a running check hasn't
    // answered for yet. It reads the observed list and update states, so a title bar follows
    // each check.
    package func updateAvailable(_ id: String) -> String? {
        guard let installed, lists.installedEntry(id) != nil else { return nil }
        return installed.updates[id]?.offeredVersion
    }

    // A press of Update in the title bar runs the update as Settings' Update to… does, so
    // Heimdall's panel shows the new version and what's new before anything changes.
    package func reviewUpdate(_ id: String) {
        guard let installed, updateAvailable(id) != nil else { return }
        Task { _ = await installed.update(id) }
    }

    // True while a press of the module's DiscussButton can open anything: the module is listed,
    // isn't in sample mode and runs with no notice, and the user hasn't removed its discuss grant.
    // A press in sample mode would start a real session, and nothing in sample mode reaches
    // anything real. The panel draws the button off otherwise, and redraws it when any of these
    // change.
    package func canDiscuss(_ id: String) -> Bool {
        guard let core, let module = entry(id), !module.sampleData, canStart(module),
            let session = sessions[id], session.notice == nil, session.runtime != nil
        else { return false }
        return core.record(id).grants.has(.discuss, in: module.manifest)
    }

    // A press of the module's DiscussButton. It goes straight to Heimdall and never through the
    // module, and the discuss service reads the grant again in the same turn as it hands the
    // request to the desk, which refuses it while anything else shows.
    package func discuss(_ request: DiscussRequest, from id: String) {
        guard canDiscuss(id), let module = entry(id) else { return }
        core?.discussService.fromButton(request, module: module)
    }

    // True while a press of the module's SourceLink to the target can do anything: the module is
    // listed and runs with no notice, and Heimdall's links service would open the target or ask
    // about it now. The panel draws the link off otherwise, and redraws it when any of these
    // change. Sample mode has no grants, so a link there follows the manifest as the sample's
    // calls do: a web link needs open-links, and a Slack message slack-read and a channel the
    // sample file lists, so an author sees each link on or off as a real run would draw it.
    package func canOpenLink(_ target: SourceLinkTarget, from id: String) -> Bool {
        guard let core, let module = entry(id), canStart(module), let session = sessions[id],
            session.notice == nil, session.runtime != nil
        else { return false }
        guard module.sampleData else { return core.linksService.canOpen(target, module: module) }
        let asks = { (permission: ModulePermission) in
            module.manifest.permissions.contains { $0.permission == permission }
        }
        switch target {
        case .web: return asks(.openLinks)
        case .slack(let channel, _, _):
            return asks(.slackRead) && session.sampleChannels.contains(channel)
        }
    }

    // A press of the module's SourceLink. It goes straight to Heimdall and never through the
    // module, as a DiscussButton's does, and Heimdall's links service reads the grants again in the
    // same turn as it opens the link, asks or refuses it. In sample mode nothing real opens, so the
    // press only writes its line in the Event log, with slack.com for a Slack message.
    package func openLink(_ target: SourceLinkTarget, from id: String) {
        guard canOpenLink(target, from: id), let module = entry(id) else { return }
        guard module.sampleData else {
            core?.linksService.open(target, module: module)
            return
        }
        let host: String? =
            switch target {
            case .web(let url): LinkRule.host(of: url)
            case .slack: Self.slackHost
            }
        if let host { log("\(id): Sample data: a link to \(host).") }
    }

    // The host a sample mode press of a Slack message names, as it has no workspace.
    static let slackHost = "slack.com"

    // MARK: The panels

    // A body of the panel exists now. The module starts with its first panel, and a module that
    // runs already hears the new list of its open panels.
    package func panelOpened(_ panel: PanelID) {
        guard case .module(let id, _) = panel else { return }
        let session = sessions[id] ?? makeSession(id)
        if session.open.insert(panel).inserted { tellPanels(session) }
        startIfIdle(session)
    }

    // The panel's body is gone. The module stops with its last panel, and hears the smaller list
    // while it has others. A closed panel can't have the focus, so a panel that opens again and
    // takes it tells the module again.
    package func panelClosed(_ panel: PanelID) {
        if focusedPanel == panel {
            forgetFocus()
            focusedPanel = nil
        }
        guard case .module(let id, _) = panel, let session = sessions[id],
            session.open.remove(panel) != nil
        else { return }
        session.shown.remove(panel)
        if session.open.isEmpty {
            end(session)
            sessions[id] = nil
        } else {
            tellPanels(session)
            updateScreen(session)
        }
    }

    // The focused frame or tab changed, to the panel or to nil for none. A module hears focus
    // with the panel's id when one of its panels gets it, the same panel again says nothing, and
    // nothing goes while the window isn't key, as windowKey sends it once the window is.
    package func panelFocused(_ panel: PanelID?) {
        guard panel != focusedPanel else { return }
        forgetFocus()
        focusedPanel = panel
        if windowIsKey { tellFocus() }
    }

    // The main window became key or stopped being key. Becoming key with a module panel focused
    // tells that module again, as the user has come back to it.
    package func windowKey(_ key: Bool) {
        guard key != windowIsKey else { return }
        windowIsKey = key
        if key { tellFocus() }
    }

    // Takes back a focus the module of the focused panel hasn't heard yet, as the focus is
    // about to change or go.
    private func forgetFocus() {
        guard case .module(let id, _) = focusedPanel else { return }
        sessions[id]?.runtime?.clearFocus()
    }

    // Sends focus to the module of the focused panel, only while it runs with no notice.
    private func tellFocus() {
        guard case .module(let id, _) = focusedPanel, let session = sessions[id],
            session.notice == nil, let runtime = session.runtime, let module = entry(id),
            let name = focusedName(of: session, in: module.manifest)
        else { return }
        _ = runtime.focus(name)
    }

    // The name of the focused panel when it's one of the module's open panels that its manifest
    // names, the same as its panels list, and the window is key. A run that starts gets it
    // straight after its panels list, so it hears the focus from the start.
    func focusedName(of session: ModuleSession, in manifest: ModuleManifest) -> String? {
        guard windowIsKey, case .module(let id, let name) = focusedPanel, id == session.id,
            openPanelIDs(of: session, in: manifest).contains(name)
        else { return nil }
        return name
    }

    // Hands the module's runtime the new list of its open panels. A runtime that's ended keeps
    // it unsent, and a start that hasn't made its runtime yet reads the list as it makes it.
    private func tellPanels(_ session: ModuleSession) {
        guard let runtime = session.runtime, let module = entry(session.id) else { return }
        runtime.setPanels(openPanelIDs(of: session, in: module.manifest))
    }

    // The ids of the module's open panels that its manifest names, in the manifest's order, as
    // the panels signal gives them. A minimised panel still has its body, so it counts.
    func openPanelIDs(of session: ModuleSession, in manifest: ModuleManifest) -> [String] {
        manifest.panels.map(\.id).filter {
            session.open.contains(.module(id: session.id, panel: $0))
        }
    }

    // The panel's body joined a window and shows, or it left the window or a minimised frame hid
    // it. While no panel of a module shows, the module sends nothing to the screen, and the next
    // panel that shows draws it from the shadow tree.
    package func panelShown(_ panel: PanelID, _ shown: Bool) {
        guard case .module(let id, _) = panel, let session = sessions[id],
            session.open.contains(panel)
        else { return }
        if shown {
            session.shown.insert(panel)
        } else {
            session.shown.remove(panel)
        }
        updateScreen(session)
    }

    // The main window was closed, minimised or hidden with the app, or came back. While it's away
    // no module panel counts as shown, so every module stops sending its screen to a window that
    // isn't drawing, and each one draws again from a snapshot when the window's back. A window
    // that's only covered still counts, as an app switch would otherwise redraw every panel, and
    // the relay's bound keeps its backlog small if it doesn't draw meanwhile.
    package func setWindowShown(_ shown: Bool) {
        guard shown != windowShown else { return }
        windowShown = shown
        for session in sessions.values { updateScreen(session) }
    }

    // What the module's panels say across the top, or nil while it runs as it should. A panel of
    // an id on neither list says so once both lists have opened and Developer mode is known, as
    // until then either could still bring the module. Without a host neither can, so the reason
    // there isn't one shows straight away.
    package func notice(of id: String) -> ModuleNotice? {
        if entry(id) != nil { return sessions[id]?.notice }
        if !isAvailable, let reason = config.hostProblem { return .noHost(reason) }
        guard dev.isOpen, installedOpen, lists.developerOn != nil else { return nil }
        let held = lists.heldInstalled + lists.heldDev
        if case .incompatible(let incompatibility)? = held.first(where: { $0.id == id })?.why {
            return .needsNewerBifrost(incompatibility)
        }
        return .notLoaded
    }

    // How many of the module's panels are open, minimised ones included.
    func openCount(of id: String) -> Int { sessions[id]?.open.count ?? 0 }

    // The tree the module's panels draw, while one of them is open.
    package func mirror(of id: String) -> MirrorTree? {
        sessions[id]?.mirror
    }

    // Starts a fresh host for a paused module, and notes the time for the "again soon" rule.
    package func resume(_ id: String) {
        guard let session = sessions[id], session.notice?.action == .resume, session.run == nil
        else { return }
        session.lastResume = timeline.now()
        start(session)
    }

    // Hands a panel's event to the module, only while it runs with no notice. False when it
    // didn't go.
    @discardableResult
    func send(_ event: ModuleEvent, to id: String) -> Bool {
        guard let session = sessions[id], session.notice == nil, let runtime = session.runtime
        else { return false }
        return runtime.send(event)
    }

    // A press of a notice's button. Reload reads a dev module's folder again and starts an
    // installed module afresh from its files.
    func act(_ action: NoticeAction, on id: String) {
        switch action {
        case .resume:
            resume(id)
        case .reload:
            if entry(id)?.isDev == false {
                restart(id)
            } else {
                Task { _ = await dev.reload(id) }
            }
        }
    }

    // MARK: The lists

    // The listed module with the id, or nil.
    package func entry(_ id: String) -> ModuleEntry? {
        lists.entry(id)
    }

    private func makeSession(_ id: String) -> ModuleSession {
        let session = ModuleSession(id: id)
        sessions[id] = session
        return session
    }

    // What a Load, a Reload, a Remove or the sample data switch did to the dev list. A panel that
    // waited for its module starts it, a new build or mode starts afresh, and a Remove closes the
    // module's panels. A refused Reload shows in the panels of a module that isn't running, while
    // one that runs keeps running and Settings shows the problem.
    private func devChanged(_ change: DevModuleChange) {
        switch change {
        case .opened:
            for session in sessions.values.sorted(by: { $0.id < $1.id }) { startIfIdle(session) }
        case .added(let id):
            if let session = sessions[id] { startIfIdle(session) }
        case .replaced(let id):
            if let session = sessions[id], let module = entry(id) {
                startAgain(session, as: module)
            }
        case .whole(let id):
            guard let session = sessions[id], session.run == nil, session.runtime == nil,
                let module = entry(id)
            else { return }
            startAgain(session, as: module)
        case .refused(let id, let refusal):
            guard let session = sessions[id], session.run == nil, !session.open.isEmpty else {
                return
            }
            session.notice = .of(refusal)
        case .removed(let id):
            if let session = sessions[id] { closeAll(session) }
        }
    }

    // installed.json has opened, so any panel that waited for its installed module starts it.
    private func installedOpened() {
        guard !installedOpen else { return }
        installedOpen = true
        for session in sessions.values.sorted(by: { $0.id < $1.id }) { startIfIdle(session) }
    }

    // Returns once installed.json has opened, so the ids it holds are known. A build with no
    // installed modules returns at once.
    private func openedInstalled() async {
        guard let installed else { return }
        await installed.waitForOpen()
        installedOpened()
    }

    // An install, an update, a going back or a Remove has saved. A new module starts in a panel
    // that waited for it, and a new version starts afresh and closes the panels its manifest no
    // longer names. A Remove's panels closed with the hub's remove, so only a run that's still
    // there, from a Remove that didn't come through it, ends with its panels here. Every change
    // clears the module's problem, as the files it was about are new or gone, and a start of the
    // new ones sets it again if they're wrong too.
    private func installedChanged(_ change: InstalledChange) {
        switch change {
        case .added(let id):
            problems.set(id, nil)
            if let session = sessions[id] { startIfIdle(session) }
        case .replaced(let id):
            problems.set(id, nil)
            guard let session = sessions[id], let module = entry(id) else { return }
            startAgain(session, as: module)
        case .removed(let id):
            problems.set(id, nil)
            guard let session = sessions[id], session.run != nil || session.runtime != nil,
                entry(id) == nil
            else { return }
            closeAll(session)
        }
    }
}
