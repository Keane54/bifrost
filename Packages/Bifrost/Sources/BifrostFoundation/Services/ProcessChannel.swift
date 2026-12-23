import Darwin
import Dispatch
import Synchronization

// How a child ended.
package enum ChildExit: Sendable, Equatable {
    case exited(Int32)
    case signalled(Int32)

    // From a waitpid status. Without WUNTRACED a status is always an exit or a signal.
    init(status: Int32) {
        let signal = status & 0x7f
        self = signal == 0 ? .exited((status >> 8) & 0xff) : .signalled(signal)
    }
}

package enum ChannelReadError: Error, Equatable {
    case lineTooLong
}

package enum ChannelWriteError: Error, Equatable {
    case brokenPipe
}

// A long-lived child that Bifrost talks to in lines, the sibling of Execution for a program that
// keeps running. CleanSpawn starts it, lines come out of stdout through nextLine and go into stdin
// through a bounded outbox that pumpOutbox writes, and stderr only keeps its last bytes for the
// log. Lines go in and out without their LF; the channel adds and strips it.
//
// Nothing reads stdout unless a caller asks for a line, so a child that writes faster than the
// caller reads fills the pipe and waits, which is the back-pressure. The outbox is the same on the
// way in: offer refuses a line when it's full and send waits for room.
//
// The pid stays safe to signal for as long as the channel lives: the reap and every signal or
// read of the pid happen under one lock, so nothing goes to a pid the system has handed on.
//
// One serial queue runs the Dispatch sources: a read source on stdout that only runs while a
// reader waits for bytes, a write source on stdin that only runs while the pump waits for room,
// a read source on stderr and a process source that reaps the child. A source closes its
// descriptor when it's cancelled. Dropping the channel cancels them all and kills a child that
// hasn't been reaped, so no caller has to remember to clean up.
package final class ProcessChannel: Sendable {
    package let pid: pid_t
    private let stdinEnd: Int32
    private let stdoutEnd: Int32
    private let stderrEnd: Int32
    private let reading: Mutex<Reading>
    private let writing: Mutex<Writing>
    private let life: Mutex<Life>
    private let ids = Atomic<UInt64>(0)

    // The most a single read takes from a pipe.
    private static let chunkBytes = 65_536
    private static let lineFeed: UInt8 = 10

    // Starts the program, with the spawn on the blocking executor because the Mac's endpoint
    // scanner can hold it. The outbox holds up to outboxLines lines, and stderr keeps its last
    // stderrTail bytes.
    @concurrent package static func start(
        _ executable: String, arguments: [String] = [], outboxLines: Int, stderrTail: Int
    ) async throws(SpawnError) -> ProcessChannel {
        let child = try await BlockingExecutor.run { () throws(SpawnError) -> SpawnedChild in
            try CleanSpawn.start(executable, arguments: arguments)
        }
        return ProcessChannel(child, outboxLines: outboxLines, stderrTail: stderrTail)
    }

    init(_ child: SpawnedChild, outboxLines: Int, stderrTail: Int) {
        pid = child.pid
        stdinEnd = child.stdin
        stdoutEnd = child.stdout
        stderrEnd = child.stderr
        let queue = DispatchQueue(label: "bifrost.channel")
        reading = Mutex(
            Reading(
                gate: Gate(
                    DispatchSource.makeReadSource(fileDescriptor: child.stdout, queue: queue))))
        writing = Mutex(
            Writing(
                gate: Gate(
                    DispatchSource.makeWriteSource(fileDescriptor: child.stdin, queue: queue)),
                capacity: max(outboxLines, 1)))
        life = Mutex(
            Life(
                exits: Gate(
                    DispatchSource.makeProcessSource(
                        identifier: child.pid, eventMask: .exit, queue: queue)),
                errors: Gate(
                    DispatchSource.makeReadSource(fileDescriptor: child.stderr, queue: queue)),
                tailLimit: max(stderrTail, 0)))
        reading.withLock { s in
            s.gate.source.setEventHandler { [weak self] in self?.outputReadable() }
            s.gate.source.setCancelHandler { [end = child.stdout] in _ = Darwin.close(end) }
        }
        writing.withLock { s in
            s.gate.source.setEventHandler { [weak self] in self?.inputWritable() }
            s.gate.source.setCancelHandler { [end = child.stdin] in _ = Darwin.close(end) }
        }
        life.withLock { s in
            s.exits.source.setEventHandler { [weak self] in self?.childEnded() }
            s.errors.source.setEventHandler { [weak self] in self?.errorsReadable() }
            s.errors.source.setCancelHandler { [end = child.stderr] in _ = Darwin.close(end) }
            s.exits.run()
            s.errors.run()
        }
    }

    deinit {
        reading.withLock { $0.gate.cancel() }
        writing.withLock { $0.gate.cancel() }
        let running = life.withLock { s in
            s.exits.cancel()
            s.errors.cancel()
            guard s.end == nil else { return false }
            Darwin.kill(pid, SIGKILL)
            return true
        }
        guard running else { return }
        // Nobody can wait for this child any more, so it's reaped in the background once the
        // SIGKILL lands, rather than left as a zombie.
        DispatchQueue.global(qos: .utility).async { [pid] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
    }

    // MARK: Lines out of the child

    // The next line of stdout, or nil at the end. A last line with no LF is dropped, as it may be
    // cut short. Throws as soon as a line passes the limit, before the rest of it arrives, so a
    // child can't make Bifrost hold more than the limit and one read. A cancel of the caller also
    // gives nil.
    package func nextLine(limit: Int) async throws(ChannelReadError) -> [UInt8]? {
        while true {
            let (step, generation) = reading.withLock { s in
                (s.takeLine(limit: limit), s.generation)
            }
            switch step {
            case .line(let line): return line
            case .tooLong: throw .lineTooLong
            case .ended: return nil
            case .more:
                guard await moreOutput(after: generation) else { return nil }
            }
        }
    }

    // Waits until a read after the given generation, with the stdout source running only for the
    // wait. False when the caller is cancelled.
    private func moreOutput(after generation: Int) async -> Bool {
        let id = ids.add(1, ordering: .relaxed).newValue
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Bool, Never>) in
                let now = reading.withLock { s -> Bool? in
                    if Task.isCancelled { return false }
                    if s.generation != generation { return true }
                    s.waiters[id] = waiter
                    s.gate.run()
                    return nil
                }
                if let now { waiter.resume(returning: now) }
            }
        } onCancel: {
            reading.withLock { $0.waiters.removeValue(forKey: id) }?.resume(returning: false)
        }
    }

    // One read of stdout, then the source holds again until the next wait.
    private func outputReadable() {
        let waiters = reading.withLock { s -> [CheckedContinuation<Bool, Never>] in
            guard s.gate.isRunning else { return [] }
            switch Self.read(stdoutEnd) {
            case .bytes(let chunk):
                s.append(chunk)
                s.gate.hold()
            case .empty:
                return []
            case .ended:
                s.ended = true
                s.generation += 1
                s.gate.cancel()
            }
            let waiters = Array(s.waiters.values)
            s.waiters.removeAll()
            return waiters
        }
        for waiter in waiters { waiter.resume(returning: true) }
    }

    // MARK: Lines into the child

    // Puts the line in the outbox if there's room and nobody is already waiting to send, so lines
    // keep their order. False when the outbox is full or closed.
    package func offer(_ line: [UInt8]) -> Bool {
        let (accepted, pump) = writing.withLock { s -> (Bool, Pump?) in
            guard s.open, s.senders.isEmpty, s.lines.count < s.capacity else { return (false, nil) }
            s.lines.append(line + [Self.lineFeed])
            return (true, s.takePump())
        }
        pump?.resume(returning: .wake)
        return accepted
    }

    // Puts the line in the outbox, waiting in turn for room. False when the outbox closes or the
    // pipe breaks first, or the caller is cancelled while it waits.
    package func send(_ line: [UInt8]) async -> Bool {
        let id = ids.add(1, ordering: .relaxed).newValue
        let framed = line + [Self.lineFeed]
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Bool, Never>) in
                let (now, pump) = writing.withLock { s -> (Bool?, Pump?) in
                    guard s.open else { return (false, nil) }
                    if s.senders.isEmpty, s.lines.count < s.capacity {
                        s.lines.append(framed)
                        return (true, s.takePump())
                    }
                    if Task.isCancelled { return (false, nil) }
                    s.senders.append(Sender(id: id, line: framed, waiter: waiter))
                    return (nil, nil)
                }
                pump?.resume(returning: .wake)
                if let now { waiter.resume(returning: now) }
            }
        } onCancel: {
            let waiter = writing.withLock { s -> CheckedContinuation<Bool, Never>? in
                guard let index = s.senders.firstIndex(where: { $0.id == id }) else { return nil }
                return s.senders.remove(at: index).waiter
            }
            waiter?.resume(returning: false)
        }
    }

    // Writes the outbox to stdin in order until the outbox closes and empties, then closes stdin
    // so the child sees the end. Waits on the stdin source while the pipe is full. Throws when the
    // child has closed its stdin or ended; the outbox is closed from then on. A cancel ends the
    // pump the same way without the error, and drops what's left. Only one pump runs at a time,
    // and a second call returns straight away.
    package func pumpOutbox() async throws(ChannelWriteError) {
        let first = writing.withLock { s in
            if s.pumping { return false }
            s.pumping = true
            return true
        }
        guard first else { return }
        defer { writing.withLock { $0.pumping = false } }
        var line: [UInt8] = []
        var offset = 0
        while true {
            if offset == line.count {
                guard let next = await nextOutgoing() else { return }
                (line, offset) = (next, 0)
            }
            let (count, code) = line.withUnsafeBytes { bytes in
                let start = bytes.baseAddress.map { $0 + offset }
                return (Darwin.write(stdinEnd, start, bytes.count - offset), errno)
            }
            if count > 0 {
                offset += count
            } else if count < 0 && code == EINTR {
                continue
            } else if count == 0 || code == EAGAIN {
                guard await roomInPipe() else { return }
            } else {
                shutInput()
                throw .brokenPipe
            }
        }
    }

    // The next line for the pump, or nil once the outbox has closed and emptied or the pump is
    // cancelled.
    private func nextOutgoing() async -> [UInt8]? {
        while true {
            switch await pumpWait(forRoom: false) {
            case .line(let line): return line
            case .done: return nil
            case .cancelled:
                shutInput()
                return nil
            case .wake: continue
            }
        }
    }

    // False when the pump is cancelled while it waits.
    private func roomInPipe() async -> Bool {
        guard case .cancelled = await pumpWait(forRoom: true) else { return true }
        shutInput()
        return false
    }

    // The pump's one wait: for a line, or with forRoom for the stdin source to say the pipe has
    // room. An offer or a send also wakes it, and the pump then simply tries again.
    private func pumpWait(forRoom: Bool) async -> PumpWake {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (pump: Pump) in
                let (now, admitted) = writing.withLock { s -> (PumpWake?, [Admission]) in
                    if Task.isCancelled { return (.cancelled, []) }
                    if forRoom {
                        s.pump = pump
                        s.gate.run()
                        return (nil, [])
                    }
                    if !s.lines.isEmpty {
                        s.busy = true
                        return (.line(s.lines.removeFirst()), s.admit())
                    }
                    s.busy = false
                    if !s.open {
                        s.gate.cancel()
                        return (.done, [])
                    }
                    s.pump = pump
                    return (nil, [])
                }
                for waiter in admitted { waiter.resume(returning: true) }
                if let now { pump.resume(returning: now) }
            }
        } onCancel: {
            writing.withLock { $0.takePump() }?.resume(returning: .cancelled)
        }
    }

    private func inputWritable() {
        let pump = writing.withLock { s -> Pump? in
            guard s.gate.isRunning else { return nil }
            s.gate.hold()
            return s.takePump()
        }
        pump?.resume(returning: .wake)
    }

    private func shutInput() {
        let refused = writing.withLock { $0.shut() }
        for waiter in refused { waiter.resume(returning: false) }
    }

    // Stops the outbox taking lines, and a waiting send gets false. Lines already in it still go
    // out once a pump runs, and stdin closes after them, or straight away when there are none.
    package func closeOutbox() {
        let (refused, pump) = writing.withLock { s -> ([Admission], Pump?) in
            s.open = false
            let refused = s.senders.map(\.waiter)
            s.senders.removeAll()
            if s.lines.isEmpty && !s.busy { s.gate.cancel() }
            return (refused, s.takePump())
        }
        for waiter in refused { waiter.resume(returning: false) }
        pump?.resume(returning: .wake)
    }

    // The senders waiting for room. A test reads it.
    var waitingSenders: Int { writing.withLock { $0.senders.count } }

    // MARK: The child's life

    // The child's physical footprint in bytes, or nil once it's been reaped or when the read
    // fails.
    package func footprint() -> UInt64? {
        usage()?.footprint
    }

    // The child's footprint and CPU time from one read, or nil once it's been reaped, as the
    // system may have given the pid to another process by then, or when the read fails.
    package func usage() -> HostUsage? {
        life.withLock { s -> HostUsage? in
            guard s.end == nil else { return nil }
            var info = rusage_info_v4()
            let code = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard code == 0 else { return nil }
            return HostUsage(
                footprint: info.ri_phys_footprint,
                cpuTime: MachTime.duration(ticks: info.ri_user_time &+ info.ri_system_time))
        }
    }

    // Sends SIGKILL while the child hasn't been reaped. After the reap it does nothing, as the
    // system may have given the pid to another process. True when the signal went.
    @discardableResult
    package func kill() -> Bool {
        life.withLock { s in
            guard s.end == nil else { return false }
            return Darwin.kill(pid, SIGKILL) == 0
        }
    }

    // Waits for the child to end and be reaped, and gives how it ended. By then stderrTail holds
    // everything the child wrote. A cancel of the caller kills the child, so the wait still ends
    // with the real exit.
    package func exit() async -> ChildExit {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: Ending) in
                let end = life.withLock { s -> ChildExit? in
                    if let end = s.end { return end }
                    s.waiters.append(waiter)
                    return nil
                }
                if let end { waiter.resume(returning: end) }
            }
        } onCancel: {
            kill()
        }
    }

    // The last bytes of stderr as text. The cut can land inside a character, so the text starts
    // at the first byte that begins one.
    package var stderrTail: String {
        let bytes = life.withLock { $0.tail }
        let start = bytes.firstIndex { $0 & 0xC0 != 0x80 } ?? bytes.endIndex
        return String(decoding: bytes[start...], as: UTF8.self)
    }

    private func childEnded() {
        // Waits until the child can be reaped without reaping it, so the reap itself can happen
        // under the lock that kill() and footprint() take.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0 && errno == EINTR {}
        let (end, waiters) = life.withLock { s -> (ChildExit?, [Ending]) in
            guard s.end == nil else { return (nil, []) }
            var status: Int32 = 0
            var reaped: pid_t
            repeat { reaped = waitpid(pid, &status, WNOHANG) } while reaped < 0 && errno == EINTR
            guard reaped == pid else { return (nil, []) }
            let end = ChildExit(status: status)
            s.end = end
            s.exits.cancel()
            // The child can't write any more, so what's left in the stderr pipe is the last of
            // it. Reading until the pipe is empty, not until its end, means a grandchild that
            // still holds stderr can't hold this up.
            if s.errors.phase != .cancelled {
                while case .bytes(let chunk) = Self.read(stderrEnd) { s.keep(chunk) }
                s.errors.cancel()
            }
            let waiters = s.waiters
            s.waiters.removeAll()
            return (end, waiters)
        }
        guard let end else { return }
        for waiter in waiters { waiter.resume(returning: end) }
    }

    private func errorsReadable() {
        life.withLock { s in
            guard s.errors.isRunning else { return }
            switch Self.read(stderrEnd) {
            case .bytes(let chunk): s.keep(chunk)
            case .empty: return
            case .ended: s.errors.cancel()
            }
        }
    }

    // MARK: Reads

    private enum Chunk {
        case bytes([UInt8])
        // Nothing to read just now.
        case empty
        // The end of the pipe, or an error that ends it.
        case ended
    }

    // One non-blocking read of up to chunkBytes.
    private static func read(_ descriptor: Int32) -> Chunk {
        while true {
            var result = 0
            var code: Int32 = 0
            let chunk = [UInt8](unsafeUninitializedCapacity: chunkBytes) { buffer, count in
                result = Darwin.read(descriptor, buffer.baseAddress, buffer.count)
                code = errno
                count = max(result, 0)
            }
            if result > 0 { return .bytes(chunk) }
            if result < 0 && code == EINTR { continue }
            if result < 0 && code == EAGAIN { return .empty }
            return .ended
        }
    }
}

