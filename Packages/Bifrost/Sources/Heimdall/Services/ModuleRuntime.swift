import BifrostFoundation
import BifrostModuleHostCore
import Foundation
import Synchronization

// An event for the module: the handler ID the mirror node knows, the value, and the seq of a
// field edit.
package struct ModuleEvent: Sendable, Equatable {
    package var handler: Int
    package var value: WireValue
    package var seq: Int?

    package init(handler: Int, value: WireValue, seq: Int? = nil) {
        self.handler = handler
        self.value = value
        self.seq = seq
    }
}

// One running module. run() starts its host, checks the hello, sends the code, then serves the
// host until something ends the run: it checks every batch against the shadow tree and the rate
// cap before the relay gets it, answers calls through the router, and runs the watchdog. The
// reader, the writer, the watchdog and the calls all live in one task group, so whatever ends the
// run kills the host, and the group and the reap follow from there.
//
// The first end wins. It's kept under a lock with the channel, so kill(), pause(_:), send(_:),
// signal(_:value:) and setPanels(_:) work from any thread with no hop onto the actor, and a kill
// during the spawn still lands once the channel exists.
package actor ModuleRuntime {
    private struct Life {
        var channel: ProcessChannel?
        var end: RuntimeEnd?
        // Events can go to the host, which is only between the code line and the end.
        var accepting = false
        // The newest panels line and the newest focus line, and whether the host still has to
        // get each, as one set before the code line or turned away by a full outbox waits for
        // the next chance to go. Only the newest focus is kept, as an older one is stale.
        var panels: [UInt8]?
        var panelsOwed = false
        var focus: [UInt8]?
        var focusOwed = false
        // The newest usage the watchdog read, which stays after the end.
        var usage: HostUsage?

        // Hands the owed lines to the outbox if the host takes lines now, the panels first so
        // the focus can't overtake the list it's about. True once nothing's owed, so a line
        // after it can go without overtaking either.
        mutating func payOwed() -> Bool {
            guard panelsOwed || focusOwed else { return true }
            guard accepting, let channel else { return false }
            if panelsOwed, let panels {
                guard channel.offer(panels) else { return false }
                panelsOwed = false
            }
            if focusOwed, let focus {
                guard channel.offer(focus) else { return false }
                focusOwed = false
            }
            return true
        }
    }

    private enum Read {
        case line([UInt8]), tooLong, ended
    }

    // A call that has passed the runtime's own checks and goes to the router.
    private struct Call: Sendable {
        let id: Int
        let name: String
        let args: WireValue
    }

    // What the router made of a call, for the module to hear.
    private struct Answer: Sendable {
        let id: Int
        let outcome: CallOutcome
    }

    private enum CodeLine {
        case ready([UInt8])
        case refused(StartFailure)
    }

    private let manifest: ModuleManifest
    private let code: ModuleCode
    private let hostPath: String
    private let environment: HostEnvironment
    // What the code line tells the module this build implements, or nil to send none, which only
    // a test playing a Bifrost from before the inventory does.
    private let inventory: HostInventory?
    private let limits: ModuleLimits
    private let relay: ScreenRelay
    private let router: any CallRouter
    private let clock: any Clock<Duration>
    private let log: @Sendable (String) -> Void
    private let records: LogWriter
    private let life = Mutex(Life())

    private var began = false
    private var shadow: ShadowTree
    private var rate: RateBucket
    private var logRate: RateBucket
    private var droppedLogs = 0
    private var lastDropCount: Duration?
    private var watchdog: Watchdog
    private var callsWaiting: Set<Int> = []
    // The module's storage calls in the order they came, which one task answers one at a time.
    private let storageCalls = AsyncStream.makeStream(of: Call.self)
    private var attached = false
    private var generation = 0
    private let decoder = JSONDecoder()

    package init(
        manifest: ModuleManifest, code: ModuleCode, hostPath: String,
        environment: HostEnvironment, inventory: HostInventory? = .current, limits: ModuleLimits,
        relay: ScreenRelay, router: any CallRouter = UnavailableCalls(),
        clock: any Clock<Duration> = SuspendingClock(), log: @escaping @Sendable (String) -> Void,
        records: LogWriter = .none
    ) {
        self.manifest = manifest
        self.code = code
        self.hostPath = hostPath
        self.environment = environment
        self.inventory = inventory
        self.limits = limits
        self.relay = relay
        self.router = router
        self.clock = clock
        self.log = log
        self.records = records
        shadow = ShadowTree(panels: Set(manifest.panels.map(\.id)), limits: limits)
        rate = RateBucket(burst: limits.rateBurst, perSecond: limits.ratePerSecond)
        logRate = RateBucket(burst: limits.logBurst, perSecond: limits.logPerSecond)
        watchdog = Watchdog(limits: limits)
    }

    // The host's pid while it runs, and nil before the spawn and once the run has ended.
    package nonisolated var pid: pid_t? { life.withLock { $0.channel?.pid } }

    // The host's footprint and CPU time at the watchdog's newest read, or nil before its first.
    // It stays once the run has ended, so the hub can say what a host had used when it was
    // killed.
    package nonisolated var hostUsage: HostUsage? { life.withLock { $0.usage } }

    // MARK: The run

    // Runs the module once and gives how it ended, after the host has been reaped. A cancel of the
    // caller stops it like stop(). A second call returns at once.
    package func run() async -> RuntimeEnd {
        guard !began else { return .stopped }
        began = true
        // The watchdog and the rate cap read the time since now on the injected clock, so a
        // SuspendingClock leaves the Mac's sleep out of both.
        let clock = self.clock
        let elapsed = Timeline(clock).now
        let line: [UInt8]
        switch codeLine() {
        case .ready(let bytes): line = bytes
        case .refused(let failure): return await ended(.failedToStart(failure))
        }
        if Task.isCancelled { finish(.stopped) }
        // A stop or a pause can land before the spawn, and it's explained here as it would be
        // once the host had started.
        if let end = life.withLock({ $0.end }) {
            await explain(end)
            return end
        }
        let channel: ProcessChannel
        do throws(SpawnError) {
            channel = try await ProcessChannel.start(
                hostPath, outboxLines: limits.outboxLines, stderrTail: limits.stderrTail)
        } catch {
            return await ended(.failedToStart(.spawn(error.code)))
        }
        // A stop that came during the spawn found no channel to kill, so it's done here.
        let stopped = life.withLock { s in
            s.channel = channel
            return s.end != nil
        }
        if stopped { channel.kill() }
        if Task.isCancelled { finish(.stopped) }
        if await greet(channel) {
            // The outbox is empty, so the code line goes in at once and ahead of any event, and
            // the owed panels list and focus straight after it, under the same lock as any later
            // list.
            _ = await channel.send(line)
            life.withLock { s in
                s.accepting = s.end == nil
                _ = s.payOwed()
            }
            // It runs again, so why it ended last time isn't a problem any more.
            records.laterWorked(.running(manifest.id))
            await serve(channel, elapsed: elapsed)
        }
        return await close(channel)
    }

    // Stops the module: the host is killed and the run ends .stopped, unless it had already ended
    // some other way.
    package func stop() {
        finish(.stopped)
    }

    // The same as stop(), from any thread, for a caller that can't wait for the actor, such as
    // the app quitting. The channel only signals a host it hasn't reaped, so no other process can
    // get the signal.
    package nonisolated func kill() {
        finish(.stopped)
    }

    // Pauses the module from outside the run, such as when its panels can't keep up with its
    // batches: the host is killed and the run ends .paused(refusal), unless it had already ended
    // some other way. It works from any thread, like kill().
    package nonisolated func pause(_ refusal: BatchRefusal) {
        finish(.paused(refusal))
    }

    // MARK: The screen

    // A panel starts showing the module. Batches go to the relay from now on, and the snapshot
    // builds what the panel missed.
    package func attach() -> ScreenAttach {
        generation += 1
        attached = true
        return ScreenAttach(generation: generation, snapshot: shadow.snapshot())
    }

    // No panel shows the module any more. The shadow tree still takes every batch, so a later
    // attach can draw the module as it is.
    package func detach() {
        attached = false
    }

    // MARK: Events

    // Offers an event to the host, in order with the other lines and without waiting. False when
    // the module isn't running, the outbox is full, or the line would be over the host's cap or
    // nested deeper than it takes, any of which would end the host if it went out.
    package nonisolated func send(_ event: ModuleEvent) -> Bool {
        offer(.event(handler: event.handler, value: event.value, seq: event.seq))
    }

    // Offers a signal from Bifrost itself, such as refresh, the same way as an event, and gives
    // false for the same reasons, before the code line included.
    package nonisolated func send(_ signal: ModuleSignal) -> Bool {
        self.signal(signal.name, value: signal.value)
    }

    // The same with any name and value, for the tests of what a line can hold.
    nonisolated func signal(_ name: String, value: WireValue = .null) -> Bool {
        offer(.signal(name: name, value: value))
    }

    // Tells the module that one of its panels got the focus, as a focus signal with the panel's
    // id. Only the newest focus is kept: it goes now while the module runs, and straight after
    // the panels list and the code line when it comes before, or when a full outbox turned it
    // away, so the module always hears the newest one. True when it went out now.
    package nonisolated func focus(_ panel: String) -> Bool {
        guard let line = Self.line(.focus(panel)) else { return false }
        return life.withLock { s in
            s.focus = line
            s.focusOwed = true
            _ = s.payOwed()
            return !s.focusOwed
        }
    }

    // Drops a focus the module hasn't heard yet, as the panel that had it has gone or lost it.
    package nonisolated func clearFocus() {
        life.withLock { s in
            s.focus = nil
            s.focusOwed = false
        }
    }

    // Tells the module which of its panels are open, as a panels signal with their ids. Only the
    // newest list is kept: it goes now while the module runs, and straight after the code line
    // when it comes before. Every list goes out under the one lock, so an older one can never
    // overtake a newer one, and one that a full outbox turns away goes ahead of the next event or
    // signal, or at the watchdog's next tick, so the module always ends up with the newest list.
    package nonisolated func setPanels(_ ids: [String]) {
        guard let line = Self.line(.panels(ids)) else { return }
        life.withLock { s in
            s.panels = line
            s.panelsOwed = true
            _ = s.payOwed()
        }
    }

    // Owed lines go first, so the line can't overtake them. When the last slot goes to an owed
    // line, the event behind it is refused although it would have fitted. That's fine: a full
    // outbox already drops events and every caller handles the false, while an owed list or
    // focus that were lost would leave the module stale until something changed them.
    private nonisolated func offer(_ message: HostMessage) -> Bool {
        guard let line = Self.line(message) else { return false }
        return life.withLock { s in
            guard s.accepting, let channel = s.channel, s.payOwed() else { return false }
            return channel.offer(line)
        }
    }

    private static func line(_ signal: ModuleSignal) -> [UInt8]? {
        line(.signal(name: signal.name, value: signal.value))
    }

    // The message's line, or nil when it would be over the host's cap or nested deeper than the
    // host takes, either of which would end the host if it went out.
    private static func line(_ message: HostMessage) -> [UInt8]? {
        guard let data = try? message.encoded(), data.count <= HostLimits.lineBytes,
            JSONNesting.isWithin(data, depth: HostLimits.nesting)
        else { return nil }
        return Array(data)
    }

    // MARK: Ending

    // Records the end if nothing else has, and kills the host. The kill ends stdout, which ends
    // the reader, and the reader ends the group.
    private nonisolated func finish(_ end: RuntimeEnd) {
        let channel = life.withLock { s -> ProcessChannel? in
            if s.end == nil { s.end = end }
            s.accepting = false
            return s.channel
        }
        channel?.kill()
    }

    private nonisolated var hasEnded: Bool { life.withLock { $0.end != nil } }

    // Records an end that came before there was a host, and gives the run's end.
    private func ended(_ end: RuntimeEnd) async -> RuntimeEnd {
        finish(end)
        let final = life.withLock { $0.end } ?? end
        await explain(final)
        return final
    }

    // Says in the log why the run ended, for any end but a stop, with more than the panels'
    // notice says, such as which change Bifrost refused or how the host exited.
    private func explain(_ end: RuntimeEnd) async {
        guard let line = end.logLine else { return }
        guard let record = end.record(of: manifest.id, named: manifest.name) else {
            return log(line)
        }
        await records.record(record)
    }

    // Reaps the host and gives the run's end. The stderr tail goes to the log for any end but a
    // stop, as the host only writes there when something went wrong.
    private func close(_ channel: ProcessChannel) async -> RuntimeEnd {
        channel.kill()
        _ = await channel.exit()
        let end = life.withLock { s -> RuntimeEnd in
            s.channel = nil
            s.accepting = false
            return s.end ?? .stopped
        }
        writeDropCount()
        await explain(end)
        if end != .stopped {
            let tail = cleanText(channel.stderrTail, lines: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { log("Host stderr:\n" + tail) }
        }
        return end
    }

    // MARK: Before the module runs

    // The code line, once the code has passed its checks: the size, the hash Load recorded, then
    // the line's own cap, as JSON escapes can make a 4 MB module.js twice that on the wire. Load
    // refuses code that's empty or isn't UTF-8 before it records a hash, so bytes like that which
    // still match theirs weren't recorded by Load, and Reload runs its checks again. The line
    // carries the inventory too, which the host puts where the module finds it before its code
    // runs.
    private func codeLine() -> CodeLine {
        guard code.bytes.count <= limits.codeBytes else { return .refused(.codeTooLarge) }
        guard ModuleCode.sha256(of: code.bytes) == code.sha256 else {
            return .refused(.codeChanged)
        }
        guard !code.bytes.isEmpty, let source = String(validating: code.bytes, as: UTF8.self)
        else { return .refused(.codeChanged) }
        let load = CodeLoad(
            source: source, locale: environment.locale, timeZone: environment.timeZone,
            inventory: inventory?.wire)
        guard let data = try? HostMessage.code(load).encoded() else {
            return .refused(.codeChanged)
        }
        guard data.count <= HostLimits.codeLineBytes else { return .refused(.codeTooLarge) }
        return .ready(Array(data))
    }

    // Waits for the hello, racing it against helloWait: a child sleeps for the wait and kills the
    // host if it gets that far, which ends the read. True when the hello passed.
    private func greet(_ channel: ProcessChannel) async -> Bool {
        let first = await withDiscardingTaskGroup(returning: Read.self) { group in
            group.addTask { [clock, limits] in
                do { try await clock.sleep(for: limits.helloWait) } catch { return }
                self.finish(.failedToStart(.noHello))
            }
            let first = await Self.nextLine(of: channel)
            group.cancelAll()
            return first
        }
        switch first {
        case .line(let bytes):
            if let failure = Self.helloFailure(bytes) {
                finish(.failedToStart(failure))
                return false
            }
            return !hasEnded
        case .tooLong:
            finish(.failedToStart(.badHello))
            return false
        case .ended:
            if Task.isCancelled {
                finish(.stopped)
            } else if !hasEnded {
                finish(RuntimeEnd(hostExit: await channel.exit(), afterHello: false))
            }
            return false
        }
    }

    // What's wrong with the first line, or nil for a hello this Bifrost can run a module behind.
    private static func helloFailure(_ bytes: [UInt8]) -> StartFailure? {
        guard JSONNesting.isWithin(bytes, depth: HostLimits.nesting),
            let reply = try? JSONDecoder().decode(HostReply.self, from: Data(bytes)),
            case .hello(let version, let selfTest) = reply
        else { return .badHello }
        guard version == HostReply.protocolVersion else { return .protocolMismatch(version) }
        guard selfTest.passed else { return .selfTest(selfTest) }
        return nil
    }

    // MARK: While the module runs

    // The writer and the watchdog run as children, and the reader runs in the body so it can add
    // a child for each call. The storage calls share one child, as two of them can touch the same
    // key: with a child each, an older save could land after a newer one. Their answers go out
    // from another, in the same order, so a module that's slow to read them doesn't hold up its
    // next save. Once the reader stops, everything else is cancelled, and the storage calls still
    // in line are dropped.
    private func serve(_ channel: ProcessChannel, elapsed: @escaping @Sendable () -> Duration)
        async
    {
        await withDiscardingTaskGroup { group in
            // A pipe that breaks means the host has gone or closed stdin, and the reader or the
            // watchdog finds out which.
            group.addTask { try? await channel.pumpOutbox() }
            group.addTask { await self.watch(channel, elapsed: elapsed) }
            let answers = AsyncStream.makeStream(of: Answer.self)
            group.addTask { [calls = storageCalls.stream] in
                for await call in calls {
                    if self.hasEnded { return }
                    answers.continuation.yield(await self.answer(call))
                }
            }
            group.addTask {
                for await answer in answers.stream { await self.settle(answer, on: channel) }
            }
            await read(channel, elapsed: elapsed, calls: &group)
            group.cancelAll()
        }
    }

    private func read(
        _ channel: ProcessChannel, elapsed: @Sendable () -> Duration,
        calls group: inout DiscardingTaskGroup
    ) async {
        while !hasEnded {
            let next = await Self.nextLine(of: channel)
            // A stop, a kill(), the watchdog or a cancel can end the run while the read waits, and
            // lines can still be in the channel after the kill, so whatever the read brings is
            // checked against the end first. Nothing of it reaches the router or the screen once
            // the run has ended.
            if Task.isCancelled { finish(.stopped) }
            if hasEnded { return }
            switch next {
            case .tooLong:
                finish(.paused(.lineTooLong))
            case .ended:
                // nextLine gives nil on a cancel as well as at the end of stdout, and a kill makes
                // the end of stdout too, so by here it's a host that closed stdout by itself, and
                // its exit says why.
                finish(RuntimeEnd(hostExit: await channel.exit(), afterHello: true))
            case .line(let bytes):
                if let end = handle(bytes, channel: channel, at: elapsed(), calls: &group) {
                    finish(end)
                }
            }
        }
    }

    // Takes one line from the host, or gives the end it brings. The nesting is checked on the raw
    // bytes first, as the decoder recurses once a level and an actor runs on a small stack.
    private func handle(
        _ bytes: [UInt8], channel: ProcessChannel, at now: Duration,
        calls group: inout DiscardingTaskGroup
    ) -> RuntimeEnd? {
        guard JSONNesting.isWithin(bytes, depth: HostLimits.nesting) else {
            return .paused(.nestedTooDeep)
        }
        let reply: HostReply
        do {
            reply = try decoder.decode(HostReply.self, from: Data(bytes))
        } catch {
            return Self.isJSON(bytes) ? .protocolFault("bad-reply") : .paused(.notJSON)
        }
        switch reply {
        case .hello:
            return .protocolFault("second-hello")
        case .batch(let ops):
            return screen(ops, bytes: bytes.count, at: now)
        case .pong(let id):
            watchdog.ponged(id)
        case .log(let text):
            note(text, at: now)
        case .call(let id, let name, let args):
            return call(id, name: name, args: args, channel: channel, calls: &group)
        }
        return nil
    }

    // A batch over the op cap is refused as that, before it can drain the rate bucket. One that
    // passes both caps goes to the shadow tree, and to the relay while a panel is attached, with
    // the size of the line it came in.
    private func screen(_ ops: [WireValue], bytes: Int, at now: Duration) -> RuntimeEnd? {
        guard ops.count <= limits.opsPerBatch else { return .paused(.tooManyOps) }
        guard rate.take(ops.count, at: now) else { return .paused(.tooFast) }
        switch shadow.apply(ops) {
        case .failure(let refusal):
            return .paused(refusal)
        case .success(let batch):
            if attached { relay.post(batch, generation: generation, bytes: bytes) }
            return nil
        }
    }

    // The host keeps its module to callsInFlight calls and never reuses a waiting id, so a host
    // that does either has gone wrong. The id leaves the count before its result goes out, so the
    // count here is never above the host's own. The host checks the name and the args with the
    // same caps before it sends a call, the args with the same measure too, so a call that fails
    // them here is another host gone wrong, and it never reaches the router.
    private func call(
        _ id: Int, name: String, args: WireValue, channel: ProcessChannel,
        calls group: inout DiscardingTaskGroup
    ) -> RuntimeEnd? {
        guard wireIDs.contains(id), !callsWaiting.contains(id) else {
            return .protocolFault("bad-call-id")
        }
        guard callsWaiting.count < HostLimits.callsInFlight else {
            return .protocolFault("too-many-calls")
        }
        guard (1...HostLimits.callNameCharacters).contains(name.utf16.count),
            case .object = args, HostLimits.callArgsFit(args)
        else { return .protocolFault("bad-call") }
        callsWaiting.insert(id)
        let call = Call(id: id, name: name, args: args)
        if StorageCall.Name(exactly: name) != nil {
            storageCalls.continuation.yield(call)
        } else {
            group.addTask { await self.settle(self.answer(call), on: channel) }
        }
        return nil
    }

    // Runs off the actor, so a slow answer never holds up the reader.
    @concurrent
    private nonisolated func answer(_ call: Call) async -> Answer {
        Answer(id: call.id, outcome: await router.answer(name: call.name, args: call.args))
    }

    // The result waits its turn in the outbox rather than being dropped, as the module's promise
    // would never settle without it. A result that comes after the end has nowhere to go.
    private func settle(_ answer: Answer, on channel: ProcessChannel) async {
        callsWaiting.remove(answer.id)
        guard !hasEnded, let line = Self.resultLine(answer.id, answer.outcome) else { return }
        _ = await channel.send(line)
    }

    // The result's line, or a refusal in its place: bad-answer when the answer has no JSON form,
    // such as a number that isn't finite, and call-too-large when its line would be over the
    // host's cap or nested deeper than it reads, as either would end the host.
    private static func resultLine(_ id: Int, _ outcome: CallOutcome) -> [UInt8]? {
        guard let data = try? HostMessage.result(id: id, outcome: outcome).encoded() else {
            return (try? HostMessage.result(id: id, outcome: .badAnswer).encoded())
                .map { Array($0) }
        }
        guard data.count <= HostLimits.lineBytes,
            JSONNesting.isWithin(data, depth: HostLimits.nesting)
        else {
            return (try? HostMessage.result(id: id, outcome: .tooLarge).encoded())
                .map { Array($0) }
        }
        return Array(data)
    }

    // A module's log line goes to the log cut to the host's own cap, as a broken host could send
    // one as long as a whole line, and only as fast as the log bucket allows, so a module that
    // logs in a loop can't flood it. Lines over the rate are counted. The count goes to the log
    // ahead of the next line that gets through, at most once a second so counts can't fill the
    // log instead, and once more when the run ends.
    private func note(_ text: String, at now: Duration) {
        guard logRate.take(1, at: now) else {
            droppedLogs += 1
            return
        }
        if lastDropCount.map({ now - $0 >= .seconds(1) }) ?? true, droppedLogs > 0 {
            writeDropCount()
            lastDropCount = now
        }
        log(cleanText(Self.cut(text, toBytes: HostLimits.logTextBytes)))
    }

    private func writeDropCount() {
        switch droppedLogs {
        case 0: return
        case 1: log("Dropped 1 log line because the module sent it too fast.")
        case let count: log("Dropped \(count) log lines because the module sent them too fast.")
        }
        droppedLogs = 0
    }

    // Ticks the watchdog every footprintPoll until the run ends. A ping that doesn't fit in the
    // outbox is dropped, and as a full outbox means the host isn't reading, the missed pong is
    // fair. Each tick also hands over a panels list that a full outbox turned away, so it reaches
    // the module even when nothing else goes out. The one read of the host's usage that gives the
    // watchdog its footprint is kept too, so its CPU time comes at no extra cost.
    private func watch(_ channel: ProcessChannel, elapsed: @Sendable () -> Duration) async {
        while true {
            do { try await clock.sleep(for: limits.footprintPoll) } catch { return }
            if hasEnded { return }
            let usage = channel.usage()
            life.withLock { s in
                _ = s.payOwed()
                if let usage { s.usage = usage }
            }
            let actions = watchdog.tick(
                at: elapsed(), footprint: usage?.footprint, cpuTime: usage?.cpuTime)
            for action in actions {
                switch action {
                case .ping(let id):
                    if let line = try? HostMessage.ping(id).encoded() {
                        _ = channel.offer(Array(line))
                    }
                case .killOverMemory(let footprint):
                    finish(.overMemory(footprint))
                    return
                case .killHung:
                    finish(.hung)
                    return
                case .killBusy:
                    finish(.busy)
                    return
                }
            }
        }
    }

    // MARK: Helpers

    // The text cut to at most limit bytes of UTF-8, between two scalars.
    private static func cut(_ text: String, toBytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var scalars = String.UnicodeScalarView()
        var bytes = 0
        for scalar in text.unicodeScalars {
            bytes += UTF8.width(scalar)
            guard bytes <= limit else { break }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private static func nextLine(of channel: ProcessChannel) async -> Read {
        do throws(ChannelReadError) {
            guard let line = try await channel.nextLine(limit: HostLimits.replyLineBytes) else {
                return .ended
            }
            return .line(line)
        } catch {
            return .tooLong
        }
    }

    // Only for a line that didn't decode as a reply: valid JSON there is a host that broke the
    // protocol, while anything else isn't JSON at all. The nesting was checked already.
    private static func isJSON(_ bytes: [UInt8]) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed)) != nil
    }
}
