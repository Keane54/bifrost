import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// A module's own storage in <support>/Modules/data/<id>. Each test's support folder is its own
// temporary folder, and the storage's clock only moves when the test moves it.

// The steps of the safe write, with each file a write ends on recorded at its rename.
private func counting(_ renames: Recorder<String>) -> WriteSteps {
    let system = WriteSteps.system
    return WriteSteps(
        sync: system.sync,
        rename: { from, to in
            try system.rename(from, to)
            renames.record(to)
        })
}

private func folder(_ support: TemporaryFolder, id: String = "ideas") throws -> URL {
    try #require(ModuleStorage.folder(for: id, in: support.url))
}

private func storage(
    _ support: TemporaryFolder, id: String = "ideas", clock: ManualClock = ManualClock(),
    renames: Recorder<String> = .init(), log: Recorder<StoreEvent> = .init()
) throws -> ModuleStorage {
    ModuleStorage(
        folder: try folder(support, id: id), limits: .standard, clock: clock, log: log,
        steps: counting(renames))
}

private func storageFile(_ support: TemporaryFolder, id: String = "ideas") -> String {
    support.appending("Modules/data/\(id)/storage.json")
}

// The values the file holds.
private func storedValues(_ path: String) throws -> [String: WireValue]? {
    let file = try JSONDecoder().decode(WireValue.self, from: Data(contentsOf: URL(filePath: path)))
    guard case .object(let fields) = file, fields["version"] == .number(1),
        case .object(let values)? = fields["values"]
    else { return nil }
    return values
}

private func mode(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
}

private func refusal(_ result: Result<Void, CallRefusal>) -> CallRefusal? {
    if case .failure(let refusal) = result { refusal } else { nil }
}

// Sets ten keys ten times each and gives how many of the sets were refused. It runs on the
// storage's own actor, so the sets go in one after another in order, with no wait for a turn
// between them, which took over half a minute on a busy run.
private func burst(_ module: isolated ModuleStorage) async -> Int {
    var refused = 0
    for index in 0..<100 {
        if refusal(await module.set("k\(index % 10)", .number(Double(index)))) != nil {
            refused += 1
        }
    }
    return refused
}

