import CoreServices
import Foundation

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

// Watches folders through a FolderReconciler, which looks at the files themselves whenever kqueue,
// FSEvents or the poll says something may have changed, and reports each name whose lstat
// signature changed. So a write in place, a file renamed over the name (a bundler's or an editor's
// safe save), a new file and a folder removed and made again all count, and FSEvents running late
// or losing events doesn't lose a change. Every changed name is reported, and one may come twice
// (FolderReconciler says when). latency is how long FSEvents gathers events before it hands them
// over.
//
// Each look's changes hop to the main actor in a Task, and they're reported there to whatever is
// watched by then: a stop, or a watch that no longer has the folder or the name, drops them, while
// a watch set again with the same folder carries a change that was on its way. A folder that's new
// to the watch starts from a snapshot of how it is, so nothing from before is reported.
//
// Polling runs on poll's one timer while this watches anything. The hub only watches while
// Developer mode is on and a dev module is loaded, so only then does Bifrost poll.
@MainActor
package final class FolderWatcher: FolderWatching {
    private let reconciler: FolderReconciler
    private let receiver: Receiver

    package convenience init(latency: Duration = .milliseconds(200), poll: FolderPoll = .shared) {
        self.init(latency: latency, poll: poll, sources: .all)
    }

    // sources says what starts a look, so a test can hold an event back from some of them, and
    // duringLook runs in each look at a folder straight after the folder's snapshot.
    init(
        latency: Duration = .milliseconds(200), poll: FolderPoll, sources: FolderReconciler.Sources,
        duringLook: (@Sendable () -> Void)? = nil
    ) {
        let receiver = Receiver()
        self.receiver = receiver
        reconciler = FolderReconciler(
            latency: latency, poll: poll, sources: sources, duringLook: duringLook
        ) { changes in
            Task { @MainActor in receiver.deliver(changes) }
        }
    }

    isolated deinit {
        stop()
    }

    package func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        guard !folders.isEmpty, !names.isEmpty else {
            stop()
            return
        }
        receiver.current = Receiver.Watch(folders: folders, names: names, onChange: onChange)
        reconciler.watch(folders, names: names)
    }

    package func stop() {
        receiver.current = nil
        reconciler.watch([], names: [])
    }

    // MARK: For the tests

    // Asks for a look at every folder, as a poll's tick does, from any queue.
    nonisolated func hint() {
        reconciler.hintAll()
    }

    // Hands the reconciler a batch of FSEvents as the stream would.
    func receive(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        reconciler.receive(paths, flags: flags)
    }

    // Waits until everything already on the reconciler's queue has run.
    func drain() {
        reconciler.queue.sync {}
    }

    var counts: FolderReconciler.Counts { reconciler.counts }

    // How many of the reports sent to the main actor have run there.
    var deliveries: Int { receiver.deliveries }
}

// What's watched on the main actor, which each look's changes are reported to when they get there.
@MainActor
private final class Receiver {
    struct Watch {
        var folders: Set<String>
        var names: Set<String>
        var onChange: @MainActor (_ folder: String, _ name: String) -> Void
    }

    var current: Watch?
    private(set) var deliveries = 0

    func deliver(_ changes: [FolderChange]) {
        deliveries += 1
        for change in changes {
            guard let current, current.folders.contains(change.folder),
                current.names.contains(change.name)
            else { continue }
            current.onChange(change.folder, change.name)
        }
    }
}
