import AppKit
import BifrostTestSupport
import Testing

@testable import Heimdall

// The frame clock takes batches from a relay and applies them to a mirror at most once a frame,
// and its ticker only runs while a batch waits.

// A ticker the test drives. It counts how often it starts, and a frame only comes when the test
// fires one while it runs, the way a display link only fires while it isn't paused.
@MainActor
final class ManualTicker: FrameTicker {
    var onFrame: (@MainActor () -> Void)?
    private(set) var isRunning = false
    private(set) var starts = 0

    func start() {
        if !isRunning { starts += 1 }
        isRunning = true
    }

    func stop() {
        isRunning = false
    }

    func fire() {
        guard isRunning else { return }
        onFrame?()
    }
}

// A relay that wakes the clock the way a module's relay does, through a main-actor task.
private func wakingRelay(_ clock: FrameClock) -> ScreenRelay {
    ScreenRelay(wake: { Task { @MainActor in clock.needFrame() } })
}

// A clock on a manual ticker, feeding one relay to one mirror.
@MainActor
private struct ClockRig {
    let ticker: ManualTicker
    let clock: FrameClock
    let mirror: MirrorTree
    let relay: ScreenRelay
    let token: Int

    init() {
        let ticker = ManualTicker()
        let clock = FrameClock(ticker: ticker)
        self.ticker = ticker
        self.clock = clock
        mirror = MirrorTree()
        relay = wakingRelay(clock)
        token = clock.add(relay, to: mirror)
    }

    func reset(_ generation: Int, _ ops: [ScreenOp] = []) {
        mirror.reset(ScreenAttach(generation: generation, snapshot: CheckedBatch(ops: ops)))
    }

    // The text of the panel's text node (3).
    var text: String? { mirror.panel("main")?.children.first?.children.first?.text }
}

@MainActor
private final class FrameCount {
    var value = 0
}

@MainActor
@Suite("Frame clock", .testTimeLimit)
struct FrameClockTests {
    @Test func theTickerRunsOnlyWhileABatchWaits() async {
        let rig = ClockRig()
        rig.reset(1)
        rig.clock.needFrame()
        #expect(!rig.ticker.isRunning)
        rig.relay.post(CheckedBatch(ops: panelOps("main", text: "hi")), generation: 1, bytes: 1)
        #expect(await waitUntil { rig.ticker.isRunning })
        rig.ticker.fire()
        expectEqual(rig.text, "hi")
        #expect(!rig.ticker.isRunning)
        expectEqual(rig.ticker.starts, 1)
    }

    @Test func twoBatchesBeforeAFrameApplyInOneFlush() async {
        let rig = ClockRig()
        rig.reset(1)
        rig.relay.post(CheckedBatch(ops: panelOps("main", text: "first")), generation: 1, bytes: 1)
        rig.relay.post(CheckedBatch(ops: [.setText(3, "second")]), generation: 1, bytes: 1)
        #expect(await waitUntil { rig.ticker.isRunning })
        expectEqual(rig.ticker.starts, 1)
        rig.ticker.fire()
        expectEqual(rig.text, "second")
        #expect(!rig.ticker.isRunning)
    }

    @Test func anOlderGenerationIsDropped() async {
        let rig = ClockRig()
        rig.reset(2, panelOps("main", text: "fresh"))
        let before = outline(rig.mirror.root)
        rig.relay.post(CheckedBatch(ops: [.setText(3, "stale")]), generation: 1, bytes: 1)
        #expect(await waitUntil { rig.ticker.isRunning })
        rig.ticker.fire()
        expectEqual(outline(rig.mirror.root), before)
        #expect(!rig.ticker.isRunning)
    }

    // The attach race: batches sent under a new attach can reach the clock before the panel
    // resets its mirror to that attach's snapshot, and they wait for the reset instead of being
    // lost, then go on the next frame in the order they came.
    @Test func aNewerBatchWaitsForItsReset() async {
        let rig = ClockRig()
        rig.reset(1, panelOps("main", text: "one"))
        let before = outline(rig.mirror.root)
        rig.relay.post(CheckedBatch(ops: [.setText(3, "three")]), generation: 2, bytes: 1)
        rig.relay.post(CheckedBatch(ops: [.setText(3, "four")]), generation: 2, bytes: 1)
        #expect(await waitUntil { rig.ticker.isRunning })
        rig.ticker.fire()
        expectEqual(outline(rig.mirror.root), before)
        // Nothing a frame can do until the reset, so the ticker stops.
        #expect(!rig.ticker.isRunning)
        rig.reset(2, panelOps("main", text: "two"))
        expectEqual(rig.text, "two")
        #expect(rig.ticker.isRunning)
        rig.ticker.fire()
        expectEqual(rig.text, "four")
        #expect(!rig.ticker.isRunning)
    }

