import CoreServices
import Darwin
import Dispatch
import Foundation
import Synchronization

// One name in one watched folder whose file changed, by the folder as it was given.
struct FolderChange: Hashable, Sendable {
    var folder: String
    var name: String
}

// A file's device and inode, which is what a kqueue watch follows.
struct FileIdentity: Hashable, Sendable {
    var device: dev_t
    var inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

// What lstat says about one name. A rename over the name always brings a new inode, and a write
// in place a new size or new times, so any change to the file shows here as a new signature.
struct FileSignature: Equatable, Sendable {
    struct Stamp: Equatable, Sendable {
        var seconds: Int
        var nanoseconds: Int

        init(_ time: timespec) {
            seconds = time.tv_sec
            nanoseconds = time.tv_nsec
        }
    }

    var identity: FileIdentity
    var mode: mode_t
    var size: off_t
    var modified: Stamp
    var changed: Stamp

    init(_ info: stat) {
        identity = FileIdentity(info)
        mode = info.st_mode
        size = info.st_size
        modified = Stamp(info.st_mtimespec)
        changed = Stamp(info.st_ctimespec)
    }

    var isFile: Bool { mode & S_IFMT == S_IFREG }

    // The signature of what's at the path, or nil when nothing is. following follows a link at
    // the end of the path, as a watched folder can be one, while a watched name never is.
    static func of(_ path: String, following: Bool = false) -> FileSignature? {
        var info = stat()
        let found = following ? stat(path, &info) : lstat(path, &info)
        return found == 0 ? FileSignature(info) : nil
    }
}

// One kqueue watch (EVFILT_VNODE, through a file system object source) on whatever was at a path
// when it was armed. It keeps that item's identity, so a look can tell when the path names a new
// item and the watch needs arming again. O_EVTONLY opens the item for events only, and the source
// closes the descriptor when it's cancelled. O_NONBLOCK keeps the open from waiting, as opening a
// FIFO otherwise waits for a writer, which would stop every look on the queue for good, and the
// watch is only kept on the type it's for.
//
// A folder's watch fires when an entry in it is made, removed or renamed, which covers new files,
// publications and safe saves, and when the folder itself goes. A file's fires on a write in
// place too, and on its removal or a rename, after which the next look arms the new file.
private struct VnodeWatch {
    let identity: FileIdentity
    private let source: any DispatchSourceFileSystemObject

    // nil when nothing can be opened at the path, or what's there isn't a regular file for a
    // file's watch or a folder for a folder's. A file's watch never follows a link.
    init?(
        _ path: String, file: Bool, queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) {
        let descriptor = open(
            path, O_EVTONLY | O_CLOEXEC | O_NONBLOCK | (file ? O_NOFOLLOW : 0))
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
            info.st_mode & S_IFMT == (file ? S_IFREG : S_IFDIR)
        else {
            close(descriptor)
            return nil
        }
        identity = FileIdentity(info)
        let events: DispatchSource.FileSystemEvent =
            file
            ? [.write, .extend, .attrib, .link, .delete, .rename, .revoke]
            : [.write, .delete, .rename, .revoke]
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setEventHandler { handler() }
        source.setCancelHandler { close(descriptor) }
        source.activate()
    }

    func cancel() {
        source.cancel()
    }
}

// The reconciler behind FolderWatcher. Every event, whichever source it comes from, only says
// "look at this folder": a look lstats each watched name, compares what it finds with the last
// snapshot and reports each name whose signature changed. So a duplicate or a late event finds
// nothing new, and a missed one is found by the next look, whatever starts it.
//
// Every changed name is reported and none is missed, but one may come twice. A rename shows the
// file under its new name a moment before it stamps the file's change time, so a look between the
// two reports the name, and so does the next one. The hub doesn't mind: it waits for the files to
// go quiet, and leaves a module alone when its folder holds the build it already runs.
//
// Three sources start a look:
// - kqueue on each folder, on each watched file that's there and on each folder's parent, so a
//   rename into the folder, a write in place and the folder itself going or coming back all fire
//   straight away. A look re-arms any watch whose path now names a new inode before it takes its
//   snapshot, so a change before the re-arm is in the snapshot and one after it fires the new
//   watch.
// - FSEvents over the same folders, with no name filter, only as a hint, as on a busy Mac
//   fseventsd has run minutes late or lost events for every client. MustScanSubDirs, UserDropped
//   and KernelDropped start a look at every folder, while RootChanged, wrapped event ids and a
//   stream that wouldn't start make a new stream.
// - FolderPoll's timer, which looks at every folder once a second while anything is watched.
//
// Looks run on the poll's serial queue and coalesce: a hint while one is waiting to start only
// adds its folders to it, and a hint while one runs starts exactly one more after it. Everything
// the kqueue sources and the stream do runs on that queue too, and the state sits behind a lock
// as well so the tests can read the counts from the main actor.
final class FolderReconciler: Sendable {
    struct Sources: OptionSet, Sendable {
        let rawValue: Int

