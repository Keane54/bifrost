import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import Heimdall

// A timing run, not part of the suite: one edit, one build, one reload, through Bifrost's own code
// with the real FolderWatcher. It loads a module's dist into a hub with the real reconciler (the
// app's shared one-second poll included), the real host, Heimdall's core and the 300 ms debounce,
// opens its panel in sample mode, then again and again changes the panel's label in
// src/module.tsx and waits for the new label in the panel's mirror, which is what the panel draws
// from. editBuildReload runs `pnpm build` (the SDK's writer) after each save; editDevReload leaves
// `pnpm dev --json` running from the start and only saves, and reads each build's parts (the type
// check, the bundle step and the publication) from the line of JSON dev gives it.
//
// Each edit's label is its own token, and the edit waits only for that label, so a late reload of
// an earlier edit can't count for a later one. An edit that doesn't show within BUILD_TIMING_BOUND
// seconds (20 unless given) is waited for BUILD_TIMING_TAIL seconds more (20 unless given), which
// tells one that came late from one that never came. The Event log's reload lines and the
// watcher's reports, each with its time, give how many reloads each edit brought, and for dev, its
// lines give how many builds.
//
// It only runs when BUILD_TIMING_MODULE names the module's folder, outside the test sandbox as the
// real host needs, with BIFROST_TEST_MODULE_HOST as the old clients' suite has it,
// BUILD_TIMING_PNPM (the pnpm to build with), BUILD_TIMING_WORK (a folder of its own for the hub's
// store and the logs) and BUILD_TIMING_RESULTS (where the times go as JSON). BUILD_TIMING_EDITS
// says how many edits, 10 when it's left out. The module's package.json needs a dev script for
// editDevReload. Nothing here touches Bifrost's real state.

// Each watcher report with the time it reached the main actor.
@MainActor
private final class TimedWatcher: FolderWatching {
    let inner: any FolderWatching
    private(set) var reports: [(name: String, at: Double)] = []

    init(_ inner: any FolderWatching) {
        self.inner = inner
    }

    func watch(
        _ folders: Set<String>, names: Set<String>,
        onChange: @escaping @MainActor (_ folder: String, _ name: String) -> Void
    ) {
        inner.watch(folders, names: names) { [weak self] folder, name in
            self?.reports.append((name, epochMilliseconds()))
            onChange(folder, name)
        }
    }

    func stop() { inner.stop() }
}

// A display at 60 Hz: while the frame clock wants frames, one every 16.7 ms.
@MainActor
private final class SixtyHertz: FrameTicker {
    var onFrame: (@MainActor () -> Void)?
    private(set) var isRunning = false
    private var task: Task<Void, Never>?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        task = Task { @MainActor [weak self] in
            while let self, self.isRunning {
                try? await Task.sleep(for: .microseconds(16_667))
                if self.isRunning { self.onFrame?() }
            }
        }
    }

    func stop() {
        isRunning = false
        task?.cancel()
        task = nil
    }
}

// The time on the wall clock in ms.
private func epochMilliseconds() -> Double {
    Date().timeIntervalSince1970 * 1000
}

private func environment(_ name: String) -> String? {
    guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else { return nil }
    return value
}

// The one-minute load average.
private func loadAverage() -> Double {
    var loads = [0.0, 0.0, 0.0]
    return getloadavg(&loads, 3) == 3 ? loads[0] : -1
}

// When the file's inode last changed, in ms on the wall clock, which for the record is the time
// its rename committed the build.
private func changeTime(_ path: String) -> Double? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return Double(info.st_ctimespec.tv_sec) * 1000 + Double(info.st_ctimespec.tv_nsec) / 1e6
}

@MainActor
private func find(_ node: MirrorNode, label: String) -> Bool {
    if node.kind == .block(.textField), node.string("label") == label { return true }
    return node.children.contains { find($0, label: label) }
}

