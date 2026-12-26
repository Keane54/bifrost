import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The core offering to clear a module's stored data when the module loses slack-read, through a
// Settings switch, a manifest that drops it or a Disconnect, and clearing it on the user's Clear
// data. It's a file of its own in HeimdallCoreTests' suite, as that file's rig is private to it.
// Slack is a connected account from a slack.json with no token and a reader on a fake Slack, so
// nothing reaches Slack or a keychain, and the hub's hooks are a stand-in that writes down what
// it hears.

@MainActor
private final class ClearCore {
    let folder: TemporaryFolder
    let support: URL
    let clock = ManualClock()
    let links = LinkCalls()
    // Every line the core writes to the Event log.
    let lines = Recorder<String>()
    let account: SlackAccount
    let reader: SlackReader
    let core: HeimdallCore
    // The modules the hub lists, by id.
    var listed: [String: ModuleEntry] = [:] { didSet { core.lists.list(Array(listed.values)) } }
    // The modules with a run going, which the hub's onClearing ends.
    var running: Set<String> = []
    // What the hub's hooks heard, in order, each with whether the module's storage folder was
    // still there and how many times the Event log had said a module was cleared.
    private(set) var heard: [String] = []

    init() async throws {
        let folder = try TemporaryFolder()
        self.folder = folder
        support = folder.url.appending(path: "support", directoryHint: .isDirectory)
        let slackFolder = folder.url.appending(path: "slack", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: slackFolder, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let connection = SlackConnection(
            teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
            teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: nil,
            connectedAt: now)
        try JSONFile.write(
            JSONFile.encode(SlackConnectionFile(connection: connection)),
            to: SlackConnectionFile.url(in: slackFolder))
        let account = SlackAccount(
            variant: .development, support: slackFolder, store: MemorySecretStore(),
            web: FakeSlackWeb(), openInBrowser: { _ in false }, clock: clock, now: { now },
            log: { _ in })
        await account.waitForOpen()
        let reader = SlackReader(
            tokens: FakeTokens(), web: FakeSlackWeb(), clock: clock, now: { now }, log: { _ in })
        account.onDisconnect = { [weak reader] in await reader?.forgetAll() }
        self.account = account
        self.reader = reader
        let lines = lines
        core = HeimdallCore(
            supportFolder: support,
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: links.links, slack: SlackParts(account: account, reader: reader), clock: clock,
            log: { lines.record($0) })
        core.lists.developerOn = true
        core.onClearing = { [unowned self] id in
            self.heard.append(
                "clearing \(id), folder \(self.hasFolder(id)), lines \(self.clearedLines)")
            return self.running.remove(id) != nil
        }
        core.onCleared = { [unowned self] id, ran in
            self.heard.append(
                "cleared \(id) ran \(ran), folder \(self.hasFolder(id)), "
                    + "lines \(self.clearedLines)")
        }
        await core.waitForOpen()
    }

    // Stops the core and the reader, and takes the folder away once the core's stores have
    // saved, as a quit waits for them.
    func stop() async {
        core.stopAll()
        await reader.stop()
        await core.waitForWrites()
        folder.remove()
    }

    // A module that asks for these permissions, listed as the hub would list it.
    @discardableResult
    func list(
        _ id: String, name: String = "Demo", asks: [ModulePermission] = [.slackRead],
        sampleData: Bool = false
    ) -> ModuleEntry {
        let manifest = ModuleManifest(
            id: id, name: name, framework: 1, panels: [ModulePanel(id: "main", title: name)],
            permissions: asks.map { PermissionRequest(permission: $0, reason: "To try it.") })
        let entry = ModuleEntry(
            manifest: manifest, folder: folder.appending(id), codeSha256: "",
            manifestSha256: nil, origin: .dev, sampleData: sampleData)
        listed[id] = entry
        return entry
    }

    // Lists the module and allows it everything it asks for, with a channel chosen when it reads
    // Slack, so no picker comes up.
    @discardableResult
    func allowed(
        _ id: String, name: String = "Demo", asks: [ModulePermission] = [.slackRead],
        sampleData: Bool = false
    ) -> ModuleEntry {
        let entry = list(id, name: name, asks: asks, sampleData: sampleData)
        if asks.contains(.slackRead) { core.setChannels([SlackFixtures.channel], module: id) }
        core.allow(entry)
        return entry
    }

    // The module as a call from its run reaches the storage service.
    func calling(_ id: String) throws -> CallingModule {
        let entry = try #require(listed[id])
        return CallingModule(entry: entry, isOn: { true }, allows: { _ in true })
    }

    // Stores the value for the module, as its run would, and puts it on disk.
    func store(_ id: String, _ value: Double = 1) async throws {
        let set = await core.storageService.set(
            key: "k", value: .number(value), for: try calling(id))
        if case .failure(let refusal) = set { Issue.record("The set was refused: \(refusal)") }
        await core.storageService.flush()
    }

    // What the module would get back for its key now.
    func stored(_ id: String) async throws -> WireValue? {
        let module = try calling(id)
        guard case .success(let value) = await core.storageService.get(key: "k", for: module)
        else { return nil }
        return value
    }

    func hasFolder(_ id: String) -> Bool {
        guard let folder = ModuleStorage.folder(for: id, in: support) else { return false }
        return fileExists(folder.path(percentEncoded: false))
    }

    var clearedLines: Int {
        lines.values.filter { $0.hasSuffix(": stored data cleared.") }.count
    }

    // The offer that shows, or nil.
    var offer: ClearDataAsk? {
        guard case .clearData(let ask)? = core.desk.current?.kind else { return nil }
        return ask
    }

    // The approval that shows, or nil.
    var approval: ApprovalRequest? {
        guard case .approval(let approval)? = core.desk.current?.kind else { return nil }
        return approval
    }

    // Keep with false, or Clear data with true, on the offer that shows, and for Clear data
    // waits until the Event log says the module's data has gone.
    func answer(_ clear: Bool) async throws {
        let item = try #require(core.desk.current)
        guard case .clearData = item.kind else {
            Issue.record("No offer shows.")
            return
        }
        let before = clearedLines
        core.desk.answerClear(clear, item: item.id)
        if clear { #expect(await waitUntil { self.clearedLines > before }) }
    }

    // Turns the permission off for the module, as its Settings switch does, and waits for the
    // storage service's check.
    func switchOff(_ id: String, _ permission: ModulePermission = .slackRead) async {
        core.setPermission(permission, on: false, module: id)
        await core.storageService.waitForChecks()
    }

    // The modules of every offer on the desk, Keeping each one in turn.
    func keepEveryOffer() -> [String] {
        var modules: [String] = []
        while let item = core.desk.current, case .clearData(let ask) = item.kind {
            modules.append(ask.module)
            core.desk.answerClear(false, item: item.id)
        }
        return modules
    }
}

extension HeimdallCoreTests {
    // slack-read turned off for a module that has stored something puts the offer on the desk,
    // naming the module and where it came from, once the check has found the data.
    @Test func slackReadOffOffersToClearAModuleWithData() async throws {
        let rig = try await ClearCore()
        let demo = rig.allowed("demo")
        try await rig.store("demo")
        await rig.switchOff("demo")
        expectEqual(
            rig.offer,
            ClearDataAsk(
                module: "demo", moduleName: "Demo", source: demo.source,
                permission: .slackRead))
        expectEqual(rig.core.desk.held, 1)
        #expect(rig.heard.isEmpty)
        await rig.stop()
    }

    // A module that hasn't stored anything has nothing to clear, so nothing shows, and the check
    // doesn't make its folder.
    @Test func aModuleWithNothingStoredGetsNoOffer() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        await rig.switchOff("demo")
        #expect(rig.core.desk.current == nil)
        #expect(!rig.hasFolder("demo"))
        await rig.stop()
    }

    // A Disconnect takes Slack from every module that held slack-read, so each of them that has
    // stored something gets an offer, one after another. One with nothing stored, and one that
    // stored something but never read Slack, get none.
    @Test func aDisconnectOffersForEachModuleWithData() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        rig.allowed("notes", name: "Notes")
        rig.allowed("quiet", name: "Quiet")
        rig.allowed("plain", name: "Plain", asks: [.notify])
        for id in ["demo", "notes", "plain"] { try await rig.store(id) }

        await rig.account.onDisconnect()
        await rig.core.storageService.waitForChecks()
        expectEqual(rig.core.desk.held, 2)
        expectEqual(Set(rig.keepEveryOffer()), ["demo", "notes"])
        #expect(rig.core.desk.current == nil)
        await rig.stop()
    }

