import BifrostFoundation
import Foundation

// installed.json: the installed modules, in the order they went in, the entries this build can't
// use, and the top-level fields a later app wrote, which a save writes back
// (docs/behaviour/stores.md).
private struct InstalledModulesFile: ModuleStoreFile {
    var modules: [InstalledModule] = []
    var entries = KeptEntries<InstalledModule>()
    var unknown = UnknownFields()
    // Only set by the decode: the entries it doesn't trust, for the log, the version of a file a
    // later app wrote (a number above 1), whether the store must never save over the file, as it
    // gave a version other than 1 or a version 1 list that didn't decode, and whether it read a
    // version 1 list, which is the only time the record is the whole truth about the folders
    // under Modules/installed. leaving has the ids whose whole folder stays, as an entry this
    // build can't use names it, and heldVersions the folder of each previous version it can't
    // read, by the module's id, as a later app may still go back to it.
    var dropped: [String] = []
    var laterVersion: Double?
    var readOnly = false
    var listed = false
    var leaving: Set<String> = []
    var heldVersions: [String: Set<String>] = [:]

    init(
        modules: [InstalledModule] = [],
        entries: KeptEntries<InstalledModule> = KeptEntries(),
        unknown: UnknownFields = UnknownFields()
    ) {
        self.modules = modules
        self.entries = entries
        self.unknown = unknown
    }
}

extension InstalledModulesFile {
    private enum Key: String, CodingKey {
        case version, modules
    }

    // A version other than 1, or none, opens with no modules and is marked, so the store never
    // saves over it, and so is a version 1 file whose modules isn't a list, as a save naming only
    // the modules installed from now on would let the next open's tidy take every folder it held.
    // In a version 1 file each entry is read and checked on its own (KeptEntries), so one that
    // doesn't decode or isn't one Bifrost could have written is held rather than trusted, and one
    // that repeats an id goes, with each named in dropped. A previous version that fails its
    // checks only costs the module its way back. An unknown top-level value with no JSON form
    // throws NoJSONForm, so the store keeps a copy of the file.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        unknown = try UnknownFields(from: decoder, known: Key.self)
        let version = try? container.decode(Double.self, forKey: .version)
        guard version == Double(ModuleStoreFiles.version) else {
            laterVersion = version.flatMap { $0 > 1 ? $0 : nil }
            readOnly = true
            return
        }
        guard
            let elements = try? container.decode(
                [KeptElement<InstalledModule>].self, forKey: .modules)
        else {
            dropped = ["modules"]
            readOnly = true
            return
        }
        listed = true
        var found = KeptEntries<InstalledModule>.Found()
        entries = KeptEntries(elements, found: &found)
        modules = found.modules
        dropped = found.untrusted
        leaving = found.leaving
        heldVersions = found.previous
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(ModuleStoreFiles.version, forKey: .version)
        var list = container.nestedUnkeyedContainer(forKey: .modules)
        try entries.encode(modules, to: &list)
        try unknown.encode(to: encoder)
    }
}

extension InstalledModule: KeptModule {
    static let idPath = ["id"]
    static let folderPath = ["source", "path"]

    var keptID: String { id }

    // True for an entry Bifrost could have written, which every start can then trust once its id
    // and its manifest have passed Load's checks (KeptEntries): its id is its manifest's, the
    // manifest gives the current version's code hash and version, and the current version passes
    // its own checks. A GitHub install's repo id is a whole number above 0, or not there yet for
    // a module installed before Bifrost kept it, and a folder install has none.
    var isTrusted: Bool {
        id == manifest.id && manifest.codeSha256 != nil
            && manifest.codeSha256 == current.codeSha256 && manifest.version == current.version
            && fits(current) && repoIDFits
    }

    var lacksPrevious: Bool { previous == nil }

    mutating func dropBadPrevious() {
        if let given = previous, !fits(given) { previous = nil }
    }

    func keepsPrevious(of entry: InstalledModule) -> Bool {
        previous == nil && current == entry.current
    }

    private var repoIDFits: Bool {
        switch source {
        case .github: (repoID ?? 1) > 0
        case .folder: repoID == nil
        }
    }

    // A version's own checks, which a previous version has to pass too: both hashes are SHA-256
    // in lower-case hex, the folder is the first 16 hex of the manifest's, and the tag and commit
    // fit the source. A GitHub install has a tag that names the version and a 40 hex commit,
    // and a folder install has neither. The folder check keeps the path to the files inside
    // Modules/installed/<id>/, and the tag check keeps the tag as plain as one that passed
    // ModuleVersion.fromTag at the install.
    fileprivate func fits(_ version: InstalledVersion) -> Bool {
        guard InstallFolders.isHash(version.manifestSha256),
            InstallFolders.isHash(version.codeSha256),
            version.folder == InstallFolders.folderName(manifestSha256: version.manifestSha256)
        else { return false }
        switch source {
        case .github:
            guard let tag = version.tag, let commit = version.commit else { return false }
            return ModuleVersion.fromTag(tag) == version.version
                && InstallFolders.isLowerHex(commit, count: 40)
        case .folder:
            return version.tag == nil && version.commit == nil
        }
    }
}