// MARK: - The state

// A Dispatch source and where it is in its life. Dispatch crashes when a source that's inactive
// or suspended is released, so every way out goes through cancel(), which lets it run first.
private struct Gate {
    enum Phase {
        case inactive, running, held, cancelled
    }

    let source: any DispatchSourceProtocol
    private(set) var phase = Phase.inactive

    init(_ source: any DispatchSourceProtocol) { self.source = source }

    var isRunning: Bool { phase == .running }

    mutating func run() {
        switch phase {
        case .inactive: source.activate()
        case .held: source.resume()
        case .running, .cancelled: return
        }
        phase = .running
    }

    mutating func hold() {
        guard phase == .running else { return }
        source.suspend()
        phase = .held
    }

    mutating func cancel() {
        let before = phase
        guard before != .cancelled else { return }
        source.cancel()
        if before == .inactive { source.activate() }
        if before == .held { source.resume() }
        phase = .cancelled
    }
}

// The bytes read from stdout that aren't lines yet.
private struct Reading {
    enum Step {
        case line([UInt8]), tooLong, ended, more
    }

    var gate: Gate
    var bytes: [UInt8] = []
    // Where the next line starts.
    var head = 0
    // bytes[head..<searched] holds no LF.
    var searched = 0
    var ended = false
    // Goes up with every read, so a reader can tell that something came in since it looked.
    var generation = 0
    var waiters: [UInt64: CheckedContinuation<Bool, Never>] = [:]

