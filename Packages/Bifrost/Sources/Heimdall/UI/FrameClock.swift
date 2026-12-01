import AppKit
import QuartzCore

// Something that calls onFrame once a frame while it runs. The frame clock starts it when a batch
// waits and stops it when none does, so nothing ticks while a module's screen is still.
@MainActor
package protocol FrameTicker: AnyObject {
    var onFrame: (@MainActor () -> Void)? { get set }
    var isRunning: Bool { get }
    func start()
    func stop()
}

// The target of the display link. The link keeps its target, so the target keeps the ticker only
// weakly, and the ticker's deinit stops the link.
@MainActor
private final class DisplayLinkTarget: NSObject {
    private weak var ticker: DisplayLinkTicker?

    init(_ ticker: DisplayLinkTicker) {
        self.ticker = ticker
    }

    @objc func displayFrame(_ link: CADisplayLink) {
        ticker?.displayFrame()
    }
}

// Ticks with the display of a window, through the window's display link, which is paused while
// the ticker is stopped. With no window to follow, each start hops the main queue once instead.
@MainActor
package final class DisplayLinkTicker: FrameTicker {
    package var onFrame: (@MainActor () -> Void)?
    package private(set) var isRunning = false
    private let window: @MainActor () -> NSWindow?
    private var link: CADisplayLink?
    private weak var linkWindow: NSWindow?
    private var hopping = false

    package init(window: @escaping @MainActor () -> NSWindow?) {
        self.window = window
    }

    isolated deinit {
        link?.invalidate()
    }

    // A start while running still looks at the window again, so a link whose window has gone
    // is made again for the current one and a stalled clock gets going.
    package func start() {
        isRunning = true
        guard let window = window() else {
            if !hopping {
                hopping = true
                Task { @MainActor [weak self] in self?.hopped() }
            }
            return
        }
        hopping = false
        if link == nil || linkWindow !== window {
            link?.invalidate()
            let made = window.displayLink(
                target: DisplayLinkTarget(self),
                selector: #selector(DisplayLinkTarget.displayFrame(_:)))
            made.add(to: .main, forMode: .common)
            link = made
            linkWindow = window
        }
        link?.isPaused = false
    }

    package func stop() {
        isRunning = false
        hopping = false
        link?.isPaused = true
    }

    fileprivate func displayFrame() {
        guard isRunning else { return }
        onFrame?()
    }

    // The hop stands in for one frame and leaves the ticker stopped, so the clock starts it again
    // if a batch still waits.
    private func hopped() {
        guard hopping else { return }
        hopping = false
        isRunning = false
        onFrame?()
    }
}

// Applies the batches that modules' runtimes post to their relays, at most once a frame, to the
// mirror trees the building block views draw. The ticker only runs while a batch waits that a
// frame can do something with.
//
// Each batch carries the generation of the attach it was sent under. A frame applies the batches
// of the mirror's own generation and drops older ones, which the mirror's snapshot already holds.
// A newer batch can get here before the panel resets its mirror to the attach that sent it, so it
// waits here, along with everything after it, until that reset and the next frame.
@MainActor
package final class FrameClock {
    @MainActor
    private final class Feed {
        let relay: ScreenRelay
        let mirror: MirrorTree
        let overflowed: @MainActor () -> Void
        // Batches taken from the relay that wait for the mirror's reset, oldest first.
        var waiting: [ScreenRelay.Posted] = []

        init(
            relay: ScreenRelay, mirror: MirrorTree, overflowed: @escaping @MainActor () -> Void
        ) {
            self.relay = relay
            self.mirror = mirror
            self.overflowed = overflowed
        }

        // True when a frame would apply or drop something here. A runtime's generations only go
        // up, so when the first waiting batch is newer than the mirror, so is the rest.
        var hasWork: Bool {
            if relay.hasPending { return true }
            guard let first = waiting.first else { return false }
            return first.generation <= mirror.generation
        }

        // A relay that went over its bound dropped what it held, so the batches waiting here can't
        // be applied in step either, and the owner is asked to reset the mirror from a snapshot.
        func flush() {
            let taken = relay.takeAll()
            if taken.overflowed {
                waiting.removeAll()
                overflowed()
            }
            waiting.append(contentsOf: taken.batches)
            var done = 0
            for item in waiting {
                if item.generation > mirror.generation { break }
                if item.generation == mirror.generation { mirror.apply(item.batch) }
                done += 1
            }
            waiting.removeFirst(done)
        }
    }

    private let ticker: any FrameTicker
    private var feeds: [Int: Feed] = [:]
    private var lastToken = 0

    package init(ticker: any FrameTicker) {
        self.ticker = ticker
        ticker.onFrame = { [weak self] in self?.frame() }
    }

    // Feeds a relay's batches to a mirror until remove(_:) with the token this gives. A relay
    // carries one run's batches, and each run counts its attaches from 1 again, so a new run of
    // a module gets its own relay and token: remove the old run's token, then add the new relay
    // before the run's first attach. Adding puts the mirror back to generation 0, so the new
    // run's batches wait for its first reset while the old tree stays on screen, rather than
    // landing on the old tree with a generation that happens to match. overflowed runs on the
    // frame that finds the relay went over its bound, and it should attach again, so the mirror
    // gets a reset from the shadow tree's snapshot.
    package func add(
        _ relay: ScreenRelay, to mirror: MirrorTree,
        overflowed: @escaping @MainActor () -> Void = {}
    ) -> Int {
        lastToken += 1
        feeds[lastToken] = Feed(relay: relay, mirror: mirror, overflowed: overflowed)
        mirror.awaitFirstReset()
        mirror.onReset = { [weak self] in self?.needFrame() }
        needFrame()
        return lastToken
    }

    // Stops feeding a relay, and drops any of its batches still waiting.
    package func remove(_ token: Int) {
        guard let feed = feeds.removeValue(forKey: token) else { return }
        if !feeds.values.contains(where: { $0.mirror === feed.mirror }) {
            feed.mirror.onReset = nil
        }
        if !hasWork { ticker.stop() }
    }

    // Asks for a frame if a batch waits that one could apply or drop. A relay's wake calls this
    // through a main-actor task, and a mirror's reset calls it too.
    package func needFrame() {
        if hasWork { ticker.start() }
    }

    private var hasWork: Bool {
        feeds.values.contains { $0.hasWork }
    }

    private func frame() {
        for feed in feeds.values { feed.flush() }
        if hasWork { ticker.start() } else { ticker.stop() }
    }
}