// The store of <support>/Modules/installed.json, the record of every installed module, which
// every start trusts to name the folder and both hashes of the version it runs. Saving the record
// is what moves a module onto a new version, as the safe write swaps the whole file at once. The
// store holds the list on the main actor, and the one save task of the file (SaveQueue) writes
// the newest list off the main actor.
@MainActor
package final class InstalledModuleStore {
    nonisolated private static let what = "the installed modules"

    // The modules Bifrost trusts, and the ones it only keeps, which nothing ever starts.
    package private(set) var modules: [InstalledModule]
    package private(set) var held: [HeldModule]
    private var entries: KeptEntries<InstalledModule>
    private let inventory: HostInventory
    // The top-level fields of the file that this app doesn't know. Each save writes them back.
    private let unknown: UnknownFields
    // nil when the file or its folder couldn't be read or made private, or the file is of a
    // version other than 1 or its list didn't decode, so nothing is saved.
    private let queue: SaveQueue<InstalledModulesFile>?

    private init(_ file: InstalledModulesFile, saver: FileSaver?, inventory: HostInventory) {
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
            .appending(path: "installed.json", directoryHint: .notDirectory)
    }

    // Opens installed.json in the support folder, off the main actor, with the rules of
    // dev-modules.json (docs/behaviour/stores.md), then tidies Modules/installed down to the
    // version folders the record names before it returns, so a crash halfway through an install or
    // an update leaves each module on one complete version. The tidy only runs when the record can
    // be trusted to be complete: a missing file, or a version 1 file whose list decoded. A file
    // that doesn't parse, one of a later version and one that couldn't be read all open empty, and
    // their folders stay, so a later app's modules aren't lost to an older one. A file of a later
    // version, or with no version or one below 1, and a version 1 file whose list didn't decode,
    // also never get a save over them, as a list naming only this build's installs would let the
    // next open's tidy take every other folder, so an install refuses instead. For the same reason
    // an entry this build can't use keeps its whole folder for as long as the file has it, and a
    // previous version it can't read keeps its own. The inventory only says why an entry is held.
    // A test gives its own log, and the steps of the safe write.
    package static func open(
        folder: URL, inventory: HostInventory = .current, log: any StoreLog = SystemStoreLog(),
        steps: WriteSteps = .system
    ) async -> InstalledModuleStore {
        let (opened, tidies) = await openFile(file(in: folder), log: log, steps: steps)
        if tidies {
            let record = opened.value
            await InstallFolders.tidy(
                keeping: keeping(record), leaving: record.leaving, in: folder)
        }
        return InstalledModuleStore(opened.value, saver: opened.saver, inventory: inventory)
    }

    // False when the store never saves, so an install refuses before it asks.
    var canSave: Bool { queue != nil }

    // Sets the list at once and saves it. The task ends after the write of the newest list, or
    // at once when the store doesn't save.
    @discardableResult
    package func replace(_ modules: [InstalledModule]) -> Task<Void, Never> {
        self.modules = modules
        entries.note(modules)
        return queue?.save(
            InstalledModulesFile(modules: modules, entries: entries, unknown: unknown)) ?? Task {}
    }

    // Takes an entry this build can't use out of the list and saves it, and gives whether the
    // file no longer has it. A save that fails puts the entry back, as the file still names it.
    package func removeHeld(_ id: String) -> Task<Bool, Never> {
        guard let entry = entries.removeHeld(id) else { return Task { false } }
        held.removeAll { $0.id == id }
        let written = save(modules)
        return Task {
            if await written.value { return true }
            entries.putBack(entry)
            held = entries.heldModules(on: inventory)
            return false
        }
    }

    // Sets the list at once and saves it, like replace, but the task gives whether the file now
    // holds it: true once the write of this list, or of a newer one that took its place, has
    // saved, and false when that write failed or the store doesn't save at all. An install
    // waits for this before anything of the module counts as installed, as the next open's tidy
    // only keeps the folders the file names.
    package func save(_ modules: [InstalledModule]) -> Task<Bool, Never> {
        replace(modules)
        guard let queue else { return Task { false } }
        let generation = queue.generation
        return Task { await queue.saved(generation) }
    }

    // The version folders each module keeps: its current one and the one before it, or the
    // folder of a previous version this build can't read.
    private static func keeping(_ record: InstalledModulesFile) -> [String: Set<String>] {
        var kept = record.heldVersions
        for module in record.modules {
            kept[module.id, default: []].insert(module.current.folder)
            if let previous = module.previous {
                kept[module.id, default: []].insert(previous.folder)
            }
        }
        return kept
    }

    // The Modules folder is made private before the read (ModuleStoreFiles.openPrivate). A file
    // of another version, or whose list didn't decode, opens with no saver, as a read error does,
    // so this build reads it but never writes over it. The second value says whether the record
    // is complete enough to tidy the folders by.
    @concurrent private static func openFile(
        _ file: URL, log: any StoreLog, steps: WriteSteps
    ) async -> (FileSaver.Opened<InstalledModulesFile>, Bool) {
        var opened = ModuleStoreFiles.openPrivate(
            file, default: InstalledModulesFile(), what: what, log: log, steps: steps)
        if opened.value.readOnly { opened.saver = nil }
        var info = stat()
        let missing = lstat(file.path(percentEncoded: false), &info) != 0 && errno == ENOENT
        return (opened, opened.saver != nil && (opened.value.listed || missing))
    }
}