    @Test func aRemovedRelayStopsTheTickerAndDropsItsBatches() async {
        let rig = ClockRig()
        rig.reset(1)
        rig.relay.post(CheckedBatch(ops: panelOps("main", text: "hi")), generation: 1, bytes: 1)
        #expect(await waitUntil { rig.ticker.isRunning })
        rig.clock.remove(rig.token)
        #expect(!rig.ticker.isRunning)
        rig.reset(1)
        #expect(!rig.ticker.isRunning)
        #expect(rig.mirror.root.children.isEmpty)
    }

    // A new run counts its attaches from 1 again, so its first batches carry the generation the
    // old tree has. They wait for the new run's first reset rather than land on the old tree,
    // which stays on screen until then.
    @Test func aNewRunWaitsForItsFirstReset() async {
        let rig = ClockRig()
        rig.reset(1, panelOps("main", text: "old run"))
        rig.clock.remove(rig.token)
        let relay = wakingRelay(rig.clock)
        _ = rig.clock.add(relay, to: rig.mirror)
        expectEqual(rig.mirror.generation, 0)
        expectEqual(rig.text, "old run")
        relay.post(CheckedBatch(ops: [.setText(3, "new run")]), generation: 1, bytes: 1)
        #expect(await waitUntil { rig.ticker.isRunning })
        rig.ticker.fire()
        expectEqual(rig.text, "old run")
        #expect(!rig.ticker.isRunning)
        rig.reset(1, panelOps("main", text: "snapshot"))
        expectEqual(rig.text, "snapshot")
        rig.ticker.fire()
        expectEqual(rig.text, "new run")
        #expect(!rig.ticker.isRunning)
    }

    // Frames that don't come while a module keeps sending would let the batches pile up, so past
    // its bound the relay drops them and the next frame asks for a reset. The rest of that
    // attach's batches are dropped too, and the new attach's come through.
    @Test func aBacklogOverItsBoundAsksForAReset() async {
        let ticker = ManualTicker()
        let clock = FrameClock(ticker: ticker)
        let mirror = MirrorTree()
        let relay = ScreenRelay(backlog: 10, wake: { Task { @MainActor in clock.needFrame() } })
        let resets = FrameCount()
        _ = clock.add(relay, to: mirror) { resets.value += 1 }
        let first = CheckedBatch(ops: panelOps("main", text: "one"))
        mirror.reset(ScreenAttach(generation: 1, snapshot: first))
        relay.post(CheckedBatch(ops: [.setText(3, "two")]), generation: 1, bytes: 6)
        relay.post(CheckedBatch(ops: [.setText(3, "three")]), generation: 1, bytes: 6)
        #expect(relay.hasPending)
        relay.post(CheckedBatch(ops: [.setText(3, "four")]), generation: 1, bytes: 1)
        #expect(await waitUntil { ticker.isRunning })
        ticker.fire()
        expectEqual(mirror.panel("main")?.children.first?.children.first?.text, "one")
        expectEqual(resets.value, 1)
        #expect(!ticker.isRunning)
        relay.post(CheckedBatch(ops: [.setText(3, "five")]), generation: 1, bytes: 1)
        #expect(!relay.hasPending)
        let second = CheckedBatch(ops: panelOps("main", text: "four"))
        mirror.reset(ScreenAttach(generation: 2, snapshot: second))
        relay.post(CheckedBatch(ops: [.setText(3, "six")]), generation: 2, bytes: 1)
        #expect(await waitUntil { ticker.isRunning })
        ticker.fire()
        expectEqual(mirror.panel("main")?.children.first?.children.first?.text, "six")
        expectEqual(resets.value, 1)
    }

    // With no window to follow, a start gives one frame through a hop of the main queue and
    // leaves the ticker stopped.
    @Test func withNoWindowTheTickerHopsOnce() async {
        let ticker = DisplayLinkTicker(window: { nil })
        let frames = FrameCount()
        ticker.onFrame = { frames.value += 1 }
        ticker.start()
        ticker.start()
        #expect(ticker.isRunning)
        #expect(await waitUntil { frames.value == 1 })
        #expect(!ticker.isRunning)
        await Task.yield()
        expectEqual(frames.value, 1)
    }
}
