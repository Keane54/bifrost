import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Installs, updates and goings back of modules only a later Bifrost knows all of, on
// InstallRig's real store and version folders with a scripted code host.

// A permission no Bifrost has, which a later one might.
let laterPermission = "calendar-read"

func laterEntry(optional: Bool = false, id: String = laterPermission) -> String {
    #"{"id":"\#(id)","reason":"Shows today's meetings.""#
        + (optional ? #","optional":true}"# : "}")
}

let laterLine = "Asks for calendar-read (unavailable)."
let laterOptionalLine =
    "demo: calendar-read is optional and isn't available in this version."

// Files as a later Bifrost, which knows the permission, would have checked them for an install.
func preparedByALaterBifrost(_ version: String = "1.2.0") throws -> PreparedInstall {
    let bytes = moduleBytes(version, entries: [laterEntry()])
    let files = try ModuleFolder.check(
        manifest: bytes.manifest, code: bytes.code, limits: .standard, inventory: nil
    ).get()
    return PreparedInstall(
        files: files, source: try exampleSource(), tag: "v\(version)", commit: releaseCommit,
        repoID: releaseRepoID, notes: "")
}

@MainActor
@Suite("Modules from a later Bifrost", .testTimeLimit, .waitsForCleanup)
struct LaterModulesTests {
    // A permission the module can't do without that this Bifrost doesn't know refuses the install
    // as incompatible, though its requires says nothing of it, from a folder and from a release,
    // with nothing asked or written.
    @Test func unknownRequiredPermissionWithoutRequiresIsIncompatible() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let bytes = moduleBytes(entries: [laterEntry()])
        let folder = try installFolder("demo", in: parent, bytes: bytes)
        let expected = Incompatibility(
            id: "demo", version: try #require(ModuleVersion.parse("1.2.0")), unmet: [],
            permissions: [laterPermission])
        await expectEqual(
            rig.installed.installFromFolder(folder), .load(.needsNewerBifrost(expected)))
        try scriptRelease(rig.host, files: bytes)
        let release = await rig.installed.prepareFromRelease("example-owner/demo-module")
        expectEqual(release, .failure(.load(.needsNewerBifrost(expected))))
        #expect(rig.core.desk.current == nil && rig.installedFolders.isEmpty)
        let line = "demo 1.2.0 incompatible. \(laterLine)"
        expectEqual(rig.log.values, [line, line])
    }

    // F1: an update this build can't run, for a permission it doesn't know or for a new key with
    // an unmet requirement, is downloaded once. The checks after it keep it refused rather than
    // offering it again, and the version that runs keeps its files, record and grants.
    @Test(arguments: [true, false])
    func anIncompatibleUpdateIsDownloadedOnce(permission: Bool) async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let before = try #require(rig.demo)
        let folders = rig.versionFolders()
        let bytes =
            permission
            ? moduleBytes("1.3.0", asks: [.notify], entries: [laterEntry()])
            : moduleBytes("1.3.0", requires: laterRequires, fields: #""theme":"dark""#)
        try scriptRelease(rig.host, tag: "v1.3.0", files: bytes)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))
        let refusal = try #require(await rig.unasked(rig.updating()))
        expectEqual(refusal.text, "1.3.0 is incompatible. Keeping 1.2.0.")
        let downloads = rig.downloads
        expectEqual(downloads, 2)
        for _ in 1...3 { await rig.installed.checkForUpdates() }
        expectEqual(rig.downloads, downloads)
        expectEqual(rig.installed.updates["demo"], .refused(refusal))
        expectEqual(rig.log.values.filter { $0.hasPrefix("demo 1.3.0 incompatible.") }.count, 1)
        #expect(rig.demo == before && rig.versionFolders() == folders)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
    }

    // Files that aren't the ones the release or its manifest names are refused for that, before
    // anything says they're incompatible.
    @Test func aChangedDownloadIsNeverCalledIncompatible() async throws {
        let host = FakeCodeHost()
        let repo = try releaseRepo()
        let installer = ModuleInstaller(host: host, limits: .standard, moduleLimits: .standard)
        for fields in [nil, #""theme":"dark""#] {
            let bytes = moduleBytes(
                entries: [laterEntry()], requires: laterRequires, fields: fields)
            let changed = Data("globalThis.version = \"9.9.9\";\n".utf8)
            try scriptRelease(host, files: bytes, served: (bytes.manifest, changed))
            await expectEqual(installer.fromRelease(repo), .failure(.release(.checksumMismatch)))
            // The release's own digest is right, but the manifest names other code.
            try scriptRelease(host, files: (bytes.manifest, changed))
            await expectEqual(installer.fromRelease(repo), .failure(.load(.codeHashMismatch)))
            let unhashed = moduleBytes(
                entries: [laterEntry()], hash: .missing, requires: laterRequires, fields: fields)
            try scriptRelease(host, files: unhashed)
            await expectEqual(installer.fromRelease(repo), .failure(.needsCodeHash))
            try scriptRelease(host, tag: "v1.4.0", files: bytes)
            await expectEqual(
                installer.fromRelease(repo),
                .failure(.tagNotVersion(tag: "v1.4.0", version: "1.2.0")))
        }
    }

    // An optional permission this build doesn't know is nothing to ask about, so the module goes
    // in and the Event log names it, once for each version that brings it.
    @Test func anUnknownOptionalPermissionInstalls() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let bytes = moduleBytes("1.2.0", asks: [.notify], entries: [laterEntry(optional: true)])
        try scriptRelease(rig.host, files: bytes)
        let files = try await rig.installed.prepareFromRelease("example-owner/demo-module").get()
        let install = rig.installing(files)
        let approval = try #require(await rig.approval())
        expectEqual(approval.permissions.map(\.permission), [.notify])
        #expect(rig.answer(true))
        #expect(await ended(install) == nil)
        expectEqual(rig.log.values.filter { $0 == laterOptionalLine }.count, 1)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        let next = moduleBytes("1.3.0", asks: [.notify], entries: [laterEntry(optional: true)])
        try scriptRelease(rig.host, tag: "v1.3.0", files: next)
        #expect(await rig.answering(rig.updating()) == nil)
        expectEqual(rig.demo?.current.version.text, "1.3.0")
        expectEqual(rig.log.values.filter { $0 == laterOptionalLine }.count, 1)
        await expectEqual(rig.saved(), ["demo"])
    }

    // A version a later Bifrost installed stays kept and can't be gone back to here, for a
    // permission it needs or a key only that Bifrost knows, while a copy that isn't the one the
    // record pins is damaged whatever it asks for.
    @Test func goBackToALaterVersionIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try preparedByALaterBifrost("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        #expect(await rig.answering(rig.updating()) == nil)
        let updated = try #require(rig.demo)
        let refusal = await rig.unasked(rig.goingBack())
        guard case .goBackNeedsNewerBifrost(let found)? = refusal else {
            Issue.record("Not refused as incompatible: \(String(describing: refusal))")
            return
        }
        expectEqual(found.permissions, [laterPermission])
        expectEqual(rig.demo, updated)
        expectEqual(rig.log.values.last, "demo 1.2.0 incompatible. \(laterLine)")

        let later = moduleBytes("1.2.0", requires: laterRequires, fields: #""theme":"dark""#)
        rig.installed.folderRead = { _ in
            ModuleFolder.check(
                manifest: later.manifest, code: later.code, limits: .standard, inventory: nil)
        }
        await expectEqual(rig.unasked(rig.goingBack()), .olderCopyDamaged)
    }
}
