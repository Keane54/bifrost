import Foundation
import Observation

// The one place that knows which modules exist: those installed, those loaded from a folder in
// Developer mode, and the entries of either list this build can't use. Heimdall's core makes it,
// so everything that shares a core shares the lists. InstalledModules and DevModules each keep
// their own half up to date, and the hub, the core and the other half only read it.
//
// An id belongs to one module at a time, as Heimdall keeps grants, storage and jobs by the id
// alone, so an install and a Load both ask here whether an id is free. Each half's file opens in
// the background, and until it has, nothing of it is known, so wait for both before asking.
@MainActor
@Observable
package final class ModuleLists {
    // The installed modules as their file names them, and the entries this build can't use.
    package internal(set) var installed: [InstalledModule] = []
    package internal(set) var heldInstalled: [HeldModule] = []
    // The loaded modules the list shows: all of them while Developer mode is on and Bifrost has a
    // host, and none otherwise, though their store keeps them all. The held ones go the same way,
    // and only have a row with Remove.
    package internal(set) var dev: [ModuleEntry] = []
    package internal(set) var heldDev: [HeldModule] = []
    // Developer mode as the app last set it (ModuleHub.setDeveloperMode), or nil before the first
    // time.
    package internal(set) var developerOn: Bool?

    // The two stores once they're open, and the opens, which are nil in a build with no host.
    @ObservationIgnored var installedStore: InstalledModuleStore?
    @ObservationIgnored var devStore: DevModuleStore?
    @ObservationIgnored var installedOpening: Task<Void, Never>?
    @ObservationIgnored var devOpening: Task<Void, Never>?
    // The ids with an install, update or going back under way, so a second one of the same
    // module waits for nothing and is called off.
    @ObservationIgnored var busy: Set<String> = []
    // The ids whose new record is still saving. The store's list already holds it, so a Remove
    // meanwhile would save a list that could stand in for this one when the two saves merge,
    // and the install or update would think the file held a record it never did.
    @ObservationIgnored var saving: Set<String> = []
    // How many Removes of each installed id haven't finished, from the save of the record to
    // Heimdall's forget, so claims keeps the id until the last of them has. Each Remove's own task
    // lowers it as it ends.
    @ObservationIgnored var removals: [String: Int] = [:]
    private let support: URL

    // support is the folder that holds Modules.
    init(support: URL) {
        self.support = support
    }

    // MARK: The modules

    // The modules Bifrost runs: every installed module, then the loaded ones while Developer mode
    // is on (user decision, 2026-12-07). A build with no host lists none.
    package var modules: [ModuleEntry] { installedEntries + dev }

    // The listed module with the id, or nil.
    package func entry(_ id: String) -> ModuleEntry? {
        installedEntry(id) ?? dev.first { $0.id == id }
    }

    // The installed modules as the hub and Heimdall's core run them, each from its current
    // version's folder.
    package var installedEntries: [ModuleEntry] {
        installed.map { $0.entry(support: support) }
    }

    // The installed module of the id as the hub runs it, or nil.
    package func installedEntry(_ id: String) -> ModuleEntry? {
        installed.first { $0.id == id }?.entry(support: support)
    }

    // Whether a module that came this way may ask now: a dev module only while Developer mode is
    // on, so its Load, Reload or Settings switch never asks while it's off, and an installed
    // module whenever Bifrost runs.
    func canAsk(_ origin: ModuleOrigin) -> Bool {
        origin != .dev || developerOn == true
    }

    // The folders Discuss refuses besides module data, whatever Developer mode is: every saved
    // dev module's, and the folder each folder install came from, as its author wrote that too.
    // An installed module's own copy sits under Modules, which Discuss refuses already.
    var folders: [String] {
        let sources: [String] = installed.compactMap { module in
            guard case .folder(let path) = module.source else { return nil }
            return path
        }
        let held = (devStore?.held ?? []) + heldInstalled
        return (devStore?.modules.map(\.folder) ?? []) + sources + held.compactMap(\.folder)
    }

    // MARK: Whether an id is free

    // True when a saved dev module has the id, whether Developer mode is on or off, or the
    // installed half claims it.
    func isTaken(_ id: String) -> Bool { isDevSaved(id) || claims(id) }

    // True when dev-modules.json has an entry with the id, whether Developer mode is on or off,
    // so an install can't take an id a dev module already has and lose it its grants and storage.
    // One this build can't use counts, as Bifrost keeps that one's grants and storage too.
    func isDevSaved(_ id: String) -> Bool {
        guard let devStore else { return false }
        return devStore.modules.contains { $0.manifest.id == id }
            || devStore.held.contains { $0.id == id }
    }

    // True while the id is installed or held, or an install, update or going back of it is under
    // way, even one whose record is still saving, which installed doesn't show yet, so a dev Load
    // never takes the id. A Remove that hasn't finished forgetting the module claims it too, as its
    // forget would take whatever a Load had been given, and a save that fails puts the module
    // back.
    func claims(_ id: String) -> Bool {
        busy.contains(id) || saving.contains(id) || removals[id] != nil
            || installedStore?.modules.contains { $0.id == id } == true
            || installedStore?.held.contains { $0.id == id } == true
    }

    // What each file opened as. Unless it's whole, a list that doesn't name an id doesn't say the
    // id is free.
    var installedState: ModuleListState { installedStore?.state ?? .whole }
    var devState: ModuleListState { devStore?.state ?? .whole }

    // Why no Load can take an id: a list that never saves opens empty whatever its file holds.
    var unknownIDs: LoadRefusal? {
        if installedState == .closed { return .installedListUnreadable }
        return devState == .closed ? .loadedListUnreadable : nil
    }

    // True when either list opened empty over a file that had something in it, so an id that's
    // taken now could have been on it, and keeps what it stored.
    var isLost: Bool { devState == .lost || installedState == .lost }
}
