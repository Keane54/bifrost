import BifrostFoundation
import BifrostModuleHostCore
import Foundation

// storage.json: a module's values by key, and the top-level fields a later app wrote, which a
// save writes back.
private struct StorageFile: ModuleStoreFile {
    var values: [String: WireValue] = [:]
    var unknown = UnknownFields()
    // Only set by the decode, as in heimdall.json.
    var dropped: [String] = []
    var laterVersion: Double?

    init(values: [String: WireValue] = [:], unknown: UnknownFields = UnknownFields()) {
        self.values = values
        self.unknown = unknown
    }
}

extension StorageFile {
    private enum Key: String, CodingKey {
        case version, values
    }

    // A version other than 1 opens empty but keeps its unknown fields. Values that aren't an
    // object are dropped, and a value with no JSON form throws NoJSONForm, so the storage keeps a
    // copy of the file rather than losing it at the next save.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        unknown = try UnknownFields(from: decoder, known: Key.self)
        let version = try? container.decode(Double.self, forKey: .version)
        guard version == Double(ModuleStoreFiles.version) else {
            laterVersion = version.flatMap { $0 > 1 ? $0 : nil }
            return
        }
        guard container.contains(.values) else { return }
        guard let object = try? container.nestedContainer(keyedBy: DynamicKey.self, forKey: .values)
        else {
            dropped = ["values"]
            return
        }
        for key in object.allKeys {
            do {
                values[key.stringValue] = try object.decode(WireValue.self, forKey: key)
            } catch {
                throw NoJSONForm()
            }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(ModuleStoreFiles.version, forKey: .version)
        try container.encode(values, forKey: .values)
        try unknown.encode(to: encoder)
    }
}

