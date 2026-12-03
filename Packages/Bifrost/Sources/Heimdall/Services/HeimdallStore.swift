import BifrostFoundation
import Foundation

// heimdall.json: Heimdall's record of each module by id, the sessions Discuss started (oldest
// first) and the top-level fields a later app wrote, which a save writes back.
private struct HeimdallFile: ModuleStoreFile {
    var records: [String: ModuleRecord] = [:]
    var discussSessions: [String] = []
    var unknown = UnknownFields()
    // Only set by the decode: the entries it dropped, for the log, and the version of a file a
    // later app wrote (a number above 1), which the store copies before the first save over it.
    var dropped: [String] = []
    var laterVersion: Double?

    init(
        records: [String: ModuleRecord] = [:], discussSessions: [String] = [],
        unknown: UnknownFields = UnknownFields()
    ) {
        self.records = records
        self.discussSessions = discussSessions
        self.unknown = unknown
    }
}

extension HeimdallFile {
    private enum Key: String, CodingKey {
        case version, modules, discussSessions
    }

    // A version other than 1 opens empty but keeps its unknown fields. In a version 1 file each
    // record and each session is read on its own, so one that doesn't decode, or a record under
    // an id Load wouldn't take, goes alone, and dropped names it as modules.<id> or
    // discussSessions[<index>]. An unknown value with no JSON form throws NoJSONForm, so the
    // store keeps a copy of the file.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        unknown = try UnknownFields(from: decoder, known: Key.self)
        let version = try? container.decode(Double.self, forKey: .version)
        guard version == 1 else {
            laterVersion = version.flatMap { $0 > 1 ? $0 : nil }
            return
        }
        if container.contains(.modules) {
            if let entries = try? container.decode(
                [String: Lenient<ModuleRecord>].self, forKey: .modules)
            {
                for (id, entry) in entries.sorted(by: { $0.key < $1.key }) {
                    if let record = entry.decoded, ModuleManifest.isValidID(id) {
                        records[id] = record
                    } else {
                        dropped.append("modules.\(ModuleManifest.printableID(id))")
                    }
                }
            } else {
                dropped.append("modules")
            }
        }
        if container.contains(.discussSessions) {
            if let entries = try? container.decode(
                [Lenient<String>].self, forKey: .discussSessions)
            {
                for (index, entry) in entries.enumerated() {
                    if let session = entry.decoded {
                        discussSessions.append(session)
                    } else {
                        dropped.append("discussSessions[\(index)]")
                    }
                }
                discussSessions = Array(discussSessions.suffix(HeimdallStore.sessionsKept))
            } else {
                dropped.append("discussSessions")
            }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(1, forKey: .version)
        try container.encode(records, forKey: .modules)
        try container.encode(discussSessions, forKey: .discussSessions)
        try unknown.encode(to: encoder)
    }
}

// The store of <support>/Modules/heimdall.json, Heimdall's own state: what the user allowed each
// module, its job settings and count, and the sessions Discuss started, which no module ever
// sees in its session list. It follows the rules of dev-modules.json: the Modules folder is kept
// at mode 0700, the file gets 0600 from the safe write, and the one save task of the file
// (SaveQueue) writes the newest state off the main actor.
@MainActor
package final class HeimdallStore {
    nonisolated private static let what = "the module records"
    // Discuss sessions past the newest this many drop off the front.
    nonisolated static let sessionsKept = CallLimits.standard.discussSessions

    package private(set) var records: [String: ModuleRecord]
    package private(set) var discussSessions: [String]
    // The top-level fields of the file that this app doesn't know. Each save writes them back.
    private let unknown: UnknownFields
    // nil when the file or its folder couldn't be read or made private, so nothing is saved.
    private let queue: SaveQueue<HeimdallFile>?

    private init(_ file: HeimdallFile, saver: FileSaver?) {
        records = file.records
        discussSessions = file.discussSessions
        unknown = file.unknown
        queue = saver.map(SaveQueue.init)
    }

    // The file of the store in the support folder.
    nonisolated package static func file(in support: URL) -> URL {
        support.appending(path: "Modules", directoryHint: .isDirectory)
            .appending(path: "heimdall.json", directoryHint: .notDirectory)
    }

    // Opens heimdall.json in the support folder, off the main actor, as DevModuleStore opens
    // dev-modules.json: a missing file opens empty, a bad entry goes on its own and is logged, a
    // file that doesn't parse is copied to <file>.unreadable and one of a later version to
    // heimdall.v<version>.backup.json, each before the first save over it. A test gives its own
    // log, and the steps of the safe write.
    package static func open(
        folder: URL, log: any StoreLog = SystemStoreLog(), steps: WriteSteps = .system
    ) async -> HeimdallStore {
        let opened = await openFile(file(in: folder), log: log, steps: steps)
        return HeimdallStore(opened.value, saver: opened.saver)
    }

    // The module's record, or an empty one (nothing allowed, no choices, no jobs) for a module
    // the store doesn't know yet.
    package func record(_ id: String) -> ModuleRecord {
        records[id] ?? ModuleRecord()
    }

    // Changes the module's record at once and saves it. The task ends after the write of the
    // newest state, or at once when the store doesn't save.
    @discardableResult
    package func update(_ id: String, _ change: (inout ModuleRecord) -> Void) -> Task<Void, Never> {
        var record = record(id)
        change(&record)
        records[id] = record
        return save()
    }

    // Drops the module's record, so the id starts again from nothing.
    @discardableResult
    package func forget(_ id: String) -> Task<Void, Never> {
        records[id] = nil
        return save()
    }

    // Remembers a session Discuss started, keeping only the newest sessionsKept.
    @discardableResult
    package func addDiscussSession(_ sessionId: String) -> Task<Void, Never> {
        discussSessions.append(sessionId)
        discussSessions.removeFirst(max(0, discussSessions.count - Self.sessionsKept))
        return save()
    }

    private func save() -> Task<Void, Never> {
        queue?.save(
            HeimdallFile(records: records, discussSessions: discussSessions, unknown: unknown))
            ?? Task {}
    }

    @concurrent private static func openFile(
        _ file: URL, log: any StoreLog, steps: WriteSteps
    ) async -> FileSaver.Opened<HeimdallFile> {
        ModuleStoreFiles.openPrivate(
            file, default: HeimdallFile(), what: what, log: log, steps: steps)
    }
}
