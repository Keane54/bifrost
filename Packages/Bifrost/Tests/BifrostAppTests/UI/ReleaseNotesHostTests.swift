import AppKit
import BifrostDailyUpdate
import BifrostDictation
import BifrostFoundation
import BifrostHealth
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostSettings
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostApp
@testable import BifrostWindows

// What's new at the start (docs/behaviour/updates.md, "What's new"): the dialog waits for the
// setup and for a dialog that shows, and the version is stored once it's there. Safety: the
// releases come from a file of a temporary folder, and no page opens.

private let page = URL(string: "https://github.com/example/bifrost/releases") ?? URL(filePath: "/")

private let releases = """
    [{"tag_name":"v1.1.0","published_at":"2026-11-10T09:00:00Z","draft":false,\
    "prerelease":false,"body":"New window.","html_url":"\(page.absoluteString)/tag/v1.1.0"}]
    """

@MainActor
private struct Parts {
    let folder: TemporaryFolder
    let host: ReleaseNotesHost
    let dialogs: DialogHost
    let store: SettingsStore
    let notesFile: URL
    let releasesFile: URL
    private let source: ReleaseNotesSource

    init(lastSeen: String?, setupDone: Bool) async throws {
        UITestApp.prepare()
        folder = try TemporaryFolder()
        releasesFile = folder.url.appending(path: "github-releases.json")
        try Data(releases.utf8).write(to: releasesFile)
        notesFile = folder.url.appending(path: "release-notes.json")
        if let lastSeen {
            try Data(#"{"lastSeenVersion":"\#(lastSeen)"}"#.utf8).write(to: notesFile)
        }
        let source = ReleaseNotesSource(
            fetcher: FileReleasesFetcher(file: releasesFile), releasesPage: page,
            clock: ManualClock())
        self.source = source
        host = Self.host(source, notesFile)
        dialogs = DialogHost(look: PanelLook(), clock: ManualClock())
        store = await SettingsStore.open(
            file: folder.url.appending(path: "settings.json"), log: Recorder<StoreEvent>())
        if setupDone { try await store.edit { $0.setupDone = true } }
    }

    private static func host(_ source: ReleaseNotesSource, _ file: URL) -> ReleaseNotesHost {
        ReleaseNotesHost(
            service: ReleaseNotesService(
                source: source, whatsNewFile: file, log: Recorder<StoreEvent>()))
    }

    // The host of the next start of the app, on the same files.
    func nextStart() -> ReleaseNotesHost { Self.host(source, notesFile) }

    var storedVersion: String? {
        guard let data = try? Data(contentsOf: notesFile),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["lastSeenVersion"] as? String
    }

    var shownView: ReleaseNotesView? {
        guard case .releaseNotes(let model) = dialogs.dialog else { return nil }
        return model.view
    }
}

@MainActor
@Suite("What's new at the start", .serialized, .testTimeLimit, .tags(.window))
struct ReleaseNotesHostTests {
    @Test func anUpdateOpensWhatsNewAndStoresTheVersion() async throws {
        let p = try await Parts(lastSeen: "1.0.0", setupDone: true)
        defer { p.folder.remove() }
        p.host.startWhatsNew(version: "1.1.0", settings: p.store, dialogs: p.dialogs)
        await waitUntil { p.shownView != nil }
        let range = WhatsNewRange(
            since: ReleaseVersion("1.0.0"), version: try #require(ReleaseVersion("1.1.0")))
        expectEqual(p.shownView, .whatsNew(range))
        await p.host.whatsNew?.value
        expectEqual(p.storedVersion, "1.1.0")
    }

    // Nobody asked for these notes, so a load that fails shows nothing, and the version doesn't
    // count as shown. The next start tries again, with the same range.
    @Test func notesThatCouldNotLoadWaitForTheNextStart() async throws {
        let p = try await Parts(lastSeen: "1.0.0", setupDone: true)
        defer { p.folder.remove() }
        try FileManager.default.removeItem(at: p.releasesFile)
        p.host.startWhatsNew(version: "1.1.0", settings: p.store, dialogs: p.dialogs)
        await p.host.whatsNew?.value
        #expect(p.shownView == nil)
        expectEqual(p.storedVersion, "1.0.0")

        try Data(releases.utf8).write(to: p.releasesFile)
        let next = p.nextStart()
        next.startWhatsNew(version: "1.1.0", settings: p.store, dialogs: p.dialogs)
        await next.whatsNew?.value
        let range = WhatsNewRange(
            since: ReleaseVersion("1.0.0"), version: try #require(ReleaseVersion("1.1.0")))
        expectEqual(p.shownView, .whatsNew(range))
        expectEqual(p.storedVersion, "1.1.0")
    }

    // GitHub can have a list without this version for a moment after a release.
    @Test func aListWithoutTheVersionWaitsForTheNextStartToo() async throws {
        let p = try await Parts(lastSeen: "1.1.0", setupDone: true)
        defer { p.folder.remove() }
        p.host.startWhatsNew(version: "1.2.0", settings: p.store, dialogs: p.dialogs)
        await p.host.whatsNew?.value
        #expect(p.shownView == nil)
        expectEqual(p.storedVersion, "1.1.0")
    }

    @Test func theDialogWaitsForTheSetupToBeDone() async throws {
        let p = try await Parts(lastSeen: "1.0.0", setupDone: false)
        defer { p.folder.remove() }
        p.host.startWhatsNew(version: "1.1.0", settings: p.store, dialogs: p.dialogs)
        // The dialog stays shut until the setup is done, and the version isn't stored before it.
        for _ in 0..<50 { await Task.yield() }
        #expect(p.shownView == nil)
        try await p.store.edit { $0.setupDone = true }
        await waitUntil { p.shownView != nil }
        await p.host.whatsNew?.value
        expectEqual(p.storedVersion, "1.1.0")
    }

    @Test func theDialogWaitsForAnotherDialogToClose() async throws {
        let p = try await Parts(lastSeen: "1.0.0", setupDone: true)
        defer { p.folder.remove() }
        let text = ConfirmText(title: "A", body: "B", confirm: "Yes")
        let confirm = Task { await p.dialogs.confirm(text, openFolder: nil, onBusy: {}) }
        await waitUntil { p.dialogs.isOpen }
        p.host.startWhatsNew(version: "1.1.0", settings: p.store, dialogs: p.dialogs)
        for _ in 0..<50 { await Task.yield() }
        #expect(p.shownView == nil)
        expectEqual(p.storedVersion, "1.0.0")
        p.dialogs.escape()
        await expectEqual(confirm.value, false)
        await waitUntil { p.shownView != nil }
    }

    @Test func aFreshInstallStoresTheVersionAndOpensNothing() async throws {
        let p = try await Parts(lastSeen: nil, setupDone: false)
        defer { p.folder.remove() }
        p.host.startWhatsNew(version: "1.1.0", settings: p.store, dialogs: p.dialogs)
        await p.host.whatsNew?.value
        expectEqual(p.storedVersion, "1.1.0")
        try await p.store.edit { $0.setupDone = true }
        #expect(p.shownView == nil)
    }

    @Test func theSameVersionOpensNothing() async throws {
        let p = try await Parts(lastSeen: "1.1.0", setupDone: true)
        defer { p.folder.remove() }
        p.host.startWhatsNew(version: "1.1.0", settings: p.store, dialogs: p.dialogs)
        await p.host.whatsNew?.value
        #expect(p.shownView == nil)
        // A second start changes nothing: only the first call of the process counts.
        let first = p.host.whatsNew
        p.host.startWhatsNew(version: "1.2.0", settings: p.store, dialogs: p.dialogs)
        expectEqual(p.host.whatsNew, first)
        expectEqual(p.storedVersion, "1.1.0")
    }

    @Test func theTestPortStateTellsTheDialog() async throws {
        let p = try await Parts(lastSeen: "1.0.0", setupDone: true)
        defer { p.folder.remove() }
        expectEqual(p.host.testPortState(of: p.dialogs), .null)
        p.host.open(in: p.dialogs)
        await waitUntil {
            p.host.testPortState(of: p.dialogs).object?["load"]?.string == "loaded"
        }
        let state = p.host.testPortState(of: p.dialogs)
        expectEqual(state.object?["view"]?.string, "all")
        expectEqual(state.object?["title"]?.string, "Release notes")
        expectEqual(state.object?["versions"]?.array?.compactMap(\.string), ["1.1.0"])
    }
}
