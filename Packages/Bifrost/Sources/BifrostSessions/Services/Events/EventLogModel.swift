// The one Event log of the app (docs/behaviour/panels.md, The Event log). The model keeps the log
// (EventLog), and the panel shows its entries.
//
// - read(_:) reads the state events of the registry (RegistryService.events) in one task and
//   adds each one to the log. The stream has one reader: this task. With no reader, the stream
//   keeps the newest 1000 events, so the first read can give old events.
// - line(_:) adds a line of Bifrost for the user and record(_:) what went wrong, at the time of
//   now.
// - entries is the log at the last send of the batcher (EventBatcher). It changes at most once
//   each 250 ms, so the panel that follows it does no work for each single event of a flood.
// - open(_:) gives the log its file. Bifrost's own lines and records go there at once, and then at
//   most once each two seconds. A save that fails only goes to the system log: an entry about it
//   would need the next save.
import BifrostFoundation
import Foundation
import Observation

// The entry that a link asked for, or nil when it has gone. Each ask has its own number, so asking
// for the same one again shows it again.
package struct LogAsk: Sendable, Equatable {
    package var number: Int
    package var entry: Int?
}

@MainActor
@Observable
package final class EventLogModel {
    package static let file = "event-log.json"
    package static let saveGap = Duration.seconds(2)

    // What a link asked for, until the panel has shown it.
    package private(set) var asked: LogAsk?
    @ObservationIgnored private var asks = 0
    // The entries of the log at the last send of the batcher, the oldest first.
    package private(set) var entries: [LogEntry] = []
    @ObservationIgnored private var log: EventLog
    @ObservationIgnored private let now: () -> Date
    // The batcher has a closure with self, so it comes after the other values.
    @ObservationIgnored private var batcher: EventBatcher?
    @ObservationIgnored private var reading: Task<Void, Never>?
    // nil while the log has no file.
    @ObservationIgnored private var saves: SaveQueue<SavedLog>?
    @ObservationIgnored private let saveSlot: TimerSlot
    // True when the file doesn't have the last change yet.
    @ObservationIgnored private var unsaved = false

    // now gives the wall time of a line or a record.
    package init(
        clock: any Clock<Duration>, now: @escaping () -> Date = Date.init,
        max: Int = EventLog.max
    ) {
        log = EventLog(max: max)
        self.now = now
        saveSlot = TimerSlot(clock: clock)
        batcher = EventBatcher(clock: clock) { [weak self] _ in self?.publish() }
    }

    isolated deinit {
        reading?.cancel()
    }

    // Read what the file in the folder kept, and save there from now on. A file that can't be read
    // stays as it is, and then nothing goes to disk. One that makes no sense is only a log, so the
    // next save goes over it.
    package func open(
        _ folder: URL, log store: any StoreLog = SystemStoreLog(), steps: WriteSteps = .system
    ) async {
        guard saves == nil else { return }
        let file = folder.appending(path: Self.file)
        let read = await BlockingExecutor.run { Self.read(file) }
        switch read {
        case .failure(let failure):
            store.record(.readFailed(file: file.path, what: "the Event log", error: failure))
            return
        case .success(let saved):
            saves = SaveQueue(FileSaver.new(file, what: "the Event log", steps: steps, log: store))
            log.restore(saved, at: now().millisecondsSince1970)
            publish()
            // What was too old goes from the file as well.
            if !saved.entries.isEmpty || unsaved { changed() }
        }
    }

    private nonisolated static func read(_ file: URL) -> Result<SavedLog, FileError> {
        do {
            let data = try JSONFile.read(file)
            let saved = data.flatMap { try? JSONDecoder().decode(SavedLog.self, from: $0) }
            return .success(saved ?? SavedLog(entries: []))
        } catch {
            return .failure(FileError(error, call: .read, path: file.path))
        }
    }

    // One of the entries that the file has changed.
    private func changed() {
        unsaved = true
        guard saves != nil, !saveSlot.isRunning else { return }
        _ = save()
        saveSlot.start(after: Self.saveGap) { [weak self] in
            if self?.unsaved == true { self?.changed() }
        }
    }

    private func save() -> Task<Void, Never>? {
        guard let saves, unsaved else { return saves?.task }
        unsaved = false
        return saves.save(log.saved(at: now().millisecondsSince1970))
    }

    // Save now, and wait until the file has it. A quit calls this.
    package func saveNow() async {
        await save()?.value
    }

    // Empty the log, on disk as well.
    package func clear() {
        log.clear()
        unsaved = true
        _ = save()
        publish()
    }

    // Read the events of the stream until it ends or until stop(). A second call does nothing.
    package func read(_ events: AsyncStream<HookEvent>) {
        guard reading == nil else { return }
        reading = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.append([event])
            }
        }
    }

    // The task that reads the events, or nil. A test waits for it.
    package var readTask: Task<Void, Never>? { reading }

    // The task of the gap of the batcher while it waits or sends, or nil. A test waits for the
    // end of the gap, so a second batch would be in the entries.
    package var batchTimer: Task<Void, Never>? { batcher?.timer }

    package func append(_ events: [HookEvent]) {
        // A failed turn is a record, and a turn that ends well can close one.
        let isKept = events.contains {
            $0.name == .stopFailure || $0.name == .stop && log.hasProblems
        }
        batcher?.push(log.append(events))
        if isKept { changed() }
    }

    // Add a line for the user each time.
    package func line(
        _ text: String, from source: LogSource = .bifrost, about: LogSubject? = nil
    ) {
        batcher?.push([
            log.line(text, at: now().millisecondsSince1970, from: source, about: about)
        ])
        changed()
    }

    // Write down that something went wrong (EventLog.record).
    package func record(_ record: LogRecord) {
        batcher?.push([log.record(record, at: now().millisecondsSince1970)])
        changed()
    }

    // The task worked, so what was wrong with it is over (EventLog.worked).
    package func worked(_ task: LogTask) {
        let over = log.worked(task, at: now().millisecondsSince1970)
        guard !over.isEmpty else { return }
        batcher?.push(over)
        changed()
    }

    // Have the panel show what went wrong with a thing (EventLog.find). The caller opens the panel.
    package func show(_ subject: LogSubject) {
        asks += 1
        asked = LogAsk(number: asks, entry: log.find(subject))
    }

    package func tookAsked() { asked = nil }

    // Something went wrong with it that hasn't worked since, as the panel shows it now.
    package func hasProblem(_ subject: LogSubject) -> Bool {
        entries.contains {
            $0.about == subject && $0.severity > .info && $0.run?.worked == nil
        }
    }

    // The two calls above for a part of Bifrost that doesn't know the log.
    package var writer: LogWriter {
        LogWriter(
            record: { [weak self] in self?.record($0) },
            worked: { [weak self] in self?.worked($0) })
    }

    // Stop the read and the batcher. The entries do not change after a stop.
    package func stop() {
        reading?.cancel()
        batcher?.stop()
        saveSlot.stop()
    }

    // The batcher sent: the panel gets the log of now. The log has each entry of the batch.
    private func publish() {
        entries = log.entries
    }
}
