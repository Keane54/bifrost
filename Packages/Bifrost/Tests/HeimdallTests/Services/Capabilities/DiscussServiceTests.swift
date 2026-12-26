import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Discuss's own service over a desk of its own, whose session start only writes down that it was
// asked, and its samples over a log that writes down each line. Each call goes through discuss's
// generated serve with the module as the router hands it over, whose switches a test can turn off
// while the call waits. One test runs a whole core on a test folder, with the fake links
// HeimdallCoreTests uses. Nothing here starts a session.

// The run's switch and the module's discuss switch in Settings.
@MainActor
private final class Switches {
    var isOn = true
    var discuss = true
}

private func ideasEntry() -> ModuleEntry {
    let manifest = ModuleManifest(
        id: "ideas", name: "Ideas", framework: 1,
        panels: [ModulePanel(id: "main", title: "Ideas")],
        permissions: [PermissionRequest(permission: .discuss, reason: "To ask about a finding.")])
    return ModuleEntry(
        manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
}

// The module as the router hands it over: on while the run's switch is, and holding discuss while
// both switches are on, as the core's policy reads the grant.
@MainActor
private func ideas(_ switches: Switches = Switches()) -> CallingModule {
    CallingModule(
        entry: ideasEntry(), isOn: { switches.isOn },
        allows: { switches.isOn && switches.discuss && $0 == .discuss })
}

@MainActor
private func discuss(
    _ title: String, cards: [DiscussCard] = [], with service: any DiscussCalls,
    for module: CallingModule
) async -> Result<WireValue, CallRefusal> {
    await DiscussCall.discuss(title: title, cards: cards).serve(with: service, for: module)
}

// A desk with the service over it. The desk writes down when it opens and closes Heimdall's panel,
// and a press's grant is the test's own.
@MainActor
private final class DeskRig {
    var events: [String] = []
    var granted = true
    private(set) var desk: HeimdallDesk!
    private(set) var service: DiscussService!

    init() {
        desk = HeimdallDesk(
            limits: .standard, clock: ManualClock(), roots: { [] },
            startSession: { [unowned self] _, _ in
                self.events.append("startSession")
                return .success("row-1")
            },
            recordSession: { [unowned self] in self.events.append("recorded \($0)") },
            open: { [unowned self] in self.events.append("open") },
            // Closing Heimdall's panel releases its body, which calls panelClosed straight back.
            close: { [unowned self] in
                self.events.append("close")
                self.desk.panelClosed()
            })
        service = DiscussService(
            desk: desk, folders: { [] }, granted: { [unowned self] _ in self.granted },
            addSession: { [unowned self] in self.events.append("added \($0)") })
    }

    // The request the desk shows, if it shows one.
    var shown: DiscussAsk? {
        guard case .discuss(let ask)? = desk.current?.kind else { return nil }
        return ask
    }

    // Cancels the request that shows, as the user's Cancel does.
    func cancel() throws {
        desk.cancelDiscuss(item: try #require(desk.current?.id))
    }
}

private func card(_ label: String, _ text: String) -> WireValue {
    .object(["label": .string(label), "text": .string(text)])
}

@MainActor
@Suite("Discuss service", .testTimeLimit, .waitsForCleanup)
struct DiscussServiceTests {
    // A DiscussButton's cards are read by discuss.json's generated check, the one the call's
    // parse uses, so a button can only hold and open cards a call could send: each value is taken
    // or refused alike by the call, by DiscussRequest.cards and a press's parse under the caps
    // they're given, and by the block's prop check, which holds to the standard caps.
    @Test func aButtonsCardsUseTheCallsCheck() {
        let values: [WireValue] = [
            .array([]), .array([card("Finding", "Line one\n\tLine two")]),
            .array(Array(repeating: card("L", "T"), count: 2)),
            .array(Array(repeating: card("L", "T"), count: 8)),
            .array(Array(repeating: card("L", "T"), count: 9)),
            .array([.object(["label": .string("L"), "text": .string("T"), "colour": .null])]),
            .array([.object(["label": .string("L")])]), .array([card("One\ttwo", "T")]),
            .array([card("L", "")]), .array([card("", "T")]),
            .array([card(String(repeating: "a", count: 40), "T")]),
            .array([card(String(repeating: "a", count: 41), "T")]),
            .array([card("L", String(repeating: "b", count: 4_000))]),
            .array([card("L", String(repeating: "b", count: 4_001))]),
            .array([card("e\u{301}\u{301}\u{301}\u{301}\u{301}", "T")]),
            .array([card("L", "a\u{200B}b")]), .array([.string("card")]), .null,
            .string("cards"), .object([:]),
        ]
        var lowered = CallLimits.standard
        lowered.discussCards = 1
        var taken = 0
        for limits in [CallLimits.standard, lowered] {
            for value in values {
                let args = WireValue.object(["title": .string("Look"), "cards": value])
                var fromCall: [DiscussCard]?
                if case .success(.discuss(_, let cards)) = DiscussCall.parse(
                    .discuss, args: args, limits: limits)
                {
                    fromCall = cards
                }
                expectEqual(DiscussRequest.cards(value, limits: limits), fromCall, "\(value)")
                let pressed = DiscussRequest.parse(
                    title: .string("Look"), cards: value, limits: limits)
                expectEqual(pressed?.cards, fromCall, "\(value)")
                guard limits == .standard else { continue }
                let prop: Void? = try? PropType.cards.check(
                    value, key: "cards", node: 1, limits: .standard)
                expectEqual((prop != nil), (fromCall != nil), "\(value)")
                if fromCall != nil { taken += 1 }
            }
        }
        expectEqual(taken, 6)
        expectEqual(DiscussRequest.cards(nil, limits: lowered), [])
        #expect(DiscussRequest.parse(title: nil, cards: nil, limits: .standard) == nil)
    }

    // A press reads its title with the call's own check too, so a title the call refuses, empty,
    // over discussTitle, on two lines or not a string, never reaches the desk from a button, and
    // one the call takes does.
    @Test func aPressesTitleUsesTheCallsCheck() {
        let cap = CallLimits.standard.discussTitle
        let titles: [WireValue] = [
            .string("Look"), .string(String(repeating: "a", count: cap)),
            .string(String(repeating: "a", count: cap + 1)), .string(""), .string("One\ntwo"),
            .string("a\u{200B}b"), .null, .number(1),
        ]
        var taken: [String] = []
        for title in titles {
            let args = WireValue.object(["title": title])
            var fromCall: String?
            if case .success(.discuss(let read, _)) = DiscussCall.parse(
                .discuss, args: args, limits: .standard)
            {
                fromCall = read
            }
            let pressed = DiscussRequest.parse(title: title, cards: nil, limits: .standard)
            expectEqual(pressed?.title, fromCall, "\(title)")
            if let fromCall { taken.append(fromCall) }
        }
        expectEqual(taken, ["Look", String(repeating: "a", count: cap)])
    }

    // A Remove takes the module's request off the desk in the same turn it starts, before
    // anything it waits for, as the core drops every desk item of a module it forgets.
    @Test func aRemoveDropsTheRequestAtOnce() async throws {
        let folder = try TemporaryFolder()
        let core = HeimdallCore(
            supportFolder: folder.url.appending(path: "support", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: LinkCalls().links, clock: ManualClock(), log: { _ in })
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        let module = ideasEntry()
        core.lists.list(module)
        let approval = Task { await core.approve(module, kind: .load) }
        #expect(await waitUntil { core.desk.current != nil })
        core.desk.answer(true, item: try #require(core.desk.current?.id))
        #expect(await ended(approval))

        let router = core.router(for: module, isOn: { true })
        let asked = await router.answer(
            name: "discuss.request", args: .object(["title": .string("Look")]))
        expectEqual(asked, .value(.null))
        guard case .discuss? = core.desk.current?.kind else {
            Issue.record("no request on the desk")
            return
        }

        let forgetting = core.startForget("ideas")
        #expect(core.desk.current == nil)
        await ended(forgetting)
        #expect(core.desk.current == nil)
    }

    // Turning discuss off in Settings takes the module's request off the desk, as the core drops
    // that permission's desk items before each service hears, and a press of the module's
    // DiscussButton after it shows nothing, as the service reads the grant again.
    @Test func turningDiscussOffDropsTheRequest() async throws {
        let folder = try TemporaryFolder()
        let core = HeimdallCore(
            supportFolder: folder.url.appending(path: "support", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: LinkCalls().links, clock: ManualClock(), log: { _ in })
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        let module = ideasEntry()
        core.lists.list(module)
        let approval = Task { await core.approve(module, kind: .load) }
        #expect(await waitUntil { core.desk.current != nil })
        core.desk.answer(true, item: try #require(core.desk.current?.id))
        #expect(await ended(approval))

        let router = core.router(for: module, isOn: { true })
        let asked = await router.answer(
            name: "discuss.request", args: .object(["title": .string("Look")]))
        expectEqual(asked, .value(.null))
        guard case .discuss(let ask)? = core.desk.current?.kind else {
            Issue.record("no request on the desk")
            return
        }
        #expect(ask.module == "ideas" && ask.request.title == "Look")

        core.setPermission(.discuss, on: false, module: "ideas")
        #expect(core.desk.current == nil)
        core.discussService.fromButton(DiscussRequest(title: "Again", cards: []), module: module)
        #expect(core.desk.current == nil)
    }

    // A call that waits its turn on the main actor while the user turns discuss off, or while the
    // module goes off, is not-allowed, as it has always been, and nothing reaches the desk.
    @Test func aSwitchTurnedOffWhileTheCallWaitedDoesNothing() async {
        let rig = DeskRig()
        let (revoked, stopped) = (Switches(), Switches())
        let (unallowed, off) = (ideas(revoked), ideas(stopped))
        let service = rig.service!
        let first = Task { await discuss("Look", with: service, for: unallowed) }
        let second = Task { await discuss("Look", with: service, for: off) }
        revoked.discuss = false
        stopped.isOn = false

        await expectEqual(ended(first), .failure(.notAllowed))
        await expectEqual(ended(second), .failure(.notAllowed))
        #expect(rig.desk.current == nil)
        #expect(rig.events.isEmpty)
    }

    // A call puts the module's request on the desk with the module's name and where it came from,
    // and answers null at once. The desk refuses another while it shows, and the module's next
    // call for a while after the user cancels it, but a press of its DiscussButton skips that wait,
    // as only the user's own press gets that far.
    @Test func aPressSkipsTheWaitThatACallHasAfterACancel() async throws {
        let rig = DeskRig()
        let module = ideas()
        let cards = [DiscussCard(label: "Finding", text: "Line one")]
        let asked = await discuss("Look", cards: cards, with: rig.service, for: module)
        expectEqual(asked, .success(.null))
        let ask = try #require(rig.shown)
        #expect(ask.module == "ideas" && ask.moduleName == "Ideas")
        expectEqual(ask.request, DiscussRequest(title: "Look", cards: cards))
        await expectEqual(discuss("Again", with: rig.service, for: module), .failure(.discussOpen))

        try rig.cancel()
        #expect(rig.desk.current == nil)
        await expectEqual(
            discuss("Again", with: rig.service, for: module), .failure(.discussTooSoon))
        rig.service.fromButton(DiscussRequest(title: "Pressed", cards: []), module: module.entry)
        expectEqual(rig.shown?.request.title, "Pressed")
        expectEqual(rig.events, ["open", "close", "open"])
    }

    // A press needs discuss as the record has it now, and does nothing once Bifrost is quitting.
    @Test func aPressNeedsTheGrantAndAWorkingBifrost() {
        let rig = DeskRig()
        let module = ideasEntry()
        rig.granted = false
        rig.service.fromButton(DiscussRequest(title: "Look", cards: []), module: module)
        #expect(rig.desk.current == nil)
        rig.granted = true
        rig.service.stopAll()
        rig.service.fromButton(DiscussRequest(title: "Look", cards: []), module: module)
        #expect(rig.desk.current == nil)
        #expect(rig.events.isEmpty)
    }

    // A request stays on the desk when its module's run ends, as it always has, so a run's end,
    // which comes twice for a Remove of a running module, changes nothing, and nor does the
    // service hearing that discuss went off, as the core drops the request itself.
    @Test func aRunsEndLeavesTheRequest() async throws {
        let rig = DeskRig()
        await expectEqual(discuss("Look", with: rig.service, for: ideas()), .success(.null))
        let shown = try #require(rig.desk.current)
        rig.service.runEnded(module: "ideas")
        rig.service.runEnded(module: "ideas")
        rig.service.revoked(.discuss, module: "ideas")
        expectEqual(rig.desk.current, shown)
        expectEqual(rig.events, ["open"])
    }

    // The desk asks the service for the module folders a session can't start in, and hands it
    // the id of each session Discuss starts to keep.
    @Test func theDeskReadsFoldersAndKeepsSessionsThroughTheService() {
        var kept: [String] = []
        let folder = URL(filePath: "/Users/example/ideas", directoryHint: .isDirectory)
        let rig = DeskRig()
        let service = DiscussService(
            desk: rig.desk, folders: { [folder] }, granted: { _ in true },
            addSession: { kept.append($0) })
        expectEqual(service.moduleFolders(), [folder])
        service.recordSession("abcd1234")
        expectEqual(kept, ["abcd1234"])
    }

    // In sample mode a request only writes its line to the Event log and the module gets null,
    // and one that comes before discussCooldown has passed since the last is discuss-too-soon and
    // writes nothing.
    @Test func aSampleRequestOnlyLogsAndWaitsItsTurn() async {
        let log = Recorder<String>()
        let clock = ManualClock()
        let wait = CallLimits.standard.discussCooldown
        let samples = DiscussSamples(clock: clock, wait: wait, log: { log.record($0) })
        await expectEqual(discuss("Look", with: samples, for: ideas()), .success(.null))
        await expectEqual(discuss("Again", with: samples, for: ideas()), .failure(.discussTooSoon))
        clock.advance(by: wait - .milliseconds(1))
        await expectEqual(discuss("Again", with: samples, for: ideas()), .failure(.discussTooSoon))
        clock.advance(by: .milliseconds(1))
        await expectEqual(discuss("Later", with: samples, for: ideas()), .success(.null))
        expectEqual(
            log.values,
            [
                "Sample data: a Discuss request, Look", "Sample data: a Discuss request, Later",
            ])
    }
}
