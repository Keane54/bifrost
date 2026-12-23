import BifrostFoundation
import Foundation

// dev-modules.json: the modules loaded from a folder, in the order they were loaded, the entries
// this build can't use, and the top-level fields a later app wrote, which a save writes back
// (docs/behaviour/stores.md).
private struct DevModulesFile: ModuleStoreFile {
    var modules: [DevModule] = []
    var entries = KeptEntries<DevModule>()
    var unknown = UnknownFields()
    // Only set by the decode: the entries it doesn't trust, for the log, the version of a file a
    // later app wrote (a number above 1), which the store copies before the first save over it,
    // and whether it read a version 1 list.
    var dropped: [String] = []
    var laterVersion: Double?
    var listed = false

    init(
        modules: [DevModule] = [], entries: KeptEntries<DevModule> = KeptEntries(),
        unknown: UnknownFields = UnknownFields()
    ) {
        self.modules = modules
        self.entries = entries
        self.unknown = unknown
    }
}

extension DevModulesFile {
    private enum Key: String, CodingKey {
        case version, modules
    }

    // A version other than 1 opens with no modules but keeps its unknown fields. In a version 1
    // file each entry is read on its own (KeptEntries), so one that doesn't decode or has a
    // manifest Load would refuse is held rather than trusted, and one that repeats an id goes,
    // with each named in dropped as modules[<index>], with the id when the entry decoded. An
    // unknown value with no JSON form throws NoJSONForm, so the store keeps a copy of the file.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        unknown = try UnknownFields(from: decoder, known: Key.self)
        let version = try? container.decode(Double.self, forKey: .version)
        guard version == Double(ModuleStoreFiles.version) else {
            laterVersion = version.flatMap { $0 > 1 ? $0 : nil }
            return
        }
        guard container.contains(.modules) else { return }
        guard
            let elements = try? container.decode(
                [KeptElement<DevModule>].self, forKey: .modules)
        else {
            dropped = ["modules"]
            return
        }
        listed = true
        var found = KeptEntries<DevModule>.Found()
        entries = KeptEntries(elements, found: &found)
        modules = found.modules
        dropped = found.untrusted
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(ModuleStoreFiles.version, forKey: .version)
        var list = container.nestedUnkeyedContainer(forKey: .modules)
        try entries.encode(modules, to: &list)
        try unknown.encode(to: encoder)
    }
}

extension DevModule: KeptModule {
    static let idPath = ["manifest", "id"]
    static let folderPath = ["folder"]

    var keptID: String { manifest.id }
    var isTrusted: Bool { true }
}

// The store of <support>/Modules/dev-modules.json, which remembers the modules loaded in
// Developer mode, so they come back after a restart or when Developer mode is turned on again.
// The Modules folder is kept at mode 0700, and the file gets 0600 from the safe write. The store
// holds the list on the main actor, and the one save task of the file (SaveQueue) writes the
// newest list off the main actor.
@MainActor
package final class DevModuleStore {
    nonisolated private static let what = "the dev modules"

    // The modules Bifrost trusts, and the ones it only keeps, which nothing ever starts.
    package private(set) var modules: [DevModule]
    package private(set) var held: [HeldModule]
    private var entries: KeptEntries<DevModule>
    private let inventory: HostInventory
    // The top-level fields of the file that this app doesn't know. Each save writes them back.
    private let unknown: UnknownFields
    // nil when the file or its folder couldn't be read or made private, so nothing is saved.
    private let queue: SaveQueue<DevModulesFile>?
    let state: ModuleListState

    private init(
        _ file: DevModulesFile, saver: FileSaver?, state: ModuleListState,
        inventory: HostInventory
    ) {
        self.state = state
        modules = file.modules
        entries = file.entries
        held = file.entries.heldModules(on: inventory)
        self.inventory = inventory
        unknown = file.unknown
        queue = saver.map(SaveQueue.init)
    }

    // The file of the store in the support folder.
    nonisolated package static func file(in support: URL) -> URL {
        support.appending(path: "Modules", directoryHint: .isDirectory)
            .appending(path: "dev-modules.json", directoryHint: .notDirectory)
    }

    // Opens dev-modules.json in the support folder, off the main actor (FileSaver), following
    // docs/behaviour/stores.md:
    // - A missing file opens empty and a save works. A bad entry is held on its own and logged.
    // - A file that doesn't parse at all opens empty, and it's copied to <file>.unreadable before
    //   the first save over it.
    // - A file of a later version opens empty, and it's copied to
    //   dev-modules.v<version>.backup.json before the first save over it.
    // The inventory only says why an entry is held. A test gives its own log, and the steps of
    // the safe write.
    package static func open(
        folder: URL, inventory: HostInventory = .current, log: any StoreLog = SystemStoreLog(),
        steps: WriteSteps = .system
    ) async -> DevModuleStore {
        let (opened, state) = await openFile(file(in: folder), log: log, steps: steps)
        return DevModuleStore(
            opened.value, saver: opened.saver, state: state, inventory: inventory)
    }

    // Sets the list at once and saves it. The task ends after the write of the newest list, or
    // at once when the store doesn't save.
    @discardableResult
    package func replace(_ modules: [DevModule]) -> Task<Void, Never> {
        self.modules = modules
        entries.note(modules)
        return queue?.save(DevModulesFile(modules: modules, entries: entries, unknown: unknown))
            ?? Task {}
    }

    // Takes an entry this build can't use out of the list and saves it, as a Remove of a module
    // does.
    @discardableResult
    package func removeHeld(_ id: String) -> Task<Void, Never> {
        guard entries.removeHeld(id) != nil else { return Task {} }
        held.removeAll { $0.id == id }
        return replace(modules)
    }

    // The Modules folder is made private before the read (ModuleStoreFiles.openPrivate).
    @concurrent private static func openFile(
        _ file: URL, log: any StoreLog, steps: WriteSteps
    ) async -> (FileSaver.Opened<DevModulesFile>, ModuleListState) {
        let opened = ModuleStoreFiles.openPrivate(
            file, default: DevModulesFile(), what: what, log: log, steps: steps)
        let state = ModuleListState(
            saves: opened.saver != nil, listed: opened.value.listed, file: file)
        return (opened, state)
    }
}
