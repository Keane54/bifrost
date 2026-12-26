import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The store of <support>/Modules/installed.json. Each test's support folder is its own temporary
// folder. InstallFoldersTests builds its modules with the helpers here too.

// A module's two files as an install reads them. The code names the version, so each version
// has its own hashes and its own folder.
// A requires goes in as given, and the files are held to the inventory given.
func installFiles(
    _ version: String = "1.2.0", id: String = "demo", requires: String? = nil,
    inventory: HostInventory = .current
) throws -> ModuleFiles {
    let code = Data("globalThis.version = \"\(version)\";\n".utf8)
    let requiresField = requires.map { #""requires":\#($0),"# } ?? ""
    let manifest = #"{"codeSha256":"\#(ModuleCode.sha256(of: code))","framework":1,"#
        + #""id":"\#(id)","name":"Demo","panels":[{"id":"main","title":"Demo"}],"#
        + requiresField + #""version":"\#(version)"}"#
    return try ModuleFolder.check(
        manifest: Data(manifest.utf8), code: code, limits: .standard, inventory: inventory
    )
    .get()
}

func exampleSource() throws -> InstallSource {
    .github(try #require(GitHubRepo.parse("example-owner/demo-module")))
}

// The record of one installed version as an install writes it. A GitHub install's tag names the
// version and its commit is 40 hex, and a folder install has neither.
func installedVersion(_ files: ModuleFiles, source: InstallSource) -> InstalledVersion {
    let fromGitHub = if case .github = source { true } else { false }
    return InstalledVersion(
        version: files.manifest.version, tag: fromGitHub ? "v\(files.manifest.version)" : nil,
        commit: fromGitHub ? String(repeating: "0a", count: 20) : nil,
        manifestSha256: files.manifestSha256, codeSha256: files.codeSha256,
        folder: InstallFolders.folderName(manifestSha256: files.manifestSha256),
        installedAt: 1_765_100_000_000)
}

// A GitHub install has the scripted repo's id.
func installedModule(
    _ current: ModuleFiles, previous: ModuleFiles? = nil, source: InstallSource
) -> InstalledModule {
    let versions = [current] + (previous.map { [$0] } ?? [])
    let tagged = versions.map { installedVersion($0, source: source) }
    var tags: [String: String] = [:]
    for version in tagged {
        if let tag = version.tag, let commit = version.commit { tags[tag] = commit }
    }
    let fromGitHub = if case .github = source { true } else { false }
    return InstalledModule(
        id: current.manifest.id, manifest: current.manifest, source: source,
        repoID: fromGitHub ? releaseRepoID : nil, current: tagged[0],
        previous: tagged.count > 1 ? tagged[1] : nil, tags: tags)
}

@MainActor
func openInstalledStore(
    _ support: TemporaryFolder, log: Recorder<StoreEvent> = .init()
) async -> InstalledModuleStore {
    await InstalledModuleStore.open(folder: support.url, log: log)
}

// Writes the store's file by hand and gives its URL.
@discardableResult
private func writeStore(_ support: TemporaryFolder, _ data: Data) throws -> URL {
    let file = InstalledModuleStore.file(in: support.url)
    try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file)
    return file
}

private func readObject(_ file: URL) throws -> [String: Any]? {
    try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
}

private func mode(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
}

// What's in the folder, sorted, hidden names included.
private func contents(_ path: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
}

// An entry as a JSON object, so a row can change one field of it.
private func object(_ module: InstalledModule) throws -> [String: Any] {
    try #require(
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(module)) as? [String: Any])
}

// The object with the field at the path of keys set to the value, or taken out for nil.
private func changing(_ object: [String: Any], _ path: [String], to value: Any?) -> [String: Any]
{
    var copy = object
    guard let key = path.first else { return copy }
    if path.count == 1 {
        copy[key] = value
    } else {
        let inner = copy[key] as? [String: Any] ?? [:]
        copy[key] = changing(inner, Array(path.dropFirst()), to: value)
    }
    return copy
}

@MainActor
@Suite("Installed module store", .testTimeLimit)
struct InstalledModuleStoreTests {
    // A folder install writes its previous, tag, commit and repo id as null rather than leaving
    // them out, and the entry runs from the current version's folder under
    // Modules/installed/<id>/.
    @Test func theStoreRoundTrips() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openInstalledStore(support)
        expectEqual(store.modules, [])
        let source = try exampleSource()
        let demo = installedModule(
            try installFiles("1.2.0"), previous: try installFiles("1.1.0"), source: source)
        let notes = installedModule(
            try installFiles("0.3.0", id: "notes"), source: .folder(path: "/Users/someone/notes"))
        await ended(store.replace([demo, notes]))
        expectEqual(store.modules, [demo, notes])

