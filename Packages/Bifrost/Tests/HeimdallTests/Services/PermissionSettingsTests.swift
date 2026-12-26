import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Where heimdall.json keeps what a permission may reach, such as slack-read's channels, and that
// it goes with the permission: on a full disk, in a record nothing vouches for, across an update
// that drops it, and on an older Bifrost that doesn't know it. laterPermission plays one of those,
// and gets a known permission's name in the file for the way back up.

// Every setting a record can hold, as Bifrost writes them.
private let jobs = #""llm-jobs":{"dailyCap":5,"model":"opus","suggests":{"dailyCap":20}}"#
private let links = #""open-links":{"hosts":["example.com","b.example"]}"#
private let slack = #""slack-read":{"workspaces":{"T0EXAMPLE1":["C0123ABCD","C0456EFGH"]}}"#
private let noSlack = #""slack-read":{"workspaces":{}}"#
private let later = #""\#(laterPermission)":{"channels":["C0123ABCD"],"deep":[1,{"a":null}]}"#

// The same three as Bifrost Dev builds wrote them before settings had a place of their own. The
// channels don't say which workspace they're from, so none of them count.
private let loose = #""channels":["C0123ABCD","C0456EFGH"],"dailyCap":5,"#
    + #""hosts":["example.com","b.example"],"model":"opus","suggests":{"dailyCap":20}"#

private func ids(_ list: [String]) -> String {
    list.map { "\"\($0)\"" }.joined(separator: ",")
}

private func record(_ allowed: [String], removed: [String] = [], _ fields: String) -> String {
    #"{"grants":{"allowed":[\#(ids(allowed))],"removed":[\#(ids(removed))]},"#
        + #""jobDay":null,"jobsToday":0,\#(fields)}"#
}

private func settings(_ entries: String...) -> String {
    #""settings":{\#(entries.joined(separator: ","))}"#
}

private let everything = ["notify", "llm-jobs", "slack-read", "open-links"]

private func entry(_ asks: [String], fields: String? = nil) throws -> ModuleEntry {
    let bytes = moduleBytes(entries: asks.map { PermissionCase.entry($0) }, fields: fields)
    let manifest = try ModuleManifest.parse(bytes.manifest).get()
    return DevModule(manifest: manifest, folder: "/tmp/demo", sha256: "").entry
}

// A setting's fields by the names the file has for them, and how far an entry of it reaches.
private protocol SettingFields {
    var names: Set<String> { get }
    func reach(of entry: String) throws -> SettingReach
}

extension PlaceOf: SettingFields {
    fileprivate var names: Set<String> { Set(Setting.Keys.allCases.map(\.stringValue)) }

    fileprivate func reach(of entry: String) throws -> SettingReach {
        try JSONDecoder().decode(Setting.self, from: Data(entry.utf8)).reach(on: true)
    }
}

@MainActor
@Suite("Permission settings", .testTimeLimit, .waitsForCleanup)
struct PermissionSettingsTests {
    private func open(_ support: URL, steps: WriteSteps = .system) async -> HeimdallStore {
        await HeimdallStore.open(
            folder: support, clock: ManualClock(), log: Recorder<StoreEvent>(), steps: steps)
    }

    private func written(_ support: URL) throws -> JSONValue? {
        try StoreText.record("demo", in: support)
    }

    // A core on heimdall.json as it's written here, as Bifrost's next launch would be.
    private func launch(_ rig: CoreRig, _ module: ModuleEntry) async -> HeimdallCore {
        let core = rig.anotherCore()
        core.lists.list(module)
        await core.waitForOpen()
        return core
    }

    // MARK: The shape