    // An update or a Reload whose manifest no longer asks for slack-read takes Slack from the
    // module as its switch does, so one that has stored something gets the offer, and a later
    // manifest that asks for it again takes the offer away, as the switch turned back on does. A
    // manifest that still asks gets none, and so does one that drops slack-read from a module
    // that had already lost it (final review M6).
    @Test func aManifestThatDropsSlackReadOffersToClear() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        try await rig.store("demo")
        rig.core.allow(rig.list("demo", asks: [.slackRead, .notify]))
        await rig.core.storageService.waitForChecks()
        #expect(rig.core.desk.current == nil)
        let next = rig.list("demo", asks: [.notify])
        rig.core.allow(next)
        await rig.core.storageService.waitForChecks()
        expectEqual(
            rig.offer,
            ClearDataAsk(
                module: "demo", moduleName: "Demo", source: next.source,
                permission: .slackRead))
        // Its channels went with slack-read, so the picker comes up in the offer's place.
        rig.core.allow(rig.list("demo", asks: [.slackRead, .notify]))
        #expect(rig.offer == nil)
        rig.core.desk.answerPick(nil, item: try #require(rig.core.desk.current?.id))
        await rig.core.waitForClears()
        #expect(rig.core.desk.current == nil)
        try await expectEqual(rig.stored("demo"), .number(1))

        rig.allowed("notes", name: "Notes")
        try await rig.store("notes")
        await rig.switchOff("notes")
        try await rig.answer(false)
        rig.core.allow(rig.list("notes", name: "Notes", asks: [.notify]))
        await rig.core.storageService.waitForChecks()
        #expect(rig.core.desk.current == nil)
        await rig.stop()
    }

