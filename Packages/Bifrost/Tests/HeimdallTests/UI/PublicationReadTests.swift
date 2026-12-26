import BifrostFoundation
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import Heimdall

// One read of a dev module's folder while the real SDK writer (publish-stop.ts, as
// PublicationWriterTests runs it) publishes into it. The read pauses once it has looked at the
// record and the marker and read the manifest, the writer runs, and then the read goes on to
// module.js and sample-data.json. Whatever the writer did meanwhile, the read has to give the build
// that was there, the new build, or nothing at all, which a publication part way gives and which
// leaves the hub on the build it last took. It never gives files from two builds, and never a
// refusal of a mix of them.
//
// A legacy folder is the case that needs it: a first publication into a folder with no record has
// nothing for the read to hold the files against, so only the marker and the record coming in tell
// the read the files have changed under it.

// A read that waits, after the manifest, for the writer to run, and its writer: one that finishes,
// or one killed just after a step, as a crash would leave it.
struct PausedReadRow: Sendable, CustomTestStringConvertible {
    let change: PublishedChange
    let fromLegacy: Bool
    let stop: PublishStep?

    var testDescription: String {
        let from = fromLegacy ? "from a legacy folder" : "over a recorded build"
        return "\(from), \(change.rawValue), \(stop.map { "stopped after \($0.name)" } ?? "whole")"
    }
}

// The steps of a publication of the change, as the writer names them, apart from cleaned, which
// comes after the record.
private func stops(for change: PublishedChange) -> [PublishStep] {
    let changed = RecordPublish.files.filter {
        publishedA.bytes(of: $0) != change.build.bytes(of: $0)
    }
    return [PublishStep.marked, .staged, .code, .sample, .manifest, .committed].filter {
        $0.file.map(changed.contains) ?? true
    }
}

private let changes: [PublishedChange] = [.everything, .notCode, .sampleOnly]

let pausedReadRows: [PausedReadRow] = changes.flatMap { change in
    [true, false].flatMap { fromLegacy in
        ([nil] + stops(for: change)).map {
            PausedReadRow(change: change, fromLegacy: fromLegacy, stop: $0)
        }
    }
}

// A first publication into a legacy folder that was killed just after a step, and the one that
// recovers it.
struct RecoveryRow: Sendable, CustomTestStringConvertible {
    let change: PublishedChange
    let stop: PublishStep

    var testDescription: String { "\(change.rawValue), stopped after \(stop.name)" }
}

let recoveryRows: [RecoveryRow] = changes.flatMap { change in
    stops(for: change).map { RecoveryRow(change: change, stop: $0) }
}

// Where each file a read gave came from, for a message.
private func origin(_ bytes: Data?, _ name: String, _ builds: [PublishedBuild]) -> String {
    let index = builds.firstIndex { $0.bytes(of: name) == bytes }
    return "\(name) from \(index.map { "build \($0 + 1)" } ?? "neither build")"
}

// Nil when the read gave one of the builds whole, or nothing at all as a publication part way,
// and otherwise what it gave.
private func problem(with look: DevFolder.Look, _ builds: [PublishedBuild]) -> String? {
    switch look.build {
    case nil:
        return look.state == .incomplete ? nil : "no build, read as \(look.state)"
    case .failure(let refusal)?:
        return "refused with \(refusal), read as \(look.state)"
    case .success(let build)?:
        let read: [String: Data?] = [
            ModuleFolder.codeName: build.files.code,
            ModuleFolder.manifestName: build.files.manifestBytes,
            SampleData.fileName: (try? build.sample.get()) ?? nil,
        ]
        let whole = builds.contains { each in
            read.allSatisfy { each.bytes(of: $0.key) == $0.value }
        }
        if whole { return nil }
        let parts = RecordPublish.files.map { origin(read[$0] ?? nil, $0, builds) }
        return "a mix, read as \(look.state): \(parts.joined(separator: ", "))"
    }
}

