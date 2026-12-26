import BifrostFoundation
import Foundation

// The jobs every module together started on day, a yyyy-MM-dd date. heimdall.json keeps it apart
// from the records, so a Remove doesn't give a module's jobs back for the day.
package struct JobsInAll: Codable, Sendable, Equatable {
    // Far past any cap Settings takes, so only a hand-edited file holds a count above it, which
    // is read as bad rather than left to overflow when the next job is added to it. A count that
    // can't be read is taken as this many, so it reads as a cap that's reached.
    static let most = 1_000_000

    package var day: String
    package var count: Int

    package init(day: String, count: Int) {
        self.day = day
        self.count = count
    }

    // The jobs started on that day, so the count starts again from nothing on a new day.
    package func used(on today: String) -> Int {
        Self.isSame(day, as: today) ? count : 0
    }

    // Whether what's counted on a day still counts today. The day before it is the same one, as a
    // flight west after midnight takes the date back, and the count would start again otherwise,
    // and once more as the day came round for the second time.
    static func isSame(_ day: String, as today: String) -> Bool {
        if day == today { return true }
        guard let counted = date(day), let now = date(today) else { return false }
        return counted.timeIntervalSince(now) == 86_400
    }

    // Midnight in GMT, where every day has 24 hours.
    private static func date(_ day: String) -> Date? {
        try? Date(day, strategy: .iso8601.year().month().day())
    }

    // True for a yyyy-MM-dd date as JobsService.today writes it, ASCII digits with a month from
    // 01 to 12 and a day from 01 to 31.
    static func isDay(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        let (zero, nine, dash) = (UInt8(ascii: "0"), UInt8(ascii: "9"), UInt8(ascii: "-"))
        guard bytes.count == 10, bytes[4] == dash, bytes[7] == dash,
            [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy({ (zero...nine).contains(bytes[$0]) })
        else { return false }
        let number = { (at: Int) in Int(bytes[at] - zero) * 10 + Int(bytes[at + 1] - zero) }
        return (1...12).contains(number(5)) && (1...31).contains(number(8))
    }
}

// heimdall.json: Heimdall's record of each module by id, the sessions Discuss started (oldest
// first), the cap on every module's jobs together that the user set (nil is the standard) with
// the day's count of them, and the top-level fields a later app wrote, which a save writes back.
// A record nothing has changed goes back as it came, down to what only a later app knows of it,
// and so does one this build can't read, in unread, until the module gets a new one.
private struct HeimdallFile: ModuleStoreFile {
    var records: [String: ModuleRecord] = [:]
    var asRead: [String: ReadRecord] = [:]
    var unread: [String: JSONValue] = [:]
    var discussSessions: [String] = []
    var dailyCapInAll: Int?
    var jobsInAll: JobsInAll?
    var unknown = UnknownFields()
    // The modules with a stamp (GrantStamps), which the open reads beside the file.
    var stamped: Set<String> = []
    // Only set by the decode: the entries it dropped, for the log, the version of a file a later
    // app wrote (a number above 1), which the store copies before the first save over it, and
    // whether jobsInAll, or the count of any record, was there but couldn't be read, which the
    // store reads as the cap reached and writes down as that straight away.
    var dropped: [String] = []
    var laterVersion: Double?
    var countUnread = false
    var recordCountUnread = false

    init(
        records: [String: ModuleRecord] = [:], asRead: [String: ReadRecord] = [:],
        unread: [String: JSONValue] = [:], discussSessions: [String] = [],
        dailyCapInAll: Int? = nil, jobsInAll: JobsInAll? = nil,
        unknown: UnknownFields = UnknownFields()
    ) {
        self.records = records
        self.asRead = asRead
        self.unread = unread
        self.discussSessions = discussSessions
        self.dailyCapInAll = dailyCapInAll
        self.jobsInAll = jobsInAll
        self.unknown = unknown
    }
}

// A record as the file gave it: the record, or nil when it doesn't decode, and its JSON, or nil
// when a value in it has no JSON form. A count of its jobs that can't be read is the one thing
// that's already put right in the JSON, as the record would read as full again on every day it's
// still there.
private struct ReadRecord: Decodable, Sendable {
    let record: ModuleRecord?
    let raw: JSONValue?
    let countUnread: Bool

    init(from decoder: any Decoder) throws {
        record = try? ModuleRecord(from: decoder)
        countUnread = record != nil && ModuleRecord.hasUnreadableCount(decoder)
        let read = try? JSONValue(from: decoder)
        raw = countUnread ? read.flatMap { [record] in record?.countWritten(into: $0) } : read
    }
}

extension HeimdallFile {
    private enum Key: String, CodingKey {
        case version, modules, discussSessions, dailyCapInAll, jobsInAll
    }

    // A version other than 1 opens empty but keeps its unknown fields. In a version 1 file each
    // record and each session is read on its own. A record that doesn't decode reads as nothing
    // allowed and stays in the file, and one under an id Load wouldn't take goes, as does a
    // session that isn't text, and dropped names each as modules.<id> or
    // discussSessions[<index>]. The cap for all modules and its count are read the same way: a
    // cap Settings wouldn't take goes and reads as the standard, and a count that isn't a
    // yyyy-MM-dd day with a whole number from 0 to JobsInAll.most goes and sets countUnread, as
    // it can't say how many jobs ran today. An unknown value with no JSON form throws
    // NoJSONForm, so the store keeps a copy of the file.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        unknown = try UnknownFields(from: decoder, known: Key.self)
        let version = try? container.decode(Double.self, forKey: .version)
        guard version == Double(ModuleStoreFiles.version) else {
            laterVersion = version.flatMap { $0 > 1 ? $0 : nil }
            return
        }
        if container.contains(.modules) {
            if let entries = try? container.decode(
                [String: ReadRecord].self, forKey: .modules)
            {
                for (id, entry) in entries.sorted(by: { $0.key < $1.key }) {
                    if let record = entry.record, ModuleManifest.isValidID(id) {
                        records[id] = record
                        asRead[id] = entry
                        if entry.countUnread { recordCountUnread = true }
                    } else {
                        dropped.append("modules.\(ModuleManifest.printableID(id))")
                        if ModuleManifest.isValidID(id) { unread[id] = entry.raw }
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
        if container.holdsValue(.dailyCapInAll) {
            if let cap = try? container.decode(Int.self, forKey: .dailyCapInAll),
                CallLimits.standard.dailyCapInAllRange.contains(cap)
            {
                dailyCapInAll = cap
            } else {
                dropped.append("dailyCapInAll")
            }
        }
        if container.holdsValue(.jobsInAll) {
            if let counted = try? container.decode(JobsInAll.self, forKey: .jobsInAll),
                JobsInAll.isDay(counted.day), (0...JobsInAll.most).contains(counted.count)
            {
                jobsInAll = counted
            } else {
                dropped.append("jobsInAll")
                countUnread = true
            }
        }
    }

    // Every key goes out, with null for the standard cap and before the first job counts.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(ModuleStoreFiles.version, forKey: .version)
        var modules = container.nestedContainer(keyedBy: DynamicKey.self, forKey: .modules)
        for (id, record) in records {
            let key = DynamicKey(stringValue: id)
            if let read = asRead[id], read.record == record, let raw = read.raw {
                try modules.encode(raw, forKey: key)
            } else {
                try modules.encode(record, forKey: key)
            }
        }
        for (id, raw) in unread where records[id] == nil {
            try modules.encode(raw, forKey: DynamicKey(stringValue: id))
        }
        try container.encode(discussSessions, forKey: .discussSessions)
        try container.encode(dailyCapInAll, forKey: .dailyCapInAll)
        try container.encode(jobsInAll, forKey: .jobsInAll)
        try unknown.encode(to: encoder)
    }
}

// The store of <support>/Modules/heimdall.json, Heimdall's own state: what the user allowed each
// module, its job settings and count, the cap on every module's jobs together and the day's count
// of them, and the sessions Discuss started, which no module ever sees in its session list. It
// follows the rules of dev-modules.json: the Modules folder is kept at mode 0700, the file gets
// 0600 from the safe write, and the one save task of the file (SaveQueue) writes the newest state
// off the main actor.
//
// These are its promises about what the user takes from a module, in one running Bifrost, with the
// tests that hold each (R is RevocationTests, K is KeptSettingsTests and P is
// PermissionSettingsTests). docs/behaviour/stores.md says what they don't cover.
// - A record with no stamp (GrantStamps) allows nothing at the next open and keeps no channels,
//   hosts or model. R.aRecordWithNoStampAllowsNothing
// - Whatever withdraw takes back needs a stamp, for a permission that's off too.
//   K.settingsKeptWithNothingAllowedNeedTheStamp
// - Every change goes through update or forget, which see for themselves when the module may do
//   less than before, and then its stamp is deleted in the same turn, ahead of the write. Once the
//   stamp is deleted, a full disk, a failed write or a crash leaves the module asking again rather
//   than holding what was taken. R.aCrashBeforeTheSaveFailsClosed, R.aFullDiskStillFailsClosed,
//   P.everyFieldOfASettingIsInItsReachOrSaysWhyNot
// - A stamp is only made after a write that has the change in it, never on the strength of an
//   older one. R.anAllowIsStampedOnlyOnceSaved, R.anOlderSaveDoesntBringTheStampBack,
//   R.aChangeMadeAsBifrostQuitsWaitsForItsOwnSave
// - The disk is asked to keep a delete as soon as it's made, and again until it says it has, and a
//   write only counts once its rename is synced too, as a stamp kept beside an older file would
//   vouch for what was taken. K.theDiskKeepsTheDeleteAndTheSaveBeforeTheStampIsBack,
//   K.aDeleteTheDiskWontKeepIsTriedAgain, K.aQuitWaitsForTheDiskToKeepADelete
// - What isn't saved stays as the user left it, is tried again until it is and once more at a quit,
//   and taken says so, and whether a restart could undo it. When heimdall.json couldn't be read
//   there's no save to try, only the deletes are tried again, at the quit, and taken says that
//   nothing will be saved. R.aFailedSwitchOffStaysOffAndTriesAgain,
//   R.aStampThatCantBeDeletedIsStuckUntilItCan, K.anAnswerWhoseOldStampWontGoSaysSo,
//   K.aChangeNothingCanSaveHoldsUntilTheQuit, K.aSwitchTurnedOffLateInAQuitIsSavedBeforeItEnds
// - An Allow gives only what its ask showed. K.aFreshAllowLeavesOutWhatALaterBifrostAdded
@MainActor
package final class HeimdallStore {
    // How saving what was taken from a module is going, and the permissions it was about.
    package struct Taken: Sendable, Equatable {
        package enum State: Sendable, Equatable {
            // The write that has it is on its way.
            case saving
            // The write failed, but the stamp has gone, so it's off when Bifrost next starts, and
            // after a power cut once the delete is synced.
            case unsaved
            // The same, but with nothing to try again, as the file couldn't be read. So it holds
            // until Bifrost quits, and then the module asks again.
            case untilQuit
            // The stamp couldn't be deleted either, or the disk couldn't be made to keep that, so
            // what the file still allows may be on again after a restart.
            case stuck
            // The same with no save to try again, as the file couldn't be read, so the delete only
            // gets another try with the module's next change or at the quit.
            case stuckUntilQuit
        }

        package var state: State
        package var permissions: Set<ModulePermission>
    }

    nonisolated private static let what = "the module records"
    // Discuss sessions past the newest this many drop off the front.
    nonisolated static let sessionsKept = CallLimits.standard.discussSessions

    package private(set) var records: [String: ModuleRecord]
    // The records as the file gave them, and the ones this build can't read, which allow nothing.
    private var asRead: [String: ReadRecord]
    private var unread: [String: JSONValue]
    package private(set) var discussSessions: [String]
    // The cap on every module's jobs together that the user set, or nil for the standard.
    package private(set) var dailyCapInAll: Int?
    // The jobs every module together started on the day it names, or nil before the first. It's
    // a count, not CallLimits.jobsInAll, the places for jobs that run at once.
    package private(set) var jobsInAll: JobsInAll?
    // The top-level fields of the file that this app doesn't know. Each save writes them back.
    private let unknown: UnknownFields
    // nil when the file or its folder couldn't be read or made private, so nothing is saved.
    private var queue: SaveQueue<HeimdallFile>?
    private let stamps: GrantStamps
    private let log: any StoreLog
    // The modules with something taken from them that the file doesn't say yet, or with an old
    // stamp that may vouch for more than this store knows of.
    package private(set) var taken: [String: Taken] = [:]
    // The generation that has to land before the module's stamp can vouch for the file again.
    private var due: [String: Int] = [:]
    // The modules whose stamp has to go and couldn't be deleted.
    private var stuck: Set<String> = []
    // The modules whose stamp was deleted without the disk having said yet that it keeps that, so a
    // power cut could bring it back. Each delete has a number, as a sync only answers for the ones
    // before it, and failed is true once a sync of it has.
    private var unsynced: [String: (number: Int, failed: Bool)] = [:]
    // The number of the last delete.
    private var deletes = 0
    // The sync of those deletes that's running.
    private var syncing: Task<Void, Never>?
    // The modules whose stamp vouches for a record this store read or wrote. Any other stamp may
    // vouch for something nobody here has seen, as when heimdall.json couldn't be read, so it goes
    // with the first change to its module.
    private var vouched: Set<String> = []
    // The records the file still has for the modules that were withdrawn at the open, until an
    // answer about one or a write that lands. Their stamps may only have been unreadable then.
    private var withdrawn: [String: ModuleRecord] = [:]
    // The modules that lost what they were allowed at the open and whose grants the user hasn't
    // answered since. A write that lands doesn't answer for them, so this outlives withdrawn.
    private var unanswered: Set<String> = []
    // Hears of a module whose taken has changed, with what it was before.
    var takenChanged: (String, Taken?) -> Void = { _, _ in }
    // True while the file doesn't have the cap for all modules that was last set, and the write
    // that should have saved it has failed. No stamp vouches for that cap, so a restart brings
    // back the one the file has.
    private(set) var capInAllUnsaved = false
    // The generation that has the cap last set, until it lands.
    private var capInAllDue: Int?
    // Hears each time capInAllUnsaved changes.
    var capInAllUnsavedChanged: () -> Void = {}

    // A count for all modules the file held but couldn't be read reads as the cap reached today,
    // past any cap Settings takes, rather than as no jobs, so a bad file holds every module's jobs
    // back until tomorrow rather than starting the count again.
    // A record with no stamp to vouch for what it allows, or for the settings it keeps, is
    // withdrawn, so the module asks again. One that allowed nothing still has the user's answer.
    private init(
        _ file: HeimdallFile, saver: FileSaver?, stamps: GrantStamps, clock: any Clock<Duration>,
        log: any StoreLog
    ) {
        self.stamps = stamps
        self.log = log
        records = file.records
        vouched = file.stamped.intersection(file.records.keys)
        for (id, record) in file.records where !vouched.contains(id) && record.needsStamp {
            withdrawn[id] = record
            if record.grants.allowsAnything { unanswered.insert(id) }
            records[id]?.withdraw()
        }
        asRead = file.asRead
        unread = file.unread
        discussSessions = file.discussSessions
        dailyCapInAll = file.dailyCapInAll
        jobsInAll =
            file.countUnread
            ? JobsInAll(day: JobsService.today(), count: JobsInAll.most) : file.jobsInAll
        unknown = file.unknown
        queue = saver.map { saver in
            SaveQueue(saver, retries: clock) { [weak self] generation, saved in
                self?.ended(generation, saved: saved)
            }
        }
    }

    // The file of the store in the support folder.
    nonisolated package static func file(in support: URL) -> URL {
        support.appending(path: "Modules", directoryHint: .isDirectory)
            .appending(path: "heimdall.json", directoryHint: .notDirectory)
    }

    // Opens heimdall.json in the support folder, off the main actor, as DevModuleStore opens
    // dev-modules.json: a missing file opens empty, a bad entry goes on its own and is logged, a
    // file that doesn't parse is copied to <file>.unreadable and one of a later version to
    // heimdall.v<version>.backup.json, each before the first save over it. The retries of a save
    // that failed wait on the clock. A job count that couldn't be read is saved at once as the cap
    // reached today, as no job can start to save it, so it only holds jobs back for that day. A
    // test gives its own log, and the steps of the safe write.
    package static func open(
        folder: URL, clock: any Clock<Duration> = ContinuousClock(),
        log: any StoreLog = SystemStoreLog(), steps: WriteSteps = .system
    ) async -> HeimdallStore {
        let stamps = GrantStamps(support: folder, syncFolder: steps.syncFolder)
        let opened = await openFile(
            file(in: folder), stamps: stamps, log: log, steps: steps.syncingFolder())
        let store = HeimdallStore(
            opened.value, saver: opened.saver, stamps: stamps, clock: clock, log: log)
        if opened.value.countUnread || opened.value.recordCountUnread { _ = store.save() }
        return store
    }

    // The module's record, or an empty one (nothing allowed, no choices, no jobs) for a module
    // the store doesn't know yet.
    package func record(_ id: String) -> ModuleRecord {
        records[id] ?? ModuleRecord()
    }

    // True while the file has a record for the module, one this build can't read included.
    func knows(_ id: String) -> Bool {
        records[id] != nil || unread[id] != nil
    }

    // False when nothing can be saved for as long as Bifrost runs, so there's no retry either.
    var canSave: Bool { queue != nil }

    // True when the user's answer about the module is on record, even one that turned everything
    // off, and it isn't one that was withdrawn as nothing vouched for it.
    func hasAnswer(_ id: String) -> Bool {
        !unanswered.contains(id) && record(id).grants.holdsAnswer
    }

    // Changes the module's record at once and saves it. The task ends after the write of the
    // newest state, or at once when the store doesn't save. told runs once the record has
    // changed and before anything reaches the disk, for whoever has to act on it.
    @discardableResult
    package func update(
        _ id: String, told: () -> Void = {}, _ change: (inout ModuleRecord) -> Void
    ) -> Task<Void, Never> {
        var record = record(id)
        let before = withdrawn.removeValue(forKey: id) ?? record
        let grants = record.grants
        change(&record)
        if record.grants != grants { unanswered.remove(id) }
        records[id] = record
        unread[id] = nil
        told()
        return save(id, before: before, after: record)
    }

    // Drops the module's record, so the id starts again from nothing.
    @discardableResult
    package func forget(_ id: String) -> Task<Void, Never> {
        let before = withdrawn.removeValue(forKey: id) ?? record(id)
        records[id] = nil
        unanswered.remove(id)
        asRead[id] = nil
        unread[id] = nil
        vouched.remove(id)
        return save(id, before: before, after: ModuleRecord())
    }

    // Tries what isn't saved again now, as a quit does: the write that failed, the stamps that
    // couldn't be deleted or made, and the deletes the disk couldn't be made to keep, whose sync it
    // waits for. It lands what the file holds and never the newest change, which may have come in
    // since and has a write of its own to wait for.
    func retryNow() async {
        if let queue {
            if let saved = await queue.retryNow() { land(saved) }
        } else {
            deleteAgain()
        }
        while let syncing { await syncing.value }
    }

    // MARK: Stamps

    // Saves a change to what a module may do. The stamp goes ahead of the write when the module
    // lost anything, or when it isn't known to vouch for what was there before, and either way has
    // to wait for this write before it can be made. For the first change to a record that was
    // withdrawn at the open, before is what the file has, so whatever it hasn't got back counts as
    // lost, and the stamp goes even when it got it all back, as only this write can vouch for that.
    // An old stamp that won't go may vouch for more than this store knows of, as when it couldn't
    // read the file, so that's said even when nothing it knew was lost.
    private func save(_ id: String, before: ModuleRecord, after: ModuleRecord)
        -> Task<Void, Never>
    {
        let lost = after.reach.lost(since: before.reach)
        let stampGoes = lost.any || !vouched.contains(id)
        if stampGoes { deleteStamp(id) }
        let write = save()
        if stampGoes || before.reach != after.reach || before.needsStamp != after.needsStamp {
            due[id] = queue?.generation
        }
        guard lost.any || (taken[id] == nil && mayComeBack(id)) else { return write }
        let permissions = lost.any ? lost.permissions : answered(id)
        setTaken(
            id, state: queue == nil ? failedState(id) : .saving,
            permissions.union(taken[id]?.permissions ?? []))
        return write
    }

    // The end of a write. One that saved lets go of everything it had in it, and one that didn't
    // leaves it to the next try.
    private func ended(_ generation: Int, saved: Bool) {
        if saved { return land(generation) }
        deleteAgain()
        if capInAllDue != nil { setCapInAllUnsaved(true) }
    }

    // The file has everything up to the generation, withdrawn records among it, so each module
    // that waited for it gets its stamp, or loses one that couldn't be deleted when there's nothing
    // left for it to vouch for, and whether the disk kept an old delete no longer matters. A stamp
    // that can't be made is tried again as the next write lands, and until then the module would
    // only ask again after a restart.
    private func land(_ generation: Int) {
        withdrawn = [:]
        if let needed = capInAllDue, needed <= generation {
            capInAllDue = nil
            setCapInAllUnsaved(false)
        }
        for (id, needed) in due where needed <= generation {
            stuck.remove(id)
            unsynced[id] = nil
            setTaken(id, nil)
            do throws(FileError) {
                if record(id).needsStamp {
                    try stamps.make(id)
                    vouched.insert(id)
                } else {
                    try stamps.delete(id)
                    vouched.remove(id)
                }
                due[id] = nil
            } catch {
                log.record(.saveFailed(what: Self.what, error: error))
            }
        }
        sayStampsSaved()
    }

    // A stamp has the name of the file in the log, so a save of the file alone doesn't say that
    // what was wrong with one is over.
    private func sayStampsSaved() {
        guard due.isEmpty, stuck.isEmpty, !unsynced.values.contains(where: \.failed) else { return }
        log.worked(.saved(what: Self.what))
    }

    // The delete holds from this turn on for anything but a power cut, which needs the disk to have
    // it too. Only a quit waits for that, as the change is made either way.
    private func deleteStamp(_ id: String) {
        vouched.remove(id)
        do throws(FileError) {
            if try stamps.delete(id) {
                deletes += 1
                unsynced[id] = (deletes, false)
                syncDeletes()
            }
            if stuck.remove(id) != nil { sayStampsSaved() }
        } catch {
            if stuck.insert(id).inserted {
                log.record(.saveFailed(what: Self.what, error: error))
            }
        }
    }

    // Has the disk asked to keep the deletes it hasn't said it has, off the main actor and with one
    // sync at a time. One that fails isn't tried again here but by deleteAgain.
    private func syncDeletes() {
        guard syncing == nil, !unsynced.isEmpty else { return }
        let asked = deletes
        syncing = Task { [weak self, stamps] in
            do {
                try await BlockingExecutor.run { try stamps.sync() }
                self?.syncEnded(asked, failure: nil)
            } catch {
                self?.syncEnded(asked, failure: error)
            }
        }
    }

    // The answer about every delete up to the number, unless a write that landed has settled it
    // meanwhile. A stamp deleted while the sync ran still needs its own.
    private func syncEnded(_ asked: Int, failure: (any Error)?) {
        syncing = nil
        let before = unsynced.filter { $0.value.number <= asked }
        for id in before.keys {
            if failure == nil { unsynced[id] = nil } else { unsynced[id]?.failed = true }
        }
        if let failure, !before.isEmpty, !before.values.contains(where: \.failed) {
            let path = stamps.folder.path(percentEncoded: false)
            log.record(
                .saveFailed(what: Self.what, error: FileError(failure, call: .save, path: path)))
        }
        if unsynced.values.contains(where: { $0.number > asked }) { syncDeletes() }
        // A write that's still on its way says how it went itself.
        if queue?.lastWriteFailed ?? true { sayUnsaved() }
    }

    // Tries the deletes that were refused again, and the sync of the ones the disk couldn't be made
    // to keep. A write that failed does it, so it comes round with the retries of the save, and so
    // does the quit when there's nothing to save to.
    private func deleteAgain() {
        for id in stuck { deleteStamp(id) }
        syncDeletes()
        sayUnsaved()
    }

    // True while a restart could bring back what the file last had for the module.
    private func mayComeBack(_ id: String) -> Bool {
        stuck.contains(id) || unsynced[id]?.failed == true
    }

    private func failedState(_ id: String) -> Taken.State {
        if mayComeBack(id) { return canSave ? .stuck : .stuckUntilQuit }
        return canSave ? .unsaved : .untilQuit
    }

    // Every permission the user has answered about, which is what an old stamp that won't go is
    // said of when this store knows of nothing that was taken.
    private func answered(_ id: String) -> Set<ModulePermission> {
        let grants = record(id).grants
        return grants.allowed.union(grants.removed)
    }

    // Says of everything that isn't saved whether a restart could undo it.
    private func sayUnsaved() {
        for (id, taken) in taken { setTaken(id, state: failedState(id), taken.permissions) }
        for id in stuck.union(unsynced.keys) where taken[id] == nil && mayComeBack(id) {
            setTaken(id, state: failedState(id), answered(id))
        }
    }

    private func setTaken(
        _ id: String, state: Taken.State, _ permissions: Set<ModulePermission>
    ) {
        setTaken(id, Taken(state: state, permissions: permissions))
    }

    private func setTaken(_ id: String, _ now: Taken?) {
        let before = taken[id]
        guard before != now else { return }
        taken[id] = now
        takenChanged(id, before)
    }

    // MARK: The rest of the file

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
        let write = save()
        capInAllDue = queue?.generation
        if queue == nil { setCapInAllUnsaved(true) }
        return write
    }

    private func setCapInAllUnsaved(_ now: Bool) {
        guard capInAllUnsaved != now else { return }
        capInAllUnsaved = now
        capInAllUnsavedChanged()
    }

    // The jobs every module together started on the day, a yyyy-MM-dd date.
    package func usedInAll(on day: String) -> Int {
        jobsInAll?.used(on: day) ?? 0
    }

    // Counts a job that started on the day, at once, so the next start in the same turn sees it,
    // and saves it. The first of a new day starts the count again, one on the day before the
    // counted one keeps that day, and a count at Int's top stays there rather than overflowing.
    @discardableResult
    package func countJobInAll(on day: String) -> Task<Void, Never> {
        let (count, overflowed) = usedInAll(on: day).addingReportingOverflow(1)
        let kept = jobsInAll.flatMap { JobsInAll.isSame($0.day, as: day) ? $0.day : nil }
        jobsInAll = JobsInAll(day: kept ?? day, count: overflowed ? .max : count)
        return save()
    }

    private func save() -> Task<Void, Never> {
        queue?.save(
            HeimdallFile(
                records: records, asRead: asRead, unread: unread,
                discussSessions: discussSessions, dailyCapInAll: dailyCapInAll,
                jobsInAll: jobsInAll, unknown: unknown))
            ?? Task {}
    }

    // Stamps that can't be read are as good as none, so every module asks again.
    @concurrent private static func openFile(
        _ file: URL, stamps: GrantStamps, log: any StoreLog, steps: WriteSteps
    ) async -> FileSaver.Opened<HeimdallFile> {
        var opened = ModuleStoreFiles.openPrivate(
            file, default: HeimdallFile(), what: what, log: log, steps: steps)
        do throws(FileError) {
            opened.value.stamped = try stamps.read()
            log.worked(.read(file: stamps.folder.path(percentEncoded: false)))
        } catch {
            log.record(
                .readFailed(
                    file: stamps.folder.path(percentEncoded: false), what: what, error: error))
        }
        return opened
    }
}
