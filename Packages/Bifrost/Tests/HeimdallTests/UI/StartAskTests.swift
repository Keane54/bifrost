import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What a module's start asks when Bifrost can give it something the user has never answered, on
// real hubs with a fake host: after an upgrade that knows more, and on the first launch after one
// that no longer trusts what an older Bifrost saved.

private let demoPanel = PanelID.module(id: "demo", panel: "main")

// The approval the desk shows, and its id for a click.
@MainActor
private func shown(_ core: HeimdallCore) -> (id: DeskItem.ID, approval: ApprovalRequest)? {
    guard let item = core.desk.current, case .approval(let approval) = item.kind else {
        return nil
    }
    return (item.id, approval)
}

// heimdall.json's record of a module, by what's allowed and what's turned off.
private func record(_ allowed: [ModulePermission], removed: [ModulePermission] = []) -> String {
    let ids = { (list: [ModulePermission]) in
        list.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
    }
    return #"{"grants":{"allowed":[\#(ids(allowed))],"removed":[\#(ids(removed))]}}"#
}

private let optionalUsage = PermissionCase.entry("read-usage", PermissionCase.optional)

@MainActor
@Suite("What a module's start asks", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct StartAskTests {
    init() throws { try TestSandbox.require() }

    // A rig whose support folder holds the modules installed, each asking for the entries, with
    // these records of them, or for a nil record nothing that says what the user answered.
    private func rig(
        _ entries: [String], ids: [String] = ["demo"], record: String?, stamped: Bool = true,
        afterCode: String = HubRig.recordPid
    ) async throws -> HubRig {
        let rig = try HubRig(afterCode: afterCode, installs: true)
        for (index, id) in ids.enumerated() {
            let bytes = moduleBytes(id: id, entries: entries)
            let files = try ModuleFolder.check(
                manifest: bytes.manifest, code: bytes.code, limits: .standard, inventory: nil
            ).get()
            let source = InstallSource.github(
                try #require(GitHubRepo.parse("example-owner/\(id)-module")))
            let prepared = PreparedInstall(
                files: files, source: source, tag: "v1.2.0", commit: releaseCommit,
                repoID: releaseRepoID + index, notes: "")
            #expect(try await rig.install(prepared) == nil)
        }
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        let support = HubRig.support(of: rig.folder)
        for id in ids { try GrantStamps(support: support).delete(id) }
        let records = record.map { text in ids.map { ($0, text) } } ?? []
        try StoreText.writeGrants(
            Dictionary(uniqueKeysWithValues: records), in: support, stamped: stamped ? nil : [])
        return rig
    }

    // The next launch, with the module's panel open.
    private func launch(_ rig: HubRig, panels: [PanelID] = [demoPanel]) async throws
        -> (hub: ModuleHub, core: HeimdallCore)
    {
        let hub = rig.anotherHub(installs: true)
        await hub.waitForOpen()
        for panel in panels { hub.panelOpened(panel) }
        return (hub, try #require(hub.core))
    }

    private func quit(_ hub: ModuleHub) async {
        hub.stopAll()
        await hub.waitForWrites()
    }

    // Whether heimdall.json now holds exactly these grants for demo.
    private func saved(_ grants: String, in rig: HubRig) throws -> Bool {
        let record = try StoreText.record("demo", in: HubRig.support(of: rig.folder))
        return try record?.object?["grants"] == StoreText.json(grants)
    }

    // The module starts straight away on the Bifrost that knows more, is refused the permission
    // it's never been given while its other calls run, and the user is asked once, about that
    // permission alone. Allow gives it, starts the module afresh so it finds out, and nothing's
    // asked at the next start.
    @Test func anUpgradeAsksAndUntilThenRefuses() async throws {
        let calls = [
            #"{"args":{},"id":1,"name":"usage.get","type":"call"}"#,
            #"{"args":{"key":"a"},"id":2,"name":"storage.get","type":"call"}"#,
        ]
        let rig = try await rig(
            [PermissionCase.entry("notify"), optionalUsage], record: record([.notify]),
            afterCode: HubRig.recordPid + FakeModuleHost.lines(calls))
        defer { rig.remove() }
        let (hub, core) = try await launch(rig)
        #expect(await waitUntil { shown(core) != nil && rig.pids.count == 1 })
        let refusal = CallRefusal.notAllowed
        #expect(
            await waitUntil {
                rig.received(
                    #"{"error":{"code":"\#(refusal.code)","message":"\#(refusal.message)"},"#
                        + #""id":1,"type":"result"}"#)
                    && rig.received(#"{"id":2,"type":"result","value":null}"#)
            })
        let ask = try #require(shown(core))
        #expect(ask.approval.kind == .newPermissions && ask.approval.new == [.readUsage])
        expectEqual(
            ApprovalView.rows(ask.approval).map(\.title), [ModulePermission.readUsage.title])
        expectEqual(core.desk.held, 1)
        expectEqual(core.record("demo").grants.allowed, [.notify])

        core.desk.answer(true, item: ask.id)
        #expect(await waitUntil { rig.pids.count == 2 })
        expectEqual(core.record("demo").grants.allowed, [.notify, .readUsage])
        #expect(core.desk.current == nil)
        await quit(hub)
        let next = try await launch(rig)
        #expect(await waitUntil { rig.pids.count == 3 })
        await core.waitForOpen()
        #expect(next.core.desk.current == nil)
        await quit(next.hub)
    }

    // Not now turns it off, leaves the run alone and isn't asked again, and the switch in
    // Settings brings it back.
    @Test func notNowIsRememberedAsOff() async throws {
        let rig = try await rig(
            [PermissionCase.entry("notify"), optionalUsage], record: record([.notify]))
        defer { rig.remove() }
        let (hub, core) = try await launch(rig)
        #expect(await waitUntil { shown(core) != nil && rig.pids.count == 1 })
        core.desk.answer(false, item: try #require(shown(core)).id)
        #expect(await waitUntil { core.record("demo").grants.removed == [.readUsage] })
        expectEqual(core.record("demo").grants.allowed, [.notify])
        await quit(hub)
        #expect(try saved(#"{"allowed":["notify"],"removed":["read-usage"]}"#, in: rig))

        let next = try await launch(rig)
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(next.core.desk.current == nil)
        let turningOn = next.core.setPermission(.readUsage, on: true, module: "demo")
        #expect(await waitUntil { shown(next.core)?.approval.kind == .switchedOn })
        next.core.desk.answer(true, item: try #require(shown(next.core)).id)
        await ended(turningOn)
        expectEqual(next.core.record("demo").grants.allowed, [.notify, .readUsage])
        await quit(next.hub)
    }

    // One permission from the manifest to the ask, a Not now, a restart on an older Bifrost that
    // doesn't know it and saves something else for the same module, and a restart on this one
    // again. It's asked about once, stays off all the way, and its call is refused every time.
    @Test func aNotNowOutlastsADowngrade() async throws {
        let rig = try await rig(
            [PermissionCase.entry("notify"), optionalUsage], record: record([.notify]),
            afterCode: HubRig.recordPid
                + FakeModuleHost.lines([#"{"args":{},"id":1,"name":"usage.get","type":"call"}"#]))
        defer { rig.remove() }
        let refusals = {
            ((try? rig.fake.received()) ?? []).filter { $0.contains(#""code":"not-allowed""#) }
                .count
        }
        let (hub, core) = try await launch(rig)
        #expect(await waitUntil { shown(core) != nil && refusals() == 1 })
        core.desk.answer(false, item: try #require(shown(core)).id)
        #expect(await waitUntil { core.record("demo").grants.removed == [.readUsage] })
        await quit(hub)

        try rename("read-usage", to: laterPermission, in: rig)
        let older = try await launch(rig)
        #expect(await waitUntil { refusals() == 2 })
        expectEqual(
            older.hub.entry("demo")?.manifest.unknownPermissions.map(\.id), [laterPermission])
        #expect(older.core.desk.current == nil)
        #expect(older.core.record("demo").grants.removed.isEmpty)
        await ended(older.core.setPermission(.notify, on: false, module: "demo"))
        await quit(older.hub)
        #expect(
            try saved(#"{"allowed":[],"removed":["notify","\#(laterPermission)"]}"#, in: rig))

        try rename(laterPermission, to: "read-usage", in: rig)
        let next = try await launch(rig)
        #expect(await waitUntil { refusals() == 3 })
        #expect(next.core.desk.current == nil)
        expectEqual(next.core.record("demo").grants.removed, [.notify, .readUsage])
        #expect(rig.pids.count == 3 && rig.links.seen.values.filter { $0 == "usage" }.isEmpty)
        await quit(next.hub)
    }

    // Gives a permission another id in demo's files and in heimdall.json, which is how these
    // tests play a Bifrost that doesn't know one this Bifrost does. The manifest's hash and the
    // folder named after it change with it, so the record is still one Bifrost trusts.
    private func rename(_ id: String, to other: String, in rig: HubRig) throws {
        let support = HubRig.support(of: rig.folder)
        let version = try #require(
            StoreText.entries(StoreText.installed, in: support).first?.object?["current"]?.object)
        let folder = try #require(version["folder"]?.string)
        let old = try #require(version["manifestSha256"]?.string)
        let swap = { (file: URL, pairs: [(String, String)]) -> Data in
            var text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            for (from, to) in pairs {
                #expect(text.contains(from))
                text = text.replacingOccurrences(of: from, with: to)
            }
            let data = Data(text.utf8)
            try data.write(to: file)
            return data
        }
        let ids = (#""\#(id)""#, #""\#(other)""#)
        let versions = InstallFolders.root(in: support).appending(path: "demo")
        let manifest = try swap(
            versions.appending(path: "\(folder)/\(ModuleFolder.manifestName)"), [ids])
        let hash = ModuleCode.sha256(of: manifest)
        let renamed = InstallFolders.folderName(manifestSha256: hash)
        try FileManager.default.moveItem(
            at: versions.appending(path: folder), to: versions.appending(path: renamed))
        _ = try swap(
            StoreText.url(StoreText.installed, in: support),
            [ids, (old, hash), (folder, renamed)])
        _ = try swap(StoreText.url(StoreText.grants, in: support), [ids])
    }

    // A quit with the question still up answers nothing, so the next launch asks it again.
    @Test func aQuitLeavesTheAskUnanswered() async throws {
        let rig = try await rig([optionalUsage], record: record([]))
        defer { rig.remove() }
        for _ in 0..<2 {
            let (hub, core) = try await launch(rig)
            #expect(await waitUntil { shown(core)?.approval.new == [.readUsage] })
            hub.stopAll()
            core.desk.panelClosed()
            await quit(hub)
            #expect(try saved(#"{"allowed":[],"removed":[]}"#, in: rig))
        }
    }

    // Closing Heimdall's panel is Not now to the question it shows. The ones behind it were never
    // seen, so they're left for each module's next start.
    @Test func closingThePanelAnswersOnlyTheAskThatShows() async throws {
        let rig = try await rig(
            [optionalUsage], ids: ["demo", "other"], record: record([]))
        defer { rig.remove() }
        let other = PanelID.module(id: "other", panel: "main")
        let (hub, core) = try await launch(rig, panels: [demoPanel, other])
        #expect(await waitUntil { core.desk.held == 2 && rig.pids.count == 2 })
        let (seen, unseen) =
            try #require(shown(core)).approval.module == "demo"
            ? ("demo", "other") : ("other", "demo")
        core.desk.panelClosed()
        #expect(await waitUntil { core.record(seen).grants.removed == [.readUsage] })
        expectEqual(core.record(unseen).grants, ModuleGrants())
        hub.restart(unseen)
        #expect(await waitUntil { shown(core)?.approval.module == unseen })
        await quit(hub)
    }

    // The first launch on a support folder as the Bifrost before the stamps wrote it. Nothing it
    // says is trusted, so the module starts with nothing, and the user is asked once for what it
    // had, never for what they'd turned off. Until then there are no calls it may make, and Allow
    // puts it all back.
    @Test func theFirstLaunchAsksForWhatAnOlderBifrostSaved() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let support = HubRig.support(of: rig.folder)
        let modules = support.appending(path: "Modules")
        try? FileManager.default.removeItem(at: modules)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixtures.appending(path: "Stores/before-stamps/Modules"),
            to: modules)
        let (hub, core) = try await launch(rig)
        #expect(await waitUntil { shown(core) != nil && rig.pids.count == 1 })
        let ask = try #require(shown(core))
        #expect(ask.approval.kind == .askAgain && ask.approval.new == [.notify, .jobs])
        expectEqual(
            ApprovalView.rows(ask.approval).map(\.title),
            [ModulePermission.notify, .jobs].map(\.title))
        #expect(core.record("demo").grants.allowed.isEmpty)
        expectEqual(core.record("demo").grants.removed, [.readUsage])
        let module = try #require(hub.entry("demo"))
        for permission in ModulePermission.allCases {
            #expect(await !core.has(permission, in: module), "\(permission)")
        }

        core.desk.answer(true, item: ask.id)
        #expect(await waitUntil { rig.pids.count == 2 })
        expectEqual(core.record("demo").grants.allowed, [.notify, .jobs])
        expectEqual(core.record("demo").grants.removed, [.readUsage])
        expectEqual(core.record("demo").dailyCap, 5)
        await quit(hub)
        try expectEqual(GrantStamps(support: support).read(), ["demo"])
        let next = try await launch(rig)
        #expect(await waitUntil { rig.pids.count == 3 })
        expectEqual(next.core.record("demo").grants.allowed, [.notify, .jobs])
        #expect(next.core.desk.current == nil)
        await quit(next.hub)
    }

    // An install whose grants never got saved has no record at all, which asks the same way.
    @Test func anInstallWithNoSavedAnswerAsks() async throws {
        let rig = try await rig([PermissionCase.entry("notify")], record: nil)
        defer { rig.remove() }
        let (hub, core) = try await launch(rig)
        #expect(await waitUntil { shown(core)?.approval.kind == .askAgain })
        expectEqual(shown(core)?.approval.new, [.notify])
        await quit(hub)
    }

    // A module with an answer on record isn't said to have none because the answer was to turn
    // everything off. Its start asks about the permission this version can now give.
    @Test func everythingTurnedOffIsAnAnswer() async throws {
        let rig = try await rig(
            [PermissionCase.entry("notify"), optionalUsage],
            record: record([], removed: [.notify]))
        defer { rig.remove() }
        let (hub, core) = try await launch(rig)
        #expect(await waitUntil { shown(core)?.approval.new == [.readUsage] })
        expectEqual(shown(core)?.approval.kind, .newPermissions)
        await quit(hub)
    }

    // A record nothing vouches for has no saved answer until the user gives one, whatever they'd
    // turned off in it, so the ask says so even once a save of something else has landed: the cap
    // on every module's jobs, or the one on its own.
    @Test(arguments: [false, true])
    func aSaveOfSomethingElseIsNoAnswer(itsOwn: Bool) async throws {
        let rig = try await rig(
            [PermissionCase.entry("notify"), optionalUsage],
            record: record([.notify], removed: [.readUsage]), stamped: false)
        defer { rig.remove() }
        let (hub, core) = try await launch(rig, panels: [])
        if itsOwn {
            core.setDailyCap(5, module: "demo")
        } else {
            core.setDailyCapInAll(100)
        }
        await core.waitForWrites()
        hub.panelOpened(demoPanel)
        #expect(await waitUntil { shown(core)?.approval.new == [.notify] })
        expectEqual(shown(core)?.approval.kind, .askAgain)
        await quit(hub)
    }

    // While the start's question is up, the switch in Settings for the same permission asks
    // nothing more, as that question is the answer to it.
    @Test func aSwitchTurnedOnMeanwhileAsksNothingMore() async throws {
        let rig = try await rig([optionalUsage], record: record([]))
        defer { rig.remove() }
        let (hub, core) = try await launch(rig)
        #expect(await waitUntil { shown(core) != nil })
        await ended(core.setPermission(.readUsage, on: true, module: "demo"))
        expectEqual(core.desk.held, 1)
        #expect(core.record("demo").grants.allowed.isEmpty)
        await quit(hub)
    }

    // A Reload asks about the build that takes over, so what the start asked goes first. Developer
    // mode going off takes it as well, unanswered, and sample mode reaches nothing real, so a
    // start in it asks nothing.
    @Test func aDevModulesAskGoesWithItsReloadAndDeveloperMode() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        let support = HubRig.support(of: rig.folder)
        try GrantStamps(support: support).delete("ideas")

        let hub = rig.anotherHub(installs: true)
        defer { hub.stopAll() }
        await hub.waitForOpen()
        let core = try #require(hub.core)
        hub.dev.setSampleData(true, for: "ideas")
        try Data(#"{"version":1}"#.utf8).write(to: folder.appending(path: SampleData.fileName))
        hub.panelOpened(PanelID.module(id: "ideas", panel: "main"))
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(core.desk.current == nil)
        hub.dev.setSampleData(false, for: "ideas")
        #expect(await waitUntil { shown(core)?.approval.kind == .askAgain })

        hub.setDeveloperMode(false)
        #expect(await waitUntil { core.desk.current == nil })
        expectEqual(core.record("ideas").grants, ModuleGrants())
        hub.setDeveloperMode(true)
        hub.panelOpened(PanelID.module(id: "ideas", panel: "main"))
        #expect(await waitUntil { shown(core)?.approval.kind == .askAgain })

        try rig.writeManifest(id: "ideas", asks: [.notify, .readUsage], in: folder)
        let reload = Task { await hub.dev.reload("ideas") }
        #expect(await waitUntil { shown(core)?.approval.kind == .reload })
        expectEqual(core.desk.held, 1)
        core.desk.answer(true, item: try #require(shown(core)).id)
        #expect(await ended(reload) == nil)
        expectEqual(core.record("ideas").grants.allowed, [.notify, .readUsage])
        #expect(core.desk.current == nil)
    }

    // A panel opened while a Reload still asks starts the module, whose own question goes behind
    // the Reload's. The Allow answers both, so nothing's left asking for what was just allowed.
    @Test func anAllowTakesTheStartsAskWithIt() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        try GrantStamps(support: HubRig.support(of: rig.folder)).delete("ideas")

        let hub = rig.anotherHub(installs: true)
        defer { hub.stopAll() }
        await hub.waitForOpen()
        let core = try #require(hub.core)
        let reload = Task { await hub.dev.reload("ideas") }
        #expect(await waitUntil { shown(core)?.approval.kind == .reload })
        hub.panelOpened(PanelID.module(id: "ideas", panel: "main"))
        #expect(await waitUntil { core.desk.held == 2 })
        core.desk.answer(true, item: try #require(shown(core)).id)
        #expect(await ended(reload) == nil)
        #expect(core.desk.current == nil && core.desk.held == 0)
        expectEqual(core.record("ideas").grants.allowed, [.notify])
    }
}