        let file = InstalledModuleStore.file(in: support.url)
        expectEqual(file.path(percentEncoded: false), support.appending("Modules/installed.json"))
        try expectEqual(mode(support.appending("Modules")), 0o700)
        try expectEqual(mode(file.path(percentEncoded: false)), 0o600)
        let object = try readObject(file)
        expectEqual(object?["version"] as? Int, 1)
        let saved = try #require(object?["modules"] as? [[String: Any]])
        expectEqual(saved.count, 2)
        expectEqual((saved[0]["source"] as? [String: String])?["repo"], "example-owner/demo-module")
        expectEqual((saved[0]["current"] as? [String: Any])?["tag"] as? String, "v1.2.0")
        expectEqual(saved[0]["repoID"] as? Int, releaseRepoID)
        #expect(saved[1]["previous"] is NSNull && saved[1]["repoID"] is NSNull)
        let folderCurrent = try #require(saved[1]["current"] as? [String: Any])
        #expect(folderCurrent["tag"] is NSNull && folderCurrent["commit"] is NSNull)
        await expectEqual(openInstalledStore(support).modules, [demo, notes])

        let entry = demo.entry(support: support.url)
        expectEqual(
            entry.folder, support.appending("Modules/installed/demo/\(demo.current.folder)"))
        #expect(entry.manifest == demo.manifest && entry.origin == .installed(source))
        expectEqual(entry.codeSha256, demo.current.codeSha256)
        expectEqual(entry.manifestSha256, demo.current.manifestSha256)
    }

    // A record whose requires this build can't meet, as one a later Bifrost installed has once
    // Bifrost goes back to this version, still opens with everything it had, so the module runs
    // again once Bifrost is updated. Only its start is refused.
    @Test func aRecordThisBuildCantRunStillOpens() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let files = try installFiles("1.2.0", requires: laterRequires, inventory: laterInventory)
        let later = installedModule(files, source: try exampleSource())
        #expect(HostInventory.current.incompatibility(of: later.manifest) != nil)
        let store = await openInstalledStore(support)
        await ended(store.replace([later]))
        let reopened = await openInstalledStore(support)
        expectEqual(reopened.modules, [later])
        expectEqual(reopened.modules.first?.manifest.requires, ["slack": slackLater])
    }

    // A hand-edited record can't point a start at a folder outside Modules/installed/<id>/, or
    // at files whose hashes or version don't match the manifest it holds. Each entry that isn't
    // one Bifrost could have written goes on its own, a previous version that fails its checks
    // costs only the way back, and the log names each one. A repo id has to be a whole number
    // above 0 on a GitHub install and missing on a folder one, and an entry from before Bifrost
    // kept the id still reads, with none.
    @Test func aBadEntryGoesAlone() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let source = try exampleSource()
        let folderSource = InstallSource.folder(path: "/Users/someone/notes")
        let demo = installedModule(try installFiles("1.2.0"), source: source)
        func github(_ id: String) throws -> [String: Any] {
            try object(installedModule(try installFiles("1.0.0", id: id), source: source))
        }
        func folder(_ id: String) throws -> [String: Any] {
            try object(installedModule(try installFiles("1.0.0", id: id), source: folderSource))
        }
        let otherHash = String(repeating: "ab", count: 32)
        let commit = String(repeating: "0a", count: 20)
        let badIcon: [[String: Any]] = [["id": "main", "title": "Demo", "icon": "not-an-icon"]]
        let notes = installedModule(
            try installFiles("2.0.0", id: "notes"),
            previous: try installFiles("1.0.0", id: "notes"), source: folderSource)
        let maps = installedModule(
            try installFiles("2.0.0", id: "maps"), previous: try installFiles("1.0.0", id: "maps"),
            source: source)
        let entries: [[String: Any]] = [
            try object(demo),
            changing(try github("dots"), ["id"], to: "../x"),
            changing(try github("far"), ["current", "folder"], to: "../../elsewhere"),
            changing(try github("icons"), ["manifest", "panels"], to: badIcon),
            try object(installedModule(try installFiles("1.3.0"), source: source)),
            changing(try github("commit"), ["current", "commit"], to: "abc"),
            changing(try github("named"), ["id"], to: "other"),
            changing(try github("unhashed"), ["manifest", "codeSha256"], to: nil),
            changing(try github("mismatch"), ["current", "codeSha256"], to: otherHash),
            changing(try github("version"), ["current", "version"], to: "9.9.9"),
            changing(try github("untagged"), ["current", "tag"], to: NSNull()),
            changing(try github("retagged"), ["current", "tag"], to: "v0.0.1"),
            changing(try folder("tagged"), ["current", "tag"], to: "v1.0.0"),
            changing(try github("renamed"), ["current", "folder"], to: "0123456789abcdef"),
            changing(try github("partial"), ["current"], to: nil),
            changing(try object(notes), ["previous", "commit"], to: commit),
            changing(try object(maps), ["previous"], to: ["folder": 1]),
            changing(try github("older"), ["repoID"], to: nil),
            changing(try github("zero"), ["repoID"], to: 0),
            changing(try github("negative"), ["repoID"], to: -5),
            changing(try github("worded"), ["repoID"], to: "1296269"),
            changing(try folder("numbered"), ["repoID"], to: 7),
        ]
        let data = try JSONSerialization.data(withJSONObject: ["modules": entries, "version": 1])
        let file = try writeStore(support, data)
        let log = Recorder<StoreEvent>()
        var older = installedModule(try installFiles("1.0.0", id: "older"), source: source)
        older.repoID = nil
        var kept = [demo, notes, maps, older]
        kept[1].previous = nil
        kept[2].previous = nil
        await expectEqual(openInstalledStore(support, log: log).modules, kept)
        let dropped = [
            "modules[1] (..?x)", "modules[2] (far)", "modules[3] (icons)", "modules[4] (demo)",
            "modules[5] (commit)", "modules[6] (other)", "modules[7] (unhashed)",
            "modules[8] (mismatch)", "modules[9] (version)", "modules[10] (untagged)",
            "modules[11] (retagged)", "modules[12] (tagged)", "modules[13] (renamed)",
            "modules[14]", "modules[15].previous (notes)", "modules[16].previous (maps)",
            "modules[18] (zero)", "modules[19] (negative)", "modules[20]",
            "modules[21] (numbered)",
        ]
        expectEqual(log.values, [.defaulted(file: file.path(percentEncoded: false), keys: dropped)])
    }

    // A later Bifrost can write an entry this one can't read: one from a kind of source it
    // added doesn't decode here, and one with a panel icon it added fails Load's checks. Each is
    // held, and its whole folder stays through every open and save, so going back to the later app
    // finds the module where it left it, while the rest of the record is tidied as normal. A
    // previous version in a form this build can't decode keeps its folder the same way, so that
    // app can still go back to it. Only a Remove takes a held entry and lets its folder go.
    @Test func theTidyLeavesAHeldFolder() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let source = try exampleSource()
        let (old, current) = (try installFiles("1.1.0"), try installFiles("1.2.0"))
        let (notes, maps) = (try installFiles(id: "notes"), try installFiles(id: "maps"))
        let (trailOld, trailNew) = (
            try installFiles("1.0.0", id: "trail"), try installFiles("2.0.0", id: "trail")
        )
        let demo = installedModule(current, source: source)
        let trail = installedModule(trailNew, previous: trailOld, source: source)
        var trailKept = trail
        trailKept.previous = nil
        let laterIcon: [[String: Any]] = [["id": "main", "title": "Maps", "icon": "a-later-icon"]]
        let entries: [[String: Any]] = [
            try object(demo),
            changing(
                try object(installedModule(notes, source: source)), ["source", "kind"],
                to: "a-later-kind"),
            changing(
                try object(installedModule(maps, source: source)), ["manifest", "panels"],
                to: laterIcon),
            changing(try object(trail), ["previous", "installedAt"], to: "a later form"),
        ]
        try writeStore(
            support, try JSONSerialization.data(withJSONObject: ["modules": entries, "version": 1]))
        var names: [String: String] = [:]
        for files in [old, current, notes, maps, trailOld, trailNew] {
            let id = files.manifest.id
            names[id] = try await InstallFolders.stage(files, id: id, in: support.url).get()
        }
        let installed = support.appending("Modules/installed")
        try Data("a later app's file".utf8).write(to: URL(filePath: "\(installed)/notes/extra"))
        let log = Recorder<StoreEvent>()

        let store = await openInstalledStore(support, log: log)
        expectEqual(store.modules, [demo, trailKept])
        let file = InstalledModuleStore.file(in: support.url).path(percentEncoded: false)
        let dropped = ["modules[1]", "modules[2] (maps)", "modules[3].previous (trail)"]
        expectEqual(log.values, [.defaulted(file: file, keys: dropped)])
        expectEqual(contents("\(installed)/demo"), [demo.current.folder])
        expectEqual(
            contents("\(installed)/notes"), ["extra", try #require(names["notes"])].sorted())
        expectEqual(contents("\(installed)/maps"), [try #require(names["maps"])])
        let trailFolders = [trail.current.folder, try #require(trail.previous?.folder)]
        expectEqual(contents("\(installed)/trail"), trailFolders.sorted())

        expectEqual(store.held.map(\.id), ["notes", "maps"])

        await ended(store.replace(store.modules))
        let next = await openInstalledStore(support)
        #expect(next.modules == [demo, trailKept] && next.held == store.held)
        expectEqual(contents(installed), ["demo", "maps", "notes", "trail"])
        expectEqual(
            contents("\(installed)/notes"), ["extra", try #require(names["notes"])].sorted())
        expectEqual(contents("\(installed)/trail"), trailFolders.sorted())

        #expect(await next.removeHeld("notes").value)
        #expect(await next.removeHeld("maps").value)
        #expect(await openInstalledStore(support).held.isEmpty)
        expectEqual(contents(installed), ["demo", "trail"])
    }

    // A file that doesn't parse opens empty and is copied before the first save over it. The
    // record can't say which folders it named, so they all stay.
    @Test func aCorruptStoreOpensEmptyAndKeepsACopy() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let files = try installFiles()
        let name = try await InstallFolders.stage(files, id: "demo", in: support.url).get()
        let text = "{not JSON"
        let file = try writeStore(support, Data(text.utf8))
        let store = await openInstalledStore(support)
        expectEqual(store.modules, [])
        let folder = support.appending("Modules/installed/demo/\(name)")
        #expect(FileManager.default.fileExists(atPath: folder))
        let demo = installedModule(files, source: try exampleSource())
        await ended(store.replace([demo]))
        let copy = file.path(percentEncoded: false) + ".unreadable"
        try expectEqual(Data(contentsOf: URL(filePath: copy)), Data(text.utf8))
        await expectEqual(openInstalledStore(support).modules, [demo])
        #expect(FileManager.default.fileExists(atPath: folder))
    }

    // I1: a file of a later version opens empty and is never saved over, so it keeps its list
    // and unknown keys, and no backup is needed. The later app's folders stay through this open
    // and the next, as a save naming only this build's modules would have let that next open's
    // tidy take them. A file with no version, or one below 1, is treated the same way, and so
    // is a version 1 file whose modules isn't a list.
    @Test func aLaterVersionIsNeverSavedOver() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let files = try installFiles()
        let name = try await InstallFolders.stage(files, id: "demo", in: support.url).get()
        let demo = installedModule(files, source: try exampleSource())
        let entry = String(decoding: try JSONEncoder().encode(demo), as: UTF8.self)
        let folder = support.appending("Modules/installed/demo/\(name)")
        let notes = installedModule(
            try installFiles("0.3.0", id: "notes"), source: .folder(path: "/Users/someone/notes"))
        let list = #""extra":true,"modules":[\#(entry)]"#
        let texts = [
            "{\(list),\"version\":2}", "{\(list),\"version\":0.5}", "{\(list),\"version\":\"1\"}",
            "{\(list)}", #"{"extra":true,"modules":{"demo":\#(entry)},"version":1}"#,
        ]
        for text in texts {
            let file = try writeStore(support, Data(text.utf8))
            let store = await openInstalledStore(support)
            #expect(store.modules == [] && store.state == .closed)
            #expect(FileManager.default.fileExists(atPath: folder))
            await expectEqual(store.save([notes]).value, false)
            await ended(store.replace([demo]))
            try expectEqual(Data(contentsOf: file), Data(text.utf8))
            expectEqual(contents(support.appending("Modules")), ["installed", "installed.json"])
            await expectEqual(openInstalledStore(support).modules, [])
            #expect(FileManager.default.fileExists(atPath: folder))
        }
    }
}
