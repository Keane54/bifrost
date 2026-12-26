import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// What the stores under Modules keep of a file a later Bifrost wrote: the entries this one can't
// use, the fields it doesn't know and the grants of permissions it doesn't have. Each test's
// support folder is its own temporary folder.

private func devModule(_ id: String) -> DevModule {
    DevModule(
        manifest: ModuleManifest(
            id: id, name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")]),
        folder: "/Users/someone/modules/\(id)", sha256: String(repeating: "ab", count: 32))
}

private func installed(_ id: String, _ version: String = "1.2.0") throws -> InstalledModule {
    installedModule(try installFiles(version, id: id), source: try exampleSource())
}

@MainActor
@Suite("Held entries", .testTimeLimit, .waitsForCleanup)
struct HeldEntriesTests {
    // One of each kind of thing a later Bifrost can leave in installed.json: a field of an entry,
    // a kind of source, a manifest key with a requirement to go with it, and a previous version in
    // another form.
    private func laterInstalled() throws -> [JSONValue] {
        let trail = try StoreText.json(try installed("trail", "2.0.0"))
        return [
            try StoreText.json(try installed("demo")).setting(["pinned"], to: ["to": "1.x"]),
            try StoreText.json(try installed("notes"))
                .setting(["source"], to: ["kind": "registry", "name": "notes"]),
            try StoreText.json(try installed("maps"))
                .setting(["manifest", "theme"], to: "dark")
                .setting(["manifest", "requires"], to: ["slack": .number(Double(slackLater))]),
            trail.setting(["previous"], to: ["folder": "0123456789abcdef", "form": 2]),
        ]
    }

    private func laterDev() throws -> [JSONValue] {
        [
            try StoreText.json(devModule("ideas")).setting(["colour"], to: "green"),
            try StoreText.json(devModule("board"))
                .setting(["manifest", "theme"], to: "dark"),
            try StoreText.json(devModule("lists")).setting(["sha256"], to: 7),
        ]
    }

    private let laterRecords = [
        "demo": #"{"grants":{"allowed":["notify","calendar-read"],"removed":["contacts"]},"#
            + #""model":"later-model","shares":{"with":["maps"]}}"#,
        "notes": #"{"grants":7}"#,
    ]

    // A save of something else writes every entry back as it came, in its place, whether this
    // build can use it or not, and one that changes nothing leaves the same bytes.
    @Test func anUnrelatedSaveKeepsWhatItCantRead() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let entries = try laterInstalled()
        try StoreText.write(
            ["version": 1, "modules": .array(entries)], as: StoreText.installed, in: support)
        let before = try Data(contentsOf: StoreText.url(StoreText.installed, in: support))
        let store = await InstalledModuleStore.open(folder: support, log: Recorder<StoreEvent>())
        expectEqual(store.modules.map(\.id), ["demo", "trail"])
        #expect(store.modules.last?.previous == nil && store.modules.last?.olderVersion == nil)
        expectEqual(store.held.map(\.id), ["notes", "maps"])
        expectEqual(store.held.map(\.name), ["Demo", "Demo"])
        expectEqual(store.held.map(\.version), ["1.2.0", "1.2.0"])
        expectEqual(store.held.first?.why, .unreadable)
        guard case .incompatible(let found)? = store.held.last?.why else {
            Issue.record("The entry with an unmet requirement isn't incompatible")
            return
        }
        expectEqual(found.logLine, "maps 1.2.0 incompatible. \(needsLaterSlack)")
        #expect(await store.save(store.modules).value)
        try expectEqual(
            Data(contentsOf: StoreText.url(StoreText.installed, in: support)), before)
        #expect(await store.save(store.modules + [try installed("more")]).value)
        let saved = try StoreText.entries(StoreText.installed, in: support)
        #expect(Array(saved.prefix(4)) == entries && saved.count == 5)

        let dev = try laterDev()
        try StoreText.write(
            ["version": 1, "modules": .array(dev)], as: StoreText.dev, in: support)
        let devStore = await DevModuleStore.open(folder: support, log: Recorder<StoreEvent>())
        expectEqual(devStore.modules, [devModule("ideas")])
        expectEqual(devStore.held.map(\.id), ["board", "lists"])
        expectEqual(devStore.held.first?.folder, "/Users/someone/modules/board")
        await ended(devStore.replace(devStore.modules + [devModule("more")]))
        try expectEqual(
            Array(StoreText.entries(StoreText.dev, in: support).prefix(3)), dev)

        try StoreText.writeGrants(laterRecords, in: support)
        let grants = await HeimdallStore.open(folder: support, log: Recorder<StoreEvent>())
        expectEqual(grants.record("demo").grants.allowed, [.notify])
        expectEqual(grants.record("notes"), ModuleRecord())
        await ended(grants.update("more") { $0.dailyCap = 5 })
        for (id, text) in laterRecords {
            try expectEqual(StoreText.record(id, in: support), StoreText.json(text), "\(id)")
        }
    }

    // A manifest with more panels than this Bifrost has room for never comes out of the stores as a
    // module, whether what it requires is met or not, so nothing that draws eight of them sees it.
    @Test func anEntryWithTwentyPanelsIsHeld() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let panels = JSONValue.array(
            (1...20).map { ["id": .string("p\($0)"), "title": "Panel"] })
        let maps = try StoreText.json(try installed("maps"))
            .setting(["manifest", "panels"], to: panels)
        let notes = try StoreText.json(try installed("notes"))
            .setting(["manifest", "panels"], to: panels)
            .setting(["manifest", "requires"], to: ["slack": .number(Double(slackLater))])
        try StoreText.write(
            ["version": 1, "modules": [maps, notes]], as: StoreText.installed, in: folder.url)
        let store = await InstalledModuleStore.open(
            folder: folder.url, log: Recorder<StoreEvent>())
        #expect(store.modules.isEmpty && store.held.map(\.id) == ["maps", "notes"])
        expectEqual(store.held.first?.why, .unreadable)
        guard case .incompatible(let found)? = store.held.last?.why else {
            Issue.record("The entry with an unmet requirement isn't incompatible")
            return
        }
        expectEqual(found.logLine, "notes 1.2.0 incompatible. \(needsLaterSlack)")
    }

    // Three launches of this build, each saving something of its own, leave a later Bifrost
    // everything it had. A record this build changes at each launch, as a job's start does, still
    // has what only a later one knows at its top and inside its grants, where a permission could
    // be narrowed.
    @Test func downSavesAndUpAgainRestoresEverything() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let (entries, dev) = (try laterInstalled(), try laterDev())
        try StoreText.write(
            ["version": 1, "modules": .array(entries)], as: StoreText.installed, in: support)
        try StoreText.write(
            ["version": 1, "modules": .array(dev)], as: StoreText.dev, in: support)
        let changing = #"{"grants":{"allowed":["llm-jobs","calendar-read"],"removed":["discuss"],"#
            + #""limits":{"llm-jobs":["weekdays"]}},"shares":{"with":["maps"]}}"#
        try StoreText.writeGrants(
            laterRecords.merging(["changing": changing]) { $1 }, in: support)
        for launch in 1...3 {
            let store = await InstalledModuleStore.open(
                folder: support, log: Recorder<StoreEvent>())
            #expect(await store.save(store.modules + [try installed("more-\(launch)")]).value)
            let devStore = await DevModuleStore.open(folder: support, log: Recorder<StoreEvent>())
            await ended(devStore.replace(devStore.modules + [devModule("more-\(launch)")]))
            let grants = await HeimdallStore.open(folder: support, log: Recorder<StoreEvent>())
            await ended(grants.addDiscussSession("session-\(launch)"))
            await ended(grants.update("changing") { $0.jobsToday = launch })
        }
        let changed = try #require(try StoreText.record("changing", in: support)?.object)
        expectEqual(changed["jobsToday"], 3)
        for key in ["grants", "shares"] {
            try expectEqual(changed[key], StoreText.json(changing).object?[key], "\(key)")
        }
        try expectEqual(
            Array(StoreText.entries(StoreText.installed, in: support).prefix(4)), entries)
        try expectEqual(Array(StoreText.entries(StoreText.dev, in: support).prefix(3)), dev)
        for (id, text) in laterRecords {
            try expectEqual(StoreText.record(id, in: support), StoreText.json(text), "\(id)")
        }
        let later = await InstalledModuleStore.open(
            folder: support, inventory: laterInventory, log: Recorder<StoreEvent>())
        expectEqual(later.held.map(\.id), ["notes", "maps"])
    }

    // An entry that changes, as when a check pins a repo's id, keeps the fields and the previous
    // version only a later Bifrost can read. One that's installed again after a Remove starts from
    // nothing, and one a Remove couldn't save takes its own entry back.
    @Test func aChangedEntryKeepsWhatItDoesntKnow() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let previous: JSONValue = ["folder": "0123456789abcdef", "form": 2]
        let entry = try StoreText.json(try installed("demo"))
            .setting(["repoID"], to: .null).setting(["pinned"], to: true)
            .setting(["previous"], to: previous)
        try StoreText.write(
            ["version": 1, "modules": [entry]], as: StoreText.installed, in: support)
        let store = await InstalledModuleStore.open(folder: support, log: Recorder<StoreEvent>())
        let demo = try #require(store.modules.first)
        var pinned = demo
        pinned.repoID = 7
        #expect(await store.save([pinned]).value)
        var saved = try StoreText.entries(StoreText.installed, in: support)
        expectEqual(saved, [entry.setting(["repoID"], to: 7)])

        #expect(await store.save([]).value)
        #expect(await store.save([demo]).value)
        try expectEqual(StoreText.entries(StoreText.installed, in: support), [entry])

        #expect(await store.save([]).value)
        #expect(await store.save([try installed("demo", "1.3.0")]).value)
        saved = try StoreText.entries(StoreText.installed, in: support)
        #expect(saved.first?.object?["pinned"] == nil && saved.first?.object?["previous"] == .null)
    }

    // The first entry with an id that can be trusted wins, wherever it is, and with none the
    // first one is held. The others go, and the log names them.
    @Test func theFirstTrustedDuplicateWins() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let bad = { (id: String, mark: String) in
            try StoreText.json(try installed(id)).setting(["source"], to: ["kind": .string(mark)])
        }
        let entries = [
            try bad("demo", "first"), try StoreText.json(try installed("demo", "1.0.0")),
            try StoreText.json(try installed("demo", "2.0.0")), try bad("notes", "first"),
            try bad("notes", "second"),
            try StoreText.json(try installed("maps")).setting(["id"], to: "../maps"),
        ]
        try StoreText.write(
            ["version": 1, "modules": .array(entries)], as: StoreText.installed, in: support)
        let log = Recorder<StoreEvent>()
        let store = await InstalledModuleStore.open(folder: support, log: log)
        expectEqual(store.modules.map(\.current.version.text), ["1.0.0"])
        expectEqual(store.held.map(\.id), ["notes"])
        guard case .defaulted(_, let keys)? = log.values.first else {
            Issue.record("Nothing was logged")
            return
        }
        expectEqual(
            keys,
            [
                "modules[0]", "modules[2] (demo)", "modules[3]", "modules[4]",
                "modules[5] (..?maps)",
            ])
        #expect(await store.save(store.modules).value)
        try expectEqual(
            StoreText.entries(StoreText.installed, in: support), [entries[1], entries[3]])
    }

    // An unknown id answers to nothing here and goes back sorted, an id in both lists is off, an
    // Allow keeps only the ones its manifest still asks for, and one no manifest could name goes.
    @Test func unknownGrantsAreKeptAndGiveNothing() throws {
        let text = #"{"allowed":["notify","zoo","calendar-read","contacts"],"#
            + #""removed":["contacts","Bad id"]}"#
        var grants = try JSONDecoder().decode(ModuleGrants.self, from: Data(text.utf8))
        #expect(grants.allowed == [.notify] && grants.removed.isEmpty)
        expectEqual(grants.unknownAllowed, ["calendar-read", "zoo"])
        expectEqual(grants.unknownRemoved, ["contacts"])
        let saved = try StoreText.json(grants)
        expectEqual(saved.object?["allowed"], ["notify", "calendar-read", "zoo"])
        expectEqual(saved.object?["removed"], ["contacts"])
        let list = "[\(PermissionCase.entry("calendar-read", PermissionCase.optional))]"
        let manifest = try ModuleManifest.parse(OptionalPermissionTests.json(permissions: list))
            .get()
        grants.allow(manifest)
        #expect(grants.unknownAllowed == ["calendar-read"] && grants.unknownRemoved.isEmpty)
        #expect(grants.allowed.isEmpty)
    }

    // A permission the user turned off on a later Bifrost is still off after this one, which
    // doesn't know it, has run and saved. Its place here is taken by notify under another name, as
    // no build of the tests knows a permission this one doesn't.
    @Test func aPermissionDeniedThenUnknownThenKnownStaysOff() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        try StoreText.writeGrants(
            ["demo": #"{"grants":{"allowed":["read-usage"],"removed":["calendar-read"]}}"#],
            in: support)
        let down = await HeimdallStore.open(folder: support, log: Recorder<StoreEvent>())
        #expect(down.record("demo").grants.removed.isEmpty)
        await ended(down.update("demo") { $0.dailyCap = 5 })
        await ended(down.update("notes") { $0.dailyCap = 6 })
        let file = StoreText.url(StoreText.grants, in: support)
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        try Data(text.replacingOccurrences(of: "calendar-read", with: "notify").utf8)
            .write(to: file)
        let up = await HeimdallStore.open(folder: support, log: Recorder<StoreEvent>())
        let grants = up.record("demo").grants
        expectEqual(grants.removed, [.notify])
        let list = "[\(PermissionCase.entry("notify", PermissionCase.optional))]"
        let manifest = try ModuleManifest.parse(OptionalPermissionTests.json(permissions: list))
            .get()
        #expect(!grants.has(.notify, in: manifest) && grants.unapproved(in: manifest).isEmpty)
    }

    // A record this build can't read allows nothing and stays as it is until the module gets a new
    // one, and a Remove takes it.
    @Test func anUnreadableRecordStaysUntilItsReplaced() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let odd = #"{"grants":7}"#
        try StoreText.writeGrants(["demo": odd, "notes": odd], in: support)
        let store = await HeimdallStore.open(folder: support, log: Recorder<StoreEvent>())
        #expect(store.records.isEmpty && store.knows("demo") && store.knows("notes"))
        await ended(store.update("demo") { $0.grants.allowed = [.notify] })
        await ended(store.forget("notes"))
        let next = await HeimdallStore.open(folder: support, log: Recorder<StoreEvent>())
        expectEqual(next.record("demo").grants.allowed, [.notify])
        #expect(!next.knows("notes"))
    }

    // MARK: Installed modules

    private func rig(
        _ entries: [JSONValue], steps: WriteSteps = .system, records: [String: String] = [:]
    ) throws -> InstallRig {
        try InstallRig(steps: steps) { support in
            try StoreText.write(
                ["version": 1, "modules": .array(entries)], as: StoreText.installed, in: support)
            try StoreText.writeGrants(records, in: support)
            for entry in entries {
                guard let id = entry.object?["id"]?.string else { continue }
                try FileManager.default.createDirectory(
                    at: InstallFolders.root(in: support).appending(path: "\(id)/0123456789abcdef"),
                    withIntermediateDirectories: true)
            }
        }
    }

    // A held id belongs to the module that has it, so nothing else can be installed as it.
    @Test func aHeldIdIsTaken() async throws {
        let entry = try StoreText.json(try installed("demo"))
            .setting(["source"], to: ["kind": "registry"])
        let rig = try rig([entry])
        defer { rig.remove() }
        await rig.installed.waitForOpen()
        #expect(rig.installed.modules.isEmpty && rig.installed.held.map(\.id) == ["demo"])
        #expect(rig.core.lists.claims("demo"))
        #expect(
            rig.core.lists.installedEntry("demo") == nil && rig.core.lists.installedEntries.isEmpty)
        await expectEqual(rig.installed.install(try prepared()), .alreadyInstalled("demo"))
        #expect(rig.core.desk.current == nil)
        try expectEqual(StoreText.entries(StoreText.installed, in: rig.support), [entry])
    }

    // A Remove needs only the id: the entry, its folder and what the user allowed all go, and one
    // that can't be saved puts the entry back with all of that.
    @Test func removeWorksWithoutAManifest() async throws {
        let saves = FailingSaves()
        let records = ["demo": #"{"grants":{"allowed":["notify"],"removed":[]}}"#]
        let rig = try rig([["id": "demo"]], steps: saves.steps, records: records)
        defer { rig.remove() }
        await rig.installed.waitForOpen()
        await rig.core.waitForOpen()
        expectEqual(rig.installedFolders, ["demo", "demo/0123456789abcdef"])
        #expect(rig.installed.remove("demo"))
        #expect(rig.installed.held.isEmpty)
        await rig.installed.waitForWrites()
        expectEqual(rig.installed.held.map(\.id), ["demo"])
        expectEqual(rig.core.record("demo").grants.allowed, [.notify])
        #expect(!rig.installedFolders.isEmpty && rig.changes.isEmpty)

        saves.letThrough()
        #expect(rig.installed.remove("demo"))
        await rig.installed.waitForWrites()
        #expect(rig.installed.held.isEmpty && rig.installedFolders.isEmpty)
        expectEqual(rig.changes, [.removed("demo")])
        expectEqual(rig.core.record("demo"), ModuleRecord())
        #expect(!rig.core.lists.claims("demo"))
        #expect(try StoreText.entries(StoreText.installed, in: rig.support).isEmpty)
        #expect(try StoreText.record("demo", in: rig.support) == nil)
    }
}
