import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The publication contract's other cases, beside PublicationStopTests' rows: a relaunch with
// nothing kept, an approval that waits while another build completes, a first publication into an
// empty folder and into a legacy one, records Bifrost can't use, and a module an older SDK built.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let usageB = #"{"fiveHour":null,"sevenDay":null,"source":"account","updatedAt":6}"#
private let buildB = PublishedBuild(code: "draw(2)", version: "1.0.1", usage: usageB)

// A record Bifrost can't use, as the folder would hold it, and what the folder reads as then.
struct UnusableRecord: Sendable, CustomTestStringConvertible {
    let name: String
    let bytes: Data
    let state: PublicationState

    var testDescription: String { name }
}

let unusableRecords: [UnusableRecord] = [
    UnusableRecord(name: "truncated", bytes: buildB.record.prefix(40), state: .malformed),
    UnusableRecord(name: "not JSON", bytes: Data("format 1\n".utf8), state: .malformed),
    UnusableRecord(name: "no files", bytes: Data(#"{"format":1}"#.utf8), state: .malformed),
    UnusableRecord(
        name: "a key it doesn't know and no hashes",
        bytes: Data(#"{"format":1,"files":{},"extra":true}"#.utf8), state: .malformed),
    UnusableRecord(
        name: "a newer format", bytes: Data(#"{"format":2,"files":{"module.js":"x"}}"#.utf8),
        state: .unsupported(2)),
    UnusableRecord(
        name: "too big", bytes: Data(repeating: 0x20, count: PublicationRecord.maxBytes + 1),
        state: .malformed),
]

// A complete build Bifrost refuses, and the refusal its row shows.
struct RefusedBuild: Sendable, CustomTestStringConvertible {
    let name: String
    let build: PublishedBuild
    let refusal: LoadRefusal

    var testDescription: String { name }
}

let refusedBuilds: [RefusedBuild] = [
    RefusedBuild(
        name: "a key this Bifrost doesn't know",
        build: PublishedBuild(
            code: "draw(2)", version: "1.0.1", usage: usageB, extra: #""later":1,"#),
        refusal: .manifest(.unknownKey("later"))),
    RefusedBuild(
        name: "module.js over the cap",
        build: PublishedBuild(
            code: "draw(2);" + String(repeating: " ", count: ModuleLimits.standard.codeBytes),
            version: "1.0.1", usage: usageB),
        refusal: .codeTooLarge),
]

// The hub's folder read, with its first call held at the gate once it has read, so a test can
// let a later read overtake it.
final class FirstReadHeld: Sendable {
    let gate = TestGate()
    private let calls = Mutex(0)

    func read(_ folder: URL, _ limits: ModuleLimits, _ inventory: HostInventory) async -> Result<
        DevSnapshot, LoadRefusal
    > {
        let first = calls.withLock { count in
            count += 1
            return count == 1
        }
        let read = await DevFolder.read(folder, limits: limits, inventory: inventory)
        if first { await gate.pass() }
        return read
    }
}

// The approval Heimdall's panel shows, if it shows one.
@MainActor
private func approval(_ core: HeimdallCore) -> ApprovalRequest? {
    guard case .approval(let approval)? = core.desk.current?.kind else { return nil }
    return approval
}

// The stops of a first publication, from the marker to the record.
let firstPublicationStops: [PublishStep] = [.marked, .staged, .code, .sample, .manifest, .committed]

@MainActor
@Suite("Module hub, publication cases", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubPublicationTests {
    init() throws { try TestSandbox.require() }

    // Bifrost relaunched during a stopped publication has nothing kept, so a start takes only a
    // whole build: a folder part way is refused, with no host started, a complete publication of
    // another build says the code has changed, and the one it loaded still runs.
    @Test func aRelaunchAfterAStoppedPublicationTakesOnlyAWholeBuild() async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: false)
        defer { rig.remove() }
        let watch = PublicationWatch(rig: rig, builds: [publishedA, buildB], sampleMode: false)
        await watch.settle()
        let writer = RecordPublish(folder: folder, watcher: watcher)
        for (step, run) in writer.steps(buildB) where step <= .code { try run() }
        await rig.hub.waitForWrites()
        rig.hub.stopAll()
        let runs = rig.runs

        let next = rig.anotherHub()
        defer { next.stopAll() }
        next.panelOpened(mainPanel)
        #expect(await waitUntil { next.notice(of: "ideas") != nil })
        expectEqual(next.notice(of: "ideas"), .couldntStart)
        expectEqual(next.problem(of: "ideas"), .publication(.incomplete))
        expectEqual(rig.runs, runs)
        next.panelClosed(mainPanel)

        try writer.publish(buildB)
        next.panelOpened(mainPanel)
        #expect(await waitUntil { next.notice(of: "ideas") != nil })
        expectEqual(next.notice(of: "ideas"), .codeChanged)
        expectEqual(rig.runs, runs)
        #expect(await next.dev.reload("ideas") == nil)
        #expect(await waitUntil { rig.runs == runs + 1 })
        expectEqual(publishedCodes(rig).last, FakeModuleHost.codeLine(buildB.code))
    }

    // A stop before module.js is renamed leaves the record and the files of the build that was
    // loaded, which is a complete publication, so a relaunched Bifrost runs it.
    @Test func aRelaunchRunsTheLoadedBuildWhileItsRecordStillMatches() async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: true)
        defer { rig.remove() }
        let watch = PublicationWatch(rig: rig, builds: [publishedA, buildB], sampleMode: true)
        await watch.settle()
        let writer = RecordPublish(folder: folder, watcher: watcher)
        for (step, run) in writer.steps(buildB) where step <= .staged { try run() }
        await rig.hub.waitForWrites()
        rig.hub.stopAll()
        let runs = rig.runs

        let next = rig.anotherHub()
        defer { next.stopAll() }
        next.panelOpened(mainPanel)
        #expect(await waitUntil { rig.runs == runs + 1 })
        #expect(next.notice(of: "ideas") == nil && next.problem(of: "ideas") == nil)
        expectEqual(publishedCodes(rig).last, FakeModuleHost.codeLine(publishedA.code))
    }

    // A build that asks for more waits for the user's Allow while another completes that asks for
    // more again. Meanwhile a start runs the build the module has, and once the user allows, the
    // module starts on exactly the build they were shown, though the folder holds the newer one by
    // then. The newer one asks for its own Allow, and its code never runs before it, nor at all
    // after a Don't allow, when a start runs the build that was allowed.
    @Test(arguments: [true, false])
    func anApprovalPendingWhileAnotherBuildCompletes(allowsNewer: Bool) async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: false)
        defer { rig.remove() }
        let core = try rig.core
        let more = PublishedBuild(
            code: "draw(2)", version: "1.0.1", usage: usageB, asks: [.readUsage, .notify])
        let newer = PublishedBuild(
            code: "draw(3)", version: "1.0.2", usage: usageB,
            asks: [.readUsage, .notify, .readSessions])
        let newerLine = FakeModuleHost.codeLine(newer.code)
        let watch = PublicationWatch(
            rig: rig, builds: [publishedA, more, newer], sampleMode: false)
        await watch.settle()
        let writer = RecordPublish(folder: folder, watcher: watcher)
        try writer.publish(more)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { approval(core)?.new == [.notify] })

        #expect(await watch.restart())
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(publishedA.code))

        try writer.publish(newer)
        let first = try #require(core.desk.current)
        core.desk.answer(true, item: first.id)
        #expect(await waitUntil { watch.reloads == 1 })
        // The run's usage.get has to be answered before a restart ends it, or publishedAnswers
        // stops at the gap that leaves and the restart's wait can never be met.
        #expect(await waitUntil { rig.runs == 3 && publishedAnswers(rig).count == 3 })
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(more.code))
        expectEqual(rig.hub.entry("ideas")?.manifest.version.description, "1.0.1")
        #expect(rig.hub.notice(of: "ideas") == nil)

        // The newer build's reload asks again, for what it adds, and nothing of it runs meanwhile.
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { approval(core)?.new == [.readSessions] })
        #expect(rig.runs == 3 && !rig.received(newerLine))
        #expect(await watch.restart())
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(more.code))
        #expect(!rig.received(newerLine))

        let second = try #require(core.desk.current)
        core.desk.answer(allowsNewer, item: second.id)
        #expect(await waitUntil { rig.hub.dev.reloadingAfterChange.isEmpty })
        if allowsNewer {
            #expect(await waitUntil { watch.reloads == 2 && rig.runs == 5 })
            expectEqual(watch.lastCode, newerLine)
            #expect(rig.hub.problem(of: "ideas") == nil)
        } else {
            expectEqual(watch.reloads, 1)
            expectEqual(rig.hub.problem(of: "ideas"), .moreNotAllowed)
            expectEqual(rig.hub.entry("ideas")?.manifest.version.description, "1.0.1")
            #expect(await watch.restart())
            expectEqual(watch.lastCode, FakeModuleHost.codeLine(more.code))
            #expect(!rig.received(newerLine))
        }
        #expect(core.desk.current == nil)
    }

    // An Allow only ever answers the request it was shown, so a change while it waits can't take
    // it for another one (the user's decision on development grants). Beside a newer build that
    // asks for more (anApprovalPendingWhileAnotherBuildCompletes), a build with another id
    // completes here: the Allow takes the build that was shown, for the module it was shown for,
    // and the other id is a new module that asks for everything it wants, even what the first was
    // just allowed. Its code never runs before the answer, nor after a Don't allow.
    @Test func anApprovalPendingWhileABuildWithAnotherIDCompletes() async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: false)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let more = PublishedBuild(
            code: "draw(2)", version: "1.0.1", usage: usageB, asks: [.readUsage, .notify])
        let renamed = PublishedBuild(
            code: "draw(3)", version: "1.0.2", usage: usageB, asks: [.readUsage, .notify],
            id: "notes")
        let renamedLine = FakeModuleHost.codeLine(renamed.code)
        let watch = PublicationWatch(rig: rig, builds: [publishedA, more], sampleMode: false)
        await watch.settle()
        let writer = RecordPublish(folder: folder, watcher: watcher)
        try writer.publish(more)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { approval(core)?.new == [.notify] })

        try writer.publish(renamed)
        let first = try #require(core.desk.current)
        core.desk.answer(true, item: first.id)
        #expect(await waitUntil { watch.reloads == 1 })
        // The run's usage.get is answered before a restart ends it, as in the test above.
        #expect(await waitUntil { rig.runs == 2 && publishedAnswers(rig).count == 2 })
        expectEqual(hub.entry("ideas")?.manifest.version.description, "1.0.1")
        expectEqual(core.record("ideas").grants.allowed, [.notify, .readUsage])

        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { approval(core)?.module == "notes" })
        let asked = try #require(approval(core))
        expectEqual(asked.kind, .load)
        expectEqual(asked.new, [.notify, .readUsage])
        #expect(core.record("notes").grants.allowed.isEmpty)
        #expect(await watch.restart())
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(more.code))
        #expect(!rig.received(renamedLine))

        let second = try #require(core.desk.current)
        core.desk.answer(false, item: second.id)
        #expect(await waitUntil { hub.dev.reloadingAfterChange.isEmpty })
        expectEqual(hub.lists.modules.map(\.id), ["ideas"])
        expectEqual(hub.problem(of: "ideas"), .moreNotAllowed)
        #expect(core.record("notes").grants.allowed.isEmpty)
        #expect(await watch.restart())
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(more.code))
        #expect(!rig.received(renamedLine))
        #expect(core.desk.current == nil)
    }

    // The same when the module moves to another folder while its Reload's approval waits: Remove
    // takes that approval off the desk, so a click on it that lands later does nothing, and a Load
    // of the id from the new folder asks for everything its build wants, with nothing of the old
    // module's grants and nothing from the answer it never got.
    @Test func anApprovalPendingWhenTheModuleMovesToAnotherFolder() async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: false)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let more = PublishedBuild(
            code: "draw(2)", version: "1.0.1", usage: usageB, asks: [.readUsage, .notify])
        try RecordPublish(folder: folder, watcher: watcher).publish(more)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { approval(core)?.new == [.notify] })
        let first = try #require(core.desk.current)

        let moved = URL(filePath: rig.folder.appending("moved"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: false)
        try RecordPublish(folder: moved, watcher: watcher).publish(more)
        hub.remove("ideas")
        #expect(await waitUntil { core.desk.current == nil })
        core.desk.answer(true, item: first.id)
        await hub.waitForWrites()
        #expect(core.record("ideas").grants.allowed.isEmpty)

        let load = Task { await hub.dev.load(folder: moved) }
        #expect(await waitUntil { approval(core)?.kind == .load })
        expectEqual(approval(core)?.new, [.notify, .readUsage])
        #expect(core.record("ideas").grants.allowed.isEmpty)
        core.desk.answer(false, item: try #require(core.desk.current).id)
        await expectEqual(ended(load), .notAllowed)
        #expect(hub.lists.modules.isEmpty)
        #expect(core.record("ideas").grants.allowed.isEmpty)
        #expect(!rig.received(FakeModuleHost.codeLine(more.code)))
    }

    // A complete build that Bifrost refuses, here with a key a later SDK wrote or a module.js over
    // the cap, shows on the row as the watch reads it, and a start meanwhile runs the build the
    // module has rather than stopping on the refusal.
    @Test(arguments: refusedBuilds)
    func aWholeBuildBifrostRefusesKeepsTheLastBuildRunning(_ refused: RefusedBuild) async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: true)
        defer { rig.remove() }
        let watch = PublicationWatch(
            rig: rig, builds: [publishedA, refused.build], sampleMode: true)
        await watch.settle()
        try RecordPublish(folder: folder, watcher: watcher).publish(refused.build)
        await watch.settle()
        expectEqual(rig.hub.problem(of: "ideas"), refused.refusal)
        #expect(await watch.restart())
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(publishedA.code))
        expectEqual(rig.hub.problem(of: "ideas"), refused.refusal)
        expectEqual(watch.outcome, PublicationOutcome(reloads: 0, mixed: 0, refused: 1))
    }

    // A watch's read that a press of Reload overtakes compares the folder with the entry as it is
    // once the read is back, so the kept build is always the entry's, and the watch's next round
    // ends on the newest build. No panel is open, so no start keeps a build of its own meanwhile.
    @Test func aWatchReadOvertakenByAReloadKeepsOnlyTheEntrysBuild() async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: true)
        defer { rig.remove() }
        let hub = rig.hub
        let watch = PublicationWatch(rig: rig, builds: [publishedA, buildB], sampleMode: true)
        await watch.settle()
        hub.panelClosed(mainPanel)
        let held = FirstReadHeld()
        defer { held.gate.openAll() }
        hub.dev.folderRead = { await held.read($0, $1, $2) }

        // The watch reads build A and is held, the folder takes build B, and a press of Reload
        // takes that.
        watcher.change(PublicationRecord.fileName, in: folder)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await held.gate.waitUntilHolding(1))
        try RecordPublish(folder: folder, watcher: FakeFolderWatcher()).publish(buildB)
        #expect(await hub.dev.reload("ideas") == nil)
        let entryB = try #require(hub.entry("ideas"))
        expectEqual(entryB.codeSha256, ModuleCode.sha256(of: Data(buildB.code.utf8)))
        expectEqual(hub.dev.kept["ideas"]?.isBuild(of: entryB), true)

        held.gate.openAll()
        #expect(await waitUntil { hub.dev.reloadingAfterChange.isEmpty })
        let after = try #require(hub.entry("ideas"))
        expectEqual(hub.dev.kept["ideas"]?.isBuild(of: after), true)

        // The folder's change reaches the watch, which ends on build B.
        watcher.change(PublicationRecord.fileName, in: folder)
        rig.clock.advance(by: .milliseconds(300))
        #expect(
            await waitUntil {
                hub.dev.reloadingAfterChange.isEmpty
                    && hub.dev.reloadTimers["ideas"]?.isPending != true
                    && hub.entry("ideas")?.codeSha256 == entryB.codeSha256
            })
        let final = try #require(hub.entry("ideas"))
        expectEqual(hub.dev.kept["ideas"]?.isBuild(of: final), true)
    }

    // A Load of a folder that a first publication is still writing is refused at every stop from
    // the marker on, even once all three files are in, and loads once the record is.
    @Test(arguments: firstPublicationStops)
    func aFirstPublicationIntoAnEmptyFolderNeverLoadsHalfWay(_ stop: PublishStep) async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: publishedUsageEachRun, watcher: watcher)
        defer { rig.remove() }
        let folder = URL(filePath: rig.folder.appending("ideas"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let writer = RecordPublish(folder: folder, watcher: watcher)
        for (step, run) in writer.steps(publishedA) where step <= stop { try run() }
        let loaded = try await rig.loadAllowing(folder)
        expectEqual(loaded, (stop < .committed ? .publication(.incomplete) : nil))
        expectEqual(rig.hub.lists.modules.isEmpty, (stop < .committed))
    }

    // A module an older SDK built, running, then its first publication with a record: at every stop
    // nothing reloads and the row shows nothing, a start runs the legacy build, and the record's
    // rename reloads the new build once.
    @Test(arguments: firstPublicationStops)
    func aFirstPublicationIntoALegacyFolder(_ stop: PublishStep) async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: publishedUsageEachRun, watcher: watcher)
        defer { rig.remove() }
        let folder = URL(filePath: rig.folder.appending("ideas"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in RecordPublish.files {
            try publishedA.bytes(of: name)?.write(to: folder.appending(path: name))
        }
        #expect(try await rig.loadAllowing(folder) == nil)
        rig.hub.panelOpened(mainPanel)
        let watch = PublicationWatch(rig: rig, builds: [publishedA, buildB], sampleMode: false)
        await watch.settle()

        let writer = RecordPublish(folder: folder, watcher: watcher)
        for (step, run) in writer.steps(buildB) where step <= stop { try run() }
        await watch.settle()
        if stop < .committed {
            expectEqual(watch.reloads, 0)
            #expect(await watch.restart(), "a start part way runs the legacy build")
            expectEqual(watch.lastCode, FakeModuleHost.codeLine(publishedA.code))
        }
        try writer.publish(buildB)
        await watch.settle()
        expectEqual(watch.outcome, PublicationOutcome(reloads: 1, mixed: 0, refused: 0))
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(buildB.code))
    }

    // A record Bifrost can't use beside a newer build's files is neither a whole build nor a legacy
    // module: the module keeps running the build it has, and so does a start, with the row saying
    // what's wrong until the folder holds a whole build again, as does a Reload or a Load.
    @Test(arguments: unusableRecords)
    func aRecordBifrostCantUseShowsOnTheRow(_ record: UnusableRecord) async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: true)
        defer { rig.remove() }
        let watch = PublicationWatch(rig: rig, builds: [publishedA, buildB], sampleMode: true)
        await watch.settle()
        for name in RecordPublish.files {
            try buildB.bytes(of: name)?.write(to: folder.appending(path: name))
            watcher.change(name, in: folder)
        }
        try record.bytes.write(to: folder.appending(path: PublicationRecord.fileName))
        watcher.change(PublicationRecord.fileName, in: folder)
        await watch.settle()
        expectEqual(watch.reloads, 0)
        let later = record.state == .unsupported(2)
        let text =
            later
            ? "This build needs a newer Bifrost, so the last one is still running."
            : "Bifrost can't read this build's record. Build the module again."
        expectEqual(rig.hub.problem(of: "ideas"), .publication(record.state))
        expectEqual(rig.hub.problemText(of: "ideas"), text)
        #expect(rig.hub.notice(of: "ideas") == nil)
        #expect(await watch.restart())
        expectEqual(watch.lastCode, FakeModuleHost.codeLine(publishedA.code))
        expectEqual(rig.hub.entry("ideas")?.manifest.version.description, "1.0.0")
        expectEqual(rig.hub.problemText(of: "ideas"), text)

        await expectEqual(rig.hub.dev.reload("ideas"), .publication(record.state))
        expectEqual(rig.hub.problem(of: "ideas"), .publication(record.state))
        #expect(rig.hub.notice(of: "ideas") == nil)

        let other = try HubRig(watcher: FakeFolderWatcher())
        defer { other.remove() }
        try await expectEqual(other.loadAllowing(folder), .publication(record.state))
        // With nothing running there's no last build to speak of.
        expectEqual(
            LoadRefusal.publication(record.state).text,
            (later ? "This build needs a newer Bifrost." : text))

        try RecordPublish(folder: folder, watcher: watcher).publish(buildB)
        await watch.settle()
        expectEqual(watch.reloads, 1)
        #expect(rig.hub.problemText(of: "ideas") == nil)
    }

    // A publication that stays part way is told to the log once, when the folder starts reading
    // that way, and once more when it's whole again, never in the Event log, and the hub says
    // what the folder last read as for developer tooling.
    @Test func aPublicationThatStaysUnfinishedIsLoggedOnceAndNeverInTheEventLog() async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: false)
        defer { rig.remove() }
        let told = Recorder<String>()
        rig.hub.dev.publicationLog = { told.record("\($0) \($1.word)") }
        let watch = PublicationWatch(rig: rig, builds: [publishedA, buildB], sampleMode: false)
        await watch.settle()
        expectEqual(rig.hub.dev.publication(of: "ideas"), .complete)
        let events = rig.log.values
        let writer = RecordPublish(folder: folder, watcher: watcher)
        for (step, run) in writer.steps(buildB) where step <= .code { try run() }
        for _ in 0..<3 {
            await watch.settle()
            for name in HubRig.publishedNames { watcher.change(name, in: folder) }
        }
        await watch.settle()
        expectEqual(rig.hub.dev.publication(of: "ideas"), .incomplete)
        expectEqual(told.values, ["ideas incomplete"])
        expectEqual(rig.log.values, events)
        #expect(rig.hub.problem(of: "ideas") == nil)

        try writer.publish(buildB)
        await watch.settle()
        expectEqual(rig.hub.dev.publication(of: "ideas"), .complete)
        expectEqual(told.values, ["ideas incomplete", "ideas complete"])
        expectEqual(rig.log.values, events + ["ideas: Reloaded after its files changed."])
    }

    // The kept build goes when Developer mode goes off, so a start once it's back on reads the
    // folder as a relaunch does, and with a Remove, so a Load of the same id asks again and never
    // brings back the build the user allowed for the module that was removed.
    @Test func theKeptBuildGoesWithDeveloperModeAndRemove() async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: false)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let watch = PublicationWatch(rig: rig, builds: [publishedA, buildB], sampleMode: false)
        await watch.settle()
        let writer = RecordPublish(folder: folder, watcher: watcher)
        for (step, run) in writer.steps(buildB) where step <= .code { try run() }
        await watch.settle()
        #expect(await watch.restart())
        #expect(hub.dev.kept["ideas"] != nil)

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        for panel in rig.calls.closed { hub.panelClosed(panel) }
        #expect(hub.dev.kept.isEmpty)
        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.notice(of: "ideas") != nil })
        expectEqual(hub.notice(of: "ideas"), .couldntStart)
        expectEqual(hub.problem(of: "ideas"), .publication(.incomplete))

        hub.remove("ideas")
        #expect(hub.dev.kept.isEmpty)
        await hub.waitForWrites()
        #expect(core.record("ideas").grants.allowed.isEmpty)
        try await expectEqual(rig.loadAllowing(folder), .publication(.incomplete))
        try writer.publish(buildB)
        #expect(try await rig.loadAllowing(folder) == nil)
        expectEqual(core.record("ideas").grants.allowed, [.readUsage])
        expectEqual(
            hub.dev.kept["ideas"]?.files.codeSha256, ModuleCode.sha256(of: Data("draw(2)".utf8)))
    }

    // A module built by an SDK that writes no record loads, reloads after a change and shows a
    // rebuild it hasn't reloaded as a changed code, as it always has.
    @Test func aModuleBuiltWithoutARecordLoadsAsItAlwaysHas() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(afterCode: HubRig.recordPid, watcher: watcher)
        defer { rig.remove() }
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await rig.hub.dev.load(folder: folder) == nil)
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.pids.count == 1 })

        try rig.writeCode("draw(2)", in: folder)
        watcher.change("module.js", in: folder)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { rig.pids.count == 2 })
        let reloaded = "ideas: Reloaded after its files changed."
        expectEqual(rig.log.values.filter { $0 == reloaded }.count, 1)
        #expect(rig.received(FakeModuleHost.codeLine("draw(2)")))
    }
}