// The bytes of the folder's file, nil when there's none.
private func bytes(_ name: String, in folder: URL) -> Data? {
    FileManager.default.contents(atPath: folder.appending(path: name).path(percentEncoded: false))
}

// One read of the folder that stops after the manifest while change runs, and then reads the rest.
@MainActor
private func readPaused(
    _ folder: URL, while change: () async throws -> Void
) async throws -> DevFolder.Look {
    let gate = TestGate()
    let path = ModuleFolder.path(of: folder)
    let descriptor = try ModuleFolder.openFolder(path)
    let reading = Task {
        await BlockingExecutor.run {
            DevFolder.look(
                in: descriptor, path: path, limits: .standard, inventory: nil, install: .standard,
                afterManifest: { gate.passBlocking() })
        }
    }
    var failure: (any Error)?
    if await gate.waitUntilHolding(1) {
        do { try await change() } catch { failure = error }
    }
    gate.openAll()
    let look = await reading.value
    close(descriptor)
    if let failure { throw failure }
    return look
}

// Each of these starts Node at least twice, so the four tests each run their cases one after
// another, and no more than four run at a time (PublicationWriterTests).
@MainActor
@Suite(
    "A dev folder read while the real writer publishes", .testTimeLimit, .tags(.realProcess),
    .enabled(
        if: RealWriter.node != nil || ProcessInfo.processInfo.environment["CI"] != nil,
        "Node isn't on the PATH, and the real writer runs in it."))
struct PublicationReadTests {
    init() throws { try TestSandbox.require() }

    @Test(.serialized, arguments: pausedReadRows.filter { !$0.fromLegacy })
    func aReadPausedAfterTheManifestNeverMixesTwoBuilds(_ row: PausedReadRow) async throws {
        try await readWhileWriting(row)
    }

    @Test(.serialized, arguments: pausedReadRows.filter(\.fromLegacy))
    func aPausedReadOfALegacyFolderNeverMixesTwoBuilds(_ row: PausedReadRow) async throws {
        try await readWhileWriting(row)
    }

    // Each change has a read at each of its stops, from both kinds of folder.
    @Test func noPausedReadIsLeftOut() {
        var wanted: [PausedReadRow] = []
        for fromLegacy in [false, true] {
            for (change, stops) in stopsByHand {
                wanted += stops.map {
                    PausedReadRow(change: change, fromLegacy: fromLegacy, stop: $0)
                }
            }
        }
        expectEqual(
            pausedReadRows.map(\.testDescription).sorted(),
            wanted.map(\.testDescription).sorted())
    }

    private func readWhileWriting(_ row: PausedReadRow) async throws {
        let node = try #require(RealWriter.node, "Node isn't on the PATH.")
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = URL(filePath: parent.appending("dist"), directoryHint: .isDirectory)
        let scratch = URL(filePath: parent.appending("inputs"), directoryHint: .isDirectory)
        if row.fromLegacy {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for name in RecordPublish.files {
                try publishedA.bytes(of: name)?.write(to: folder.appending(path: name))
            }
        } else {
            let first = try RealWriter(
                node: node, into: folder, build: publishedA, scratch: scratch, flags: [])
            #expect(await first.ended() == (0, false))
        }
        let builds = [publishedA, row.change.build]

        let look = try await readPaused(folder) {
            let flags = row.stop.map { ["--stop", $0.name] } ?? []
            let writer = try RealWriter(
                node: node, into: folder, build: row.change.build, scratch: scratch,
                flags: flags)
            #expect(await writer.ended() == (row.stop == nil ? (0, false) : (9, true)))
        }
        let found = problem(with: look, builds)
        #expect(found == nil, "\(found ?? "")")
    }

