import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The store of <support>/Modules/dev-modules.json. Each test's support folder is its own
// temporary folder.

private func devModule(_ id: String, folder: String = "/Users/someone/modules/ideas")
    -> DevModule
{
    DevModule(
        manifest: ModuleManifest(
            id: id, name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")]),
        folder: folder, sha256: String(repeating: "ab", count: 32))
}

@MainActor
private func openStore(
    _ support: TemporaryFolder, log: Recorder<StoreEvent> = .init()
) async -> DevModuleStore {
    await DevModuleStore.open(folder: support.url, log: log)
}

// An entry of the file as JSON text.
private func entry(_ module: DevModule) throws -> String {
    String(decoding: try JSONEncoder().encode(module), as: UTF8.self)
}

// Writes the store's file by hand and gives its URL.
@discardableResult
private func writeStore(_ support: TemporaryFolder, _ text: String) throws -> URL {
    let file = DevModuleStore.file(in: support.url)
    try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    return file
}

private func readObject(_ file: URL) throws -> [String: Any]? {
    try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
}

private func mode(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
}

@MainActor
@Suite("Dev module store", .testTimeLimit)
struct DevModuleStoreTests {
    // A Modules folder from before with another mode is set back to 0700 at the open.
    @Test func theStoreRoundTrips() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let folder = support.appending("Modules")
        #expect(mkdir(folder, 0o755) == 0)
        #expect(chmod(folder, 0o755) == 0)
        let store = await openStore(support)
        #expect(store.modules == [])
        let modules = [devModule("ideas"), devModule("notes", folder: "/Users/someone/notes")]
        await ended(store.replace(modules))
        #expect(store.modules == modules)
        let file = DevModuleStore.file(in: support.url)
        #expect(file.path(percentEncoded: false) == support.appending("Modules/dev-modules.json"))
        #expect(try mode(folder) == 0o700)
        #expect(try mode(file.path(percentEncoded: false)) == 0o600)
        let object = try readObject(file)
        #expect(object?["version"] as? Int == 1)
        #expect((object?["modules"] as? [Any])?.count == 2)
        #expect(await openStore(support).modules == modules)
    }

    // The store's check runs the manifest's encode through Load's parse, so the encode has to
    // write the manifest's own shape for these to come back.
    @Test func aManifestWithPermissionsSurvivesTheStore() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let finder = ModuleManifest(
            id: "finder", name: "Finder", framework: 1,
            panels: [ModulePanel(id: "main", title: "Finder")],
            permissions: [
                PermissionRequest(permission: .jobs, reason: "Sorts the ideas."),
                PermissionRequest(permission: .jobsAuto, reason: "Sorts them as they come."),
            ],
            suggests: JobSuggestion(model: .haiku, dailyCap: 20))
        let notes = ModuleManifest(
            id: "notes", name: "Notes", framework: 1,
            panels: [ModulePanel(id: "main", title: "Notes")],
            permissions: [PermissionRequest(permission: .notify, reason: "Says when it's done.")],
            suggests: JobSuggestion(model: .opus))
        let hash = String(repeating: "cd", count: 32)
        let modules = [
            DevModule(manifest: finder, folder: "/Users/someone/finder", sha256: hash),
            DevModule(manifest: notes, folder: "/Users/someone/notes", sha256: hash),
            devModule("ideas"),
        ]
        let store = await openStore(support)
        await ended(store.replace(modules))
        let log = Recorder<StoreEvent>()
        #expect(await openStore(support, log: log).modules == modules)
        #expect(log.values.isEmpty)
    }

    // A file saved before permissions has no permissions key in its manifests, and each entry
    // still opens as a module that asks for nothing.
    @Test func aStoreEntryFromBeforePermissionsStillOpens() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let hash = String(repeating: "ab", count: 32)
        let ideas = #"{"folder":"/Users/someone/modules/ideas","manifest":{"framework":1,"#
            + #""id":"ideas","name":"Ideas","panels":[{"id":"main","title":"Ideas"}]},"#
            + #""sha256":"\#(hash)"}"#
        try writeStore(support, #"{"modules":[\#(ideas)],"version":1}"#)
        let log = Recorder<StoreEvent>()
        #expect(await openStore(support, log: log).modules == [devModule("ideas")])
        #expect(log.values.isEmpty)
    }

    @Test func aCorruptStoreOpensEmpty() async throws {
        let rows = ["{not JSON", #"{"modules":"ideas","version":1}"#]
        for text in rows {
            let support = try TemporaryFolder()
            defer { support.remove() }
            try writeStore(support, text)
            let store = await openStore(support)
            #expect(store.modules == [], "\(text)")
            await ended(store.replace([devModule("ideas")]))
            #expect(await openStore(support).modules == [devModule("ideas")], "\(text)")
        }
    }

    // An entry with no sha256 goes on its own, so the next save doesn't lose the others.
    @Test func anEntryThatDoesntDecodeGoesAlone() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let noHash = #"{"folder":"/Users/someone/notes","manifest":{"framework":1,"id":"notes","#
            + #""name":"Notes","panels":[{"id":"main","title":"Notes"}]}}"#
        let ideas = try entry(devModule("ideas"))
        let maps = try entry(devModule("maps"))
        let file = try writeStore(
            support, #"{"modules":[\#(ideas),\#(noHash),\#(maps)],"version":1}"#)
        let log = Recorder<StoreEvent>()
        let modules = await openStore(support, log: log).modules
        #expect(modules == [devModule("ideas"), devModule("maps")])
        let path = file.path(percentEncoded: false)
        #expect(log.values == [.defaulted(file: path, keys: ["modules[1]"])])
    }

    // A file edited by hand can't bring in a manifest Load would refuse, or a second module with
    // an id that's already there, and the log names each one it drops.
    @Test func aBadOrRepeatedModuleIsDroppedAndLogged() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let modules = [
            devModule("ideas"), devModule("Bad id"), devModule("ideas", folder: "/elsewhere"),
            devModule("notes"),
        ]
        let entries = try modules.map(entry).joined(separator: ",")
        let file = try writeStore(support, #"{"modules":[\#(entries)],"version":1}"#)
        let log = Recorder<StoreEvent>()
        #expect(
            await openStore(support, log: log).modules == [devModule("ideas"), devModule("notes")])
        let dropped = ["modules[1] (?ad?id)", "modules[2] (ideas)"]
        #expect(log.values == [.defaulted(file: file.path(percentEncoded: false), keys: dropped)])
    }

    // A dropped id goes into the log with only the characters an id can hold, cut at 40 scalars,
    // so a newline or one character with a long run of combining marks can't reach it.
    @Test func aDroppedIDIsSafeToLog() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let combining = "x" + String(repeating: "\u{301}", count: 100)
        let entries = try [devModule("bad\nid\u{7}"), devModule(combining)].map(entry)
        let file = try writeStore(
            support, #"{"modules":[\#(entries.joined(separator: ","))],"version":1}"#)
        let log = Recorder<StoreEvent>()
        #expect(await openStore(support, log: log).modules == [])
        let cut = "x" + String(repeating: "?", count: 39)
        let dropped = ["modules[0] (bad?id?)", "modules[1] (\(cut))"]
        #expect(log.values == [.defaulted(file: file.path(percentEncoded: false), keys: dropped)])
    }

    @Test func anUnknownTopLevelKeySurvivesASave() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let file = try writeStore(support, #"{"later":{"a":1},"modules":[],"version":1}"#)
        let store = await openStore(support)
        await ended(store.replace([devModule("ideas")]))
        let object = try readObject(file)
        #expect(object?["later"] as? [String: Int] == ["a": 1])
        #expect((object?["modules"] as? [Any])?.count == 1)
    }

    // A file of a later version opens empty and is copied once, before the first save over it.
    // Its unknown keys stay in the file.
    @Test func aLaterVersionGetsItsBackup() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let ideas = try entry(devModule("ideas"))
        let text = #"{"extra":true,"modules":[\#(ideas)],"version":2}"#
        let file = try writeStore(support, text)
        let store = await openStore(support)
        #expect(store.modules == [])
        await ended(store.replace([devModule("notes")]))
        await ended(store.replace([devModule("maps")]))
        let backup = support.appending("Modules/dev-modules.v2.backup.json")
        #expect(try Data(contentsOf: URL(filePath: backup)) == Data(text.utf8))
        let object = try readObject(file)
        #expect(object?["version"] as? Int == 1)
        #expect(object?["extra"] as? Bool == true)
        #expect(await openStore(support).modules == [devModule("maps")])
    }

    // A file where the Modules folder should be: the open logs the failed create as a save
    // failure, and nothing is ever written.
    @Test func aFolderThatCantBeMadeSavesNothing() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let folder = support.appending("Modules")
        #expect(FileManager.default.createFile(atPath: folder, contents: Data()))
        let log = Recorder<StoreEvent>()
        let store = await openStore(support, log: log)
        let saveFailed = log.values.contains {
            if case .saveFailed(let what, _) = $0 { what == "the dev modules" } else { false }
        }
        #expect(saveFailed)
        await ended(store.replace([devModule("ideas")]))
        #expect(try Data(contentsOf: URL(filePath: folder)) == Data())
    }
}
