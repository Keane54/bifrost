import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Finding, applying and rolling back updates of installed modules, on InstallRig's real store,
// version folders and Heimdall core, with the fake code host scripted for each release and the
// rig's manual clock for the schedule.

extension InstallRig {
    // Starts the update, which waits for the user's answer when it gets that far.
    func updating(_ id: String = "demo") -> Task<InstallRefusal?, Never> {
        let installed = installed
        return Task { await installed.update(id) }
    }

    // Starts going back, which waits for the user's answer when it asks.
    func goingBack(_ id: String = "demo") -> Task<InstallRefusal?, Never> {
        let installed = installed
        return Task { await installed.goBack(id) }
    }

    // The end of the operation, answering its approval if one shows.
    func answering(_ task: Task<InstallRefusal?, Never>, allow: Bool = true) async
        -> InstallRefusal?
    {
        let end = TaskEnd(task)
        #expect(await waitUntil { end.ended || core.desk.current != nil })
        _ = answer(allow)
        return await ended(task)
    }

    // The end of an operation that has to finish without asking anything.
    func unasked(_ task: Task<InstallRefusal?, Never>) async -> InstallRefusal? {
        let end = TaskEnd(task)
        #expect(await waitUntil { end.ended || core.desk.current != nil })
        #expect(core.desk.current == nil)
        _ = answer(false)
        return await ended(task)
    }

    // The demo module's record.
    var demo: InstalledModule? { installed.modules.first { $0.id == "demo" } }

    // The names of the module's version folders.
    func versionFolders(_ id: String = "demo") -> [String] {
        let folder = InstallFolders.root(in: support).appending(path: id)
        let names = try? FileManager.default.contentsOfDirectory(
            atPath: folder.path(percentEncoded: false))
        return (names ?? []).sorted()
    }

    // How often the code host has been asked for a latest release, a commit or a file.
    var releaseReads: Int {
        host.calls.filter { if case .latestRelease = $0 { true } else { false } }.count
    }

    var commitReads: [FakeCodeHost.Call] {
        host.calls.filter { if case .commit = $0 { true } else { false } }
    }

    var downloads: Int {
        host.calls.filter { if case .download = $0 { true } else { false } }.count
    }
}

// The folder a version of the demo module goes into.
private func folderName(_ version: String, asks: [ModulePermission] = []) -> String {
    InstallFolders.folderName(
        manifestSha256: ModuleCode.sha256(of: moduleBytes(version, asks: asks).manifest))
}

private func preparedFromFolder(
    _ folder: URL, host: FakeCodeHost, inventory: HostInventory = .current
) async throws -> PreparedInstall {
    try await ModuleInstaller(
        host: host, limits: .standard, moduleLimits: .standard, inventory: inventory
    )
    .fromFolder(folder).get()
}

// The Event log's line for the demo module's version that needs a later Slack than this build's.
private func needsSlack(_ version: String) -> String {
    "demo \(version) incompatible. \(needsLaterSlack)"
}

// Puts another version's two files in a folder install's folder.
private func rewrite(_ folder: URL, with bytes: (manifest: Data, code: Data)) throws {
    try bytes.manifest.write(to: folder.appending(path: ModuleFolder.manifestName))
    try bytes.code.write(to: folder.appending(path: ModuleFolder.codeName))
}

private let movedCommit = String(repeating: "cd", count: 20)

@MainActor
@Suite("Installed module updates", .testTimeLimit, .waitsForCleanup)
struct InstalledUpdatesTests {
    // MARK: Checks

