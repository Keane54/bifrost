// The channel of the microphone that has the voice. An audio interface gives one channel for each
// of its sockets, and the microphone can be in any of them. AVAudioConverter is no help here: it
// takes the first channel of two, and gives silence for more than two.
import AVFoundation
import Accelerate

struct VoiceChannel: Sendable {
    // How much of the energy so far still counts at the next buffer (about 10 ms later). So the
    // channel changes when another one is really louder, and not at each small difference.
    private static let memory: Float = 0.9

    private var energy: [Float] = []

    // The loudest channel of the buffer, as a buffer of one channel. A buffer that has only one
    // stays as it is.
    mutating func take(from buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let channels = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        guard channels > 1, let data = buffer.floatChannelData,
            let format = AVAudioFormat(
                standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
            let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameCapacity),
            let target = mono.floatChannelData
        else { return buffer }
        if energy.count != channels { energy = Array(repeating: 0, count: channels) }
        for channel in 0..<channels {
            let samples = UnsafeBufferPointer(start: data[channel], count: frames)
            energy[channel] = energy[channel] * Self.memory + vDSP.sumOfSquares(samples)
        }
        let loudest = energy.indices.max { energy[$0] < energy[$1] } ?? 0
        target[0].update(from: data[loudest], count: frames)
        mono.frameLength = buffer.frameLength
        return mono
    }
}
