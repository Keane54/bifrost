import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import Synchronization
import Testing

@testable import Heimdall

// Taking something away from a module has to hold after a restart, whatever becomes of the save:
// the stamps in <support>/module-grants, the retries and what the user is told meanwhile. A full
// disk is played by the steps of the store's own write, and one that refuses everything by the
// mode of the stamps' folder as well.

private let openMode = 0o700
private let lockedMode = 0o500

private func setMode(_ mode: Int, _ folder: URL) throws {
    try FileManager.default.setAttributes(
        [.posixPermissions: mode], ofItemAtPath: folder.path(percentEncoded: false))
}

// The store's log, which makes one change on the main actor as soon as the first save has gone
// through. The save's own task says so in its last turn, so the change comes straight after that
// task ends, ahead of anything that was waiting for it.
private final class ChangeAfterSave: StoreLog {
    private let change = Mutex<(@MainActor () -> Void)?>(nil)

    func make(_ change: @escaping @MainActor () -> Void) {
        self.change.withLock { $0 = change }
    }

    func record(_ event: StoreEvent) {}

    func worked(_ work: StoreWork) {
        guard case .saved = work, let change = change.withLock({ $0.take() }) else { return }
        Task { @MainActor in change() }
    }
}

@MainActor
@Suite("Revocations", .testTimeLimit, .waitsForCleanup)
struct RevocationTests {
    private static let allowing =
        #"{"grants":{"allowed":["notify","read-usage"],"#
        + #""removed":["discuss","llm-jobs","slack-read","open-links"]},"settings":{"#
        + #""llm-jobs":{"dailyCap":50,"model":"opus"},"open-links":{"hosts":["example.com"]},"#
        + #""slack-read":{"workspaces":{"T0EXAMPLE1":["C0123ABCD"]}}}}"#

    private func stamps(_ support: URL) -> [String] {
        let folder = GrantStamps(support: support).folder.path(percentEncoded: false)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }

    private func reopened(_ support: URL) async -> HeimdallStore {
        await HeimdallStore.open(folder: support, log: Recorder<StoreEvent>())
    }

    // MARK: The stamp