    // A newer tag is on offer from the release and the repo's id alone, so finding it downloads
    // nothing, and no commit is asked for, as Bifrost never approved that tag.
    @Test func aNewerTagIsAvailable() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates, ["demo": .available(version: "1.3.0")])
        let repo = try releaseRepo()
        expectEqual(rig.host.calls, [.latestRelease(repo), .repoID(repo)])
        expectEqual(rig.log.values.count, 1)
    }

    // M4: GitHub gives the repo another id than the one the module was installed from, so it's
    // another repo under the same name. The check and an update refuse it before any tag is
    // read, whether it's a new tag or one Bifrost approved, so nothing's downloaded and the old
    // version runs on. Once the repo has its old id again, the version is on offer again.
    @Test func aRepoWithANewIDIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        let (installed, folders) = (rig.installed.modules, rig.installedFolders)
        let changed = InstallRefusal.release(.repoChanged)
        expectEqual(
            changed.text,
            "This repo isn't the one you installed from, as GitHub now gives it a "
                + "different id, so Bifrost won't update from it.")
        for tag in ["v1.3.0", "v1.2.0"] {
            let version = String(tag.dropFirst())
            try scriptRelease(rig.host, tag: tag, files: moduleBytes(version))
            rig.host.answer(repoID: .success(releaseRepoID + 1))
            await rig.installed.checkForUpdates()
            expectEqual(rig.installed.updates["demo"], .refused(changed), "\(tag)")
            await expectEqual(rig.unasked(rig.updating()), changed, "\(tag)")
            expectEqual(rig.installed.updates["demo"], .refused(changed), "\(tag)")
        }
        #expect(rig.downloads == 0 && rig.commitReads.isEmpty)
        #expect(rig.installed.modules == installed && rig.installedFolders == folders)
        #expect(rig.changes == [.added("demo")] && rig.log.values.count == 1)
        #expect(rig.core.desk.current == nil)

        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))
    }

    // Decision 8: a module installed before Bifrost kept the repo's id gets the one its next
    // check reads, which trusts the repo as it is then, and installed.json keeps it, so a later
    // check that finds another id refuses it. A check that refuses the release, such as one
    // whose tag moved, or can't read the id records nothing, and recording it isn't a change the
    // hub hears of. An update of such a module takes the id it read as well.
    @Test func anOlderRecordGetsItsIDAtTheNextCheck() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", repoID: nil)) == nil)
        #expect(rig.demo?.repoID == nil)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        rig.host.answer(commit: .success(movedCommit), for: "v1.2.0")
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(.tagMoved("v1.2.0")))
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        rig.host.answer(repoID: .failure(.offline))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .failed(.release(.offline)))
        #expect(rig.demo?.repoID == nil)

        rig.host.answer(repoID: .success(releaseRepoID))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))
        expectEqual(rig.demo?.repoID, releaseRepoID)
        await rig.installed.waitForWrites()
        let saved = await InstalledModuleStore.open(folder: rig.support).modules
        expectEqual(saved.map(\.repoID), [releaseRepoID])
        expectEqual(rig.changes, [.added("demo")])

        rig.host.answer(repoID: .success(releaseRepoID + 1))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(.release(.repoChanged)))
        #expect(rig.demo?.repoID == releaseRepoID && rig.downloads == 0)

        let other = try InstallRig()
        defer { other.remove() }
        #expect(await other.install(try prepared("1.2.0", repoID: nil)) == nil)
        try scriptRelease(other.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        #expect(await other.answering(other.updating()) == nil)
        expectEqual(other.demo?.current.version.text, "1.3.0")
        expectEqual(other.demo?.repoID, releaseRepoID)
    }

    // Pinning an older record's id holds the module's slot while the record saves, so an Update
    // or a Go back pressed in that moment is refused as busy, with nothing asked or downloaded,
    // rather than starting from the record the pin is replacing. The id still goes in, and the
    // update works once the save is done.
    @Test func anUpdateWhileThePinSavesIsBusy() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        // The install's own save goes straight through.
        gate.open()
        #expect(await rig.install(try prepared("1.2.0", repoID: nil)) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        let installed = rig.installed
        let check = Task { await installed.checkForUpdates() }
        #expect(await gate.waitUntilWriting())
        await expectEqual(rig.unasked(rig.updating()), .busy)
        await expectEqual(rig.unasked(rig.goingBack()), .busy)
        #expect(rig.downloads == 0 && rig.demo?.repoID == nil)
        gate.openAll()
        await ended(check)
        expectEqual(rig.demo?.repoID, releaseRepoID)
        await rig.installed.waitForWrites()
        let saved = await InstalledModuleStore.open(folder: rig.support).modules
        expectEqual(saved.map(\.repoID), [releaseRepoID])
        #expect(await rig.answering(rig.updating()) == nil)
        #expect(rig.demo?.current.version.text == "1.3.0" && rig.demo?.repoID == releaseRepoID)
    }

    // A check that would pin an older record's id while an update holds the module's slot,
    // waiting for the user's answer, leaves the record alone rather than saving over the one the
    // update started from, so the id waits for the next check once the slot is free.
    @Test func aPinWaitsWhileAnUpdateRuns() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", repoID: nil)) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        let update = rig.updating()
        _ = try #require(await rig.approval())
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))
        #expect(rig.demo?.repoID == nil)
        await rig.installed.waitForWrites()
        let unpinned = await InstalledModuleStore.open(folder: rig.support).modules
        expectEqual(unpinned.map(\.repoID), [nil])
        #expect(rig.answer(false))
        await expectEqual(ended(update), .cancelled)
        #expect(rig.demo?.repoID == nil)
        await rig.installed.checkForUpdates()
        expectEqual(rig.demo?.repoID, releaseRepoID)
    }

    // A repo id GitHub couldn't give for a passing reason says nothing against the repo, so the
    // check keeps the version on offer beside the reason, as the other passing failures do, and
    // the Event log says why. An update ends the same way, with nothing downloaded. A repo that's
    // gone takes the offer away.
    @Test func aFailedIDReadIsAPassingFailure() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        let offer = UpdateState.available(version: "1.3.0")
        expectEqual(rig.installed.updates["demo"], offer)

        for refusal in [ReleaseRefusal.offline, .rateLimited, .badAnswer] {
            rig.host.answer(repoID: .failure(refusal))
            await rig.installed.checkForUpdates()
            let state = rig.installed.updates["demo"]
            expectEqual(state, .retry(.release(refusal), offer: offer), "\(refusal)")
            expectEqual(rig.log.values.last, refusal.text)
        }
        rig.host.answer(repoID: .failure(.offline))
        await expectEqual(rig.unasked(rig.updating()), .release(.offline))
        expectEqual(rig.installed.updates["demo"], .retry(.release(.offline), offer: offer))
        #expect(rig.downloads == 0 && rig.commitReads.isEmpty)

        rig.host.answer(repoID: .failure(.notFoundSignIn))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .failed(.release(.notFoundSignIn)))
        expectEqual(rig.demo?.repoID, releaseRepoID)
    }

    // The installed tag with the same files, or an older one, is up to date. The installed tag
    // is one Bifrost approved, so its commit is read, and nothing's downloaded either way.
    @Test func anOlderOrEqualTagIsUpToDate() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .upToDate)
        try scriptRelease(rig.host, tag: "v1.1.0", files: moduleBytes("1.1.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .upToDate)
        expectEqual(rig.commitReads, [.commit(tag: "v1.2.0", repo: try releaseRepo())])
        #expect(rig.releaseReads == 2 && rig.downloads == 0)
    }

    // RF1: the installed tag's files have changed on GitHub, so the check refuses it with
    // nothing downloaded, and so does an update, which keeps the old version.
    @Test func aSameTagWithNewFilesIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        let (installed, folders) = (rig.installed.modules, rig.installedFolders)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0", asks: [.notify]))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(.filesChanged("v1.2.0")))
        await expectEqual(rig.unasked(rig.updating()), .filesChanged("v1.2.0"))
        expectEqual(rig.installed.updates["demo"], .refused(.filesChanged("v1.2.0")))
        expectEqual(rig.downloads, 0)
        #expect(rig.installed.modules == installed && rig.installedFolders == folders)
        expectEqual(rig.changes, [.added("demo")])
    }

    // RF2: a tag Bifrost approved now points at another commit, so the check and an update
    // refuse it with nothing downloaded. A tag that moves while the update asks puts nothing in
    // either, so the old version runs on.
    @Test func aTagThatMovedIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        let (installed, folders) = (rig.installed.modules, rig.installedFolders)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        rig.host.answer(commit: .success(movedCommit), for: "v1.2.0")
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(.tagMoved("v1.2.0")))
        await expectEqual(rig.unasked(rig.updating()), .tagMoved("v1.2.0"))
        expectEqual(rig.downloads, 0)

        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        let update = rig.updating()
        _ = try #require(await rig.approval())
        rig.host.answer(commit: .success(movedCommit), for: "v1.3.0")
        #expect(rig.answer(true))
        await expectEqual(ended(update), .tagMoved("v1.3.0"))
        expectEqual(rig.installed.updates["demo"], .refused(.tagMoved("v1.3.0")))
        #expect(rig.installed.modules == installed && rig.installedFolders == folders)
        #expect(rig.changes == [.added("demo")] && rig.log.values.count == 1)
        #expect(rig.core.record("demo").grants.allowed.isEmpty)
    }

    // A check that can't reach GitHub says why on the row and in one Event log line with no
    // module id, however many modules it couldn't check for the same reason, where each install
    // line names its own module. That says nothing against the release, so a module with a
    // version on offer keeps it beside the reason, and one with nothing on offer only says why.
    @Test func aFailedCheckSaysWhy() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        let other = InstallSource.github(
            try #require(GitHubRepo.parse("example-owner/other-module")))
        #expect(await rig.install(try prepared("1.0.0", id: "other", source: other)) == nil)
        try scriptRelease(rig.host, tag: "v1.1.0", files: moduleBytes("1.1.0", id: "other"))
        await rig.installed.checkForUpdates()
        let offer = UpdateState.available(version: "1.1.0")
        expectEqual(rig.installed.updates, ["demo": .upToDate, "other": offer])

        rig.host.release = .failure(.offline)
        await rig.installed.checkForUpdates()
        let offline = InstallRefusal.release(.offline)
        expectEqual(
            rig.installed.updates,
            [
                "demo": .failed(offline), "other": .retry(offline, offer: offer),
            ])
        expectEqual(
            rig.log.values,
            [
                "demo: Installed 1.2.0 from github.com/example-owner/demo-module.",
                "other: Installed 1.0.0 from github.com/example-owner/other-module.",
                "Bifrost couldn't reach GitHub. Check your connection and try again.",
            ])
    }

    // A check that fails for a passing reason keeps the version on offer beside the reason, so
    // Update stays in the title bar, and the Event log still says why. A reason that says the
    // release itself is wrong, or that the repo is gone, takes the offer away, as an Update
    // would only meet it again. A failure after a check found a tag that moved has no offer to
    // keep, as that check took it away.
    @Test func aFailedCheckKeepsTheOfferOnlyForAPassingReason() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        let offer = UpdateState.available(version: "1.3.0")
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], offer)

        let passing: [ReleaseRefusal] = [.offline, .rateLimited, .badAnswer]
        for refusal in passing {
            rig.host.release = .failure(refusal)
            await rig.installed.checkForUpdates()
            expectEqual(rig.installed.updates["demo"], .retry(.release(refusal), offer: offer))
            expectEqual(rig.installed.updates["demo"]?.offeredVersion, "1.3.0")
            expectEqual(rig.log.values.last, refusal.text)
        }

        let content: [ReleaseRefusal] = [
            .noRelease, .notFoundSignIn, .notFoundWithGh, .missingFiles, .noChecksums,
            .tagNotAVersion("v1"),
        ]
        for refusal in content {
            try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
            await rig.installed.checkForUpdates()
            expectEqual(rig.installed.updates["demo"], offer)
            rig.host.release = .failure(refusal)
            await rig.installed.checkForUpdates()
            expectEqual(rig.installed.updates["demo"], .failed(.release(refusal)))
            #expect(rig.installed.updates["demo"]?.offeredVersion == nil)
        }

        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], offer)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        rig.host.answer(commit: .success(movedCommit), for: "v1.2.0")
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(.tagMoved("v1.2.0")))
        rig.host.release = .failure(.offline)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .failed(.release(.offline)))
    }

    // An update that couldn't go ahead says why on the row, wherever Update was pressed, as the
    // title bar has nowhere to show it. GitHub out of reach, whether for the release or for the
    // tag read again after the answer, says nothing against the release, so the offer stays
    // beside the reason, keeping Update to try again. A downloaded file that doesn't match its
    // checksum, a manifest with no codeSha256 or a repo that's gone would refuse every press the
    // same way, so each takes the offer away until a check finds it again. With nothing on
    // offer, as before the first check, the row only says why.
    @Test func anUpdateThatFailsSaysWhyOnTheRow() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        let installed = rig.installed.modules
        rig.host.release = .failure(.offline)
        await expectEqual(rig.unasked(rig.updating()), .release(.offline))
        expectEqual(rig.installed.updates["demo"], .failed(.release(.offline)))
        #expect(rig.installed.updates["demo"]?.offeredVersion == nil)

        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        let offer = UpdateState.available(version: "1.3.0")
        expectEqual(rig.installed.updates["demo"], offer)

        rig.host.release = .failure(.offline)
        await expectEqual(rig.unasked(rig.updating()), .release(.offline))
        expectEqual(rig.installed.updates["demo"], .retry(.release(.offline), offer: offer))
        expectEqual(rig.installed.updates["demo"]?.offeredVersion, "1.3.0")

        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        let update = rig.updating()
        _ = try #require(await rig.approval())
        rig.host.answer(commit: .failure(.offline), for: "v1.3.0")
        #expect(rig.answer(true))
        await expectEqual(ended(update), .release(.offline))
        expectEqual(rig.installed.updates["demo"], .retry(.release(.offline), offer: offer))

        try scriptRelease(
            rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"), served: moduleBytes("1.3.1"))
        await expectEqual(rig.unasked(rig.updating()), .release(.checksumMismatch))
        expectEqual(rig.installed.updates["demo"], .failed(.release(.checksumMismatch)))
        #expect(rig.installed.updates["demo"]?.offeredVersion == nil)

        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], offer)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", hash: .missing))
        await expectEqual(rig.unasked(rig.updating()), .needsCodeHash)
        expectEqual(rig.installed.updates["demo"], .failed(.needsCodeHash))

        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], offer)
        rig.host.release = .failure(.notFoundSignIn)
        await expectEqual(rig.unasked(rig.updating()), .release(.notFoundSignIn))
        expectEqual(rig.installed.updates["demo"], .failed(.release(.notFoundSignIn)))
        #expect(rig.installed.modules == installed && rig.changes == [.added("demo")])

        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], offer)
    }

    // A failed Review… keeps the version that asks for more, so the row still says how many
    // permissions it asks for, a check that can't reach GitHub keeps it too, and the next check
    // that works keeps that line rather than offering a plain Update to….
    @Test func aFailedReviewKeepsTheNewPermissionsLine() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        await expectEqual(rig.answering(rig.updating(), allow: false), .cancelled)
        let waiting = UpdateState.needsAllow(version: "1.3.0", count: 1)
        expectEqual(rig.installed.updates["demo"], waiting)

        rig.host.release = .failure(.offline)
        await expectEqual(rig.unasked(rig.updating()), .release(.offline))
        expectEqual(rig.installed.updates["demo"], .retry(.release(.offline), offer: waiting))
        expectEqual(rig.installed.updates["demo"]?.offeredVersion, "1.3.0")
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .retry(.release(.offline), offer: waiting))

        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], waiting)
    }

    // While a check reads the source, the row says it's checking and the offer stays with it,
    // so Update doesn't leave the title bar meanwhile. A tag that moved, which the check then
    // finds, takes the offer away.
    @Test func aCheckKeepsTheOfferWhileItRuns() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        let offer = UpdateState.available(version: "1.3.0")
        expectEqual(rig.installed.updates["demo"], offer)

        let gate = rig.host.hold(.latestRelease)
        defer { gate.openAll() }
        let installed = rig.installed
        let check = Task { await installed.checkForUpdates() }
        #expect(await gate.waitUntilHolding())
        expectEqual(rig.installed.updates["demo"], .checking(offer: offer))
        expectEqual(rig.installed.updates["demo"]?.offeredVersion, "1.3.0")
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        rig.host.answer(commit: .success(movedCommit), for: "v1.2.0")
        gate.openAll()
        await check.value
        expectEqual(rig.installed.updates["demo"], .refused(.tagMoved("v1.2.0")))
        #expect(rig.installed.updates["demo"]?.offeredVersion == nil)
    }

    // A release or a folder that now holds a module with another id offers nothing this module
    // can update to, and the row says the version has a different id rather than that the id is
    // taken. Nothing changes.
    @Test func aVersionWithAnotherIDCantUpdateTheModule() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", id: "other"))
        await expectEqual(rig.unasked(rig.updating()), .differentID("other"))
        expectEqual(rig.installed.updates["demo"], .refused(.differentID("other")))
        expectEqual(rig.demo?.current.version.text, "1.2.0")

        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder(
            "ideas-module", in: parent, bytes: moduleBytes("1.2.0", id: "ideas"))
        #expect(await rig.install(try await preparedFromFolder(folder, host: rig.host)) == nil)
        try rewrite(folder, with: moduleBytes("1.3.0", id: "notes"))
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["ideas"], .refused(.differentID("notes")))
        await expectEqual(rig.unasked(rig.updating("ideas")), .differentID("notes"))
        expectEqual(rig.changes, [.added("demo"), .added("ideas")])
    }

    // M8: a new version named after a side bar button, or after one's dot tooltip, is refused
    // as a Load is, from a release or from a folder install's folder, and the installed version
    // stays. Only a start of the copy Bifrost already keeps lets an older name through.
    @Test func aVersionWithASideBarNameIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        let settings = InstallRefusal.load(.manifest(.reservedName("Settings")))
        try scriptRelease(
            rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", name: "Settings"))
        await expectEqual(rig.unasked(rig.updating()), settings)
        expectEqual(rig.installed.updates["demo"], .failed(settings))
        expectEqual(rig.demo?.current.version.text, "1.2.0")

        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder(
            "ideas-module", in: parent, bytes: moduleBytes("1.2.0", id: "ideas"))
        #expect(await rig.install(try await preparedFromFolder(folder, host: rig.host)) == nil)
        try rewrite(folder, with: moduleBytes("1.3.0", id: "ideas", name: "Daily update - Done"))
        let daily = InstallRefusal.load(.manifest(.reservedName("Daily update")))
        await expectEqual(rig.unasked(rig.updating("ideas")), daily)
        expectEqual(rig.installed.updates["ideas"], .failed(daily))
        expectEqual(
            rig.installed.modules.first { $0.id == "ideas" }?.current.version.text, "1.2.0")
        expectEqual(rig.changes, [.added("demo"), .added("ideas")])
    }

    // Decision 8: a folder install checks its folder, where the same version is up to date and
    // a newer one is on offer, and the update copies the folder's files in. GitHub hears nothing.
    @Test func aFolderInstallChecksItsFolder() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder("demo-module", in: parent, bytes: moduleBytes("1.2.0"))
        let ready = try await preparedFromFolder(folder, host: rig.host)
        #expect(await rig.install(ready) == nil)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .upToDate)

        try rewrite(folder, with: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))

        let update = rig.updating()
        let approval = try #require(await rig.approval())
        #expect(approval.kind == .update && approval.version == "1.3.0")
        #expect(approval.fromVersion == "1.2.0" && approval.notes == "")
        #expect(rig.answer(true))
        #expect(await ended(update) == nil)
        let module = try #require(rig.demo)
        expectEqual(module.current.version.text, "1.3.0")
        #expect(module.current.tag == nil && module.current.commit == nil)
        expectEqual(module.previous?.version.text, "1.2.0")
        #expect(module.source == ready.source && module.tags.isEmpty)
        expectEqual(rig.log.values.last, "demo: Updated from 1.2.0 to 1.3.0.")
        #expect(rig.host.calls.isEmpty)
    }

    // I2: Bifrost runs its own copy of a folder install, so the folder it came from going, or
    // no longer holding both files, or not being readable, isn't a problem with the module.
    // The check finds nothing on offer and takes any offer away, with nothing on the row and
    // nothing in the Event log, and an Update pressed then ends the same way without asking.
    @Test func aFolderInstallWhoseFolderHasGoneOffersNothing() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder("demo-module", in: parent, bytes: moduleBytes("1.2.0"))
        #expect(await rig.install(try await preparedFromFolder(folder, host: rig.host)) == nil)
        let logged = rig.log.values
        let path = folder.path(percentEncoded: false)
        defer { chmod(path, 0o700) }
        let offer = UpdateState.available(version: "1.3.0")
        let files = FileManager.default
        let (code, manifest) = (
            folder.appending(path: ModuleFolder.codeName),
            folder.appending(path: ModuleFolder.manifestName)
        )
        let ways: [(String, () throws -> Void)] = [
            ("no code", { try files.removeItem(at: code) }),
            ("no manifest", { try files.removeItem(at: manifest) }),
            ("unreadable", { expectEqual(chmod(path, 0), 0) }),
            ("gone", { try files.removeItem(at: folder) }),
        ]
        for (way, change) in ways {
            try rewrite(folder, with: moduleBytes("1.3.0"))
            await rig.installed.checkForUpdates()
            expectEqual(rig.installed.updates["demo"], offer, "\(way)")
            try change()
            await rig.installed.checkForUpdates()
            #expect(rig.installed.updates["demo"] == nil, "\(way)")
            if way == "unreadable" { expectEqual(chmod(path, 0o700), 0) }
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try rewrite(folder, with: moduleBytes("1.3.0"))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], offer)
        try files.removeItem(at: folder)
        await expectEqual(rig.unasked(rig.updating()), .cancelled)
        #expect(rig.installed.updates["demo"] == nil)
        expectEqual(rig.demo?.current.version.text, "1.2.0")
        #expect(rig.log.values == logged && rig.changes == [.added("demo")])
        #expect(rig.host.calls.isEmpty)
    }

    // M5: Check for updates pressed while a round runs gets a round of its own once that one
    // ends, so a module installed after the running round read the list is checked too. Both
    // calls end with every module checked.
    @Test func aCheckAskedForWhileOneRunsRunsAgainAfterIt() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        let gate = rig.host.hold(.latestRelease)
        defer { gate.openAll() }
        let installed = rig.installed
        let first = Task { await installed.checkForUpdates() }
        #expect(await gate.waitUntilHolding())
        let other = InstallSource.github(
            try #require(GitHubRepo.parse("example-owner/other-module")))
        #expect(await rig.install(try prepared("1.0.0", id: "other", source: other)) == nil)
        #expect(rig.installed.updates["other"] == nil)
        let second = Task { await installed.checkForUpdates() }
        #expect(await waitUntil { installed.checkAgain })
        gate.openAll()
        await first.value
        let checked: [String: UpdateState] = [
            "demo": .upToDate, "other": .available(version: "1.2.0"),
        ]
        expectEqual(rig.installed.updates, checked)
        await second.value
        expectEqual(rig.installed.updates, checked)
        #expect(rig.releaseReads == 3 && !installed.checkAgain)

        await rig.installed.checkForUpdates()
        expectEqual(rig.releaseReads, 5)
    }

    // R38: nothing's checked for the first minute after the schedule starts, then once, then
    // once more a day later, and stopAll ends the schedule.
    @Test func theScheduleChecksAfterAMinuteThenDaily() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        let day = Duration.seconds(24 * 60 * 60)
        rig.installed.startChecking()
        #expect(await rig.clock.waitForSleepers(exactly: 1))
        expectEqual(rig.releaseReads, 0)
        rig.clock.advance(by: .seconds(59))
        #expect(rig.clock.sleeperCount == 1 && rig.releaseReads == 0)
        rig.clock.advance(by: .seconds(1))
        #expect(await waitUntil { rig.releaseReads == 1 && rig.clock.sleeperCount == 1 })
        expectEqual(rig.installed.updates["demo"], .upToDate)
        rig.clock.advance(by: day - .seconds(1))
        #expect(rig.clock.sleeperCount == 1 && rig.releaseReads == 1)
        rig.clock.advance(by: .seconds(1))
        #expect(await waitUntil { rig.releaseReads == 2 && rig.clock.sleeperCount == 1 })

        rig.installed.stopAll()
        #expect(await rig.clock.waitUntilNoSleepers())
        rig.clock.advance(by: day)
        await rig.installed.checkForUpdates()
        expectEqual(rig.releaseReads, 2)
    }

    // MARK: Updates this build can't run

    // A release's version that requires what this build doesn't have is on offer, as a check
    // downloads nothing, but its update is refused before anything's asked, with the installed
    // version's record, folder and grants as they were and the Event log saying what it needs.
    // The row holds the refusal, so later checks don't offer that version again, and the next
    // launch of a Bifrost that has what it needs updates to it.
    @Test func anUpdateThisBuildCantRunKeepsTheInstalledVersion() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let before = try #require(rig.demo)
        let folders = rig.versionFolders()
        let bytes = moduleBytes("1.3.0", asks: [.notify], requires: laterRequires)
        try scriptRelease(rig.host, tag: "v1.3.0", files: bytes)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))

        let refusal = await rig.unasked(rig.updating())
        guard case .updateNeedsNewerBifrost(let incompatibility, "1.2.0")? = refusal else {
            Issue.record("Not refused for its requires: \(String(describing: refusal))")
            return
        }
        expectEqual(refusal?.text, "1.3.0 is incompatible. Keeping 1.2.0.")
        expectEqual(incompatibility.version.text, "1.3.0")
        #expect(rig.demo == before && rig.versionFolders() == folders)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        expectEqual(rig.changes, [.added("demo")])
        expectEqual(rig.installed.updates["demo"], .refused(refusal!))
        #expect(rig.installed.updates["demo"]?.offeredVersion == nil)
        expectEqual(rig.log.values.last, needsSlack("1.3.0"))

        await rig.installed.checkForUpdates()
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(refusal!))
        expectEqual(rig.log.values.filter { $0 == needsSlack("1.3.0") }.count, 1)
        await rig.installed.waitForWrites()
        await expectEqual(InstalledModuleStore.open(folder: rig.support).modules, [before])

        let later = rig.relaunched(inventory: laterInventory)
        await later.installed.waitForOpen()
        try scriptRelease(later.host, tag: "v1.3.0", files: bytes)
        await later.installed.checkForUpdates()
        expectEqual(later.installed.updates["demo"], .available(version: "1.3.0"))
        #expect(await later.answering(later.updating()) == nil)
        expectEqual(later.demo?.current.version.text, "1.3.0")
        expectEqual(later.demo?.previous, before.current)
    }

    // The refusal is held for the module and the version on offer, not only on the row, which a
    // check that fails for a passing reason replaces. So once GitHub's in reach again after an
    // offline check, the same version is still refused rather than offered, and the Event log
    // doesn't hear it twice, while a newer version is offered as usual.
    @Test func anUpdateThisBuildCantRunStaysRefusedThroughAnOfflineCheck() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let bytes = moduleBytes("1.3.0", asks: [.notify], requires: laterRequires)
        try scriptRelease(rig.host, tag: "v1.3.0", files: bytes)
        await rig.installed.checkForUpdates()
        let refusal = try #require(await rig.unasked(rig.updating()))
        expectEqual(rig.installed.updates["demo"], .refused(refusal))

        rig.host.release = .failure(.offline)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .failed(.release(.offline)))

        try scriptRelease(rig.host, tag: "v1.3.0", files: bytes)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(refusal))
        #expect(rig.installed.updates["demo"]?.offeredVersion == nil)
        expectEqual(rig.log.values.filter { $0 == needsSlack("1.3.0") }.count, 1)

        try scriptRelease(rig.host, tag: "v1.4.0", files: moduleBytes("1.4.0", asks: [.notify]))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.4.0"))
    }

    // A folder install's check reads the folder, so it finds a newer version this build can't
    // run straight away, puts the refusal on the row and says what it needs once, however many
    // checks find it. The same version in the folder with a requires added is nothing newer.
    @Test func aFolderInstallsCheckFindsAVersionThisBuildCantRun() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder("demo-module", in: parent, bytes: moduleBytes("1.2.0"))
        #expect(await rig.install(try await preparedFromFolder(folder, host: rig.host)) == nil)
        let before = try #require(rig.demo)

        try rewrite(folder, with: moduleBytes("1.2.0", requires: laterRequires))
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .upToDate)

        try rewrite(folder, with: moduleBytes("1.3.0", requires: laterRequires))
        await rig.installed.checkForUpdates()
        await rig.installed.checkForUpdates()
        guard case .refused(let refusal)? = rig.installed.updates["demo"] else {
            Issue.record("The row doesn't hold the refusal")
            return
        }
        expectEqual(refusal.text, "1.3.0 is incompatible. Keeping 1.2.0.")
        expectEqual(rig.log.values.filter { $0 == needsSlack("1.3.0") }.count, 1)
        #expect(!rig.log.values.contains(refusal.text ?? ""))
        await expectEqual(rig.unasked(rig.updating()), refusal)
        expectEqual(rig.demo, before)
        #expect(rig.host.calls.isEmpty)
    }

    // M4: a release tagged v1.4.0 whose manifest says 1.3.0 is broken in itself, so its update is
    // refused for that, as the release's own checks come before its requires, rather than as a
    // 1.3.0 this build can't run, which the row would never match to the 1.4.0 on offer. Once the
    // release is put right it's refused for its requires, and that refusal is held at the version
    // on offer, so later checks keep it refused rather than offering Update again.
    @Test func anUpdateWhoseTagIsntItsVersionSaysSoBeforeItsRequires() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let before = try #require(rig.demo)
        let wrong = moduleBytes("1.3.0", asks: [.notify], requires: laterRequires)
        try scriptRelease(rig.host, tag: "v1.4.0", files: wrong)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.4.0"))
        let mismatch = InstallRefusal.tagNotVersion(tag: "v1.4.0", version: "1.3.0")
        await expectEqual(rig.unasked(rig.updating()), mismatch)
        expectEqual(rig.installed.updates["demo"], .failed(mismatch))
        #expect(!rig.log.values.contains { $0.contains(" needs slack ") })
        expectEqual(rig.demo, before)

        let fixed = moduleBytes("1.4.0", asks: [.notify], requires: laterRequires)
        try scriptRelease(rig.host, tag: "v1.4.0", files: fixed)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .available(version: "1.4.0"))
        let refusal = await rig.unasked(rig.updating())
        guard case .updateNeedsNewerBifrost(let incompatibility, "1.2.0")? = refusal else {
            Issue.record("Not refused for its requires: \(String(describing: refusal))")
            return
        }
        expectEqual(incompatibility.version.text, "1.4.0")
        expectEqual(refusal?.text, "1.4.0 is incompatible. Keeping 1.2.0.")
        let downloads = rig.downloads
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .refused(refusal!))
        #expect(rig.installed.updates["demo"]?.offeredVersion == nil)
        expectEqual(rig.downloads, downloads)
        expectEqual(rig.log.values.filter { $0 == needsSlack("1.4.0") }.count, 1)
        expectEqual(rig.demo, before)
    }

    // MARK: Updates

    // The approval names both versions and carries the release's notes, and on Update the new
    // version becomes current with the old one kept, the version before that and its folder go,
    // the module gets what the new manifest asks for, and the hub and the Event log hear of it.
    @Test func anUpdateAsksWithItsNotesAndSwapsIn() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.1.0", asks: [.notify])) == nil)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        let both = [folderName("1.1.0", asks: [.notify]), folderName("1.2.0", asks: [.notify])]
        expectEqual(rig.versionFolders(), both.sorted())

        let asks: [ModulePermission] = [.notify, .readUsage]
        let bytes = moduleBytes("1.3.0", asks: asks)
        try scriptRelease(rig.host, tag: "v1.3.0", files: bytes, notes: "Adds a usage chart.")
        let update = rig.updating()
        let approval = try #require(await rig.approval())
        #expect(approval.kind == .update && approval.module == "demo")
        #expect(approval.version == "1.3.0" && approval.fromVersion == "1.2.0")
        expectEqual(approval.notes, "Adds a usage chart.")
        #expect(approval.permissions.map(\.permission) == asks && approval.new == [.readUsage])
        expectEqual(rig.demo?.current.version.text, "1.2.0")
        #expect(rig.answer(true))
        #expect(await ended(update) == nil)

        let files = try ModuleFolder.check(
            manifest: bytes.manifest, code: bytes.code, limits: .standard, inventory: .current
        ).get()
        let module = try #require(rig.demo)
        expectEqual(module.manifest, files.manifest)
        #expect(module.current.version.text == "1.3.0" && module.current.tag == "v1.3.0")
        expectEqual(module.current.commit, releaseCommit)
        expectEqual(module.current.manifestSha256, files.manifestSha256)
        expectEqual(module.current.codeSha256, files.codeSha256)
        expectEqual(module.previous?.version.text, "1.2.0")
        expectEqual(
            module.tags,
            [
                "v1.1.0": releaseCommit, "v1.2.0": releaseCommit, "v1.3.0": releaseCommit,
            ])
        let kept = [folderName("1.2.0", asks: [.notify]), folderName("1.3.0", asks: asks)]
        expectEqual(rig.versionFolders(), kept.sorted())
        expectEqual(rig.changes, [.added("demo"), .replaced("demo"), .replaced("demo")])
        expectEqual(rig.core.record("demo").grants.allowed, [.notify, .readUsage])
        expectEqual(rig.installed.updates["demo"], .upToDate)
        expectEqual(rig.log.values.last, "demo: Updated from 1.2.0 to 1.3.0.")
        await rig.installed.waitForWrites()
        await expectEqual(InstalledModuleStore.open(folder: rig.support).modules, [module])
    }

    // Not now on a version that asks for more keeps the record as it was and says so on the
    // row, a check keeps saying so, and a second update asks again.
    @Test func anUpdateThatAsksForMoreStaysOnTheOldVersion() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let (installed, folders) = (rig.installed.modules, rig.installedFolders)
        let bytes = moduleBytes("1.3.0", asks: [.notify, .readUsage])
        try scriptRelease(rig.host, tag: "v1.3.0", files: bytes)
        await expectEqual(rig.answering(rig.updating(), allow: false), .cancelled)
        #expect(rig.installed.modules == installed && rig.installedFolders == folders)
        expectEqual(rig.installed.updates["demo"], .needsAllow(version: "1.3.0", count: 1))
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        #expect(rig.changes == [.added("demo")] && rig.log.values.count == 1)
        await rig.installed.checkForUpdates()
        expectEqual(rig.installed.updates["demo"], .needsAllow(version: "1.3.0", count: 1))

        let again = rig.updating()
        let approval = try #require(await rig.approval())
        #expect(approval.kind == .update && approval.new == [.readUsage])
        #expect(rig.answer(false))
        await expectEqual(ended(again), .cancelled)
        expectEqual(rig.installed.modules, installed)
    }

    // R21: Not now on an update that asks for nothing new leaves it on offer.
    @Test func notNowOnAnUpdateAskingForNothingNewKeepsItOnOffer() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        await expectEqual(rig.answering(rig.updating(), allow: false), .cancelled)
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))
        expectEqual(rig.demo?.current.version.text, "1.2.0")
    }

    // A version on offer that isn't newer than the installed one is refused before anything's
    // downloaded or asked, whether the latest release went back or a folder install's folder
    // now holds an older version.
    @Test func aDownloadedVersionThatIsntNewerIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.2.0", files: moduleBytes("1.2.0"))
        await expectEqual(
            rig.unasked(rig.updating()), .notNewer(new: "1.2.0", installed: "1.2.0"))
        try scriptRelease(rig.host, tag: "v1.1.0", files: moduleBytes("1.1.0"))
        await expectEqual(
            rig.unasked(rig.updating()), .notNewer(new: "1.1.0", installed: "1.2.0"))
        expectEqual(rig.downloads, 0)
        expectEqual(rig.installed.updates["demo"], .upToDate)
        expectEqual(rig.demo?.current.version.text, "1.2.0")

        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try installFolder(
            "ideas-module", in: parent, bytes: moduleBytes("1.2.0", id: "ideas"))
        let ideas = try await preparedFromFolder(folder, host: rig.host)
        #expect(await rig.install(ideas) == nil)
        try rewrite(folder, with: moduleBytes("1.1.0", id: "ideas"))
        await expectEqual(
            rig.unasked(rig.updating("ideas")),
            .notNewer(new: "1.1.0", installed: "1.2.0"))
        expectEqual(rig.changes, [.added("demo"), .added("ideas")])
    }

    // R20: Remove while an update asks forgets the module, which answers the approval No, and
    // the update puts nothing in.
    @Test func removeDuringAnUpdateApprovalAnswersNo() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        let update = rig.updating()
        _ = try #require(await rig.approval())
        rig.installed.remove("demo")
        await expectEqual(ended(update), .cancelled)
        #expect(rig.core.desk.current == nil)
        await rig.installed.waitForWrites()
        #expect(rig.installed.modules.isEmpty && rig.installedFolders.isEmpty)
        #expect(rig.installed.updates["demo"] == nil)
        expectEqual(rig.changes, [.added("demo"), .removed("demo")])
        expectEqual(rig.core.record("demo"), ModuleRecord())
        #expect(!rig.log.values.contains { $0.hasPrefix("demo: Updated") })
        await expectEqual(rig.saved(), [])
    }

    // An update whose record doesn't reach the disk keeps the old version, with its grants, and
    // keeps the new one on offer, as a save that failed says nothing against the release. Once
    // saves work again the same update goes in.
    @Test func anUpdateWhoseRecordDoesntSaveKeepsTheOldVersion() async throws {
        let saves = FailingSaves()
        saves.letThrough()
        let rig = try InstallRig(steps: saves.steps)
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let installed = rig.installed.modules
        let bytes = moduleBytes("1.3.0", asks: [.notify, .readUsage])
        try scriptRelease(rig.host, tag: "v1.3.0", files: bytes)
        await rig.installed.checkForUpdates()
        let offer = UpdateState.available(version: "1.3.0")
        expectEqual(rig.installed.updates["demo"], offer)

        saves.failAgain()
        await expectEqual(rig.answering(rig.updating()), .couldntSave)
        expectEqual(rig.installed.updates["demo"], .retry(.couldntSave, offer: offer))
        expectEqual(rig.installed.modules, installed)
        #expect(rig.changes == [.added("demo")] && rig.log.values.count == 1)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        await rig.installed.waitForWrites()
        let reopened = await InstalledModuleStore.open(folder: rig.support).modules
        expectEqual(reopened.map(\.current.version.text), ["1.2.0"])

        saves.letThrough()
        #expect(await rig.answering(rig.updating()) == nil)
        expectEqual(rig.demo?.current.version.text, "1.3.0")
        expectEqual(rig.changes, [.added("demo"), .replaced("demo")])
    }

    // A Remove while an update's record is saving does nothing, so the two saves can't merge,
    // and the update goes in whole. Going back saves the same way.
    @Test func aRemoveWhileAnUpdateSavesDoesNothing() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        // The install's own save goes straight through.
        gate.open()
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        let update = rig.updating()
        _ = try #require(await rig.approval())
        #expect(rig.answer(true))
        #expect(await gate.waitUntilWriting())
        rig.installed.remove("demo")
        expectEqual(rig.demo?.current.version.text, "1.2.0")
        gate.openAll()
        #expect(await ended(update) == nil)
        expectEqual(rig.demo?.current.version.text, "1.3.0")
        expectEqual(rig.changes, [.added("demo"), .replaced("demo")])
        await expectEqual(rig.saved(), ["demo"])
    }

    // 1C M1: a quit that comes while an update's record is saving waits for the new permission
    // the user allowed with it, so heimdall.json holds it once the wait is over.
    @Test func aQuitWhileAnUpdateSavesKeepsItsGrants() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        // The install's own save goes straight through.
        gate.open()
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let newer = moduleBytes("1.3.0", asks: [.notify, .readSessions])
        try scriptRelease(rig.host, tag: "v1.3.0", files: newer)
        let update = rig.updating()
        _ = try #require(await rig.approval())
        #expect(rig.answer(true))
        #expect(await gate.waitUntilWriting())
        let quit = await rig.quitting()
        gate.openAll()
        await ended(quit)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify, .readSessions])
        await expectEqual(rig.savedGrants("demo"), [.notify, .readSessions])
        #expect(await ended(update) == nil)
    }

    // The same for going back to a version that asks for a permission the newer one dropped.
    @Test func aQuitWhileGoingBackSavesKeepsItsGrants() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        // The install's and the update's own saves go straight through.
        gate.open()
        gate.open()
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify, .readSessions])) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        let back = rig.goingBack()
        _ = try #require(await rig.approval())
        #expect(rig.answer(true))
        #expect(await gate.waitUntilWriting())
        let quit = await rig.quitting()
        gate.openAll()
        await ended(quit)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify, .readSessions])
        await expectEqual(rig.savedGrants("demo"), [.notify, .readSessions])
        #expect(await ended(back) == nil)
    }

    // An update still reading its tag again when the quit begins doesn't save once it gets
    // there, as the quit's wait has already looked for saves under way and wouldn't wait for
    // it. Nothing is written at all, so the module comes back on 1.2.0 with what it had.
    @Test func anUpdateThatReachesItsSaveAfterAQuitSavesNothing() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let rig = try InstallRig(steps: gate.steps)
        defer { rig.remove() }
        gate.openAll()
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let newer = moduleBytes("1.3.0", asks: [.notify, .readSessions])
        try scriptRelease(rig.host, tag: "v1.3.0", files: newer)
        let update = rig.updating()
        _ = try #require(await rig.approval())
        // The tag's read after the answer waits while the quit begins.
        let tag = rig.host.hold(.commit)
        defer { tag.openAll() }
        #expect(rig.answer(true))
        #expect(await tag.waitUntilHolding())
        rig.installed.stopAll()
        await rig.installed.waitForWrites()
        let writes = gate.writes
        tag.openAll()
        await expectEqual(ended(update), .couldntSave)
        await rig.installed.waitForWrites()
        expectEqual(gate.writes, writes)
        let saved = await InstalledModuleStore.open(folder: rig.support).modules
        expectEqual(saved.map(\.current.version.text), ["1.2.0"])
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        await expectEqual(rig.savedGrants("demo"), [.notify])
    }

    // R21: the record keeps the newest approved tags by the versions they name, not by text.
    @Test func theRecordKeepsTheNewestTags() async throws {
        var limits = InstallLimits.standard
        limits.keptTags = 2
        let rig = try InstallRig(limits: limits)
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.1.0")) == nil)
        for version in ["1.2.0", "1.9.0", "1.10.0"] {
            try scriptRelease(rig.host, tag: "v\(version)", files: moduleBytes(version))
            #expect(await rig.answering(rig.updating()) == nil)
        }
        // As text, v1.2.0 comes after v1.10.0, so a text sort would keep v1.9.0 and v1.2.0.
        expectEqual(rig.demo?.tags, ["v1.9.0": releaseCommit, "v1.10.0": releaseCommit])
    }

    // A kept version's tag that moves between the check's read and the download is refused, so
    // the moved commit is never recorded as approved.
    @Test func aKeptTagThatMovesWhileDownloadingIsRefused() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        #expect(await rig.answering(rig.updating()) == nil)
        #expect(await rig.unasked(rig.goingBack()) == nil)
        let back = rig.installed.modules

        let gate = rig.host.hold(.download)
        defer { gate.openAll() }
        let update = rig.updating()
        #expect(await gate.waitUntilHolding())
        rig.host.answer(commit: .success(movedCommit), for: "v1.3.0")
        gate.openAll()
        await expectEqual(rig.unasked(update), .tagMoved("v1.3.0"))
        expectEqual(rig.installed.updates["demo"], .refused(.tagMoved("v1.3.0")))
        expectEqual(rig.installed.modules, back)
        expectEqual(rig.demo?.tags["v1.3.0"], releaseCommit)
    }

    // MARK: Going back

    // Going back swaps current and previous without asking, as the older version asks for
    // nothing the user hasn't allowed. Both folders stay, the row offers the version it left,
    // and Update goes forward again onto the folder that's still there.
    @Test func goBackSwapsCurrentAndPrevious() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let first = try #require(rig.demo)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        let updated = try #require(rig.demo)
        let folders = rig.versionFolders()
        expectEqual(folders.count, 2)

        #expect(await rig.unasked(rig.goingBack()) == nil)
        let back = try #require(rig.demo)
        #expect(back.current == updated.previous && back.previous == updated.current)
        #expect(back.manifest == first.manifest && back.tags == updated.tags)
        expectEqual(rig.versionFolders(), folders)
        expectEqual(rig.changes, [.added("demo"), .replaced("demo"), .replaced("demo")])
        expectEqual(rig.log.values.last, "demo: Went back to 1.2.0.")
        expectEqual(rig.installed.updates["demo"], .available(version: "1.3.0"))
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        await rig.installed.waitForWrites()
        await expectEqual(InstalledModuleStore.open(folder: rig.support).modules, [back])

        #expect(await rig.answering(rig.updating()) == nil)
        let forward = try #require(rig.demo)
        expectEqual(forward.current.version.text, "1.3.0")
        expectEqual(forward.current.folder, updated.current.folder)
        expectEqual(forward.previous, back.current)
        expectEqual(rig.versionFolders(), folders)
    }

    // A version a later Bifrost installed, whose requires this build can't meet, stays where it is
    // once Bifrost goes back to this one: Go back to it is refused before anything's asked, with
    // the version that runs kept, and the Event log says what the older version needs.
    @Test func goBackToAVersionThisBuildCantRunIsRefused() async throws {
        let rig = try InstallRig(inventory: laterInventory)
        defer { rig.remove() }
        let first = try prepared("1.2.0", requires: laterRequires, inventory: laterInventory)
        #expect(await rig.install(first) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        #expect(await rig.answering(rig.updating()) == nil)
        let updated = try #require(rig.demo)
        let folders = rig.versionFolders()

        let older = rig.relaunched(inventory: .current)
        await older.installed.waitForOpen()
        let refusal = await older.unasked(older.goingBack())
        guard case .goBackNeedsNewerBifrost(let incompatibility)? = refusal else {
            Issue.record("Not refused for its requires: \(String(describing: refusal))")
            return
        }
        expectEqual(refusal?.text, "Previous version incompatible with Bifrost.")
        expectEqual(incompatibility.version.text, "1.2.0")
        #expect(older.demo == updated && older.versionFolders() == folders)
        #expect(older.changes.isEmpty)
        expectEqual(older.log.values, [needsSlack("1.2.0")])
    }

    // M2: Go back holds the older copy to its record before its requires, so a copy someone has
    // changed says it's damaged even when it's also one this build can't run. That's so for a
    // module.js edited on its own and for one whose manifest's codeSha256 was brought in line with
    // it, a pair Load's own checks would take, which only the record can catch.
    @Test func goBackSaysAChangedCopyIsDamagedBeforeItsRequires() async throws {
        let rig = try InstallRig(inventory: laterInventory)
        defer { rig.remove() }
        let first = try prepared("1.2.0", requires: laterRequires, inventory: laterInventory)
        #expect(await rig.install(first) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0"))
        #expect(await rig.answering(rig.updating()) == nil)
        let updated = try #require(rig.demo)
        let previous = try #require(updated.previous)
        let folder = InstallFolders.path(id: "demo", folder: previous.folder, in: rig.support)
        let manifestFile = URL(filePath: "\(folder)/\(ModuleFolder.manifestName)")
        let changed = Data("globalThis.version = \"9.9.9\";\n".utf8)
        try changed.write(to: URL(filePath: "\(folder)/\(ModuleFolder.codeName)"))

        let older = rig.relaunched(inventory: .current)
        await older.installed.waitForOpen()
        await expectEqual(older.unasked(older.goingBack()), .olderCopyDamaged)

        let manifest = String(decoding: try Data(contentsOf: manifestFile), as: UTF8.self)
        let rehashed = Data(
            manifest.replacingOccurrences(
                of: previous.codeSha256, with: ModuleCode.sha256(of: changed)
            ).utf8)
        try rehashed.write(to: manifestFile)
        let pair = try ModuleFolder.check(
            manifest: rehashed, code: changed, limits: .standard, inventory: nil
        ).get()
        expectEqual(pair.manifest.requires, ["slack": slackLater])
        await expectEqual(older.unasked(older.goingBack()), .olderCopyDamaged)
        #expect(older.demo == updated && older.changes.isEmpty)
        #expect(older.log.values.isEmpty)
    }

    // R21: going back asks as a Reload does, only for what the older manifest asks for that the
    // user hasn't allowed. Don't allow keeps the newer version, and Allow goes back with it.
    @Test func goBackAsksOnlyForWhatsNotApproved() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        let older: [ModulePermission] = [.notify, .readSessions]
        #expect(await rig.install(try prepared("1.2.0", asks: older)) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        let updated = rig.installed.modules

        let refused = rig.goingBack()
        let approval = try #require(await rig.approval())
        #expect(approval.kind == .reload && approval.version == nil)
        expectEqual(approval.permissions.map(\.permission), older)
        expectEqual(approval.new, [.readSessions])
        #expect(rig.answer(false))
        await expectEqual(ended(refused), .cancelled)
        #expect(rig.installed.modules == updated && rig.changes.count == 2)

        #expect(await rig.answering(rig.goingBack()) == nil)
        expectEqual(rig.demo?.current.version.text, "1.2.0")
        expectEqual(rig.core.record("demo").grants.allowed, [.notify, .readSessions])
    }

    // Go back only returns to an older version. Once the module has gone back, the version
    // before is the newer one it left, so going back again does nothing, and moving to it is an
    // update with its checks.
    @Test func goBackOnlyReturnsToAnOlderVersion() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        #expect(rig.demo?.olderVersion == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        expectEqual(rig.demo?.olderVersion?.version.text, "1.2.0")
        #expect(await rig.unasked(rig.goingBack()) == nil)
        let back = try #require(rig.demo)
        #expect(back.previous?.version.text == "1.3.0" && back.olderVersion == nil)

        await expectEqual(rig.unasked(rig.goingBack()), .cancelled)
        #expect(rig.demo == back && rig.changes.count == 3)
        expectEqual(rig.log.values.last, "demo: Went back to 1.2.0.")
    }

    // With no version kept before the current one, or no such module, going back does nothing.
    @Test func goBackWithNothingKeptDoesNothing() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        let installed = rig.installed.modules
        await expectEqual(rig.unasked(rig.goingBack()), .cancelled)
        await expectEqual(rig.unasked(rig.goingBack("ideas")), .cancelled)
        expectEqual(rig.installed.modules, installed)
        #expect(rig.changes == [.added("demo")] && rig.log.values.count == 1)
    }

    // R21: the older version's files are checked against the record before anything's asked,
    // and files that changed refuse going back with nothing changed.
    @Test func goBackRefusesFilesThatChanged() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        let updated = rig.installed.modules
        let previous = try #require(rig.demo?.previous)
        let folder = InstallFolders.path(id: "demo", folder: previous.folder, in: rig.support)
        try Data("globalThis.version = \"9.9.9\";\n".utf8)
            .write(to: URL(filePath: "\(folder)/\(ModuleFolder.codeName)"))
        let refusal = await rig.unasked(rig.goingBack())
        expectEqual(refusal, .olderCopyDamaged)
        expectEqual(
            refusal?.text,
            "The older copy of this module is corrupted, so Bifrost can't go back to it.")
        #expect(rig.installed.modules == updated && rig.changes.count == 2)
        expectEqual(rig.log.values.last, "demo: Updated from 1.2.0 to 1.3.0.")
    }

    // Update, Review… and Go back pressed while an update's approval waits are refused with the
    // busy text, which Update also puts on the row, and the approval still shows and works.
    @Test func aSecondOperationOnABusyModuleSaysSo() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        try scriptRelease(rig.host, tag: "v1.4.0", files: moduleBytes("1.4.0", asks: [.notify]))
        await rig.installed.checkForUpdates()
        let first = rig.updating()
        _ = try #require(await rig.approval())
        let text = "Bifrost is already working on this module, try again when it's done."
        let again = await rig.installed.update("demo")
        #expect(again == .busy && again?.text == text)
        expectEqual(
            rig.installed.updates["demo"], .retry(.busy, offer: .available(version: "1.4.0")))
        let back = await rig.installed.goBack("demo")
        #expect(back == .busy && back?.text == text)
        expectEqual(rig.core.desk.held, 1)
        #expect(rig.answer(false))
        await expectEqual(ended(first), .cancelled)
    }

    // A Remove while going back reads the older folder gives nothing to ask and nothing to
    // refuse, as the module is gone.
    @Test func aRemoveWhileGoingBackReadsTheFolderCancels() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0", asks: [.notify])) == nil)
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", asks: [.notify]))
        #expect(await rig.answering(rig.updating()) == nil)
        let gate = TestGate()
        defer { gate.openAll() }
        rig.installed.folderRead = { folder in
            await gate.pass()
            return await ModuleFolder.read(folder, limits: .standard, inventory: nil)
        }
        let back = rig.goingBack()
        #expect(await gate.waitUntilHolding())
        rig.installed.remove("demo")
        await rig.installed.waitForWrites()
        gate.openAll()
        await expectEqual(rig.unasked(back), .cancelled)
        await rig.installed.waitForWrites()
        #expect(rig.installed.modules.isEmpty)
        expectEqual(rig.changes.last, .removed("demo"))
    }
}
