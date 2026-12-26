import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Getting a module's two files from a release or a folder and checking them for an install.
// Releases come from a FakeCodeHost, which checks nothing itself, and folders sit in the test's
// own temporary folder. InstalledModulesTests builds its modules with the helpers here too.

// What a manifest says about its code's hash: module.js's own, nothing, or someone else's.
enum CodeHashField {
    case matching, missing, wrong
}

// The commit every scripted tag points at, and the scripted repo's numeric id.
let releaseCommit = String(repeating: "ab", count: 20)
let releaseRepoID = 1_296_269

// A module's two files as bytes. The code names the version, so each version has its own hashes.
// entries are permissions as JSON, after the ones asks gives, and fields are more of the
// manifest's top level, for what only a later SDK would write.
func moduleBytes(
    _ version: String = "1.2.0", id: String = "demo", name: String = "Demo",
    asks: [ModulePermission] = [], entries: [String] = [], hash: CodeHashField = .matching,
    requires: String? = nil, fields: String? = nil
) -> (manifest: Data, code: Data) {
    let code = Data("globalThis.version = \"\(version)\";\n".utf8)
    let hashField =
        switch hash {
        case .matching: #""codeSha256":"\#(ModuleCode.sha256(of: code))","#
        case .missing: ""
        case .wrong: #""codeSha256":"\#(String(repeating: "0", count: 64))","#
        }
    let asked = asks.map { #"{"id":"\#($0.rawValue)","reason":"To try it."}"# }
    let permissions = (asked + entries).joined(separator: ",")
    let requiresField = requires.map { #""requires":\#($0),"# } ?? ""
    let manifest =
        "{" + (fields.map { $0 + "," } ?? "") + hashField
        + #""framework":1,"id":"\#(id)","name":"\#(name)","#
        + #""panels":[{"id":"main","title":"Demo"}],"permissions":[\#(permissions)],"#
        + requiresField + #""version":"\#(version)"}"#
    return (Data(manifest.utf8), code)
}

func releaseRepo() throws -> GitHubRepo {
    try #require(GitHubRepo.parse("example-owner/demo-module"))
}

// Scripts the host's latest release with the two files listed under their own digests, the
// downloads giving served (the same bytes unless a test says otherwise), the tag's commit and the
// repo's id.
func scriptRelease(
    _ host: FakeCodeHost, tag: String = "v1.2.0", files: (manifest: Data, code: Data),
    served: (manifest: Data, code: Data)? = nil, notes: String = "Fixes the due date."
) throws {
    let version = try #require(ModuleVersion.fromTag(tag))
    host.release = .success(
        ReleaseInfo(
            tag: tag, version: version, notes: notes,
            manifest: ReleaseAsset(
                id: 1, name: ModuleFolder.manifestName, size: files.manifest.count,
                sha256: ModuleCode.sha256(of: files.manifest)),
            code: ReleaseAsset(
                id: 2, name: ModuleFolder.codeName, size: files.code.count,
                sha256: ModuleCode.sha256(of: files.code))))
    let served = served ?? files
    host.answer(download: .success(served.manifest), for: 1)
    host.answer(download: .success(served.code), for: 2)
    host.answer(commit: .success(releaseCommit), for: tag)
    host.answer(repoID: .success(releaseRepoID))
}

// Makes a module folder called name in the parent with the two files.
func installFolder(
    _ name: String, in parent: TemporaryFolder, bytes: (manifest: Data, code: Data)
) throws -> URL {
    let folder = URL(filePath: parent.appending(name), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try bytes.manifest.write(to: folder.appending(path: ModuleFolder.manifestName))
    try bytes.code.write(to: folder.appending(path: ModuleFolder.codeName))
    return folder
}

private func installer(_ host: FakeCodeHost, limits: InstallLimits = .standard)
    -> ModuleInstaller
{
    ModuleInstaller(host: host, limits: limits, moduleLimits: .standard)
}

private func refusal(_ result: Result<PreparedInstall, InstallRefusal>) -> InstallRefusal? {
    guard case .failure(let refusal) = result else { return nil }
    return refusal
}

private func askedForACommit(_ host: FakeCodeHost) -> Bool {
    host.calls.contains { if case .commit = $0 { true } else { false } }
}

@Suite("Module installer", .testTimeLimit)
struct ModuleInstallerTests {
    // The prepared install holds the release's exact bytes, its tag, the commit the tag points
    // at, the repo's id and its notes, and the dialog hears each step as it starts.
    @Test func aReleaseInstallsItsTwoFiles() async throws {
        let host = FakeCodeHost()
        let bytes = moduleBytes(asks: [.notify])
        try scriptRelease(host, files: bytes)
        let steps = Recorder<ReleaseStep>()
        let prepared = try await installer(host)
            .fromRelease(try releaseRepo(), progress: { steps.record($0) }).get()
        expectEqual(prepared.files.manifestBytes, bytes.manifest)
        expectEqual(prepared.files.code, bytes.code)
        expectEqual(prepared.files.codeSha256, ModuleCode.sha256(of: bytes.code))
        expectEqual(prepared.files.manifest.version, ModuleVersion.parse("1.2.0"))
        expectEqual(prepared.files.manifest.permissions.map(\.permission), [.notify])
        expectEqual(prepared.source, .github(try releaseRepo()))
        expectEqual(prepared.tag, "v1.2.0")
        #expect(prepared.commit == releaseCommit && prepared.repoID == releaseRepoID)
        expectEqual(prepared.notes, "Fixes the due date.")
        expectEqual(steps.values, [.lookingForRelease, .downloading])
    }

    // RF1: the installer holds each download to its digest itself, so bytes that don't match
    // never get as far as the commit, let alone the disk.
    @Test func aDownloadThatDoesntMatchItsDigestInstallsNothing() async throws {
        let bytes = moduleBytes()
        let other = moduleBytes("9.9.9")
        let rows: [(String, (manifest: Data, code: Data))] = [
            ("manifest", (other.manifest, bytes.code)), ("code", (bytes.manifest, other.code)),
        ]
        for (name, served) in rows {
            let host = FakeCodeHost()
            try scriptRelease(host, files: bytes, served: served)
            let result = await installer(host).fromRelease(try releaseRepo())
            expectEqual(refusal(result), .release(.checksumMismatch), "\(name)")
            #expect(!askedForACommit(host), "\(name)")
        }
    }

    // A download that comes back bigger than its cap is refused however GitHub listed it.
    @Test func aDownloadOverItsCapIsRefused() async throws {
        let host = FakeCodeHost()
        let bytes = moduleBytes()
        try scriptRelease(host, files: bytes)
        var limits = InstallLimits.standard
        limits.codeBytes = bytes.code.count - 1
        let result = await installer(host, limits: limits).fromRelease(try releaseRepo())
        expectEqual(refusal(result), .release(.tooLarge))
    }

    @Test func aManifestWithoutACodeHashIsRefused() async throws {
        let host = FakeCodeHost()
        let bytes = moduleBytes(hash: .missing)
        try scriptRelease(host, files: bytes)
        expectEqual(refusal(await installer(host).fromRelease(try releaseRepo())), .needsCodeHash)
        #expect(!askedForACommit(host))

        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder("demo", in: parent, bytes: bytes)
        expectEqual(refusal(await installer(host).fromFolder(folder)), .needsCodeHash)
    }

    @Test func aCodeThatDoesntMatchTheManifestIsRefused() async throws {
        let host = FakeCodeHost()
        let bytes = moduleBytes(hash: .wrong)
        try scriptRelease(host, files: bytes)
        let result = await installer(host).fromRelease(try releaseRepo())
        expectEqual(refusal(result), .load(.codeHashMismatch))

        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder("demo", in: parent, bytes: bytes)
        expectEqual(refusal(await installer(host).fromFolder(folder)), .load(.codeHashMismatch))
    }

    @Test func aTagThatIsntTheVersionIsRefused() async throws {
        let host = FakeCodeHost()
        try scriptRelease(host, tag: "v1.2.0", files: moduleBytes("1.3.0"))
        let result = await installer(host).fromRelease(try releaseRepo())
        expectEqual(refusal(result), .tagNotVersion(tag: "v1.2.0", version: "1.3.0"))
        expectEqual(
            refusal(result)?.text,
            "The release tag v1.2.0 doesn't match the module's version, 1.3.0.")
        #expect(!askedForACommit(host))
    }

    // M4: a release or folder that's broken in itself says so before anything about its requires,
    // as Go back does, so a manifest with no codeSha256 or a tag that isn't the manifest's version
    // is refused for that, even when this build couldn't run the module either. One that passes
    // its own checks is then refused for its requires, still before the commit is asked for.
    @Test func aBrokenReleaseOrFolderSaysSoBeforeItsRequires() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let rows: [(String, String, (manifest: Data, code: Data), InstallRefusal)] = [
            (
                "no code hash", "v1.2.0", moduleBytes(hash: .missing, requires: laterRequires),
                .needsCodeHash
            ),
            (
                "a tag that isn't the version", "v1.4.0",
                moduleBytes("1.3.0", requires: laterRequires),
                .tagNotVersion(tag: "v1.4.0", version: "1.3.0")
            ),
        ]
        for (label, tag, bytes, expected) in rows {
            let host = FakeCodeHost()
            try scriptRelease(host, tag: tag, files: bytes)
            let result = await installer(host).fromRelease(try releaseRepo())
            expectEqual(refusal(result), expected, "\(label)")
            #expect(!askedForACommit(host), "\(label)")
        }
        let noHash = try installFolder(
            "no-hash", in: parent, bytes: moduleBytes(hash: .missing, requires: laterRequires))
        expectEqual(refusal(await installer(FakeCodeHost()).fromFolder(noHash)), .needsCodeHash)

        let bytes = moduleBytes(requires: laterRequires)
        let host = FakeCodeHost()
        try scriptRelease(host, files: bytes)
        let fromRelease = refusal(await installer(host).fromRelease(try releaseRepo()))
        guard case .load(.needsNewerBifrost(let incompatibility))? = fromRelease else {
            Issue.record("Not refused for its requires: \(String(describing: fromRelease))")
            return
        }
        expectEqual(incompatibility.version.text, "1.2.0")
        #expect(!askedForACommit(host))
        let folder = try installFolder("later", in: parent, bytes: bytes)
        expectEqual(refusal(await installer(host).fromFolder(folder)), fromRelease)
    }

    // The commit is only asked for once both files have passed, and for the release's own tag,
    // and a refusal there is the install's.
    @Test func theCommitIsAskedForTheTag() async throws {
        let host = FakeCodeHost()
        let repo = try releaseRepo()
        try scriptRelease(host, files: moduleBytes())
        await expectEqual(installer(host).fromRelease(repo).map(\.commit), .success(releaseCommit))
        let limits = InstallLimits.standard
        expectEqual(
            host.calls,
            [
                .latestRelease(repo), .repoID(repo),
                .download(assetID: 1, repo: repo, limit: limits.manifestBytes),
                .download(assetID: 2, repo: repo, limit: limits.codeBytes),
                .commit(tag: "v1.2.0", repo: repo),
            ])

        host.answer(commit: .failure(.rateLimited), for: "v1.2.0")
        expectEqual(refusal(await installer(host).fromRelease(repo)), .release(.rateLimited))
    }

    // A folder install reads the folder itself, keeps its path as the source, and has no tag,
    // commit, repo id or notes. Nothing reaches the code host.
    @Test func aFolderInstallReadsTheFolder() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let bytes = moduleBytes("0.4.0", id: "tasks")
        let folder = try installFolder("tasks-module", in: parent, bytes: bytes)
        let host = FakeCodeHost()
        let prepared = try await installer(host).fromFolder(folder).get()
        expectEqual(prepared.files.manifestBytes, bytes.manifest)
        expectEqual(prepared.files.code, bytes.code)
        expectEqual(prepared.files.manifest.id, "tasks")
        expectEqual(prepared.source, .folder(path: parent.appending("tasks-module")))
        #expect(prepared.tag == nil && prepared.commit == nil && prepared.notes == "")
        #expect(prepared.repoID == nil && host.calls == [])
    }

    // Either file as a link is refused, wherever the link points.
    @Test func aLinkedFolderFileIsRefused() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let bytes = moduleBytes()
        let outside = try installFolder("outside", in: parent, bytes: bytes)
        for name in [ModuleFolder.manifestName, ModuleFolder.codeName] {
            let folder = try installFolder("linked-\(name)", in: parent, bytes: bytes)
            let file = folder.appending(path: name).path(percentEncoded: false)
            try FileManager.default.removeItem(atPath: file)
            try FileManager.default.createSymbolicLink(
                atPath: file,
                withDestinationPath: outside.appending(path: name).path(percentEncoded: false))
            let result = await installer(FakeCodeHost()).fromFolder(folder)
            expectEqual(refusal(result), .load(.linked), "\(name)")
        }
    }

    // R9: a cancelled install, or a Load check that was cancelled, says nothing.
    @Test func eachRefusalHasItsText() {
        let rows: [(InstallRefusal, String?)] = [
            (.load(.linked), LoadRefusal.linked.text),
            (.release(.noRelease), ReleaseRefusal.noRelease.text),
            (
                .needsCodeHash,
                "bifrost-module.json needs codeSha256, the SHA-256 of module.js, before it can be "
                    + "installed."
            ),
            (.alreadyInstalled("demo"), "A module with the id demo is already installed."),
            (.notAllowed, "This module wasn't installed, as you didn't allow it."),
            (.couldntSave, "Bifrost couldn't save this module's files."),
            (
                .notNewer(new: "1.2.0", installed: "1.3.0"),
                "1.2.0 isn't newer than 1.3.0, so there's nothing to update."
            ),
            (
                .tagMoved("v1.2.0"),
                "The tag v1.2.0 now points to a different commit, so Bifrost won't use it."
            ),
            (
                .filesChanged("v1.2.0"),
                "The files of v1.2.0 have changed since you installed it, so Bifrost won't use "
                    + "them."
            ),
            (
                .load(.filesChanged),
                "This module's files changed on disk after you installed it, so Bifrost won't "
                    + "run them. Remove it and install it again."
            ),
            (
                .differentID("other"),
                "This version has a different id, other, so it can't update this module."
            ),
            (.cancelled, nil),
            (.load(.cancelled), nil),
        ]
        for (refusal, text) in rows {
            expectEqual(refusal.text, text, "\(refusal)")
        }
    }
}