    mutating func takeLine(limit: Int) -> Step {
        if let feed = bytes[searched...].firstIndex(of: 10) {
            guard feed - head <= limit else { return .tooLong }
            let line = Array(bytes[head..<feed])
            head = feed + 1
            searched = head
            return .line(line)
        }
        searched = bytes.count
        if bytes.count - head > limit { return .tooLong }
        return ended ? .ended : .more
    }

    mutating func append(_ chunk: [UInt8]) {
        if head > 0 {
            bytes.removeFirst(head)
            searched -= head
            head = 0
        }
        bytes.append(contentsOf: chunk)
        generation += 1
    }
}

private typealias Admission = CheckedContinuation<Bool, Never>
private typealias Pump = CheckedContinuation<PumpWake, Never>
private typealias Ending = CheckedContinuation<ChildExit, Never>

private enum PumpWake {
    case line([UInt8]), done, cancelled, wake
}

private struct Sender {
    let id: UInt64
    let line: [UInt8]
    let waiter: Admission
}

// The outbox and the pump.
private struct Writing {
    var gate: Gate
    let capacity: Int
    // Each with its LF.
    var lines: [[UInt8]] = []
    var open = true
    var pumping = false
    // The pump holds a line it hasn't finished writing, so stdin must stay open.
    var busy = false
    var senders: [Sender] = []
    var pump: Pump?

