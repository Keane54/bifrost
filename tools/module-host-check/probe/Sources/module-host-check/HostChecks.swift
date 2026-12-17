import Foundation

// One check of the report: its name, whether it passed and what it measured. The value goes in
// pass or fail, so the phase 1 plan gets the real numbers either way.
struct Check {
    let name: String
    let passed: Bool
    let value: JSON
}

// The checks of the plan against the real host. The main host gets the test module and stays up
// for the hello, the self-test, the module's start lines and calls, the first tree, a signal, the
// pings, the clicks, the footprints and its stderr. Five more hosts each test one way to end: a
// code line over the cap, stdin closed after the hello, stdin closed while the module spins,
// stdout closed before a ping and an event nested too deep. Each host keeps its stdin open until
// its last check is done, and is killed and reaped at the end whatever happened.
struct HostChecks {
    let hostPath: String
    let source: String

    // Protocol 3 is the one whose code line carries the inventory.
    private static let protocolVersion: JSON = 3
    private static let helloWait = Duration.seconds(5)
    // The first batch passes within 500 ms, but the check waits longer so a slow one still gets
    // its real time in the report.
    private static let firstTreeLimit = Duration.milliseconds(500)
    private static let firstTreeWait = Duration.seconds(10)
    // A first tree has to be the whole 50-card app, counting create and text ops together.
    private static let firstTreeNodes = 500
    // The module logs its globals, import, environment and call lines within this long of the
    // code line.
    private static let startLinesLimit = Duration.seconds(2)
    private static let globalNames = [
        "fetch", "XMLHttpRequest", "WebSocket", "Worker", "WebAssembly", "require", "process",
    ]
    // The code line's locale and time zone. Midnight UTC on 1 January 1970 was noon in Auckland,
    // which kept standard time all that year, so a host that hands the zone on logs hour 12.
    private static let locale = "en-GB"
    private static let timeZone = "Pacific/Auckland"
    private static let hourThere: JSON = "12"
    // A small inventory in the shape Heimdall sends, which the module has to find frozen all the
    // way down, with this schema.
    private static let inventory: JSON = [
        "schema": 1,
        "capabilities": ["storage": ["revision": 1, "calls": ["storage.get": .array(["key"])]]],
    ]
    private static let inventorySchema: JSON = 1
    // The signals the check sends, each with the line the module logs once it has it. The second
    // has a real value, so its JSON goes through the host's parse on the way to the module.
    private static let signals: [(line: JSON, log: String)] = [
        (["type": "signal", "name": "refresh", "value": .null], "signal refresh null"),
        (["type": "signal", "name": "update", "value": ["n": 1]], #"signal update {"n":1}"#),
    ]
    private static let pings = 1_000
    private static let roundTripLimit = Duration.milliseconds(5)
    private static let clicks = 1_000
    private static let replyWait = Duration.seconds(2)
    // The pings and the clicks each stop at this long in all, so a slow host still gets its
    // report well inside the job's time limit, rather than up to 2 s for each of 1,000.
    private static let loopLimit = Duration.seconds(60)
    // With the JIT on, the spike's host reached 90 MB after 1,000 clicks.
    private static let footprintLimit: UInt64 = 40 * 1_048_576
    private static let oversizedBytes = 9 * 1_048_576
    private static let oversizedLimit = Duration.seconds(2)
    // How long a host gets to end once its stdin or stdout closes or a deep line goes in.
    private static let endLimit = Duration.seconds(1)
    // The busy module spins this long before its stdin closes, so the host is surely inside it.
    private static let busyCode = "for(;;){}"
    private static let busyWait = Duration.milliseconds(300)
    private static let deepLevels = 17
    private static let moduleNames = [
        "globals", "importRejected", "environment", "callRefused", "callCap", "firstTree",
        "signal", "roundTrip", "footprintFirstTree", "footprintAfterEvents",
    ]

    func run() -> [Check] {
        // Opened before the first host starts and held until the last one has gone.
        let canary = Canary.open()
        defer { canary?.close() }
        return mainHost(canary: canary)
            + [oversizedLine(), stdinClosed(), busyStdinClosed(), stdoutClosed(), deepLine()]
    }

    private func mainHost(canary: Canary?) -> [Check] {
        let host: HostProcess
        do {
            host = try HostProcess.start(hostPath)
        } catch {
            let names = ["hello", "selfTest"] + Self.moduleNames + ["stderrEmpty"]
            return names.map {
                Check(name: $0, passed: false, value: ["error": .string(error.message)])
            }
        }
        defer { host.stop() }
        // Nothing goes to the host before its hello, so the hello can't depend on any input.
        let hello = host.next(by: host.startedAt + Self.helloWait)
        let first = [Self.hello(hello, host), Self.selfTest(hello, canary)]
        guard first.allSatisfy(\.passed) else {
            // The host ends itself straight after a failed self-test, so it gets a moment to do
            // that, and its state is read before stderrEmpty stops it, which kills a host that's
            // still running and would always read as signal 9.
            let state = host.waitForExit(by: .now + Self.endLimit)?.json ?? "running"
            let skipped = Self.moduleNames.map { name in
                Check(
                    name: name, passed: false,
                    value: [
                        "error": "the host never got the code, as the hello or self-test failed",
                        "host": state,
                    ])
            }
            return first + skipped + [Self.stderrEmpty(host)]
        }
        return first + moduleChecks(host) + [Self.stderrEmpty(host)]
    }

    // The code goes in once, and everything after it reads what the module does with it.
    private func moduleChecks(_ host: HostProcess) -> [Check] {
        let code = Self.codeLine(source)
        let sent = ContinuousClock.now
        let delivered = host.send(code, by: sent + Self.firstTreeWait) == code.count
        let batch = delivered ? host.next(by: sent + Self.firstTreeWait) : nil
        let firstFootprint = host.footprint
        let firstBatchProblem = Self.firstBatchProblem(delivered: delivered, batch)
        let firstTree = Self.firstTree(batch, problem: firstBatchProblem, sent: sent, host: host)
        let globals = Self.globals(
            host.log(by: sent + Self.startLinesLimit) { $0.hasPrefix("globals ") }, sent: sent)
        let importLine = host.log(by: sent + Self.startLinesLimit) {
            $0.hasPrefix("import rejected") || $0.hasPrefix("import allowed")
        }
        let importRejected = Self.importRejected(importLine, sent: sent)
        let environment = Self.environment(
            host.log(by: sent + Self.startLinesLimit) { $0.hasPrefix("environment ") }, sent: sent)
        let refusedLine = host.log(by: sent + Self.startLinesLimit) {
            $0.hasPrefix("call rejected") || $0 == "call resolved"
        }
        let callRefused = Self.callLine(
            "callRefused", refusedLine, expected: "call rejected: not-available-yet", sent: sent)
        let capLine = host.log(by: sent + Self.startLinesLimit) { $0.hasPrefix("call cap: ") }
        // The answered count goes in the report: the first call and the 32 the host let through.
        let callCap = Self.callLine(
            "callCap", capLine, expected: "call cap: too-many-calls", sent: sent,
            answered: host.callsAnswered)
        let signal = Self.signal(host, problem: firstBatchProblem)
        let roundTrip = Self.roundTrip(host)
        let footprintFirstTree = Self.footprintFirstTree(
            firstFootprint, problem: firstBatchProblem)
        let footprintAfterEvents = Self.clicks(host, handler: Self.buttonHandler(batch))
        return [
            globals, importRejected, environment, callRefused, callCap, firstTree, signal,
            roundTrip, footprintFirstTree, footprintAfterEvents,
        ]
    }

    // The hello must be the host's very first line and arrive within 5 s of the start. next passes
    // over log lines, so a log line that came first is in the logs, and the check names it.
    private static func hello(_ line: HostLine?, _ host: HostProcess) -> Check {
        if let early = host.logs.first(where: { $0.index == 0 }) {
            return Check(
                name: "hello", passed: false,
                value: [
                    "error": "the first line was a log line, not the hello",
                    "line": .string(early.text),
                    "host": host.state,
                ])
        }
        guard let line else {
            return Check(
                name: "hello", passed: false,
                value: ["error": "no hello within 5 s", "host": host.state])
        }
        guard line.type == "hello", line.index == 0 else {
            return Check(
                name: "hello", passed: false,
                value: ["error": "the first line wasn't a hello", "line": .string(line.text)])
        }
        let elapsed = line.at - host.startedAt
        let version = line.json?["protocol"] ?? .null
        return Check(
            name: "hello", passed: version == protocolVersion && elapsed <= helloWait,
            value: ["ms": milliseconds(elapsed), "protocol": version])
    }

    // The host's own probes must all hit the sandbox, and the canary must really have been
    // inheritable, or a closed fds outcome would prove nothing.
    private static func selfTest(_ line: HostLine?, _ canary: Canary?) -> Check {
        let outcomes = line?.type == "hello" ? line?.json?["selfTest"] : nil
        let expected = [
            "fds": "closed", "lookup": "denied", "read": "denied", "socket": "denied",
            "spawn": "denied", "write": "denied",
        ]
        let probesPassed = expected.allSatisfy { outcomes?[$0.key]?.string == $0.value }
        let canaryValue: JSON =
            switch canary {
            case .some(let canary) where canary.inheritable: .number(Double(canary.descriptor))
            case .some: "not inheritable"
            case .none: "not opened"
            }
        return Check(
            name: "selfTest", passed: probesPassed && canary?.inheritable == true,
            value: ["canaryFd": canaryValue, "outcomes": outcomes ?? .null])
    }

    // The problem comes from firstBatchProblem, so a code line that never went in says so rather
    // than look like a host that took too long.
    private static func firstTree(
        _ line: HostLine?, problem: String?, sent: ContinuousClock.Instant, host: HostProcess
    ) -> Check {
        guard problem == nil, let line, let ops = line.json?["ops"]?.array else {
            return Check(
                name: "firstTree", passed: false,
                value: [
                    "error": .string(problem ?? "the first line after the code wasn't a batch"),
                    "line": line.map { .string($0.text) } ?? .null,
                    "logs": .array(host.logs.map { .string($0.logText) }),
                    "host": host.state,
                ])
        }
        let created = ops.count { $0[0] == "create" }
        let texts = ops.count { $0[0] == "text" }
        let elapsed = line.at - sent
        return Check(
            name: "firstTree",
            passed: elapsed <= firstTreeLimit && created + texts > firstTreeNodes,
            value: [
                "ms": milliseconds(elapsed), "create": .number(Double(created)),
                "text": .number(Double(texts)), "nodes": .number(Double(created + texts)),
                "ops": .number(Double(ops.count)), "bytes": .number(Double(line.text.utf8.count)),
            ])
    }

    // What kept a real first batch from arriving, or nil when one came with its ops.
    private static func firstBatchProblem(delivered: Bool, _ line: HostLine?) -> String? {
        guard delivered else { return "the code line didn't go in" }
        guard let line else { return "no batch within 10 s" }
        guard line.type == "batch", line.json?["ops"]?.array != nil else {
            return "the first line after the code wasn't a batch"
        }
        return nil
    }

    // The footprint only counts once a real first tree is in, because a host that never rendered
    // is small for the wrong reason.
    private static func footprintFirstTree(_ bytes: UInt64?, problem: String?) -> Check {
        var fields = footprintFields(bytes)
        if let problem { fields["error"] = .string(problem) }
        let small = bytes.map { $0 <= footprintLimit } ?? false
        return Check(
            name: "footprintFirstTree", passed: problem == nil && small, value: .object(fields))
    }

    // The module logs "globals " and then the typeof of each name as JSON, and every one must be
    // missing. The names are listed here too, so a line that leaves one out can't pass. The line
    // has to come within 2 s of the code, as the other start lines do, since one read while the
    // check waited for the first tree can be later than that.
    private static func globals(_ line: HostLine?, sent: ContinuousClock.Instant) -> Check {
        guard let line else {
            return Check(
                name: "globals", passed: false,
                value: ["error": "no globals line within 2 s of the code"])
        }
        guard let json = json(after: "globals ", in: line) else {
            return Check(
                name: "globals", passed: false,
                value: ["error": "the globals line isn't JSON", "line": .string(line.logText)])
        }
        let elapsed = line.at - sent
        let missing = globalNames.allSatisfy { json[$0] == "undefined" }
        return Check(
            name: "globals", passed: missing && elapsed <= startLinesLimit,
            value: adding("ms", milliseconds(elapsed), to: json))
    }

    // The module tries to import a data URL that any working loader could load, so a host with a
    // loader logs "import allowed" and fails. The line can come before or after the first batch.
    private static func importRejected(_ line: HostLine?, sent: ContinuousClock.Instant) -> Check {
        guard let line else {
            return Check(
                name: "importRejected", passed: false,
                value: ["error": "no import line within 2 s of the code"])
        }
        let elapsed = line.at - sent
        return Check(
            name: "importRejected",
            passed: line.logText.hasPrefix("import rejected") && elapsed <= startLinesLimit,
            value: ["ms": milliseconds(elapsed), "text": .string(line.logText)])
    }

    // The module logs "environment " and JSON with the locale and time zone it was handed, the
    // hour of new Date(0) in that zone, the zone a plain Intl call falls back to, and the schema of
    // the inventory it found and whether that was frozen all the way down. The fallback zone has to
    // be the code line's zone too, as it only is when the host set TZ before the context started,
    // so a host that stops doing that fails here, and so does one that drops the inventory or hands
    // it on unfrozen.
    private static func environment(_ line: HostLine?, sent: ContinuousClock.Instant) -> Check {
        guard let line else {
            return Check(
                name: "environment", passed: false,
                value: ["error": "no environment line within 2 s of the code"])
        }
        guard let json = json(after: "environment ", in: line) else {
            return Check(
                name: "environment", passed: false,
                value: ["error": "the environment line isn't JSON", "line": .string(line.logText)])
        }
        let elapsed = line.at - sent
        let echoed = json["locale"] == .string(locale) && json["timeZone"] == .string(timeZone)
            && json["defaultTimeZone"] == .string(timeZone)
            && json["inventorySchema"] == inventorySchema && json["inventoryFrozen"] == .bool(true)
        return Check(
            name: "environment",
            passed: echoed && json["hour"] == hourThere && elapsed <= startLinesLimit,
            value: adding("ms", milliseconds(elapsed), to: json))
    }

    // The module logs its first call's refusal, then the outcome of a burst of 33 calls, and each
    // check passes only on its exact line within 2 s of the code. A call that resolved, or a cap
    // that came before the 33rd call, logs something else and fails.
    private static func callLine(
        _ name: String, _ line: HostLine?, expected: String, sent: ContinuousClock.Instant,
        answered: Int? = nil
    ) -> Check {
        var fields: [String: JSON] = [:]
        if let answered { fields["answered"] = .number(Double(answered)) }
        guard let line else {
            fields["error"] = "no call line within 2 s of the code"
            return Check(name: name, passed: false, value: .object(fields))
        }
        let elapsed = line.at - sent
        fields["ms"] = milliseconds(elapsed)
        fields["text"] = .string(line.logText)
        return Check(
            name: name, passed: line.logText == expected && elapsed <= startLinesLimit,
            value: .object(fields))
    }

    // The signals go in one at a time once the first tree is out, so the module has run and set
    // its hook, and the module has to log each one within 2 s of its send. Without a real first
    // tree the module may never have run, so no signal is sent and the check fails with the
    // reason.
    private static func signal(_ host: HostProcess, problem: String?) -> Check {
        if let problem {
            return Check(name: "signal", passed: false, value: ["error": .string(problem)])
        }
        var sent: [JSON] = []
        for (line, expected) in signals {
            let one = send(signal: line, expecting: expected, to: host)
            sent.append(one.value)
            guard one.passed else {
                return Check(
                    name: "signal", passed: false,
                    value: ["signals": .array(sent), "host": host.state])
            }
        }
        return Check(name: "signal", passed: true, value: ["signals": .array(sent)])
    }

    // One signal and the line the module logs for it. Only a line read after the send counts, so
    // one logged before it can't pass for this signal's.
    private static func send(signal: JSON, expecting expected: String, to host: HostProcess)
        -> Check
    {
        let seen = host.logs.count
        let line = lineBytes(signal)
        let sent = ContinuousClock.now
        guard host.send(line, by: sent + replyWait) == line.count else {
            return Check(
                name: "signal", passed: false, value: ["error": "the signal line didn't go in"])
        }
        let logged = host.log(by: sent + replyWait, after: seen) { $0.hasPrefix("signal ") }
        guard let logged else {
            return Check(
                name: "signal", passed: false,
                value: ["error": "no signal line within 2 s of the signal"])
        }
        let elapsed = logged.at - sent
        return Check(
            name: "signal",
            passed: logged.logText == expected && elapsed >= .zero && elapsed <= replyWait,
            value: ["ms": milliseconds(elapsed), "text": .string(logged.logText)])
    }

    // 1,000 pings, one at a time, each timed from its write to the moment its pong is read, and
    // all of them within 60 s.
    private static func roundTrip(_ host: HostProcess) -> Check {
        let limit = ContinuousClock.now + loopLimit
        let overdue = "the 1,000 pings took longer than 60 s"
        var times: [Duration] = []
        var problem: String?
        for id in 1...pings {
            let start = ContinuousClock.now
            guard start < limit else {
                problem = overdue
                break
            }
            let deadline = min(start + replyWait, limit)
            let ping = lineBytes(["type": "ping", "id": .number(Double(id))])
            guard host.send(ping, by: deadline) == ping.count else {
                problem = reason("ping \(id) didn't go in", limit: limit, overdue: overdue)
                break
            }
            guard let reply = host.next(by: deadline) else {
                let missed = "no pong for ping \(id) within 2 s"
                problem = reason(missed, limit: limit, overdue: overdue)
                break
            }
            guard reply.type == "pong", reply.json?["id"] == .number(Double(id)) else {
                problem = "ping \(id) got \(reply.text)"
                break
            }
            times.append(reply.at - start)
        }
        times.sort()
        let median = percentile(times, 0.5)
        var fields: [String: JSON] = [
            "pongs": .number(Double(times.count)), "p50Ms": median.map(milliseconds) ?? .null,
            "p90Ms": percentile(times, 0.9).map(milliseconds) ?? .null,
            "p99Ms": percentile(times, 0.99).map(milliseconds) ?? .null,
            "maxMs": times.last.map(milliseconds) ?? .null,
        ]
        if let problem { fields["error"] = .string(problem) }
        return Check(
            name: "roundTrip",
            passed: problem == nil && median.map { $0 <= roundTripLimit } == true,
            value: .object(fields))
    }

    // 1,000 clicks on the first card's button, each waiting for its batch and all of them within
    // 60 s, then the footprint. The button's text counts the clicks, so the check only passes
    // when the last setText reads 1000.
    private static func clicks(_ host: HostProcess, handler: Int?) -> Check {
        guard let handler else {
            return Check(
                name: "footprintAfterEvents", passed: false,
                value: ["error": "the first tree has no Button with an onPress handler"])
        }
        let started = ContinuousClock.now
        let limit = started + loopLimit
        let overdue = "the 1,000 clicks took longer than 60 s"
        var batches = 0
        var lastText: JSON = .null
        var problem: String?
        for number in 1...clicks {
            let start = ContinuousClock.now
            guard start < limit else {
                problem = overdue
                break
            }
            let deadline = min(start + replyWait, limit)
            let event = lineBytes([
                "type": "event", "handler": .number(Double(handler)), "value": .null,
            ])
            guard host.send(event, by: deadline) == event.count else {
                problem = reason("click \(number) didn't go in", limit: limit, overdue: overdue)
                break
            }
            guard let reply = host.next(by: deadline), reply.type == "batch",
                let ops = reply.json?["ops"]?.array
            else {
                let missed = "click \(number) got no batch within 2 s"
                problem = reason(missed, limit: limit, overdue: overdue)
                break
            }
            batches += 1
            if let op = ops.last, op[0] == "setText" { lastText = op[2] ?? .null }
        }
        let elapsed = ContinuousClock.now - started
        let footprint = host.footprint
        var fields = footprintFields(footprint)
        fields["clicks"] = .number(Double(clicks))
        fields["batches"] = .number(Double(batches))
        fields["lastText"] = lastText
        fields["clicksMs"] = milliseconds(elapsed)
        if let problem { fields["error"] = .string(problem) }
        let small = footprint.map { $0 <= footprintLimit } ?? false
        let counted = lastText == .string(String(clicks))
        return Check(
            name: "footprintAfterEvents",
            passed: problem == nil && batches == clicks && counted && small,
            value: .object(fields))
    }

    // Everything the main host wrote on stderr in its whole run, which must be nothing:
    // JavaScriptCore writes there about an option it doesn't know, and the host must never write
    // anything but its protocol lines.
    private static func stderrEmpty(_ host: HostProcess) -> Check {
        host.closeInput()
        _ = host.waitForExit(by: .now + replyWait)
        host.stop()
        let text = String(decoding: host.errorBytes, as: UTF8.self)
        return Check(name: "stderrEmpty", passed: text.isEmpty, value: .string(text))
    }

    // A second host gets a code line of 9 MB, over the 8 MB cap, and has to end with exit 73 in
    // 2 s rather than hold on to it.
    private func oversizedLine() -> Check {
        let name = "oversizedLine"
        let host: HostProcess
        do {
            host = try startAndGreet()
        } catch {
            return Check(name: name, passed: false, value: ["error": .string(error.message)])
        }
        defer { host.stop() }
        let line = Self.oversizedCodeLine()
        let sent = ContinuousClock.now
        let written = host.send(line, by: sent + Self.oversizedLimit)
        let exit = host.waitForExit(by: sent + Self.oversizedLimit)
        let elapsed = host.exitedAt.map { $0 - sent }
        return Check(
            name: name,
            passed: exit == .exited(73) && elapsed.map { $0 <= Self.oversizedLimit } == true,
            value: [
                "exit": exit?.json ?? "running", "ms": elapsed.map(Self.milliseconds) ?? .null,
                "lineBytes": .number(Double(line.count)), "sentBytes": .number(Double(written)),
            ])
    }

    // A third host has its stdin closed after the hello, as when its parent goes away, and has
    // to end with exit 0 within 1 s.
    private func stdinClosed() -> Check {
        let name = "stdinClosed"
        let host: HostProcess
        do {
            host = try startAndGreet()
        } catch {
            return Check(name: name, passed: false, value: ["error": .string(error.message)])
        }
        defer { host.stop() }
        let closed = ContinuousClock.now
        host.closeInput()
        let exit = host.waitForExit(by: closed + Self.endLimit)
        let elapsed = host.exitedAt.map { $0 - closed }
        return Check(
            name: name,
            passed: exit == .exited(0) && elapsed.map { $0 <= Self.endLimit } == true,
            value: ["exit": exit?.json ?? "running", "ms": elapsed.map(Self.milliseconds) ?? .null])
    }

    // A fourth host runs a module that never returns, and has its stdin closed 300 ms later, as
    // when Bifrost dies while a module is stuck. The host reads stdin on its own thread, so it
    // still has to end with exit 0 within 1 s.
    private func busyStdinClosed() -> Check {
        let name = "busyStdinClosed"
        let host: HostProcess
        do {
            host = try startAndGreet()
        } catch {
            return Check(name: name, passed: false, value: ["error": .string(error.message)])
        }
        defer { host.stop() }
        let code = Self.codeLine(Self.busyCode)
        let sent = ContinuousClock.now
        let delivered = host.send(code, by: sent + Self.busyWait) == code.count
        // A host that ends before its stdin closes proves nothing about the close.
        let early = host.waitForExit(by: sent + Self.busyWait)
        guard delivered, early == nil else {
            return Check(
                name: name, passed: false,
                value: [
                    "error": .string(
                        delivered
                            ? "the host ended before its stdin closed"
                            : "the code line didn't go in"),
                    "exit": early?.json ?? "running",
                ])
        }
        let closed = ContinuousClock.now
        host.closeInput()
        let exit = host.waitForExit(by: closed + Self.endLimit)
        let elapsed = host.exitedAt.map { $0 - closed }
        return Check(
            name: name,
            passed: exit == .exited(0) && elapsed.map { $0 <= Self.endLimit } == true,
            value: ["exit": exit?.json ?? "running", "ms": elapsed.map(Self.milliseconds) ?? .null])
    }

    // A fifth host has its stdout closed after the hello and then gets a ping, so its pong meets a
    // broken pipe. Its spawn put SIGPIPE back to the default, so only a host that ignores it
    // itself ends with exit 0 within 1 s rather than dying of signal 13.
    private func stdoutClosed() -> Check {
        let name = "stdoutClosed"
        let host: HostProcess
        do {
            host = try startAndGreet()
        } catch {
            return Check(name: name, passed: false, value: ["error": .string(error.message)])
        }
        defer { host.stop() }
        host.closeOutput()
        let ping = Self.lineBytes(["type": "ping", "id": 1])
        let sent = ContinuousClock.now
        let written = host.send(ping, by: sent + Self.endLimit)
        let exit = host.waitForExit(by: sent + Self.endLimit)
        let elapsed = host.exitedAt.map { $0 - sent }
        return Check(
            name: name,
            passed: written == ping.count && exit == .exited(0)
                && elapsed.map { $0 <= Self.endLimit } == true,
            value: ["exit": exit?.json ?? "running", "ms": elapsed.map(Self.milliseconds) ?? .null])
    }

    // A sixth host gets an event whose value is 17 arrays deep, so the line nests past the host's
    // cap of 16 even without its own braces, and has to end with exit 73 within 1 s rather than
    // decode it.
    private func deepLine() -> Check {
        let name = "deepLine"
        let host: HostProcess
        do {
            host = try startAndGreet()
        } catch {
            return Check(name: name, passed: false, value: ["error": .string(error.message)])
        }
        defer { host.stop() }
        let open = String(repeating: "[", count: Self.deepLevels)
        let close = String(repeating: "]", count: Self.deepLevels)
        let line = Array(#"{"handler":1,"type":"event","value":"#.utf8)
            + Array((open + close + "}\n").utf8)
        let sent = ContinuousClock.now
        let written = host.send(line, by: sent + Self.endLimit)
        let exit = host.waitForExit(by: sent + Self.endLimit)
        let elapsed = host.exitedAt.map { $0 - sent }
        return Check(
            name: name,
            passed: exit == .exited(73) && elapsed.map { $0 <= Self.endLimit } == true,
            value: [
                "exit": exit?.json ?? "running", "ms": elapsed.map(Self.milliseconds) ?? .null,
                "levels": .number(Double(Self.deepLevels)),
                "sentBytes": .number(Double(written)),
            ])
    }

    // Starts a host and waits for its hello, so the check after it starts from a host that's
    // ready for input.
    private func startAndGreet() throws(HostStartError) -> HostProcess {
        let host = try HostProcess.start(hostPath)
        guard host.next(by: host.startedAt + Self.helloWait)?.type == "hello" else {
            let state = String(decoding: host.state.encodedLine(), as: UTF8.self)
            host.stop()
            throw HostStartError(message: "no hello within 5 s, host \(state)")
        }
        return host
    }

    // What stopped a loop of pings or clicks: its own problem, or the overall limit once that has
    // passed, as the last wait was cut short to end there.
    private static func reason(
        _ problem: String, limit: ContinuousClock.Instant, overdue: String
    ) -> String {
        ContinuousClock.now < limit ? problem : overdue
    }

    // The button of the first card, which the first batch creates with its onPress handler.
    private static func buttonHandler(_ line: HostLine?) -> Int? {
        for op in line?.json?["ops"]?.array ?? [] where op[0] == "create" && op[2] == "Button" {
            if let handler = op[3]?["onPress"]?["$fn"]?.number { return Int(handler) }
        }
        return nil
    }

    // A code line of exactly 9 MB with its newline. It's valid JSON with every field a code line
    // needs, so only its size can make the host refuse it.
    private static func oversizedCodeLine() -> [UInt8] {
        let head = Array(#"{"locale":"\#(locale)","source":""#.utf8)
        let tail = Array(#"","timeZone":"\#(timeZone)","type":"code"}"#.utf8) + [UInt8(ascii: "\n")]
        let filler = oversizedBytes - head.count - tail.count
        return head + [UInt8](repeating: UInt8(ascii: "a"), count: filler) + tail
    }

    // A code line in the shape Heimdall sends, with the locale, time zone and inventory the
    // environment check looks for.
    private static func codeLine(_ source: String) -> [UInt8] {
        lineBytes([
            "type": "code", "source": .string(source), "locale": .string(locale),
            "timeZone": .string(timeZone), "inventory": inventory,
        ])
    }

    private static func lineBytes(_ message: JSON) -> [UInt8] {
        message.encodedLine() + [UInt8(ascii: "\n")]
    }

    // The JSON after a log line's prefix, as the module's globals and environment lines carry it.
    private static func json(after prefix: String, in line: HostLine) -> JSON? {
        try? JSONDecoder().decode(JSON.self, from: Data(line.logText.dropFirst(prefix.count).utf8))
    }

    // An object with one more field, or the value as it was when it isn't an object.
    private static func adding(_ key: String, _ field: JSON, to value: JSON) -> JSON {
        guard case .object(var fields) = value else { return value }
        fields[key] = field
        return .object(fields)
    }

    private static func footprintFields(_ bytes: UInt64?) -> [String: JSON] {
        guard let bytes else { return ["error": "proc_pid_rusage failed"] }
        let megabytes = Double(bytes) / 1_048_576
        return ["bytes": .number(Double(bytes)), "mb": .number((megabytes * 100).rounded() / 100)]
    }

    // The nearest-rank percentile of sorted times.
    private static func percentile(_ sorted: [Duration], _ fraction: Double) -> Duration? {
        guard !sorted.isEmpty else { return nil }
        let rank = Int((Double(sorted.count) * fraction).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    // A duration in milliseconds, to the microsecond.
    private static func milliseconds(_ duration: Duration) -> JSON {
        let (seconds, attoseconds) = duration.components
        let value = Double(seconds) * 1000 + Double(attoseconds) / 1e15
        return .number((value * 1000).rounded() / 1000)
    }
}
