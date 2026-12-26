import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import Heimdall

// The hub running installed modules beside dev ones. Each rig's hub has installed modules on its
// core, with the real installed store and version folders in the test's own support folder, and
// the modules run on the fake host. Installs come from prepared files or from a folder in the
// test's folder, and the tests answer Heimdall's panel as the user would.

private let demoPanel = PanelID.module(id: "demo", panel: "main")
private let demoSide = PanelID.module(id: "demo", panel: "side")
private let ideasPanel = PanelID.module(id: "ideas", panel: "main")

// The module's storage.set call of k to 1, as the host sends it, and the result it gets.
private let storageSet =
    #"{"args":{"key":"k","value":1},"id":1,"name":"storage.set","type":"call"}"#
private let storageSetDone = #"{"id":1,"type":"result","value":null}"#

// The demo module's two files with codeSha256, so they can be installed, with the panels given
// and code that names the version, so each version has its own hashes.
private func demoFiles(
    _ version: String = "1.0.0", panels: [(String, String)] = [("main", "Demo")]
) -> (manifest: Data, code: Data) {
    let code = Data("globalThis.version = \"\(version)\";\n".utf8)
    let list = panels.map { #"{"id":"\#($0.0)","title":"\#($0.1)"}"# }.joined(separator: ",")
    let manifest =
        #"{"codeSha256":"\#(ModuleCode.sha256(of: code))","framework":1,"id":"demo","#
        + #""name":"Demo","panels":[\#(list)],"permissions":[],"version":"\#(version)"}"#
    return (Data(manifest.utf8), code)
}

// The same bytes with the last of these in them changed, as an edit by hand would leave them.
private func edited(_ data: Data, at text: String) throws -> Data {
    let range = try #require(data.range(of: Data(text.utf8)))
    var changed = data
    changed[range.upperBound - 1] ^= 0x01
    return changed
}

extension HubRig {
    // The rig's installed modules, which a rig made with installs has.
    var installs: InstalledModules {
        get throws { try #require(installed) }
    }

    // Starts the install, update or going back, presses Allow or Don't on the approval it shows
    // and gives how it ended.
    func answering(
        _ allow: Bool = true,
        _ operation: @escaping @MainActor @Sendable () async -> InstallRefusal?
    ) async throws -> InstallRefusal? {
        let core = try core
        let task = Task { await operation() }
        let end = TaskEnd(task)
        #expect(await waitUntil { end.ended || core.desk.current != nil })
        if let item = core.desk.current, case .approval = item.kind {
            core.desk.answer(allow, item: item.id)
        }
        return await ended(task)
    }

    // Installs the prepared module, pressing Install.
    func install(_ prepared: PreparedInstall) async throws -> InstallRefusal? {
        let installed = try installs
        return try await answering { await installed.install(prepared) }
    }

    // The folder the installed module's current version runs from.
    func versionFolder(_ id: String = "demo") throws -> URL {
        URL(filePath: try #require(hub.entry(id)).folder, directoryHint: .isDirectory)
    }
}

@MainActor
@Suite("Module hub, installed modules", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubInstalledTests {
    init() throws { try TestSandbox.require() }

    // Decision 1: an installed module runs whatever Developer mode is, and its install asks with
    // Developer mode off, where a dev module's Load is cancelled.
    @Test func anInstalledModuleRunsWithDeveloperModeOff() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, developerMode: false, installs: true)
        defer { rig.remove() }
        #expect(try await rig.install(prepared(asks: [.notify])) == nil)
        expectEqual(rig.hub.lists.modules.map(\.id), ["demo"])
        try expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        rig.hub.panelOpened(demoPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        expectEqual(rig.runs, 1)
        #expect(rig.hub.notice(of: "demo") == nil)
        let session = try #require(rig.hub.sessions["demo"])
        #expect(session.runtime != nil)
    }

    // A module a later Bifrost installed, whose requires this build can't meet, keeps its record
    // once Bifrost goes back to this one, but its start is refused before any host spawns, with
    // the reason in its panel and on its row and what it needs in the Event log. The next
    // launch of a Bifrost that has what it needs runs it again.
    @Test func aStartThisBuildCantRunSpawnsNothing() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true, inventory: laterInventory)
        defer { rig.remove() }
        let later = try prepared(requires: laterRequires, inventory: laterInventory)
        #expect(try await rig.install(later) == nil)
        rig.hub.stopAll()

        let older = rig.anotherHub(installs: true, inventory: .current)
        defer { older.stopAll() }
        await older.waitForOpen()
        expectEqual(older.lists.modules.map(\.id), ["demo"])
        older.panelOpened(demoPanel)
        let notice = older.notice(of: "demo")
        guard case .needsNewerBifrost(let incompatibility)? = notice else {
            Issue.record("Not refused for its requires: \(String(describing: notice))")
            return
        }
        expectEqual(notice?.text, "Incompatible with this version of Bifrost.")
        #expect(notice?.action == nil)
        expectEqual(older.problem(of: "demo"), .needsNewerBifrost(incompatibility))
        expectEqual(rig.log.values.last, "demo 1.2.0 incompatible. \(needsLaterSlack)")
        #expect(older.sessions["demo"]?.runtime == nil && !rig.fake.started)
        older.stopAll()

        let updated = rig.anotherHub(installs: true, inventory: laterInventory)
        defer { updated.stopAll() }
        await updated.waitForOpen()
        updated.panelOpened(demoPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(updated.notice(of: "demo") == nil)
    }

    // M3: the start holds the module's requires to the inventory before it reads module.js, so a
    // start this build can't run never reads the code at all, rather than reading it and then
    // stopping short of the spawn. A Bifrost that can run the module reads it once to start it.
    @Test func aStartThisBuildCantRunNeverReadsItsCode() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true, inventory: laterInventory)
        defer { rig.remove() }
        let later = try prepared(requires: laterRequires, inventory: laterInventory)
        #expect(try await rig.install(later) == nil)
        rig.hub.stopAll()

        let older = rig.anotherHub(installs: true, inventory: .current)
        defer { older.stopAll() }
        let olderReads = Recorder<String>()
        older.codeRead = { entry, limits in
            olderReads.record(entry.id)
            return await ModuleFolder.code(of: entry, limits: limits)
        }
        await older.waitForOpen()
        older.panelOpened(demoPanel)
        #expect(await waitUntil { older.notice(of: "demo") != nil })
        let notice = older.notice(of: "demo")
        guard case .needsNewerBifrost? = notice else {
            Issue.record("Not refused for its requires: \(String(describing: notice))")
            return
        }
        #expect(olderReads.values.isEmpty && !rig.fake.started)
        older.stopAll()

        let updated = rig.anotherHub(installs: true, inventory: laterInventory)
        defer { updated.stopAll() }
        let updatedReads = Recorder<String>()
        updated.codeRead = { entry, limits in
            updatedReads.record(entry.id)
            return await ModuleFolder.code(of: entry, limits: limits)
        }
        await updated.waitForOpen()
        updated.panelOpened(demoPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        expectEqual(updatedReads.values, ["demo"])
    }

    // Developer mode going off ends only the dev module's run and closes only its panel. The
    // installed module keeps running and taking events, and stays on the list.
    @Test func developerModeOffLeavesInstalledModulesRunning() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        let hub = rig.hub
        #expect(try await rig.install(prepared()) == nil)
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        expectEqual(hub.lists.modules.map(\.id), ["demo", "ideas"])
        hub.panelOpened(demoPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        hub.panelOpened(ideasPanel)
        #expect(await waitUntil { rig.pids.count == 2 })
        let (demo, ideas) = (rig.pids[0], rig.pids[1])

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        expectEqual(rig.calls.closed, [ideasPanel])
        hub.panelClosed(ideasPanel)
        #expect(await waitUntil { hostGone(ideas) })
        expectEqual(hub.lists.modules.map(\.id), ["demo"])
        expectEqual(kill(demo, 0), 0)
        #expect(hub.notice(of: "demo") == nil)
        let event = ModuleEvent(handler: 4, value: .null)
        #expect(
            await waitUntil {
                hub.send(event, to: "demo")
                return rig.received(#"{"handler":4,"type":"event","value":null}"#)
            })
    }

    // R23: Developer mode going off cancels a Load's approval but leaves an install's showing,
    // and the install goes in once it's answered.
    @Test func developerModeOffKeepsAnInstallApproval() async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        let (hub, core, installed) = (rig.hub, try rig.core, try rig.installs)
        let demo = try prepared(asks: [.notify])
        let install = Task { await installed.install(demo) }
        #expect(await waitUntil { core.desk.current != nil })
        let plans = try rig.moduleFolder("plans", id: "plans", asks: [.readUsage], code: "b()")
        let load = Task { await hub.dev.load(folder: plans) }
        #expect(await waitUntil { core.desk.held == 2 })

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        await expectEqual(ended(load), .cancelled)
        expectEqual(core.desk.held, 1)
        guard case .approval(let shown)? = core.desk.current?.kind else {
            Issue.record("The desk shows \(String(describing: core.desk.current))")
            return
        }
        #expect(shown.kind == .install && shown.module == "demo")
        core.desk.answer(true, item: try #require(core.desk.current).id)
        #expect(await ended(install) == nil)
        expectEqual(hub.lists.modules.map(\.id), ["demo"])
        expectEqual(core.record("demo").grants.allowed, [.notify])
        expectEqual(core.record("plans"), ModuleRecord())
    }

    // Remove closes the installed module's panels and ends its host at once, and once
    // waitForWrites ends its record, grants, storage and version folders have all gone.
    @Test func aRemovedInstalledModuleClosesItsPanelsAndForgets() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid + FakeModuleHost.lines([storageSet]), installs: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        #expect(try await rig.install(prepared(asks: [.notify])) == nil)
        hub.panelOpened(demoPanel)
        #expect(await waitUntil { rig.received(storageSetDone) })
        let pid = try #require(rig.pids.first)
        await hub.waitForWrites()
        let support = HubRig.support(of: rig.folder)
        let storage = try #require(ModuleStorage.folder(for: "demo", in: support))
        #expect(fileExists(storage.appending(path: "storage.json").path(percentEncoded: false)))
        let versions = InstallFolders.root(in: support).appending(path: "demo")
            .path(percentEncoded: false)
        #expect(fileExists(versions))
        expectEqual(core.record("demo").grants.allowed, [.notify])

        hub.remove("demo")
        expectEqual(rig.calls.closed, [demoPanel])
        #expect(hub.lists.modules.isEmpty)
        #expect(await waitUntil { hostGone(pid) })
        await hub.waitForWrites()
        expectEqual(core.record("demo"), ModuleRecord())
        #expect(!fileExists(storage.path(percentEncoded: false)))
        #expect(!fileExists(versions))
        #expect(await InstalledModuleStore.open(folder: support).modules.isEmpty)
        expectEqual(hub.notice(of: "demo"), .notLoaded)
    }

    // An update that saves ends the running module and starts the new version, closing the
    // panel its manifest no longer names.
    @Test func anUpdateRestartsARunningModule() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        let (hub, installed) = (rig.hub, try rig.installs)
        let source = try installFolder(
            "demo-source", in: rig.folder,
            bytes: demoFiles("1.0.0", panels: [("main", "Demo"), ("side", "Side")]))
        #expect(try await rig.answering { await installed.installFromFolder(source) } == nil)
        hub.panelOpened(demoPanel)
        hub.panelOpened(demoSide)
        #expect(await waitUntil { rig.pids.count == 1 })
        let first = try #require(rig.pids.first)

        let next = demoFiles("1.1.0")
        try next.manifest.write(to: source.appending(path: ModuleFolder.manifestName))
        try next.code.write(to: source.appending(path: ModuleFolder.codeName))
        #expect(try await rig.answering { await installed.update("demo") } == nil)
        expectEqual(rig.calls.closed, [demoSide])
        #expect(await waitUntil { hostGone(first) })
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(hub.notice(of: "demo") == nil)
        expectEqual(hub.entry("demo")?.manifest.version.text, "1.1.0")
        // The second host got the new version's code.
        let codeLines = try rig.fake.received().filter(FakeModuleHost.isCodeLine)
        expectEqual(codeLines.count, 2)
        expectEqual(codeLines.last?.contains("1.1.0"), true)
    }

    // A byte changed by hand in the installed module.js, or in its manifest, stops the start
    // with the notice that says to install it again, which has no button. With the files as
    // they were installed it starts.
    @Test func editedFilesShowTheirNotice() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        let hub = rig.hub
        #expect(try await rig.install(prepared()) == nil)
        let folder = try rig.versionFolder()
        let code = folder.appending(path: ModuleFolder.codeName)
        let manifest = folder.appending(path: ModuleFolder.manifestName)
        let codeBytes = try Data(contentsOf: code)
        let manifestBytes = try Data(contentsOf: manifest)
        let edits = [
            (code, try edited(codeBytes, at: "1.2.0"), codeBytes),
            (manifest, try edited(manifestBytes, at: "Demo"), manifestBytes),
        ]
        for (file, changed, original) in edits {
            try changed.write(to: file)
            hub.panelOpened(demoPanel)
            #expect(await waitUntil { hub.notice(of: "demo") == .filesChanged })
            #expect(hub.notice(of: "demo")?.action == nil)
            expectEqual(hub.problem(of: "demo"), .filesChanged)
            hub.panelClosed(demoPanel)
            try original.write(to: file)
        }
        #expect(!rig.fake.started)
        hub.panelOpened(demoPanel)
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(hub.notice(of: "demo") == nil)
        #expect(hub.problem(of: "demo") == nil)
    }

    // An installed module's problem goes once its files do: an update, a go back to clean
    // files, a Remove through the hub, a reinstall and a Remove that didn't come through the hub
    // each leave the row with nothing to say, until a start finds edited files again.
    @Test func aFilesChangedProblemGoesWithTheFiles() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        let (hub, installed) = (rig.hub, try rig.installs)
        let source = try installFolder("demo-source", in: rig.folder, bytes: demoFiles("1.0.0"))
        #expect(try await rig.answering { await installed.installFromFolder(source) } == nil)
        // Edits the current version's module.js and opens a panel, so the start sets the
        // problem, and gives the file and the bytes it had.
        func spoil() async throws -> (URL, Data) {
            let code = try rig.versionFolder().appending(path: ModuleFolder.codeName)
            let bytes = try Data(contentsOf: code)
            try edited(bytes, at: "version").write(to: code)
            hub.panelOpened(demoPanel)
            #expect(await waitUntil { hub.problem(of: "demo") == .filesChanged })
            hub.panelClosed(demoPanel)
            return (code, bytes)
        }

        let (first, firstBytes) = try await spoil()
        let next = demoFiles("1.1.0")
        try next.manifest.write(to: source.appending(path: ModuleFolder.manifestName))
        try next.code.write(to: source.appending(path: ModuleFolder.codeName))
        #expect(try await rig.answering { await installed.update("demo") } == nil)
        #expect(hub.problem(of: "demo") == nil)

        _ = try await spoil()
        try firstBytes.write(to: first)
        #expect(try await rig.answering { await installed.goBack("demo") } == nil)
        expectEqual(hub.entry("demo")?.manifest.version.text, "1.0.0")
        #expect(hub.problem(of: "demo") == nil)

        _ = try await spoil()
        hub.remove("demo")
        #expect(hub.problem(of: "demo") == nil)
        #expect(try await rig.answering { await installed.installFromFolder(source) } == nil)
        #expect(hub.problem(of: "demo") == nil)

        _ = try await spoil()
        #expect(installed.remove("demo"))
        await hub.waitForWrites()
        #expect(hub.problem(of: "demo") == nil)
    }

    // Reload on an installed module's notice starts it afresh from its installed files, which
    // the start checks again, so an edit made since shows its notice instead of running.
    @Test func reloadOnAnInstalledModuleRestartsFromItsFiles() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid + #"if (-e "$folder/crash") { exit 1; } "#,
            installs: true)
        defer { rig.remove() }
        let hub = rig.hub
        #expect(try await rig.install(prepared()) == nil)
        #expect(rig.make("crash"))
        hub.panelOpened(demoPanel)
        #expect(await waitUntil { hub.notice(of: "demo") == .crashed })
        expectEqual(hub.notice(of: "demo")?.action, .reload)
        expectEqual(rig.pids.count, 1)

        try FileManager.default.removeItem(atPath: rig.folder.appending("crash"))
        let code = try rig.versionFolder().appending(path: ModuleFolder.codeName)
        let installed = try Data(contentsOf: code)
        try edited(installed, at: "1.2.0").write(to: code)
        hub.act(.reload, on: "demo")
        #expect(await waitUntil { hub.notice(of: "demo") == .filesChanged })
        expectEqual(rig.pids.count, 1)

        try installed.write(to: code)
        hub.restart("demo")
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(hub.notice(of: "demo") == nil)
        // A dev module's Reload has nothing to read for it.
        await expectEqual(hub.dev.reload("demo"), .folderGone)
    }

    // A panel restored at launch says nothing until installed.json has opened, then starts its
    // installed module, with Developer mode off or not yet known, and never says the module
    // isn't loaded.
    @Test func aRestoredPanelOfAnInstalledModuleWaitsForTheStore() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid, installs: true)
        defer { rig.remove() }
        #expect(try await rig.install(prepared()) == nil)
        await rig.hub.waitForWrites()
        rig.calls.developerMode = false
        for (index, told) in [true, false].enumerated() {
            let next = rig.anotherHub(told: told, installs: true)
            defer { next.stopAll() }
            next.panelOpened(demoPanel)
            #expect(next.notice(of: "demo") == nil)
            #expect(next.sessions["demo"]?.run == nil)
            var saidNotLoaded = false
            #expect(
                await waitUntil {
                    if next.notice(of: "demo") == .notLoaded { saidNotLoaded = true }
                    return rig.pids.count == index + 1
                })
            #expect(!saidNotLoaded, "told: \(told)")
            #expect(next.notice(of: "demo") == nil)
        }
    }

    // A panel of an id that's neither installed nor loaded says nothing until both lists have
    // opened, then says so with the 1C text.
    @Test func aRestoredPanelOfNothingSaysNotLoaded() async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        let stray = PanelID.module(id: "nothing", panel: "main")
        rig.hub.panelOpened(stray)
        #expect(rig.hub.notice(of: "nothing") == nil)
        #expect(await waitUntil { rig.hub.notice(of: "nothing") == .notLoaded })
        expectEqual(
            ModuleNotice.notLoaded.text,
            "This module isn't installed or loaded. Add it again from Settings > Modules.")
        #expect(ModuleNotice.notLoaded.action == nil)
        #expect(!rig.fake.started)
    }

    // R25: the folder a folder install came from is refused for Discuss like a dev module's,
    // whatever Developer mode is, as its author wrote it. Once the module's removed it's just a
    // folder again.
    @Test func theDiscussFoldersIncludeAFolderInstallsSource() async throws {
        let rig = try HubRig(developerMode: false, installs: true)
        defer { rig.remove() }
        let (hub, core, installed) = (rig.hub, try rig.core, try rig.installs)
        let source = try installFolder("demo-source", in: rig.folder, bytes: demoFiles())
        #expect(try await rig.answering { await installed.installFromFolder(source) } == nil)
        let inside = source.appending(path: ".claude", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: false)
        let ask = DiscussAsk(
            module: "other", moduleName: "Other", source: "/nonexistent/other",
            request: DiscussRequest(title: "Look", cards: []))
        guard case .success = core.desk.discuss(ask), let item = core.desk.current else {
            Issue.record("The desk refused the request.")
            return
        }
        for refused in [source, inside] {
            let start = await core.desk.startDiscuss(prompt: "Look", folder: refused, item: item.id)
            expectEqual(start, .folderRefused, "\(refused)")
        }

        hub.remove("demo")
        await hub.waitForWrites()
        let start = await core.desk.startDiscuss(prompt: "Look", folder: source, item: item.id)
        expectEqual(start, .started("row-new"))
    }

    // R22: a dev Load of an installed id, or a Reload whose folder now holds one, is refused
    // before anything's forgotten, so the installed module keeps its grants and storage. An id
    // with an install still asking is taken as well.
    @Test func aLoadOfAnInstalledIdIsRefusedAndForgetsNothing() async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        let (hub, core, installed) = (rig.hub, try rig.core, try rig.installs)
        #expect(try await rig.install(prepared(asks: [.notify])) == nil)
        let router = core.router(for: try #require(hub.entry("demo")), isOn: { true })
        let set = await router.answer(
            name: "storage.set", args: .object(["key": .string("k"), "value": .number(1)]))
        expectEqual(set, .value(.null))
        await hub.waitForWrites()
        let storage = try #require(
            ModuleStorage.folder(for: "demo", in: HubRig.support(of: rig.folder)))
        #expect(fileExists(storage.path(percentEncoded: false)))

        let copy = try rig.moduleFolder("demo-copy", id: "demo", asks: [.notify], code: "a()")
        await expectEqual(hub.dev.load(folder: copy), .duplicate("demo"))
        let ideas = try rig.moduleFolder("ideas", code: "b()")
        #expect(await hub.dev.load(folder: ideas) == nil)
        try rig.writeManifest(id: "demo", in: ideas)
        await expectEqual(hub.dev.reload("ideas"), .duplicate("demo"))
        expectEqual(hub.problem(of: "ideas"), .duplicate("demo"))
        #expect(core.desk.current == nil)
        await hub.waitForWrites()
        expectEqual(core.record("demo").grants.allowed, [.notify])
        #expect(fileExists(storage.path(percentEncoded: false)))
        expectEqual(hub.lists.modules.map(\.id), ["demo", "ideas"])

        let plans = try prepared(
            id: "plans", asks: [.notify], source: .folder(path: "/Users/test/plans"))
        let install = Task { await installed.install(plans) }
        #expect(await waitUntil { core.desk.current != nil })
        let plansFolder = try rig.moduleFolder("plans", id: "plans", code: "c()")
        await expectEqual(hub.dev.load(folder: plansFolder), .duplicate("plans"))
        core.desk.answer(true, item: try #require(core.desk.current).id)
        #expect(await ended(install) == nil)
        expectEqual(hub.lists.modules.map(\.id), ["demo", "plans", "ideas"])
        expectEqual(core.record("plans").grants.allowed, [.notify])
    }

    // While installed.json can't be saved, here as a later version's, the hub can't tell which
    // ids it holds. So a Load is refused before anything's forgotten, and so is a Reload whose
    // folder now holds another id, and the installed module keeps its answers and what it stored
    // for when its Bifrost is back. A Reload of the module that's listed goes on as before.
    @Test func aLoadIsRefusedWhileTheInstalledListCantBeRead() async throws {
        let rig = try HubRig(installs: true)
        defer { rig.remove() }
        #expect(try await rig.install(prepared(asks: [.notify])) == nil)
        let router = try rig.core.router(
            for: try #require(rig.hub.entry("demo")), isOn: { true })
        let set = await router.answer(
            name: "storage.set", args: .object(["key": .string("k"), "value": .number(1)]))
        expectEqual(set, .value(.null))
        let ideas = try rig.moduleFolder("ideas", code: "b()")
        #expect(await rig.hub.dev.load(folder: ideas) == nil)
        rig.hub.stopAll()
        await rig.hub.waitForWrites()
        let support = HubRig.support(of: rig.folder)
        let later = try StoreText.read(StoreText.installed, in: support)
            .setting(["version"], to: 2)
        try StoreText.write(later, as: StoreText.installed, in: support)
        let storage = try #require(ModuleStorage.folder(for: "demo", in: support))
            .path(percentEncoded: false)

        let hub = rig.anotherHub(installs: true)
        await hub.waitForOpen()
        let core = try #require(hub.core)
        expectEqual(hub.lists.modules.map(\.id), ["ideas"])
        let refused = { (operation: @escaping @MainActor @Sendable () async -> LoadRefusal?) in
            let task = Task { await operation() }
            let end = TaskEnd(task)
            #expect(await waitUntil { end.ended || core.desk.current != nil })
            if let item = core.desk.current { core.desk.answer(false, item: item.id) }
            return await task.value == .installedListUnreadable
        }
        let copy = try rig.moduleFolder("demo-copy", id: "demo", asks: [.notify], code: "a()")
        #expect(await refused { await hub.dev.load(folder: copy) })
        try rig.writeManifest(id: "demo", asks: [.notify], in: ideas)
        #expect(await refused { await hub.dev.reload("ideas") })
        expectEqual(hub.problem(of: "ideas"), .installedListUnreadable)
        await hub.waitForWrites()
        expectEqual(core.record("demo").grants.allowed, [.notify])
        #expect(fileExists(storage))
        try expectEqual(StoreText.read(StoreText.installed, in: support), later)

        try rig.writeManifest(id: "ideas", in: ideas)
        #expect(await hub.dev.reload("ideas") == nil)
        #expect(hub.problem(of: "ideas") == nil)
    }
}
