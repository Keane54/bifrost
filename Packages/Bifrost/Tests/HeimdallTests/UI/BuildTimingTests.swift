import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import Heimdall

// A timing run, not part of the suite: one edit, one `pnpm build`, one reload, through Bifrost's
// own code with the real FolderWatcher. It loads a module's dist into a hub with the real
// reconciler (the app's shared one-second poll included), the real host, Heimdall's core and the
// 300 ms debounce, opens its panel in sample mode, then again and again changes the panel's label
// in src/module.tsx, runs `pnpm build` (the SDK's writer) and waits for the new label in the
// panel's mirror, which is what the panel draws from.
//
// Each edit's label is its own token, and the edit waits only for that label, so a late reload of
// an earlier edit can't count for a later one. An edit that doesn't show within BUILD_TIMING_BOUND
// seconds (20 unless given) is waited for BUILD_TIMING_TAIL seconds more (20 unless given), which
// tells one that came late from one that never came. The Event log's reload lines and the
// watcher's reports, each with its time, give how many reloads each edit brought.
//
// It only runs when BUILD_TIMING_MODULE names the module's folder, outside the test sandbox as the
// real host needs, with BIFROST_TEST_MODULE_HOST as the old clients' suite has it,
// BUILD_TIMING_PNPM (the pnpm to build with), BUILD_TIMING_WORK (a folder of its own for the hub's
// store) and BUILD_TIMING_RESULTS (where the times go as JSON). BUILD_TIMING_EDITS says how many
// edits, 10 when it's left out. Nothing here touches Bifrost's real state.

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

// The priority and nice value ps gives this process.
private func priorityAndNice() -> String {
    let ps = Process()
    ps.executableURL = URL(filePath: "/bin/ps")
    ps.arguments = ["-o", "pri=,nice=", "-p", String(getpid())]
    let output = Pipe()
    ps.standardOutput = output
    guard (try? ps.run()) != nil else { return "" }
    ps.waitUntilExit()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

@MainActor
@Suite(
    "Build timing", .serialized, .timeLimit(.minutes(30)), .tags(.realProcess, .timing),
    .enabled(if: environment("BUILD_TIMING_MODULE") != nil, "Only for the build timing runs"))
struct BuildTimingTests {
    @Test func editBuildReload() async throws {
        let host = try RealModuleHost.require()
        let module = URL(filePath: try #require(environment("BUILD_TIMING_MODULE")))
        let pnpm = try #require(environment("BUILD_TIMING_PNPM"))
        let work = URL(
            filePath: try #require(environment("BUILD_TIMING_WORK")), directoryHint: .isDirectory)
        let results = try #require(environment("BUILD_TIMING_RESULTS"))
        let edits = Int(environment("BUILD_TIMING_EDITS") ?? "10") ?? 10
        let bound = Int(environment("BUILD_TIMING_BOUND") ?? "20") ?? 20
        let tail = Int(environment("BUILD_TIMING_TAIL") ?? "20") ?? 20
        let source = module.appending(path: "src/module.tsx")
        let dist = module.appending(path: "dist", directoryHint: .isDirectory)
        let record = dist.appending(path: PublicationRecord.fileName).path(percentEncoded: false)
        let original = try String(contentsOf: source, encoding: .utf8)
        try #require(original.contains(#"label="Note""#))
        defer { try? Data(original.utf8).write(to: source) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let buildLog = work.appending(path: "build.log")
        try Data().write(to: buildLog)
        #expect(try await build(pnpm: pnpm, in: module, log: buildLog) == 0)

        let log = Recorder<String>()
        let logged = Recorder<(String, Double)>()
        let clock = ContinuousClock()
        let links = LinkCalls()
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
        defer { hub.stopAll() }
        hub.setDeveloperMode(true)

        let load = Task { await hub.load(folder: dist) }
        #expect(await waitUntil(within: .seconds(30)) { core.desk.current != nil })
        if let item = core.desk.current { core.desk.answer(true, item: item.id) }
        #expect(await load.value == nil)
        let manifest = try JSONSerialization.jsonObject(
            with: Data(contentsOf: dist.appending(path: "bifrost-module.json")))
        let id = try #require((manifest as? [String: Any])?["id"] as? String)
        try #require(hub.entry(id) != nil)
        hub.setSampleData(true, for: id)
        let panel = PanelID.module(id: id, panel: "main")
        hub.panelOpened(panel)
        hub.panelShown(panel, true)
        let shows: (String) -> Bool = { label in
            guard let root = hub.sessions[id]?.mirror.root else { return false }
            return find(root, label: label)
        }
        #expect(await waitUntil(within: .seconds(30), every: .milliseconds(1)) { shows("Note") })
        let reloadLine = "\(id): Reloaded after its files changed."
        let priority = priorityAndNice()

        var rows: [[String: Double]] = []
        for edit in 1...edits {
            try await Task.sleep(for: .milliseconds(1500))
            let label = "Note \(edit)"
            let loadAtSave = loadAverage()
            let saved = epochMilliseconds()
            let text = original.replacing(#"label="Note""#, with: #"label="\#(label)""#)
            try Data(text.utf8).write(to: source)
            let status = try await build(pnpm: pnpm, in: module, log: buildLog)
            let built = epochMilliseconds()
            var row: [String: Double] = [
                "edit": Double(edit), "saved": saved, "built": built, "status": Double(status),
                "load": loadAtSave,
            ]
            if let published = changeTime(record) { row["published"] = published }
            if await waitQuietly(within: .seconds(bound), { shows(label) }) {
                row["visible"] = epochMilliseconds()
            } else if await waitQuietly(within: .seconds(tail), { shows(label) }) {
                row["late"] = epochMilliseconds()
            }
            rows.append(row)
        }
        // Long enough for a late report, and a second reload of the last edit, to show.
        try await Task.sleep(for: .seconds(tail))
        let end = epochMilliseconds()

        // Each edit's reloads and record reports, from its save to the next edit's save.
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
        let output: [String: Any] = [
            "rows": rows, "bound": bound, "tail": tail, "priorityAndNice": priority,
            "log": log.values, "logTimes": logged.values.map { [$0.0, $0.1] as [Any] },
            "reports": watcher.reports.map { [$0.name, $0.at] as [Any] },
        ]
        try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(filePath: results))

        for row in rows {
            let edit = Int(row["edit"] ?? 0)
            #expect(row["status"] == 0, "edit \(edit)'s build failed")
            #expect(row["visible"] != nil, "edit \(edit) didn't show within \(bound) s")
            #expect(row["reloads"] == 1, "edit \(edit) reloaded \(row["reloads"] ?? 0) times")
        }
    }
}
