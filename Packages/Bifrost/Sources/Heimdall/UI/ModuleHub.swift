import BifrostFoundation
import BifrostLayout
import Foundation
import Observation

// What the hub needs from the app to run modules.
package struct ModuleHubConfig: Sendable {
    // The module host, or nil in a build that has none, where no module can run.
    package var hostPath: String?
    // The support folder that holds Modules/dev-modules.json.
    package var storeFolder: URL
    package var limits: ModuleLimits
    // The locale and time zone each start hands its module.
    package var environment: @Sendable () -> HostEnvironment

    package init(
        hostPath: String?, storeFolder: URL, limits: ModuleLimits = .standard,
        environment: @escaping @Sendable () -> HostEnvironment = { .current }
    ) {
        self.hostPath = hostPath
        self.storeFolder = storeFolder
        self.limits = limits
        self.environment = environment
    }
}

// One module while any of its panels is open, minimised ones included: its mirror, its run and
// its notice. Each start makes a new runtime with a new relay, and the ticket goes up on every
// start and stop, so a run that a newer one has replaced can't touch the session when it ends.
@MainActor
@Observable
final class ModuleSession {
    let id: String
    let mirror = MirrorTree()
    var notice: ModuleNotice?
    @ObservationIgnored var open: Set<PanelID> = []
    @ObservationIgnored var shown: Set<PanelID> = []
    // The latest run's runtime. It stays after the run ends, as its shadow tree still holds the
    // last good screen, which a panel that shows again draws from.
    @ObservationIgnored var runtime: ModuleRuntime?
    // The start, from the code read to the end of the run, while it's going on.
    @ObservationIgnored var run: Task<Void, Never>?
    @ObservationIgnored var ticket = 0
    // The frame clock's token for the latest run's relay.
    @ObservationIgnored var token: Int?
    // True when the latest runtime sends batches to the screen, or will once its attach lands.
    // Attaches and detaches go to the runtime one after another, in the order they're asked for.
    @ObservationIgnored var attached = false
    @ObservationIgnored var screen: Task<Void, Never>?
    // When Resume was last pressed, and when the latest run's screen last fell behind, on the
    // hub's clock.
    @ObservationIgnored var lastResume: Duration?
    @ObservationIgnored var lastOverflow: Duration?

    init(id: String) {
        self.id = id
    }
}

