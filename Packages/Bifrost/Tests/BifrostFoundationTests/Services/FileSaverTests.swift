import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostFoundation

// The open of a store file and its first save. The store tests of each module cover the rest.

// A stored value whose decode throws NoJSONForm for the key "bad", and a type error for the key
// "wrong".
private struct Probe: Codable, Sendable, Equatable {
    var number = 0

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicKey.self)
        if container.contains(DynamicKey(stringValue: "bad")) { throw NoJSONForm() }
        number = try container.decode(Int.self, forKey: DynamicKey(stringValue: "number"))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: DynamicKey.self)
        try container.encode(number, forKey: DynamicKey(stringValue: "number"))
    }
}

@Suite("the open of a store file", .testTimeLimit)
struct FileSaverTests {
    // NoJSONForm is the one sign of a value with no JSON form: the file counts as a file that
    // does not parse, whatever error the JSON decoder gives. The first save keeps a copy.
    @Test func aDecodeThatThrowsNoJSONFormKeepsACopyBeforeTheFirstSave() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let dir = folder.url
        let file = dir.appending(path: "probe.json")
        let stored = #"{"bad":true,"number":1}"#
        try Data(stored.utf8).write(to: file)
        let log = Recorder<StoreEvent>()
        let opened = await FileSaver.open(file, default: Probe(), what: "the probe", log: log)
        expectEqual(opened.value, Probe())
        await expectEqual(opened.saver?.save(Probe()), .saved)
        let copy = dir.appending(path: "probe.json.unreadable")
        try expectEqual(String(contentsOf: copy, encoding: .utf8), stored)
        expectEqual(log.values, [.keptUnreadableCopy(file: path(file), copy: path(copy))])
    }

    // A value that the type refuses is JSON: the default value, and the save keeps no copy.
    @Test func aValueThatTheTypeRefusesGivesTheDefaultAndNoCopy() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let dir = folder.url
        let file = dir.appending(path: "probe.json")
        try Data(#"{"number":"one"}"#.utf8).write(to: file)
        let log = Recorder<StoreEvent>()
        let opened = await FileSaver.open(file, default: Probe(), what: "the probe", log: log)
        expectEqual(opened.value, Probe())
        await expectEqual(opened.saver?.save(Probe()), .saved)
        try expectEqual(names(dir), ["probe.json"])
        #expect(log.values.isEmpty)
    }

    // Each save tries a copy that failed again, and writes nothing over the file until there is
    // one. Only the first failure goes to the log.
    @Test func aFailedCopyIsTriedAgainAtTheNextSave() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (file, copy) = try blockedCopy(folder.url)
        let log = Recorder<StoreEvent>()
        let opened = await FileSaver.open(file, default: Probe(), what: "the probe", log: log)
        let saver = try #require(opened.saver)
        for _ in 0..<2 {
            await expectEqual(saver.save(Probe()), .skipped)
            try expectEqual(String(contentsOf: file, encoding: .utf8), unparsed)
        }
        let error = FileError.system(.copy(to: path(copy)), path: path(file), code: EISDIR)
        let failed = StoreEvent.copyFailed(
            file: path(file), copy: path(copy), what: "the probe", error: error)
        expectEqual(log.values, [failed])
        try FileManager.default.removeItem(at: copy)
        await expectEqual(saver.save(Probe()), .saved)
        try expectEqual(String(contentsOf: copy, encoding: .utf8), unparsed)
        try expectEqual(readSaved(file), ["number": 0])
        expectEqual(log.values, [failed, .keptUnreadableCopy(file: path(file), copy: path(copy))])
    }
}

private let unparsed = #"{"number":1"#

// A file that does not parse, with a folder in the place of its copy, which makes the copy fail.
private func blockedCopy(_ folder: URL) throws -> (file: URL, copy: URL) {
    let file = folder.appending(path: "probe.json")
    let copy = folder.appending(path: "probe.json.unreadable")
    try Data(unparsed.utf8).write(to: file)
    try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
    return (file, copy)
}

// What a log heard that went well.
private final class WorkLog: StoreLog {
    let work = Recorder<StoreWork>()

    func record(_ event: StoreEvent) {}
    func worked(_ work: StoreWork) { self.work.record(work) }
}

