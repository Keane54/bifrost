import BifrostFoundation
import Foundation

// The jobs every module together started on day, a yyyy-MM-dd date. heimdall.json keeps it apart
// from the records, so a Remove doesn't give a module's jobs back for the day.
package struct JobsInAll: Codable, Sendable, Equatable {
    // Far past any cap Settings takes, so only a hand-edited file holds a count above it, which
    // is read as bad rather than left to overflow when the next job is added to it.
    static let most = 1_000_000

    package var day: String
    package var count: Int

    package init(day: String, count: Int) {
        self.day = day
        self.count = count
    }

    // The jobs started on that day, so the count starts again from nothing on a new day.
    package func used(on today: String) -> Int {
        day == today ? count : 0
    }
}

// heimdall.json: Heimdall's record of each module by id, the sessions Discuss started (oldest
// first), the cap on every module's jobs together that the user set (nil is the standard) with
// the day's count of them, and the top-level fields a later app wrote, which a save writes back.
private struct HeimdallFile: ModuleStoreFile {
    var records: [String: ModuleRecord] = [:]
    var discussSessions: [String] = []
    var dailyCapInAll: Int?
    var jobsInAll: JobsInAll?
    var unknown = UnknownFields()
    // Only set by the decode: the entries it dropped, for the log, and the version of a file a
    // later app wrote (a number above 1), which the store copies before the first save over it.
    var dropped: [String] = []
    var laterVersion: Double?

    init(
        records: [String: ModuleRecord] = [:], discussSessions: [String] = [],
        dailyCapInAll: Int? = nil, jobsInAll: JobsInAll? = nil,
        unknown: UnknownFields = UnknownFields()
    ) {
        self.records = records
        self.discussSessions = discussSessions
        self.dailyCapInAll = dailyCapInAll
        self.jobsInAll = jobsInAll
        self.unknown = unknown
    }
}

extension HeimdallFile {
    private enum Key: String, CodingKey {
        case version, modules, discussSessions, dailyCapInAll, jobsInAll
    }

    // A version other than 1 opens empty but keeps its unknown fields. In a version 1 file each
    // record and each session is read on its own, so one that doesn't decode, or a record under
    // an id Load wouldn't take, goes alone, and dropped names it as modules.<id> or
    // discussSessions[<index>]. The cap for all modules and its count are read the same way: a
    // cap Settings wouldn't take or a count that isn't a day and a whole number from 0 goes, and
    // reads as the standard or as no jobs yet. An unknown value with no JSON form throws
    // NoJSONForm, so the store keeps a copy of the file.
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
        if Self.holdsValue(container, .dailyCapInAll) {
            if let cap = try? container.decode(Int.self, forKey: .dailyCapInAll),
                CallLimits.standard.dailyCapInAllRange.contains(cap)
            {
                dailyCapInAll = cap
            } else {
                dropped.append("dailyCapInAll")
            }
        }
        if Self.holdsValue(container, .jobsInAll) {
            if let counted = try? container.decode(JobsInAll.self, forKey: .jobsInAll),
                (0...JobsInAll.most).contains(counted.count)
            {
                jobsInAll = counted
            } else {
                dropped.append("jobsInAll")
            }
        }
    }

    // Every key goes out, with null for the standard cap and before the first job counts.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(1, forKey: .version)
        try container.encode(records, forKey: .modules)
        try container.encode(discussSessions, forKey: .discussSessions)
        try container.encode(dailyCapInAll, forKey: .dailyCapInAll)
        try container.encode(jobsInAll, forKey: .jobsInAll)
        try unknown.encode(to: encoder)
    }

    // True when the key is there with something other than null.
    private static func holdsValue(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> Bool {
        container.contains(key) && (try? container.decodeNil(forKey: key)) == false
    }
}

// The store of <support>/Modules/heimdall.json, Heimdall's own state: what the user allowed each
// module, its job settings and count, the cap on every module's jobs together and the day's count
// of them, and the sessions Discuss started, which no module ever sees in its session list. It
// follows the rules of dev-modules.json: the Modules folder is kept at mode 0700, the file gets
// 0600 from the safe write, and the one save task of the file (SaveQueue) writes the newest state
// off the main actor.
@MainActor
package final class HeimdallStore {
    nonisolated private static let what = "the module records"
    // Discuss sessions past the newest this many drop off the front.
    nonisolated static let sessionsKept = CallLimits.standard.discussSessions

    package private(set) var records: [String: ModuleRecord]
    package private(set) var discussSessions: [String]
    // The cap on every module's jobs together that the user set, or nil for the standard.
    package private(set) var dailyCapInAll: Int?
    // The jobs every module together started on the day it names, or nil before the first. It's
    // a count, not CallLimits.jobsInAll, the places for jobs that run at once.
    package private(set) var jobsInAll: JobsInAll?
    // The top-level fields of the file that this app doesn't know. Each save writes them back.
    private let unknown: UnknownFields
    // nil when the file or its folder couldn't be read or made private, so nothing is saved.
    private let queue: SaveQueue<HeimdallFile>?

    private init(_ file: HeimdallFile, saver: FileSaver?) {
        records = file.records
        discussSessions = file.discussSessions
        dailyCapInAll = file.dailyCapInAll
        jobsInAll = file.jobsInAll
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

    // Sets the cap on every module's jobs together, nil being the standard, and saves it.
    @discardableResult
    package func setDailyCapInAll(_ cap: Int?) -> Task<Void, Never> {
        dailyCapInAll = cap
        return save()
    }

    // The jobs every module together started on the day, a yyyy-MM-dd date.
    package func usedInAll(on day: String) -> Int {
        jobsInAll?.used(on: day) ?? 0
    }

    // Counts a job that started on the day, at once, so the next start in the same turn sees it,
    // and saves it. The first of a new day starts the count again, and a count at Int's top stays
    // there rather than overflowing.
    @discardableResult
    package func countJobInAll(on day: String) -> Task<Void, Never> {
        let (count, overflowed) = usedInAll(on: day).addingReportingOverflow(1)
        jobsInAll = JobsInAll(day: day, count: overflowed ? .max : count)
        return save()
    }

    private func save() -> Task<Void, Never> {
        queue?.save(
            HeimdallFile(
                records: records, discussSessions: discussSessions, dailyCapInAll: dailyCapInAll,
                jobsInAll: jobsInAll, unknown: unknown))
            ?? Task {}
    }

    @concurrent private static func openFile(
        _ file: URL, log: any StoreLog, steps: WriteSteps
    ) async -> FileSaver.Opened<HeimdallFile> {
        ModuleStoreFiles.openPrivate(
            file, default: HeimdallFile(), what: what, log: log, steps: steps)
    }
}
