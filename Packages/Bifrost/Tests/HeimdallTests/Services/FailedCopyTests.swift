import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Heimdall's own files when the copy that comes before the first save over them can't be made, as
// on a full disk. A folder where the copy goes plays the full disk, and taking it away the space
// the user made.
@MainActor
@Suite("A copy that fails before a save", .testTimeLimit, .waitsForCleanup)
struct FailedCopyTests {
    private let later = #"{"modules":{"demo":{"grants":{"allowed":["notify"]}}},"version":2}"#

    private func blocked(_ name: String, copy: String, in support: URL) throws -> (URL, URL) {
        let file = support.appending(path: name)
        let copy = file.deletingLastPathComponent().appending(path: copy)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try Data(later.utf8).write(to: file)
        return (file, copy)
    }

    // What was taken from a module says it isn't saved while the copy fails, and once there's room
    // again Try again saves it, with the later version's file kept beside it as it was.
    @Test func whatWasTakenSavesOnceTheCopyCanBeMade() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (file, copy) = try blocked(
            "Modules/heimdall.json", copy: "heimdall.v2.backup.json", in: folder.url)
        let log = Recorder<StoreEvent>()
        let store = await HeimdallStore.open(folder: folder.url, clock: ManualClock(), log: log)
        await ended(store.update("demo") { $0.grants.allowed = [.notify, .readUsage] })
        await ended(store.update("demo") { $0.grants.set(.notify, on: false) })
        expectEqual(store.taken["demo"]?.state, .unsaved)
        await store.retryNow()
        expectEqual(store.taken["demo"]?.state, .unsaved)
        try expectEqual(Data(contentsOf: file), Data(later.utf8))
        expectEqual(log.values.count { if case .copyFailed = $0 { true } else { false } }, 1)

        try FileManager.default.removeItem(at: copy)
        await store.retryNow()
        #expect(store.taken.isEmpty)
        try expectEqual(Data(contentsOf: copy), Data(later.utf8))
        let reopened = await HeimdallStore.open(folder: folder.url, log: Recorder<StoreEvent>())
        expectEqual(reopened.record("demo"), store.record("demo"))
        expectEqual(reopened.record("demo").grants.allowed, [.readUsage])
    }

    // A module's storage has no retries of its own, so the next write tries the copy again.
    @Test func aModulesStorageSavesOnceTheCopyCanBeMade() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (file, copy) = try blocked(
            "storage.json", copy: "storage.v2.backup.json", in: folder.url)
        let storage = ModuleStorage(
            folder: folder.url, limits: .standard, clock: ManualClock(),
            log: Recorder<StoreEvent>())
        guard case .success = await storage.set("a", .number(1)) else {
            Issue.record("The set was refused.")
            return
        }
        await storage.flush()
        try expectEqual(Data(contentsOf: file), Data(later.utf8))
        try FileManager.default.removeItem(at: copy)
        await storage.flush()
        try expectEqual(Data(contentsOf: copy), Data(later.utf8))
        #expect(await ModuleStorage.holdsValues(in: folder.url))
    }
}