// The one save task of a store file: the generation of each save and the result of its write.
@MainActor
@Suite("the save queue of a store file", .testTimeLimit)
struct SaveQueueTests {
    // Each save gets the next generation, and saved(_:) gives the result of the first write whose
    // generation is at least that generation. The value of the open counts as saved.
    @Test func savedGivesTheResultOfTheWriteOfEachGeneration() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "probe.json")
        let opened = await FileSaver.open(file, default: Probe(), what: "the probe")
        let queue = SaveQueue<Probe>(try #require(opened.saver))
        expectEqual(queue.generation, 0)
        #expect(await queue.saved(0))
        var probe = Probe()
        probe.number = 1
        queue.save(probe)
        probe.number = 2
        queue.save(probe)
        expectEqual(queue.generation, 2)
        #expect(await queue.saved(1))
        #expect(await queue.saved(2))
        #expect(!queue.lastWriteFailed)
        try expectEqual(readSaved(file), ["number": 2])
    }

    // The log hears of the first save of a run, as the last run can have ended while it failed, and
    // of the first one after a failure, but not of each one.
    @Test func theLogHearsOfTheFirstSaveThatWorks() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "probe.json")
        let fails = Mutex(false)
        let steps = WriteSteps(
            sync: { handle in
                if fails.withLock({ $0 }) { throw POSIXError(.ENOSPC) }
                try WriteSteps.system.sync(handle)
            }, rename: WriteSteps.system.rename)
        let log = WorkLog()
        let opened = await FileSaver.open(
            file, default: Probe(), what: "the probe", steps: steps, log: log)
        expectEqual(log.work.values, [.read(file: path(file))])
        let queue = SaveQueue<Probe>(try #require(opened.saver))
        let saved = StoreWork.saved(what: "the probe")
        for (failing, count) in [(false, 1), (false, 1), (true, 1), (false, 2)] {
            fails.withLock { $0 = failing }
            await queue.save(Probe()).value
            expectEqual(log.work.values.count { $0 == saved }, count)
        }
    }

    // A file that makes no sense isn't one that could be read.
    @Test func theLogDoesNotHearThatABrokenFileWasRead() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "probe.json")
        try Data("{".utf8).write(to: file)
        let log = WorkLog()
        _ = await FileSaver.open(file, default: Probe(), what: "the probe", log: log)
        #expect(log.work.values.isEmpty)
    }

    // A failed write gives false, logs one line, and stays the last failure until the next save.
    @Test func aFailedWriteGivesFalse() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "probe.json")
        let failing = WriteSteps(
            sync: { _ in throw POSIXError(.EIO) }, rename: WriteSteps.system.rename)
        let log = Recorder<StoreEvent>()
        let opened = await FileSaver.open(
            file, default: Probe(), what: "the probe", steps: failing, log: log)
        let queue = SaveQueue<Probe>(try #require(opened.saver))
        queue.save(Probe())
        #expect(await !queue.saved(queue.generation))
        #expect(queue.lastWriteFailed)
        expectEqual(log.values.count, 1)
        #expect(!FileManager.default.fileExists(atPath: path(file)))
    }

    // A queue with retries tries a write that failed again after 5 seconds, then 30, then every
    // minute, with the same generation and one line in the log, and stops once it's saved.
    @Test func aFailedWriteIsTriedAgainUntilItSaves() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "probe.json")
        let fails = Mutex(true)
        let (clock, log) = (ManualClock(), Recorder<StoreEvent>())
        let steps = WriteSteps(
            sync: { handle in
                if fails.withLock({ $0 }) { throw POSIXError(.ENOSPC) }
                try WriteSteps.system.sync(handle)
            }, rename: WriteSteps.system.rename)
        let opened = await FileSaver.open(
            file, default: Probe(), what: "the probe", steps: steps, log: log)
        var ends: [String] = []
        let queue = SaveQueue<Probe>(try #require(opened.saver), retries: clock) {
            ends.append("\($0) \($1)")
        }
        var probe = Probe()
        probe.number = 3
        queue.save(probe)
        for (tries, wait) in [5, 30, 60, 60].enumerated() {
            #expect(await waitUntil { ends.count == tries + 1 })
            await clock.waitForSleepers(1)
            expectEqual(clock.nextDeadline, clock.now.advanced(by: .seconds(wait)))
            clock.advance(by: .seconds(wait))
        }
        #expect(await waitUntil { ends.count == 5 })
        #expect(queue.lastWriteFailed && log.values.count == 1)
        #expect(await queue.retryNow() == nil)
        fails.withLock { $0 = false }
        await expectEqual(queue.retryNow(), 1)
        expectEqual(ends, Array(repeating: "1 false", count: 6) + ["1 true"])
        try expectEqual(readSaved(file), ["number": 3])
        await clock.waitUntilNoSleepers()
        #expect(await queue.retryNow() == 1 && ends.count == 7)
    }

    // A queue with retries tries the copy before the first save again too, and saves once there is
    // one.
    @Test func aFailedCopyIsTriedAgainUntilItSaves() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (file, copy) = try blockedCopy(folder.url)
        let (clock, log) = (ManualClock(), Recorder<StoreEvent>())
        let opened = await FileSaver.open(file, default: Probe(), what: "the probe", log: log)
        let queue = SaveQueue<Probe>(try #require(opened.saver), retries: clock, ended: nil)
        var probe = Probe()
        probe.number = 3
        queue.save(probe)
        #expect(await !queue.saved(1))
        #expect(await queue.retryNow() == nil)
        try expectEqual(String(contentsOf: file, encoding: .utf8), unparsed)
        expectEqual(log.values.count, 1)
        try FileManager.default.removeItem(at: copy)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(60))
        #expect(await waitUntil { !queue.lastWriteFailed })
        try expectEqual(String(contentsOf: copy, encoding: .utf8), unparsed)
        try expectEqual(readSaved(file), ["number": 3])
        await clock.waitUntilNoSleepers()
    }

    // A new save takes the place of the retry that waits, so an older value never lands after it.
    @Test func aNewSaveTakesThePlaceOfTheRetry() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "probe.json")
        let fails = Mutex(true)
        let clock = ManualClock()
        let steps = WriteSteps(
            sync: { handle in
                if fails.withLock({ $0 }) { throw POSIXError(.ENOSPC) }
                try WriteSteps.system.sync(handle)
            }, rename: WriteSteps.system.rename)
        let opened = await FileSaver.open(
            file, default: Probe(), what: "the probe", steps: steps, log: Recorder<StoreEvent>())
        let queue = SaveQueue<Probe>(
            try #require(opened.saver), retries: clock, ended: nil)
        var probe = Probe()
        probe.number = 1
        queue.save(probe)
        await clock.waitForSleepers(1)
        fails.withLock { $0 = false }
        probe.number = 2
        queue.save(probe)
        #expect(await queue.saved(2))
        await clock.waitUntilNoSleepers()
        clock.advance(by: .seconds(120))
        await expectEqual(queue.retryNow(), 2)
        try expectEqual(readSaved(file), ["number": 2])
    }
}
