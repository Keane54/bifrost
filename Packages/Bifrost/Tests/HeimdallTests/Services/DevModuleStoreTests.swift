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
        expectEqual(mkdir(folder, 0o755), 0)
        expectEqual(chmod(folder, 0o755), 0)
        let store = await openStore(support)
        expectEqual(store.modules, [])
        let modules = [devModule("ideas"), devModule("notes", folder: "/Users/someone/notes")]
        await ended(store.replace(modules))
        expectEqual(store.modules, modules)
        let file = DevModuleStore.file(in: support.url)
        expectEqual(file.path(percentEncoded: false), support.appending("Modules/dev-modules.json"))
        try expectEqual(mode(folder), 0o700)
        try expectEqual(mode(file.path(percentEncoded: false)), 0o600)
        let object = try readObject(file)
        expectEqual(object?["version"] as? Int, 1)
        expectEqual((object?["modules"] as? [Any])?.count, 2)
        await expectEqual(openStore(support).modules, modules)
    }

    // A dev module whose requires this build can't meet, as one a later Bifrost loaded has once
    // Bifrost goes back to this version, keeps its entry, so it runs again once Bifrost is updated.
    @Test func anEntryThisBuildCantRunStillOpens() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        var later = devModule("ideas")
        later.manifest = ModuleManifest(
            id: "ideas", name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")], requires: ["slack": slackLater])
        #expect(HostInventory.current.incompatibility(of: later.manifest) != nil)
        let store = await openStore(support)
        await ended(store.replace([later]))
        await expectEqual(openStore(support).modules, [later])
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
        await expectEqual(openStore(support, log: log).modules, modules)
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
        await expectEqual(openStore(support, log: log).modules, [devModule("ideas")])
        #expect(log.values.isEmpty)
    }

    // An entry saved before versions came in opens as 0.0.0, which still passes the store's
    // check, and the next save writes that down until a Reload reads the real one.
    @Test func aDevStoreEntryFromBeforeVersionsKeepsItsModule() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let hash = String(repeating: "ab", count: 32)
        let notes = #"{"folder":"/Users/someone/notes","manifest":{"framework":1,"id":"notes","#
            + #""name":"Notes","panels":[{"id":"main","title":"Notes"}],"#
            + #""permissions":[{"id":"notify","reason":"Says when it's done."}],"#
            + #""suggests":{"model":"haiku"}},"sha256":"\#(hash)"}"#
        let file = try writeStore(support, #"{"modules":[\#(notes)],"version":1}"#)
        let log = Recorder<StoreEvent>()
        let store = await openStore(support, log: log)
        #expect(log.values.isEmpty)
        let module = try #require(store.modules.first)
        expectEqual(module.manifest.id, "notes")
        expectEqual(module.manifest.version, .zero)
        expectEqual(module.manifest.permissions.map(\.permission), [.notify])
        await ended(store.replace(store.modules))
        let saved = try #require((try readObject(file))?["modules"] as? [[String: Any]])
        expectEqual((saved.first?["manifest"] as? [String: Any])?["version"] as? String, "0.0.0")
        await expectEqual(openStore(support).modules, store.modules)
    }

    // Use sample data is saved with each entry and comes back on, and an entry saved before it,
    // with no sampleData key, comes back off (aStoreEntryFromBeforePermissionsStillOpens).
    @Test func theSampleSwitchSurvivesTheStore() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        var sample = devModule("ideas")
        sample.sampleData = true
        let modules = [sample, devModule("notes", folder: "/Users/someone/notes")]
        let store = await openStore(support)
        await ended(store.replace(modules))
        let saved = try #require(
            (try readObject(DevModuleStore.file(in: support.url)))?["modules"] as? [[String: Any]])
        expectEqual(saved.map { $0["sampleData"] as? Bool }, [true, false])
        let reopened = await openStore(support).modules
        expectEqual(reopened, modules)
        expectEqual(reopened.map(\.entry.sampleData), [true, false])
    }

    // The encode writes only the keys Load reads, so a panel with no icon and a manifest with no
    // code hash leave those keys out, and the strict parse in the store's check takes them back.
    @Test func aManifestWithIconsAndAHashSurvivesTheStore() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let hash = String(repeating: "cd", count: 32)
        let finder = ModuleManifest(
            id: "finder", name: "Finder", framework: 1,
            panels: [
                ModulePanel(id: "main", title: "Finder", icon: "list"),
                ModulePanel(id: "side", title: "Settings"),
            ],
            version: try #require(ModuleVersion.parse("1.2.0-beta.1")), codeSha256: hash)
        let modules = [
            DevModule(manifest: finder, folder: "/Users/someone/finder", sha256: hash),
            devModule("ideas"),
        ]
        let store = await openStore(support)
        await ended(store.replace(modules))
        let log = Recorder<StoreEvent>()
        await expectEqual(openStore(support, log: log).modules, modules)
        #expect(log.values.isEmpty)
        let file = DevModuleStore.file(in: support.url)
        let saved = try #require((try readObject(file))?["modules"] as? [[String: Any]])
        let manifests = saved.compactMap { $0["manifest"] as? [String: Any] }
        expectEqual(manifests.count, 2)
        expectEqual(manifests.first?["version"] as? String, "1.2.0-beta.1")
        expectEqual(manifests.first?["codeSha256"] as? String, hash)
        let panels = manifests.first?["panels"] as? [[String: Any]]
        expectEqual(panels?.map { $0.keys.sorted() }, [["icon", "id", "title"], ["id", "title"]])
        let plainKeys = manifests.last.map { $0.keys.sorted() }
        expectEqual(plainKeys, ["framework", "id", "name", "panels", "permissions", "version"])
    }

    @Test func aCorruptStoreOpensEmpty() async throws {
        let rows = ["{not JSON", #"{"modules":"ideas","version":1}"#]
        for text in rows {
            let support = try TemporaryFolder()
            defer { support.remove() }
            try writeStore(support, text)
            let store = await openStore(support)
            expectEqual(store.modules, [], "\(text)")
            await ended(store.replace([devModule("ideas")]))
            await expectEqual(openStore(support).modules, [devModule("ideas")], "\(text)")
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
        expectEqual(modules, [devModule("ideas"), devModule("maps")])
        let path = file.path(percentEncoded: false)
        expectEqual(log.values, [.defaulted(file: path, keys: ["modules[1]"])])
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
        await expectEqual(
            openStore(support, log: log).modules, [devModule("ideas"), devModule("notes")])
        let dropped = ["modules[1] (?ad?id)", "modules[2] (ideas)"]
        expectEqual(log.values, [.defaulted(file: file.path(percentEncoded: false), keys: dropped)])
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
        await expectEqual(openStore(support, log: log).modules, [])
        let cut = "x" + String(repeating: "?", count: 39)
        let dropped = ["modules[0] (bad?id?)", "modules[1] (\(cut))"]
        expectEqual(log.values, [.defaulted(file: file.path(percentEncoded: false), keys: dropped)])
    }

    @Test func anUnknownTopLevelKeySurvivesASave() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let file = try writeStore(support, #"{"later":{"a":1},"modules":[],"version":1}"#)
        let store = await openStore(support)
        await ended(store.replace([devModule("ideas")]))
        let object = try readObject(file)
        expectEqual(object?["later"] as? [String: Int], ["a": 1])
        expectEqual((object?["modules"] as? [Any])?.count, 1)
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
        expectEqual(store.modules, [])
        await ended(store.replace([devModule("notes")]))
        await ended(store.replace([devModule("maps")]))
        let backup = support.appending("Modules/dev-modules.v2.backup.json")
        try expectEqual(Data(contentsOf: URL(filePath: backup)), Data(text.utf8))
        let object = try readObject(file)
        expectEqual(object?["version"] as? Int, 1)
        expectEqual(object?["extra"] as? Bool, true)
        await expectEqual(openStore(support).modules, [devModule("maps")])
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
        try expectEqual(Data(contentsOf: URL(filePath: folder)), Data())
    }
}
