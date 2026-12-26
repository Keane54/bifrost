import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// What a permission's settings do when a change to them never reached the disk and Bifrost starts
// again. A module with everything turned off still keeps its channels, hosts and job terms, so
// heimdall.json can hold an older choice than the user's last with nothing in it that's allowed,
// and an Allow after the restart would have given that one back without a word.

private let generalOnly = ["C0123ABCD"]
private let both = ["C0123ABCD", "C0456EFGH"]

// demo's launches one after another on the same support folder. A launch with saves has a disk
// that refuses the write for as long as they fail.
@MainActor
private struct Launches {
    let folder: TemporaryFolder
    let demo: ModuleEntry
    let links = LinkCalls()
    // The Event log of every launch.
    let log = Recorder<String>()
    private let made = Recorder<HeimdallCore>()

    init(asks: [String], fields: String? = nil) throws {
        folder = try TemporaryFolder()
        links.log = log
        let bytes = moduleBytes(entries: asks, fields: fields)
        demo = DevModule(
            manifest: try ModuleManifest.parse(bytes.manifest).get(), folder: "/tmp/demo",
            sha256: ""
        ).entry
    }

    var support: URL { folder.url }

    func launch(_ saves: FailingSaves? = nil, steps: WriteSteps = .system) async -> HeimdallCore {
        let core = HeimdallCore(
            supportFolder: support,
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: links.links, clock: ManualClock(), storeLog: Recorder<StoreEvent>(),
            steps: saves?.steps ?? steps, log: { [log] in log.record($0) })
        made.record(core)
        let demo = demo
        core.lists.list(demo)
        await core.waitForOpen()
        return core
    }

    func quit(_ core: HeimdallCore) async {
        core.stopAll()
        await core.waitForWrites()
    }

    // Turns the switch in Settings on and presses Allow, and gives the approval it showed.
    func turnOn(_ permission: ModulePermission, on core: HeimdallCore) async throws
        -> ApprovalRequest
    {
        let asking = core.setPermission(permission, on: true, module: demo.id)
        #expect(await waitUntil { core.desk.current != nil })
        let item = try #require(core.desk.current)
        guard case .approval(let approval) = item.kind else { throw NoApproval() }
        core.desk.answer(true, item: item.id)
        await ended(asking)
        return approval
    }

    func remove() {
        let cores = made.values
        for core in cores { core.stopAll() }
        folder.remove { for core in cores { await core.waitForWrites() } }
    }

    struct NoApproval: Error {}
}

// A disk that refuses every save until it's let through, and that each sync of the stamps' folder
// asks at the gate. A sync fails when the disk was failing them as it came to the gate.
private final class StampDisk: Sendable {
    let saves = FailingSaves()
    let gate = TestGate()
    private let syncs = Mutex((tries: 0, fail: true))

    var tries: Int { syncs.withLock { $0.tries } }

    func failSyncs(_ fail: Bool) { syncs.withLock { $0.fail = fail } }

    var steps: WriteSteps {
        var steps = saves.steps
        steps.syncFolder = { [self] path in
            if URL(filePath: path).lastPathComponent == "module-grants" {
                let fails = syncs.withLock { syncs in
                    syncs.tries += 1
                    return syncs.fail
                }
                gate.passBlocking()
                if fails { throw POSIXError(.EIO) }
            }
            try WriteSteps.system.syncFolder(path)
        }
        return steps
    }
}

@MainActor
@Suite("Kept settings", .testTimeLimit, .waitsForCleanup)
struct KeptSettingsTests {
    private func reopened(_ support: URL, steps: WriteSteps = .system) async -> HeimdallStore {
        await HeimdallStore.open(
            folder: support, clock: ManualClock(), log: Recorder<StoreEvent>(), steps: steps)
    }

    private func isStamped(_ support: URL) throws -> Bool {
        try GrantStamps(support: support).read().contains("demo")
    }

    // MARK: A disk that refuses the write, then a restart

