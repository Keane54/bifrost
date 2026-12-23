import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

// What changed on the installed list, which the hub hears so it can start, restart or stop the
// module.
package enum InstalledChange: Sendable, Equatable {
    case added(String), replaced(String), removed(String)
}

// The installed modules: the record in installed.json, the version folders under
// Modules/installed, and the installs, updates and goings back that change them. An install asks
// in Heimdall's panel every time, then copies the two files into a version folder of their own
// and saves the record, and only once the record's on disk does the module count as installed and
// get what the user allowed. An update does the same with the version before kept for Go back,
// and the checks that find one read only the latest release and the repo's id, so they download
// nothing, and a module installed before Bifrost kept the id gets it from its next check. Only a
// build with the host makes one, and installed.json opens in the background as soon as it's made.
//
// An id belongs to one module at a time: an installed module and a dev module can't share one,
// as Heimdall keeps grants, storage and jobs by id alone, and only one install, update or going
// back of an id runs at a time.
@MainActor
@Observable
package final class InstalledModules {
    package private(set) var modules: [InstalledModule] = []
    // The entries of installed.json this build can't use, which nothing runs. Each keeps its id,
    // its folder, its data and what the user allowed until a Remove.
    package private(set) var held: [HeldModule] = []
    // Where each module stands with its updates, by id, for its row in Settings.
    package private(set) var updates: [String: UpdateState] = [:]

    // True when a dev module with the id is saved, whether Developer mode is on or off, which the
    // hub sets, so an install never takes a dev module's id.
    @ObservationIgnored package var isDevListed: @MainActor (String) -> Bool = { _ in false }
    // Waits until the dev modules' list has opened, which the hub sets, as isDevListed has nothing
    // to read before then. An install waits for it before it checks the id.
    @ObservationIgnored package var waitForDevList: @MainActor () async -> Void = {}
    // What the dev modules' list opened as, which the hub sets, so an install never takes an id
    // the list could have held.
    @ObservationIgnored var devListState: @MainActor () -> ModuleListState = { .whole }
    // Hears each module that's been added, replaced or removed, once the record's saved.
    @ObservationIgnored package var changed: @MainActor (InstalledChange) -> Void = { _ in }

    private let support: URL
    private let installer: ModuleInstaller
    private let core: HeimdallCore
    // The caps and the clock of the update checks.
    private let limits: InstallLimits
    private let clock: any Clock<Duration>
    private let log: @Sendable (String) -> Void
    private let opening: Task<InstalledModuleStore, Never>
    @ObservationIgnored private var store: InstalledModuleStore?
    // The ids with an install, update or going back under way, so a second one of the same
    // module waits for nothing and is called off.
    @ObservationIgnored private var busy: Set<String> = []
    // The ids whose new record is still saving. The store's list already holds it, so a Remove
    // meanwhile would save a list that could stand in for this one when the two saves merge,
    // and the install or update would think the file held a record it never did.
    @ObservationIgnored private var saving: Set<String> = []
    // Each Remove still under way, which an install of the same id waits for, so the Remove's
    // folder delete can't take the new version's folder.
    @ObservationIgnored private var removing: [String: Task<Void, Never>] = [:]
    // How many Removes of each id haven't finished, from the save of the record to Heimdall's
    // forget, so claims keeps the id until the last of them has. Each Remove's own task lowers
    // it as it ends, where removing is only cleared by a task after that.
    @ObservationIgnored private var removals: [String: Int] = [:]
    // The newest save of the record, which waitForWrites waits for.
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    // Each new record still saving, by id, together with what follows once the file holds it,
    // which for an install, an update or a going back is the module's grants. waitForWrites waits
    // for these, so a quit can't fall between the record reaching the disk and the grants.
    @ObservationIgnored private var commits: [String: Task<Void, Never>] = [:]
    // Each module's newer version this build can't run, by id, as the refusal that says so. It's
    // held apart from the row, which a check that fails for a passing reason, such as being
    // offline, replaces, so the same version isn't offered again once the check works, and the
    // Event log hears what it needs once. It lasts as long as this Bifrost, whose inventory is
    // what the version can't meet, and goes with a Remove.
    @ObservationIgnored private var heldIncompatible: [String: InstallRefusal] = [:]
    // The checks under way, which a second Check for updates waits for rather than starting its
    // own, and whether one asked for another round meanwhile, which runs once this one ends.
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private(set) var checkAgain = false
    // The checks a minute after the start and then every day, until stopAll.
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    // Reads the older version's folder for going back, with no inventory, as its files are held to
    // the record before its requires is held to the installer's inventory. A test can hold it, to
    // Remove the module while the read runs.
    @ObservationIgnored var folderRead: @Sendable (URL) async -> Result<ModuleFiles, LoadRefusal> =
        { await ModuleFolder.read($0, limits: .standard, inventory: nil) }
    // Runs once a record save has landed and before what follows it, such as the grants. A test
    // can hold it, to quit in that gap.
    @ObservationIgnored var recordSaved: @MainActor () async -> Void = {}

    // support is the folder that holds Modules. Every line of log goes to the Event log.
    package convenience init(
        support: URL, installer: ModuleInstaller, core: HeimdallCore, limits: InstallLimits,
        clock: any Clock<Duration>, storeLog: any StoreLog = SystemStoreLog(),
        log: @escaping @Sendable (String) -> Void
    ) {
        self.init(
            support: support, installer: installer, core: core, limits: limits, clock: clock,
            storeLog: storeLog, log: log, steps: .system)
    }

    // The same, with the steps of installed.json's safe write, which a test can make fail.
    init(
        support: URL, installer: ModuleInstaller, core: HeimdallCore, limits: InstallLimits,
        clock: any Clock<Duration>, storeLog: any StoreLog = SystemStoreLog(),
        log: @escaping @Sendable (String) -> Void, steps: WriteSteps
    ) {
        self.support = support
        self.installer = installer
        self.core = core
        self.limits = limits
        self.clock = clock
        self.log = log
        let inventory = installer.inventory
        let opening = Task {
            await InstalledModuleStore.open(
                folder: support, inventory: inventory, log: storeLog, steps: steps)
        }
        self.opening = opening
        Task { [weak self] in
            let store = await opening.value
            self?.opened(store)
        }
    }

    // Waits until installed.json has opened and the version folders have been tidied.
    package func waitForOpen() async {
        _ = await openedStore()
    }

    // The installed modules as the hub and Heimdall's core run them, each from its current
    // version's folder.
    package var entries: [ModuleEntry] {
        modules.map { $0.entry(support: support) }
    }

    // The installed module of the id as the hub runs it, or nil.
    package func entry(_ id: String) -> ModuleEntry? {
        modules.first { $0.id == id }?.entry(support: support)
    }

    // True while the id is installed or held, or an install, update or going back of it is under
    // way, even one whose record is still saving, which modules doesn't show yet, so a dev Load
    // never takes the id. A Remove that hasn't finished forgetting the module claims it too, as its
    // forget would take whatever a Load had been given, and a save that fails puts the module
    // back. It's false for everything until installed.json has opened, so wait for that first.
    package func claims(_ id: String) -> Bool {
        busy.contains(id) || saving.contains(id) || removals[id] != nil
            || store?.modules.contains { $0.id == id } == true
            || store?.held.contains { $0.id == id } == true
    }

    // What installed.json opened as. Unless it's whole, claims can't be relied on.
    var listState: ModuleListState { store?.state ?? .whole }

    // Reads the latest release of the repo the user typed and checks its files, ready for
    // install. progress hears each step as it starts, for the install dialog to show.
    package func prepareFromRelease(
        _ input: String, progress: @escaping @Sendable (ReleaseStep) -> Void = { _ in }
    ) async -> Result<PreparedInstall, InstallRefusal> {
        guard let repo = GitHubRepo.parse(input) else { return .failure(.release(.notARepo)) }
        // A repo that's already installed is refused before GitHub hears anything, which saves
        // the user the wait and the downloads. The id only comes with the manifest, so it's
        // checked once the files are in, and install checks both again under its slot.
        let store = await openedStore()
        if let installed = store.modules.first(where: { Self.sameRepo($0.source, .github(repo)) })
        {
            return .failure(.alreadyInstalled(installed.id))
        }
        let prepared: PreparedInstall
        switch await installer.fromRelease(repo, progress: progress) {
        case .failure(let refusal): return .failure(logged(refusal))
        case .success(let value): prepared = value
        }
        if let refusal = taken(prepared, in: store) { return .failure(refusal) }
        return .success(prepared)
    }

    // Reads the two files from the folder and installs them.
    package func installFromFolder(_ folder: URL) async -> InstallRefusal? {
        switch await installer.fromFolder(folder) {
        case .failure(let refusal): return logged(refusal)
        case .success(let prepared): return await install(prepared)
        }
    }

    // Installs the module once the user allows it, and nil means it's in. The list can change
    // while the user answers, so the id is checked before the approval, again after it and once
    // more after the files are copied, and nothing's granted until the record is saved. Anything
    // Heimdall still keeps for the id is left over from a Remove that didn't finish, so it's
    // forgotten before the question, and the module asks for everything and starts empty, though
    // with either list lost it keeps what the id stored, as that could be this very module's. A
    // record the store never saves, such as a later Bifrost's, refuses it before anything's
    // asked or written, as the module could never count as installed, and so does a list of dev
    // modules that can't be read (taken).
    package func install(_ prepared: PreparedInstall) async -> InstallRefusal? {
        let manifest = prepared.files.manifest
        let id = manifest.id
        // The slot comes first, so a second install's forget can't cancel this one's approval.
        guard busy.insert(id).inserted else { return .busy }
        defer { busy.remove(id) }
        let store = await openedStore()
        guard store.state != .closed else { return .couldntSave }
        await waitForDevList()
        await removing[id]?.value
        if let refusal = taken(prepared, in: store) { return refusal }
        await core.forget(id, keepingStorage: store.state == .lost || devListState() == .lost)
        // The entry an install asks with has no folder yet, and never starts.
        let entry = ModuleEntry(
            manifest: manifest, folder: "", codeSha256: prepared.files.codeSha256,
            manifestSha256: prepared.files.manifestSha256, origin: .installed(prepared.source))
        let outcome = await core.ask(entry, kind: .install)
        if let refusal = taken(prepared, in: store) { return refusal }
        let choice: PermissionChoice
        switch outcome {
        case .allowed(let given): choice = given
        case .denied: return .notAllowed
        case .cancelled: return .cancelled
        }
        let folder: String
        switch await InstallFolders.stage(prepared.files, id: id, in: support) {
        case .failure(let refusal): return refusal
        case .success(let name): folder = name
        }
        if let refusal = taken(prepared, in: store) {
            // No record names the version folder that's just gone in, so it goes again.
            if !store.modules.contains(where: { $0.id == id }) {
                await InstallFolders.remove(id: id, in: support)
            }
            return refusal
        }
        let module = InstalledModule(
            id: id, manifest: manifest, source: prepared.source, repoID: prepared.repoID,
            current: InstalledVersion(
                version: manifest.version, tag: prepared.tag, commit: prepared.commit,
                manifestSha256: prepared.files.manifestSha256,
                codeSha256: prepared.files.codeSha256, folder: folder, installedAt: Self.now()),
            previous: nil, tags: Self.tags(prepared))
        // The store holds the module while it saves, so nothing else can take the id, but the
        // list only shows it, and the module only gets what the user allowed, once the file
        // names it.
        let saved = await saveRecord(store.modules + [module], for: id, in: store) { [self] in
            modules = store.modules
            core.allow(entry, choice: choice)
        }
        guard saved else {
            // The file doesn't name the module, so it comes off the store's list again, if the
            // save got as far as putting it there, and gets nothing. Its version folder is left
            // to the next open's tidy, which goes by what the file names.
            if store.modules.contains(where: { $0.id == id }) {
                save(store.modules.filter { $0.id != id }, in: store)
            }
            modules = store.modules
            return .couldntSave
        }
        log("\(id): Installed \(manifest.version.text) from \(prepared.source.shown).")
        for line in manifest.unavailableLines() { log(line) }
        changed(.added(id))
        return nil
    }

    // Takes the module off the list and saves the record. Once the file no longer names it,
    // Heimdall forgets the module's grants, storage and jobs, which also answers a waiting update
    // approval No, and its version folders go. A save that fails puts the module back, with
    // everything it had, as the file still names it. Only a module the file already names can
    // go, so an install that's still saving isn't one, and a Remove while the module's new
    // record saves does nothing. An entry this build can't use goes the same way, as nothing here
    // reads its manifest. True when the Remove went ahead.
    @discardableResult
    package func remove(_ id: String) -> Bool {
        if let store, !saving.contains(id), store.held.contains(where: { $0.id == id }) {
            let written = tracked(store.removeHeld(id))
            held = store.held
            forget(id, after: written) { [self] in held = store.held }
            return true
        }
        guard let store, !saving.contains(id),
            let module = modules.first(where: { $0.id == id }),
            let index = store.modules.firstIndex(where: { $0.id == id })
        else { return false }
        let written = save(store.modules.filter { $0.id != id }, in: store)
        modules = store.modules
        updates[id] = nil
        heldIncompatible[id] = nil
        forget(id, after: written) { [self] in putBack(module, at: index, in: store) }
        return true
    }

    // The rest of a Remove: once the file no longer names the module, what Heimdall keeps for it
    // goes and then its version folders, and a save that failed calls undo instead.
    private func forget(
        _ id: String, after written: Task<Bool, Never>, undo: @escaping @MainActor () -> Void
    ) {
        removals[id, default: 0] += 1
        let previous = removing[id]
        let work = Task {
            defer {
                removals[id, default: 1] -= 1
                if removals[id] == 0 { removals[id] = nil }
            }
            await previous?.value
            guard await written.value else {
                undo()
                return
            }
            await core.forget(id)
            await InstallFolders.remove(id: id, in: support)
            changed(.removed(id))
        }
        removing[id] = work
        Task {
            await work.value
            if removing[id] == work { removing[id] = nil }
        }
    }

    // Waits until every Remove has finished, every install, update or going back whose record
    // was saving has given the module its grants, installed.json holds the newest record and
    // Heimdall's store holds those grants, so a quit keeps them.
    package func waitForWrites() async {
        for task in removing.values { await task.value }
        for task in commits.values { await task.value }
        await lastSave?.value
        await core.waitForWrites()
    }

    // MARK: Updates

    // Checks every installed module for an update, one after another, and puts what each found
    // in updates. A GitHub module's check reads the latest release, the repo's numeric id and,
    // when the tag is one the user approved before, the commit it points at, and a folder
    // module's check reads its folder again, so nothing's downloaded. A check that couldn't read
    // its source says why in the Event log, once for each reason however many modules hit it,
    // and a folder install's folder that has gone says nothing. A call while a round runs asks
    // for one more round once it ends, as the running one read the list before a module
    // installed since, and waits for that, however many calls asked for it.
    package func checkForUpdates() async {
        guard !stopped else { return }
        if let checking {
            checkAgain = true
            await checking.value
            return
        }
        // The task clears checking itself as the last round ends, with nothing in between, so a
        // call can't wait for a task that has already finished and miss its round.
        let work = Task {
            repeat {
                checkAgain = false
                await checkEach()
            } while checkAgain && !stopped && !Task.isCancelled
            checkAgain = false
            checking = nil
        }
        checking = work
        await work.value
    }

    // Updates the module to what its source offers now, once the user says Update, and nil means
    // it's on the new version. The release and the repo's id are read and held to the record as a
    // check does, so a repo that's now another one is refused before anything's downloaded, then
    // downloaded and checked as an install does, and the approval shows both versions and the
    // release's notes. After the answer the tag has to point where it did before, and only then
    // do the files go in and the record save the new version as current and the old one as
    // previous, which drops the version before that and its folder. A refusal at any step leaves
    // the record as it was and says why on the row, as an Update pressed in the title bar has
    // nowhere else to show it, and Not now on a version that asks for more leaves the row saying
    // so.
    package func update(_ id: String) async -> InstallRefusal? {
        // Another operation on the module is running, which the row says rather than doing
        // nothing.
        guard busy.insert(id).inserted else {
            guard let module = installed(id) else { return .busy }
            return failed(.busy, module)
        }
        defer { busy.remove(id) }
        let store = await openedStore()
        guard let module = installed(id) else { return .cancelled }
        let old = module.current.version
        let offer: Offer
        switch await look(at: module) {
        case .failed(let refusal):
            return failed(refusal, module)
        case .refused(let refusal):
            if installed(id) == module { updates[id] = .refused(refusal) }
            return refusal
        case .nothing:
            // The folder it came from has gone or no longer holds the module, so there's nothing
            // to update to and nothing to say, and the row goes back to no update state, as a
            // check would leave it.
            if installed(id) == module { updates[id] = nil }
            return .cancelled
        case .incompatible(let incompatibility):
            return incompatible(incompatibility, module)
        case .offers(let found, let version):
            guard version > old else {
                if installed(id) == module { updates[id] = .upToDate }
                return .notNewer(new: version.text, installed: old.text)
            }
            offer = found
        }
        let prepared: PreparedInstall
        switch offer {
        case .folder(let read):
            prepared = read
        case .release(let release, let repo, let repoID):
            switch await installer.prepare(release, from: repo, repoID: repoID) {
            case .failure(.load(.needsNewerBifrost(let incompatibility))):
                return incompatible(incompatibility, module)
            case .failure(let refusal): return failed(refusal, module)
            case .success(let downloaded): prepared = downloaded
            }
        }
        // A tag the record already approved has to give the commit it gave then, as the check
        // read it before the download and this commit came after, so a tag that moved between
        // the two is never recorded as approved.
        if let tag = prepared.tag, let approved = module.tags[tag], approved != prepared.commit {
            if installed(id) == module { updates[id] = .refused(.tagMoved(tag)) }
            return .tagMoved(tag)
        }
        let manifest = prepared.files.manifest
        // A manifest with another id is another module from the same source, so it can't stand
        // in for this one.
        guard manifest.id == id else {
            if installed(id) == module { updates[id] = .refused(.differentID(manifest.id)) }
            return .differentID(manifest.id)
        }
        guard installed(id) == module else { return .cancelled }
        let entry = ModuleEntry(
            manifest: manifest, folder: "", codeSha256: prepared.files.codeSha256,
            manifestSha256: prepared.files.manifestSha256, origin: .installed(module.source))
        // The approval names the module as the user installed it, as the release may rename it.
        let info = UpdateInfo(
            from: old.text, notes: prepared.notes, fromName: module.manifest.name)
        let outcome = await core.ask(entry, kind: .update, update: info)
        guard installed(id) == module else { return .cancelled }
        let choice: PermissionChoice
        switch outcome {
        case .allowed(let given):
            choice = given
            core.takeAway(choice, asked: entry)
        case .denied:
            // Not now keeps the old version. One that asks for more says so on the row, and one
            // that doesn't stays on offer.
            let more = core.unapproved(in: manifest).count
            updates[id] =
                more > 0
                ? .needsAllow(version: manifest.version.text, count: more)
                : .available(version: manifest.version.text)
            return .cancelled
        case .cancelled:
            return .cancelled
        }
        if let refusal = await tagMoved(prepared, of: module) { return refusal }
        let folder: String
        switch await InstallFolders.stage(prepared.files, id: id, in: support) {
        case .failure(let refusal): return failed(refusal, module)
        case .success(let name): folder = name
        }
        guard installed(id) == module else {
            // A Remove took the module while the files went in, so no record names the new
            // folder and it goes again.
            if folder != module.current.folder, folder != module.previous?.folder {
                await InstallFolders.remove(version: folder, id: id, in: support)
            }
            return .cancelled
        }
        var tags = module.tags
        if let tag = prepared.tag, let commit = prepared.commit { tags[tag] = commit }
        // A module installed before Bifrost kept the repo's id takes the one this update read.
        let updated = InstalledModule(
            id: id, manifest: manifest, source: module.source,
            repoID: prepared.repoID ?? module.repoID,
            current: InstalledVersion(
                version: manifest.version, tag: prepared.tag, commit: prepared.commit,
                manifestSha256: prepared.files.manifestSha256,
                codeSha256: prepared.files.codeSha256, folder: folder, installedAt: Self.now()),
            previous: module.current, tags: newest(tags))
        guard await swapRecord(module, for: updated, in: store, allowing: (entry, choice)) else {
            return failed(.couldntSave, module)
        }
        updates[id] = .upToDate
        core.links.records.worked(.updating(id))
        log("\(id): Updated from \(old.text) to \(manifest.version.text).")
        for line in manifest.unavailableLines(after: module.manifest) { log(line) }
        changed(.replaced(id))
        // No record names the version before the old one now, so its folder goes.
        if let dropped = module.previous?.folder, dropped != folder,
            dropped != module.current.folder
        {
            await InstallFolders.remove(version: dropped, id: id, in: support)
        }
        return nil
    }

    // Swaps the module's current version with the one before it, and nil means it's on the
    // older version. Only an older version counts (InstalledModule.olderVersion), as going
    // "back" to the newer one it left would skip the update's checks. The older folder is read
    // and both hashes checked against the record first, and files that changed refuse it with
    // nothing changed. It asks as a Reload does, marking only what the older manifest asks for
    // that the user hasn't allowed, and not at all when that's nothing, as the user has run this
    // version before. Both folders stay, so Update can go forward again, and the row offers the
    // version it left.
    package func goBack(_ id: String) async -> InstallRefusal? {
        guard busy.insert(id).inserted else { return .busy }
        defer { busy.remove(id) }
        let store = await openedStore()
        guard let module = installed(id), let previous = module.olderVersion else {
            return .cancelled
        }
        let path = InstallFolders.path(id: id, folder: previous.folder, in: support)
        let read = await folderRead(URL(filePath: path, directoryHint: .isDirectory))
        // A Remove while the folder was read has forgotten the module, so there's nothing to ask
        // and nothing to refuse.
        guard installed(id) == module else { return .cancelled }
        if case .failure(.later(let files)) = read,
            files.manifestSha256 == previous.manifestSha256,
            files.codeSha256 == previous.codeSha256, files.manifest.id == id,
            files.manifest.version == previous.version
        {
            // The copy the record pins, with a manifest only a later Bifrost can read in full.
            let refusal = installer.inventory.refusal(of: files.manifest)
            guard case .needsNewerBifrost(let incompatibility) = refusal else {
                return .load(refusal)
            }
            note(incompatibility)
            return .goBackNeedsNewerBifrost(incompatibility)
        }
        guard case .success(let files) = read, files.manifestSha256 == previous.manifestSha256,
            files.codeSha256 == previous.codeSha256, files.manifest.id == id,
            files.manifest.version == previous.version
        else { return .olderCopyDamaged }
        // The older copy is the one the record pins, so now its requires is held to this build,
        // and one this build can't meet leaves the version that runs as it is.
        if let incompatibility = installer.inventory.incompatibility(of: files.manifest) {
            note(incompatibility)
            return .goBackNeedsNewerBifrost(incompatibility)
        }
        let entry = ModuleEntry(
            manifest: files.manifest, folder: path, codeSha256: files.codeSha256,
            manifestSha256: files.manifestSha256, origin: .installed(module.source))
        guard case .allowed(let choice) = await core.ask(entry, kind: .reload),
            installed(id) == module
        else { return .cancelled }
        core.takeAway(choice, asked: entry)
        let back = InstalledModule(
            id: id, manifest: files.manifest, source: module.source, repoID: module.repoID,
            current: previous, previous: module.current, tags: module.tags)
        guard await swapRecord(module, for: back, in: store, allowing: (entry, choice)) else {
            return .couldntSave
        }
        updates[id] = offered(after: back, left: module.current.version)
        log("\(id): Went back to \(previous.version.text).")
        for line in files.manifest.unavailableLines(after: module.manifest) { log(line) }
        changed(.replaced(id))
        return nil
    }

    // Checks for updates a minute after installed.json opens, then every day while Bifrost runs,
    // on the clock it was given, until stopAll. A second call changes nothing.
    package func startChecking() {
        guard schedule == nil, !stopped else { return }
        let (clock, first, every) = (clock, limits.firstCheck, limits.checkEvery)
        schedule = Task { [weak self] in
            await self?.waitForOpen()
            var wait = first
            while true {
                do { try await clock.sleep(for: wait) } catch { return }
                guard let self, !Task.isCancelled else { return }
                await self.checkForUpdates()
                wait = every
            }
        }
    }

    // Stops the checks as Bifrost quits: the schedule ends, a check under way is called off and
    // nothing starts another, and no record save starts after it (saveRecord).
    package func stopAll() {
        stopped = true
        schedule?.cancel()
        schedule = nil
        checking?.cancel()
    }

    // MARK: Private

    // What a module's source offers, as a check reads it: a GitHub release with nothing
    // downloaded yet and the repo's id as GitHub gives it now, or the two files read again from a
    // folder install's folder.
    private enum Offer {
        case release(ReleaseInfo, GitHubRepo, repoID: Int)
        case folder(PreparedInstall)
    }

    // What a check found: a version on offer, a release Bifrost won't use, a source it couldn't
    // read, nothing at all, which a folder install whose folder has gone finds, or a folder's
    // version that requires capability revisions this build doesn't have.
    private enum Look {
        case offers(Offer, ModuleVersion)
        case refused(InstallRefusal)
        case failed(InstallRefusal)
        case nothing
        case incompatible(Incompatibility)
    }

    // The module of the id as the file names it.
    private func installed(_ id: String) -> InstalledModule? {
        modules.first { $0.id == id }
    }

    // The check of each module on the list. A module whose record changed while the checks ran,
    // or whose state an update or a going back set meanwhile, keeps what that gave it, as it's
    // newer than the check's answer. While its check runs a module keeps what was on offer, so
    // Update doesn't leave its title bar in the meantime, and a check that fails for a passing
    // reason, such as GitHub being out of reach, keeps it afterwards too, with why. A version the
    // user said Not now to keeps its count of new permissions while it's still the one on offer,
    // even after an update of it failed. A module whose source offers nothing at all, such as a
    // folder install whose folder has gone, goes back to no state, which drops any offer. The
    // Event log line has no id, as it goes once for each reason however many modules met it. A
    // module installed before Bifrost kept the repo's id gets the one the check read, once the
    // release has passed every check (pin).
    private func checkEach() async {
        _ = await openedStore()
        let before = updates
        let listed = modules.map(\.id)
        for id in listed { updates[id] = .checking(offer: updates[id]?.offer) }
        var said: Set<String> = []
        for id in listed {
            guard !Task.isCancelled else { return }
            guard let module = installed(id), case .checking? = updates[id] else { continue }
            let (checked, repoID) = await check(module)
            var state = checked
            guard installed(id) == module, case .checking(let offer)? = updates[id] else {
                continue
            }
            if case .available(let offered)? = state,
                case .needsAllow(let asked, let count)? = before[id]?.offer, asked == offered
            {
                state = .needsAllow(version: asked, count: count)
            }
            // A version this build can't run stays refused while it's the one on offer, even
            // after a check that failed for a passing reason in between, so it isn't offered
            // again until a Bifrost that can run it starts, and the Event log hears what it needs
            // once, when it's first found.
            if case .available(let offered)? = state, let held = heldIncompatible[id],
                case .updateNeedsNewerBifrost(let refused, let kept) = held,
                refused.version.text == offered, kept == module.current.version.text
            {
                state = .refused(held)
            }
            if case .refused(let refusal)? = state,
                case .updateNeedsNewerBifrost(let incompatibility, _) = refusal
            {
                if heldIncompatible[id] != refusal { note(incompatibility) }
                heldIncompatible[id] = refusal
            }
            if case .failed(let refusal)? = state {
                state = Self.failure(refusal, keeping: offer)
                if let reason = refusal.text, said.insert(reason).inserted {
                    core.links.records.record(
                        LogRecord(
                            .moduleUpdates, .warning, fault: .outside,
                            "Bifrost couldn't look for updates of your modules.", why: reason,
                            next: "Bifrost tries again by itself."))
                }
            }
            updates[id] = state
            switch state {
            case .available, .upToDate: core.links.records.worked(.updating(id))
            default: break
            }
            if let repoID, module.repoID == nil { await pin(module, to: repoID) }
        }
        if said.isEmpty && !listed.isEmpty { core.links.records.worked(.moduleUpdates) }
    }

    // What the check of one module puts on its row, or nil for nothing at all, and the repo's id
    // when the check read one and the release passed every check.
    private func check(_ module: InstalledModule) async -> (state: UpdateState?, repoID: Int?) {
        switch await look(at: module) {
        case .failed(let refusal): return (.failed(refusal), nil)
        case .refused(let refusal): return (.refused(refusal), nil)
        case .nothing: return (nil, nil)
        case .incompatible(let incompatibility):
            let current = module.current.version
            guard incompatibility.version > current else { return (.upToDate, nil) }
            let refusal = InstallRefusal.updateNeedsNewerBifrost(
                incompatibility, installed: current.text)
            return (.refused(refusal), nil)
        case .offers(let offer, let version):
            let state: UpdateState =
                version > module.current.version ? .available(version: version.text) : .upToDate
            guard case .release(_, _, let repoID) = offer else { return (state, nil) }
            return (state, repoID)
        }
    }

    // Records the repo id a check read for a module installed before Bifrost kept one, which
    // trusts the repo as it is now, as the install did (user decision, 2026-12-09). A check that
    // refused the release, such as one whose tag moved, never gets here, as that's a sign the repo
    // isn't what was installed. It only goes ahead while nothing else is changing the module, and
    // holds the module's slot while the record saves, so an update or a going back can't start
    // from the record it replaces. A save that fails leaves the record as it was, for the next
    // check to try again.
    private func pin(_ module: InstalledModule, to repoID: Int) async {
        let id = module.id
        guard let store, installed(id) == module, busy.insert(id).inserted else { return }
        defer { busy.remove(id) }
        var pinned = module
        pinned.repoID = repoID
        _ = await swapRecord(module, for: pinned, in: store)
    }

    // Reads what the module's source offers now and holds it to the record. The repo's numeric id
    // is read after the release and before the tag, and has to be the one the record keeps, so a
    // repo that's now another one under the same name is refused before its tag or files are
    // read, while a record from before Bifrost kept the id takes the repo as it is now. A tag the
    // user approved has to point at the commit it did then, and the release of a version the
    // record keeps has to have that version's files, as GitHub's digests are each file's SHA-256.
    // A folder that now holds another module offers nothing this one can update to. A folder
    // install's folder that has gone, can't be read or no longer holds both files offers
    // nothing either and says nothing, as Bifrost runs its own copy, which the folder picker
    // tells the user, and deleting the folder afterwards is natural. A manifest that's there
    // but wrong is the author's mistake, and still says why.
    private func look(at module: InstalledModule) async -> Look {
        switch module.source {
        case .folder(let path):
            switch await installer.fromFolder(URL(filePath: path, directoryHint: .isDirectory)) {
            case .failure(.load(.folderGone)), .failure(.load(.unreadable)),
                .failure(.load(.noManifest)), .failure(.load(.noCode)):
                return .nothing
            case .failure(.load(.needsNewerBifrost(let incompatibility))):
                guard incompatibility.id == module.id else {
                    return .refused(.differentID(incompatibility.id))
                }
                return .incompatible(incompatibility)
            case .failure(let refusal):
                return .failed(refusal)
            case .success(let prepared):
                let manifest = prepared.files.manifest
                guard manifest.id == module.id else { return .refused(.differentID(manifest.id)) }
                return .offers(.folder(prepared), manifest.version)
            }
        case .github(let repo):
            let release: ReleaseInfo
            switch await installer.latestRelease(repo) {
            case .failure(let refusal): return .failed(refusal)
            case .success(let latest): release = latest
            }
            let repoID: Int
            switch await installer.repoID(repo) {
            case .failure(let refusal): return .failed(refusal)
            case .success(let found): repoID = found
            }
            if let kept = module.repoID, kept != repoID { return .refused(.release(.repoChanged)) }
            if let approved = module.tags[release.tag] {
                switch await installer.commit(of: release.tag, in: repo) {
                case .failure(let refusal): return .failed(refusal)
                case .success(let commit) where commit != approved:
                    return .refused(.tagMoved(release.tag))
                case .success: break
                }
            }
            let kept = [module.current] + (module.previous.map { [$0] } ?? [])
            if let version = kept.first(where: { $0.tag == release.tag }),
                version.manifestSha256 != release.manifest.sha256
                    || version.codeSha256 != release.code.sha256
            {
                return .refused(.filesChanged(release.tag))
            }
            return .offers(.release(release, repo, repoID: repoID), release.version)
        }
    }

    // The update's tag read again after the user's answer, which has to give the commit it gave
    // before the approval, so a tag moved meanwhile puts nothing in. A folder install has no tag.
    private func tagMoved(_ prepared: PreparedInstall, of module: InstalledModule) async
        -> InstallRefusal?
    {
        guard case .github(let repo) = module.source, let tag = prepared.tag,
            let commit = prepared.commit
        else { return nil }
        switch await installer.commit(of: tag, in: repo) {
        case .failure(let refusal):
            return failed(refusal, module)
        case .success(let now) where now != commit:
            if installed(module.id) == module { updates[module.id] = .refused(.tagMoved(tag)) }
            return .tagMoved(tag)
        case .success:
            return installed(module.id) == module ? nil : .cancelled
        }
    }

    // An update whose version requires capability revisions this build doesn't have. Another id
    // is another module, as for any update, a version that isn't newer is nothing to update to,
    // and a newer one stays on the row as refused, which the checks keep while it's the version
    // on offer (checkEach). The installed version keeps its folder, record, grants and storage,
    // and the Event log says what the new one needs.
    private func incompatible(_ incompatibility: Incompatibility, _ module: InstalledModule)
        -> InstallRefusal
    {
        let id = module.id
        let old = module.current.version
        let refusal: InstallRefusal
        if incompatibility.id != id {
            refusal = .differentID(incompatibility.id)
        } else if incompatibility.version <= old {
            if installed(id) == module { updates[id] = .upToDate }
            return .notNewer(new: incompatibility.version.text, installed: old.text)
        } else {
            refusal = .updateNeedsNewerBifrost(incompatibility, installed: old.text)
            note(incompatibility)
            if installed(id) == module { heldIncompatible[id] = refusal }
        }
        if installed(id) == module { updates[id] = .refused(refusal) }
        return refusal
    }

    // An update or an older version that doesn't fit says nothing about the version that runs, so
    // it isn't the task of the module's start.
    private func note(_ incompatibility: Incompatibility, isUpdate: Bool = true) {
        let id = incompatibility.id
        core.links.records.record(
            incompatibility.record(isUpdate ? .updating(id) : .fitting(id)))
    }

    // Writes the Event log's line for a module this build can't run, which an install's refusal
    // doesn't show, and gives the refusal back.
    private func logged(_ refusal: InstallRefusal) -> InstallRefusal {
        if case .load(.needsNewerBifrost(let incompatibility)) = refusal {
            note(incompatibility, isUpdate: false)
        }
        return refusal
    }

    // An update that couldn't go ahead puts why on the module's row, unless the record changed
    // meanwhile, and gives the refusal back. Only a refusal with a text counts, as a cancel says
    // nothing. Reading the release, downloading and checking its files, reading the tag again
    // and saving all end here, so the refusal can be a passing one, such as GitHub being out of
    // reach or a save that didn't work, or one that says the release or folder itself is wrong,
    // such as a manifest with no codeSha256 or a repo that's gone. A passing one keeps a version
    // still on offer when it lands, with Update to try again, and any other takes the offer away,
    // as every press would meet it again. An offer a check took away meanwhile, such as a tag
    // that moved, doesn't come back, and nor does one a running check only kept, as that check's
    // answer could still take it away.
    private func failed(_ refusal: InstallRefusal, _ module: InstalledModule) -> InstallRefusal {
        guard refusal.text != nil, installed(module.id) == module else { return refusal }
        let offer: UpdateState? =
            switch updates[module.id] {
            case .checking?, nil: nil
            case let state?: state.offer
            }
        updates[module.id] = Self.failure(refusal, keeping: offer)
        return refusal
    }

    // What a failed check or update leaves on the row: the offer with why for a passing refusal
    // while there's an offer, else why alone.
    private static func failure(_ refusal: InstallRefusal, keeping offer: UpdateState?)
        -> UpdateState
    {
        guard refusal.isPassing, let offer else { return .failed(refusal) }
        return .retry(refusal, offer: offer)
    }

    // Saves the record with the module's new form in place of the old, and once the file holds
    // it shows it and gives the module what the user allowed, when they were asked. A save
    // that fails puts the old form back on the store's list, as the file still names it, and
    // leaves the new version's folder to the next open's tidy, as an install leaves its own.
    private func swapRecord(
        _ old: InstalledModule, for new: InstalledModule, in store: InstalledModuleStore,
        allowing: (entry: ModuleEntry, choice: PermissionChoice)? = nil
    ) async -> Bool {
        let list = store.modules.map { $0.id == old.id ? new : $0 }
        let saved = await saveRecord(list, for: old.id, in: store) { [self] in
            modules = modules.map { $0.id == old.id ? new : $0 }
            if let allowing { core.allow(allowing.entry, choice: allowing.choice) }
        }
        guard saved else {
            // Only a save that began put the unsaved form on the store's list, so that's what this
            // looks for, as one a quit stopped before it began left the list as it was.
            if store.modules.contains(new) {
                save(store.modules.map { $0.id == old.id ? old : $0 }, in: store)
            }
            // Another operation may have copied the unsaved form while the save ran.
            modules = modules.map { $0.id == old.id ? old : $0 }
            return false
        }
        return true
    }

    // What the row offers once the module has gone back: the version it left, or a newer one a
    // check had found, whichever is newer, or nothing until the next check when neither is newer
    // than the version it's on now.
    private func offered(after module: InstalledModule, left: ModuleVersion) -> UpdateState? {
        let found = updates[module.id]?.offeredVersion.flatMap(ModuleVersion.parse)
        let newest = [left, found].compactMap { $0 }.filter { $0 > module.current.version }.max()
        return newest.map { .available(version: $0.text) }
    }

    // The approved tags the record keeps: the newest by the versions they name, as many as the
    // caps allow. Every tag named its version when the user approved it, so one that somehow
    // doesn't counts as the oldest, and two tags of one version keep the same order every time.
    private func newest(_ tags: [String: String]) -> [String: String] {
        guard tags.count > limits.keptTags else { return tags }
        let kept = Set(tags.keys.sorted(by: Self.isNewer(_:than:)).prefix(limits.keptTags))
        return tags.filter { kept.contains($0.key) }
    }

    private static func isNewer(_ one: String, than other: String) -> Bool {
        switch (ModuleVersion.fromTag(one), ModuleVersion.fromTag(other)) {
        case (let first?, let second?) where first != second: first > second
        case (.some, nil): true
        case (nil, .some): false
        default: one < other
        }
    }

    // Why the module can't go in: an installed module already has its id or comes from the same
    // repo, which GitHub reads whatever its case, or a dev module has its id, or could have it, as
    // the list of them can't be read.
    private func taken(_ prepared: PreparedInstall, in store: InstalledModuleStore)
        -> InstallRefusal?
    {
        let id = prepared.files.manifest.id
        if store.held.contains(where: { $0.id == id }) { return .alreadyInstalled(id) }
        let installed =
            store.modules.first { $0.id == id }
            ?? store.modules.first { Self.sameRepo($0.source, prepared.source) }
        if let installed { return .alreadyInstalled(installed.id) }
        if isDevListed(id) { return .load(.duplicate(id)) }
        return devListState() == .closed ? .load(.loadedListUnreadable) : nil
    }

    private static func sameRepo(_ one: InstallSource, _ other: InstallSource) -> Bool {
        guard case .github(let first) = one, case .github(let second) = other else { return false }
        return first.path.lowercased() == second.path.lowercased()
    }

    // The tag the user approved with the commit it pointed at, for a GitHub install.
    private static func tags(_ prepared: PreparedInstall) -> [String: String] {
        guard let tag = prepared.tag, let commit = prepared.commit else { return [:] }
        return [tag: commit]
    }

    // Now, in whole milliseconds since 1970.
    private static func now() -> Int {
        Int((Date().timeIntervalSince1970 * 1_000).rounded(.down))
    }

    // Sets the store's list and saves it, and waitForWrites waits for the save. The task gives
    // whether the file holds the list. The caller decides when modules shows it.
    @discardableResult
    private func save(_ list: [InstalledModule], in store: InstalledModuleStore)
        -> Task<Bool, Never>
    {
        tracked(store.save(list))
    }

    // The save, which waitForWrites waits for too.
    private func tracked(_ saving: Task<Bool, Never>) -> Task<Bool, Never> {
        let previous = lastSave
        lastSave = Task {
            await previous?.value
            _ = await saving.value
        }
        return saving
    }

    // Saves the list holding the module's new record and gives whether the file holds it, with
    // the id marked as saving meanwhile so a Remove leaves it alone. landed runs once the file
    // holds it, in the first turn after the save ends rather than the same one, so the save and
    // landed together make the id's commit, which waitForWrites waits for, and a quit in that
    // gap still waits for the grants landed gives. The id stays marked until the caller has the
    // result, so a Remove can't come in between.
    //
    // Once a quit has begun (stopAll) nothing new saves, as the quit's wait has already looked
    // for commits and wouldn't wait for it, and the result is false. An update or a going back
    // that only gets here then, say one still reading its tag or staging its files, keeps its
    // old record, so when Bifrost starts again the module is on the version it was on with what
    // the user allowed for that one, and an install never counts. Either way a version folder it
    // staged goes at that start's tidy.
    private func saveRecord(
        _ list: [InstalledModule], for id: String, in store: InstalledModuleStore,
        landed: @escaping @MainActor () -> Void = {}
    ) async -> Bool {
        guard !stopped else { return false }
        saving.insert(id)
        defer { saving.remove(id) }
        let written = save(list, in: store)
        let work = Task {
            guard await written.value else { return false }
            await recordSaved()
            landed()
            return true
        }
        let commit = Task { _ = await work.value }
        commits[id] = commit
        defer { if commits[id] == commit { commits[id] = nil } }
        return await work.value
    }

    // Puts a module whose Remove didn't save back where it was on the list.
    private func putBack(_ module: InstalledModule, at index: Int, in store: InstalledModuleStore)
    {
        guard !store.modules.contains(where: { $0.id == module.id }) else { return }
        var list = store.modules
        list.insert(module, at: min(index, list.count))
        save(list, in: store)
        modules = store.modules
    }

    private func opened(_ store: InstalledModuleStore) {
        guard self.store == nil else { return }
        self.store = store
        modules = store.modules
        held = store.held
        for case .incompatible(let incompatibility) in held.map(\.why) {
            note(incompatibility, isUpdate: false)
        }
    }

    private func openedStore() async -> InstalledModuleStore {
        if let store { return store }
        let store = await opening.value
        opened(store)
        return self.store ?? store
    }
}
