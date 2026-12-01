import BifrostModuleHostCore
import Foundation
import Synchronization

// Reads stdin on its own thread and queues each message for the main actor, where the module's
// JavaScript lives. It never waits for the main thread, so an EOF ends the host straight away,
// even while the module spins in a loop, which is how the host goes when its parent dies.
enum LineReader {
    // The lines queued for the main actor that it hasn't handled yet.
    private static let waiting = Mutex(0)

    static func run(handingTo engine: ModuleEngine) -> Never {
        var line: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var codeArrived = false
        while true {
            let count = read(0, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { HostExitCode.inputClosed.end() }
            var start = 0
            while let newline = chunk[start..<count].firstIndex(of: UInt8(ascii: "\n")) {
                line.append(contentsOf: chunk[start..<newline])
                let message = decode(line, codeArrived: codeArrived)
                if case .code = message { codeArrived = true }
                queue(message, for: engine)
                line.removeAll(keepingCapacity: true)
                start = newline + 1
            }
            line.append(contentsOf: chunk[start..<count])
            // The cap holds while a line is still coming in, so a line with no end can't grow the
            // host's memory past it.
            if line.count > cap(codeArrived: codeArrived) { HostExitCode.badLine.end() }
        }
    }

    // A parent that keeps sending to a module that never catches up has gone wrong, so past
    // queuedLines waiting the host ends rather than grow without limit.
    private static func queue(_ message: HostMessage, for engine: ModuleEngine) {
        let count = waiting.withLock { count in
            count += 1
            return count
        }
        if count > HostLimits.queuedLines { HostExitCode.badLine.end() }
        DispatchQueue.main.async {
            engine.handle(message)
            waiting.withLock { $0 -= 1 }
        }
    }

    // Until the code has arrived a line may be as long as the code line, and after that every
    // line gets the small cap.
    private static func cap(codeArrived: Bool) -> Int {
        codeArrived ? HostLimits.lineBytes : HostLimits.codeLineBytes
    }

    // A line that doesn't decode, or that breaks its cap once its type is known, ends the host.
    // So does one that nests too deep, which is checked on the raw bytes first because the
    // decoder recurses once a level and this thread's stack is small. A second code line ends it
    // too, because the parent sends the code once and a host that ran two modules would mix them
    // in one context.
    private static func decode(_ line: [UInt8], codeArrived: Bool) -> HostMessage {
        guard line.count <= cap(codeArrived: codeArrived),
            JSONNesting.isWithin(line, depth: HostLimits.nesting),
            let message = try? JSONDecoder().decode(HostMessage.self, from: Data(line))
        else { HostExitCode.badLine.end() }
        if case .code = message {
            if codeArrived { HostExitCode.badLine.end() }
        } else if line.count > HostLimits.lineBytes {
            HostExitCode.badLine.end()
        }
        return message
    }
}
