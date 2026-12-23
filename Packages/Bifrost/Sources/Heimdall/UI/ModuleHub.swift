import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostSessions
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
// host while one of its panels is open, and holds the list of both. Nothing starts unless Bifrost
// has a host, a dev module also needs Developer mode on, and every start checks again. Installed
// modules run whatever Developer mode is, as it's only for authors now (user decision,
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
// Heimdall's core answers each run's calls and holds the approvals, so a Load or a Reload that
// asks for permissions waits for the user's Allow. A build with no host has no core and no
// installed modules. While Developer mode is on, the hub watches each listed dev module's folder
// and reloads the module a moment after its files change, so an author's rebuild shows without
// pressing Reload. A dev module with Use sample data on runs on its sample file's answers rather
// than the core's services, so nothing it gets can come from a real service.
@MainActor
@Observable
package final class ModuleHub {
    // The modules Bifrost runs: every installed module, then the loaded ones while Developer mode
    // is on (user decision, 2026-12-07). A build with no host lists none.
    package var modules: [ModuleEntry] {
        (installed?.entries ?? []) + devModules
    }
    // The loaded modules the list shows: all of them while Developer mode is on and Bifrost has a
    // host, and none otherwise, though the store keeps them all.
    private var devModules: [ModuleEntry] = []
    // The dev entries this build can't use, while the list shows, which only have a row with
    // Remove.
    package private(set) var heldDevModules: [HeldModule] = []
    private var problems: [String: LoadRefusal] = [:]
    private(set) var sessions: [String: ModuleSession] = [:]
    private var storeOpen = false
    // False until installed.json has opened, and true from the start with no installed modules.
    private var installedOpen: Bool
    // Developer mode as setDeveloperMode last had it, or nil before its first call.
    private(set) var developerOn: Bool? = nil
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
    // What the Event log says once a folder's module is loaded, after its id, as its next builds
    // reload from the folder with the grants it has, unasked unless they want more (the approved
    // words, 2026-12-21).
    static let grantsNote =
        "New builds from this folder keep the permissions you grant. Bifrost will ask before "
        + "giving the module more access."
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
    // Reads a module's folder once for a Load or a Reload (DevFolder.read), holding its requires
    // to the inventory. A test can hold it, to turn Developer mode off while the read runs.
    @ObservationIgnored var folderRead:
        @Sendable (URL, ModuleLimits, HostInventory) async -> Result<DevSnapshot, LoadRefusal> = {
            await DevFolder.read($0, limits: $1, inventory: $2)
        }
    // Reads an installed module's code for a start, once its requires has passed. A test can count
    // it, to show that a start this build can't run never reads module.js. A dev module's start
    // reads its folder through DevFolder.start.
    @ObservationIgnored var codeRead:
        @Sendable (ModuleEntry, ModuleLimits) async -> Result<ModuleCode, LoadRefusal> = {
            await ModuleFolder.code(of: $0, limits: $1)
        }
    // Watches the listed dev modules' folders, or nil in a build with no host or a hub given
    // none. watchedFolders is what it watches now.
    private let watcher: (any FolderWatching)?
    @ObservationIgnored private var watchedFolders: Set<String> = []
    // Each dev module's wait for its files to go quiet after a change, the modules whose reload
    // after a change is under way, and those of them that changed again meanwhile.
    @ObservationIgnored private(set) var reloadTimers: [String: Debouncer] = [:]
    @ObservationIgnored private(set) var reloadingAfterChange: Set<String> = []
    @ObservationIgnored private var changedAgain: Set<String> = []
    // The build each dev module last loaded or reloaded, as the read that loaded it checked it,
    // which a start runs while the module's folder holds no whole build of it (DevFolder.start).
    // A start only runs it while it's the build of the module's entry, which is what the user
    // allowed, and it goes with the module's Remove and with Developer mode.
    @ObservationIgnored var kept: [String: DevBuild] = [:]
    // What each dev module's folder last read as, for developer tooling, and where a change of it
    // is told, which a test can record.
    @ObservationIgnored private var publications: [String: PublicationState] = [:]
    @ObservationIgnored var publicationLog: @Sendable (String, PublicationState) -> Void = {
        PublicationLog.record($0, $1)
    }

    // The files of a dev module's folder that the watcher looks at, the publication record among
    // them, as its rename is the last step of every build the SDK publishes.
    static let watchedNames: Set<String> = [
        ModuleFolder.manifestName, ModuleFolder.codeName, SampleData.fileName,
        PublicationRecord.fileName,
    ]

    // open and close open or close a panel in the layout, and the canvas then makes or releases
    // its body. The clock drives every runtime's watchdog, the time since a Resume and the wait
    // before a dev module reloads after a change. core, installed and watcher are nil in a build
    // with no host, and the hub tells installed which ids its dev modules hold and hears each
    // change to the installed list from it.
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
        self.watcher = config.hostPath == nil ? nil : watcher
        guard config.hostPath != nil else {
            self.installed = nil
            installedOpen = true
            opening = nil
            storeOpen = true
            return
        }
        self.installed = installed
        installedOpen = installed == nil
        let folder = config.storeFolder
        let (inventory, storeLog) = (config.inventory, config.storeLog)
        let opening = Task {
            await DevModuleStore.open(folder: folder, inventory: inventory, log: storeLog)
        }
        self.opening = opening
        core?.listed = { [weak self] in self?.entry($0) }
        core?.listedFolders = { [weak self] in self?.listedFolders() ?? [] }
        core?.canAsk = { [weak self] origin in
            guard let self else { return false }
            return origin != .dev || self.developerOn == true
        }
        core?.slackService.onUpdate = { [weak self] in self?.slackUpdated($0) }
        core?.slackService.onConnection = { [weak self] in self?.slackConnection($0) }
        core?.onChannelsChanged = { [weak self] id, channels in
            self?.tellSlack(id, channels, chosen: true)
        }
        core?.onClearing = { [weak self] in self?.endForClear($0) ?? false }
        core?.onCleared = { [weak self] id, ran in self?.startAfterClear(id, ran: ran) }
        Task { [weak self] in
            let store = await opening.value
            self?.opened(store)
        }
        guard let installed else { return }
        installed.isDevListed = { [weak self] in self?.isSaved($0) ?? false }
        installed.devListState = { [weak self] in self?.store?.state ?? .whole }
        installed.waitForDevList = { [weak self] in _ = await self?.openedStore() }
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

    // Looks for each listed dev module's folder off the main actor, so a row says its folder has
    // gone without a start trying, and stops saying it once the folder's back. The hub runs it
    // when the list opens and when Developer mode comes on, and Settings runs it when Modules
    // shows. An installed module's files are checked at each start instead.
    package func checkFolders() async {
        let modules = modules.filter(\.isDev)
        guard !modules.isEmpty else { return }
        let marks = Dictionary(
            modules.map { ($0.id, problemWrites[$0.id, default: 0]) },
            uniquingKeysWith: { first, _ in first })
        let gone = await folderCheck(modules.map(\.folder))
        for module in modules {
            let id = module.id
            // A module that left the list or came from another folder meanwhile is skipped, and
            // so is one whose problem a start or a Reload wrote while the check looked.
            guard entry(id)?.folder == module.folder,
                problemWrites[id, default: 0] == marks[id]
            else { continue }
            if gone.contains(module.folder) {
                setProblem(id, .folderGone)
            } else if problems[id] == .folderGone {
                setProblem(id, nil)
            }
        }
    }

    // Waits until dev-modules.json and installed.json hold the newest lists, a removed module's
    // data and version folders have gone and Heimdall's records and each module's storage are on
    // disk, so a quit right after a Remove, a Load or a storage set keeps them.
    package func waitForWrites() async {
        await lastSave?.value
        await lastForget?.value
        await installed?.waitForWrites()
        await core?.waitForWrites()
    }

    // Waits until dev-modules.json, installed.json and Heimdall's store have opened, which makes
    // the Modules folder. A build with no host opens none of them, so it returns at once.
    package func waitForOpen() async {
        _ = await openedStore()
        await openedInstalled()
        await core?.waitForOpen()
    }

    // Reads a module from the folder and adds it to the list once the user allows what it asks
    // for, if it asks for anything. Developer mode going off before then cancels the Load, even
    // for a module that asks for nothing, so nothing's added. A panel of it that's already open
    // starts it. A build with no host has no list, and Settings never offers Load there, so the
    // refusal is only a guard.
    package func load(folder: URL) async -> LoadRefusal? {
        guard let store = await openedStore() else { return .unreadable }
        await openedInstalled()
        let build: DevBuild
        switch await folderRead(folder, config.limits, config.inventory) {
        case .failure(let refusal): return logged(refusal)
        case .success(let snapshot):
            guard let read = snapshot.build else { return .publication(snapshot.state) }
            build = read
        }
        let module = build.module
        // The lists can change while the folder is read and while the user answers, so the id is
        // checked before the approval and again after it, and nothing's granted until then. An
        // installed id is refused like a dev one, before anything's forgotten, as Heimdall keeps
        // grants and storage by id alone. A Load is always for an id neither list holds, so
        // anything Bifrost still keeps for it is left over, from a Remove that didn't finish or a
        // list that lost the entry, and it's forgotten before the question, so the module asks
        // again and starts empty.
        // With either list unreadable nothing says which ids are free, so no Load goes that far,
        // and with one lost the id keeps what it stored.
        let id = module.manifest.id
        guard !isTaken(id, in: store) else { return .duplicate(id) }
        if let refusal = unknownIDs(in: store) { return refusal }
        if let core {
            await core.forget(id, keepingStorage: isListLost(store))
            let outcome = await core.ask(module.entry, kind: .load)
            guard !isTaken(id, in: store) else { return .duplicate(id) }
            switch outcome {
            case .allowed(let choice): core.allow(module.entry, choice: choice)
            case .denied: return .notAllowed
            case .cancelled: return .cancelled
            }
        }
        save(store.modules + [module], in: store)
        log("\(id): \(Self.grantsNote)")
        for line in module.manifest.unavailableLines() { log(line) }
        setProblem(id, nil)
        kept[id] = build
        notePublication(id, build.verified ? .complete : .legacy)
        refreshList()
        if let session = sessions[id] { startIfIdle(session) }
        return nil
    }

    // Reads the module's folder again, records the new code's hash, and starts the module afresh
    // if a panel of it is open. A version that asks for permissions the user hasn't answered
    // waits for their Allow, and the module starts on exactly the build that was read and shown
    // to them. A refusal keeps the module as it was, and a module that isn't running shows it in
    // its panels. A folder that now holds another module takes its place in the list, the old
    // module's panels close and Bifrost forgets the old id, as Remove would.
    //
    // A module that isn't in the list has no folder to read, so it's refused as one whose folder
    // has gone. The list can change while the folder is read and while the user answers, so the
    // entry has to be the same id from the same folder afterwards. If it was removed meanwhile
    // that's the same refusal, and if another folder with the id was loaded meanwhile, it's a
    // duplicate and the new entry stays. A folder that now holds an installed module's id is a
    // duplicate too, and so is one part way through a publication or with a publication record
    // Bifrost can't use, as there's no whole build to take. A build with no host has no list, so
    // nothing there can be reloaded. The Reload on an installed module's notice is restart.
    package func reload(_ id: String) async -> LoadRefusal? {
        switch await reread(id, watched: false) {
        case .reloaded, .unchanged, .waiting: nil
        case .refused(let refusal): refusal
        }
    }

    // How a read of a dev module's folder for a Reload ended.
    enum ReloadOutcome: Equatable {
        // The module took the folder's build, and an open panel started afresh on it.
        case reloaded
        // The folder holds the build the module runs, so nothing restarted.
        case unchanged
        // The folder's publication is part way, which only the watch's reload waits for.
        case waiting
        case refused(LoadRefusal)
    }

    // The Reload, for a press of Reload or for the watch (watched). The watch waits quietly while
    // a publication is part way, with nothing on the row and the module running on, as the build
    // that's still running puts it right, and the log says so (notePublication). A publication
    // record Bifrost can't use goes on the row, and the module runs on as well. The watch
    // also leaves a module alone when the folder holds the build it already runs, so a build that
    // changes nothing it uses restarts nothing, while a press of Reload always starts it afresh,
    // as that's what it's pressed for.
    func reread(_ id: String, watched: Bool) async -> ReloadOutcome {
        guard let store = await openedStore() else { return .refused(.folderGone) }
        await openedInstalled()
        guard let old = store.modules.first(where: { $0.manifest.id == id }) else {
            return .refused(.folderGone)
        }
        let result = await folderRead(
            URL(filePath: old.folder, directoryHint: .isDirectory), config.limits,
            config.inventory)
        // A press of Reload can replace the entry while the folder's read, so the build is held to
        // the entry as it is now, never the one before the read.
        let current: DevModule
        switch place(of: old, in: store) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let index): current = store.modules[index]
        }
        let build: DevBuild
        switch result {
        case .failure(let refusal):
            refused(id, logged(refusal))
            return .refused(refusal)
        case .success(let snapshot):
            notePublication(id, snapshot.state)
            guard let read = snapshot.build else {
                if watched, snapshot.state == .incomplete { return .waiting }
                refused(id, .publication(snapshot.state))
                return .refused(.publication(snapshot.state))
            }
            build = read
        }
        var module = build.module
        let newID = module.manifest.id
        if watched, newID == id, runs(build, as: current) {
            recordUnchanged(current, build, in: store)
            return .unchanged
        }
        if let refusal = takenElsewhere(newID, replacing: id, in: store) {
            return .refused(refusal)
        }
        if let core {
            // A folder that now holds another id is a new module, so like a Load it starts from
            // nothing and its approval reads as a Load's.
            if newID != id { await core.forget(newID, keepingStorage: isListLost(store)) }
            let outcome = await core.ask(module.entry, kind: newID == id ? .reload : .load)
            if case .failure(let refusal) = place(of: old, in: store) { return .refused(refusal) }
            if let refusal = takenElsewhere(newID, replacing: id, in: store) {
                return .refused(refusal)
            }
            switch outcome {
            case .allowed(let choice):
                core.allow(module.entry, choice: choice)
            case .denied:
                setProblem(id, .moreNotAllowed)
                return .refused(.moreNotAllowed)
            case .cancelled:
                // Bifrost called off the ask, shown or not, as Developer mode going off does,
                // which isn't the user denying anything, so the module keeps its old version and
                // its row says nothing about it.
                return .refused(.cancelled)
            }
        }
        guard case .success(let index) = place(of: old, in: store) else {
            return .refused(.folderGone)
        }
        // The switch belongs to the folder's row, so the new read keeps it as it is now, even
        // when the folder holds another id, which then stays off real data as well.
        module.sampleData = store.modules[index].sampleData
        var modules = store.modules
        modules[index] = module
        save(modules, in: store)
        for line in module.manifest.unavailableLines(after: newID == id ? old.manifest : nil) {
            log(line)
        }
        setProblem(id, nil)
        kept[newID] = build
        refreshList()
        if newID != id {
            log("\(newID): \(Self.grantsNote)")
            kept[id] = nil
            publications[id] = nil
            publications[newID] = build.verified ? .complete : .legacy
            if let session = sessions[id] { closeAll(session) }
            forgetLater(id)
            if let session = sessions[newID] { startIfIdle(session) }
        } else if let session = sessions[id] {
            startAgain(session, as: module.entry)
        }
        return .reloaded
    }

    // True when the folder's build is the one the module already runs: the same code and manifest
    // and, in sample mode, the same sample data, so a change it doesn't use, such as new sample
    // data while it runs on real data, restarts nothing.
    private func runs(_ build: DevBuild, as old: DevModule) -> Bool {
        build.files.codeSha256 == old.sha256 && build.files.manifest == old.manifest
            && (!old.sampleData || build.sampleSha256 == old.sampleSha256)
    }

    // Records the hashes of a folder that holds the build the module runs and keeps its bytes,
    // and restarts nothing. A panel whose last start was refused starts now, though, as the folder
    // holds a whole build again.
    private func recordUnchanged(_ old: DevModule, _ build: DevBuild, in store: DevModuleStore) {
        let id = old.manifest.id
        if old.sampleSha256 != build.sampleSha256,
            let index = store.modules.firstIndex(where: { $0.manifest.id == id })
        {
            var modules = store.modules
            modules[index].sampleSha256 = build.sampleSha256
            save(modules, in: store)
        }
        kept[id] = build
        setProblem(id, nil)
        guard let session = sessions[id], session.run == nil, session.runtime == nil,
            let module = entry(id)
        else { return }
        startAgain(session, as: module)
    }

    // What the dev module's folder last read as at a Load or a Reload, for developer tooling, or
    // nil before either has read it.
    package func publication(of id: String) -> PublicationState? {
        publications[id]
    }

    // Notes what the module's folder read as, and tells the log whenever that changes to anything
    // but a whole build, or back to one, so a publication that stays part way, or a record Bifrost
    // can't use, can be found without a line in the Event log for each build.
    private func notePublication(_ id: String, _ state: PublicationState) {
        let was = publications.updateValue(state, forKey: id)
        guard state != was else { return }
        let whole = { (state: PublicationState?) in
            state == nil || state == .complete || state == .legacy
        }
        if !whole(state) || !whole(was) { publicationLog(id, state) }
    }

    // The Reload on an installed module's notice: the run ends and the module starts afresh from
    // its files, which the start checks against its record again. A dev module's Reload reads its
    // folder again instead (reload).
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
            installed.entry(id) != nil || installed.held.contains(where: { $0.id == id })
        {
            guard installed.remove(id) else { return }
            setProblem(id, nil)
            if let session = sessions[id] { closeAll(session) }
            return
        }
        guard let store else { return }
        if store.held.contains(where: { $0.id == id }) {
            lastSave = store.removeHeld(id)
        } else {
            guard store.modules.contains(where: { $0.manifest.id == id }) else { return }
            save(store.modules.filter { $0.manifest.id != id }, in: store)
        }
        setProblem(id, nil)
        kept[id] = nil
        publications[id] = nil
        refreshList()
        if let session = sessions[id] { closeAll(session) }
        forgetLater(id)
    }

    // Settings' Use sample data switch on a dev module's row. A run of the module that's open
    // starts afresh, so its calls go to its sample-data.json or back to Bifrost's services from
    // the next run on, and the switch is kept with the module in dev-modules.json. Switching
    // asks nothing either way: sample mode reaches nothing real, and the real mode keeps the
    // grants the user gave it. A problem with the sample file goes, as a start in the new mode
    // says what's wrong again, if anything is. Only a dev module the list shows has the switch.
    package func setSampleData(_ on: Bool, for id: String) {
        guard let store, devModules.contains(where: { $0.id == id }),
            let index = store.modules.firstIndex(where: { $0.manifest.id == id }),
            store.modules[index].sampleData != on
        else { return }
        var modules = store.modules
        modules[index].sampleData = on
        save(modules, in: store)
        if case .sampleData? = problems[id] { setProblem(id, nil) }
        refreshList()
        if let session = sessions[id], let module = entry(id) { startAgain(session, as: module) }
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
        let was = developerOn
        guard on != was else { return }
        developerOn = on
        refreshList()
        let all = sessions.values.sorted { $0.id < $1.id }
        if on {
            for session in all { startIfIdle(session) }
            Task { await checkFolders() }
        } else if was == true {
            for session in all where entry(session.id) == nil { closeAll(session) }
            core?.desk.clear(modules: Set(store?.modules.map(\.manifest.id) ?? []))
            // Nothing dev runs now, and a start once it's back on reads each folder afresh.
            kept.removeAll()
        }
    }

    // Kills every host and ends every module job at once, with nothing to wait for, so quitting
    // Bifrost never leaves one running. Starts that haven't spawned yet are dropped, and nothing
    // starts after it, as it's only for quitting.
    package func stopAll() {
        core?.stopAll()
        stopped = true
        for session in sessions.values { halt(session) }
        updateWatch()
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
        guard let installed, installed.entry(id) != nil else { return nil }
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
        guard storeOpen, installedOpen, developerOn != nil else { return nil }
        let held = (installed?.held ?? []) + heldDevModules
        if case .incompatible(let incompatibility)? = held.first(where: { $0.id == id })?.why {
            return .needsNewerBifrost(incompatibility)
        }
        return .notLoaded
    }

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
                Task { _ = await reload(id) }
            }
        }
    }

    // MARK: Reloading after a change

    // Watches the folders of the dev modules the list shows, which is none while Developer mode
    // is off or once Bifrost is quitting, and drops the wait of any module that's left the list.
    // It runs whenever the list or Developer mode changes, and only sets the watch again when the
    // folders do. Installed modules are never watched, as their files shouldn't change at all.
    private func updateWatch() {
        let ids = stopped ? [] : Set(devModules.map(\.id))
        for (id, timer) in reloadTimers where !ids.contains(id) {
            timer.cancel()
            reloadTimers[id] = nil
        }
        guard let watcher else { return }
        let folders = stopped ? [] : Set(devModules.map(\.folder))
        guard folders != watchedFolders else { return }
        watchedFolders = folders
        if folders.isEmpty {
            watcher.stop()
        } else {
            watcher.watch(folders, names: Self.watchedNames) { [weak self] folder, name in
                self?.filesChanged(in: folder, name: name)
            }
        }
    }

    // A watched file changed. Each dev module from that folder reloads once its files have been
    // quiet for reloadDebounce, so a build that writes several files reloads once, after the
    // last. sample-data.json only matters to a module in sample mode, so a change to that file
    // alone reloads nothing else, and a sample module's reload reads the new file as it starts.
    private func filesChanged(in folder: String, name: String) {
        guard !stopped, developerOn == true else { return }
        for module in devModules where module.folder == folder {
            if name == SampleData.fileName, !module.sampleData { continue }
            let id = module.id
            let timer = reloadTimers[id] ?? Debouncer(clock: clock)
            reloadTimers[id] = timer
            timer.schedule(after: limits.reloadDebounce) { [weak self] in
                await self?.reloadAfterChange(id)
            }
        }
    }

    // Reloads the module as a Reload would and says so in the Event log, unless the folder holds
    // the build the module runs, which restarts nothing and says nothing. A change while that
    // reload still reads the folder or waits for an Allow doesn't start a second one beside it:
    // the reload goes round once more when it ends, so it always finishes on the newest files. A
    // publication part way waits for the change that finishes it, and any other refusal shows on
    // the row and in the panels of a module that isn't running.
    private func reloadAfterChange(_ id: String) async {
        guard isWatched(id) else { return }
        guard !reloadingAfterChange.contains(id) else {
            changedAgain.insert(id)
            return
        }
        reloadingAfterChange.insert(id)
        repeat {
            changedAgain.remove(id)
            if await reread(id, watched: true) == .reloaded {
                log("\(id): Reloaded after its files changed.")
            }
        } while changedAgain.contains(id) && isWatched(id)
        reloadingAfterChange.remove(id)
        changedAgain.remove(id)
    }

    // True while the module is a dev module the list shows and Bifrost isn't quitting.
    private func isWatched(_ id: String) -> Bool {
        !stopped && developerOn == true && devModules.contains { $0.id == id }
    }

    // MARK: The lists

    // The listed module with the id, or nil.
    package func entry(_ id: String) -> ModuleEntry? {
        installed?.entry(id) ?? devModules.first { $0.id == id }
    }

    // True when dev-modules.json holds a module with the id, whether Developer mode is on or
    // off, so an install can't take an id a dev module already has and lose it its grants and
    // storage.
    package func isSaved(_ id: String) -> Bool {
        store.map { isListed(id, in: $0) } ?? false
    }

    // True when dev-modules.json has an entry with the id, one this build can't use included, as
    // Bifrost keeps that one's grants and storage too.
    private func isListed(_ id: String, in store: DevModuleStore) -> Bool {
        store.modules.contains { $0.manifest.id == id } || store.held.contains { $0.id == id }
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

    // A Reload whose folder now holds an id that another dev module or an installed one has is
    // refused, and so is one with any other id while a list can't say whether it has it.
    private func takenElsewhere(_ newID: String, replacing id: String, in store: DevModuleStore)
        -> LoadRefusal?
    {
        guard newID != id else { return nil }
        let refusal: LoadRefusal
        if isTaken(newID, in: store) {
            refusal = .duplicate(newID)
        } else if let unknown = unknownIDs(in: store) {
            refusal = unknown
        } else {
            return nil
        }
        refused(id, refusal)
        return refusal
    }

    // Why nothing can take an id: a list that never saves opens empty whatever its file holds.
    private func unknownIDs(in store: DevModuleStore) -> LoadRefusal? {
        if installed?.listState == .closed { return .installedListUnreadable }
        return store.state == .closed ? .loadedListUnreadable : nil
    }

    // True when either list opened empty over a file that had something in it, so an id that's
    // taken now could have been on it.
    private func isListLost(_ store: DevModuleStore) -> Bool {
        store.state == .lost || installed?.listState == .lost
    }

    // A refused Reload shows in the panels of a module that isn't running. One that runs keeps
    // running, and Settings shows the problem.
    private func refused(_ id: String, _ refusal: LoadRefusal) {
        setProblem(id, refusal)
        guard let session = sessions[id], session.run == nil, !session.open.isEmpty else { return }
        session.notice = .of(refusal)
    }

    // True when a saved dev module has the id, whether Developer mode is on or off, or installed
    // claims it: installed, or with an install, update or going back under way, even one whose
    // record is still saving and that the list doesn't show yet, or a Remove that hasn't finished.
    private func isTaken(_ id: String, in store: DevModuleStore) -> Bool {
        isListed(id, in: store) || installed?.claims(id) == true
    }

    // The folders Discuss refuses besides module data, whatever Developer mode is: every saved
    // dev module's, and the folder each folder install came from, as its author wrote that too.
    // An installed module's own copy sits under Modules, which Discuss refuses already.
    private func listedFolders() -> [String] {
        let sources: [String] =
            installed?.modules.compactMap { module in
                guard case .folder(let path) = module.source else { return nil }
                return path
            } ?? []
        let held = (store?.held ?? []) + (installed?.held ?? [])
        return (store?.modules.map(\.folder) ?? []) + sources + held.compactMap(\.folder)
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
        let listed = isAvailable && developerOn == true ? store?.modules.map(\.entry) ?? [] : []
        if listed != devModules { devModules = listed }
        let held = isAvailable && developerOn == true ? store?.held ?? [] : []
        if held != heldDevModules { heldDevModules = held }
        updateWatch()
    }

    private func note(_ incompatibility: Incompatibility) {
        core?.links.records.record(incompatibility.record(.fitting(incompatibility.id)))
    }

    // Writes the Event log's line for a module this build can't run, which the refusal's own text
    // leaves out, and gives the refusal back.
    func logged(_ refusal: LoadRefusal) -> LoadRefusal {
        if case .needsNewerBifrost(let incompatibility) = refusal {
            note(incompatibility)
        }
        return refusal
    }

    // Writes the module's problem and counts the write (checkFolders).
    func setProblem(_ id: String, _ refusal: LoadRefusal?) {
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
        for case .incompatible(let incompatibility) in store.held.map(\.why) {
            note(incompatibility)
        }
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
            setProblem(id, nil)
            if let session = sessions[id] { startIfIdle(session) }
        case .replaced(let id):
            setProblem(id, nil)
            guard let session = sessions[id], let module = entry(id) else { return }
            startAgain(session, as: module)
        case .removed(let id):
            setProblem(id, nil)
            guard let session = sessions[id], session.run != nil || session.runtime != nil,
                entry(id) == nil
            else { return }
            closeAll(session)
        }
    }
}
