import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Loading a module from a folder in Developer mode. Every module folder is made inside the
// test's own temporary folder.

private let goodManifest = #"{"framework":1,"id":"ideas","name":"Ideas","#
    + #""panels":[{"id":"main","title":"Ideas"}],"version":"1.0.0"}"#
private let goodCode = Data("globalThis.ready = true;\n".utf8)
private let ideas = ModuleManifest(
    id: "ideas", name: "Ideas", framework: 1, panels: [ModulePanel(id: "main", title: "Ideas")],
    version: ModuleVersion.parse("1.0.0") ?? .zero)

// Makes a module folder called name in the test's folder with the files given, and leaves a
// file out when it's nil.
private func moduleFolder(
    _ name: String, in parent: TemporaryFolder, manifest: String? = goodManifest,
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

private func load(_ folder: URL) async -> Result<DevModule, LoadRefusal> {
    await DevFolder.load(folder, limits: .standard, inventory: .current)
}

@Suite("Dev folder", .testTimeLimit)
struct DevFolderTests {
    @Test func aGoodFolderLoads() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent)
        let expected = DevModule(
            manifest: ideas, folder: parent.appending("ideas"),
            sha256: ModuleCode.sha256(of: goodCode))
        await expectEqual(load(folder), .success(expected))
    }

    @Test func eachBadFolderIsRefused() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let tooLarge = Data(repeating: UInt8(ascii: "a"), count: 4 * 1_048_576 + 1)
        let zeros = String(repeating: "0", count: 64)
        let wrongHash = String(goodManifest.dropLast()) + #","codeSha256":""# + zeros + #""}"#
        let rows: [(String, String?, Data?, LoadRefusal)] = [
            ("no manifest", nil, goodCode, .noManifest),
            ("no module.js", goodManifest, nil, .noCode),
            ("manifest not JSON", "{", goodCode, .manifest(.notJSON)),
            ("bad id", goodManifest.replacing(#""ideas""#, with: #""Ideas""#), goodCode,
             .manifest(.badID)),
            ("bad name", goodManifest.replacing(#""Ideas","panels""#, with: #""","panels""#),
             goodCode, .manifest(.badName)),
            ("bad panels", goodManifest.replacing(#""main""#, with: #""Main""#), goodCode,
             .manifest(.badPanels)),
            ("newer framework", goodManifest.replacing(#""framework":1"#, with: #""framework":2"#),
             goodCode, .manifest(.newerFramework)),
            ("older framework", goodManifest.replacing(#""framework":1"#, with: #""framework":0"#),
             goodCode, .manifest(.olderFramework)),
            ("module.js of 4 MiB and a byte", goodManifest, tooLarge, .codeTooLarge),
            ("a code hash that doesn't match", wrongHash, goodCode, .codeHashMismatch),
        ]
        for (index, (name, manifest, code, refusal)) in rows.enumerated() {
            let folder = try moduleFolder("m\(index)", in: parent, manifest: manifest, code: code)
            #expect(await load(folder) == .failure(refusal), "\(name)")
        }
    }

    // A manifest whose requires this build can't meet is refused once the files themselves have
    // passed, with what it needs, and an inventory that meets it loads the same folder.
    @Test func aRequirementThisBuildCantMeetIsRefused() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let manifest = String(goodManifest.dropLast()) + #","requires":\#(laterRequires)}"#
        let folder = try moduleFolder("ideas", in: parent, manifest: manifest)
        guard case .failure(.needsNewerBifrost(let incompatibility)) = await load(folder) else {
            Issue.record("The load wasn't refused for its requires")
            return
        }
        #expect(incompatibility.id == "ideas" && incompatibility.version.text == "1.0.0")
        let slack = UnmetRequirement(capability: "slack", needs: slackLater, has: slackNow)
        #expect(incompatibility.unmet == [slack])
        let later = await DevFolder.load(folder, limits: .standard, inventory: laterInventory)
        #expect((try? later.get())?.manifest.requires == ["slack": slackLater])
        // A broken pair says what's broken first.
        let wrong = String(manifest.dropLast()) + #","codeSha256":""#
            + String(repeating: "0", count: 64) + #""}"#
        let broken = try moduleFolder("broken", in: parent, manifest: wrong)
        #expect(await load(broken) == .failure(.codeHashMismatch))
    }

    // A FIFO named module.js mustn't hold the load, and a folder Bifrost can't list is unreadable
    // rather than gone.
    @Test func aFileThatIsntPlainOrAFolderBifrostCantReadIsUnreadable() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let fifo = try moduleFolder("fifo", in: parent, code: nil)
        let pipe = fifo.appending(path: ModuleFolder.codeName).path(percentEncoded: false)
        #expect(mkfifo(pipe, 0o600) == 0)
        #expect(await load(fifo) == .failure(.unreadable))
        let locked = try moduleFolder("locked", in: parent)
        let path = locked.path(percentEncoded: false)
        #expect(chmod(path, 0) == 0)
        defer { chmod(path, 0o700) }
        #expect(await load(locked) == .failure(.unreadable))
    }

    @Test func codeThatIsntUTF8IsRefused() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent, code: Data([0xFF, 0xFE, 0x00]))
        #expect(await load(folder) == .failure(.codeNotText))
    }

    @Test func emptyCodeIsRefused() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent, code: Data())
        #expect(await load(folder) == .failure(.codeEmpty))
    }

    // A start reads the rebuilt bytes but keeps Load's hash, so the runtime refuses them until
    // the module is loaded again.
    @Test func aRebuiltFileKeepsTheRecordedHash() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent)
        let module = try await load(folder).get()
        let rebuilt = Data("globalThis.ready = false;\n".utf8)
        try rebuilt.write(to: folder.appending(path: ModuleFolder.codeName))
        let code = try await ModuleFolder.code(of: module.entry, limits: .standard).get()
        #expect(code.bytes == rebuilt)
        #expect(code.sha256 == ModuleCode.sha256(of: goodCode))
        #expect(ModuleCode.sha256(of: code.bytes) != code.sha256)
    }

    // A start opens module.js the way Load does, so a file swapped for a link since Load is
    // refused rather than followed.
    @Test func aStartRefusesALinkedCode() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent)
        let module = try await load(folder).get()
        let outside = parent.appending("outside.js")
        try goodCode.write(to: URL(filePath: outside))
        let code = folder.appending(path: ModuleFolder.codeName)
        try FileManager.default.removeItem(at: code)
        try FileManager.default.createSymbolicLink(
            atPath: code.path(percentEncoded: false), withDestinationPath: outside)
        #expect(
            await ModuleFolder.code(of: module.entry, limits: .standard).map(\.bytes)
                == .failure(.linked))
    }

    @Test func aMissingFolderIsFolderGone() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try moduleFolder("ideas", in: parent)
        let module = try await load(folder).get()
        try FileManager.default.removeItem(at: folder)
        #expect(await load(folder) == .failure(.folderGone))
        #expect(
            await ModuleFolder.code(of: module.entry, limits: .standard).map(\.bytes)
                == .failure(.folderGone))
    }

    @Test func eachRefusalHasItsText() {
        let rows: [(LoadRefusal, String)] = [
            (.noManifest, "That folder has no bifrost-module.json."),
            (.noCode, "That folder has no module.js."),
            (.manifest(.notJSON), "bifrost-module.json isn't valid JSON."),
            (
                .manifest(.badID),
                "bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and "
                    + "hyphens, starting with a letter."
            ),
            (
                .manifest(.badName),
                "bifrost-module.json needs a name of 1 to 40 characters, with no hidden "
                    + "characters."
            ),
            (
                .manifest(.badPanels),
                "bifrost-module.json needs one to eight panels, each with its own id of 1 to 30 "
                    + "lower-case letters, digits and hyphens, and a title of 1 to 40 characters."
            ),
            (.manifest(.newerFramework), "This module needs a newer version of Bifrost."),
            (.manifest(.olderFramework), "This module was built for an older version of Bifrost."),
            (.codeTooLarge, "module.js is bigger than 4 MB."),
            (.codeNotText, "module.js isn't UTF-8 text."),
            (.codeEmpty, "module.js is empty."),
            (.duplicate("ideas"), "A module with the id ideas is already loaded."),
            (.unreadable, "Bifrost couldn't read that folder."),
            (.folderGone, "Bifrost couldn't find this module's folder."),
            (
                .linked,
                "bifrost-module.json and module.js have to be plain files in the folder, not "
                    + "links."
            ),
            (.codeHashMismatch, "module.js doesn't match the codeSha256 in bifrost-module.json."),
        ]
        for (refusal, text) in rows { #expect(refusal.text == text) }
    }
}