    // A record nothing vouches for keeps none of what its permissions reached, whether they were on
    // or off and whether this Bifrost knows them, as the file may be older than the last thing the
    // user took away. The daily cap they picked stays, as it only ever makes an Allow give less,
    // and it's still there once something else has been saved and Bifrost has started again.
    @Test(arguments: [settings(jobs, links, slack, later), loose])
    func aWithdrawnRecordKeepsOnlyItsCap(fields: String) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let grants = (allowed: ["notify", "llm-jobs", laterPermission], off: ["slack-read"])
        try StoreText.writeGrants(
            ["demo": record(grants.allowed, removed: grants.off, fields)], in: folder.url,
            stamped: [])
        var store = await open(folder.url)
        await ended(store.addDiscussSession("session"))
        let cap = #""llm-jobs":{"dailyCap":5,"model":null,"suggests":null}"#
        try expectEqual(
            written(folder.url),
            StoreText.json(
                record([], removed: ["slack-read"], settings(cap, noSlack))))
        for _ in 0..<2 {
            let read = store.record("demo")
            #expect(read.grants.allowed.isEmpty && read.channels.isEmpty && read.hosts == nil)
            #expect(read.dailyCap == 5 && read.model == nil && read.suggests == nil)
            store = await open(folder.url)
        }
    }

    // A permission keeps its settings through a change to something else, and while its switch is
    // off, for when it's turned back on. One this Bifrost doesn't know goes back as it came, and so
    // does a field only a later one knows inside the settings of a permission this one has.
    @Test(arguments: [true, false])
    func anAnsweredPermissionKeepsItsSettings(on: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let slack =
            #""slack-read":{"workspaces":{"T0EXAMPLE1":["C0123ABCD"]},"threads":false}"#
        let answered = everything + [laterPermission]
        let text = record(
            on ? answered : ["read-usage"], removed: on ? ["read-usage"] : answered,
            settings(jobs, links, slack, later, #""notify":{"quiet":true}"#))
        try StoreText.writeGrants(["demo": text], in: folder.url)
        let store = await open(folder.url)
        await ended(store.update("demo") { $0.jobsToday = 1 })
        try expectEqual(
            written(folder.url),
            StoreText.json(text).setting(["jobsToday"], to: 1))
        let read = store.record("demo")
        #expect(read.channels == ["C0123ABCD"] && read.hosts == ["example.com", "b.example"])
        #expect(read.dailyCap == 5 && read.model == .opus)
    }

    // MARK: What takes them

    // An update that no longer asks for a permission takes its settings with the grant, known or
    // not, the picks for its jobs among them. One that's off goes the same way when this Bifrost
    // doesn't know it, while one it knows stays off and keeps its settings, as nothing is given
    // back until the user turns it on again.
    @Test(arguments: [true, false])
    func anUpdateThatDropsAPermissionTakesItsSettings(on: Bool) async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        await rig.core.waitForOpen()
        let support = CoreRig.support(of: rig.folder)
        try StoreText.writeGrants(
            [
                "demo": on
                    ? record(everything + [laterPermission], settings(jobs, links, slack, later))
                    : record(
                        ["notify"], removed: ["slack-read", laterPermission],
                        settings(slack, later))
            ], in: support)
        let demo = try entry(["notify"])
        let core = await launch(rig, demo)
        defer { core.stopAll() }
        core.allow(demo)
        await core.waitForWrites()
        let left = on
            ? record(["notify"], settings())
            : record(["notify"], removed: ["slack-read"], settings(slack))
        try expectEqual(written(support), StoreText.json(left))
    }

    enum Lost: CaseIterable { case withdrawn, dropped }

    // An older Bifrost takes a later permission's settings along with its grant, whether nothing
    // vouched for the record or an update dropped the permission. So once the user's back on the
    // Bifrost that knows it, the ask says that choosing comes next, and the Allow gives nothing
    // that was chosen before.
    @Test(arguments: Lost.allCases)
    func aLaterSettingNeverComesBackUnasked(lost: Lost) async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        await rig.core.waitForOpen()
        let support = CoreRig.support(of: rig.folder)
        try StoreText.writeGrants(
            ["demo": record(["notify", laterPermission], settings(later))], in: support,
            stamped: lost == .withdrawn ? [] : nil)
        let quiet = try entry(["notify"])
        let down = await launch(rig, quiet)
        switch lost {
        case .withdrawn: down.setDailyCap(7, module: "demo")
        case .dropped: down.allow(quiet)
        }
        down.stopAll()
        await down.waitForWrites()
        let left = try #require(written(support)?.object?["settings"]?.object)
        #expect(left[laterPermission] == nil)

        let file = StoreText.url(StoreText.grants, in: support)
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        try Data(text.replacingOccurrences(of: laterPermission, with: "slack-read").utf8)
            .write(to: file)
        let demo = try entry(["notify", "slack-read"])
        let up = await launch(rig, demo)
        defer { up.stopAll() }
        let asking = Task { await up.approve(demo, kind: .load) }
        #expect(await waitUntil { up.desk.current != nil })
        guard let item = up.desk.current, case .approval(let approval) = item.kind else {
            Issue.record("Nothing was asked.")
            return
        }
        #expect(approval.new.contains(.slackRead) && approval.slackConnected == false)
        up.desk.answer(true, item: item.id)
        #expect(await ended(asking))
        #expect(up.kept("demo").isEmpty)
        guard case .channels? = up.desk.current?.kind else {
            Issue.record("No picker followed the Allow.")
            return
        }
    }

    // A cap the user picked never raises what the ask shows, and one below it still holds after an
    // Allow, whichever shape the file with no stamp was in.
    @Test(arguments: [(5, 5), (30, 20)], [true, false])
    func aLowerCapOutlivesAWithdrawal(caps: (picked: Int, gives: Int), old: Bool) async throws {
        let rig = try CoreRig()
        defer { rig.remove() }
        await rig.core.waitForOpen()
        let picked = #""dailyCap":\#(caps.picked)"#
        try StoreText.writeGrants(
            ["demo": record(["llm-jobs"], old ? picked : settings(#""llm-jobs":{\#(picked)}"#))],
            in: CoreRig.support(of: rig.folder), stamped: [])
        let demo = try entry(["llm-jobs"], fields: #""suggests":{"dailyCap":20}"#)
        let core = await launch(rig, demo)
        defer { core.stopAll() }
        #expect(!core.policy(demo).allowed && core.record("demo").dailyCap == caps.picked)
        core.allow(demo)
        #expect(core.policy(demo).allowed && core.policy(demo).cap == caps.gives)
    }

    // MARK: Files from Bifrost Dev and from a text editor

    // Bifrost Dev builds wrote each setting loose on the record. They're read as they were, apart
    // from the channels, a record nothing changes goes back as it came, and the first change writes
    // only the new shape.
    @Test func aRecordWithLooseSettingsIsReadAndWrittenInTheNewShape() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let text = record(everything, loose)
        try StoreText.writeGrants(["demo": text], in: folder.url)
        let store = await open(folder.url)
        let read = store.record("demo")
        #expect(!read.keepsChannels)
        expectEqual(read.hosts, ["example.com", "b.example"])
        #expect(read.dailyCap == 5 && read.model == .opus)
        expectEqual(read.suggests, JobSuggestion(dailyCap: 20))
        await ended(store.addDiscussSession("session"))
        try expectEqual(written(folder.url), StoreText.json(text))
        await ended(store.update("demo") { $0.jobsToday = 1 })
        try expectEqual(
            written(folder.url),
            StoreText.json(record(everything, settings(jobs, links, noSlack)))
                .setting(["jobsToday"], to: 1))
        await expectEqual(open(folder.url).record("demo"), store.record("demo"))
    }

    // An older Bifrost Dev build that opens the new shape can't see the settings, so it keeps them
    // and writes its own beside them. Each is then the narrower of the two, so a host the user left
    // out there doesn't come back, and nor does a higher cap from either side. The channels go, as
    // the ones that build wrote have no workspace.
    @Test(arguments: [
        (#""channels":["C0123ABCD","C0789IJKL"],"hosts":["example.com"],"dailyCap":3"#, 3),
        (#""channels":["C0123ABCD"],"hosts":["example.com","c.example"],"dailyCap":400"#, 5),
        (#""channels":["C0123ABCD"],"hosts":["example.com"],"suggests":{"dailyCap":2}"#, 2),
        (#""channels":["C0123ABCD"],"hosts":["example.com"],"dailyCap":null,"suggests":null"#, 5),
    ])
    func looseSettingsBesideNewOnesOnlyNarrow(beside: String, cap: Int) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let both = settings(jobs, links, slack) + "," + beside
        try StoreText.writeGrants(["demo": record(everything, both)], in: folder.url)
        let store = await open(folder.url)
        let read = store.record("demo")
        #expect(!read.keepsChannels && read.hosts == ["example.com"])
        #expect(read.dailyCap == cap && read.model == .opus)
        await ended(store.update("demo") { $0.jobsToday = 1 })
        let saved = try #require(written(folder.url)?.object)
        expectEqual(Set(saved.keys), ["grants", "jobDay", "jobsToday", "settings"])
        await expectEqual(open(folder.url).record("demo"), store.record("demo"))
    }

    // What the last build with loose settings really left after the user unticked a channel and set
    // a lower cap in it, on a file in the new shape. The cap holds, no channel counts until the
    // user chooses again, and it never saw the hosts, so opening links straight away is asked about
    // again.
    @Test func aFileAnOlderDevBuildWroteOverKeepsWhatItTook() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let written = settings(jobs, links, slack)
            + #","channels":["C0123ABCD"],"dailyCap":3,"hosts":null,"model":null,"suggests":null"#
        try StoreText.writeGrants(["demo": record(everything, written)], in: folder.url)
        let read = await open(folder.url).record("demo")
        expectEqual(read.grants.allowed, [.notify, .jobs, .slackRead, .openLinks])
        #expect(!read.keepsChannels && read.dailyCap == 3 && read.hosts == nil)
        let links = PermissionCase.entry("open-links", #","hosts":["example.com"]"#)
        let demo = try ModuleManifest.parse(moduleBytes(entries: [links]).manifest).get()
        expectEqual(read.allowedHosts(in: demo), [])
        expectEqual(read.unapproved(in: demo, standardCap: 50), [.openLinks])
    }

    // Settings written by hand under a permission the user hasn't answered are nobody's, so they
    // aren't read and an Allow can't give them, in either shape. One that's in both lists is off.
    @Test(arguments: [settings(links, slack, later, #""Bad id":{"a":1}"#), loose])
    func settingsNobodyAnsweredForArentRead(fields: String) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try StoreText.writeGrants(
            [
                "demo": record(["notify"], fields),
                "both": record(["notify", "slack-read"], removed: ["slack-read"], fields),
            ], in: folder.url)
        let store = await open(folder.url)
        #expect(store.record("demo").channels.isEmpty && store.record("demo").hosts == nil)
        #expect(store.record("demo").model == nil && store.record("demo").suggests == nil)
        expectEqual(
            store.record("both").channels, (fields == loose ? [] : ["C0123ABCD", "C0456EFGH"]))
        #expect(!store.record("both").grants.allowed.contains(.slackRead))
        await ended(store.update("demo") { $0.jobsToday = 1 })
        let saved = try #require(written(folder.url)?.object?["settings"]?.object)
        #expect(Set(saved.keys).isSubset(of: ["llm-jobs"]))
    }

    // An entry that can't be read takes the strict end and never the generous one, whether it's
    // the whole of the settings, one permission's or a value inside one.
    @Test(arguments: [
        #""settings":[]"#, #""settings":"none""#, #""settings":null"#,
        settings(#""llm-jobs":7,"open-links":"any","slack-read":["C0123ABCD"]"#),
        settings(#""llm-jobs":null,"open-links":null,"slack-read":null"#),
        settings(
            #""llm-jobs":{"dailyCap":"no"},"open-links":{"hosts":"any"},"#
                + #""slack-read":{"workspaces":{"T0EXAMPLE1":{"a":1}}}"#),
        settings(
            #""llm-jobs":{"dailyCap":0},"open-links":{"hosts":7},"#
                + #""slack-read":{"channels":["C0123ABCD"],"workspaces":["C0123ABCD"]}"#),
    ])
    func settingsThatCantBeReadTakeTheStrictEnd(fields: String) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try StoreText.writeGrants(["demo": record(everything, fields)], in: folder.url)
        let read = await open(folder.url).record("demo")
        expectEqual(read.grants.allowed, [.notify, .jobs, .slackRead, .openLinks])
        #expect(!read.keepsChannels && read.hosts == [] && read.dailyCap == 1)
        expectEqual(read.reach.settings[.jobs]?.cap, 1)
    }

    // MARK: A disk that refuses the write

    // An edit that leaves the module with less of the permission than the record above gives it,
    // or nil for one that's only on or off. A new permission doesn't compile until it has a row
    // here, and the test holds the row to what the record says of it.
    private static func narrowing(_ permission: ModulePermission)
        -> (@Sendable (inout ModuleRecord) -> Void)?
    {
        switch permission {
        case .jobs: { $0.dailyCap = 3 }
        case .slackRead: { $0.channels = ["C0123ABCD"] }
        case .openLinks: { $0.hosts = ["example.com"] }
        case .notify, .readSessions, .readUsage, .readServiceStatus, .jobsAuto, .discuss: nil
        }
    }

    // For each field of a permission's setting, entries before and after a change to that field
    // alone that leaves the module less than it had. A field that has no say in what a module may
    // reach has none, with a comment that says why.
    private static func narrowed(_ permission: ModulePermission)
        -> [String: [(before: String, after: String)]]
    {
        switch permission {
        case .jobs:
            [
                "suggests": [
                    (#"{"suggests":{"dailyCap":20}}"#, #"{"suggests":{"dailyCap":5}}"#),
                    (#"{"suggests":{"model":"opus"}}"#, #"{"suggests":{"model":"haiku"}}"#),
                ],
                "model": [(#"{"model":"opus"}"#, #"{"model":"haiku"}"#)],
                "dailyCap": [(#"{"dailyCap":20}"#, #"{"dailyCap":5}"#)],
            ]
        case .slackRead:
            [
                // An untick, a whole workspace gone, and the same id moved to another workspace or
                // taken from one of two that have it.
                "workspaces": [
                    (
                        #"{"workspaces":{"T0EXAMPLE1":["C0123ABCD","C0456EFGH"]}}"#,
                        #"{"workspaces":{"T0EXAMPLE1":["C0123ABCD"]}}"#
                    ),
                    (#"{"workspaces":{"T0EXAMPLE1":["C0123ABCD"]}}"#, #"{"workspaces":{}}"#),
                    (
                        #"{"workspaces":{"T0EXAMPLE1":["C0123ABCD"]}}"#,
                        #"{"workspaces":{"T0EXAMPLE2":["C0123ABCD"]}}"#
                    ),
                    (
                        #"{"workspaces":{"T0EXAMPLE1":["C0123ABCD"],"T0EXAMPLE2":["C0123ABCD"]}}"#,
                        #"{"workspaces":{"T0EXAMPLE2":["C0123ABCD"]}}"#
                    ),
                ],
                // What Bifrost Dev wrote before workspaces, which gives a module nothing.
                "channels": [],
            ]
        case .openLinks:
            [
                "hosts": [
                    (#"{"hosts":["example.com","b.example"]}"#, #"{"hosts":["example.com"]}"#)
                ]
            ]
        case .notify, .readSessions, .readUsage, .readServiceStatus, .jobsAuto, .discuss: [:]
        }
    }

    // The stamp only goes when a setting's reach says there's less, so a field reach forgets could
    // come back after a full disk. Every field has to be in the list above, which a new one isn't
    // until somebody has said whether it's part of the reach, and then the reach has to agree.
    @Test(arguments: ModulePermission.allCases)
    func everyFieldOfASettingIsInItsReachOrSaysWhyNot(permission: ModulePermission) throws {
        let narrowed = Self.narrowed(permission)
        guard let place = permission.setting else {
            #expect(narrowed.isEmpty)
            return
        }
        let fields = try #require(place as? any SettingFields)
        expectEqual(Set(narrowed.keys), fields.names)
        for (name, changes) in narrowed {
            for change in changes {
                let (before, after) = (
                    try fields.reach(of: change.before), try fields.reach(of: change.after)
                )
                #expect(after.isLess(than: before), "\(name)")
            }
        }
    }

    // Narrowing any permission's setting takes the stamp at once, so when the disk refuses the
    // write a restart gives nothing back, neither the grant nor what the setting held. The file
    // still has the older shape here half the time, as a save that fails is also one that never
    // moved it. That shape has no channels to narrow, as they had no workspace.
    @Test(arguments: ModulePermission.allCases, [settings(jobs, links, slack), loose])
    func aNarrowedSettingStaysNarrowOnAFullDisk(permission: ModulePermission, fields: String)
        async throws
    {
        let edit = Self.narrowing(permission)
        expectEqual((edit == nil), (permission.setting == nil))
        guard let edit, permission != .slackRead || fields != loose else { return }
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let text = record(everything, fields)
        try StoreText.writeGrants(["demo": text], in: folder.url)
        let saves = FailingSaves()
        let store = await open(folder.url, steps: saves.steps)
        store.update("demo", edit)
        #expect(await waitUntil { store.taken["demo"]?.state == .unsaved })
        expectEqual(store.taken["demo"]?.permissions, [permission])
        try expectEqual(written(folder.url), StoreText.json(text))

        let next = await open(folder.url).record("demo")
        #expect(next.grants.allowed.isEmpty && !next.keepsChannels && next.hosts == nil)
        #expect(next.model == nil && next.suggests == nil && next.dailyCap == 5)

        saves.letThrough()
        await store.retryNow()
        await expectEqual(open(folder.url).record("demo"), store.record("demo"))
    }

    // A channel left out just after slack-read went back on stays out when neither change reached
    // the disk, as the file still has the switch off with both channels under it.
    @Test func aChannelLeftOutAfterTurningOnStaysOutOnAFullDisk() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try StoreText.writeGrants(
            ["demo": record(["notify"], removed: ["slack-read"], settings(slack))], in: folder.url)
        let store = await open(folder.url, steps: FailingSaves().steps)
        store.update("demo") { $0.grants.set(.slackRead, on: true) }
        store.update("demo") { $0.channels = ["C0123ABCD"] }
        #expect(await waitUntil { store.taken["demo"]?.state == .unsaved })
        let next = await open(folder.url).record("demo")
        #expect(next.grants.removed == [.slackRead] && next.channels.isEmpty)
    }
}
