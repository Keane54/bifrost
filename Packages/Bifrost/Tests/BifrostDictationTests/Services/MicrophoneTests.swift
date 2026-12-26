// The microphone with an audio input of the test, which can hang, fail and change its device. No
// test opens the real microphone or uses an audio device.
import AVFoundation
import BifrostTestSupport
import Synchronization
import Testing

@testable import BifrostDictation

// The controls and the counts of the fake audio inputs of a microphone.
private final class FakeAudio: Sendable {
    private struct State {
        var inputs = 0
        var starts = 0
        var stops = 0
        var fails = false
        var sampleRate = 48_000.0
        var startedRates: [Double] = []
        var changed: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())
    // While it's set, a start waits here, as a call of a stuck audio system does.
    let hang = Mutex<DispatchSemaphore?>(nil)

    var inputs: Int { state.withLock { $0.inputs } }
    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    var startedRates: [Double] { state.withLock { $0.startedRates } }
    func fail() { state.withLock { $0.fails = true } }

    // The audio device changes, and its input has another rate.
    func change(to rate: Double = 44_100) {
        let changed = state.withLock { s in
            s.sampleRate = rate
            return s.changed
        }
        changed?()
    }

    func microphone(_ counts: MicrophoneCounts = MicrophoneCounts()) -> Microphone {
        Microphone(counts: counts) { [self] _, changed in
            state.withLock { s in
                s.inputs += 1
                s.changed = changed
            }
            return Input(audio: self)
        }
    }

    private final class Input: AudioInput {
        let audio: FakeAudio

        init(audio: FakeAudio) { self.audio = audio }

        func warm() {}

        func format() throws(SpeechError) -> AVAudioFormat {
            let rate = audio.state.withLock { $0.sampleRate }
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
            else { throw .code(.failed) }
            return format
        }

        func start(into ring: AudioRing) throws {
            audio.state.withLock { $0.starts += 1 }
            audio.hang.withLock { $0 }?.wait()
            try audio.state.withLock { s in
                if s.fails { throw SpeechError.code(.failed) }
                s.startedRates.append(ring.format.sampleRate)
            }
        }

        func stop() { audio.state.withLock { $0.stops += 1 } }
    }
}

@Suite("microphone", .testTimeLimit)
struct MicrophoneTests {
    // The audio system hangs in the start and holds the lock of the microphone. The release and
    // the close of the main actor come back at once, and a new microphone opens beside it. When
    // the call comes back at last, the old microphone closes.
    @Test func aReleaseNeverWaitsForAnAudioSystemThatHangs() async throws {
        let audio = FakeAudio()
        let counts = MicrophoneCounts()
        let stuck = audio.microphone(counts)
        let hang = DispatchSemaphore(value: 0)
        audio.hang.withLock { $0 = hang }
        Thread.detachNewThread { try? stuck.open(onBuffer: { _ in }, onLost: {}) }
        await waitUntil { audio.starts == 1 }
        // With a wait for the lock, these two would never end.
        stuck.release()
        stuck.close()
        audio.hang.withLock { $0 = nil }
        let next = audio.microphone(counts)
        try next.open(onBuffer: { _ in }, onLost: {})
        expectEqual(audio.starts, 2)
        hang.signal()
        await waitUntil { counts.closes.load(ordering: .relaxed) == 1 }
        expectEqual(counts.opens.load(ordering: .relaxed), 2)
        #expect(throws: SpeechError.code(.failed)) {
            try stuck.open(onBuffer: { _ in }, onLost: {})
        }
        next.close()
        expectEqual(counts.closes.load(ordering: .relaxed), 2)
    }

    // A session goes on over three changes of the audio device. At the fourth it hears that its
    // microphone is gone, one time, so the chat doesn't stay green with nothing to hear.
    @Test func aSessionHearsThatItsMicrophoneIsGone() throws {
        let audio = FakeAudio()
        let microphone = audio.microphone()
        let lost = Atomic(0)
        try microphone.open(onBuffer: { _ in }, onLost: { lost.add(1, ordering: .relaxed) })
        for _ in 0..<3 { audio.change() }
        expectEqual(audio.starts, 4)
        expectEqual(lost.load(ordering: .relaxed), 0)
        audio.change()
        audio.change()
        expectEqual(audio.starts, 4)
        expectEqual(lost.load(ordering: .relaxed), 1)
    }

    // So it does when the input doesn't start again after a change. The close in onLost, which
    // the session does, takes the lock of the microphone, so onLost must run outside it.
    @Test func aRestartThatFailsEndsTheSession() throws {
        let audio = FakeAudio()
        let counts = MicrophoneCounts()
        let microphone = audio.microphone(counts)
        try microphone.open(onBuffer: { _ in }, onLost: { microphone.close() })
        audio.fail()
        audio.change()
        expectEqual(counts.closes.load(ordering: .relaxed), 1)
    }

    // A change while the microphone is closed gives the next session a new input, in the format
    // of the new device.
    @Test func anOpenAfterAChangeUsesTheNewDevice() throws {
        let audio = FakeAudio()
        let microphone = audio.microphone()
        try microphone.open(onBuffer: { _ in }, onLost: {})
        microphone.close()
        audio.change(to: 16_000)
        try microphone.open(onBuffer: { _ in }, onLost: {})
        microphone.close()
        expectEqual(audio.inputs, 2)
        expectEqual(audio.startedRates, [48_000, 16_000])
    }
}

@Suite("voice channel")
struct VoiceChannelTests {
    // A buffer with a tone in one channel and nothing in the others.
    private func buffer(channels: UInt32, voice: Int, peak: Float = 0.5) throws -> AVAudioPCMBuffer
    {
        let layout = try #require(
            AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600))
        buffer.frameLength = 1_600
        let data = try #require(buffer.floatChannelData)
        for channel in 0..<Int(channels) {
            for frame in 0..<1_600 {
                data[channel][frame] = channel == voice && frame.isMultiple(of: 2) ? peak : 0
            }
        }
        return buffer
    }

    // The microphone in the second socket of an audio interface gives a level and its samples, as
    // one in the first socket does.
    @Test(arguments: [(2, 0), (2, 1), (8, 0), (8, 5)])
    func theChannelWithTheVoiceCounts(channels: UInt32, voice: Int) throws {
        var channel = VoiceChannel()
        var meter = LevelMeter()
        let mono = channel.take(from: try buffer(channels: channels, voice: voice))
        expectEqual(mono.format.channelCount, 1)
        expectEqual(mono.frameLength, 1_600)
        expectEqual(mono.floatChannelData?[0][0], 0.5)
        let levels = meter.feed(mono)
        expectEqual(levels.count, 1)
        #expect(levels[0] > 0.5)
    }

    // A channel that's a little louder for a moment doesn't take over from the voice.
    @Test func aSmallDifferenceKeepsTheChannel() throws {
        var channel = VoiceChannel()
        _ = channel.take(from: try buffer(channels: 2, voice: 1, peak: 0.5))
        _ = channel.take(from: try buffer(channels: 2, voice: 1, peak: 0.5))
        let mono = channel.take(from: try buffer(channels: 2, voice: 0, peak: 0.55))
        expectEqual(mono.floatChannelData?[0][0], 0)
    }
}