        static let kqueue = Sources(rawValue: 1 << 0)
        static let fsEvents = Sources(rawValue: 1 << 1)
        static let poll = Sources(rawValue: 1 << 2)
        static let all: Sources = [.kqueue, .fsEvents, .poll]
    }

    // What's waiting for the next look.
    private struct Pending {
        var scheduled = false
        var everything = false
        var folders: Set<String> = []
    }

    // One watched folder: its real path, which FSEvents reports, its own identity and watch, and
    // each name's last signature and watch.
    private struct Folder {
        struct File {
            var signature: FileSignature?
            var watch: VnodeWatch?
        }

        var real: String
        var identity: FileIdentity?
        var watch: VnodeWatch?
        var files: [String: File] = [:]

        // True when an FSEvents path is the folder or something inside it.
        func holds(_ path: String) -> Bool {
            path == real || path.hasPrefix(real.hasSuffix("/") ? real : real + "/")
        }

        func cancel() {
            watch?.cancel()
            for file in files.values { file.watch?.cancel() }
        }
    }

    private struct State {
        var names: Set<String> = []
        var folders: [String: Folder] = [:]
        // Each folder's parent's watch, which fires when the folder is removed, made again or
        // renamed.
        var parents: [String: VnodeWatch] = [:]
        var stream: FSEventStreamRef?
        // The real paths the stream watches.
        var streamRoots: [String] = []
        // For the tests: how many looks have started, how many FSEvents streams, how many reports
        // have gone to the main actor, and the number of the last look that found a change.
        var looks = 0
        var streams = 0
        var sent = 0
        var lastFinding = 0
    }

