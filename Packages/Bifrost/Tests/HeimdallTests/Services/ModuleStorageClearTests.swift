import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What a module's storage gives the offer to clear its data: whether it holds anything, open or
// on disk, and the clear itself. It's a file of its own in ModuleStorageTests' suite, as that
// file's helpers are private to it.

private func storageFolder(_ support: TemporaryFolder, id: String = "ideas") throws -> URL {
    try #require(ModuleStorage.folder(for: id, in: support.url))
}

private func openStorage(_ support: TemporaryFolder, id: String = "ideas") throws
    -> ModuleStorage
{
    ModuleStorage(
        folder: try storageFolder(support, id: id), limits: .standard, clock: ManualClock(),
        log: Recorder<StoreEvent>())
}

private func writeFile(_ text: String, in folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: folder.appending(path: "storage.json"))
}

private func refused(_ result: Result<Void, CallRefusal>) -> CallRefusal? {
    if case .failure(let refusal) = result { refusal } else { nil }
}

extension ModuleStorageTests {
    // A storage is empty until a value's set, empty again once the last one's removed, and reads
    // its file before it answers, so one that no call has opened yet still knows what's there.
    @Test func isEmptyFollowsTheValues() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let fresh = try openStorage(support)
        #expect(await fresh.isEmpty)
        #expect(refused(await fresh.set("a", .number(1))) == nil)
        #expect(!(await fresh.isEmpty))
        #expect(refused(await fresh.set("a", .null)) == nil)
        #expect(await fresh.isEmpty)

        try writeFile(#"{"version":1,"values":{"b":2}}"#, in: try storageFolder(support))
        let reopened = try openStorage(support)
        #expect(!(await reopened.isEmpty))
    }

    // The disk check reads the file the way an open does without making anything: a module with
    // no folder, an empty file, one a later app wrote and one that doesn't parse all hold nothing
    // the module could get back, and a file with a value holds something.
    @Test func holdsValuesReadsTheDiskWithoutMakingTheFolder() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let folder = try storageFolder(support)
        #expect(!(await ModuleStorage.holdsValues(in: folder)))
        #expect(!fileExists(folder.path(percentEncoded: false)))
        let cases: [(String, Bool)] = [
            (#"{"version":1,"values":{}}"#, false),
            (#"{"version":2,"values":{"a":1}}"#, false),
            ("not json", false),
            (#"{"version":1,"values":{"a":1}}"#, true),
        ]
        for (text, holds) in cases {
            try writeFile(text, in: folder)
            await expectEqual(ModuleStorage.holdsValues(in: folder), holds, "\(text)")
        }
    }

    // Clear drops a change that waits, deletes the folder with everything in it, and closes the
    // storage for good, so a set that still holds it is refused rather than written back and
    // nothing brings the folder back.
    @Test func clearDeletesTheFolderAndClosesTheStorage() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let folder = try storageFolder(support)
        let storage = try openStorage(support)
        #expect(refused(await storage.set("a", .number(1))) == nil)
        await storage.flush()
        #expect(refused(await storage.set("b", .number(2))) == nil)
        try Data("kept".utf8).write(to: folder.appending(path: "storage.json.unreadable"))

        await storage.clear()
        #expect(!fileExists(folder.path(percentEncoded: false)))
        #expect(await storage.isEmpty)
        await expectEqual(storage.get("a"), .null)
        expectEqual(refused(await storage.set("c", .number(3))), .callFailed)
        await storage.flush()
        #expect(!fileExists(folder.path(percentEncoded: false)))
    }
}
