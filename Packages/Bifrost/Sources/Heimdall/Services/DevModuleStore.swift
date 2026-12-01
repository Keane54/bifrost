import BifrostFoundation
import Foundation

// dev-modules.json: the modules loaded from a folder, in the order they were loaded, and the
// top-level fields a later app wrote, which a save writes back (docs/behaviour/stores.md).
private struct DevModulesFile: Sendable {
    var modules: [DevModule] = []
    var unknown = UnknownFields()
    // Only set by the decode: the entries it dropped, for the log, and the version of a file a
    // later app wrote (a number above 1), which the store copies before the first save over it.
    var dropped: [String] = []
    var laterVersion: Double?

    init(modules: [DevModule] = [], unknown: UnknownFields = UnknownFields()) {
        self.modules = modules
        self.unknown = unknown
    }
}

extension DevModulesFile: Codable {
    private enum Key: String, CodingKey {
        case version, modules
    }

    // A version other than 1 opens with no modules but keeps its unknown fields. In a version 1
    // file each entry is read on its own, so one that doesn't decode, has a manifest Load would
    // refuse or repeats an id goes alone, and dropped names it as modules[<index>], with the id
    // when the entry decoded. An unknown value with no JSON form throws NoJSONForm, so the store
    // keeps a copy of the file.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        unknown = try UnknownFields(from: decoder, known: Key.self)
        let version = try? container.decode(Double.self, forKey: .version)
        guard version == 1 else {
            laterVersion = version.flatMap { $0 > 1 ? $0 : nil }
            return
        }
        guard container.contains(.modules) else { return }
        guard let entries = try? container.decode([Lenient<DevModule>].self, forKey: .modules)
        else {
            dropped = ["modules"]
            return
        }
        var ids: Set<String> = []
        for (index, entry) in entries.enumerated() {
            guard let module = entry.decoded else {
                dropped.append("modules[\(index)]")
                continue
            }
            guard Self.passesLoad(module.manifest), ids.insert(module.manifest.id).inserted else {
                dropped.append("modules[\(index)] (\(Self.logText(module.manifest.id)))")
                continue
            }
            modules.append(module)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(1, forKey: .version)
        try container.encode(modules, forKey: .modules)
        try unknown.encode(to: encoder)
    }

    // A dropped id for the log, which shows it as it is. The id never passed the manifest check,
    // so only printable ASCII is kept, anything else becomes "?", and it stops at 40 scalars, as a
    // single character can hold thousands of combining marks.
    private static func logText(_ id: String) -> String {
        let printable: ClosedRange<UInt32> = 0x20...0x7E
        return String(
            id.unicodeScalars.prefix(40).map { printable.contains($0.value) ? Character($0) : "?" })
    }

    // True when the manifest still passes Load's checks, so a file edited by hand, or one saved
    // before the checks moved on, can't bring in a module Load would refuse.
    private static func passesLoad(_ manifest: ModuleManifest) -> Bool {
        guard let data = try? JSONEncoder().encode(manifest) else { return false }
        return ModuleManifest.parse(data) == .success(manifest)
    }
}

// The store of <support>/Modules/dev-modules.json, which remembers the modules loaded in
// Developer mode, so they come back after a restart or when Developer mode is turned on again.
// The Modules folder is kept at mode 0700, and the file gets 0600 from the safe write. The store
// holds the list on the main actor, and the one save task of the file (SaveQueue) writes the
// newest list off the main actor.
@MainActor
package final class DevModuleStore {
    nonisolated private static let what = "the dev modules"

    package private(set) var modules: [DevModule]
    // The top-level fields of the file that this app doesn't know. Each save writes them back.
    private let unknown: UnknownFields
    // nil when the file or its folder couldn't be read or made private, so nothing is saved.
    private let queue: SaveQueue<DevModulesFile>?

    private init(_ file: DevModulesFile, saver: FileSaver?) {
        modules = file.modules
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
    // - A missing file opens empty and a save works. A bad entry goes on its own and is logged.
    // - A file that doesn't parse at all opens empty, and it's copied to <file>.unreadable before
    //   the first save over it.
    // - A file of a later version opens empty, and it's copied to
    //   dev-modules.v<version>.backup.json before the first save over it.
    // A test gives its own log, and the steps of the safe write.
    package static func open(
        folder: URL, log: any StoreLog = SystemStoreLog(), steps: WriteSteps = .system
    ) async -> DevModuleStore {
        let opened = await openFile(file(in: folder), log: log, steps: steps)
        return DevModuleStore(opened.value, saver: opened.saver)
    }

    // Sets the list at once and saves it. The task ends after the write of the newest list, or
    // at once when the store doesn't save.
    @discardableResult
    package func replace(_ modules: [DevModule]) -> Task<Void, Never> {
        self.modules = modules
        return queue?.save(DevModulesFile(modules: modules, unknown: unknown)) ?? Task {}
    }

    // Makes the folder private before the read. If that fails, the list still opens but isn't
    // saved, so the file never lands in a folder others can list.
    @concurrent private static func openFile(
        _ file: URL, log: any StoreLog, steps: WriteSteps
    ) async -> FileSaver.Opened<DevModulesFile> {
        let folder = file.deletingLastPathComponent()
        var failure: FileError?
        do throws(FileError) {
            try makePrivate(folder)
        } catch {
            failure = error
        }
        var opened = FileSaver.openNow(
            file, default: DevModulesFile(), what: what,
            backup: { stored in
                stored.laterVersion.map {
                    folder.appending(path: backupName(version: $0)).path(percentEncoded: false)
                }
            }, steps: steps, log: log)
        if !opened.value.dropped.isEmpty {
            log.record(
                .defaulted(file: file.path(percentEncoded: false), keys: opened.value.dropped))
        }
        if let failure {
            log.record(.saveFailed(what: what, error: failure))
            opened.saver = nil
        }
        return opened
    }

    // Makes the folder with mode 0700, or sets an older one back to it, as the process mask can
    // take bits away at the create.
    nonisolated private static func makePrivate(_ folder: URL) throws(FileError) {
        let path = folder.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw FileError(error, call: .createFolder, path: path)
        }
        if chmod(path, 0o700) != 0 { throw .system(.setPermissions, path: path, code: errno) }
    }

    // The name of the copy of a file of a later version, with a whole number shown without
    // ".0", as settings.json's copy does.
    nonisolated private static func backupName(version: Double) -> String {
        let text = Int(exactly: version).map(String.init) ?? version.description
        return "dev-modules.v\(text).backup.json"
    }
}