    private static let rescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped)
    private static let renewFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagEventIdsWrapped)

    let queue: DispatchQueue
    private let poll: FolderPoll
    private let sources: Sources
    private let latency: CFTimeInterval
    private let report: @Sendable ([FolderChange]) -> Void
    private let duringLook: (@Sendable () -> Void)?
    private let pending = Mutex(Pending())
    private let state = Mutex(State())

    // report gets each look's changes, in name order within each folder. duringLook is for the
    // tests, which run it in each look at a folder straight after the folder's snapshot.
    init(
        latency: Duration, poll: FolderPoll, sources: Sources,
        duringLook: (@Sendable () -> Void)? = nil,
        report: @escaping @Sendable ([FolderChange]) -> Void
    ) {
        queue = poll.queue
        self.poll = poll
        self.sources = sources
        self.latency = latency.timeInterval
        self.duringLook = duringLook
        self.report = report
    }

    // MARK: What's watched

    // Sets what's watched, from any queue but this one, and returns once it's in place. Folders
    // that left lose their watches, new folders and new names get a first snapshot that reports
    // nothing, and the rest carry on from their snapshots, so a change found but not yet reported
    // is neither lost nor found twice. Polling runs while anything is watched.
    func watch(_ folders: Set<String>, names: Set<String>) {
        dispatchPrecondition(condition: .notOnQueue(queue))
        let watching = !folders.isEmpty && !names.isEmpty
        let folders = watching ? folders : []
        queue.sync {
            state.withLock { state in
                let old = Set(state.folders.keys)
                let added = names.subtracting(state.names)
                for path in old.subtracting(folders) {
                    state.folders.removeValue(forKey: path)?.cancel()
                }
                for path in old.intersection(folders) {
                    for name in state.names.subtracting(names) {
                        state.folders[path]?.files.removeValue(forKey: name)?.watch?.cancel()
                    }
                }
                state.names = watching ? names : []
                for path in folders.subtracting(old).sorted() {
                    state.folders[path] = Folder(real: Self.realPath(of: path))
                    _ = look(at: path, names: names, in: &state, then: nil)
                }
                if !added.isEmpty {
                    for path in old.intersection(folders).sorted() {
                        _ = look(at: path, names: added, in: &state, then: nil)
                    }
                }
                let parents = Set(folders.map(Self.parent(of:)))
                for (parent, watch) in state.parents where !parents.contains(parent) {
                    watch.cancel()
                    state.parents[parent] = nil
                }
                if old != folders {
                    stopStream(&state)
                    startStream(&state)
                } else {
                    followRoots(&state)
                }
            }
        }
        if watching, sources.contains(.poll) {
            poll.join(ObjectIdentifier(self)) { [weak self] in self?.hintAll() }
        } else {
            poll.leave(ObjectIdentifier(self))
        }
    }

    // MARK: Hints

    // Asks for a look at the folders.
    func hint(_ folders: Set<String>) {
        schedule { $0.folders.formUnion(folders) }
    }

    // Asks for a look at every folder.
    func hintAll() {
        schedule { $0.everything = true }
    }

    private func schedule(_ mark: (inout Pending) -> Void) {
        let start = pending.withLock { pending in
            mark(&pending)
            guard !pending.scheduled else { return false }
            pending.scheduled = true
            return true
        }
        if start { queue.async { [self] in lookNow() } }
    }

    // A batch from the stream, on the queue. A rescan or a dropped-events notice looks at every
    // folder, and so does a change to a watched path itself, which also gets a new stream.
    // Anything else is a hint for the folders it's in.
    func received(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        dispatchPrecondition(condition: .onQueue(queue))
        let all = flags.reduce(0, |)
        if all & Self.renewFlags != 0 {
            // Not from inside the stream's own callback.
            queue.async { [self] in
                state.withLock { state in
                    stopStream(&state)
                    startStream(&state)
                }
            }
        }
        if all & (Self.rescanFlags | Self.renewFlags) != 0 {
            hintAll()
            return
        }
        let folders = state.withLock { state in
            Set(
                state.folders.filter { _, folder in paths.contains { folder.holds($0) } }
                    .map(\.key))
        }
        if !folders.isEmpty { hint(folders) }
    }

    // MARK: Looking

    private func lookNow() {
        dispatchPrecondition(condition: .onQueue(queue))
        let (everything, hinted) = pending.withLock { pending in
            defer { pending = Pending() }
            return (pending.everything, pending.folders)
        }
        let changes = state.withLock { state in
            state.looks += 1
            let paths = everything ? Set(state.folders.keys) : hinted
            var changes: [FolderChange] = []
            for path in paths.sorted() {
                changes += look(at: path, names: state.names, in: &state, then: duringLook)
            }
            // A stream that wouldn't start gets another go at each look, which the poll makes
            // at least once a second, and one whose roots a look has changed is made again.
            if state.stream == nil {
                startStream(&state)
            } else {
                followRoots(&state)
            }
            return changes
        }
        guard !changes.isEmpty else { return }
        state.withLock { state in
            state.sent += 1
            state.lastFinding = state.looks
        }
        report(changes)
    }

    // Looks at one folder's names: arms its parent's watch, re-arms the folder's own watch and
    // each file's on a new inode, then takes the snapshot, and gives the names whose signature
    // changed since the last one. then runs straight after the snapshot (duringLook).
    private func look(
        at path: String, names: Set<String>, in state: inout State,
        then: (@Sendable () -> Void)?
    ) -> [FolderChange] {
        guard var folder = state.folders[path] else { return [] }
        let kqueue = sources.contains(.kqueue)
        if kqueue { armParent(of: path, in: &state) }
        let identity = FileSignature.of(path, following: true)?.identity
        if identity != folder.identity {
            folder.watch?.cancel()
            folder.watch = nil
            if kqueue, identity != nil {
                folder.watch = VnodeWatch(path, file: false, queue: queue) { [weak self] in
                    self?.hint([path])
                }
            }
            folder.identity = folder.watch?.identity ?? identity
            folder.real = Self.realPath(of: path)
        }
        var changes: [FolderChange] = []
        for name in names.sorted() {
            let file = Self.join(path, name)
            var entry = folder.files[name] ?? Folder.File()
            var signature = FileSignature.of(file)
            if kqueue {
                let wanted = signature?.isFile == true ? signature?.identity : nil
                if wanted != entry.watch?.identity {
                    entry.watch?.cancel()
                    entry.watch =
                        wanted == nil
                        ? nil
                        : VnodeWatch(file, file: true, queue: queue) { [weak self] in
                            self?.hint([path])
                        }
                    // The snapshot comes after the watch, so nothing falls between the two.
                    signature = FileSignature.of(file)
                }
            }
            if signature != entry.signature {
                changes.append(FolderChange(folder: path, name: name))
            }
            entry.signature = signature
            folder.files[name] = entry
        }
        then?()
        state.folders[path] = folder
        return changes
    }

    // Arms the watch on the folder's parent, or arms it again when the parent's been replaced.
    // When it fires, every watched folder in that parent gets a look.
    private func armParent(of path: String, in state: inout State) {
        let parent = Self.parent(of: path)
        let identity = FileSignature.of(parent, following: true)?.identity
        guard identity != state.parents[parent]?.identity else { return }
        state.parents.removeValue(forKey: parent)?.cancel()
        guard identity != nil else { return }
        state.parents[parent] = VnodeWatch(parent, file: false, queue: queue) { [weak self] in
            self?.hintFolders(in: parent)
        }
    }

    private func hintFolders(in parent: String) {
        let folders = state.withLock { state in
            Set(state.folders.keys.filter { Self.parent(of: $0) == parent })
        }
        if !folders.isEmpty { hint(folders) }
    }

    // MARK: The FSEvents stream

    // Starts a stream from now over every watched folder's real path, if FSEvents is a source and
    // anything is watched. A stream that won't start is left for the next look to try again.
    private func startStream(_ state: inout State) {
        guard sources.contains(.fsEvents), state.stream == nil, !state.folders.isEmpty else {
            return
        }
        let roots = Self.roots(of: state)
        // The stream holds the reconciler through the context's retain and release, so the
        // reconciler outlives any callback the stream is still making.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: retainReconciler, release: releaseReconciler, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot)
        guard
            let stream = FSEventStreamCreate(
                kCFAllocatorDefault, streamEvents, &context, roots as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        state.stream = stream
        state.streamRoots = roots
        state.streams += 1
    }

    // Every watched folder's real path, once each.
    private static func roots(of state: State) -> [String] {
        Set(state.folders.values.map(\.real)).sorted()
    }

    // Makes a new stream when a folder's real path has changed since the stream began, as a link
    // pointed somewhere else does, so the stream never watches a path that's no longer the folder.
    // A new stream after RootChanged starts before the look that finds the new path, so this
    // covers that too.
    private func followRoots(_ state: inout State) {
        guard state.stream != nil, Self.roots(of: state) != state.streamRoots else { return }
        stopStream(&state)
        startStream(&state)
    }

    private func stopStream(_ state: inout State) {
        guard let stream = state.stream else { return }
        state.stream = nil
        state.streamRoots = []
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    // MARK: For the tests

    struct Counts: Equatable {
        var looks: Int
        var streams: Int
        var sent: Int
        var lastFinding: Int
        var roots: [String]
    }

    var counts: Counts {
        state.withLock {
            Counts(
                looks: $0.looks, streams: $0.streams, sent: $0.sent, lastFinding: $0.lastFinding,
                roots: $0.streamRoots)
        }
    }

    // Hands the reconciler a batch as the stream would.
    func receive(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        queue.async { [self] in received(paths, flags: flags) }
    }

    // MARK: Paths

    private static func trimmed(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    static func parent(of path: String) -> String {
        let path = trimmed(path)
        guard let slash = path.lastIndex(of: "/") else { return "." }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    // The path FSEvents reports for the folder, /private/var/... for one under /var for example.
    // A folder that isn't there yet gets its parent's real path and its own name.
    private static func realPath(of path: String) -> String {
        if let real = RealPath.of(path) { return real }
        let path = trimmed(path)
        guard let slash = path.lastIndex(of: "/"), let parent = RealPath.of(Self.parent(of: path))
        else { return path }
        return join(parent, String(path[path.index(after: slash)...]))
    }
}

// FSEvents calls this on the reconciler's queue with each batch. A C callback can't capture
// anything, so the reconciler comes in through info, and with UseCFTypes the paths are a CFArray
// of strings.
private func streamEvents(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let reconciler = Unmanaged<FolderReconciler>.fromOpaque(info).takeUnretainedValue()
    let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue()
    guard let paths = (list as NSArray) as? [String] else { return }
    reconciler.received(paths, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
}

private func retainReconciler(_ info: UnsafeRawPointer?) -> UnsafeRawPointer? {
    guard let info else { return nil }
    _ = Unmanaged<FolderReconciler>.fromOpaque(info).retain()
    return info
}

private func releaseReconciler(_ info: UnsafeRawPointer?) {
    guard let info else { return }
    Unmanaged<FolderReconciler>.fromOpaque(info).release()
}
