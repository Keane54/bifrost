// The microphone of the speech engine. It keeps one audio input until its release, so a session
// starts quickly. Only open() opens the microphone, and close() closes it. The state is in a Mutex,
// and the audio system is only called with that lock. The real-time audio thread never takes it:
// it only copies the frames into a ring that open() or a restart makes before the start, and a
// drain task gives them to the session off the audio thread (AudioFeed.swift). A change of the
// audio device comes on a private serial queue, never on the main thread.
//
// The audio system can hang, and the call that hangs holds the lock. So a release, which runs on
// the main actor, never waits for the lock: it marks this microphone as released, and the stop
// waits its turn on another thread. A released microphone never opens again. The engine makes a new
// one for the next start, so what hangs in the old one can't hold up the new one.
import AVFoundation
import Synchronization

// What the microphone needs of the audio system. The app gives it AVAudioEngine, and a test gives
// it one of its own. Only the microphone calls it, one call at a time.
protocol AudioInput: AnyObject {
    // Make the input node before the first session, so the first start is quick.
    func warm()
    // The format of the input now. It fails when the Mac has no microphone.
    func format() throws(SpeechError) -> AVAudioFormat
    // Open the microphone. The frames of each I/O cycle go into the ring.
    func start(into ring: AudioRing) throws
    func stop()
}

// The number of times that the microphone opened and closed, over all the microphones of an engine.
// They're atomic, so a read never waits for the audio system.
final class MicrophoneCounts: Sendable {
    let opens = Atomic(0)
    let closes = Atomic(0)
}

final class Microphone: Sendable {
    // Makes the audio input, with the closure that it calls when the audio device changes.
    typealias MakeInput =
        @Sendable (OperationQueue, @escaping @Sendable () -> Void) -> sending any AudioInput

    private struct State {
        // Made at the first use, so an engine that never dictates makes no audio input.
        var input: (any AudioInput)?
        // The feed that gives the frames to the open session, and what tells that session that no
        // more frames come.
        var feed: AudioFeed?
        var onLost: (@Sendable () -> Void)?
        // True while the input gives frames.
        var running = false
        // True when the audio device changed while the microphone was closed. The next session
        // then uses a new input.
        var stale = false
        // The restarts of the open session after a change of the audio device.
        var restarts = 0
    }

    private static let maxRestarts = 3

