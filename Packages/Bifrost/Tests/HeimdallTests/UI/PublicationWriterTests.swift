import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The real SDK writer and the real hub together, beside PublicationStopTests' model of the writer.
// modules/framework/test/publish-stop.ts runs the framework's own publish in Node: with --stop it
// kills itself just after a step, as a crash would, leaving its lock, marker and staged files, and
// with --pause it says each step and waits to be told to go on. publish.ts needs nothing but Node,
// so this runs before the module workspace is installed. The fake watcher can't see what the
// writer did, so after each stop or step every name the hub watches is reported as changed, and
// the reader decides from what the folder holds.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")

// The stops the real writer takes, by its own step names, from a folder it published or from one an
// older SDK wrote with no record, where the writer's publication is the folder's first.
struct WriterRow: Sendable, CustomTestStringConvertible {
    let change: PublishedChange
    let sampleMode: Bool
    // A step of a publication, or nil for one that pauses after every step.
    let stop: PublishStep?
    let fromLegacy: Bool

    var testDescription: String {
        let from = fromLegacy ? "from a legacy folder, " : ""
        let mode = sampleMode ? "sample mode" : "live"
        return "\(from)\(change.rawValue), \(mode), \(stop?.name ?? "every step")"
    }

    var target: PublicationOutcome {
        let reloads =
            switch change {
            case .everything, .notCode: 1
            case .sampleOnly: sampleMode ? 1 : 0
            case .nothing: 0
            }
        return PublicationOutcome(reloads: reloads, mixed: 0, refused: 0)
    }
}

// Each change publishes only the files it changes, so a stop at a step it hasn't got is left out.
let writerRows: [WriterRow] = [PublishedChange.everything, .notCode, .sampleOnly].flatMap {
    change in
    let changed = RecordPublish.files.filter {
        publishedA.bytes(of: $0) != change.build.bytes(of: $0)
    }
    let stops: [PublishStep?] =
        [PublishStep.marked, .staged, .code, .sample, .manifest, .committed].filter {
            $0.file.map(changed.contains) ?? true
        } + [nil]
    return [false, true].flatMap { fromLegacy in
        [false, true].flatMap { sampleMode in
            stops.map {
                WriterRow(change: change, sampleMode: sampleMode, stop: $0, fromLegacy: fromLegacy)
            }
        }
    }
}

// The stops of each change, written out by hand, as the rows work them out from the files. nil is a
// publication with no stop.
let stopsByHand: [PublishedChange: [PublishStep?]] = [
    .everything: [nil, .marked, .staged, .code, .sample, .manifest, .committed],
    .notCode: [nil, .marked, .staged, .sample, .manifest, .committed],
    .sampleOnly: [nil, .marked, .staged, .sample, .committed],
]

// The rows of one of the four tests that share them out.
private func writerRows(fromLegacy: Bool, sampleMode: Bool) -> [WriterRow] {
    writerRows.filter { $0.fromLegacy == fromLegacy && $0.sampleMode == sampleMode }
}

// The lines a process writes, as they come.
private final class Lines: Sendable {
    private let state = Mutex<(partial: Data, lines: [String], ended: Bool)>((Data(), [], false))

    // No data is the end of the pipe, once every line before it has been taken.
    func take(_ data: Data) {
        state.withLock { state in
            if data.isEmpty { state.ended = true }
            state.partial.append(data)
            while let end = state.partial.firstIndex(of: 0x0A) {
                let line = state.partial[state.partial.startIndex..<end]
                state.lines.append(String(decoding: line, as: UTF8.self))
                state.partial.removeSubrange(state.partial.startIndex...end)
            }
        }
    }

    var values: [String] { state.withLock { $0.lines } }
    var ended: Bool { state.withLock { $0.ended } }
}

// publish-stop.ts publishing one build into a folder, in a process of its own.
@MainActor
final class RealWriter {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lines = Lines()

    // The repo's root, from this file's place in it.
    static let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let script = root.appending(path: "modules/framework/test/publish-stop.ts")

    // Node from the PATH, as the module workspace's tests and check.sh run it.
    nonisolated static var node: String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return path.split(separator: ":").map { "\($0)/node" }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    init(node: String, into folder: URL, build: PublishedBuild, scratch: URL, flags: [String])
        throws
    {
        let inputs = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        var paths: [String] = []
        for name in [ModuleFolder.codeName, ModuleFolder.manifestName, SampleData.fileName] {
            let file = inputs.appending(path: name)
            try build.bytes(of: name)?.write(to: file)
            paths.append(file.path(percentEncoded: false))
        }
        process.executableURL = URL(filePath: node)
        process.arguments =
            [Self.script.path(percentEncoded: false), folder.path(percentEncoded: false)] + paths
            + flags
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let lines = lines
        output.fileHandleForReading.readabilityHandler = { handle in
            lines.take(handle.availableData)
        }
        try process.run()
    }

    // Waits for the line after the ones seen so far, or nil once the writer has ended without
    // one.
    func line(after seen: Int) async -> String? {
        _ = await waitUntil {
            lines.values.count > seen || !process.isRunning
        }
        // A line written just before the end can still be on its way.
        if lines.values.count <= seen { try? await Task.sleep(for: .milliseconds(100)) }
        let values = lines.values
        return values.count > seen ? values[seen] : nil
    }

    func go() {
        input.fileHandleForWriting.write(Data("go\n".utf8))
    }

