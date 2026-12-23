import Foundation
import Synchronization

// The open and the saves of one store file. Each store uses it: the settings, the registry
// store, the UI state and the window state.
// - The open decodes the file one time. The stored type keeps the unknown top-level fields of the
//   file (UnknownFields), so a save of a file from a newer app loses nothing.
// - A missing file and a value that the decode refuses give the default value, and a save works.
// - A file that does not parse at all gives the default value. Before the first save over it,
//   the saver copies it to <file>.unreadable, one time, and logs where the copy is
//   (docs/behaviour/stores.md, Loading a file).
//   A file does not parse when the JSON parser refuses it, or when the decode throws NoJSONForm
//   (a raw value or an unknown field with no JSON form).
// - The store can ask for a backup copy before the first save, for example of a file of a later
//   version. That copy logs nothing.
// - If a copy fails, the save writes nothing, so the file stays. Each later save tries the copy
//   again and writes only once there is one, as a full disk can have room again. The saver logs
//   the first failure. A new copy replaces an old copy.
// - Another read error, for example a folder at the path or no permission, gives the default
//   value and no saver, so the store never writes over a file that it did not read.
// - With a size limit, a value whose compact JSON has more bytes than the limit is not saved,
//   and the saver logs it.
// - A save encodes the value one time, in the text form of the stores (JSONFile.encode), or in
//   the compact form when the store opens with it.
// write(_:) runs one save at once, for a caller that runs one save at a time. The stores on the
// main actor use save(_:) or a SaveQueue.
package final class FileSaver: Sendable {
    // The result of one save.
    package enum SaveResult: Sendable, Equatable {
        case saved
        // No write ran: the copy before the first save failed, or the value is larger than the
        // limit.
        case skipped
        // The write failed.
        case failed(FileError)
    }

    // The result of the open of a store file.
    package struct Opened<Value: Sendable>: Sendable {
        package var value: Value
        // nil after a read error: the store does not save.
        package var saver: FileSaver?
    }

    // What the first save does before its write.
    private enum Step {
        // Copy the file to this path. logged is true for the copy of a file that does not parse,
        // and failed once a copy has failed, so the log hears of it one time.
        case copyFirst(String, logged: Bool, failed: Bool)
        case save
    }

    package let path: String
    // The name of the data in the log, for example "the UI state".
    let what: String
    let log: any StoreLog
    private let maxBytes: Int?
    private let form: JSONForm
    // The steps of the safe write. A test can hold a write with them.
    private let steps: WriteSteps
    // A save holds the lock for the copy and the write. So a second write waits until the copy
    // is done, and it cannot write over the file first.
    private let step: Mutex<Step>

    // copy is the path of a copy that the first save makes first. unreadable is true when the
    // file does not parse: then the save logs the copy.
    private init(
        path: String, what: String, copy: String?, unreadable: Bool, maxBytes: Int?,
        form: JSONForm, steps: WriteSteps, log: any StoreLog
    ) {
        self.path = path
        self.what = what
        self.maxBytes = maxBytes
        self.form = form
        self.steps = steps
        self.log = log
        step = Mutex(copy.map { .copyFirst($0, logged: unreadable, failed: false) } ?? .save)
    }

    // The saver of a file that the caller has read by itself, or that isn't there yet. It makes no
    // copy before the first save.
    package static func new(
        _ file: URL, what: String, steps: WriteSteps = .system, log: any StoreLog
    ) -> FileSaver {
        FileSaver(
            path: file.path(percentEncoded: false), what: what, copy: nil, unreadable: false,
            maxBytes: nil, form: .pretty, steps: steps, log: log)
    }

    // Read and decode a store file off the main actor (see openNow).
    @concurrent package static func open<Value: Decodable & Sendable>(
        _ file: URL, default fallback: Value, what: String, maxBytes: Int? = nil,
        form: JSONForm = .pretty, backup: @Sendable (Value) -> String? = { _ in nil },
        steps: WriteSteps = .system, log: any StoreLog = SystemStoreLog()
    ) async -> Opened<Value> {
        openNow(
            file, default: fallback, what: what, maxBytes: maxBytes, form: form, backup: backup,
            steps: steps, log: log)
    }

    // Read and decode a store file on the current thread, with one decode. backup gives the path
    // of a copy that the first save makes first, for a value that needs one. A read error logs
    // one line.
    package static func openNow<Value: Decodable & Sendable>(
        _ file: URL, default fallback: Value, what: String, maxBytes: Int? = nil,
        form: JSONForm = .pretty, backup: (Value) -> String? = { _ in nil },
        steps: WriteSteps = .system, log: any StoreLog = SystemStoreLog()
    ) -> Opened<Value> {
        let path = file.path(percentEncoded: false)
        let data: Data?
        do {
            data = try JSONFile.read(file)
        } catch {
            let failure = FileError(error, call: .read, path: path)
            log.record(.readFailed(file: path, what: what, error: failure))
            return Opened(value: fallback, saver: nil)
        }
        var value = fallback
        var copy: String?
        var unreadable = false
        if let data {
            do {
                value = try JSONDecoder().decode(Value.self, from: data)
                log.worked(.read(file: path))
                copy = backup(value)
            } catch is NoJSONForm {
                // A raw value or an unknown field has no JSON form, so a save would lose it.
                copy = "\(path).unreadable"
                unreadable = true
            } catch DecodingError.dataCorrupted(let context) where context.codingPath.isEmpty {
                // The JSON parser refused the data.
                copy = "\(path).unreadable"
                unreadable = true
            } catch {
                // The data is JSON, but the type refused it, so the value is the default.
            }
        } else {
            log.worked(.read(file: path))
        }
        let saver = FileSaver(
            path: path, what: what, copy: copy, unreadable: unreadable, maxBytes: maxBytes,
            form: form, steps: steps, log: log)
        return Opened(value: value, saver: saver)
    }

    // Save a value on the blocking executor: the copy and the write wait for a full sync of the
    // file.
    package func save(_ value: some Encodable & Sendable) async -> SaveResult {
        await BlockingExecutor.run { self.write(value) }
    }

    // Run one save now, on the current thread. A caller in async code uses save(_:), or runs this
    // call on the blocking executor.
    package func write(_ value: some Encodable) -> SaveResult {
        let data: Data
        do {
            data = try JSONFile.encode(value, form: form)
        } catch {
            return .failed(FileError(error, call: .save, path: path))
        }
        if let maxBytes, JSONFile.compactSize(ofStoreText: data) > maxBytes {
            log.record(.tooLarge(file: path, what: what, limit: maxBytes))
            return .skipped
        }
        return step.withLock { state in
            if case .copyFirst(let target, let logged, let failed) = state {
                do {
                    try JSONFile.copy(path, to: target)
                    if logged { log.record(.keptUnreadableCopy(file: path, copy: target)) }
                    state = .save
                } catch {
                    if !failed {
                        let failure = FileError(error, call: .copy(to: target), path: path)
                        log.record(
                            .copyFailed(file: path, copy: target, what: what, error: failure))
                    }
                    state = .copyFirst(target, logged: logged, failed: true)
                    return .skipped
                }
            }
            do {
                try JSONFile.write(data, to: URL(fileURLWithPath: path), steps: steps)
                return .saved
            } catch {
                return .failed(FileError(error, call: .save, path: path))
            }
        }
    }
}