    // The desk can take an offer off again in the very turn it goes up, as a panel that closes as
    // it opens would, and the module still gets an offer at its next loss, as the first one has
    // ended rather than being kept as one that's still up (final review M9).
    @Test func anOfferAnsweredInItsOwnTurnLeavesNothingBehind() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        try await rig.store("demo")
        rig.links.onOpen = { [weak core = rig.core] in core?.desk.panelClosed() }
        await rig.switchOff("demo")
        #expect(rig.core.desk.current == nil)
        rig.links.onOpen = nil
        #expect(
            await waitUntil {
                rig.core.offerClear("demo", after: .slackRead)
                return rig.offer?.module == "demo"
            })
        try await rig.answer(false)
        await rig.stop()
    }

    // open-links hands a module nothing it could keep, so turning it off offers nothing, and nor
    // does any switch but slack-read (user decision, 2026-12-16).
    @Test func openLinksOffOffersNothing() async throws {
        let rig = try await ClearCore()
        let asks = ModulePermission.allCases.filter { $0 != .slackRead }
        rig.allowed("demo", asks: asks)
        try await rig.store("demo")
        for permission in asks { await rig.switchOff("demo", permission) }
        #expect(rig.core.desk.current == nil)
        await rig.stop()
    }

    // While a module's offer is on the desk another loss, or a late check, puts no second one up.
    @Test func oneOfferAtATimeForAModule() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        try await rig.store("demo")
        await rig.switchOff("demo")
        await rig.switchOff("demo")
        rig.core.offerClear("demo", after: .slackRead)
        expectEqual(rig.core.desk.held, 1)
        try await rig.answer(false)
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForClears()

        // Once the user's answered, a new loss offers again.
        await rig.switchOff("demo")
        expectEqual(rig.offer?.module, "demo")
        await rig.stop()
    }

    // When the module's files can't be deleted, the Event log doesn't say its data was cleared,
    // the module still has it, and it starts again as it was.
    @Test func aClearThatFailsDoesntSayItWorked() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        rig.running = ["demo"]
        try await rig.store("demo")
        let folder = try #require(ModuleStorage.folder(for: "demo", in: rig.support))
            .path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        await rig.switchOff("demo")
        rig.core.desk.answerClear(true, item: try #require(rig.core.desk.current?.id))
        await rig.core.waitForClears()
        expectEqual(rig.clearedLines, 0)
        expectEqual(rig.heard.last, "cleared demo ran true, folder true, lines 0")
        try await expectEqual(rig.stored("demo"), .number(1))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        await rig.stop()
    }

    // slack-read turned back on, with the user's Allow, takes the offer off the desk unanswered,
    // so nothing's cleared, and the module reads again with its data as it was.
    @Test func turningSlackReadBackOnDropsTheOffer() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        try await rig.store("demo")
        rig.core.setPermission(.slackRead, on: false, module: "demo")
        let turningOn = rig.core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { rig.approval?.kind == .switchedOn })
        await rig.core.storageService.waitForChecks()
        expectEqual(rig.core.desk.held, 2)

        rig.core.desk.answer(true, item: try #require(rig.core.desk.current?.id))
        await ended(turningOn)
        #expect(rig.core.desk.current == nil)
        #expect(rig.core.record("demo").grants.allowed.contains(.slackRead))
        try await expectEqual(rig.stored("demo"), .number(1))
        expectEqual(rig.clearedLines, 0)
        #expect(rig.heard.isEmpty)
        await rig.stop()
    }

    // A Remove takes the module's offer off the desk with everything else of it, and an offer
    // for a module that's no longer listed, or is being forgotten, never goes up.
    @Test func aRemovedModulesOfferGoes() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        try await rig.store("demo")
        await rig.switchOff("demo")
        expectEqual(rig.offer?.module, "demo")
        let forget = rig.core.startForget("demo")
        #expect(rig.core.desk.current == nil)
        rig.core.offerClear("demo", after: .slackRead)
        #expect(rig.core.desk.current == nil)
        await ended(forget)
        #expect(rig.heard.isEmpty)
        expectEqual(rig.clearedLines, 0)

        rig.allowed("notes", name: "Notes")
        try await rig.store("notes")
        rig.listed["notes"] = nil
        await rig.switchOff("notes")
        #expect(rig.core.desk.current == nil)
        await rig.stop()
    }

    // Clear data deletes the module's storage on disk and the values it held, and the Event log
    // says so. The module's next get starts from nothing.
    @Test func clearDataEmptiesTheStoreOnDisk() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        try await rig.store("demo")
        #expect(rig.hasFolder("demo"))
        await rig.switchOff("demo")
        try await rig.answer(true)
        #expect(!rig.hasFolder("demo"))
        #expect(rig.lines.values.contains("demo: stored data cleared."))
        try await expectEqual(rig.stored("demo"), .null)
        await rig.core.storageService.flush()
        #expect(!rig.hasFolder("demo"))
        #expect(rig.core.desk.current == nil)
        await rig.stop()
    }

    // Keep clears nothing and changes nothing: the data stays on disk, the run isn't touched and
    // slack-read stays off.
    @Test func keepLeavesEverything() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        try await rig.store("demo")
        rig.running = ["demo"]
        await rig.switchOff("demo")
        try await rig.answer(false)
        #expect(rig.core.desk.current == nil)
        #expect(rig.hasFolder("demo"))
        try await expectEqual(rig.stored("demo"), .number(1))
        expectEqual(rig.running, ["demo"])
        #expect(rig.heard.isEmpty)
        expectEqual(rig.clearedLines, 0)
        #expect(!rig.core.record("demo").grants.allowed.contains(.slackRead))
        await rig.stop()
    }

    // Clearing one module's data leaves every other module's as it was, on disk and open.
    @Test func clearingNeverTouchesAnotherModule() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        rig.allowed("notes", name: "Notes")
        try await rig.store("demo")
        try await rig.store("notes", 2)
        await rig.switchOff("demo")
        try await rig.answer(true)
        #expect(!rig.hasFolder("demo"))
        #expect(rig.hasFolder("notes"))
        try await expectEqual(rig.stored("notes"), .number(2))
        expectEqual(
            rig.lines.values.filter { $0.hasSuffix("stored data cleared.") },
            ["demo: stored data cleared."])
        await rig.stop()
    }

    // A running module's run ends before anything's cleared, so it can't write back what it
    // holds in memory, and it starts again only once the data's gone and the Event log has said
    // so. A module that wasn't running isn't started.
    @Test func clearDataStopsARunningModuleFirstAndStartsItLast() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        rig.allowed("notes", name: "Notes")
        try await rig.store("demo")
        try await rig.store("notes")
        rig.running = ["demo"]
        await rig.switchOff("demo")
        try await rig.answer(true)
        await rig.switchOff("notes")
        try await rig.answer(true)
        expectEqual(
            rig.heard,
            [
                "clearing demo, folder true, lines 0",
                "cleared demo ran true, folder false, lines 1",
                "clearing notes, folder true, lines 1",
                "cleared notes ran false, folder false, lines 2",
            ])
        await rig.stop()
    }

    // A module in sample mode still gets the offer, as its real store can hold what an earlier
    // real run read.
    @Test func aSampleModeModuleStillGetsTheOffer() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo", sampleData: true)
        try await rig.store("demo")
        await rig.switchOff("demo")
        expectEqual(rig.offer?.module, "demo")
        await rig.stop()
    }

    // A reconnect leaves an offer that's up, as the data's still there, but a check that ends
    // once Slack's back and the module reads again puts nothing up.
    @Test func aReconnectLeavesTheOfferButALateCheckOffersNothing() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        rig.allowed("notes", name: "Notes")
        try await rig.store("demo")
        try await rig.store("notes")
        await rig.account.onDisconnect()
        await rig.core.storageService.waitForChecks()
        expectEqual(rig.core.desk.held, 2)
        rig.account.onConnect()
        #expect(rig.core.isSlackConnected)
        expectEqual(rig.core.desk.held, 2)
        expectEqual(Set(rig.keepEveryOffer()), ["demo", "notes"])
        await rig.core.waitForClears()

        rig.core.offerClear("demo", after: .slackRead)
        #expect(rig.core.desk.current == nil)
        await rig.stop()
    }

    // Once Bifrost starts to quit, or the module stops being listed, Clear data on an offer that
    // was still up clears nothing.
    @Test func clearDataDoesNothingOnceTheModuleOrBifrostIsGoing() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        rig.allowed("notes", name: "Notes")
        try await rig.store("demo")
        try await rig.store("notes")
        await rig.switchOff("demo")
        await rig.switchOff("notes")
        rig.listed["demo"] = nil
        rig.core.desk.answerClear(true, item: try #require(rig.core.desk.current?.id))
        expectEqual(rig.offer?.module, "notes")
        rig.core.desk.answerClear(true, item: try #require(rig.core.desk.current?.id))
        rig.core.stopAll()
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForClears()
        await rig.core.waitForWrites()
        #expect(rig.hasFolder("demo"))
        #expect(rig.hasFolder("notes"))
        #expect(rig.heard.isEmpty)
        expectEqual(rig.clearedLines, 0)
        await rig.stop()
    }

    // Clear data that lands in the same turn as a Remove clears nothing and ends no run, as the
    // forget deletes the data itself. The module stays listed here, so only the forget stops it.
    @Test func clearDataInTheTurnOfARemoveDoesNothing() async throws {
        let rig = try await ClearCore()
        rig.allowed("demo")
        rig.running = ["demo"]
        try await rig.store("demo")
        await rig.switchOff("demo")
        rig.core.desk.answerClear(true, item: try #require(rig.core.desk.current?.id))
        let forget = rig.core.startForget("demo")
        await ended(forget)
        await rig.core.waitForClears()
        #expect(rig.heard.isEmpty)
        expectEqual(rig.clearedLines, 0)
        expectEqual(rig.running, ["demo"])
        #expect(!rig.hasFolder("demo"))
        await rig.stop()
    }
}