    // A first publication killed part way leaves the marker with a part of the new build, and the
    // next one recovers it. A read across each of the recovery's steps, from before it to after
    // it, gives either build whole or nothing, and the folder ends holding the new build whole.
    @Test(.serialized, arguments: recoveryRows)
    func aReadAcrossEachStepOfARecoveryNeverMixesTwoBuilds(_ row: RecoveryRow) async throws {
        let node = try #require(RealWriter.node, "Node isn't on the PATH.")
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = URL(filePath: parent.appending("dist"), directoryHint: .isDirectory)
        let scratch = URL(filePath: parent.appending("inputs"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in RecordPublish.files {
            try publishedA.bytes(of: name)?.write(to: folder.appending(path: name))
        }
        let newBuild = row.change.build
        let builds = [publishedA, newBuild]
        let killed = try RealWriter(
            node: node, into: folder, build: newBuild, scratch: scratch,
            flags: ["--stop", row.stop.name])
        #expect(await killed.ended() == (9, true))

        let recovery = try RealWriter(
            node: node, into: folder, build: newBuild, scratch: scratch, flags: ["--pause"])
        var seen = 0
        var steps: [String] = []
        while let line = await recovery.line(after: seen), !line.hasPrefix("published") {
            seen += 1
            steps.append(line)
            let look = try await readPaused(folder) {
                recovery.go()
                _ = await recovery.line(after: seen)
            }
            let found = problem(with: look, builds)
            #expect(found == nil, "across the step after \(line): \(found ?? "")")
        }
        #expect(await recovery.ended() == (0, false))
        #expect(steps.first == "locked" && steps.last == "cleaned", "\(steps)")
        let last = DevFolder.look(
            folder, limits: .standard, inventory: nil, install: .standard)
        let snapshot = try last.get()
        expectEqual(snapshot.state, .complete)
        #expect(problem(with: snapshot, [newBuild]) == nil)
        #expect(bytes(PublicationRecord.markerName, in: folder) == nil)
    }

    // The read's second look checks two names at two moments, so a writer that commits its record
    // and cleans up between them must still never give a mix. The read stops after the manifest
    // while the writer goes up to its last file, then stops again between the second look's two
    // checks while the writer commits and takes its marker away.
    @Test(.serialized, arguments: changes)
    func aWriterThatFinishesDuringTheSecondLookGivesNoMix(_ change: PublishedChange) async throws {
        let node = try #require(RealWriter.node, "Node isn't on the PATH.")
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = URL(filePath: parent.appending("dist"), directoryHint: .isDirectory)
        let scratch = URL(filePath: parent.appending("inputs"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in RecordPublish.files {
            try publishedA.bytes(of: name)?.write(to: folder.appending(path: name))
        }
        let writer = try RealWriter(
            node: node, into: folder, build: change.build, scratch: scratch, flags: ["--pause"])
        var seen = 0
        await expectEqual(writer.line(after: seen), "locked")
        seen += 1
        // Lets the writer go on until it has said the step.
        let until = { (last: String) async throws in
            var line = ""
            while line != last {
                writer.go()
                line = try #require(await writer.line(after: seen) as String?)
                seen += 1
            }
        }
        let lastFile = try #require(stops(for: change).dropLast().last?.name)

        let afterManifest = TestGate()
        let betweenLooks = TestGate()
        defer {
            afterManifest.openAll()
            betweenLooks.openAll()
        }
        let path = ModuleFolder.path(of: folder)
        let descriptor = try ModuleFolder.openFolder(path)
        let reading = Task {
            await BlockingExecutor.run {
                DevFolder.look(
                    in: descriptor, path: path, limits: .standard, inventory: nil,
                    install: .standard, afterManifest: { afterManifest.passBlocking() },
                    betweenLooks: { betweenLooks.passBlocking() })
            }
        }
        var failure: (any Error)?
        do {
            #expect(await afterManifest.waitUntilHolding(1))
            try await until(lastFile)
            afterManifest.openAll()
            #expect(await betweenLooks.waitUntilHolding(1))
            try await until("cleaned")
        } catch {
            failure = error
        }
        afterManifest.openAll()
        betweenLooks.openAll()
        let look = await reading.value
        close(descriptor)
        writer.go()
        #expect(await writer.ended() == (0, false))
        if let failure { throw failure }
        let found = problem(with: look, [publishedA, change.build])
        #expect(found == nil, "\(found ?? "")")
    }
}
