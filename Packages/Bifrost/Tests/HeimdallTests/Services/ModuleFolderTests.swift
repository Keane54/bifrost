import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Reading a module's two files from a folder, and checking a pair of them however they arrived.
// Every folder is made inside the test's own temporary folder.

private let goodCode = Data("globalThis.ready = true;\n".utf8)
private let rebuiltCode = Data("globalThis.ready = false;\n".utf8)
// The SHA-256 of goodCode and of hashedManifest's exact bytes, worked out with shasum -a 256
// rather than by the code under test.
private let codeHash = "eb8a1aae8b074d62da67fc575e9d4a4139d952f6e362295e9c19c07553634769"
private let manifestHash = "98e4b072841eb603a517d7ea0cd87e261ac7873b4e08f907804a480771220638"
// A manifest that gives goodCode's hash, laid out with spaces and line breaks, so the hash of the
// manifest written out again would differ from the hash of the bytes as read.
private let hashedManifest =
    #"{ "framework": 1, "id": "ideas", "name": "Ideas","# + "\n"
    + #"  "panels": [{"id": "main", "title": "Ideas"}], "version": "1.0.0","# + "\n"
    + #"  "codeSha256": ""# + codeHash + #"" }"# + "\n"
private let plainManifest = #"{"framework":1,"id":"ideas","name":"Ideas","#
    + #""panels":[{"id":"main","title":"Ideas"}],"version":"1.0.0"}"#

private func ideas(codeSha256: String?) -> ModuleManifest {
    ModuleManifest(
        id: "ideas", name: "Ideas", framework: 1,
        panels: [ModulePanel(id: "main", title: "Ideas")],
        version: ModuleVersion.parse("1.0.0") ?? .zero, codeSha256: codeSha256)
}