// The one save task of a store file, for a store on the main actor. A save gives the newest
// value. The task writes it off the main actor, one write at a time. A value that waits while a
// write runs gives its place to a newer value, so the file gets the newest value with the fewest
// writes. A failed write logs one line, and the log hears of the first one that saves in a run and
// of each one that saves after a failure.
// Each save gets a generation: one more than the save before it. saved(_:) gives the result of
// the first write whose generation is at least the generation of a save, so a store can wait
// until the file holds a change before it acts on it.
// With retries, a write that failed runs again on its own, with the same value and generation,
// after 5 seconds, then 30, then every minute, until one saves or a new save takes its place, and
// only the first failure in a row is logged. No store has it unless it asks, and ended hears the
// generation and the result of every write, in the turn it ends.
@MainActor
package final class SaveQueue<Value: Encodable & Sendable> {
    private let saver: FileSaver
    // The clock the retries wait on, or nil for a queue that has none.
    private let retries: (any Clock<Duration>)?
    private let ended: (@MainActor (Int, Bool) -> Void)?
    // The newest value, kept for the retries until it's saved.
    private var newest: Value?
    // The failures since the last write that saved, and the wait before the next try.
    private var failures = 0
    private var hasSaved = false
    private var retry: Task<Void, Never>?
    // The value that waits for its write, with its generation.
    private var waiting: (generation: Int, value: Value)?
    // The save task. nil when no write runs and no value waits.
    package private(set) var task: Task<Void, Never>?
    // The generation of the last save. The value of the open is generation 0.
    package private(set) var generation = 0
    // The last write that ended. The value of the open counts as saved, because a new open reads
    // the same value again.
    private var written = (generation: 0, saved: true)
    // The calls of saved(_:) that wait for the write of their generation.
    private var waiters: [(generation: Int, wake: CheckedContinuation<Bool, Never>)] = []

    package convenience init(_ saver: FileSaver) {
        self.init(saver, retries: nil, ended: nil)
    }

    package init(
        _ saver: FileSaver, retries: (any Clock<Duration>)?,
        ended: (@MainActor (Int, Bool) -> Void)?
    ) {
        self.saver = saver
        self.retries = retries
        self.ended = ended
    }

    deinit { retry?.cancel() }

    // True when each save has ended, and the last write failed or wrote nothing.
    package var lastWriteFailed: Bool {
        written.generation == generation && !written.saved
    }

    // Save the value after the write that runs. The task ends after the write of the newest
    // value, so it also ends after each earlier write.
    @discardableResult
    package func save(_ value: Value) -> Task<Void, Never> {
        generation += 1
        if retries != nil { newest = value }
        return write(value)
    }

    // Writes a value that failed again now rather than at its next retry, once the write that
    // runs has ended, and gives the generation the file holds, or nil when the last write failed.
    // That isn't the newest one when a save came in the moment the write ended. With nothing
    // unsaved it writes nothing.
    @discardableResult
    package func retryNow() async -> Int? {
        await task?.value
        if lastWriteFailed, let newest { await write(newest).value }
        return written.saved ? written.generation : nil
    }

    @discardableResult
    private func write(_ value: Value) -> Task<Void, Never> {
        retry?.cancel()
        retry = nil
        waiting = (generation, value)
        if let task { return task }
        let task = Task {
            while let next = waiting {
                waiting = nil
                let result = await saver.save(next.value)
                if result == .saved {
                    if failures > 0 { saver.log.record(.savedAgain(what: saver.what)) }
                    // The run before this one can have ended while the save still failed.
                    if failures > 0 || !hasSaved { saver.log.worked(.saved(what: saver.what)) }
                    hasSaved = true
                }
                failures = result == .saved ? 0 : failures + 1
                if case .failed(let failure) = result, retries == nil || failures == 1 {
                    saver.log.record(.saveFailed(what: saver.what, error: failure))
                }
                finish(next.generation, saved: result == .saved)
            }
            self.task = nil
            if lastWriteFailed { startRetry() } else { newest = nil }
        }
        self.task = task
        return task
    }

    private func startRetry() {
        guard let retries else { return }
        let waits: [Duration] = [.seconds(5), .seconds(30), .seconds(60)]
        let wait = waits[min(failures, waits.count) - 1]
        retry = Task { [weak self] in
            guard (try? await retries.sleep(for: wait)) != nil, !Task.isCancelled,
                let self, let newest
            else { return }
            write(newest)
        }
    }

    // True when the file holds the value of the generation: the first write whose generation is
    // at least this generation saved. A failed write and a write that the saver skipped give
    // false.
    package func saved(_ generation: Int) async -> Bool {
        if written.generation >= generation { return written.saved }
        return await withCheckedContinuation { waiters.append((generation, $0)) }
    }

    // Record the end of the write of the generation, and wake each call that waits for it.
    private func finish(_ ended: Int, saved: Bool) {
        written = (ended, saved)
        self.ended?(ended, saved)
        let due = waiters.filter { $0.generation <= ended }
        waiters.removeAll { $0.generation <= ended }
        for waiter in due { waiter.wake.resume(returning: saved) }
    }
}
