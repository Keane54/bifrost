import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Heimdall's desk with a manual clock and a fake for everything it reaches. The fake session
// start only records the spec it's given, reports the launch the test set and hands back the
// test's result, so nothing here starts a session or types into one.

@MainActor
private final class Rig {
    let clock = ManualClock()
    var roots: [URL] = []
    // The short id the fake start reports as launched, or nil for a start that fails before it
    // launches, and what it gives back at its end.
    var launch: String? = "abcd1234"
    var result: Result<String, ActionRefusal> = .success("row-1")
    // When set, a start waits at gate before its launch and at rowGate after it, as the real
    // start runs claude --bg and then waits for the session to show.
    var gate: TestGate?
    var rowGate: TestGate?
    // When set, the folder check waits here before it reads the disk.
    let folderGate: TestGate?
    private(set) var specs: [NewSessionSpec] = []
    // What the desk did, in order: "open", "close" and "recorded <id>", with anything a test adds.
    var events: [String] = []
    private(set) var desk: HeimdallDesk!

    init(holdFolderCheck: Bool = false) {
        let folderGate = holdFolderCheck ? TestGate() : nil
        self.folderGate = folderGate
        desk = HeimdallDesk(
            limits: .standard, clock: clock, roots: { [unowned self] in self.roots },
            startSession: { [unowned self] spec, launched in
                self.specs.append(spec)
                await self.gate?.pass()
                if let launch = self.launch { launched(launch) }
                await self.rowGate?.pass()
                return self.result
            },
            recordSession: { [unowned self] in self.events.append("recorded \($0)") },
            open: { [unowned self] in self.events.append("open") },
            // Closing Heimdall's panel releases its body, which calls panelClosed straight back.
            close: { [unowned self] in
                self.events.append("close")
                self.desk.panelClosed()
            },
            refusesFolder: { folder, roots in
                await folderGate?.pass()
                return await DiscussFolders.refuses(folder, roots: roots)
            })
    }

    var shows: DeskItem.Kind? { desk.current?.kind }

    // Asks in a task of its own, as a load does, and comes back once the approval is on the desk.
    func ask(_ request: ApprovalRequest) async -> Task<Bool, Never> {
        let desk = desk!
        let held = desk.held
        let task = Task { await desk.ask(request) }
        await waitUntil { desk.held == held + 1 }
        return task
    }

    // Puts a channel picker up in a task of its own, as the core does, and comes back once it's
    // on the desk.
    func pick(_ pick: ChannelPick) async -> Task<PickedChannels?, Never> {
        let desk = desk!
        let held = desk.held
        let task = Task { await desk.pick(pick) }
        await waitUntil { desk.held == held + 1 }
        return task
    }

    // Clicks Allow or Don't allow on the approval that shows.
    func answer(_ allow: Bool) {
        if let id = desk.current?.id { desk.answer(allow, item: id) }
    }

    // Saves, or with nil cancels, the picker that shows.
    func save(_ channels: [String]?) {
        guard let id = desk.current?.id else { return }
        desk.answerPick(channels.map { PickedChannels($0) }, item: id)
    }

    // Clicks Cancel on the request that shows.
    func cancel() {
        if let id = desk.current?.id { desk.cancelDiscuss(item: id) }
    }

    // Presses Start session on the request that shows.
    func start(in folder: URL, prompt: String = "Look at this") async -> DiscussStart {
        await desk.startDiscuss(prompt: prompt, folder: folder, item: desk.current?.id ?? 0)
    }

    // The same press in a task of its own, for a test that holds the start.
    func startInTask(in folder: URL) -> Task<DiscussStart, Never> {
        let desk = desk!
        let item = desk.current?.id ?? 0
        return Task { await desk.startDiscuss(prompt: "Look at this", folder: folder, item: item) }
    }
}

private func approval(
    _ module: String, new: Set<ModulePermission> = [.notify],
    kind: ApprovalRequest.Kind = .load
) -> ApprovalRequest {
    ApprovalRequest(
        module: module, name: module.capitalized, source: "/Users/test/\(module)", tier: .standard,
        permissions: [PermissionRequest(permission: .notify, reason: "To say when it's done.")],
        new: new, kind: kind)
}