    // A record with no stamp keeps what the user turned off, but allows nothing and has none of
    // the settings from before, apart from a daily cap, which can only make the next Allow give
    // less. Only a plain file under the module's own id is a stamp.
    @Test func aRecordWithNoStampAllowsNothing() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let ids = ["bare", "linked", "nested", "stamped"]
        try StoreText.writeGrants(
            Dictionary(uniqueKeysWithValues: ids.map { ($0, Self.allowing) }), in: support,
            stamped: ["stamped"])
        let stampFolder = GrantStamps(support: support).folder
        try FileManager.default.createSymbolicLink(
            at: stampFolder.appending(path: "linked"),
            withDestinationURL: stampFolder.appending(path: "stamped"))
        try FileManager.default.createDirectory(
            at: stampFolder.appending(path: "nested"), withIntermediateDirectories: false)
        let store = await reopened(support)
        expectEqual(store.record("stamped").grants.allowed, [.notify, .readUsage])
        for id in ids where id != "stamped" {
            let record = store.record(id)
            #expect(record.grants.allowed.isEmpty, "\(id)")
            expectEqual(
                record.grants.removed, [.discuss, .jobs, .slackRead, .openLinks], "\(id)")
            #expect(record.channels.isEmpty && record.hosts == nil, "\(id)")
            #expect(record.dailyCap == 50 && record.model == nil, "\(id)")
        }
        // The next save writes down that it allows nothing, so a stamp made later can't bring
        // the old answer back.
        await ended(store.addDiscussSession("session"))
        try GrantStamps(support: support).make("bare")
        #expect(await reopened(support).record("bare").grants.allowed.isEmpty)
    }

    // A module whose permissions are all off keeps the channels the user chose for when slack-read
    // goes back on, and the stamp that vouches for them with it.
    @Test func aRecordThatAllowsNothingKeepsItsChoices() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
        let store = await reopened(folder.url)
        await ended(store.update("demo") { $0.grants.set(.notify, on: false) })
        await ended(store.update("demo") { $0.grants.set(.readUsage, on: false) })
        expectEqual(stamps(folder.url), ["demo"])
        let record = await reopened(folder.url).record("demo")
        #expect(record == store.record("demo") && record.channels == ["C0123ABCD"])
        #expect(record.dailyCap == 50 && record.model == .opus)
    }

    // An Allow that gives back exactly what the file had when its stamp was gone is stamped like
    // any other, so the module isn't asked about again.
    @Test func gettingEverythingBackMakesTheStamp() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let allowing = #"{"grants":{"allowed":["notify"],"removed":["discuss"]}}"#
        try StoreText.writeGrants(["demo": allowing], in: folder.url, stamped: [])
        let store = await reopened(folder.url)
        #expect(store.record("demo").grants.allowed.isEmpty)
        await ended(store.update("demo") { $0.grants.allowed = [.notify] })
        #expect(stamps(folder.url) == ["demo"] && store.taken.isEmpty)
        await expectEqual(reopened(folder.url).record("demo").grants.allowed, [.notify])
    }

    // An Allow is on disk before its stamp is, so a stamp never vouches for a file that hasn't
    // got it.
    @Test func anAllowIsStampedOnlyOnceSaved() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gate = WriteGate()
        defer { gate.openAll() }
        let store = await HeimdallStore.open(folder: folder.url, steps: gate.steps)
        let saved = store.update("demo") { $0.grants.allowed = [.notify] }
        await gate.waitUntilWriting()
        #expect(stamps(folder.url).isEmpty && store.taken.isEmpty)
        gate.open()
        await ended(saved)
        expectEqual(stamps(folder.url), ["demo"])
        await expectEqual(reopened(folder.url).record("demo").grants.allowed, [.notify])
    }

    // Whatever's taken away, the services hear of it first, then the stamp goes, and only then
    // does the write start, so a crash anywhere between leaves the module with nothing allowed.
    @Test func aCrashBeforeTheSaveFailsClosed() async throws {
        let edits: [(String, (inout ModuleRecord) -> Void)] = [
            ("a switch", { $0.grants.set(.notify, on: false) }),
            ("a channel", { $0.channels = [] }),
            ("a host", { $0.hosts = nil }),
            ("a dropped permission", { $0.grants.allowed = [.notify] }),
        ]
        for (name, edit) in edits {
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            let gate = WriteGate()
            defer { gate.openAll() }
            try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
            let store = await HeimdallStore.open(folder: folder.url, steps: gate.steps)
            var heard: [String]?
            let saved = store.update(
                "demo", told: { heard = stamps(folder.url) }, edit)
            expectEqual(heard, ["demo"], "\(name)")
            #expect(stamps(folder.url).isEmpty, "\(name)")
            expectEqual(store.taken["demo"]?.state, .saving, "\(name)")
            try expectEqual(
                StoreText.record("demo", in: folder.url), StoreText.json(Self.allowing),
                "\(name)")
            #expect(
                await reopened(folder.url).record("demo").grants.allowed.isEmpty, "\(name)")
            gate.open()
            await ended(saved)
            #expect(stamps(folder.url) == ["demo"] && store.taken.isEmpty, "\(name)")
            await expectEqual(reopened(folder.url).record("demo"), store.record("demo"), "\(name)")
        }
    }

    // A lower daily cap is less for a module that may run jobs, whether it was picked or the pick
    // went for a suggestion that's lower. A higher one, a job that counts and a cap on jobs that
    // are off take nothing.
    @Test func aLowerDailyCapIsTakenAway() async throws {
        let jobs = #"{"grants":{"allowed":["llm-jobs"]},"dailyCap":50,"suggests":{"dailyCap":5}}"#
        let off = #"{"grants":{"allowed":["notify"],"removed":["llm-jobs"]},"dailyCap":50}"#
        let edits: [(String, String, Set<ModulePermission>?, (inout ModuleRecord) -> Void)] = [
            ("lowered", jobs, [.jobs], { $0.dailyCap = 49 }),
            ("back to the suggestion", jobs, [.jobs], { $0.dailyCap = nil }),
            ("raised", jobs, nil, { $0.dailyCap = 51 }),
            ("a job", jobs, nil, { $0.jobsToday = 1 }),
            ("jobs off", off, nil, { $0.dailyCap = 1 }),
        ]
        for (name, record, lost, edit) in edits {
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            let gate = WriteGate()
            defer { gate.openAll() }
            try StoreText.writeGrants(["demo": record], in: folder.url)
            let store = await HeimdallStore.open(folder: folder.url, steps: gate.steps)
            let saved = store.update("demo", edit)
            expectEqual(stamps(folder.url), (lost == nil ? ["demo"] : []), "\(name)")
            expectEqual(store.taken["demo"]?.permissions, lost, "\(name)")
            gate.open()
            await ended(saved)
            #expect(stamps(folder.url) == ["demo"] && store.taken.isEmpty, "\(name)")
            await expectEqual(reopened(folder.url).record("demo"), store.record("demo"), "\(name)")
        }
    }

    // A forget takes the stamp the same way, and it doesn't come back.
    @Test func aForgetTakesTheStampFirst() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gate = WriteGate()
        defer { gate.openAll() }
        try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
        let store = await HeimdallStore.open(folder: folder.url, steps: gate.steps)
        let saved = store.forget("demo")
        #expect(stamps(folder.url).isEmpty)
        #expect(await reopened(folder.url).record("demo").grants.allowed.isEmpty)
        gate.open()
        await ended(saved)
        #expect(stamps(folder.url).isEmpty && store.taken.isEmpty)
    }

    // A write that started before something was taken away still has it, so its landing brings no
    // stamp back.
    @Test func anOlderSaveDoesntBringTheStampBack() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gate = WriteGate()
        defer { gate.openAll() }
        let store = await HeimdallStore.open(folder: folder.url, steps: gate.steps)
        store.update("demo") { $0.grants.allowed = [.notify, .readUsage] }
        await gate.waitUntilWriting()
        let saved = store.update("demo") { $0.grants.set(.notify, on: false) }
        gate.open()
        #expect(await waitUntil { gate.writes == 1 })
        await gate.waitUntilWriting()
        try expectEqual(
            StoreText.record("demo", in: folder.url)?.object?["grants"]?.object?["allowed"],
            ["notify", "read-usage"])
        #expect(stamps(folder.url).isEmpty)
        expectEqual(store.taken["demo"], .init(state: .saving, permissions: [.notify]))
        #expect(await reopened(folder.url).record("demo").grants.allowed.isEmpty)
        gate.open()
        await ended(saved)
        #expect(stamps(folder.url) == ["demo"] && store.taken.isEmpty)
        await expectEqual(reopened(folder.url).record("demo").grants.allowed, [.readUsage])
    }

    // A quit lands the write that ended and never the newest change, so a switch turned off between
    // the two only gets its stamp back with its own save, and here that one fails. Tasks that wait
    // for one write wake in any order, so the log makes the change, always ahead of the quit.
    @Test func aChangeMadeAsBifrostQuitsWaitsForItsOwnSave() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gate = WriteGate()
        defer { gate.openAll() }
        let fails = Mutex(false)
        var steps = gate.steps
        steps.rename = { [rename = steps.rename] from, to in
            if fails.withLock({ $0 }) { throw POSIXError(.ENOSPC) }
            try rename(from, to)
        }
        try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
        let log = ChangeAfterSave()
        let store = await HeimdallStore.open(
            folder: folder.url, clock: ManualClock(), log: log, steps: steps)
        let order = Recorder<String>()
        log.make {
            order.record("off")
            fails.withLock { $0 = true }
            store.update("demo") { $0.grants.set(.notify, on: false) }
        }
        store.addDiscussSession("session")
        let quit = Task {
            await store.retryNow()
            order.record("quit")
        }
        await gate.waitUntilWriting()
        gate.open()
        await ended(quit)
        expectEqual(order.values, ["off", "quit"])
        #expect(stamps(folder.url).isEmpty)
        expectEqual(store.taken["demo"], .init(state: .saving, permissions: [.notify]))
        gate.openAll()
        #expect(await waitUntil { store.taken["demo"]?.state == .unsaved })
        #expect(await reopened(folder.url).record("demo").grants.allowed.isEmpty)
    }

    // MARK: Disks that refuse

    // A full disk refuses the write but not the delete, so what was taken is off after a restart
    // too, and the module asks again.
    @Test func aFullDiskStillFailsClosed() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let saves = FailingSaves()
        try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
        let store = await HeimdallStore.open(
            folder: folder.url, clock: ManualClock(), log: Recorder<StoreEvent>(),
            steps: saves.steps)
        await ended(store.update("demo") { $0.grants.set(.notify, on: false) })
        expectEqual(store.taken["demo"], .init(state: .unsaved, permissions: [.notify]))
        expectEqual(store.record("demo").grants.allowed, [.readUsage])
        try expectEqual(StoreText.record("demo", in: folder.url), StoreText.json(Self.allowing))
        let next = await reopened(folder.url)
        #expect(next.record("demo").grants.allowed.isEmpty)
        let entries = [PermissionCase.entry("notify"), PermissionCase.entry("discuss")]
        let manifest = try ModuleManifest.parse(moduleBytes(entries: entries).manifest).get()
        expectEqual(next.record("demo").grants.unapproved(in: manifest), [.notify])
    }

    // Stamps that couldn't be read at the open are all still there, so an answer about a module
    // that was withdrawn for it takes its stamp first, whether or not anything was allowed in
    // memory by then, and says so while it isn't saved. Otherwise the old answer would be back on
    // after a restart.
    @Test(arguments: [false, true])
    func anAnswerAfterUnreadableStampsHolds(deletable: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try StoreText.writeGrants(
            ["demo": Self.allowing, "notes": Self.allowing], in: folder.url)
        let stampFolder = GrantStamps(support: folder.url).folder
        try setMode(0, stampFolder)
        defer { try? setMode(openMode, stampFolder) }
        let saves = FailingSaves()
        let store = await HeimdallStore.open(
            folder: folder.url, clock: ManualClock(), log: Recorder<StoreEvent>(),
            steps: saves.steps)
        #expect(store.record("demo").grants.allowed.isEmpty)
        try setMode(deletable ? openMode : lockedMode, stampFolder)
        let entries = [PermissionCase.entry("notify"), PermissionCase.entry("read-usage")]
        let manifest = try ModuleManifest.parse(moduleBytes(entries: entries).manifest).get()
        await ended(store.update("demo") { $0.grants.refuse(manifest) })
        expectEqual(
            store.taken["demo"],
            .init(
                state: deletable ? .unsaved : .stuck,
                permissions: [.notify, .readUsage, .slackRead, .openLinks]))
        expectEqual(stamps(folder.url), (deletable ? ["notes"] : ["demo", "notes"]))
        if deletable {
            #expect(await reopened(folder.url).record("demo").grants.allowed.isEmpty)
        }
        try setMode(openMode, stampFolder)
        saves.letThrough()
        await store.retryNow()
        #expect(store.taken.isEmpty)
        #expect(await reopened(folder.url).record("demo").grants.removed.contains(.notify))

        // Once a write has landed the file allows nothing either, so nothing's left to take.
        saves.failAgain()
        await ended(store.update("notes") { $0.grants.refuse(manifest) })
        #expect(store.taken.isEmpty)
    }

    // An answer that takes nothing still says so when the old stamp won't go, about every
    // permission it answered, as until the save works a restart brings back the answer before it.
    @Test func anAnswerThatTakesNothingSaysItsStampIsStuck() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let allowing = #"{"grants":{"allowed":["notify"],"removed":["discuss"]}}"#
        try StoreText.writeGrants(["demo": allowing], in: folder.url)
        let stampFolder = GrantStamps(support: folder.url).folder
        try setMode(0, stampFolder)
        defer { try? setMode(openMode, stampFolder) }
        let saves = FailingSaves()
        let store = await HeimdallStore.open(
            folder: folder.url, clock: ManualClock(), log: Recorder<StoreEvent>(),
            steps: saves.steps)
        try setMode(lockedMode, stampFolder)
        await ended(store.update("demo") { $0.grants.allowed = [.notify] })
        expectEqual(store.taken["demo"], .init(state: .stuck, permissions: [.notify, .discuss]))
        try setMode(openMode, stampFolder)
        saves.letThrough()
        await store.retryNow()
        #expect(store.taken.isEmpty && stamps(folder.url) == ["demo"])
        await expectEqual(reopened(folder.url).record("demo").grants.allowed, [.notify])
    }

    @Test func otherModulesKeepTheirGrants() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let saves = FailingSaves()
        try StoreText.writeGrants(
            ["demo": Self.allowing, "notes": Self.allowing], in: folder.url)
        let store = await HeimdallStore.open(
            folder: folder.url, clock: ManualClock(), log: Recorder<StoreEvent>(),
            steps: saves.steps)
        await ended(store.update("demo") { $0.grants.set(.notify, on: false) })
        expectEqual(stamps(folder.url), ["notes"])
        let next = await reopened(folder.url)
        expectEqual(next.record("notes").grants.allowed, [.notify, .readUsage])
        #expect(next.record("demo").grants.allowed.isEmpty)
    }

    // With the delete refused as well, the old answer could come back after a restart, which is
    // what stuck says, until a retry can delete the stamp or save.
    @Test func aStampThatCantBeDeletedIsStuckUntilItCan() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (saves, clock) = (FailingSaves(), ManualClock())
        let (log, records) = (Recorder<StoreEvent>(), TestLog())
        try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
        let store = await HeimdallStore.open(
            folder: folder.url, clock: clock,
            log: RecordingStoreLog(log, log: records.writer), steps: saves.steps)
        let stampFolder = GrantStamps(support: folder.url).folder
        try setMode(lockedMode, stampFolder)
        defer { try? setMode(openMode, stampFolder) }
        await ended(store.update("demo") { $0.grants.set(.notify, on: false) })
        expectEqual(store.taken["demo"]?.state, .stuck)
        expectEqual(store.record("demo").grants.allowed, [.readUsage])
        expectEqual(log.values.count, 2)

        try setMode(openMode, stampFolder)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        #expect(await waitUntil { store.taken["demo"]?.state == .unsaved })
        #expect(stamps(folder.url).isEmpty && log.values.count == 2)
        #expect(await waitUntil { !records.problems.isEmpty })
        saves.letThrough()
        await store.retryNow()
        #expect(await waitUntil { records.problems.isEmpty })
        #expect(store.taken.isEmpty && stamps(folder.url) == ["demo"])
        await expectEqual(reopened(folder.url).record("demo").grants.allowed, [.readUsage])
    }

    // A stamp that can't be made leaves the module asking after a restart, and the next save
    // makes it.
    @Test func aStampThatCantBeMadeIsMadeLater() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try StoreText.writeGrants(["notes": Self.allowing], in: folder.url)
        let log = Recorder<StoreEvent>()
        let store = await HeimdallStore.open(folder: folder.url, log: log)
        let stampFolder = GrantStamps(support: folder.url).folder
        let aside = folder.url.appending(path: "aside")
        try FileManager.default.moveItem(at: stampFolder, to: aside)
        try Data().write(to: stampFolder)
        await ended(store.update("demo") { $0.grants.allowed = [.notify] })
        expectEqual(log.values.count, 1)
        #expect(await reopened(folder.url).record("demo").grants.allowed.isEmpty)
        try FileManager.default.removeItem(at: stampFolder)
        try FileManager.default.moveItem(at: aside, to: stampFolder)
        await ended(store.addDiscussSession("session"))
        expectEqual(stamps(folder.url), ["demo", "notes"])
    }

    // MARK: The core

    private func core(_ folder: TemporaryFolder, _ saves: FailingSaves, _ log: Recorder<String>)
        -> (HeimdallCore, ManualClock)
    {
        let (clock, links) = (ManualClock(), LinkCalls())
        links.log = log
        let core = HeimdallCore(
            supportFolder: folder.url,
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: links.links, clock: clock, storeLog: Recorder<StoreEvent>(),
            steps: saves.steps, log: { log.record($0) })
        return (core, clock)
    }

    // A switch turned off whose save fails stays off, tries again after 5 and 30 seconds, and
    // the Event log hears once that it couldn't be saved and once that it was.
    @Test func aFailedSwitchOffStaysOffAndTriesAgain() async throws {
        let folder = try TemporaryFolder()
        let (saves, log) = (FailingSaves(), Recorder<String>())
        try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
        let (core, clock) = core(folder, saves, log)
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        await core.waitForOpen()
        core.setPermission(.notify, on: false, module: "demo")
        #expect(await waitUntil { core.taken("demo")?.state == .unsaved })
        await clock.waitForSleepers(1)
        expectEqual(clock.nextDeadline, .init(offset: .seconds(5)))
        clock.advance(by: .seconds(5))
        await clock.waitForSleepers(1)
        expectEqual(clock.nextDeadline, .init(offset: .seconds(35)))
        expectEqual(core.taken("demo"), .init(state: .unsaved, permissions: [.notify]))
        expectEqual(core.record("demo").grants.allowed, [.readUsage])
        saves.letThrough()
        clock.advance(by: .seconds(30))
        #expect(await waitUntil { core.taken("demo") == nil })
        expectEqual(clock.sleeperCount, 0)
        expectEqual(
            log.values,
            [
                "Bifrost couldn't save a permission that was taken away. It stays off, and "
                    + "Bifrost is trying again.",
                "demo: The permission that was taken away is saved now.",
            ])
        await expectEqual(reopened(folder.url).record("demo").grants.allowed, [.readUsage])
    }

    // A lowered cap that can't be saved holds, tries again and says so, and the module asks again
    // after a restart rather than getting the old cap back. Its line in the Event log doesn't say
    // a permission is off, as none is.
    @Test func aLoweredCapThatCantBeSavedSaysSo() async throws {
        let folder = try TemporaryFolder()
        let (saves, log) = (FailingSaves(), Recorder<String>())
        let jobs = #"{"grants":{"allowed":["llm-jobs"],"removed":[]},"dailyCap":50}"#
        try StoreText.writeGrants(["demo": jobs], in: folder.url)
        let (core, clock) = core(folder, saves, log)
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        await core.waitForOpen()
        core.setDailyCap(10, module: "demo")
        #expect(
            await waitUntil {
                core.taken("demo") == .init(state: .unsaved, permissions: [.jobs])
            })
        expectEqual(core.record("demo").dailyCap, 10)
        #expect(await reopened(folder.url).record("demo").grants.allowed.isEmpty)
        saves.letThrough()
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        #expect(await waitUntil { core.taken("demo") == nil })
        expectEqual(
            log.values,
            [
                "Bifrost couldn't save a change to what this module may do. It still "
                    + "applies, and Bifrost is trying again.",
                "demo: The change to what this module may do is saved now.",
            ])
        let next = await reopened(folder.url).record("demo")
        #expect(next.grants.allowed == [.jobs] && next.dailyCap == 10)
    }

    // The cap for all modules has no stamp, so while it can't be saved its row in Settings has to
    // say so, from the first write that fails until one that has the cap in it lands. A save of
    // something else that fails doesn't say it of a cap that's already on disk.
    @Test func aCapForAllModulesThatCantBeSavedSaysSo() async throws {
        let folder = try TemporaryFolder()
        let (saves, log) = (FailingSaves(), Recorder<String>())
        let (core, clock) = core(folder, saves, log)
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        await core.waitForOpen()
        core.setDailyCap(5, module: "demo")
        await core.waitForWrites()
        #expect(!core.capInAllUnsaved())
        core.setDailyCapInAll(3)
        let changed = Recorder<Bool>()
        withObservationTracking {
            #expect(!core.capInAllUnsaved())
        } onChange: {
            changed.record(true)
        }
        #expect(await waitUntil { core.capInAllUnsaved() })
        #expect(changed.values == [true] && core.jobsInAll().cap == 3)
        #expect(await reopened(folder.url).dailyCapInAll == nil)

        // The third failure in a row, as waitForWrites tries again itself, so the next try is a
        // minute away.
        saves.letThrough()
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(60))
        #expect(await waitUntil { !core.capInAllUnsaved() })
        await expectEqual(reopened(folder.url).dailyCapInAll, 3)
        saves.failAgain()
        core.setDailyCap(6, module: "demo")
        await core.waitForWrites()
        #expect(!core.capInAllUnsaved())
    }

    // An unticked channel, a permission an update drops and a Remove go the same way, and each
    // service hears of a permission that's gone.
    @Test func everyWayOfTakingAwayGoesThroughTheStamp() async throws {
        let folder = try TemporaryFolder()
        let (saves, log) = (FailingSaves(), Recorder<String>())
        let asking = #"{"grants":{"allowed":["notify","slack-read"],"removed":[]},"#
            + #""settings":{"slack-read":{"workspaces":{"#
            + #""T0EXAMPLE1":["C0123ABCD","C0456EFGH"]}}}}"#
        let ids = ["dropped", "forgotten", "unticked"]
        try StoreText.writeGrants(
            Dictionary(uniqueKeysWithValues: ids.map { ($0, asking) }), in: folder.url)
        let (core, _) = core(folder, saves, log)
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        let hearing = HearingService()
        core.listener = hearing
        let entry = { (id: String, asks: [ModulePermission]) throws in
            let bytes = moduleBytes(id: id, asks: asks)
            let manifest = try ModuleManifest.parse(bytes.manifest).get()
            return DevModule(manifest: manifest, folder: "/tmp/\(id)", sha256: "").entry
        }
        let unticked = try entry("unticked", [.notify, .slackRead])
        core.lists.list(unticked)
        await core.waitForOpen()
        core.setChannels(["C0123ABCD"], module: "unticked")
        expectEqual(stamps(folder.url), ["dropped", "forgotten"])
        core.allow(try entry("dropped", [.slackRead]))
        expectEqual(stamps(folder.url), ["forgotten"])
        expectEqual(hearing.heard, ["revoked notify dropped"])
        await ended(core.startForget("forgotten"))
        #expect(stamps(folder.url).isEmpty)
        expectEqual(core.taken("unticked")?.permissions, [.slackRead])
        expectEqual(core.taken("dropped")?.permissions, [.notify])
        expectEqual(core.taken("forgotten")?.state, .unsaved)
        let next = await reopened(folder.url)
        for id in ids { #expect(next.record(id).grants.allowed.isEmpty, "\(id)") }
    }

    // A quit tries once more, without waiting for the next retry.
    @Test func aQuitTriesOnceMore() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (saves, log) = (FailingSaves(), Recorder<String>())
        try StoreText.writeGrants(["demo": Self.allowing], in: folder.url)
        let (core, _) = core(folder, saves, log)
        await core.waitForOpen()
        core.setPermission(.notify, on: false, module: "demo")
        #expect(await waitUntil { core.taken("demo")?.state == .unsaved })
        // Another switch turned off meanwhile is its own save, and what's logged as saved at the
        // end is both of them.
        core.setPermission(.readUsage, on: false, module: "demo")
        expectEqual(core.taken("demo")?.permissions, [.notify, .readUsage])
        expectEqual(core.taken("demo")?.state, .saving)
        saves.letThrough()
        core.stopAll()
        await core.waitForWrites()
        #expect(core.taken("demo") == nil)
        expectEqual(log.values.last, "demo: The permission that was taken away is saved now.")
        let grants = await reopened(folder.url).record("demo").grants
        #expect(grants.allowed.isEmpty)
        expectEqual(
            grants.removed,
            [
                .notify, .readUsage, .discuss, .jobs, .slackRead, .openLinks,
            ])
    }

    // MARK: Health

    // Health hears of a save that fails in each of the four stores a module has something in.
    @Test func healthHearsAboutEachModuleStore() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let support = folder.url
        let (reporter, events) = HealthReporter.make()
        let log = HealthStoreLog(health: reporter)
        let modules = support.appending(path: "Modules", directoryHint: .isDirectory)
        let clock = ManualClock()
        let core = HeimdallCore(
            supportFolder: support,
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: LinkCalls().links, clock: clock, storeLog: log, log: { _ in })
        let installed = InstalledModules(
            support: support,
            installer: ModuleInstaller(
                host: FakeCodeHost(), limits: .standard, moduleLimits: .standard),
            core: core, limits: .standard, clock: clock, storeLog: log, log: { _ in })
        let hub = ModuleHub(
            config: ModuleHubConfig(hostPath: "/usr/bin/true", storeFolder: support, storeLog: log),
            developerMode: { true }, open: { _ in }, close: { _ in }, clock: clock,
            ticker: ManualTicker(), log: { _ in }, core: core, installed: installed)
        defer { hub.stopAll() }
        try StoreText.write(
            ["version": 1, "modules": [["id": "demo"]]], as: StoreText.installed, in: support)
        try StoreText.write(
            ["version": 1, "modules": [["manifest": ["id": "ideas"]]]], as: StoreText.dev,
            in: support)
        hub.setDeveloperMode(true)
        await hub.waitForOpen()
        #expect(installed.held.count == 1 && hub.lists.heldDev.count == 1)
        try setMode(lockedMode, modules)
        defer { try? setMode(openMode, modules) }

        core.setPermission(.notify, on: false, module: "maps")
        hub.remove("ideas")
        hub.remove("demo")
        let maps = try ModuleManifest.parse(moduleBytes(id: "maps").manifest).get()
        let caller = CallingModule(
            entry: DevModule(manifest: maps, folder: "/tmp/maps", sha256: "").entry,
            isOn: { true }, allows: { _ in true })
        _ = await core.storageService.set(key: "a", value: .number(1), for: caller)
        await hub.waitForWrites()
        var heard: Set<String> = []
        for await event in events {
            if case .saveFailed(let what) = event { heard.insert(what) }
            if heard.count == 4 { break }
        }
        expectEqual(
            heard,
            [
                "the module records", "the dev modules", "the installed modules",
                "the storage of maps",
            ])
    }
}