    init(gate: Gate, capacity: Int) {
        self.gate = gate
        self.capacity = capacity
    }

    mutating func takePump() -> Pump? {
        defer { pump = nil }
        return pump
    }

    // Moves waiting senders into the room the pump just made, oldest first.
    mutating func admit() -> [Admission] {
        var admitted: [Admission] = []
        while lines.count < capacity, !senders.isEmpty {
            let sender = senders.removeFirst()
            lines.append(sender.line)
            admitted.append(sender.waiter)
        }
        return admitted
    }

    // Ends the way in for good: the outbox closes and empties, and stdin closes.
    mutating func shut() -> [Admission] {
        open = false
        lines.removeAll()
        busy = false
        let refused = senders.map(\.waiter)
        senders.removeAll()
        gate.cancel()
        return refused
    }
}

// The pid's reap, the stderr tail and the waits for the end.
private struct Life {
    var exits: Gate
    var errors: Gate
    let tailLimit: Int
    var tail: [UInt8] = []
    var end: ChildExit?
    var waiters: [Ending] = []

    init(exits: Gate, errors: Gate, tailLimit: Int) {
        self.exits = exits
        self.errors = errors
        self.tailLimit = tailLimit
    }

    mutating func keep(_ chunk: [UInt8]) {
        guard tailLimit > 0 else { return }
        if chunk.count >= tailLimit {
            tail = Array(chunk.suffix(tailLimit))
            return
        }
        let over = tail.count + chunk.count - tailLimit
        if over > 0 { tail.removeFirst(over) }
        tail.append(contentsOf: chunk)
    }
}