private func channels(_ module: String) -> ChannelPick {
    ChannelPick(
        module: module, moduleName: module.capitalized, source: "/Users/test/\(module)",
        ownApp: false)
}

private func linkAsk(_ module: String = "finder") throws -> LinkAsk {
    LinkAsk(
        module: module, moduleName: module.capitalized, source: "/Users/test/\(module)",
        url: try #require(LinkRule.web("https://example.com/a")))
}

private func discussAsk(
    _ module: String = "finder", title: String = "Tidy the finder", cards: WireValue? = nil
) throws -> DiscussAsk {
    let request = DiscussRequest.parse(title: .string(title), cards: cards, limits: .standard)
    return DiscussAsk(
        module: module, moduleName: "Finder", source: "/Users/test/\(module)",
        request: try #require(request))
}

// The refusal, or nil when the request went on the desk.
private func refusal(_ result: Result<Void, CallRefusal>) -> CallRefusal? {
    guard case .failure(let refusal) = result else { return nil }
    return refusal
}

private func makeFolder(_ path: String) throws -> URL {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return URL(filePath: path, directoryHint: .isDirectory)
}

@MainActor
@Suite("Heimdall's desk", .testTimeLimit)
struct HeimdallDeskTests {
    @Test func approvalsQueueAndShowOneAtATime() async throws {
        let rig = Rig()
        let alpha = await rig.ask(approval("alpha"))
        let beta = await rig.ask(approval("beta"))
        expectEqual(rig.shows, .approval(approval("alpha")))
        rig.answer(true)
        #expect(await ended(alpha))
        expectEqual(rig.shows, .approval(approval("beta")))
        rig.answer(false)
        await expectEqual(ended(beta), false)
        #expect(rig.desk.current == nil)
        // One that comes while a Discuss request shows waits behind it.
        let ask = try discussAsk()
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        let gamma = await rig.ask(approval("gamma"))
        expectEqual(rig.shows, .discuss(ask))
        rig.cancel()
        expectEqual(rig.shows, .approval(approval("gamma")))
        rig.answer(true)
        #expect(await ended(gamma))
    }

    @Test func allowAndDontAllowAnswerTheAsker() async {
        let rig = Rig()
        let alpha = await rig.ask(approval("alpha"))
        rig.answer(true)
        // The close sent panelClosed straight back, which found nothing left to say No to.
        #expect(await ended(alpha))
        expectEqual(rig.events, ["open", "close"])
        let beta = await rig.ask(approval("beta"))
        rig.answer(false)
        await expectEqual(ended(beta), false)
        // A cancel of the asker says No and takes its approval off the desk.
        let gamma = await rig.ask(approval("gamma"))
        gamma.cancel()
        await expectEqual(ended(gamma), false)
        await waitUntil { rig.desk.current == nil }
        expectEqual(rig.desk.held, 0)
    }

    @Test func anApprovalWithNothingToAskNeverShows() async {
        let rig = Rig()
        let nothing = ApprovalRequest(
            module: "plain", name: "Plain", source: "/Users/test/plain", tier: .standard,
            permissions: [], new: [], kind: .load)
        #expect(await rig.desk.ask(nothing))
        #expect(await rig.desk.ask(approval("alpha", new: [], kind: .reload)))
        #expect(await rig.desk.ask(approval("alpha", new: [], kind: .switchedOn)))
        #expect(rig.desk.current == nil)
        #expect(rig.events.isEmpty)
    }

    @Test func aClickOnAnItemThatsGoneDoesNothing() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let work = try makeFolder(temp.appending("work"))
        let rig = Rig()
        // Two approvals that look the same: a second click on the first leaves the second alone.
        let first = await rig.ask(approval("alpha"))
        let second = await rig.ask(approval("alpha"))
        let shown = try #require(rig.desk.current?.id)
        rig.desk.answer(true, item: shown)
        rig.desk.answer(true, item: shown)
        #expect(await ended(first))
        expectEqual(rig.shows, .approval(approval("alpha")))
        #expect(rig.desk.current?.id != shown)
        rig.answer(false)
        await expectEqual(ended(second), false)
        // A Start or a Cancel on a request that's gone leaves the next one alone.
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        let gone = try #require(rig.desk.current?.id)
        rig.desk.drop(module: "finder")
        let next = try discussAsk("notes")
        #expect(refusal(rig.desk.discuss(next)) == nil)
        let late = await rig.desk.startDiscuss(prompt: "Look at this", folder: work, item: gone)
        expectEqual(late, .nothingOpen)
        rig.desk.cancelDiscuss(item: gone)
        expectEqual(rig.shows, .discuss(next))
        #expect(rig.specs.isEmpty)
    }

    @Test func aDiscussAskWhileAnythingShowsIsRefused() async throws {
        let rig = Rig()
        let alpha = await rig.ask(approval("alpha"))
        let beta = await rig.ask(approval("beta"))
        expectEqual(refusal(rig.desk.discuss(try discussAsk())), .discussOpen)
        rig.answer(true)
        expectEqual(refusal(rig.desk.discuss(try discussAsk())), .discussOpen)
        rig.answer(true)
        _ = await ended(alpha)
        _ = await ended(beta)
        let ask = try discussAsk()
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        expectEqual(refusal(rig.desk.discuss(try discussAsk("notes"))), .discussOpen)
        expectEqual(refusal(rig.desk.discuss(try discussAsk(title: "Again"))), .discussOpen)
        expectEqual(rig.shows, .discuss(ask))
    }

    @Test func aDiscussAskSoonAfterACancelIsRefused() throws {
        let rig = Rig()
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        rig.cancel()
        rig.clock.advance(by: .seconds(4))
        expectEqual(refusal(rig.desk.discuss(try discussAsk())), .discussTooSoon)
        // Only the module that was cancelled waits.
        #expect(refusal(rig.desk.discuss(try discussAsk("notes"))) == nil)
        rig.cancel()
        rig.clock.advance(by: .seconds(1))
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        expectEqual(refusal(rig.desk.discuss(try discussAsk("notes"))), .discussOpen)
    }

    // M5: each cancel in a row doubles the module's wait, 5 s, 10 s, 20 s and so on up to five
    // minutes, and a session started from its request takes it back to 5 s.
    @Test func eachCancelInARowDoublesTheWait() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        let work = try makeFolder(temp.appending("work"))
        // Asks, cancels at once, then checks the module waits exactly this long.
        func cancelAndWait(_ seconds: Int) throws {
            #expect(refusal(rig.desk.discuss(try discussAsk())) == nil, "before \(seconds) s")
            rig.cancel()
            rig.clock.advance(by: .seconds(seconds) - .milliseconds(1))
            expectEqual(
                refusal(rig.desk.discuss(try discussAsk())), .discussTooSoon, "\(seconds) s")
            rig.clock.advance(by: .milliseconds(1))
        }
        for seconds in [5, 10, 20, 40, 80, 160, 300, 300] { try cancelAndWait(seconds) }
        // Another module still waits only 5 s.
        #expect(refusal(rig.desk.discuss(try discussAsk("notes"))) == nil)
        rig.cancel()
        rig.clock.advance(by: .seconds(5))

        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        await expectEqual(rig.start(in: work), .started("row-1"))
        try cancelAndWait(5)
        try cancelAndWait(10)
        // Closing the panel counts as a cancel too.
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        rig.desk.panelClosed()
        rig.clock.advance(by: .seconds(19))
        expectEqual(refusal(rig.desk.discuss(try discussAsk())), .discussTooSoon)
    }

    // R23: as Developer mode goes off, clear cancels every Load's approval, whatever it names, as
    // a Load's id isn't listed until it's allowed, and the Reload and switch approvals and the
    // Discuss request of the dev modules named, with no wait after. An install's and an update's
    // approval stay, and so does everything of a module it doesn't name, such as an installed
    // one.
    @Test func clearAnswersOnlyTheNamedModules() async throws {
        let rig = Rig()
        let load = await rig.ask(approval("plans", kind: .load))
        let reload = await rig.ask(approval("notes", kind: .reload))
        let switched = await rig.ask(approval("finder", kind: .switchedOn))
        let install = await rig.ask(approval("notes", kind: .install))
        let update = await rig.ask(approval("finder", kind: .update))
        let kept = await rig.ask(approval("demo", kind: .reload))
        let keptSwitch = await rig.ask(approval("demo", kind: .switchedOn))
        rig.desk.clear(modules: ["finder", "notes"])
        await expectEqual(ended(load), false)
        await expectEqual(ended(reload), false)
        await expectEqual(ended(switched), false)
        guard case .approval(let shown)? = rig.shows else {
            Issue.record("The desk shows \(String(describing: rig.shows))")
            return
        }
        #expect(shown.kind == .install && shown.module == "notes")
        expectEqual(rig.desk.held, 4)
        for task in [install, update, kept, keptSwitch] {
            rig.answer(true)
            #expect(await ended(task))
        }
        #expect(rig.desk.current == nil)
        expectEqual(rig.events, Array(repeating: "open", count: 7) + ["close"])

        #expect(refusal(rig.desk.discuss(try discussAsk("demo"))) == nil)
        rig.desk.clear(modules: ["finder"])
        expectEqual(rig.shows, .discuss(try discussAsk("demo")))
        rig.cancel()
        #expect(refusal(rig.desk.discuss(try discussAsk("finder"))) == nil)
        rig.desk.clear(modules: ["finder"])
        #expect(rig.desk.current == nil)
        #expect(refusal(rig.desk.discuss(try discussAsk("finder"))) == nil)
    }

    // R5: an approval's outcome tells the user's answer apart from Bifrost's. Allow and Don't
    // allow are the user's, and so is closing Heimdall's panel, while clear, as Developer mode
    // goes off, and the refuseChanges of a forget cancel it.
    @Test func anApprovalBifrostTakesAwayIsCancelled() async throws {
        let rig = Rig()
        let desk = try #require(rig.desk)
        func asked(_ request: ApprovalRequest) async -> Task<ApprovalOutcome, Never> {
            let held = desk.held
            let task = Task { await desk.outcome(of: request) }
            await waitUntil { desk.held == held + 1 }
            return task
        }
        let allowed = await asked(approval("finder"))
        rig.answer(true)
        await expectEqual(ended(allowed), .allowed(PermissionChoice()))
        let denied = await asked(approval("finder"))
        rig.answer(false)
        await expectEqual(ended(denied), .denied)
        let closed = await asked(approval("finder"))
        desk.panelClosed()
        await expectEqual(ended(closed), .denied)
        let forgotten = await asked(approval("notes", kind: .reload))
        desk.refuseChanges(of: "notes")
        await expectEqual(ended(forgotten), .cancelled)
        let cleared = await asked(approval("notes", kind: .reload))
        desk.clear(modules: ["notes"])
        await expectEqual(ended(cleared), .cancelled)
    }

    @Test func theSessionGetsOnlyTheUsersPrompt() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        rig.roots = [try makeFolder(temp.appending("Modules"))]
        let work = try makeFolder(temp.appending("work"))
        let cards = WireValue.array([
            .object(["label": .string("Notes"), "text": .string("Card text from the module")])
        ])
        #expect(refusal(rig.desk.discuss(try discussAsk(cards: cards))) == nil)
        await expectEqual(rig.start(in: work), .started("row-1"))
        expectEqual(rig.specs.count, 1)
        let spec = try #require(rig.specs.first)
        expectEqual(spec.prompt, "Look at this")
        expectEqual(spec.name, "Finder: Look at this")
        for text in ["Tidy the finder", "Notes", "Card text"] {
            #expect(!spec.prompt.contains(text))
            #expect(!spec.name.contains(text))
        }
        expectEqual(spec.model, .standard)
        #expect(spec.permissionMode == nil)
        #expect(!spec.worktree)
        expectEqual(spec.cwd, temp.appending("work"))
    }

    @Test func aPromptIsCleanedAndABlankOneStartsNothing() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        let work = try makeFolder(temp.appending("work"))
        let ask = try discussAsk()
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        await expectEqual(rig.start(in: work, prompt: " \u{200B}\u{2060}\n "), .noPrompt)
        #expect(rig.specs.isEmpty)
        expectEqual(rig.shows, .discuss(ask))
        let started = await rig.start(in: work, prompt: "Look\u{202E} at\u{200B} this\u{E0041}")
        expectEqual(started, .started("row-1"))
        let spec = try #require(rig.specs.first)
        expectEqual(spec.prompt, "Look at this")
        expectEqual(spec.name, "Finder: Look at this")
    }

    @Test func aRefusedFolderStartsNothing() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        rig.roots = [try makeFolder(temp.appending("Modules"))]
        let data = try makeFolder(temp.appending("Modules/data/finder"))
        let work = try makeFolder(temp.appending("work"))
        let ask = try discussAsk()
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        await expectEqual(rig.start(in: data), .folderRefused)
        // So does a prompt the session check refuses.
        await expectEqual(rig.start(in: work, prompt: "-rf"), .refused(.promptFlag))
        #expect(rig.specs.isEmpty)
        // The request stays open, so the user can pick another folder.
        expectEqual(rig.shows, .discuss(ask))
        expectEqual(rig.events, ["open"])
    }

    // The session check trims white space off the folder's path, so a path that ends "Modules "
    // with no "/" after it starts a session in "Modules". The folder check reads the trimmed
    // folder, which is the root.
    @Test func theFolderCheckReadsTheFolderTheSessionGets() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        rig.roots = [try makeFolder(temp.appending("Modules"))]
        _ = try makeFolder(temp.appending("Modules "))
        let spaced = URL(filePath: temp.appending("Modules "), directoryHint: .notDirectory)
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        await expectEqual(rig.start(in: spaced), .folderRefused)
        #expect(rig.specs.isEmpty)
    }

    @Test func aCancelDuringTheFolderCheckStartsNothing() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig(holdFolderCheck: true)
        let gate = try #require(rig.folderGate)
        defer { gate.openAll() }
        let work = try makeFolder(temp.appending("work"))
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        let start = rig.startInTask(in: work)
        await gate.waitUntilHolding()
        rig.cancel()
        gate.open()
        await expectEqual(ended(start), .nothingOpen)
        #expect(rig.specs.isEmpty)
        expectEqual(rig.events, ["open", "close"])
    }

    @Test func aStartThatFailsBeforeItLaunchesKeepsTheRequestOpen() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        rig.launch = nil
        rig.result = .failure(.claudeNotFound)
        let work = try makeFolder(temp.appending("work"))
        let ask = try discussAsk()
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        await expectEqual(rig.start(in: work), .refused(.claudeNotFound))
        expectEqual(rig.shows, .discuss(ask))
        expectEqual(rig.events, ["open"])
    }

    // A start can launch the session and still fail, when its row doesn't show in time. The
    // session may come up later, so it's recorded, and the request closes rather than inviting
    // a second start.
    @Test func aStartThatFailsAfterItLaunchesIsRecordedAndCloses() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        let shortID: ShortID = "abcd1234"
        rig.result = .failure(.notStarted(shortId: shortID))
        let work = try makeFolder(temp.appending("work"))
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        await expectEqual(rig.start(in: work), .refused(.notStarted(shortId: shortID)))
        expectEqual(rig.events, ["open", "recorded abcd1234", "close"])
        #expect(rig.desk.current == nil)
    }

    // startGaveNoId comes after claude --bg ended well, so a session may be up even though no
    // launch was reported, and the request closes rather than inviting a second start.
    @Test func aStartThatGaveNoIDCloses() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        rig.launch = nil
        rig.result = .failure(.startGaveNoId)
        let work = try makeFolder(temp.appending("work"))
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        await expectEqual(rig.start(in: work), .refused(.startGaveNoId))
        expectEqual(rig.events, ["open", "close"])
        #expect(rig.desk.current == nil)
    }

    @Test func aSessionIsRecordedTheMomentItLaunches() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rowGate = TestGate()
        defer { rowGate.openAll() }
        let rig = Rig()
        rig.rowGate = rowGate
        let work = try makeFolder(temp.appending("work"))
        let ask = try discussAsk()
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        let start = rig.startInTask(in: work)
        await rowGate.waitUntilHolding()
        expectEqual(rig.events, ["open", "recorded abcd1234"])
        expectEqual(rig.shows, .discuss(ask))
        rowGate.open()
        await expectEqual(ended(start), .started("row-1"))
        expectEqual(rig.events, ["open", "recorded abcd1234", "close"])
    }

    @Test func aStartedSessionIsRecordedAndThePanelCloses() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let rig = Rig()
        let work = try makeFolder(temp.appending("work"))
        await expectEqual(rig.start(in: work), .nothingOpen)
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        await expectEqual(rig.start(in: work), .started("row-1"))
        expectEqual(rig.events, ["open", "recorded abcd1234", "close"])
        #expect(rig.desk.current == nil)
        // The panelClosed that came back found nothing, so it wasn't a cancel and the module can
        // ask again at once.
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        expectEqual(rig.specs.count, 1)
    }

    @Test func aWaitForTheStartEndsOnlyOnceItsRecorded() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        let rig = Rig()
        rig.gate = gate
        let work = try makeFolder(temp.appending("work"))
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        let desk = rig.desk!
        let start = rig.startInTask(in: work)
        await gate.waitUntilHolding()
        let wait = Task {
            await desk.waitForStart()
            rig.events.append("waited")
        }
        await Task.yield()
        expectEqual(rig.events, ["open"])
        gate.open()
        await ended(wait)
        await expectEqual(ended(start), .started("row-1"))
        expectEqual(rig.events, ["open", "recorded abcd1234", "close", "waited"])
        // With nothing under way, the wait ends at once.
        await desk.waitForStart()
    }

    @Test func aCancelDuringAStartStillRecordsTheSession() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        let rig = Rig()
        rig.gate = gate
        let work = try makeFolder(temp.appending("work"))
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        let start = rig.startInTask(in: work)
        await gate.waitUntilHolding()
        rig.cancel()
        #expect(rig.desk.current == nil)
        // Nothing new comes in while the start is still under way.
        expectEqual(refusal(rig.desk.discuss(try discussAsk("notes"))), .discussOpen)
        gate.open()
        await expectEqual(ended(start), .started("row-1"))
        expectEqual(rig.events, ["open", "close", "recorded abcd1234"])
    }

    @Test func closingThePanelAnswersNoOrCancels() async throws {
        let rig = Rig()
        let alpha = await rig.ask(approval("alpha"))
        let beta = await rig.ask(approval("beta"))
        rig.desk.panelClosed()
        await expectEqual(ended(alpha), false)
        await expectEqual(ended(beta), false)
        #expect(rig.desk.current == nil)
        // The panel had already gone, so close isn't called.
        expectEqual(rig.events, ["open", "open"])
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        rig.desk.panelClosed()
        #expect(rig.desk.current == nil)
        expectEqual(refusal(rig.desk.discuss(try discussAsk())), .discussTooSoon)
    }

    @Test func droppingAModuleClearsItsDiscussAsk() async throws {
        let rig = Rig()
        let ask = try discussAsk()
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        // The user's Load brings the panel to the front again.
        let alpha = await rig.ask(approval("finder"))
        rig.desk.drop(module: "notes")
        expectEqual(rig.shows, .discuss(ask))
        // The module's approval is a question for the user, so it stays.
        rig.desk.drop(module: "finder")
        expectEqual(rig.shows, .approval(approval("finder")))
        rig.answer(true)
        #expect(await ended(alpha))
        expectEqual(rig.events, ["open", "open", "close"])
        // A drop isn't the user's cancel, so the module can ask again at once.
        #expect(refusal(rig.desk.discuss(ask)) == nil)
        rig.desk.drop(module: "finder")
        #expect(rig.desk.current == nil)
        expectEqual(rig.events, ["open", "open", "close", "open", "close"])
    }

    // A module Bifrost forgets gets No to its Reload, update and switch approvals, showing or
    // queued, while a Load's or an install's approval and other modules' stay, as the Load or
    // install checks the list again once it's answered (R19).
    @Test func refusingAModulesChangesAnswersNo() async throws {
        let rig = Rig()
        let reload = await rig.ask(approval("finder", kind: .reload))
        let load = await rig.ask(approval("finder", kind: .load))
        let other = await rig.ask(approval("notes", kind: .reload))
        let switched = await rig.ask(approval("finder", kind: .switchedOn))
        let install = await rig.ask(approval("finder", new: [], kind: .install))
        let update = await rig.ask(approval("finder", new: [], kind: .update))
        rig.desk.refuseChanges(of: "finder")
        await expectEqual(ended(reload), false)
        await expectEqual(ended(switched), false)
        await expectEqual(ended(update), false)
        expectEqual(rig.shows, .approval(approval("finder", kind: .load)))
        expectEqual(rig.desk.held, 3)
        rig.answer(true)
        #expect(await ended(load))
        rig.answer(true)
        #expect(await ended(other))
        expectEqual(rig.shows, .approval(approval("finder", new: [], kind: .install)))
        rig.answer(true)
        #expect(await ended(install))
    }

    @Test func thePanelOpensWithAnItem() async throws {
        let rig = Rig()
        #expect(rig.events.isEmpty)
        let alpha = await rig.ask(approval("alpha"))
        expectEqual(rig.events, ["open"])
        let beta = await rig.ask(approval("beta", kind: .newPermissions))
        rig.answer(true)
        expectEqual(rig.events, ["open"])
        rig.answer(true)
        expectEqual(rig.events, ["open", "close"])
        _ = await ended(alpha)
        _ = await ended(beta)
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
        expectEqual(rig.events, ["open", "close", "open"])
    }

    // The panel can sit in the side bar or under another one, so the user's press of anything that
    // asks, or that a busy desk refuses, brings it to the front, while what a module, a start or a
    // dev module's new build asks by itself never does.
    @Test func aPressBringsABusyDeskToTheFront() async throws {
        let rig = Rig()
        let first = await rig.ask(approval("alpha", kind: .askAgain))
        expectEqual(rig.events, ["open"])
        expectEqual(refusal(rig.desk.discuss(try discussAsk())), .discussOpen)
        let quiet = await rig.ask(approval("beta", kind: .newPermissions))
        let desk = rig.desk!
        let watched = Task {
            await desk.outcome(of: approval("notes", kind: .reload), pressed: false)
        }
        await waitUntil { desk.held == 3 }
        expectEqual(rig.events, ["open"])

        expectEqual(refusal(rig.desk.discuss(try discussAsk(), pressed: true)), .discussOpen)
        expectEqual(rig.events.count, 2)
        #expect(!rig.desk.confirmLink(try linkAsk()) { _ in })
        expectEqual(rig.events.count, 3)
        #expect(!rig.desk.refuseLink(moduleName: "Finder"))
        expectEqual(rig.events.count, 4)
        let switched = await rig.ask(approval("finder", kind: .switchedOn))
        expectEqual(rig.events.count, 5)
        let picker = await rig.pick(channels("finder"))
        expectEqual(rig.events, Array(repeating: "open", count: 6))
        rig.desk.panelClosed()
        for ask in [first, quiet, switched] { await expectEqual(ended(ask), false) }
        _ = await ended(watched)
        _ = await ended(picker)
    }

    // A channel picker queues behind the approval that shows, as approvals do, and keeps a
    // Discuss request out while it waits. Save gives its asker the channels and Cancel nil, an
    // approval's answer never lands on it, and a click for a picker that's gone does nothing.
    @Test func aPickerQueuesAndAnswersItsAsker() async throws {
        let rig = Rig()
        let alpha = await rig.ask(approval("alpha"))
        let finder = await rig.pick(channels("finder"))
        expectEqual(rig.desk.held, 2)
        expectEqual(refusal(rig.desk.discuss(try discussAsk("notes"))), .discussOpen)
        rig.answer(true)
        #expect(await ended(alpha))
        expectEqual(rig.shows, .channels(channels("finder")))
        let item = try #require(rig.desk.current?.id)
        rig.answer(true)
        rig.desk.savePick(["C0TEST0002"], item: item + 1)
        expectEqual(rig.desk.current?.id, item)
        rig.save(["C0TEST0002"])
        await expectEqual(ended(finder), PickedChannels(["C0TEST0002"]))
        rig.desk.savePick([], item: item)
        #expect(rig.desk.current == nil)

        let cancelled = await rig.pick(channels("finder"))
        rig.save(nil)
        #expect(await ended(cancelled) == nil)
        expectEqual(rig.events, ["open", "open", "close", "open", "close"])
    }

    // A picker goes with its module or the panel, and its asker gets nil each time: a drop for
    // its own module (all of the module's items, or only its pickers, but not only its Discuss
    // request), clear for a dev module as Developer mode goes off, closing the panel, and a
    // cancel of the task that asked. Another module's picker stays.
    @Test func aPickerGoesWithItsModuleOrThePanel() async throws {
        let rig = Rig()
        let finder = await rig.pick(channels("finder"))
        rig.desk.drop(module: "notes")
        rig.desk.drop(module: "finder", only: .discuss)
        expectEqual(rig.shows, .channels(channels("finder")))
        rig.desk.drop(module: "finder", only: .channels)
        #expect(await ended(finder) == nil)

        let dropped = await rig.pick(channels("finder"))
        rig.desk.drop(module: "finder")
        #expect(await ended(dropped) == nil)

        let cleared = await rig.pick(channels("finder"))
        let kept = await rig.pick(channels("notes"))
        rig.desk.clear(modules: ["finder"])
        #expect(await ended(cleared) == nil)
        expectEqual(rig.shows, .channels(channels("notes")))
        rig.desk.panelClosed()
        #expect(await ended(kept) == nil)
        #expect(rig.desk.current == nil)

        let asking = await rig.pick(channels("finder"))
        asking.cancel()
        #expect(await ended(asking) == nil)
        #expect(await waitUntil { rig.desk.current == nil })
        // Neither is the user's cancel, so a Discuss request can come straight after.
        #expect(refusal(rig.desk.discuss(try discussAsk())) == nil)
    }

    // A link confirm only comes up on a free desk, as a Discuss request does, and Open link
    // hands the ask to its opener while Cancel opens nothing. It goes with its module, with
    // open-links (R11), with Developer mode for a dev module, and with the panel, and none of
    // those opens it. A refused link's notice only comes up on a free desk too, and goes with
    // OK or the panel.
    @Test func aLinkConfirmGoesLikeTheOtherAsks() async throws {
        let rig = Rig()
        let opened = Recorder<LinkAsk>()
        let opener: @MainActor (LinkAsk) -> Void = { opened.record($0) }
        let ask = try linkAsk()
        #expect(rig.desk.confirmLink(ask, open: opener))
        expectEqual(rig.shows, .link(ask))
        #expect(!rig.desk.confirmLink(try linkAsk("notes"), open: opener))
        #expect(!rig.desk.refuseLink(moduleName: "Notes"))
        expectEqual(refusal(rig.desk.discuss(try discussAsk())), .discussOpen)
        let waiting = await rig.ask(approval("notes"))
        expectEqual(rig.desk.held, 2)
        rig.desk.answerLink(false, item: try #require(rig.desk.current?.id))
        #expect(opened.values.isEmpty)
        rig.answer(false)
        await expectEqual(ended(waiting), false)

        #expect(rig.desk.confirmLink(ask, open: opener))
        let item = try #require(rig.desk.current?.id)
        rig.desk.answer(true, item: item)
        rig.desk.savePick(["C0123ABCD"], item: item)
        expectEqual(rig.shows, .link(ask))
        rig.desk.answerLink(true, item: item)
        rig.desk.answerLink(true, item: item)
        expectEqual(opened.values, [ask])
        #expect(rig.desk.current == nil)

        for drop in [
            { rig.desk.drop(module: "finder", only: .link) }, { rig.desk.drop(module: "finder") },
            { rig.desk.clear(modules: ["finder"]) }, { rig.desk.panelClosed() },
        ] as [@MainActor () -> Void] {
            #expect(rig.desk.confirmLink(ask, open: opener))
            rig.desk.drop(module: "notes")
            rig.desk.drop(module: "finder", only: .discuss)
            rig.desk.clear(modules: ["notes"])
            expectEqual(rig.shows, .link(ask))
            let gone = try #require(rig.desk.current?.id)
            drop()
            #expect(rig.desk.current == nil)
            rig.desk.answerLink(true, item: gone)
        }
        expectEqual(opened.values, [ask])

        #expect(rig.desk.refuseLink(moduleName: "Finder"))
        expectEqual(rig.shows, .linkRefused(moduleName: "Finder"))
        rig.desk.drop(module: "finder")
        rig.desk.clear(modules: ["finder"])
        expectEqual(rig.shows, .linkRefused(moduleName: "Finder"))
        rig.desk.answerLink(false, item: try #require(rig.desk.current?.id))
        #expect(rig.desk.current == nil)
        #expect(rig.desk.refuseLink(moduleName: "Finder"))
        rig.desk.panelClosed()
        #expect(rig.desk.current == nil)
        expectEqual(opened.values, [ask])
    }
}