    // Slack is off and nothing else is allowed. It's turned on and one of its two channels taken
    // away while the disk refuses every write, so the file still has both under a switch that's
    // off. After a restart, turning it on again gives neither. The approval says that choosing
    // comes next, and the picker comes up empty.
    @Test func aChannelTakenAwayOnAFullDiskStaysAwayAfterARestart() async throws {
        let launches = try Launches(asks: [PermissionCase.entry("slack-read")])
        defer { launches.remove() }
        let first = await launches.launch()
        first.allow(launches.demo)
        first.setChannels(both, module: "demo")
        first.setPermission(.slackRead, on: false, module: "demo")
        await launches.quit(first)

        let second = await launches.launch(FailingSaves())
        expectEqual(second.kept("demo"), both)
        _ = try await launches.turnOn(.slackRead, on: second)
        second.setChannels(generalOnly, module: "demo")
        #expect(await waitUntil { second.taken("demo")?.state == .unsaved })
        expectEqual(second.taken("demo")?.permissions, [.slackRead])
        expectEqual(second.kept("demo"), generalOnly)
        await launches.quit(second)

        let third = await launches.launch()
        expectEqual(third.record("demo").grants.removed, [.slackRead])
        let approval = try await launches.turnOn(.slackRead, on: third)
        expectEqual(approval.slackConnected, false)
        #expect(third.kept("demo").isEmpty)
        guard case .channels? = third.desk.current?.kind else {
            Issue.record("No picker followed the Allow.")
            return
        }
    }