    // How the writer ended: its status, and whether a signal ended it. It waits for the end of the
    // pipe too, as the last line can still be on its way when the process has gone.
    func ended() async -> (status: Int32, signalled: Bool) {
        _ = await waitUntil { !process.isRunning && lines.ended }
        output.fileHandleForReading.readabilityHandler = nil
        return (process.terminationStatus, process.terminationReason == .uncaughtSignal)
    }

    var said: [String] { lines.values }
}

// Each of the 72 cases starts Node and a module host. All together they'd start well over a
// hundred processes at once, and the other real-process tests would wait behind them, one of
// them past its wait limit on a loaded Mac. So four tests share the cases and each runs its own one
// after another. A case's time limit only starts as the case does, while a case that waited its
// turn inside its own body would spend the limit waiting.
// CI always has Node, as check.sh runs it, so there the suite runs and fails loudly without it,
// while a Mac with no Node on its PATH skips it and says why.
@MainActor
@Suite(
    "Module hub, the real writer", .testTimeLimit, .waitsForCleanup, .tags(.realProcess),
    .enabled(
        if: RealWriter.node != nil || ProcessInfo.processInfo.environment["CI"] != nil,
        "Node isn't on the PATH, and the real writer runs in it."))
struct PublicationWriterTests {
    init() throws { try TestSandbox.require() }

    @Test(.serialized, arguments: writerRows(fromLegacy: false, sampleMode: false))
    func theRealWriterStoppedAndRecoveredLive(_ row: WriterRow) async throws {
        try await stopAndRecover(row)
    }

    @Test(.serialized, arguments: writerRows(fromLegacy: false, sampleMode: true))
    func theRealWriterStoppedAndRecoveredInSampleMode(_ row: WriterRow) async throws {
        try await stopAndRecover(row)
    }

    @Test(.serialized, arguments: writerRows(fromLegacy: true, sampleMode: false))
    func theRealWriterStoppedAndRecoveredFromLegacyLive(_ row: WriterRow) async throws {
        try await stopAndRecover(row)
    }

    @Test(.serialized, arguments: writerRows(fromLegacy: true, sampleMode: true))
    func theRealWriterStoppedAndRecoveredFromLegacyInSampleMode(_ row: WriterRow) async throws {
        try await stopAndRecover(row)
    }

    // The four tests take every row between them, and each of them once.
    @Test func noRowIsLeftOut() {
        var rows: [WriterRow] = []
        var wanted: [WriterRow] = []
        for fromLegacy in [false, true] {
            for sampleMode in [false, true] {
                rows += writerRows(fromLegacy: fromLegacy, sampleMode: sampleMode)
                for (change, stops) in stopsByHand {
                    wanted += stops.map {
                        WriterRow(
                            change: change, sampleMode: sampleMode, stop: $0,
                            fromLegacy: fromLegacy)
                    }
                }
            }
        }
        expectEqual(
            rows.map(\.testDescription).sorted(), wanted.map(\.testDescription).sorted())
    }

    private func stopAndRecover(_ row: WriterRow) async throws {
        guard let node = RealWriter.node else {
            Issue.record("Node isn't on the PATH, and the real writer runs in it.")
            return
        }
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: publishedUsageEachRun, watcher: watcher)
        defer { rig.remove() }
        let folder = URL(filePath: rig.folder.appending("dist"), directoryHint: .isDirectory)
        let scratch = URL(filePath: rig.folder.appending("inputs"), directoryHint: .isDirectory)
        let write = { (build: PublishedBuild, flags: [String]) in
            try RealWriter(node: node, into: folder, build: build, scratch: scratch, flags: flags)
        }
        let report = {
            for name in HubRig.publishedNames { watcher.change(name, in: folder) }
        }

        if row.fromLegacy {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for name in RecordPublish.files {
                try publishedA.bytes(of: name)?.write(to: folder.appending(path: name))
            }
        } else {
            let first = try write(publishedA, [])
            #expect(await first.ended() == (0, false))
            expectEqual(first.said, ["published module.js sample-data.json bifrost-module.json"])
        }
        #expect(try await rig.loadAllowing(folder) == nil)
        expectEqual(rig.hub.dev.publication(of: "ideas"), (row.fromLegacy ? .legacy : .complete))
        if row.sampleMode { rig.hub.dev.setSampleData(true, for: "ideas") }
        rig.hub.panelOpened(mainPanel)
        let newBuild = row.change.build
        let watch = PublicationWatch(
            rig: rig, builds: [publishedA, newBuild], sampleMode: row.sampleMode)
        await watch.settle()

        if let stop = row.stop {
            let killed = try write(newBuild, ["--stop", stop.name])
            #expect(await killed.ended() == (9, true))
            expectEqual(killed.said, ["stopped \(stop.name)"])
            report()
            await watch.settle()
            #expect(await watch.restart(), "a start at the stop runs")
            let recovery = try write(newBuild, [])
            #expect(await recovery.ended() == (0, false))
        } else {
            let paused = try write(newBuild, ["--pause"])
            var seen = 0
            while let line = await paused.line(after: seen), !line.hasPrefix("published") {
                seen += 1
                report()
                await watch.settle()
                paused.go()
            }
            #expect(await paused.ended() == (0, false))
        }
        report()
        await watch.settle()

        let writer = RecordPublish(folder: folder, watcher: watcher)
        #expect(writer.holds(newBuild))
        expectEqual(watch.outcome, row.target, "\(watch.outcome)")
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(newBuild.code))
    }
}

extension HubRig {
    // The names the hub watches in a dev module's folder.
    static let publishedNames = [
        ModuleFolder.codeName, SampleData.fileName, ModuleFolder.manifestName,
        PublicationRecord.fileName,
    ]
}