// Waits for the condition every millisecond for at most the limit, without an issue, as an edit
// that misses its bound is still waited for to tell late from lost.
@MainActor
private func waitQuietly(within limit: Duration, _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + limit
    while !condition() {
        if ContinuousClock.now >= end { return condition() }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return true
}

// Runs `pnpm build` in the module's folder and waits for it, with its output in the log.
private func build(pnpm: String, in module: URL, log: URL) async throws -> Int32 {
    let process = Process()
    process.executableURL = URL(filePath: pnpm)
    process.arguments = ["build"]
    process.currentDirectoryURL = module
    let handle = try FileHandle(forWritingTo: log)
    try handle.seekToEnd()
    process.standardOutput = handle
    process.standardError = handle
    try process.run()
    while process.isRunning { try await Task.sleep(for: .milliseconds(2)) }
    try handle.close()
    return process.terminationStatus
}

// The priority and nice value ps gives the process.
private func priorityAndNice(_ pid: Int32) -> String {
    let ps = Process()
    ps.executableURL = URL(filePath: "/bin/ps")
    ps.arguments = ["-o", "pri=,nice=", "-p", String(pid)]
    let output = Pipe()
    ps.standardOutput = output
    guard (try? ps.run()) != nil else { return "" }
    ps.waitUntilExit()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

// The settings every run reads from its environment.
private struct TimingRun {
    let module: URL
    let pnpm: String
    let work: URL
    let results: String
    let edits: Int
    let bound: Int
    let tail: Int
    let source: URL
    let dist: URL
    let record: String
    let original: String

    init() throws {
        module = URL(filePath: try #require(environment("BUILD_TIMING_MODULE")))
        pnpm = try #require(environment("BUILD_TIMING_PNPM"))
        work = URL(
            filePath: try #require(environment("BUILD_TIMING_WORK")), directoryHint: .isDirectory)
        results = try #require(environment("BUILD_TIMING_RESULTS"))
        edits = Int(environment("BUILD_TIMING_EDITS") ?? "10") ?? 10
        bound = Int(environment("BUILD_TIMING_BOUND") ?? "20") ?? 20
        tail = Int(environment("BUILD_TIMING_TAIL") ?? "20") ?? 20
        source = module.appending(path: "src/module.tsx")
        dist = module.appending(path: "dist", directoryHint: .isDirectory)
        record = dist.appending(path: PublicationRecord.fileName).path(percentEncoded: false)
        original = try String(contentsOf: source, encoding: .utf8)
        try #require(original.contains(#"label="Note""#))
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    // Saves the edit's label into the module's code, written in place as an editor does.
    func save(_ label: String) throws {
        let text = original.replacing(#"label="Note""#, with: #"label="\#(label)""#)
        try Data(text.utf8).write(to: source)
    }

    // Waits for the label within the bound, then the tail, and notes which it was.
    @MainActor
    func wait(for label: String, in hub: TimingHub, row: inout [String: Double]) async {
        if await waitQuietly(within: .seconds(bound), { hub.shows(label) }) {
            row["visible"] = epochMilliseconds()
        } else if await waitQuietly(within: .seconds(tail), { hub.shows(label) }) {
            row["late"] = epochMilliseconds()
        }
    }

    func write(_ output: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(filePath: results))
    }
}

// The lines of JSON a dev session has written so far, each parsed.
private func devLines(_ path: URL) -> [[String: Any]] {
    guard let text = try? String(contentsOf: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

@MainActor
@Suite(
    "Build timing", .serialized, .timeLimit(.minutes(30)), .tags(.realProcess, .timing),
    .enabled(if: environment("BUILD_TIMING_MODULE") != nil, "Only for the build timing runs"))
struct BuildTimingTests {
    @Test func editBuildReload() async throws {
        let run = try TimingRun()
        defer { try? Data(run.original.utf8).write(to: run.source) }
        let buildLog = run.work.appending(path: "build.log")
        try Data().write(to: buildLog)
        try await expectEqual(build(pnpm: run.pnpm, in: run.module, log: buildLog), 0)
        let hub = try await TimingHub(dist: run.dist, work: run.work)
        defer { hub.hub.stopAll() }
        let priority = priorityAndNice(getpid())

        var rows: [[String: Double]] = []
        for edit in 1...run.edits {
            try await Task.sleep(for: .milliseconds(1500))
            let label = "Note \(edit)"
            let loadAtSave = loadAverage()
            let saved = epochMilliseconds()
            try run.save(label)
            let status = try await build(pnpm: run.pnpm, in: run.module, log: buildLog)
            let built = epochMilliseconds()
            var row: [String: Double] = [
                "edit": Double(edit), "saved": saved, "built": built, "status": Double(status),
                "load": loadAtSave,
            ]
            if let published = changeTime(run.record) { row["published"] = published }
            await run.wait(for: label, in: hub, row: &row)
            rows.append(row)
        }
        // Long enough for a late report, and a second reload of the last edit, to show.
        try await Task.sleep(for: .seconds(run.tail))
        hub.countReloads(in: &rows, until: epochMilliseconds())
        var output = hub.output()
        output["rows"] = rows
        output["bound"] = run.bound
        output["tail"] = run.tail
        output["priorityAndNice"] = priority
        try run.write(output)

        for row in rows {
            let edit = Int(row["edit"] ?? 0)
            expectEqual(row["status"], 0, "edit \(edit)'s build failed")
            #expect(row["visible"] != nil, "edit \(edit) didn't show within \(run.bound) s")
            expectEqual(row["reloads"], 1, "edit \(edit) reloaded \(row["reloads"] ?? 0) times")
        }
    }

    // The same edits with `pnpm dev --json` running throughout: each save is all the run does, and
    // dev's own line for each build says when it saw the change, when it started and how long its
    // type check, bundle step and publication took.
    @Test func editDevReload() async throws {
        let run = try TimingRun()
        defer { try? Data(run.original.utf8).write(to: run.source) }
        let devOut = run.work.appending(path: "dev.jsonl")
        let devErr = run.work.appending(path: "dev.log")
        let dev = try startDev(pnpm: run.pnpm, in: run.module, out: devOut, err: devErr)
        defer { stopDev(dev) }
        #expect(await waitUntil(within: .seconds(60)) { !devLines(devOut).isEmpty })
        expectEqual(devLines(devOut).first?["outcome"] as? String, "built")
        let hub = try await TimingHub(dist: run.dist, work: run.work)
        defer { hub.hub.stopAll() }
        let priority = priorityAndNice(getpid())
        let devPriority = ([dev.processIdentifier] + descendants(of: dev.processIdentifier)).map {
            priorityAndNice($0)
        }

        var rows: [[String: Double]] = []
        for edit in 1...run.edits {
            try await Task.sleep(for: .milliseconds(1500))
            let label = "Note \(edit)"
            let loadAtSave = loadAverage()
            let saved = epochMilliseconds()
            try run.save(label)
            var row: [String: Double] = ["edit": Double(edit), "saved": saved, "load": loadAtSave]
            await run.wait(for: label, in: hub, row: &row)
            if let published = changeTime(run.record) { row["published"] = published }
            rows.append(row)
        }
        try await Task.sleep(for: .seconds(run.tail))
        let end = epochMilliseconds()
        hub.countReloads(in: &rows, until: end)

        // Each edit's builds from dev's lines, by when each started, with the parts of the one that
        // published.
        let lines = devLines(devOut)
        let starts = rows.compactMap { $0["saved"] }
        for index in rows.indices {
            let (from, to) = (starts[index], index + 1 < starts.count ? starts[index + 1] : end)
            let mine = lines.filter {
                guard let started = $0["startedAt"] as? Double else { return false }
                return started >= from && started < to
            }
            let built = mine.filter { $0["outcome"] as? String == "built" }
            rows[index]["builds"] = Double(built.count)
            let outdated = mine.filter { $0["outcome"] as? String == "outdated" }
            rows[index]["outdated"] = Double(outdated.count)
            guard let last = built.last else { continue }
            rows[index]["seen"] = last["seenAt"] as? Double
            rows[index]["started"] = last["startedAt"] as? Double
            let timings = last["timings"] as? [String: Double] ?? [:]
            for part in ["check", "bundle", "publish", "total"] {
                rows[index][part] = timings[part]
            }
        }
        var output = hub.output()
        output["rows"] = rows
        output["bound"] = run.bound
        output["tail"] = run.tail
        output["priorityAndNice"] = priority
        output["devPriorityAndNice"] = devPriority
        output["devLines"] = lines
        try run.write(output)

        for row in rows {
            let edit = Int(row["edit"] ?? 0)
            #expect(row["visible"] != nil, "edit \(edit) didn't show within \(run.bound) s")
            expectEqual(row["reloads"], 1, "edit \(edit) reloaded \(row["reloads"] ?? 0) times")
            expectEqual(row["builds"], 1, "edit \(edit) built \(row["builds"] ?? 0) times")
        }
    }
}

// Starts `pnpm dev --json` in the module's folder, its lines to out and anything else to err.
private func startDev(pnpm: String, in module: URL, out: URL, err: URL) throws -> Process {
    let process = Process()
    process.executableURL = URL(filePath: pnpm)
    process.arguments = ["dev", "--json"]
    process.currentDirectoryURL = module
    try Data().write(to: out)
    try Data().write(to: err)
    process.standardOutput = try FileHandle(forWritingTo: out)
    process.standardError = try FileHandle(forWritingTo: err)
    try process.run()
    return process
}

// Every process below this one, as pgrep -P finds each one's children.
private func descendants(of pid: Int32) -> [Int32] {
    let pgrep = Process()
    pgrep.executableURL = URL(filePath: "/usr/bin/pgrep")
    pgrep.arguments = ["-P", String(pid)]
    let output = Pipe()
    pgrep.standardOutput = output
    guard (try? pgrep.run()) != nil else { return [] }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    pgrep.waitUntilExit()
    let children = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
        Int32($0.trimmingCharacters(in: .whitespaces))
    }
    return children + children.flatMap { descendants(of: $0) }
}

// Stops the dev session as Ctrl-C in a terminal does, with SIGINT to pnpm and everything it
// started, as pnpm doesn't pass the signal on by itself, and kills whatever is left after 20 s.
private func stopDev(_ process: Process) {
    let all = [process.processIdentifier] + descendants(of: process.processIdentifier)
    for pid in all { kill(pid, SIGINT) }
    let end = Date().addingTimeInterval(20)
    let alive = { all.filter { kill($0, 0) == 0 } }
    while !alive().isEmpty, Date() < end { usleep(10_000) }
    for pid in alive() { kill(pid, SIGKILL) }
}

// The hub a timing run watches the module's dist with, its panel open in sample mode and showing
// the module's first label, and the Event log's lines with their times.
@MainActor
private final class TimingHub {
    let hub: ModuleHub
    let watcher: TimedWatcher
    let id: String
    let logged: Recorder<(String, Double)>
    let log: Recorder<String>

    init(dist: URL, work: URL) async throws {
        let host = try RealModuleHost.require()
        let clock = ContinuousClock()
        let links = LinkCalls()
        let log = Recorder<String>()
        let logged = Recorder<(String, Double)>()
        self.log = log
        self.logged = logged
        let core = HeimdallCore(
            supportFolder: work.appending(path: "support"),
            jobsRoot: work.appending(path: "jobs/bifrost-test"), links: links.links,
            clock: clock, log: { log.record($0) })
        let watcher = TimedWatcher(FolderWatcher())
        let hub = ModuleHub(
            config: ModuleHubConfig(
                hostPath: host, storeFolder: work.appending(path: "support"),
                environment: { HostEnvironment(locale: "en-GB", timeZone: "Europe/London") }),
            developerMode: { true }, open: { _ in }, close: { _ in }, clock: clock,
            ticker: SixtyHertz(),
            log: { line in
                log.record(line)
                logged.record((line, epochMilliseconds()))
            }, core: core, watcher: watcher)
        self.watcher = watcher
        self.hub = hub
        hub.setDeveloperMode(true)

        let load = Task { await hub.dev.load(folder: dist) }
        #expect(await waitUntil(within: .seconds(30)) { core.desk.current != nil })
        if let item = core.desk.current { core.desk.answer(true, item: item.id) }
        #expect(await load.value == nil)
        let manifest = try JSONSerialization.jsonObject(
            with: Data(contentsOf: dist.appending(path: "bifrost-module.json")))
        id = try #require((manifest as? [String: Any])?["id"] as? String)
        try #require(hub.entry(id) != nil)
        hub.dev.setSampleData(true, for: id)
        let panel = PanelID.module(id: id, panel: "main")
        hub.panelOpened(panel)
        hub.panelShown(panel, true)
        #expect(
            await waitUntil(within: .seconds(30), every: .milliseconds(1)) { self.shows("Note") })
    }

    func shows(_ label: String) -> Bool {
        guard let root = hub.sessions[id]?.mirror.root else { return false }
        return find(root, label: label)
    }

    // Each edit's reloads and record reports, from its save to the next edit's save.
    func countReloads(in rows: inout [[String: Double]], until end: Double) {
        let reloadLine = "\(id): Reloaded after its files changed."
        let starts = rows.compactMap { $0["saved"] }
        for index in rows.indices {
            let (from, to) = (starts[index], index + 1 < starts.count ? starts[index + 1] : end)
            let within = { (time: Double) in time >= from && time < to }
            let reloads = logged.values.filter { $0.0 == reloadLine && within($0.1) }
            rows[index]["reloads"] = Double(reloads.count)
            if let first = reloads.first { rows[index]["reloaded"] = first.1 }
            let reports = watcher.reports.filter {
                $0.name == PublicationRecord.fileName && within($0.at)
            }
            rows[index]["recordReports"] = Double(reports.count)
            if let first = reports.first { rows[index]["recordReported"] = first.at }
        }
    }

    // What every run writes beside its rows.
    func output() -> [String: Any] {
        [
            "log": log.values, "logTimes": logged.values.map { [$0.0, $0.1] as [Any] },
            "reports": watcher.reports.map { [$0.name, $0.at] as [Any] },
        ]
    }
}