    // The same for the settings of every permission that has some, held to the record as Bifrost
    // wrote it with everything turned off, and for one only a later Bifrost has, whose settings
    // stay with it here while its stamp's there and go when it isn't.
    @Test(arguments: [true, false])
    func settingsKeptWithNothingAllowedNeedTheStamp(stamped: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let text = #"{"grants":{"allowed":[],"removed":["llm-jobs","slack-read","open-links","#
            + #""\#(laterPermission)"]},"jobDay":null,"jobsToday":0,"settings":{"#
            + #""\#(laterPermission)":{"calendars":["home"]},"#
            + #""llm-jobs":{"dailyCap":5,"model":"opus","suggests":{"dailyCap":20}},"#
            + #""open-links":{"hosts":["example.com"]},"#
            + #""slack-read":{"workspaces":{"T0EXAMPLE1":["C0123ABCD"]}}}}"#
        try StoreText.writeGrants(["demo": text], in: folder.url, stamped: stamped ? nil : [])
        let store = await reopened(folder.url)
        let read = store.record("demo")
        expectEqual(read.grants.removed, [.jobs, .slackRead, .openLinks])
        #expect(store.hasAnswer("demo"))
        expectEqual(read.dailyCap, 5)
        expectEqual(read.channels, (stamped ? ["C0123ABCD"] : []))
        expectEqual(read.hosts, (stamped ? ["example.com"] : nil))
        #expect(read.model == (stamped ? .opus : nil) && (read.suggests != nil) == stamped)
        await ended(store.update("demo") { $0.jobsToday = 1 })
        let settings = try #require(
            StoreText.record("demo", in: folder.url)?.object?["settings"]?.object)
        expectEqual((settings[laterPermission] != nil), stamped)
        try expectEqual(isStamped(folder.url), stamped)
    }

    // A change to a setting of a permission that's just gone back on, after which the file still
    // has the older one under a switch that's off. Each takes the stamp, stays as the user left it
    // while Bifrost runs, and is saved with its stamp once the disk takes a write again.
    @Test(arguments: [ModulePermission.slackRead, .openLinks, .jobs])
    func aSettingNarrowedAfterTurningOnIsSafeAndThenSaved(permission: ModulePermission)
        async throws
    {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let first = await reopened(folder.url)
        await ended(
            first.update("demo") { record in
                record.grants.allowed = [permission]
                record.channels = permission == .slackRead ? both : []
                record.hosts = permission == .openLinks ? ["example.com", "b.example"] : nil
                record.dailyCap = permission == .jobs ? 50 : nil
                record.model = permission == .jobs ? .opus : nil
            })
        await ended(first.update("demo") { $0.grants.set(permission, on: false) })
        #expect(try isStamped(folder.url))

        let saves = FailingSaves()
        let store = await reopened(folder.url, steps: saves.steps)
        expectEqual(store.record("demo"), first.record("demo"))
        store.update("demo") { $0.grants.set(permission, on: true) }
        #expect(try isStamped(folder.url) && store.taken.isEmpty)
        store.update("demo") { record in
            switch permission {
            case .slackRead: record.channels = generalOnly
            case .openLinks: record.hosts = ["example.com"]
            default: record.dailyCap = 3
            }
        }
        #expect(try !isStamped(folder.url))
        let last = store.record("demo")
        #expect(await waitUntil { store.taken["demo"]?.state == .unsaved })
        expectEqual(store.taken["demo"]?.permissions, [permission])

        let next = await reopened(folder.url).record("demo")
        #expect(next.grants.allowed.isEmpty && next.grants.removed == [permission])
        #expect(next.channels.isEmpty && next.hosts == nil && next.model == nil)

        expectEqual(store.record("demo"), last)
        saves.letThrough()
        await store.retryNow()
        #expect(store.taken.isEmpty)
        #expect(try isStamped(folder.url))
        await expectEqual(reopened(folder.url).record("demo"), last)
    }

    // The model a module's jobs run on is the user's to change while llm-jobs is on, and a model
    // costs what it costs whichever way it changes. When the change can't be saved the row says
    // so, and after a restart the module asks again rather than carrying on with the old one.
    @Test func aModelChangedOnAFullDiskDoesntComeBack() async throws {
        let launches = try Launches(
            asks: [PermissionCase.entry("llm-jobs")], fields: #""suggests":{"model":"haiku"}"#)
        defer { launches.remove() }
        let first = await launches.launch()
        first.allow(launches.demo)
        first.setModel(.opus, module: "demo")
        await launches.quit(first)

        let second = await launches.launch(FailingSaves())
        expectEqual(second.policy(launches.demo).model, .opus)
        second.setModel(.haiku, module: "demo")
        #expect(await waitUntil { second.taken("demo")?.state == .unsaved })
        expectEqual(second.taken("demo")?.permissions, [.jobs])
        expectEqual(second.policy(launches.demo).model, .haiku)
        await launches.quit(second)

        let third = await launches.launch()
        #expect(!third.policy(launches.demo).allowed)
        expectEqual(third.unapproved(in: launches.demo.manifest), [.jobs])
        third.allow(launches.demo)
        expectEqual(third.policy(launches.demo).model, .haiku)
    }

    // llm-jobs turned back on after a restart never gives more than its approval shows, whatever
    // cap or model the file was left with when the user changed them while it was off.
    @Test(arguments: [(100, 20), (12, 12)])
    func jobTermsChangedWhileOffGiveNoMoreThanTheApproval(caps: (file: Int, gives: Int))
        async throws
    {
        let launches = try Launches(
            asks: [PermissionCase.entry("llm-jobs"), PermissionCase.entry("notify")],
            fields: #""suggests":{"model":"haiku","dailyCap":20}"#)
        defer { launches.remove() }
        let first = await launches.launch()
        first.allow(launches.demo)
        first.setDailyCap(caps.file, module: "demo")
        first.setModel(.opus, module: "demo")
        first.setPermission(.jobs, on: false, module: "demo")
        await launches.quit(first)

        let second = await launches.launch(FailingSaves())
        second.setDailyCap(5, module: "demo")
        second.setModel(.sonnet, module: "demo")
        expectEqual(second.record("demo").dailyCap, 5)
        await launches.quit(second)

        let third = await launches.launch()
        let approval = try await launches.turnOn(.jobs, on: third)
        expectEqual(approval.jobs, JobTerms(launches.demo.manifest.suggests, standardCap: 50))
        let policy = third.policy(launches.demo)
        #expect(policy.allowed && policy.model == .haiku && policy.cap == caps.gives)
    }

    // MARK: What a later Bifrost added

    // A later Bifrost can keep more for a permission than this one knows of, and this one's ask
    // can't show it. So an Allow that turns the permission back on, by its switch or in an update's
    // approval, leaves that out, whichever permission it is and whether or not it has settings
    // here. Every permission that still stands keeps it, as it could be what narrows it. Slack's
    // channels aren't in the ask either, so there the user chooses again.
    @Test(arguments: ModulePermission.allCases, [true, false])
    func aFreshAllowLeavesOutWhatALaterBifrostAdded(permission: ModulePermission, bySwitch: Bool)
        async throws
    {
        let all = ModulePermission.allCases
        let launches = try Launches(
            asks: all.map { PermissionCase.entry($0.rawValue, PermissionCase.optional) })
        defer { launches.remove() }
        let entries = all.map { id in
            let channels = id == .slackRead
                ? #""workspaces":{"T0EXAMPLE1":["C0123ABCD"]},"# : ""
            return #""\#(id.rawValue)":{\#(channels)"later":{"more":true}}"#
        }
        let allowed = all.filter { $0 != permission }.map { "\"\($0.rawValue)\"" }
        let text = #"{"grants":{"allowed":[\#(allowed.joined(separator: ","))],"#
            + #""removed":["\#(permission.rawValue)"]},"jobDay":null,"jobsToday":0,"#
            + #""settings":{\#(entries.joined(separator: ","))}}"#
        try StoreText.writeGrants(["demo": text], in: launches.support)
        let core = await launches.launch()
        if bySwitch {
            _ = try await launches.turnOn(permission, on: core)
        } else {
            core.allow(launches.demo, choice: PermissionChoice(restored: [permission]))
        }
        expectEqual(core.record("demo").grants.allowed, Set(all))
        await core.waitForWrites()
        let settings = try #require(
            StoreText.record("demo", in: launches.support)?.object?["settings"]?.object)
        let later = settings.filter { $0.value.object?["later"] != nil }.keys
        expectEqual(Set(later), Set(all.map(\.rawValue)).subtracting([permission.rawValue]))
        expectEqual(core.kept("demo"), (permission == .slackRead ? [] : generalOnly))
        expectEqual(core.desk.held, (permission == .slackRead ? 1 : 0))
    }

    // MARK: A file nobody could read

    // heimdall.json can't be read at one launch, so the module asks afresh and the user picks one
    // channel. Nothing can be saved over a file like that, and at the next launch it reads again
    // with both the old channels and their stamp, so the stamp has to have gone with the answer.
    @Test func anAnswerOverAFileThatCantBeReadHolds() async throws {
        let launches = try Launches(asks: [PermissionCase.entry("slack-read")])
        defer { launches.remove() }
        let first = await launches.launch()
        first.allow(launches.demo)
        first.setChannels(both, module: "demo")
        await launches.quit(first)

        let file = StoreText.url(StoreText.grants, in: launches.support)
        let setMode = { (mode: Int) in
            try FileManager.default.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: path(file))
        }
        try setMode(0)
        defer { try? setMode(0o600) }
        let second = await launches.launch()
        expectEqual(second.record("demo"), ModuleRecord())
        second.allow(launches.demo)
        second.setChannels(generalOnly, module: "demo")
        expectEqual(second.kept("demo"), generalOnly)
        await launches.quit(second)

        try setMode(0o600)
        let third = await launches.launch()
        #expect(third.record("demo").grants.allowed.isEmpty)
        #expect(third.kept("demo").isEmpty)
    }

    // The same with a stamp that can't be deleted either. This launch can't tell what the file has,
    // so it knows of nothing that was taken, but the old answer would be back after a restart, and
    // the row and the Event log say so from the answer on. There's no save to try again, so neither
    // says that Bifrost is still trying, nor does the core of the cap for all modules. The quit
    // tries the delete once more.
    @Test func anAnswerWhoseOldStampWontGoSaysSo() async throws {
        let launches = try Launches(asks: [PermissionCase.entry("slack-read")])
        defer { launches.remove() }
        let first = await launches.launch()
        first.allow(launches.demo)
        first.setChannels(both, module: "demo")
        await launches.quit(first)

        let file = StoreText.url(StoreText.grants, in: launches.support)
        let stamps = GrantStamps(support: launches.support).folder
        let setMode = { (mode: Int, url: URL) in
            try FileManager.default.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: path(url))
        }
        try setMode(0, file)
        try setMode(0o500, stamps)
        defer {
            try? setMode(0o600, file)
            try? setMode(0o700, stamps)
        }
        let second = await launches.launch()
        second.allow(launches.demo)
        second.setChannels(generalOnly, module: "demo")
        expectEqual(second.taken("demo"), .init(state: .stuckUntilQuit, permissions: [.slackRead]))
        expectEqual(
            launches.log.values.filter { $0.contains("couldn't save") },
            [
                "Bifrost couldn't save a change to what this module may do, so it may be "
                    + "undone after a restart."
            ])
        second.setDailyCapInAll(3)
        #expect(second.capInAllUnsaved() && !second.canSave)
        #expect(first.canSave)
        try setMode(0o700, stamps)
        await launches.quit(second)
        expectEqual(second.taken("demo")?.state, .untilQuit)

        try setMode(0o600, file)
        let third = await launches.launch()
        #expect(third.record("demo").grants.allowed.isEmpty)
        #expect(third.kept("demo").isEmpty)
    }

    // Nothing is saved over a file that can't be read. A change holds while Bifrost runs, the
    // Event log says it ends there rather than that Bifrost is trying, and the module asks again
    // after it.
    @Test func aChangeNothingCanSaveHoldsUntilTheQuit() async throws {
        let launches = try Launches(asks: [PermissionCase.entry("slack-read")])
        defer { launches.remove() }
        let first = await launches.launch()
        first.allow(launches.demo)
        first.setChannels(both, module: "demo")
        await launches.quit(first)

        let file = StoreText.url(StoreText.grants, in: launches.support)
        let setMode = { (mode: Int) in
            try FileManager.default.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: path(file))
        }
        try setMode(0)
        defer { try? setMode(0o600) }
        let second = await launches.launch()
        second.allow(launches.demo)
        second.setChannels(both, module: "demo")
        await second.waitForWrites()
        #expect(second.taken("demo") == nil)
        second.setChannels(generalOnly, module: "demo")
        #expect(
            await waitUntil {
                second.taken("demo") == .init(state: .untilQuit, permissions: [.slackRead])
            })
        expectEqual(second.kept("demo"), generalOnly)
        await launches.quit(second)
        expectEqual(
            launches.log.values.filter { $0.contains(" save ") || $0.contains(" saved ") },
            [
                "Bifrost can't save what this module may do, so this change applies until "
                    + "Bifrost quits, and then the module asks again."
            ])

        // The next launch can read the file, which still has both channels.
        try setMode(0o600)
        let third = await launches.launch()
        #expect(third.record("demo").grants.allowed.isEmpty)
        #expect(third.kept("demo").isEmpty)
    }

    // MARK: A power cut

    // Nobody can cut the power in a test, so this holds the order Bifrost has the disk keep things
    // in. The stamp's delete is synced straight away, whatever becomes of the write. The stamp
    // only comes back after the folder of heimdall.json is synced with the change in it, as a stamp
    // the disk kept beside the older file would vouch for what was taken away.
    @Test(arguments: [true, false])
    func theDiskKeepsTheDeleteAndTheSaveBeforeTheStampIsBack(saves: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let first = await reopened(support)
        await ended(
            first.update("demo") { record in
                record.grants.allowed = [.slackRead]
                record.channels = both
            })
        let gate = TestGate()
        defer { gate.openAll() }
        let steps = Recorder<String>()
        let system = WriteSteps.system
        let store = await reopened(
            support,
            steps: WriteSteps(
                sync: { handle in
                    gate.passBlocking()
                    steps.record("write")
                    guard saves else { throw POSIXError(.ENOSPC) }
                    try system.sync(handle)
                },
                rename: { from, to in
                    try system.rename(from, to)
                    steps.record("rename")
                },
                syncFolder: { path in
                    try system.syncFolder(path)
                    let name = URL(filePath: path).lastPathComponent
                    let stamped = try GrantStamps(support: support).read().contains("demo")
                    let file = try StoreText.record("demo", in: support)?.object?["settings"]
                    let kept = file?.object?["slack-read"]?.object?["workspaces"]?
                        .object?["T0EXAMPLE1"]?.array?.count
                    steps.record(
                        "sync \(name): \(stamped ? "stamp" : "no stamp"), \(kept ?? 0) in the file")
                }))
        let saved = store.update("demo") { $0.channels = generalOnly }
        #expect(await waitUntil { !steps.values.isEmpty })
        expectEqual(steps.values, ["sync module-grants: no stamp, 2 in the file"])
        gate.openAll()
        await ended(saved)
        expectEqual(
            steps.values.dropFirst(),
            (saves
                ? ["write", "rename", "sync Modules: no stamp, 1 in the file"] : ["write"]))
        try expectEqual(isStamped(support), saves)
        expectEqual(store.taken["demo"]?.state, (saves ? nil : .unsaved))
    }

    // A rename the disk may still lose doesn't count as saved, so the stamp stays away and the row
    // says so until a later write is kept.
    @Test func aSaveWhoseFolderCantBeSyncedDoesntCount() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let first = await reopened(folder.url)
        await ended(first.update("demo") { $0.grants.allowed = [.notify, .readUsage] })
        let failing = Recorder<Bool>()
        failing.record(true)
        let system = WriteSteps.system
        let store = await reopened(
            folder.url,
            steps: WriteSteps(
                sync: system.sync, rename: system.rename,
                syncFolder: { path in
                    if failing.values.last == true { throw POSIXError(.EIO) }
                    try system.syncFolder(path)
                }))
        await ended(store.update("demo") { $0.grants.set(.notify, on: false) })
        // The delete of the stamp isn't kept either, so a power cut could undo both.
        #expect(
            await waitUntil {
                store.taken["demo"] == .init(state: .stuck, permissions: [.notify])
            })
        #expect(try !isStamped(folder.url))
        failing.record(false)
        await store.retryNow()
        #expect(try store.taken.isEmpty && isStamped(folder.url))
        await expectEqual(reopened(folder.url).record("demo"), store.record("demo"))
    }

    // Until the disk says it keeps a stamp's delete a power cut can undo it, and beside a file that
    // isn't saved either that gives back what was taken. So the delete is synced again with each
    // try of the save, and no more often, the row says it may be undone until the disk has it, and
    // the log hears of it once.
    @Test func aDeleteTheDiskWontKeepIsTriedAgain() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        await allowBoth(folder.url)
        let (disk, clock, log) = (StampDisk(), ManualClock(), Recorder<StoreEvent>())
        disk.gate.openAll()
        let store = await HeimdallStore.open(
            folder: folder.url, clock: clock, log: log, steps: disk.steps)
        store.update("demo") { $0.channels = generalOnly }
        let stuck = HeimdallStore.Taken(state: .stuck, permissions: [.slackRead])
        try #require(await waitUntil { store.taken["demo"] == stuck })
        #expect(try !isStamped(folder.url))
        await clock.waitForSleepers(1)
        let first = disk.tries
        clock.advance(by: .seconds(5))
        #expect(await waitUntil { disk.tries == first + 1 })
        await clock.waitForSleepers(1)
        #expect(store.taken["demo"] == stuck && log.values.count == 2)

        disk.failSyncs(false)
        #expect(
            await waitUntil {
                if clock.sleeperCount > 0 { clock.advance(by: .seconds(60)) }
                return store.taken["demo"]?.state == .unsaved
            })
        let kept = disk.tries
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(60))
        await clock.waitForSleepers(1)
        #expect(disk.tries == kept && log.values.count == 2)
        expectEqual(store.taken["demo"]?.state, .unsaved)
        disk.saves.letThrough()
        await store.retryNow()
        #expect(try store.taken.isEmpty && isStamped(folder.url))
        await expectEqual(reopened(folder.url).record("demo"), store.record("demo"))
    }

    // A quit has the disk asked once more and waits for the answer, whether it's the save that
    // fails or heimdall.json couldn't be read, when nothing is saved and there's no retry.
    @Test(arguments: [true, false])
    func aQuitWaitsForTheDiskToKeepADelete(readable: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        await allowBoth(folder.url)
        let file = path(StoreText.url(StoreText.grants, in: folder.url))
        let setMode = { (mode: Int) in
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file)
        }
        if !readable { try setMode(0) }
        defer { try? setMode(0o600) }
        let disk = StampDisk()
        defer { disk.gate.openAll() }
        let store = await reopened(folder.url, steps: disk.steps)
        store.update("demo") { record in
            record.grants.allowed = [.slackRead]
            record.channels = generalOnly
        }
        await disk.gate.waitUntilHolding()
        if readable { #expect(await waitUntil { store.taken["demo"]?.state == .unsaved }) }
        disk.gate.open()
        try #require(
            await waitUntil {
                store.taken["demo"]
                    == .init(
                        state: readable ? .stuck : .stuckUntilQuit, permissions: [.slackRead])
            })
        disk.failSyncs(false)
        let quit = Task { await store.retryNow() }
        let end = TaskEnd(quit)
        await disk.gate.waitUntilHolding()
        #expect(!end.ended)
        disk.gate.open()
        await ended(quit)
        expectEqual(disk.tries, 2)
        expectEqual(store.taken["demo"]?.state, (readable ? .unsaved : .untilQuit))
        #expect(try !isStamped(folder.url))
    }

    // A sync answers for the deletes made before it started and for no later one. A stamp deleted
    // while one runs gets its own straight after, and what comes of that is only about it.
    @Test func aSyncOnlyAnswersForTheDeletesBeforeIt() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let first = await reopened(folder.url)
        for id in ["demo", "notes"] {
            await ended(first.update(id) { $0.grants.allowed = [.notify] })
        }
        let disk = StampDisk()
        defer { disk.gate.openAll() }
        disk.failSyncs(false)
        let store = await reopened(folder.url, steps: disk.steps)
        store.update("demo") { $0.grants.set(.notify, on: false) }
        await disk.gate.waitUntilHolding()
        // Its write has to be over first, as the end of that one calls every change unsaved, and a
        // write of the notes that fails later would ask for one more sync.
        #expect(await waitUntil { store.taken["demo"]?.state == .unsaved })
        disk.failSyncs(true)
        store.update("notes") { $0.grants.set(.notify, on: false) }
        #expect(await waitUntil { store.taken["notes"]?.state == .unsaved })
        disk.gate.openAll()
        #expect(await waitUntil { store.taken["notes"]?.state == .stuck })
        expectEqual(store.taken["demo"]?.state, .unsaved)
        expectEqual(disk.tries, 2)
    }

    // A quit waits for the disk to keep the last stamp's delete, and a switch turned off in that
    // time has a save of its own, which the quit waits for too.
    @Test func aSwitchTurnedOffLateInAQuitIsSavedBeforeItEnds() async throws {
        let launches = try Launches(
            asks: [PermissionCase.entry("notify"), PermissionCase.entry("read-usage")])
        defer { launches.remove() }
        let first = await launches.launch()
        first.allow(launches.demo)
        await launches.quit(first)

        let disk = StampDisk()
        let writes = WriteGate()
        defer {
            disk.gate.openAll()
            writes.openAll()
        }
        disk.saves.letThrough()
        disk.failSyncs(false)
        var steps = disk.steps
        steps.sync = writes.steps.sync
        let second = await launches.launch(steps: steps)
        writes.open()
        second.setPermission(.notify, on: false, module: "demo")
        await disk.gate.waitUntilHolding()
        #expect(await waitUntil { second.taken("demo") == nil })
        let quit = Task { await launches.quit(second) }
        #expect(await goesOn(quit, for: .milliseconds(100)))

        second.setPermission(.readUsage, on: false, module: "demo")
        await writes.waitUntilWriting()
        disk.gate.openAll()
        #expect(await goesOn(quit, for: .milliseconds(200)))
        writes.openAll()
        await ended(quit)
        #expect(second.taken("demo") == nil)
        #expect(await reopened(launches.support).record("demo").grants.allowed.isEmpty)
    }

    // True when the task hasn't ended by the limit. A signal that ran out stays that way, so each
    // look has its own.
    private func goesOn(_ task: Task<Void, Never>, for limit: Duration) async -> Bool {
        let over = TestSignal()
        Task {
            await task.value
            over.send()
        }
        return await !over.value(within: limit)
    }

    // demo with slack-read allowed and both channels, saved and stamped.
    private func allowBoth(_ support: URL) async {
        let store = await reopened(support)
        await ended(
            store.update("demo") { record in
                record.grants.allowed = [.slackRead]
                record.channels = both
            })
    }
}