@MainActor
@Suite("Module storage", .testTimeLimit)
struct ModuleStorageTests {
    @Test func setThenGetGivesTheValue() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let value = WireValue.object([
            "list": .array([.number(1.5), .string("two/three"), .bool(true), .null]),
            "name": .string("Ideas ✨"),
        ])
        let first = try storage(support)
        #expect(refusal(await first.set("board.state", value)) == nil)
        await expectEqual(first.get("board.state"), value)
        await first.flush()
        try expectEqual(storedValues(storageFile(support)), ["board.state": value])
        try await expectEqual(storage(support).get("board.state"), value)
    }

    @Test func nullRemovesTheKey() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let module = try storage(support)
        #expect(refusal(await module.set("a", .number(1))) == nil)
        #expect(refusal(await module.set("b", .number(2))) == nil)
        #expect(refusal(await module.set("a", .null)) == nil)
        await expectEqual(module.get("a"), .null)
        await expectEqual(module.get("b"), .number(2))
        await module.flush()
        try expectEqual(storedValues(storageFile(support)), ["b": .number(2)])
    }

    // A get reads the file but makes nothing, and neither does removing a key that isn't there:
    // the folder comes with the first write.
    @Test func aMissingKeyIsNull() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let module = try storage(support)
        await expectEqual(module.get("nothing"), .null)
        #expect(refusal(await module.set("nothing", .null)) == nil)
        await module.flush()
        #expect(!fileExists(support.appending("Modules/data")))
    }

    // The file is compact, so its bytes are the values the cap counted plus the fixed
    // {"values":...,"version":1} around them, however deeply the values nest. Pretty text would
    // indent each level, which made a full storage many times its cap on disk.
    @Test func theFileIsTheSizeTheCapCounts() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let module = try storage(support)
        var deep = WireValue.array((0..<50).map { .number(Double($0)) })
        for level in 0..<13 { deep = .array([.number(Double(level)), deep, .string("a/b")]) }
        #expect(refusal(await module.set("deep", deep)) == nil)
        // {"deep":<deep>,"pad":"<n x's>"} is 2 + 7 + deep + 1 + 8 + n bytes.
        let deepBytes = try JSONFile.encode(deep, form: .compact).count
        let n = 1_048_576 - 18 - deepBytes
        let pad = WireValue.string(String(repeating: "x", count: n))
        #expect(refusal(await module.set("pad", pad)) == nil)
        let over = WireValue.string(String(repeating: "x", count: n + 1))
        expectEqual(refusal(await module.set("pad", over)), .storageFull)
        await module.flush()
        let wrapper = #"{"values":,"version":1}"#.utf8.count
        let size = try FileManager.default.attributesOfItem(atPath: storageFile(support))[.size]
        expectEqual(size as? Int, 1_048_576 + wrapper)
    }

    // A crash in the middle of a write leaves its temporary file, and the next read clears it
    // without touching anything else in the folder.
    @Test func aWriteLeftByACrashIsCleared() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let path = try folder(support).path(percentEncoded: false)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let leftover = "\(path)/storage.json.\(UUID().uuidString.lowercased()).tmp"
        let kept = ["storage.json", "notes.tmp", "storage.json.unreadable"].map { "\(path)/\($0)" }
        let text = Data(#"{"values":{"a":1},"version":1}"#.utf8)
        for file in [leftover] + kept {
            #expect(FileManager.default.createFile(atPath: file, contents: text))
        }
        try await expectEqual(storage(support).get("a"), .number(1))
        #expect(!fileExists(leftover))
        #expect(kept.allSatisfy(fileExists))
    }

    // A storage.json that can't be read (here a folder) gives null, and a set is refused rather
    // than saved over a file Bifrost never read. The next call reads it again, so a file that's
    // back is what the module gets.
    @Test func aReadErrorRefusesSets() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        try FileManager.default.createDirectory(
            atPath: storageFile(support), withIntermediateDirectories: true)
        let log = Recorder<StoreEvent>()
        let module = try storage(support, log: log)
        await expectEqual(module.get("a"), .null)
        expectEqual(refusal(await module.set("a", .number(1))), .callFailed)
        let readFailed = log.values.contains {
            guard case .readFailed(_, let what, _) = $0 else { return false }
            return what == "the storage of ideas"
        }
        #expect(readFailed)
        let file = storageFile(support)
        try FileManager.default.removeItem(atPath: file)
        try Data(#"{"version":1,"values":{"a":2}}"#.utf8).write(to: URL(filePath: file))
        await expectEqual(module.get("a"), .number(2))
        #expect(refusal(await module.set("b", .number(3))) == nil)
        await module.flush()
        try expectEqual(storedValues(file), ["a": .number(2), "b": .number(3)])
    }

    // A write that fails, as with a full disk, is tried again by itself after 16 seconds, with no
    // other set to bring it on, until it works.
    @Test func aFailedWriteIsTriedAgain() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let clock = ManualClock()
        let fails = Recorder<Int>()
        let system = WriteSteps.system
        let steps = WriteSteps(
            sync: system.sync,
            rename: { from, to in
                if fails.values.count < 2 {
                    fails.record(1)
                    throw FileError.system(.save, path: to, code: ENOSPC)
                }
                try system.rename(from, to)
            })
        let module = ModuleStorage(
            folder: try folder(support), limits: .standard, clock: clock,
            log: Recorder<StoreEvent>(), steps: steps)
        #expect(refusal(await module.set("a", .number(1))) == nil)
        for wait in [1, 16, 16] {
            #expect(await clock.waitForSleepers(1))
            clock.advance(by: .seconds(wait))
        }
        let file = storageFile(support)
        #expect(await waitUntil { fileExists(file) })
        try expectEqual(storedValues(file), ["a": .number(1)])
        expectEqual(fails.values.count, 2)
    }

    // The cap is the values' compact JSON: {"a":"<n x's>"} is n + 8 bytes, so n = 1 MiB - 8
    // fills it exactly.
    @Test func aSetOverTheCapChangesNothing() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let module = try storage(support)
        let full = WireValue.string(String(repeating: "x", count: 1_048_568))
        #expect(refusal(await module.set("a", full)) == nil)
        expectEqual(refusal(await module.set("b", .number(1))), .storageFull)
        await expectEqual(module.get("b"), .null)
        let longer = WireValue.string(String(repeating: "x", count: 1_048_569))
        expectEqual(refusal(await module.set("a", longer)), .storageFull)
        await expectEqual(module.get("a"), full)
        #expect(refusal(await module.set("b", .null)) == nil)
        #expect(refusal(await module.set("a", .null)) == nil)
        #expect(refusal(await module.set("b", .number(1))) == nil)
        await module.flush()
        try expectEqual(storedValues(storageFile(support)), ["b": .number(1)])
    }

    @Test func aBurstOfSetsWritesOnce() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let clock = ManualClock()
        let renames = Recorder<String>()
        let module = try storage(support, clock: clock, renames: renames)
        await expectEqual(burst(module), 0)
        await clock.waitForSleepers(1)
        #expect(renames.values.isEmpty)
        clock.advance(by: .seconds(1))
        await waitUntil { !renames.values.isEmpty }
        await module.flush()
        expectEqual(renames.values, [storageFile(support)])
        let last = Dictionary(
            uniqueKeysWithValues: (90..<100).map { ("k\($0 % 10)", WireValue.number(Double($0))) })
        try expectEqual(storedValues(storageFile(support)), last)
    }

    // M4: the wait before a write grows by a second for each 64 KiB the values take, from one
    // second up to 16, so a module that keeps setting a big value can't have its file rewritten
    // with a full sync every second.
    @Test(arguments: [(1, 1), (200_000, 4), (1_048_568, 16)])
    func theWriteWaitGrowsWithTheFile(bytes: Int, seconds: Int) async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let clock = ManualClock()
        let renames = Recorder<String>()
        let module = try storage(support, clock: clock, renames: renames)
        // {"a":"<n x's>"} is n + 8 bytes.
        let value = WireValue.string(String(repeating: "x", count: max(1, bytes - 8)))
        #expect(refusal(await module.set("a", value)) == nil)
        await clock.waitForSleepers(1)
        if seconds > 1 {
            clock.advance(by: .seconds(seconds - 1))
            // The write still waits: its timer is the one sleeper.
            await clock.waitForSleepers(exactly: 1)
            #expect(renames.values.isEmpty)
        }
        clock.advance(by: .seconds(1))
        await waitUntil { !renames.values.isEmpty }
        expectEqual(renames.values, [storageFile(support)])
    }

    // The wait comes from the size the write takes, not the size at the set that started the
    // timer, so a module that starts it with a small value and then grows it to 200,000 bytes
    // still waits the 4 seconds that size needs from the first set.
    @Test func theWriteWaitsForTheSizeItWrites() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let clock = ManualClock()
        let renames = Recorder<String>()
        let module = try storage(support, clock: clock, renames: renames)
        #expect(refusal(await module.set("a", .number(1))) == nil)
        await clock.waitForSleepers(1)
        let big = WireValue.string(String(repeating: "x", count: 200_000 - 8))
        #expect(refusal(await module.set("a", big)) == nil)
        clock.advance(by: .seconds(1))
        // The timer sleeps on to 4 seconds rather than writing.
        await clock.waitForSleepers(1)
        expectEqual(clock.nextDeadline, ManualClock.Instant(offset: .seconds(4)))
        #expect(renames.values.isEmpty)
        clock.advance(by: .seconds(3))
        await waitUntil { !renames.values.isEmpty }
        expectEqual(renames.values, [storageFile(support)])
        try expectEqual(storedValues(storageFile(support)), ["a": big])
    }

    // A folder from before with another mode is set back to 0700 at the write.
    @Test func theFolderIsPrivate() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let made = try storage(support)
        #expect(refusal(await made.set("a", .number(1))) == nil)
        await made.flush()
        try expectEqual(mode(support.appending("Modules/data/ideas")), 0o700)
        try expectEqual(mode(storageFile(support)), 0o600)
        let older = support.appending("Modules/data/notes")
        try FileManager.default.createDirectory(
            atPath: older, withIntermediateDirectories: true)
        expectEqual(chmod(older, 0o755), 0)
        let notes = try storage(support, id: "notes")
        #expect(refusal(await notes.set("a", .number(1))) == nil)
        await notes.flush()
        try expectEqual(mode(older), 0o700)
        try expectEqual(mode(storageFile(support, id: "notes")), 0o600)
    }

    @Test func removeDeletesTheFolder() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let module = try storage(support)
        #expect(refusal(await module.set("a", .number(1))) == nil)
        await module.flush()
        #expect(fileExists(storageFile(support)))
        await module.close()
        await ModuleStorage.remove(folder: try folder(support), log: Recorder<StoreEvent>())
        #expect(!fileExists(support.appending("Modules/data/ideas")))
        try await expectEqual(storage(support).get("a"), .null)
    }

    // The set's write still waits when the core forgets the module, and close drops it, so the
    // folder can't come back after the remove.
    @Test func aSetJustBeforeRemoveLeavesNothing() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let clock = ManualClock()
        let module = try storage(support, clock: clock)
        #expect(refusal(await module.set("a", .number(1))) == nil)
        await clock.waitForSleepers(1)
        await module.close()
        await ModuleStorage.remove(folder: try folder(support), log: Recorder<StoreEvent>())
        clock.advance(by: .seconds(1))
        await module.flush()
        expectEqual(refusal(await module.set("a", .number(2))), .callFailed)
        #expect(!fileExists(support.appending("Modules/data/ideas")))
    }

    // Only an id Load would take names a folder, so neither "..", a path nor a look-alike
    // letter (a Cyrillic a here) can reach another module's folder or Modules itself.
    @Test func twoModulesNeverShareAFile() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        for id in ["..", ".", "a", "A", "Ideas", "a/b", "../ideas", "ide\u{0430}s", "ideas ", ""] {
            #expect(ModuleStorage.folder(for: id, in: support.url) == nil, "\(id)")
        }
        let ideas = try storage(support, id: "ideas")
        let notes = try storage(support, id: "notes")
        #expect(refusal(await ideas.set("key", .string("from ideas"))) == nil)
        #expect(refusal(await notes.set("key", .string("from notes"))) == nil)
        await ideas.flush()
        await notes.flush()
        try expectEqual(storedValues(storageFile(support)), ["key": .string("from ideas")])
        try expectEqual(
            storedValues(storageFile(support, id: "notes")), ["key": .string("from notes")])
        try await expectEqual(storage(support, id: "ideas").get("key"), .string("from ideas"))
        try await expectEqual(storage(support, id: "notes").get("key"), .string("from notes"))
    }
}