    private let state = Mutex(State())
    private let released = Atomic(false)
    private let counts: MicrophoneCounts
    private let makeInput: MakeInput
    // The queue of the change notices of the audio device.
    private let notices: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "Bifrost microphone"
        return queue
    }()

    init(
        counts: MicrophoneCounts,
        makeInput: @escaping MakeInput = { EngineInput(notices: $0, onChange: $1) }
    ) {
        self.counts = counts
        self.makeInput = makeInput
    }

    private var isReleased: Bool { released.load(ordering: .sequentiallyConsistent) }

    // Make the input node before the first session. This does not open the microphone. But the
    // input node waits for the permission check of macOS, and that check can show a prompt and
    // wait for minutes. So do it only when the permission is given.
    func warm() {
        let authorized = Self.permission() == .granted
        state.withLock { s in
            guard !isReleased else { return }
            let input = input(&s)
            if authorized { input.warm() }
        }
    }

    // The answer of macOS. It never shows a prompt.
    static func permission() -> SpeechPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .undetermined
        default: .denied
        }
    }

    // Open the microphone. onBuffer gets the frames at each drain step (about 10 ms), on the
    // drain task of the feed, never on the audio thread. After a change of the audio device, the
    // buffers can come in a new format. onLost runs once when the audio device changes and no more
    // frames can come. The open fails when the Mac has no microphone, and after a release.
    func open(
        onBuffer: @escaping @Sendable (sending AVAudioPCMBuffer) -> Void,
        onLost: @escaping @Sendable () -> Void
    ) throws(SpeechError) {
        try state.withLock { s throws(SpeechError) in
            guard !isReleased else { throw .code(.failed) }
            if s.stale {
                s.input = nil
                s.stale = false
            }
            // One session at a time: the feed of an older open gets no more frames.
            s.feed?.close()
            s.feed = AudioFeed(clock: ContinuousClock(), receiver: onBuffer)
            s.restarts = 0
            guard connect(&s) else {
                end(&s)
                s.stale = true
                throw .code(.failed)
            }
            s.onLost = onLost
            counts.opens.add(1, ordering: .relaxed)
        }
    }

    // Close the microphone. It stops the audio input, then gives the frames that wait in the ring
    // to onBuffer, so the session gets the audio up to the release of the key. After this, onBuffer
    // gets no more buffers. A microphone that is not open stays closed. After a release, the stop
    // of the release closes it, so a caller on the main actor waits for nothing.
    func close() {
        guard !isReleased else { return }
        state.withLock { closeSession(&$0) }
    }

    // The idle rule, a failure, a window close and a quit: the microphone closes and its audio
    // input goes. It never waits. The stop gets a thread of its own, as it can wait for as long as
    // the audio system hangs.
    func release() {
        guard !released.exchange(true, ordering: .sequentiallyConsistent) else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            state.withLock { s in
                closeSession(&s)
                s.input = nil
            }
        }
    }

    // MARK: - Private

    private func input(_ s: inout State) -> any AudioInput {
        if let input = s.input { return input }
        let input = makeInput(notices) { [weak self] in self?.deviceChanged() }
        s.input = input
        return input
    }

    // Start the input with a ring in the format that it has now. The format is read here and not
    // earlier, as the audio device can change at any time. False when the microphone did not open.
    private func connect(_ s: inout State) -> Bool {
        let input = input(&s)
        do {
            let ring = AudioRing(format: try input.format())
            s.feed?.use(ring)
            try input.start(into: ring)
            s.running = true
        } catch {
            stop(&s)
        }
        return s.running
    }

    private func stop(_ s: inout State) {
        s.input?.stop()
        s.running = false
    }

    private func closeSession(_ s: inout State) {
        guard let feed = s.feed else { return }
        stop(&s)
        feed.drain()
        end(&s)
        counts.closes.add(1, ordering: .relaxed)
    }

    private func end(_ s: inout State) {
        s.feed?.close()
        s.feed = nil
        s.onLost = nil
    }

    // After a change of the audio device, the engine stops and its formats can change. An open
    // session starts again with the new format, unless that fails or the device changes too often.
    // Then the session hears that its microphone is gone, after the lock, as it closes the
    // microphone.
    private func deviceChanged() {
        let lost = state.withLock { s -> (@Sendable () -> Void)? in
            guard !isReleased else { return nil }
            guard s.running else {
                s.stale = true
                return nil
            }
            stop(&s)
            if s.restarts < Self.maxRestarts {
                s.restarts += 1
                if connect(&s) { return nil }
            }
            s.stale = true
            defer { s.onLost = nil }
            return s.onLost
        }
        lost?()
    }
}

// The microphone of the Mac, through one AVAudioEngine.
private final class EngineInput: AudioInput {
    private let engine: AVAudioEngine
    private let observer: any NSObjectProtocol
    private var sink: AVAudioSinkNode?

    init(notices: OperationQueue, onChange: @escaping @Sendable () -> Void) {
        engine = AVAudioEngine()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: notices
        ) { _ in onChange() }
    }

    deinit { NotificationCenter.default.removeObserver(observer) }

    func warm() { _ = engine.inputNode }

    func format() throws(SpeechError) -> AVAudioFormat {
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw .code(.failed) }
        return format
    }

    // A sink node gives the frames of each I/O cycle (about 10 ms). A tap of the input node
    // gives bursts of 100 ms or more, so the levels and the text would come later and less
    // evenly. The sink block runs on the real-time audio thread, so it only writes the frames
    // into the ring.
    func start(into ring: AudioRing) throws {
        let sink = AVAudioSinkNode { _, frames, list -> OSStatus in
            ring.write(list, frames: Int(frames))
            return noErr
        }
        engine.attach(sink)
        self.sink = sink
        engine.connect(engine.inputNode, to: sink, format: ring.format)
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.stop()
        guard let sink else { return }
        engine.disconnectNodeInput(sink)
        engine.detach(sink)
        self.sink = nil
    }
}