// A module's own storage, in Modules/data/<id>/storage.json, the only state it keeps between
// runs. The values live here from the first call, which reads the file, and a change waits
// before it reaches the file, so a burst of sets writes once with the newest values. The wait is
// storageWriteEvery for each storageWriteStep bytes the values take, up to storageWriteMost, so
// a module that keeps setting a big value can't have a full storage rewritten with a full sync
// every second. It's measured again when the write is due, from the size it would write, so a
// module can't start the timer with a small value and grow it before the timer ends. The file is
// compact JSON, so its size is what the cap counts. The folder is made with mode 0700 at the
// first write and never sooner, and the file gets 0600 from the safe write.
// The read runs on the actor, so no call can slip in between it and the call that needed it,
// and each write, which waits for a full sync, runs on the blocking executor, one at a time.
package actor ModuleStorage {
    // The name of a module's storage in the log. It has the module's ID, or one that saves would
    // hide that another one can't.
    private static func what(_ folder: URL) -> String {
        "the storage of \(folder.lastPathComponent)"
    }

    private let folder: URL
    private let limits: CallLimits
    private let clock: any Clock<Duration>
    private let log: any StoreLog
    private let steps: WriteSteps

    // True once the file has been read. One that couldn't be is tried again at the next call.
    private var isOpen = false
    private var values: [String: WireValue] = [:]
    // The bytes each entry takes in the compact JSON of the values ("key":value), and their sum.
    private var sizes: [String: Int] = [:]
    private var entryBytes = 0
    private var unknown = UnknownFields()
    // nil when the file couldn't be read, so a set is refused rather than lost.
    private var saver: FileSaver?
    // True once a save has worked, until one fails.
    private var savesWell = false
    // True while the values hold a change the file doesn't.
    private var changed = false
    private var closed = false
    // The wait before the next write. Each one gets a new token, so one that wakes after a flush
    // replaced it does nothing.
    private var timer: Task<Void, Never>?
    private var timerToken = 0
    // The write that runs. It clears itself when it ends.
    private var writer: Task<Void, Never>?

    // A test gives its own log, and the steps of the safe write.
    package init(
        folder: URL, limits: CallLimits, clock: any Clock<Duration>,
        log: any StoreLog = SystemStoreLog(), steps: WriteSteps = .system
    ) {
        self.folder = folder
        self.limits = limits
        self.clock = clock
        self.log = log
        self.steps = steps
    }

    // The storage folder of a module in the support folder, or nil for an id Load wouldn't
    // take, so a bad id such as ".." can never name a folder outside Modules/data.
    package static func folder(for id: String, in support: URL) -> URL? {
        guard ModuleManifest.isValidID(id) else { return nil }
        return support.appending(path: "Modules", directoryHint: .isDirectory)
            .appending(path: "data", directoryHint: .isDirectory)
            .appending(path: id, directoryHint: .isDirectory)
    }

    // The value of the key, or null when there's none.
    package func get(_ key: String) async -> WireValue {
        guard !closed else { return .null }
        open()
        return values[key] ?? .null
    }

    // Sets the key, or removes it for null, which works even when the storage is full and is
    // no change at all for a key that isn't there. A value that would take the values past
    // storageBytes is refused with storage-full and changes nothing. A closed storage, or one
    // whose file couldn't be read, refuses with call-failed.
    package func set(_ key: String, _ value: WireValue) async -> Result<Void, CallRefusal> {
        guard !closed else { return .failure(.callFailed) }
        open()
        guard saver != nil else { return .failure(.callFailed) }
        let old = sizes[key]
        if value == .null {
            guard let old else { return .success(()) }
            values[key] = nil
            sizes[key] = nil
            entryBytes -= old
        } else {
            guard let size = Self.entrySize(key, value) else { return .failure(.badInput) }
            let count = values.count + (old == nil ? 1 : 0)
            guard Self.totalBytes(entryBytes - (old ?? 0) + size, count: count)
                <= limits.storageBytes
            else { return .failure(.storageFull) }
            values[key] = value
            sizes[key] = size
            entryBytes += size - (old ?? 0)
        }
        changed = true
        if timer == nil { startTimer() }
        return .success(())
    }

    // Writes a change that waits now, rather than at its time, and ends once the file holds the
    // newest values. The quit calls it.
    package func flush() async {
        guard isOpen else { return }
        timer?.cancel()
        timer = nil
        await writeChanges()
    }

    // True while the module has nothing stored that it could get back, reading the file first if
    // no call has yet. A closed storage holds nothing.
    package var isEmpty: Bool {
        guard !closed else { return true }
        open()
        return values.isEmpty
    }

    // Drops a change that waits and refuses every later set, and ends once no write runs, so the
    // core's forget can then remove the folder knowing nothing will bring it back.
    package func close() async {
        closed = true
        changed = false
        timer?.cancel()
        timer = nil
        while let running = writer { await running.value }
    }

    // The user's Clear data: closes the storage for good, as a forget does, so a set that was
    // already on its way is refused rather than written back, then deletes the folder and
    // everything in it. The service makes a fresh storage for the module's next call. False when
    // the folder couldn't be deleted.
    @discardableResult
    package func clear() async -> Bool {
        await close()
        values = [:]
        sizes = [:]
        entryBytes = 0
        return await Self.remove(folder: folder, log: log)
    }

    // True when storage.json in the folder holds a value, read straight from the disk for a
    // module whose storage isn't open, with the same decode as an open, so nothing is made: no
    // folder and no storage. A file the open would start empty from, as it can't be read or a
    // later app wrote it, holds nothing the module could get back, so it counts as empty, as it
    // would once open.
    @concurrent package static func holdsValues(in folder: URL) async -> Bool {
        guard let data = try? JSONFile.read(file(in: folder)),
            let stored = try? JSONDecoder().decode(StorageFile.self, from: data)
        else { return false }
        return !stored.values.isEmpty
    }

    // Deletes a module's storage folder, and says whether it's gone. The core closes the storage
    // first.
    @discardableResult
    @concurrent package static func remove(folder: URL, log: any StoreLog) async -> Bool {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return true }
        do {
            try FileManager.default.removeItem(at: folder)
            return true
        } catch {
            let failure = FileError(error, call: .remove, path: path)
            log.record(.saveFailed(what: what(folder), error: failure))
            return false
        }
    }

    // A crash in the middle of a write leaves its temporary file behind, and nothing else would
    // ever remove it, so the first read clears any next to the file first. Only this storage
    // writes in its folder, so none of them belongs to a write that runs.
    private func open() {
        guard !isOpen else { return }
        let file = Self.file(in: folder)
        Self.removeLeftovers(of: file)
        let opened = ModuleStoreFiles.open(
            file, default: StorageFile(), what: Self.what(folder), form: .compact, log: log,
            steps: steps)
        values = opened.value.values
        unknown = opened.value.unknown
        saver = opened.saver
        isOpen = saver != nil
        for (key, value) in values {
            let size = Self.entrySize(key, value) ?? 0
            sizes[key] = size
            entryBytes += size
        }
    }

    // Starts the wait for the size of the values now, less what this round has already waited, or
    // the wait it's given.
    private func startTimer(waited: Duration = .zero, for wait: Duration? = nil) {
        timerToken += 1
        let token = timerToken
        timer = Task { [clock, wait = wait ?? writeWait - waited] in
            do {
                try await clock.sleep(for: wait)
            } catch {
                return
            }
            await self.timerEnded(token, waited: waited + wait)
        }
    }

    // The wait before the next write, from the size of the values now: one storageWriteEvery
    // for each storageWriteStep bytes or part of one, at least one and at most storageWriteMost.
    private var writeWait: Duration {
        let size = Self.totalBytes(entryBytes, count: values.count)
        let steps = max(1, (size + limits.storageWriteStep - 1) / limits.storageWriteStep)
        return min(limits.storageWriteEvery * steps, limits.storageWriteMost)
    }

    // The values may have grown while the timer waited, so once a write that's still running has
    // ended, the wait is worked out again from the size this write would take, and the timer
    // sleeps on for whatever's left of it. Nothing awaits between that check and the copy of the
    // values the write takes, so no set can grow them in between. A flush or a close while it
    // waits for the running write takes the timer away, and then this does nothing.
    private func timerEnded(_ token: Int, waited: Duration) async {
        guard token == timerToken, timer != nil else { return }
        while let running = writer { await running.value }
        guard token == timerToken, timer != nil else { return }
        if writeWait > waited {
            startTimer(waited: waited)
            return
        }
        timer = nil
        await writeChanges()
    }

    // Waits for the write that runs, then writes the newest values if they hold a change.
    private func writeChanges() async {
        while let running = writer { await running.value }
        guard changed, !closed, let saver else { return }
        changed = false
        let stored = StorageFile(values: values, unknown: unknown)
        let task = Task { await self.write(stored, saver) }
        writer = task
        await task.value
    }

    private func write(_ stored: StorageFile, _ saver: FileSaver) async {
        let saved = await Self.save(stored, saver: saver, folder: folder, log: log)
        if saved, !savesWell { log.worked(.saved(what: Self.what(folder))) }
        savesWell = saved
        writer = nil
        guard !saved, !closed else { return }
        // A failed write leaves the change waiting and is tried again after the longest wait, so
        // a disk that was full for a moment doesn't leave it in memory only.
        changed = true
        if timer == nil { startTimer(for: limits.storageWriteMost) }
    }

    // Makes the folder private, then writes the file. A folder that can't be made private is
    // never written to.
    private static func save(
        _ stored: StorageFile, saver: FileSaver, folder: URL, log: any StoreLog
    ) async -> Bool {
        await BlockingExecutor.run { () -> Bool in
            do throws(FileError) {
                try ModuleStoreFiles.makePrivate(folder)
            } catch {
                log.record(.saveFailed(what: what(folder), error: error))
                return false
            }
            switch saver.write(stored) {
            case .saved:
                return true
            case .skipped:
                return false
            case .failed(let failure):
                log.record(.saveFailed(what: what(folder), error: failure))
                return false
            }
        }
    }

    // The temporary files of the safe write: <file>.<UUID>.tmp.
    private static func removeLeftovers(of file: URL) {
        let folder = file.deletingLastPathComponent()
        let start = file.lastPathComponent + "."
        guard
            let names = try? FileManager.default.contentsOfDirectory(
                atPath: folder.path(percentEncoded: false))
        else { return }
        for name in names where name.hasPrefix(start) && name.hasSuffix(".tmp") {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private static func file(in folder: URL) -> URL {
        folder.appending(path: "storage.json", directoryHint: .notDirectory)
    }

    // The bytes of "key":value in the file's compact text, or nil for a value with no JSON
    // form. A sample mode run's storage measures with this too.
    static func entrySize(_ key: String, _ value: WireValue) -> Int? {
        guard let name = try? JSONFile.encode(key, form: .compact),
            let data = try? JSONFile.encode(value, form: .compact)
        else { return nil }
        return name.count + 1 + data.count
    }

    // The bytes of the values' compact JSON: the braces, the entries and a comma between each.
    static func totalBytes(_ entries: Int, count: Int) -> Int {
        2 + entries + max(0, count - 1)
    }
}
