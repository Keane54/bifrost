import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The version folders of installed modules under <support>/Modules/installed, and the tidy at
// the store's open that leaves each module on one complete version after a crash. Each test's
// support folder is its own temporary folder, and the modules come from InstalledModuleStoreTests'
// helpers.

private func mode(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
}

// What's in the folder, sorted, hidden names included.
private func contents(_ path: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
}

// True when anything is at the path, a link included, without following it.
private func exists(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}

private func stage(_ files: ModuleFiles, _ support: TemporaryFolder) async throws -> String {
    try await InstallFolders.stage(files, id: files.manifest.id, in: support.url).get()
}

// A folder holding one file, outside Modules/installed, for a link to point at.
private func outsideFolder(_ name: String, in support: TemporaryFolder) throws -> String {
    let folder = support.appending(name)
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try Data("keep me".utf8).write(to: URL(filePath: "\(folder)/\(ModuleFolder.codeName)"))
    expectEqual(chmod(folder, 0o755), 0)
    return folder
}

@MainActor
@Suite("Install folders", .testTimeLimit)
struct InstallFoldersTests {
    @Test func stagingWritesBothFilesPrivately() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let files = try installFiles()
        let name = try await stage(files, support)
        expectEqual(name, String(files.manifestSha256.prefix(16)))
        expectEqual(name, InstallFolders.folderName(manifestSha256: files.manifestSha256))
        let installed = support.appending("Modules/installed")
        let folder = "\(installed)/demo/\(name)"
        for path in [installed, "\(installed)/demo", folder] {
            try expectEqual(mode(path), 0o700, "\(path)")
        }
        let written = [
            (ModuleFolder.manifestName, files.manifestBytes), (ModuleFolder.codeName, files.code),
        ]
        for (file, bytes) in written {
            let path = "\(folder)/\(file)"
            try expectEqual(mode(path), 0o600, "\(file)")
            try expectEqual(Data(contentsOf: URL(filePath: path)), bytes, "\(file)")
        }
        // The staging folder became the version folder, so nothing else is left beside it.
        expectEqual(contents("\(installed)/demo"), [name])
        expectEqual(contents(folder), [ModuleFolder.manifestName, ModuleFolder.codeName].sorted())
    }

    // A version that's already on disk with the same files stays as it is, while a folder at its
    // name whose module.js has changed since isn't that version, so a new copy is swapped in
    // and the changed one goes.
    @Test func aStageOfAVersionAlreadyThereKeepsIt() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let files = try installFiles()
        let name = try await stage(files, support)
        let idFolder = support.appending("Modules/installed/demo")
        let folder = "\(idFolder)/\(name)"
        var before = stat()
        expectEqual(lstat(folder, &before), 0)

        try await expectEqual(stage(files, support), name)
        var after = stat()
        expectEqual(lstat(folder, &after), 0)
        expectEqual(after.st_ino, before.st_ino)
        expectEqual(contents(idFolder), [name])

        let code = URL(filePath: "\(folder)/\(ModuleFolder.codeName)")
        try Data("globalThis.changed = true;\n".utf8).write(to: code)
        try await expectEqual(stage(files, support), name)
        try expectEqual(Data(contentsOf: code), files.code)
        expectEqual(contents(idFolder), [name])
        var swapped = stat()
        expectEqual(lstat(folder, &swapped), 0)
        #expect(swapped.st_ino != before.st_ino)
        try expectEqual(mode(folder), 0o700)
    }

    // A link or a plain file at the version's name isn't that version, even when the link points
    // at a folder holding the very same files, so the stage puts a real folder there in its place
    // and the folder the link pointed at keeps its files and its mode.
    @Test func aLinkOrAFileAtTheVersionsNameIsReplaced() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let files = try installFiles()
        let name = InstallFolders.folderName(manifestSha256: files.manifestSha256)
        let idFolder = support.appending("Modules/installed/demo")
        let folder = "\(idFolder)/\(name)"
        let outside = try outsideFolder("outside", in: support)
        let written = [
            (ModuleFolder.manifestName, files.manifestBytes), (ModuleFolder.codeName, files.code),
        ]
        for (file, bytes) in written { try bytes.write(to: URL(filePath: "\(outside)/\(file)")) }
        try FileManager.default.createDirectory(atPath: idFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: outside)

        try await expectEqual(stage(files, support), name)
        var info = stat()
        #expect(lstat(folder, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR)
        try expectEqual(mode(folder), 0o700)
        expectEqual(contents(idFolder), [name])
        try expectEqual(mode(outside), 0o755)
        for (file, bytes) in written {
            try expectEqual(Data(contentsOf: URL(filePath: "\(outside)/\(file)")), bytes, "\(file)")
        }

        try FileManager.default.removeItem(atPath: folder)
        try Data("not a folder".utf8).write(to: URL(filePath: folder))
        try await expectEqual(stage(files, support), name)
        #expect(lstat(folder, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR)
        expectEqual(contents(idFolder), [name])
        for (file, bytes) in written {
            try expectEqual(Data(contentsOf: URL(filePath: "\(folder)/\(file)")), bytes, "\(file)")
        }
    }

    // Bifrost died after writing 1.3.0's files but before the record named them, so the module
    // stays on 1.2.0 with 1.1.0 to go back to, and the new folder and a staging folder go.
    @Test func aCrashBeforeTheRecordKeepsTheOldVersion() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let (old, current, new) = (
            try installFiles("1.1.0"), try installFiles("1.2.0"), try installFiles("1.3.0")
        )
        let demo = installedModule(current, previous: old, source: try exampleSource())
        await ended(await openInstalledStore(support).replace([demo]))
        let kept = [try await stage(old, support), try await stage(current, support)]
        _ = try await stage(new, support)
        let idFolder = support.appending("Modules/installed/demo")
        let staging = "\(idFolder)/.staging-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: false)
        try Data("half a file".utf8).write(to: URL(filePath: "\(staging)/module.js"))

        let store = await openInstalledStore(support)
        expectEqual(store.modules, [demo])
        expectEqual(contents(idFolder), kept.sorted())
        let entry = demo.entry(support: support.url)
        let read = try await ModuleFolder.read(
            URL(filePath: entry.folder), limits: .standard, inventory: nil
        ).get()
        expectEqual(read.codeSha256, current.codeSha256)
    }

    // Bifrost died just after the record moved to 1.3.0, before anything else ran, so 1.3.0 runs
    // with 1.2.0 to go back to, and only 1.1.0, two updates old, goes.
    @Test func aCrashAfterTheRecordKeepsTheNewVersion() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let (oldest, old, current) = (
            try installFiles("1.1.0"), try installFiles("1.2.0"), try installFiles("1.3.0")
        )
        let demo = installedModule(current, previous: old, source: try exampleSource())
        await ended(await openInstalledStore(support).replace([demo]))
        _ = try await stage(oldest, support)
        let kept = [try await stage(old, support), try await stage(current, support)]

        let store = await openInstalledStore(support)
        expectEqual(store.modules, [demo])
        expectEqual(contents(support.appending("Modules/installed/demo")), kept.sorted())
    }

    // A module whose record is gone, from a Remove that didn't finish or a record that was never
    // saved, goes whole, with anything else under Modules/installed the record doesn't name.
    @Test func leftoversGoAtOpen() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let installed = support.appending("Modules/installed")
        _ = try await stage(try installFiles(id: "notes"), support)
        _ = await openInstalledStore(support)
        #expect(!exists(installed + "/notes"))

        let files = try installFiles()
        let demo = installedModule(files, source: try exampleSource())
        await ended(await openInstalledStore(support).replace([demo]))
        let name = try await stage(files, support)
        _ = try await stage(try installFiles(id: "notes"), support)
        try Data("stray".utf8).write(to: URL(filePath: "\(installed)/stray.txt"))
        try FileManager.default.createDirectory(
            atPath: "\(installed)/Not An ID", withIntermediateDirectories: false)
        try FileManager.default.createDirectory(
            atPath: "\(installed)/demo/not-a-version", withIntermediateDirectories: false)

        _ = await openInstalledStore(support)
        expectEqual(contents(installed), ["demo"])
        expectEqual(contents("\(installed)/demo"), [name])
    }

    // A link where a module's folder or a version folder should be goes as a link, and the
    // folder it points at keeps its files. A stage through such a link writes nothing outside.
    @Test func aLinkInPlaceOfAFolderGoesAsALink() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let installed = support.appending("Modules/installed")
        let source = try exampleSource()
        let demoFiles = try installFiles()
        let notesFiles = try installFiles(id: "notes")
        let modules = [
            installedModule(demoFiles, source: source),
            installedModule(notesFiles, source: source),
        ]
        await ended(await openInstalledStore(support).replace(modules))
        let outside = try outsideFolder("outside", in: support)
        let alsoOutside = try outsideFolder("also-outside", in: support)
        let notesName = InstallFolders.folderName(manifestSha256: notesFiles.manifestSha256)
        try FileManager.default.createDirectory(
            atPath: "\(installed)/notes", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: "\(installed)/demo", withDestinationPath: outside)
        try FileManager.default.createSymbolicLink(
            atPath: "\(installed)/notes/\(notesName)", withDestinationPath: alsoOutside)

        let staged = await InstallFolders.stage(demoFiles, id: "demo", in: support.url)
        expectEqual(staged, .failure(.couldntSave))
        expectEqual(contents(outside), [ModuleFolder.codeName])
        try expectEqual(mode(outside), 0o755)

        _ = await openInstalledStore(support)
        #expect(!exists("\(installed)/demo"))
        expectEqual(contents("\(installed)/notes"), [])
        for folder in [outside, alsoOutside] {
            expectEqual(contents(folder), [ModuleFolder.codeName], "\(folder)")
            let code = URL(filePath: "\(folder)/\(ModuleFolder.codeName)")
            try expectEqual(Data(contentsOf: code), Data("keep me".utf8), "\(folder)")
        }
    }

    // A link in place of Modules/installed itself sends nothing through: stage refuses, remove
    // deletes nothing, and the open takes the link away while the folder it points at, with a
    // module's folder of the same name inside, stays as it was.
    @Test func aLinkInPlaceOfInstalledGoesAsALink() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let outside = try outsideFolder("outside", in: support)
        let inner = try outsideFolder("outside/demo", in: support)
        let modules = support.appending("Modules")
        try FileManager.default.createDirectory(atPath: modules, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: "\(modules)/installed", withDestinationPath: outside)

        let staged = await InstallFolders.stage(try installFiles(), id: "demo", in: support.url)
        expectEqual(staged, .failure(.couldntSave))
        await InstallFolders.remove(id: "demo", in: support.url)
        _ = await openInstalledStore(support)
        #expect(!exists("\(modules)/installed"))
        expectEqual(contents(outside), ["demo", ModuleFolder.codeName].sorted())
        for folder in [outside, inner] {
            #expect(contents(folder).contains(ModuleFolder.codeName), "\(folder)")
            try expectEqual(mode(folder), 0o755, "\(folder)")
        }
    }

    // "../x" from Modules/installed would reach Modules/x, which stands in here for anything
    // outside. No call makes, writes or deletes a folder for an id Load wouldn't take, while
    // a real id's folders behave as normal around it.
    @Test func anIdThatIsntValidNamesNoFolder() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let files = try installFiles()
        let staged = await InstallFolders.stage(files, id: "../x", in: support.url)
        expectEqual(staged, .failure(.couldntSave))
        #expect(!exists(support.appending("Modules")))

        let outside = try outsideFolder("Modules/x", in: support)
        let name = try await stage(files, support)
        await InstallFolders.remove(id: "../x", in: support.url)
        await InstallFolders.tidy(keeping: ["../x": [name], "demo": [name]], in: support.url)
        expectEqual(contents(outside), [ModuleFolder.codeName])
        let installed = support.appending("Modules/installed")
        expectEqual(contents("\(installed)/demo"), [name])

        await InstallFolders.remove(id: "demo", in: support.url)
        expectEqual(contents(installed), [])
        expectEqual(contents(outside), [ModuleFolder.codeName])
    }
}
