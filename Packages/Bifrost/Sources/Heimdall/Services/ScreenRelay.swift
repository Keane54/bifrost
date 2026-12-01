import Synchronization

// What a panel gets when it attaches to a running module: the attach's generation and a snapshot
// that builds the module's tree from nothing.
package struct ScreenAttach: Sendable {
    package let generation: Int
    package let snapshot: CheckedBatch

    package init(generation: Int, snapshot: CheckedBatch) {
        self.generation = generation
        self.snapshot = snapshot
    }
}

// Carries checked batches from a module's runtime to the main actor. The runtime posts from its
// own actor and the frame clock takes them all at once, so batches wait here for at most a frame.
// Each batch keeps the generation of the attach it was sent under, so the mirror can drop the ones
// a newer snapshot already holds.
//
// The batches waiting here are kept under a bound (ModuleLimits.screenBacklog), as frames can stop
// coming while the module keeps sending. Past it, the relay drops everything it holds, along with
// any later batch of the same attach, as the mirror can't apply those in step any more, and the
// next take says so, so the panels can draw the module again from a new attach's snapshot. A
// newer attach's batches come through as usual.
package final class ScreenRelay: Sendable {
    // A batch with the generation of the attach it was sent under.
    package typealias Posted = (generation: Int, batch: CheckedBatch)

    private struct Pending {
        var batches: [Posted] = []
        var bytes = 0
        // True from going over the bound until a take reports it.
        var overflowed = false
        // The attach whose batches went over the bound. Its later batches are dropped too.
        var droppedThrough: Int?
    }

    private let pending = Mutex(Pending())
    private let backlog: Int
    private let wake: @Sendable () -> Void

    // wake runs only when the relay goes from empty to holding something, so a burst of batches
    // asks for one frame.
    package init(
        backlog: Int = ModuleLimits.standard.screenBacklog, wake: @escaping @Sendable () -> Void
    ) {
        self.backlog = backlog
        self.wake = wake
    }

    // bytes is the size of the line the batch came in, which stands for what it holds.
    package func post(_ batch: CheckedBatch, generation: Int, bytes: Int) {
        let wasEmpty = pending.withLock { p -> Bool in
            if let dropped = p.droppedThrough {
                if generation <= dropped { return false }
                p.droppedThrough = nil
            }
            let wasEmpty = p.batches.isEmpty && !p.overflowed
            p.batches.append((generation: generation, batch: batch))
            p.bytes += bytes
            if p.bytes > backlog {
                p.batches.removeAll()
                p.bytes = 0
                p.overflowed = true
                p.droppedThrough = generation
            }
            return wasEmpty
        }
        if wasEmpty { wake() }
    }

    // Everything posted since the last take, oldest first, and whether the relay went over its
    // bound and dropped batches since then.
    package func takeAll() -> (batches: [Posted], overflowed: Bool) {
        pending.withLock { p in
            defer {
                p.batches.removeAll()
                p.bytes = 0
                p.overflowed = false
            }
            return (p.batches, p.overflowed)
        }
    }

    // The batches of takeAll.
    package func take() -> [Posted] {
        takeAll().batches
    }

    package var hasPending: Bool { pending.withLock { !$0.batches.isEmpty || $0.overflowed } }
}
