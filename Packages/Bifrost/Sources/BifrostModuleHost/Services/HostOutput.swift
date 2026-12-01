import BifrostModuleHostCore
import Foundation

extension HostExitCode {
    // _exit skips the atexit handlers, so the reader thread can end the host while the main
    // thread is inside JavaScript without the two racing over teardown. Every line goes out
    // through write, so there's no buffer left to flush.
    func end() -> Never {
        _exit(rawValue)
    }
}

// Writes the host's lines to stdout. Only the main actor writes, so two lines never interleave,
// and these lines are the only output the host ever has.
@MainActor
enum HostOutput {
    static func send(_ reply: HostReply) {
        // Only a batch can fail to encode, on a number that isn't finite, and a batch only ever
        // comes from JSON.stringify, which writes no such number.
        guard var bytes = try? reply.encoded() else { return }
        bytes.append(UInt8(ascii: "\n"))
        bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let rest = UnsafeRawBufferPointer(rebasing: buffer[offset...])
                let count = write(1, rest.baseAddress, rest.count)
                if count < 0 {
                    // Any error but an interrupt means the parent has gone, the same as an EOF.
                    // SIGPIPE is ignored, so a parent that stopped reading lands here as EPIPE.
                    if errno == EINTR { continue }
                    HostExitCode.inputClosed.end()
                }
                offset += count
            }
        }
    }

    // A log line with its text cut to logTextBytes, so a module that logs a huge value still
    // sends a short line. The cut never splits a character's bytes.
    static func log(_ text: String) {
        let bytes = text.utf8
        guard bytes.count > HostLimits.logTextBytes else {
            send(.log(text))
            return
        }
        var end = bytes.index(bytes.startIndex, offsetBy: HostLimits.logTextBytes)
        while UTF8.isContinuation(bytes[end]) { end = bytes.index(before: end) }
        send(.log(String(decoding: bytes[..<end], as: UTF8.self)))
    }
}