// Runs the modules loaded from a folder in Developer mode, each in its own host while one of its
// panels is open, and holds the list of those modules. Nothing starts unless Developer mode is on
// and Bifrost has a host, and every start checks both again. A module's code only ever reaches
// its sandboxed host, and the only way back in from a panel is the runtime's send.
//
// dev-modules.json opens in the background, so the list is empty and the panels show no notice
// until it has, and any panel opened meanwhile starts its module then. A build with no host never
// opens it, so it never makes the Modules folder, and its list is empty from the start. Developer
// mode is unknown until the app first sets it, and no panel shows a notice before that, so a panel
// restored at launch doesn't say "isn't loaded" while the settings are still opening.
//
// Heimdall's core answers each run's calls and holds the approvals, so a Load or a Reload that
// asks for permissions waits for the user's Allow. A build with no host has no core.
@MainActor
@Observable
package final class ModuleHub {
    // The modules in Settings > Modules: the loaded ones while Developer mode is on and Bifrost
    // has a host, and none otherwise, though the store keeps them all.
    package private(set) var devModules: [DevModule] = []
    private var problems: [String: LoadRefusal] = [:]
    private(set) var sessions: [String: ModuleSession] = [:]
    private var storeOpen = false
    // Developer mode as setDeveloperMode last had it, or nil before its first call.
    private var developerOn: Bool? = nil
    // Set by stopAll, as Bifrost quits, so nothing starts in the time it waits to end.
    private var stopped = false
    // False while the main window doesn't show (setWindowShown), when no panel counts as shown.
    @ObservationIgnored private var windowShown = true

    private let config: ModuleHubConfig
    package let core: HeimdallCore?
    private let developerMode: @MainActor () -> Bool
    private let open: @MainActor (PanelID) -> Void
    private let close: @MainActor (PanelID) -> Void
    private let clock: any Clock<Duration>
    private let timeline: Timeline
    private let frames: FrameClock
    private let log: @Sendable (String) -> Void
    // The open of dev-modules.json, or nil in a build with no host.
    private let opening: Task<DevModuleStore, Never>?
    @ObservationIgnored private var store: DevModuleStore?
    // How many times each module's problem has been written, so a folder check that a newer
    // answer overtook while it looked leaves that answer alone.
    @ObservationIgnored private var problemWrites: [String: Int] = [:]
    // The save of the newest list, and the newest Remove's forget, which waitForWrites waits for.
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    @ObservationIgnored private var lastForget: Task<Void, Never>?
    // Finds the folders that have gone. A test can hold it, to order a check against a Reload.
    @ObservationIgnored var folderCheck: @Sendable ([String]) async -> Set<String> = {
        await DevFolder.gone($0)
    }
    // Reads a module's folder for a Load or a Reload. A test can hold it, to turn Developer mode
    // off while the read runs.
    @ObservationIgnored var folderRead:
        @Sendable (URL, ModuleLimits) async -> Result<DevModule, LoadRefusal> = {
            await DevFolder.load($0, limits: $1)
        }

    // open and close open or close a panel in the layout, and the canvas then makes or releases
    // its body. The clock drives every runtime's watchdog and the time since a Resume. core is
    // nil in a build with no host.
    package init(
        config: ModuleHubConfig, developerMode: @escaping @MainActor () -> Bool,
        open: @escaping @MainActor (PanelID) -> Void,
        close: @escaping @MainActor (PanelID) -> Void, clock: any Clock<Duration>,
        ticker: any FrameTicker, log: @escaping @Sendable (String) -> Void,
        core: HeimdallCore? = nil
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
        guard config.hostPath != nil else {
            opening = nil
            storeOpen = true
            return
        }
        let folder = config.storeFolder
        let opening = Task { await DevModuleStore.open(folder: folder) }
        self.opening = opening
        core?.listed = { [weak self] in self?.listed($0) }
        core?.listedFolders = { [weak self] in self?.store?.modules.map(\.folder) ?? [] }
        core?.canAsk = { [weak self] in self?.developerOn == true }
        Task { [weak self] in
            let store = await opening.value
            self?.opened(store)
        }
    }

    package var isAvailable: Bool { config.hostPath != nil }

    var limits: ModuleLimits { config.limits }

    // MARK: The list

    // Why the module's folder couldn't be read: the last time a start or a Reload tried, or
    // folderGone when checkFolders found the folder has gone.
    package func problem(of id: String) -> LoadRefusal? {
        problems[id]
    }

    // Looks for each listed module's folder off the main actor, so a row says its folder has gone
    // without a start trying, and stops saying it once the folder's back. The hub runs it when the
    // list opens and when Developer mode comes on, and Settings runs it when Modules shows.
    package func checkFolders() async {
        let modules = devModules
        guard !modules.isEmpty else { return }
        let marks = Dictionary(
            modules.map { ($0.manifest.id, problemWrites[$0.manifest.id, default: 0]) },
            uniquingKeysWith: { first, _ in first })
        let gone = await folderCheck(modules.map(\.folder))
        for module in modules {
            let id = module.manifest.id
            // A module that left the list or came from another folder meanwhile is skipped, and
            // so is one whose problem a start or a Reload wrote while the check looked.
            guard listed(id)?.folder == module.folder,
                problemWrites[id, default: 0] == marks[id]
            else { continue }
            if gone.contains(module.folder) {
                setProblem(id, .folderGone)
            } else if problems[id] == .folderGone {
                setProblem(id, nil)
            }
        }
    }

    // Waits until dev-modules.json holds the newest list, a removed module's data has gone and
    // Heimdall's records and each module's storage are on disk, so a quit right after a Remove,
    // a Load or a storage set keeps them.
    package func waitForWrites() async {
        await lastSave?.value
        await lastForget?.value
        await core?.waitForWrites()
    }

    // Waits until dev-modules.json and Heimdall's store have opened, which makes the Modules
    // folder. A build with no host opens neither, so it returns at once.
    package func waitForOpen() async {
        _ = await openedStore()
        await core?.waitForOpen()
    }

    // Reads a module from the folder and adds it to the list once the user allows what it asks
    // for, if it asks for anything. A panel of it that's already open starts it. A build with no
    // host has no list, and Settings never offers Load there, so the refusal is only a guard.
    package func load(folder: URL) async -> LoadRefusal? {
        guard let store = await openedStore() else { return .unreadable }
        let module: DevModule
        switch await folderRead(folder, config.limits) {
        case .failure(let refusal): return refusal
        case .success(let read): module = read
        }
        // The list can change while the folder is read and while the user answers, so the id is
        // checked before the approval and again after it, and nothing's granted until then. A
        // Load is always for an id that isn't listed, so anything Bifrost still keeps for it is
        // left over, from a Remove that didn't finish or a list that lost the entry, and it's
        // forgotten before the question, so the module asks again and starts empty.
        let id = module.manifest.id
        guard !store.modules.contains(where: { $0.manifest.id == id }) else {
            return .duplicate(id)
        }
        if let core {
            await core.forget(id)
            let outcome = await core.ask(module, kind: .load)
            guard !store.modules.contains(where: { $0.manifest.id == id }) else {
                return .duplicate(id)
            }
            guard outcome == .allowed else { return .notAllowed }
            core.allow(module.manifest)
        }
        save(store.modules + [module], in: store)
        setProblem(id, nil)
        refreshList()
        if let session = sessions[id] { startIfIdle(session) }
        return nil
    }

    // Reads the module's folder again, records the new code's hash, and starts the module afresh
    // if a panel of it is open. A version that asks for permissions the user hasn't answered
    // waits for their Allow. A refusal keeps the module as it was, and a module that isn't
    // running shows it in its panels. A folder that now holds another module takes its place in
    // the list, the old module's panels close and Bifrost forgets the old id, as Remove would.
    //
    // A module that isn't in the list has no folder to read, so it's refused as one whose folder
    // has gone. The list can change while the folder is read and while the user answers, so the
    // entry has to be the same id from the same folder afterwards. If it was removed meanwhile
    // that's the same refusal, and if another folder with the id was loaded meanwhile, it's a
    // duplicate and the new entry stays. A build with no host has no list, so nothing there can
    // be reloaded.
    package func reload(_ id: String) async -> LoadRefusal? {
        guard let store = await openedStore() else { return .folderGone }
        guard let old = store.modules.first(where: { $0.manifest.id == id }) else {
            return .folderGone
        }
        let result = await folderRead(
            URL(filePath: old.folder, directoryHint: .isDirectory), config.limits)
        if case .failure(let refusal) = place(of: old, in: store) { return refusal }
        let module: DevModule
        switch result {
        case .failure(let refusal):
            refused(id, refusal)
            return refusal
        case .success(let read):
            module = read
        }
        let newID = module.manifest.id
        if let refusal = takenElsewhere(newID, replacing: id, in: store) { return refusal }
        if let core {
            // A folder that now holds another id is a new module, so like a Load it starts from
            // nothing and its approval reads as a Load's.
            if newID != id { await core.forget(newID) }
            let outcome = await core.ask(module, kind: newID == id ? .reload : .load)
            if case .failure(let refusal) = place(of: old, in: store) { return refusal }
            if let refusal = takenElsewhere(newID, replacing: id, in: store) { return refusal }
            switch outcome {
            case .allowed:
                core.allow(module.manifest)
            case .denied:
                setProblem(id, .moreNotAllowed)
                return .moreNotAllowed
            case .cancelled:
                // Bifrost took the approval away, as Developer mode going off does, which isn't
                // the user denying anything, so the module keeps its old version and its row
                // says nothing about it.
                return .moreNotAllowed
            }
        }
        guard case .success(let index) = place(of: old, in: store) else { return .folderGone }
        var modules = store.modules
        modules[index] = module
        save(modules, in: store)
        setProblem(id, nil)
        refreshList()
        if newID != id {
            if let session = sessions[id] { closeAll(session) }
            forgetLater(id)
            if let session = sessions[newID] { startIfIdle(session) }
        } else if let session = sessions[id] {
            // A panel the manifest no longer names has nothing to draw, so it closes.
            let names = Set(module.manifest.panels.map(\.id))
            let dropped = session.open.filter { panel in
                guard case .module(_, let name) = panel else { return true }
                return !names.contains(name)
            }
            end(session)
            for panel in dropped.sorted() { self.close(panel) }
            start(session)
        }
        return nil
    }

    // Takes the module off the list, stops it, closes its panels and forgets everything Bifrost
    // kept for it: its grants, settings, storage and jobs, so loading the id again asks again.
    package func remove(_ id: String) {
        guard let store, store.modules.contains(where: { $0.manifest.id == id }) else { return }
        save(store.modules.filter { $0.manifest.id != id }, in: store)
        setProblem(id, nil)
        refreshList()
        if let session = sessions[id] { closeAll(session) }
        forgetLater(id)
    }

    // Opens every panel the module's manifest names.
    package func openPanels(of id: String) {
        guard let module = listed(id) else { return }
        for panel in module.manifest.panels { self.open(.module(id: id, panel: panel.id)) }
    }

    // Turning Developer mode off stops every module, ends its jobs, answers every approval in
    // Heimdall's panel No, a Load's included, takes any Discuss request off it and closes the
    // modules' panels, but keeps the list, so the modules come back when it's turned on again
    // (user decision, 2026-11-30). The first call, as the settings open, only says what it is,
    // so a panel restored while it's off stays open and says the module isn't loaded.
    package func setDeveloperMode(_ on: Bool) {
        let was = developerOn
        guard on != was else { return }
        developerOn = on
        refreshList()
        let all = sessions.values.sorted { $0.id < $1.id }
        if on {
            for session in all { startIfIdle(session) }
            Task { await checkFolders() }
        } else if was == true {
            for session in all { closeAll(session) }
            core?.desk.clear()
        }
    }

    // Kills every host and ends every module job at once, with nothing to wait for, so quitting
    // Bifrost never leaves one running. Starts that haven't spawned yet are dropped, and nothing
    // starts after it, as it's only for quitting.
    package func stopAll() {
        core?.stopAll()
        stopped = true
        for session in sessions.values { halt(session) }
    }

    // MARK: Heimdall

    // The title bar's Refresh: the module hears the refresh signal while it runs, and its jobs
    // that wait for Refresh can start.
    package func refresh(_ id: String) {
        if let session = sessions[id], session.notice == nil, let runtime = session.runtime {
            _ = runtime.signal("refresh")
        }
        core?.jobs.refresh(id)
    }

    // The module's jobs that wait for Refresh, which the title bar shows.
    package func waiting(_ id: String) -> Int {
        core?.jobs.waiting(id) ?? 0
    }

    // The badge of a listed module.
    package func tier(of id: String) -> ModuleTier? {
        listed(id)?.manifest.tier
    }

    // True while a press of the module's DiscussButton can open anything: the module is listed
    // and runs with no notice, and the user hasn't removed its discuss grant. The panel draws the
    // button off otherwise, and redraws it when any of these change.
    package func canDiscuss(_ id: String) -> Bool {
        guard canStart, let core, let module = listed(id), let session = sessions[id],
            session.notice == nil, session.runtime != nil
        else { return false }
        return core.record(id).grants.has(.discuss, in: module.manifest)
    }

    // A press of the module's DiscussButton. It goes straight to Heimdall and never through the
    // module, and the core reads the grant again in the same turn as it hands the request to the
    // desk, which refuses it while anything else shows.
    package func discuss(_ request: DiscussRequest, from id: String) {
        guard canDiscuss(id), let module = listed(id) else { return }
        core?.discussFromButton(request, module: module)
    }

    // MARK: The panels

    // A body of the panel exists now. The module starts with its first panel.
    package func panelOpened(_ panel: PanelID) {
        guard case .module(let id, _) = panel else { return }
        let session = sessions[id] ?? makeSession(id)
        session.open.insert(panel)
        startIfIdle(session)
    }

    // The panel's body is gone. The module stops with its last panel.
    package func panelClosed(_ panel: PanelID) {
        guard case .module(let id, _) = panel, let session = sessions[id],
            session.open.remove(panel) != nil
        else { return }
        session.shown.remove(panel)
        if session.open.isEmpty {
            end(session)
            sessions[id] = nil
        } else {
            updateScreen(session)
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

    // What the module's panels say across the top, or nil while it runs as it should, and while
    // the list or Developer mode isn't known yet.
    package func notice(of id: String) -> ModuleNotice? {
        guard storeOpen, developerOn != nil else { return nil }
        guard listed(id) != nil else { return .notLoaded }
        return sessions[id]?.notice
    }

    // The tree the module's panels draw, while one of them is open.
    package func mirror(of id: String) -> MirrorTree? {
        sessions[id]?.mirror
    }

    // Starts a fresh host for a paused module, and notes the time for the "again soon" rule.
    package func resume(_ id: String) {
        guard let session = sessions[id], session.notice == .paused, session.run == nil else {
            return
        }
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

    // A press of a notice's button.
    func act(_ action: NoticeAction, on id: String) {
        switch action {
        case .resume: resume(id)
        case .reload: Task { _ = await reload(id) }
        }
    }

    // MARK: Starting and stopping

    private var canStart: Bool {
        !stopped && isAvailable && developerOn == true && developerMode()
    }

    private func listed(_ id: String) -> DevModule? {
        devModules.first { $0.manifest.id == id }
    }

    // True while the run the ticket names is the module's current one and may still act: the
    // module's listed, Developer mode's on and Bifrost isn't quitting. A run's calls ask it.
    private func isCurrent(_ session: ModuleSession, ticket: Int) -> Bool {
        canStart && sessions[session.id] === session && session.ticket == ticket
            && listed(session.id) != nil
    }

    // Where the module still sits in the list, as the same id from the same folder, or why a
    // Reload of it can't go on: it was removed, or another folder with the id took its place.
    private func place(of old: DevModule, in store: DevModuleStore) -> Result<Int, LoadRefusal> {
        let id = old.manifest.id
        if let index = store.modules.firstIndex(where: {
            $0.manifest.id == id && $0.folder == old.folder
        }) {
            return .success(index)
        }
        let taken = store.modules.contains(where: { $0.manifest.id == id })
        return .failure(taken ? .duplicate(id) : .folderGone)
    }

    // A Reload whose folder now holds an id that another listed module has is refused.
    private func takenElsewhere(_ newID: String, replacing id: String, in store: DevModuleStore)
        -> LoadRefusal?
    {
        guard newID != id, store.modules.contains(where: { $0.manifest.id == newID }) else {
            return nil
        }
        refused(id, .duplicate(newID))
        return .duplicate(newID)
    }

    // Forgets a module that's left the list. The forget starts now, so a Load straight after
    // finds nothing of the old one, and waitForWrites waits for every forget so far.
    private func forgetLater(_ id: String) {
        guard let core else { return }
        let previous = lastForget
        let forget = core.startForget(id)
        lastForget = Task {
            await previous?.value
            await forget.value
        }
    }

    private func refreshList() {
        let modules = isAvailable && developerOn == true ? store?.modules ?? [] : []
        if modules != devModules { devModules = modules }
    }

    // Writes the module's problem and counts the write (checkFolders).
    private func setProblem(_ id: String, _ refusal: LoadRefusal?) {
        problems[id] = refusal
        problemWrites[id, default: 0] += 1
    }

    // Sets the list and keeps its save for waitForWrites. Each save ends once the newest list is
    // written, so the last one is enough to wait for.
    private func save(_ modules: [DevModule], in store: DevModuleStore) {
        lastSave = store.replace(modules)
    }

    private func makeSession(_ id: String) -> ModuleSession {
        let session = ModuleSession(id: id)
        sessions[id] = session
        return session
    }

    private func opened(_ store: DevModuleStore) {
        guard self.store == nil else { return }
        self.store = store
        storeOpen = true
        refreshList()
        for session in sessions.values.sorted(by: { $0.id < $1.id }) { startIfIdle(session) }
        Task { await checkFolders() }
    }

    // The store once it's open, or nil in a build with no host.
    private func openedStore() async -> DevModuleStore? {
        if let store { return store }
        guard let opening else { return nil }
        let store = await opening.value
        opened(store)
        return self.store ?? store
    }

    // Starts a module whose panel is open and that hasn't run or tried to since its first panel
    // opened or Developer mode came on. One that ended keeps its notice until Resume or Reload.
    private func startIfIdle(_ session: ModuleSession) {
        guard !session.open.isEmpty, session.run == nil, session.runtime == nil,
            session.notice == nil
        else { return }
        start(session)
    }

    // Reads module.js off the main actor, then runs it, unless something stopped the start
    // meanwhile.
    private func start(_ session: ModuleSession) {
        guard canStart, sessions[session.id] === session, session.run == nil,
            let hostPath = config.hostPath, let module = listed(session.id)
        else { return }
        session.ticket += 1
        let ticket = session.ticket
        let limits = config.limits
        session.run = Task { [weak self] in
            let code = await DevFolder.code(of: module, limits: limits)
            await self?.launch(
                session, ticket: ticket, module: module, code: code, hostPath: hostPath)
        }
    }

    private func launch(
        _ session: ModuleSession, ticket: Int, module: DevModule,
        code: Result<ModuleCode, LoadRefusal>, hostPath: String
    ) async {
        guard session.ticket == ticket else { return }
        guard canStart else {
            session.run = nil
            return
        }
        let runtime: ModuleRuntime
        switch code {
        case .failure(let refusal):
            setProblem(session.id, refusal)
            session.notice = refusal == .folderGone ? .folderGone : .couldntStart
            session.run = nil
            return
        case .success(let code):
            setProblem(session.id, nil)
            runtime = makeRuntime(
                session, ticket: ticket, module: module, code: code, hostPath: hostPath)
        }
        let end = await runtime.run()
        guard session.ticket == ticket else { return }
        session.run = nil
        session.notice = notice(after: end, of: session)
    }

    // The new run gets its own relay, added before its first attach: it counts its attaches from
    // 1 again, so batches of the old run must never land on the new tree. The mirror starts empty.
    // Every line the run logs, the host's stderr included, starts with the module's id, so the
    // Event log says which module it came from. Its calls go to Heimdall's core while the run is
    // the module's current one, and an event goes to the host as the user typed it, as handing
    // that text to the module is what a field is for (user decision, 2026-12-01).
    private func makeRuntime(
        _ session: ModuleSession, ticket: Int, module: DevModule, code: ModuleCode,
        hostPath: String
    ) -> ModuleRuntime {
        if let token = session.token { frames.remove(token) }
        session.mirror.clear()
        let relay = ScreenRelay(
            backlog: config.limits.screenBacklog, wake: Self.waker(for: frames))
        session.token = frames.add(relay, to: session.mirror) { [weak self, weak session] in
            guard let self, let session else { return }
            self.redraw(session)
        }
        let (id, log) = (module.manifest.id, log)
        let router: any CallRouter =
            core?.router(
                for: module,
                isOn: { [weak self, weak session] in
                    guard let self, let session else { return false }
                    return self.isCurrent(session, ticket: ticket)
                }) ?? UnavailableCalls()
        let runtime = ModuleRuntime(
            manifest: module.manifest, code: code, hostPath: hostPath,
            environment: config.environment(), limits: config.limits, relay: relay,
            router: router, clock: clock, log: { log("\(id): \($0)") })
        session.runtime = runtime
        session.attached = false
        session.notice = nil
        session.lastOverflow = nil
        updateScreen(session)
        return runtime
    }

    // A relay's wake, which asks the frame clock for a frame from the main actor.
    private static func waker(for frames: FrameClock) -> @Sendable () -> Void {
        { [weak frames] in
            let target = frames
            Task { @MainActor in target?.needFrame() }
        }
    }

    // A pause within againSoon of a Resume stops the module until its last panel closes.
    private func notice(after end: RuntimeEnd, of session: ModuleSession) -> ModuleNotice? {
        guard case .paused = end else { return ModuleNotice.of(end) }
        if let resumed = session.lastResume, timeline.now() - resumed < config.limits.againSoon {
            return .stoppedAgain
        }
        return .paused
    }

    // A refused Reload shows in the panels of a module that isn't running. One that runs keeps
    // running, and Settings shows the problem.
    private func refused(_ id: String, _ refusal: LoadRefusal) {
        setProblem(id, refusal)
        guard let session = sessions[id], session.run == nil, !session.open.isEmpty else { return }
        session.notice = refusal == .folderGone ? .folderGone : .couldntStart
    }

    // Kills the session's host at once, from this thread, and the run's end is ignored when it
    // comes. The new ticket stops a start that's still reading module.js, and a runtime that's
    // still spawning kills its host as soon as the spawn's done, so the run task isn't cancelled
    // as well: the kill is the one way a host ends here.
    private func halt(_ session: ModuleSession) {
        session.ticket += 1
        session.run = nil
        session.runtime?.kill()
    }

    // Stops the session, ends its module jobs, running or waiting (user decision, 2026-12-01),
    // and lets go of its screen and notice, as if no panel had opened yet.
    private func end(_ session: ModuleSession) {
        halt(session)
        core?.jobs.cancel(session.id)
        session.runtime = nil
        session.attached = false
        session.notice = nil
        session.lastResume = nil
        if let token = session.token {
            frames.remove(token)
            session.token = nil
        }
        session.mirror.clear()
    }

    // Stops the session and closes its panels. The canvas may close each one at once, which
    // comes back here as panelClosed.
    private func closeAll(_ session: ModuleSession) {
        let panels = session.open.sorted()
        end(session)
        for panel in panels { self.close(panel) }
    }

    // Attaches the latest runtime while a panel shows in a window that shows, and detaches it
    // otherwise.
    private func updateScreen(_ session: ModuleSession) {
        guard let runtime = session.runtime else { return }
        let wanted = windowShown && !session.shown.isEmpty
        guard wanted != session.attached else { return }
        session.attached = wanted
        queueScreen(session, runtime, attach: wanted)
    }

    // The relay went over its backlog and dropped what it held, so the module draws again from a
    // new attach's snapshot of the shadow tree. A second overflow within overflowAgain pauses the
    // module instead, as panels that keep falling behind would only keep drawing it again.
    private func redraw(_ session: ModuleSession) {
        guard let runtime = session.runtime, session.attached else { return }
        let now = timeline.now()
        if let last = session.lastOverflow, now - last < config.limits.overflowAgain {
            runtime.pause(.screenBacklog)
            return
        }
        session.lastOverflow = now
        queueScreen(session, runtime, attach: true)
    }

    // Attaches and detaches go to the runtime one after another, in the order they're asked for.
    // An attach resets the mirror to the runtime's snapshot, unless a newer run has taken over by
    // then.
    private func queueScreen(_ session: ModuleSession, _ runtime: ModuleRuntime, attach: Bool) {
        let previous = session.screen
        session.screen = Task {
            await previous?.value
            if attach {
                let snapshot = await runtime.attach()
                if session.runtime === runtime { session.mirror.reset(snapshot) }
            } else {
                await runtime.detach()
            }
        }
    }
}
