import CoreServices
import Foundation
import Synchronization

// Tells the main actor when one of a few named files changes directly inside one of a set of
// folders. The hub watches its dev modules' folders through it, and its tests use a fake.
@MainActor
package protocol FolderWatching: AnyObject {
    // Watches the folders for a change to any of the names directly inside one of them, in place
    // of whatever was watched before, and calls onChange with the folder as it was given here and
    // the name that changed. An empty set of folders or names watches nothing.
    func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void)
    // Ends the watch, and nothing's reported after it.
    func stop()
}

// Watches folders with one FSEvents stream over all of them, with an event for each file, so a
// rewrite in place and a temporary file renamed over the name, as a bundler writes, both count.
// FSEvents gives each file's real path, /private/var/... for a folder under /var for example,
// so the watch matches each event against each folder's real path and reports the folder as it
// was given. latency is how long FSEvents gathers events before it hands them over.
//
// The stream calls back on its own queue, and each batch hops to the main actor in a Task. A
// stop, or the next watch, marks the old watch ended before the stream goes, so a batch that was
// already on its way reports nothing once it gets there. The next watch carries on from the last
// event the old one reported, and hands the new one the changes that reached the main actor's
// queue but weren't reported, so a change that was still on its way isn't lost. A folder that is
// new to the watch doesn't get that history replayed, only what happens from the watch on.
@MainActor
package final class FolderWatcher: FolderWatching {
    private let latency: CFTimeInterval
    // One serial queue for every watcher, so a test can use a second watcher to know that the
    // first one's batches have all been handed over.
    private static let queue = DispatchQueue(label: "bifrost.folder-watcher", qos: .utility)
    private var stream: FSEventStreamRef?
    private var current: FolderWatch?

    package init(latency: Duration = .milliseconds(200)) {
        let (seconds, attoseconds) = latency.components
        self.latency = Double(seconds) + Double(attoseconds) / 1e18
    }

    isolated deinit {
        stop()
    }

    package func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        // Carry on from the old watch's last reported event, or from now when nothing was watched.
        let resume = current?.resumeId
        let old = current?.roots
        let mark = FSEventsGetCurrentEventId()
        let carried = current?.end() ?? []
        stop()
        guard !folders.isEmpty, !names.isEmpty else { return }
        let watch = FolderWatch(
            folders: folders, names: names, since: old.map { ($0, mark) }, onChange: onChange)
        // The stream holds the watch through the context's retain and release, so the watch
        // outlives any callback the stream is still making.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(watch).toOpaque(), retain: retainWatch,
            release: releaseWatch, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard
            let stream = FSEventStreamCreate(
                kCFAllocatorDefault, folderEvents, &context, watch.roots as CFArray,
                resume ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        else { return }
        FSEventStreamSetDispatchQueue(stream, Self.queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
        current = watch
        watch.report(carried: carried)
    }

    // Waits until the stream has called back for every event it has so far, and returns how many
    // batches of watched changes have gone to the main actor. A test flushes until a write it made
    // has come, which leaves a batch on its way when the test stops or sets the watch again while
    // it still holds the main actor.
    @discardableResult
    func flush() -> Int {
        if let stream { FSEventStreamFlushSync(stream) }
        return current?.batchCount ?? 0
    }

    package func stop() {
        current?.end()
        current = nil
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

// One watch's folders, names and callback, which the stream's queue reads.
private struct Change: Sendable, Equatable {
    var folder: String
    var name: String
}

private final class FolderWatch: Sendable {
    // The batches that went to the main actor and haven't run, by number, and whether the watch
    // has ended. One lock for both, so a batch is either reported, or handed on at the end.
    private struct State {
        var ended = false
        var count = 0
        var pending: [Int: [Change]] = [:]
    }

    // Each folder's real path, as FSEvents reports it, to the folders given for it. Two given
    // paths can lead to the same folder, through a link, and each is reported.
    private let folders: [String: Set<String>]
    private let names: Set<String>
    // The folders that weren't watched before, with the event id at the time of this watch: their
    // events up to that id are history, which the new stream replays, and aren't reported.
    private let fresh: Set<String>
    private let freshMark: FSEventStreamEventId
    private let onChange: @Sendable @MainActor (_ folder: String, _ name: String) -> Void
    private let state = Mutex(State())
    // The id of the last event this watch reported, or of the time it began, for the next watch
    // to carry on from.
    private let reported = Mutex<FSEventStreamEventId>(FSEventsGetCurrentEventId())

    init(
        folders: Set<String>, names: Set<String>,
        since: (watched: [String], mark: FSEventStreamEventId)?,
        onChange: @escaping @Sendable @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        var real: [String: Set<String>] = [:]
        for folder in folders {
            // A folder that isn't there yet is watched by the path it was given, which is what
            // FSEvents would report for it if it came.
            let trimmed =
                folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder
            real[RealPath.of(folder) ?? trimmed, default: []].insert(folder)
        }
        self.folders = real
        self.names = names
        fresh = since.map { Set(real.keys).subtracting($0.watched) } ?? []
        freshMark = since?.mark ?? 0
        self.onChange = onChange
    }

    var batchCount: Int { state.withLock { $0.count } }

    var resumeId: FSEventStreamEventId { reported.withLock { $0 } }

    var roots: [String] { folders.keys.sorted() }

    // Ends the watch, and returns the changes of the batches that hadn't run yet.
    @discardableResult
    func end() -> [Change] {
        state.withLock { state in
            state.ended = true
            let changes = state.pending.sorted { $0.key < $1.key }.flatMap(\.value)
            state.pending = [:]
            return changes
        }
    }

    // Reports changes that the watch before this one didn't get to, for the folders and names
    // this one watches.
    func report(carried: [Change]) {
        let mine = carried.filter { change in
            names.contains(change.name) && folders.values.contains { $0.contains(change.folder) }
        }
        guard !mine.isEmpty else { return }
        Task { @MainActor [self] in
            guard !state.withLock({ $0.ended }) else { return }
            for change in mine { onChange(change.folder, change.name) }
        }
    }

    // A batch of events on the stream's queue: the paths of the files that changed, in order.
    // Only a watched name directly inside a watched folder counts, and the batch's changes reach
    // the main actor together, each once, unless the watch has ended by then.
    func report(_ paths: [String], ids: [FSEventStreamEventId]) {
        var changes: [Change] = []
        for (path, id) in zip(paths, ids) {
            guard let slash = path.lastIndex(of: "/") else { continue }
            let name = String(path[path.index(after: slash)...])
            let real = String(path[..<slash])
            guard names.contains(name), let given = folders[real] else { continue }
            if fresh.contains(real), id <= freshMark { continue }
            for folder in given.sorted() {
                let change = Change(folder: folder, name: name)
                if !changes.contains(change) { changes.append(change) }
            }
        }
        let lastId = ids.max() ?? 0
        guard !changes.isEmpty else { return }
        let number: Int? = state.withLock {
            guard !$0.ended else { return nil }
            $0.count += 1
            $0.pending[$0.count] = changes
            return $0.count
        }
        guard let number else { return }
        Task { @MainActor [self] in
            // Nil when the watch ended first, which handed these changes on.
            guard let changes = state.withLock({ $0.pending.removeValue(forKey: number) }) else {
                return
            }
            for change in changes { onChange(change.folder, change.name) }
            reported.withLock { $0 = max($0, lastId) }
        }
    }
}

// FSEvents calls this on the stream's queue with each batch. A C callback can't capture
// anything, so the watch comes in through info, and with UseCFTypes the paths are a CFArray of
// strings. It sits outside any actor, as the queue isn't the main thread.
private func folderEvents(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let watch = Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue()
    let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue()
    guard let paths = (list as NSArray) as? [String] else { return }
    watch.report(paths, ids: Array(UnsafeBufferPointer(start: ids, count: count)))
}

private func retainWatch(_ info: UnsafeRawPointer?) -> UnsafeRawPointer? {
    guard let info else { return nil }
    _ = Unmanaged<FolderWatch>.fromOpaque(info).retain()
    return info
}

private func releaseWatch(_ info: UnsafeRawPointer?) {
    guard let info else { return }
    Unmanaged<FolderWatch>.fromOpaque(info).release()
}