// Makes a module folder called name in the test's folder with the files given, and leaves a
// file out when it's nil.
private func moduleFolder(
    _ name: String, in parent: TemporaryFolder, manifest: String? = hashedManifest,
    code: Data? = goodCode
) throws -> URL {
    let folder = URL(filePath: parent.appending(name), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    if let manifest {
        try Data(manifest.utf8).write(to: folder.appending(path: ModuleFolder.manifestName))
    }
    if let code { try code.write(to: folder.appending(path: ModuleFolder.codeName)) }
    return folder
}

// Puts a symbolic link called name in the folder, pointing at target.
private func link(_ name: String, in folder: URL, to target: String) throws {
    try FileManager.default.createSymbolicLink(
        atPath: folder.appending(path: name).path(percentEncoded: false),
        withDestinationPath: target)
}

// True when the result holds these bytes anywhere it keeps a file's content.
private func holds(_ result: Result<ModuleFiles, LoadRefusal>, _ bytes: Data) -> Bool {
    guard case .success(let files) = result else { return false }
    return files.code.range(of: bytes) != nil || files.manifestBytes.range(of: bytes) != nil
}

private func read(_ folder: URL) async -> Result<ModuleFiles, LoadRefusal> {
    await ModuleFolder.read(folder, limits: .standard, inventory: .current)
}

@Suite("Module folder", .testTimeLimit)
struct ModuleFolderTests {
    @Test func bothHashesAreRecorded() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let files = try await read(moduleFolder("ideas", in: parent)).get()
        expectEqual(files.manifestSha256, manifestHash)
        expectEqual(files.codeSha256, codeHash)
        expectEqual(files.manifestBytes, Data(hashedManifest.utf8))
        expectEqual(files.code, goodCode)
        expectEqual(files.manifest, ideas(codeSha256: codeHash))
    }

    // Each file outside the module's folder would load if a link to it were followed, and a link
    // to a file inside the folder is refused all the same. So is a link to nothing, as an author's
    // module.js -> dist/module.js is once dist is cleaned, which is still a link, not a missing
    // file.
    @Test func aLinkedFileIsRefused() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let outsideCode = Data("globalThis.outside = true;\n".utf8)
        let outsideManifest = Data(plainManifest.replacing("Ideas", with: "Outside").utf8)
        try outsideCode.write(to: parent.url.appending(path: "outside.js"))
        try outsideManifest.write(to: parent.url.appending(path: "outside.json"))
        let linkedCode = try moduleFolder("code", in: parent, manifest: plainManifest, code: nil)
        try link(ModuleFolder.codeName, in: linkedCode, to: parent.appending("outside.js"))
        let linkedManifest = try moduleFolder("manifest", in: parent, manifest: nil)
        try link(
            ModuleFolder.manifestName, in: linkedManifest, to: parent.appending("outside.json"))
        let inside = try moduleFolder("inside", in: parent, code: nil)
        try goodCode.write(to: inside.appending(path: "real.js"))
        try link(ModuleFolder.codeName, in: inside, to: "real.js")
        let dangling = try moduleFolder("dangling", in: parent, code: nil)
        try link(ModuleFolder.codeName, in: dangling, to: "dist/module.js")
        for folder in [linkedCode, linkedManifest, inside, dangling] {
            let result = await read(folder)
            expectEqual(result, .failure(.linked), "\(folder.lastPathComponent)")
            #expect(!holds(result, outsideCode), "\(folder.lastPathComponent)")
            #expect(!holds(result, outsideManifest), "\(folder.lastPathComponent)")
        }
    }

    // Only the two files can't be links, as a user's ~/dev often sits behind one.
    @Test func aFolderBehindALinkReads() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let real = try moduleFolder("real", in: parent)
        try link("dev", in: parent.url, to: real.path(percentEncoded: false))
        let files = try await read(parent.url.appending(path: "dev")).get()
        expectEqual(files.codeSha256, codeHash)
    }

    @Test func aCodeHashThatDoesntMatchIsRefused() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent, code: rebuiltCode)
        await expectEqual(read(folder), .failure(.codeHashMismatch))
    }

    @Test func noCodeHashIsFineForAFolder() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent, manifest: plainManifest)
        let files = try await read(folder).get()
        expectEqual(files.manifest, ideas(codeSha256: nil))
        expectEqual(files.codeSha256, codeHash)
    }

    // A download goes through check alone, so for the same bytes it has to give what a folder
    // read gives, the caps included.
    @Test func checkGivesWhatReadGives() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let hugeManifest = plainManifest + String(repeating: " ", count: 1_048_576)
        let hugeCode = Data(repeating: UInt8(ascii: "a"), count: 4 * 1_048_576 + 1)
        let rows: [(String, String, Data, Bool)] = [
            ("with a code hash", hashedManifest, goodCode, true),
            ("with no code hash", plainManifest, goodCode, true),
            ("a code hash that doesn't match", hashedManifest, rebuiltCode, false),
            ("empty code", plainManifest, Data(), false),
            ("code that isn't UTF-8", plainManifest, Data([0xFF, 0xFE, 0x00]), false),
            ("manifest not JSON", "{", goodCode, false),
            ("manifest over 1 MiB", hugeManifest, goodCode, false),
            ("module.js of 4 MiB and a byte", plainManifest, hugeCode, false),
        ]
        for (index, (name, manifest, code, passes)) in rows.enumerated() {
            let folder = try moduleFolder("m\(index)", in: parent, manifest: manifest, code: code)
            let checked = ModuleFolder.check(
                manifest: Data(manifest.utf8), code: code, limits: .standard, inventory: .current)
            await expectEqual(read(folder), checked, "\(name)")
            expectEqual(((try? checked.get()) != nil), passes, "\(name)")
        }
    }

    // An installed module's files are a copy that should never change, so a start reads both and
    // each has to hash to what its record keeps. An edited byte in either, even one the manifest's
    // own checks would pass, a file or the folder that's gone, a link in a file's place or a
    // record that pins other bytes all give filesChanged, with no code to run. A dev module's
    // start reads module.js alone and keeps Load's hash (DevFolderTests).
    @Test func aStartChecksBothHashesForAnInstalledEntry() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        func installed(_ folder: URL, code: String = codeHash) -> ModuleEntry {
            ModuleEntry(
                manifest: ideas(codeSha256: codeHash), folder: ModuleFolder.path(of: folder),
                codeSha256: code, manifestSha256: manifestHash,
                origin: .installed(.folder(path: "/Users/test/ideas")))
        }
        func start(_ entry: ModuleEntry) async -> Result<Data, LoadRefusal> {
            await ModuleFolder.code(of: entry, limits: .standard).map(\.bytes)
        }
        let good = try moduleFolder("good", in: parent)
        let code = try await ModuleFolder.code(of: installed(good), limits: .standard).get()
        #expect(code.bytes == goodCode && code.sha256 == codeHash)
        let otherCode = installed(good, code: ModuleCode.sha256(of: rebuiltCode))
        await expectEqual(start(otherCode), .failure(.filesChanged))

        let rows: [(String, String?, Data?)] = [
            ("a byte changed in module.js", hashedManifest, rebuiltCode),
            ("a byte changed in the manifest", hashedManifest + " ", goodCode),
            ("no codeSha256 in the manifest", plainManifest, goodCode),
            ("no module.js", hashedManifest, nil),
            ("no manifest", nil, goodCode),
        ]
        for (index, (name, manifest, code)) in rows.enumerated() {
            let folder = try moduleFolder("m\(index)", in: parent, manifest: manifest, code: code)
            await expectEqual(start(installed(folder)), .failure(.filesChanged), "\(name)")
        }

        let linked = try moduleFolder("linked", in: parent, code: nil)
        let outside = parent.appending("outside.js")
        try goodCode.write(to: URL(filePath: outside))
        try link(ModuleFolder.codeName, in: linked, to: outside)
        await expectEqual(start(installed(linked)), .failure(.filesChanged))

        let gone = try moduleFolder("gone", in: parent)
        try FileManager.default.removeItem(at: gone)
        await expectEqual(start(installed(gone)), .failure(.filesChanged))
    }

    // An installed copy named like a side bar button before that rule came in still starts, as
    // a start reads the manifest Bifrost already keeps, while a Load or an update reading the
    // same files refuses it (user decision, 2026-12-09).
    @Test func anInstalledModuleWithASideBarNameStillStarts() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let manifest =
            #"{"codeSha256":"\#(codeHash)","framework":1,"id":"ideas","name":"Settings","#
            + #""panels":[{"id":"main","title":"Settings"}],"version":"1.0.0"}"#
        let folder = try moduleFolder("settings", in: parent, manifest: manifest)
        await expectEqual(read(folder), .failure(.manifest(.reservedName("Settings"))))
        let entry = ModuleEntry(
            manifest: ModuleManifest(
                id: "ideas", name: "Settings", framework: 1,
                panels: [ModulePanel(id: "main", title: "Settings")],
                version: ModuleVersion.parse("1.0.0") ?? .zero, codeSha256: codeHash),
            folder: ModuleFolder.path(of: folder), codeSha256: codeHash,
            manifestSha256: ModuleCode.sha256(of: Data(manifest.utf8)),
            origin: .installed(.folder(path: "/Users/test/ideas")))
        let code = try await ModuleFolder.code(of: entry, limits: .standard).get()
        #expect(code.bytes == goodCode && code.sha256 == codeHash)
    }
}
