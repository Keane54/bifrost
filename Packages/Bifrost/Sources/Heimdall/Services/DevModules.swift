import BifrostFoundation
import Foundation
import Observation

// What changed on the list of modules loaded from a folder, which the hub hears in the middle of
// the change, once the list shows it, so it can start, restart or stop the module.
enum DevModuleChange: Equatable {
    // dev-modules.json has opened.
    case opened
    // A Load has put the module on the list, or a Reload whose folder holds another id has.
    case added(String)
    // The module has a new build, or its sample data switch has changed.
    case replaced(String)
    // The folder holds the build the module runs, so only one whose last start was refused has
    // anything to start.
    case whole(String)
    // A Reload was refused and the module stays as it was.
    case refused(String, LoadRefusal)
    case removed(String)
}

// The modules loaded from a folder in Developer mode: the list in dev-modules.json, the Loads,
// Reloads and Removes that change it, and the watch that reloads a module a moment after its files
// change, so an author's rebuild shows without pressing Reload. A Load or a Reload that asks for
// permissions waits for the user's Allow in Heimdall's panel, and every wait is followed by the
// checks that the list still has room for the module or still holds it.
//
// It only holds the list and never starts anything itself. The hub hears each change and starts,
// restarts or stops the module's run. A build with no host never opens dev-modules.json, so it
// never makes the Modules folder, and its list is empty from the start.
@MainActor
@Observable
package final class DevModules {
    // What the Event log says once a folder's module is loaded, after its id, as its next builds
    // reload from the folder with the grants it has, unasked unless they want more (the approved
    // words, 2026-12-21).
    static let grantsNote =
        "New builds from this folder keep the permissions you grant. Bifrost will ask before "
        + "giving the module more access."
    // The files of a dev module's folder that the watcher looks at, the publication record among
    // them, as its rename is the last step of every build the SDK publishes.
    static let watchedNames: Set<String> = [
        ModuleFolder.manifestName, ModuleFolder.codeName, SampleData.fileName,
        PublicationRecord.fileName,
    ]

    // False until dev-modules.json has opened, and true from the start in a build with no host.
    private(set) var isOpen: Bool
    // Which modules exist, whose dev half this keeps.
    private let lists: ModuleLists
    private let problems: ModuleProblems
    private let core: HeimdallCore?
    private let config: ModuleHubConfig
    private let clock: any Clock<Duration>
    private let log: @Sendable (String) -> Void
    // Hears each change of the list, which the hub sets.
    @ObservationIgnored var changed: @MainActor (DevModuleChange) -> Void = { _ in }
    // The open of dev-modules.json, or nil in a build with no host.
    private let opening: Task<DevModuleStore, Never>?
    // Set by stopAll, as Bifrost quits, so nothing reloads in the time it waits to end.
    @ObservationIgnored private var stopped = false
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
    // Watches the listed modules' folders, or nil in a build with no host or a hub given none.
    // watchedFolders is what it watches now.
    private let watcher: (any FolderWatching)?
    @ObservationIgnored private var watchedFolders: Set<String> = []
    // Each module's wait for its files to go quiet after a change, the modules whose reload after
    // a change is under way, and those of them that changed again meanwhile.
    @ObservationIgnored private(set) var reloadTimers: [String: Debouncer] = [:]
    @ObservationIgnored private(set) var reloadingAfterChange: Set<String> = []
    @ObservationIgnored private var changedAgain: Set<String> = []
    // The build each module last loaded or reloaded, as the read that loaded it checked it, which
    // a start runs while the module's folder holds no whole build of it (DevFolder.start). A start
    // only runs it while it's the build of the module's entry, which is what the user allowed, and
    // it goes with the module's Remove and with Developer mode.
    @ObservationIgnored var kept: [String: DevBuild] = [:]
    // What each module's folder last read as, for developer tooling, and where a change of it is
    // told, which a test can record.
    @ObservationIgnored private var publications: [String: PublicationState] = [:]
    @ObservationIgnored var publicationLog: @Sendable (String, PublicationState) -> Void = {
        PublicationLog.record($0, $1)
    }

    // core and watcher are nil in a build with no host. The clock drives the wait before a module
    // reloads after a change.
    init(
        config: ModuleHubConfig, core: HeimdallCore?, lists: ModuleLists, problems: ModuleProblems,
        watcher: (any FolderWatching)?, clock: any Clock<Duration>,
        log: @escaping @Sendable (String) -> Void
    ) {
        self.config = config
        self.core = core
        self.lists = lists
        self.problems = problems
        self.clock = clock
        self.log = log
        self.watcher = config.hostPath == nil ? nil : watcher
        isOpen = config.hostPath == nil
        guard config.hostPath != nil else {
            opening = nil
            return
        }
        let folder = config.storeFolder
        let (inventory, storeLog) = (config.inventory, config.storeLog)
        let opening = Task {
            await DevModuleStore.open(folder: folder, inventory: inventory, log: storeLog)
        }
        self.opening = opening
        lists.devOpening = Task { [weak self] in
            let store = await opening.value
            self?.opened(store)
        }
    }

    // Waits until dev-modules.json has opened, which a build with no host never does, so it
    // returns at once.
    func waitForOpen() async {
        _ = await openedStore()
    }

    // Waits until dev-modules.json holds the newest list and a removed module has been forgotten.
    func waitForWrites() async {
        await lastSave?.value
        await lastForget?.value
    }

    // Developer mode, as the hub hears it from the app: the list shows with it on, and hides with
    // it off, though the store keeps it (ModuleHub.setDeveloperMode).
    func setDeveloperMode(_ on: Bool) {
        lists.developerOn = on
        refreshList()
    }

    // Developer mode has gone off, so nothing dev runs, and a start once it's back on reads each
    // folder afresh.
    func forgetBuilds() {
        kept.removeAll()
    }

    // Ends the watch as Bifrost quits.
    func stopAll() {
        stopped = true
        updateWatch()
    }

    // Looks for each listed dev module's folder off the main actor, so a row says its folder has
    // gone without a start trying, and stops saying it once the folder's back. The hub runs it
    // when the list opens and when Developer mode comes on, and Settings runs it when Modules
    // shows. An installed module's files are checked at each start instead.
    package func checkFolders() async {
        let modules = lists.dev
        guard !modules.isEmpty else { return }
        let marks = Dictionary(
            modules.map { ($0.id, problems.writes(of: $0.id)) },
            uniquingKeysWith: { first, _ in first })
        let gone = await folderCheck(modules.map(\.folder))
        for module in modules {
            let id = module.id
            // A module that left the list or came from another folder meanwhile is skipped, and
            // so is one whose problem a start or a Reload wrote while the check looked.
            guard lists.entry(id)?.folder == module.folder, problems.writes(of: id) == marks[id]
            else { continue }
            if gone.contains(module.folder) {
                problems.set(id, .folderGone)
            } else if problems[id] == .folderGone {
                problems.set(id, nil)
            }
        }
    }

    // Reads a module from the folder and adds it to the list once the user allows what it asks
    // for, if it asks for anything. Developer mode going off before then cancels the Load, even
    // for a module that asks for nothing, so nothing's added. A panel of it that's already open
    // starts it. A build with no host has no list, and Settings never offers Load there, so the
    // refusal is only a guard.
    package func load(folder: URL) async -> LoadRefusal? {
        guard let store = await openedStore() else { return .unreadable }
        await lists.installedOpening?.value
        let build: DevBuild
        switch await folderRead(folder, config.limits, config.inventory) {
        case .failure(let refusal): return refusal.logged(to: core)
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
        guard !lists.isTaken(id) else { return .duplicate(id) }
        if let refusal = lists.unknownIDs { return refusal }
        if let core {
            await core.forget(id, keepingStorage: lists.isLost)
            let outcome = await core.ask(module.entry, kind: .load)
            guard !lists.isTaken(id) else { return .duplicate(id) }
            switch outcome {
            case .allowed(let choice): core.allow(module.entry, choice: choice)
            case .denied: return .notAllowed
            case .cancelled: return .cancelled
            }
        }
        save(store.modules + [module], in: store)
        log("\(id): \(Self.grantsNote)")
        for line in module.manifest.unavailableLines() { log(line) }
        problems.set(id, nil)
        kept[id] = build
        notePublication(id, build.verified ? .complete : .legacy)
        refreshList()
        changed(.added(id))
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
    // nothing there can be reloaded.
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
        await lists.installedOpening?.value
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
            refused(id, refusal.logged(to: core))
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
        if let refusal = takenElsewhere(newID, replacing: id) {
            return .refused(refusal)
        }
        if let core {
            // A folder that now holds another id is a new module, so like a Load it starts from
            // nothing and its approval reads as a Load's.
            if newID != id { await core.forget(newID, keepingStorage: lists.isLost) }
            let outcome = await core.ask(
                module.entry, kind: newID == id ? .reload : .load, pressed: !watched)
            if case .failure(let refusal) = place(of: old, in: store) { return .refused(refusal) }
            if let refusal = takenElsewhere(newID, replacing: id) {
                return .refused(refusal)
            }
            switch outcome {
            case .allowed(let choice):
                core.allow(module.entry, choice: choice)
            case .denied:
                problems.set(id, .moreNotAllowed)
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
        problems.set(id, nil)
        kept[newID] = build
        refreshList()
        if newID != id {
            log("\(newID): \(Self.grantsNote)")
            kept[id] = nil
            publications[id] = nil
            publications[newID] = build.verified ? .complete : .legacy
            changed(.removed(id))
            forgetLater(id)
            changed(.added(newID))
        } else {
            changed(.replaced(id))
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
        problems.set(id, nil)
        changed(.whole(id))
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

    // Takes the module off the list and forgets everything Bifrost kept for it, or takes off an
    // entry this build can't use, as nothing here reads its manifest (ModuleHub.remove).
    func remove(_ id: String) {
        guard let store = lists.devStore else { return }
        if store.held.contains(where: { $0.id == id }) {
            lastSave = store.removeHeld(id)
        } else {
            guard store.modules.contains(where: { $0.manifest.id == id }) else { return }
            save(store.modules.filter { $0.manifest.id != id }, in: store)
        }
        problems.set(id, nil)
        kept[id] = nil
        publications[id] = nil
        refreshList()
        changed(.removed(id))
        forgetLater(id)
    }

    // Settings' Use sample data switch on a dev module's row. A run of the module that's open
    // starts afresh, so its calls go to its sample-data.json or back to Bifrost's services from
    // the next run on, and the switch is kept with the module in dev-modules.json. Switching
    // asks nothing either way: sample mode reaches nothing real, and the real mode keeps the
    // grants the user gave it. A problem with the sample file goes, as a start in the new mode
    // says what's wrong again, if anything is. Only a dev module the list shows has the switch.
    package func setSampleData(_ on: Bool, for id: String) {
        guard let store = lists.devStore, lists.dev.contains(where: { $0.id == id }),
            let index = store.modules.firstIndex(where: { $0.manifest.id == id }),
            store.modules[index].sampleData != on
        else { return }
        var modules = store.modules
        modules[index].sampleData = on
        save(modules, in: store)
        if case .sampleData? = problems[id] { problems.set(id, nil) }
        refreshList()
        changed(.replaced(id))
    }

    // MARK: Reloading after a change

    // Watches the folders of the dev modules the list shows, which is none while Developer mode
    // is off or once Bifrost is quitting, and drops the wait of any module that's left the list.
    // It runs whenever the list or Developer mode changes, and only sets the watch again when the
    // folders do. Installed modules are never watched, as their files shouldn't change at all.
    private func updateWatch() {
        let ids = stopped ? [] : Set(lists.dev.map(\.id))
        for (id, timer) in reloadTimers where !ids.contains(id) {
            timer.cancel()
            reloadTimers[id] = nil
        }
        guard let watcher else { return }
        let folders = stopped ? [] : Set(lists.dev.map(\.folder))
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
        guard !stopped, lists.developerOn == true else { return }
        for module in lists.dev where module.folder == folder {
            if name == SampleData.fileName, !module.sampleData { continue }
            let id = module.id
            let timer = reloadTimers[id] ?? Debouncer(clock: clock)
            reloadTimers[id] = timer
            timer.schedule(after: config.limits.reloadDebounce) { [weak self] in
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
        !stopped && lists.developerOn == true && lists.dev.contains { $0.id == id }
    }

    // MARK: The list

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
    private func takenElsewhere(_ newID: String, replacing id: String) -> LoadRefusal? {
        guard newID != id else { return nil }
        let refusal: LoadRefusal
        if lists.isTaken(newID) {
            refusal = .duplicate(newID)
        } else if let unknown = lists.unknownIDs {
            refusal = unknown
        } else {
            return nil
        }
        refused(id, refusal)
        return refusal
    }

    // A refused Reload shows on the row, and in the panels of a module that isn't running.
    private func refused(_ id: String, _ refusal: LoadRefusal) {
        problems.set(id, refusal)
        changed(.refused(id, refusal))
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
        let shows = config.hostPath != nil && lists.developerOn == true
        let listed = shows ? lists.devStore?.modules.map(\.entry) ?? [] : []
        if listed != lists.dev { lists.dev = listed }
        let held = shows ? lists.devStore?.held ?? [] : []
        if held != lists.heldDev { lists.heldDev = held }
        updateWatch()
    }

    // Sets the list and keeps its save for waitForWrites. Each save ends once the newest list is
    // written, so the last one is enough to wait for.
    private func save(_ modules: [DevModule], in store: DevModuleStore) {
        lastSave = store.replace(modules)
    }

    private func opened(_ store: DevModuleStore) {
        guard lists.devStore == nil else { return }
        lists.devStore = store
        isOpen = true
        for case .incompatible(let incompatibility) in store.held.map(\.why) {
            _ = LoadRefusal.needsNewerBifrost(incompatibility).logged(to: core)
        }
        refreshList()
        changed(.opened)
        Task { await checkFolders() }
    }

    // The store once it's open, or nil in a build with no host.
    private func openedStore() async -> DevModuleStore? {
        if let store = lists.devStore { return store }
        guard let opening else { return nil }
        let store = await opening.value
        opened(store)
        return lists.devStore ?? store
    }
}

extension LoadRefusal {
    // Writes the Event log's line for a module this build can't run, which the refusal's own text
    // leaves out, and gives the refusal back.
    @MainActor
    func logged(to core: HeimdallCore?) -> LoadRefusal {
        if case .needsNewerBifrost(let incompatibility) = self {
            core?.links.records.record(incompatibility.record(.fitting(incompatibility.id)))
        }
        return self
    }
}
