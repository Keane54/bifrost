import BifrostFoundation
import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The panels and focus signals the hub sends, on real runtimes and the fake host. Lines leave a
// runtime in the order they're offered, so a test that needs to know nothing more came sends a
// refresh after it as a barrier: once that arrives, anything offered before it has too.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let sidePanel = PanelID.module(id: "ideas", panel: "side")
private let twoPanels = [("main", "Ideas"), ("side", "Side")]
private let refreshLine = #"{"name":"refresh","type":"signal","value":null}"#

private func panelsLine(_ ids: [String]) -> String {
    let list = ids.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"name":"panels","type":"signal","value":[\#(list)]}"#
}

private func focusLine(_ panel: String) -> String {
    #"{"name":"focus","type":"signal","value":"\#(panel)"}"#
}

// Sends what the notes module's host reads after its code line to notes.jsonl, so a test can tell
// its lines from the ideas module's, which stay in received.jsonl.
private let splitNotes = #"""
    if (index($line, 'notes()') >= 0) {
        open($received, '>>', "$folder/notes.jsonl") or die "notes: $!";
        select((select($received), $| = 1)[0]);
    }
    """#

private let notesPanel = PanelID.module(id: "notes", panel: "main")
private let general = SlackFixtures.channel
private let random = SlackFixtures.otherChannel

private func updateLine(_ channels: [String]) -> String {
    let list = channels.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"name":"update","type":"signal","value":{"slack":[\#(list)]}}"#
}

// The update for a change of connection, which says so.
private func connectionLine(_ channels: [String]) -> String {
    let list = channels.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"name":"update","type":"signal","value":{"connection":true,"slack":[\#(list)]}}"#
}

// The update for a change of the module's channels or slack-read, which says the user chose.
private func chosenLine(_ channels: [String]) -> String {
    let list = channels.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"name":"update","type":"signal","value":{"chosen":true,"slack":[\#(list)]}}"#
}

// A module's call line, as the host sends it, and the result lines its answer and a refusal
// reach the host in.
private func callLine(_ id: Int, _ name: String, _ args: String) -> String {
    #"{"args":\#(args),"id":\#(id),"name":"\#(name)","type":"call"}"#
}

private func resultLine(_ id: Int, _ value: String) -> String {
    #"{"id":\#(id),"type":"result","value":\#(value)}"#
}

private func refusedLine(_ id: Int, _ refusal: CallRefusal) -> String {
    #"{"error":{"code":"\#(refusal.code)","message":"\#(refusal.message)"},"#
        + #""id":\#(id),"type":"result"}"#
}

extension HubRig {
    // The update lines in the file, in the order they came.
    fileprivate func updates(_ file: String = "received.jsonl") -> [String] {
        lines(file).filter { $0.hasPrefix(#"{"name":"update""#) }
    }

    // True once the host has had the answer to its call, a value or a refusal.
    fileprivate func answered(_ id: Int) -> Bool {
        lines().contains { $0.contains(#""id":\#(id),"type":"result""#) }
    }

    // Takes off the desk the picker that an Allow of slack-read put up, and waits for its task,
    // so the next Load's approval can show and Choose channels… would start afresh.
    fileprivate func cancelPicker(_ id: String) async throws {
        let core = try core
        guard case .channels? = core.desk.current?.kind, let item = core.desk.current?.id else {
            return
        }
        let picking = core.chooseChannels(for: id)
        core.desk.answerPick(nil, item: item)
        await ended(picking)
    }

    // Loads a module that asks for slack-read from a folder of the name, pressing Allow and
    // cancelling the picker that follows.
    fileprivate func loadReading(_ name: String, id: String, code: String) async throws {
        let folder = try moduleFolder(name, id: id, asks: [.slackRead], code: code)
        #expect(try await loadAllowing(folder) == nil)
        try await cancelPicker(id)
    }

    // Every whole line in the file of the test's folder: received.jsonl holds what the ideas
    // module's host read, and notes.jsonl what the notes module's did (splitNotes).
    fileprivate func lines(_ file: String = "received.jsonl") -> [String] {
        guard let data = FileManager.default.contents(atPath: folder.appending(file)) else {
            return []
        }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        lines.removeLast()
        return lines
    }

    // The panels and focus lines in the file, in the order they came.
    fileprivate func signals(_ file: String = "received.jsonl") -> [String] {
        lines(file).filter {
            $0.hasPrefix(#"{"name":"panels""#) || $0.hasPrefix(#"{"name":"focus""#)
        }
    }

    // Sends the module a refresh and waits for it to reach the file.
    fileprivate func barrier(_ id: String = "ideas", file: String = "received.jsonl") async
        -> Bool
    {
        let before = lines(file).filter { $0 == refreshLine }.count
        hub.refresh(id)
        return await waitUntil { lines(file).filter { $0 == refreshLine }.count == before + 1 }
    }
}

@MainActor
@Suite("Module hub, signals", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubSignalTests {
    init() throws { try TestSandbox.require() }

    // The list is in the manifest's order, whatever order the panels opened in.
    @Test func aSecondPanelSendsTheNewList() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["side"])) })
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        expectEqual(rig.signals(), [panelsLine(["side"]), panelsLine(["main", "side"])])
    }

    // Both panels open in one turn, so the start sends the two of them once.
    @Test func closingOneSendsTheSmallerList() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelClosed(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["side"])) })
        expectEqual(rig.signals(), [panelsLine(["main", "side"]), panelsLine(["side"])])
    }

    // A minimised panel keeps its body, so it's still open, before the start and after it.
    @Test func aMinimisedPanelStillCounts() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        hub.panelShown(mainPanel, true)
        hub.panelShown(sidePanel, false)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelShown(mainPanel, false)
        #expect(await rig.barrier())
        expectEqual(rig.signals(), [panelsLine(["main", "side"])])
    }

    // Two modules with a panel of the same name, so only the host a line reached tells which
    // module it went to.
    @Test func focusGoesToTheModuleOfTheFocusedPanel() async throws {
        let rig = try HubRig(afterCode: splitNotes)
        defer { rig.remove() }
        let hub = rig.hub
        let notesPanel = PanelID.module(id: "notes", panel: "main")
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "ideas()")) == nil)
        let notes = try rig.moduleFolder("notes", id: "notes", code: "notes()")
        #expect(await hub.dev.load(folder: notes) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(notesPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        #expect(await waitUntil { rig.lines("notes.jsonl").contains(panelsLine(["main"])) })

        hub.panelFocused(notesPanel)
        #expect(await waitUntil { rig.lines("notes.jsonl").contains(focusLine("main")) })
        // Nothing goes for no panel or a panel that isn't a module's.
        hub.panelFocused(nil)
        hub.panelFocused(.eventLog)
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        #expect(await rig.barrier())
        #expect(await rig.barrier("notes", file: "notes.jsonl"))
        expectEqual(rig.signals(), [panelsLine(["main"]), focusLine("main")])
        expectEqual(rig.signals("notes.jsonl"), [panelsLine(["main"]), focusLine("main")])
    }

    @Test func theSameFocusTwiceSendsOnce() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        hub.panelFocused(mainPanel)
        hub.panelFocused(mainPanel)
        #expect(await rig.barrier())
        expectEqual(rig.signals(), [panelsLine(["main"]), focusLine("main")])
    }

    // A closed panel can't keep the focus, so the same panel opened and focused again tells the
    // module again.
    @Test func aPanelThatClosesLetsGoOfTheFocus() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelFocused(sidePanel)
        hub.panelClosed(sidePanel)
        hub.panelOpened(sidePanel)
        hub.panelFocused(sidePanel)
        #expect(await rig.barrier())
        expectEqual(
            rig.signals(),
            [
                panelsLine(["main", "side"]), focusLine("side"), panelsLine(["main"]),
                panelsLine(["main", "side"]), focusLine("side"),
            ])
    }

    // A paused module's host has gone, so the focus has nowhere to go. The notice comes once the
    // host has been reaped, so nothing can reach the file after it.
    @Test func focusOfAPausedModuleSendsNothing() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([HubRig.badLine]))
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.notice(of: "ideas") == .paused })
        hub.panelFocused(mainPanel)
        hub.windowKey(false)
        hub.windowKey(true)
        expectEqual(hub.notice(of: "ideas"), .paused)
        // The bad batch can end the host before it reads the panels line, so only the focus is
        // looked for.
        #expect(!rig.signals().contains(focusLine("main")))
    }

    // A panel that opens usually takes the focus before its module's code line, so the focus is
    // owed to the run and comes straight after the list it's about.
    @Test func aFocusBeforeTheStartComesAfterThePanels() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        #expect(await rig.barrier())
        expectEqual(rig.signals(), [panelsLine(["main"]), focusLine("main")])
    }

    // A Reload makes a new runtime for the same focused panel, which hears the focus again.
    @Test func aReloadTellsTheFocusAgain() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        try rig.writeCode("draw(2)", in: folder)
        #expect(await hub.dev.reload("ideas") == nil)
        #expect(await waitUntil { rig.signals().count == 4 })
        #expect(await rig.barrier())
        expectEqual(
            rig.signals(),
            [
                panelsLine(["main"]), focusLine("main"), panelsLine(["main"]), focusLine("main"),
            ])
    }

    // A host that has stopped reading fills the outbox, which turns the focus away, so it's owed
    // and goes ahead of the next signal once there's room. A focus that has gone by then isn't
    // sent at all.
    @Test(arguments: [false, true])
    func aFocusTheOutboxTurnedAwayGoesLater(focusGone: Bool) async throws {
        var limits = ModuleLimits.standard
        limits.outboxLines = 2
        let rig = try HubRig(afterCode: FakeModuleHost.waitForFile("go"), limits: limits)
        defer { rig.remove() }
        let hub = rig.hub
        #expect(await hub.dev.load(folder: try rig.moduleFolder("ideas", code: "draw()")) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.fake.hasCode })
        let runtime = try #require(hub.sessions["ideas"]?.runtime)
        // Each event is most of a line, so a few of them fill the pipe and then the outbox.
        let big = WireValue.string(String(repeating: "a", count: 60_000))
        var sent = 0
        while sent < 50, runtime.send(ModuleEvent(handler: sent + 1, value: big)) { sent += 1 }
        #expect(sent < 50)
        hub.panelFocused(mainPanel)
        if focusGone { hub.panelFocused(nil) }
        #expect(rig.make("go"))
        #expect(await waitUntil { rig.lines().count >= 2 + sent })
        #expect(await rig.barrier())
        expectEqual(rig.signals(), [panelsLine(["main"])] + (focusGone ? [] : [focusLine("main")]))
        if !focusGone { expectEqual(rig.lines().suffix(2), [focusLine("main"), refreshLine]) }
    }

    // While the window isn't key a new focus waits, and the window coming back sends it, as it
    // does the same focus again after a switch away.
    @Test func windowKeySendsFocusAgain() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", panels: twoPanels, code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelOpened(sidePanel)
        #expect(await waitUntil { rig.received(panelsLine(["main", "side"])) })
        hub.panelFocused(mainPanel)
        hub.windowKey(false)
        hub.panelFocused(sidePanel)
        #expect(await rig.barrier())
        expectEqual(rig.signals(), [panelsLine(["main", "side"]), focusLine("main")])
        hub.windowKey(true)
        hub.windowKey(true)
        hub.windowKey(false)
        hub.windowKey(true)
        #expect(await rig.barrier())
        expectEqual(
            rig.signals(),
            [
                panelsLine(["main", "side"]), focusLine("main"), focusLine("side"),
                focusLine("side"),
            ])
    }

    // MARK: Slack's update

    // An update goes to each running module that holds slack-read with the channels it reads
    // among those that changed, and to none that reads none of them. A change of a module's
    // channels tells it, the new set first, then what it lost, and so does slack-read turned
    // off, after which it hears nothing more. Those two say the user chose, so the module asks
    // again even after a read that failed, and a read's own update doesn't.
    @Test func anUpdateReachesOnlyModulesThatReadTheChannel() async throws {
        let rig = try HubRig(afterCode: splitNotes, slack: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        await rig.slackAccount?.waitForOpen()
        try await rig.loadReading("ideas", id: "ideas", code: "ideas()")
        try await rig.loadReading("notes", id: "notes", code: "notes()")
        core.setChannels([general], module: "ideas")
        core.setChannels([random], module: "notes")
        hub.panelOpened(mainPanel)
        hub.panelOpened(notesPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        #expect(await waitUntil { rig.lines("notes.jsonl").contains(panelsLine(["main"])) })

        hub.slackUpdated([general])
        #expect(await waitUntil { rig.updates() == [updateLine([general])] })
        #expect(await rig.barrier("notes", file: "notes.jsonl"))
        #expect(rig.updates("notes.jsonl").isEmpty)

        hub.slackUpdated([random, general])
        #expect(await waitUntil { rig.updates("notes.jsonl") == [updateLine([random])] })
        #expect(await waitUntil { rig.updates() == [updateLine([general]), updateLine([general])] })

        core.setChannels([random], module: "ideas")
        #expect(await waitUntil { rig.updates().last == chosenLine([random, general]) })

        core.setPermission(.slackRead, on: false, module: "notes")
        #expect(await waitUntil { rig.updates("notes.jsonl").count == 2 })
        hub.slackUpdated([random])
        #expect(await waitUntil { rig.updates().count == 4 })
        expectEqual(rig.updates().last, updateLine([random]))
        #expect(await rig.barrier("notes", file: "notes.jsonl"))
        expectEqual(rig.updates("notes.jsonl"), [updateLine([random]), chosenLine([random])])
    }

    // Right after Slack connects, and as a Disconnect or a sign-out drops what the reader held,
    // each running module that holds slack-read hears its channels in that workspace in an update
    // that says the connection changed, so it asks again even after a read that failed. One with no
    // channels there, or none chosen anywhere, hears it with none named, as its calls get another
    // answer too. A read's own update doesn't say so, and there's none while Slack isn't connected.
    @Test func connectingTellsEverySlackModule() async throws {
        let rig = try HubRig(afterCode: splitNotes, slack: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let account = try #require(rig.slackAccount)
        await account.waitForOpen()
        try await rig.loadReading("ideas", id: "ideas", code: "ideas()")
        try await rig.loadReading("notes", id: "notes", code: "notes()")
        core.setChannels([general, random], module: "ideas")
        hub.panelOpened(mainPanel)
        hub.panelOpened(notesPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        #expect(await waitUntil { rig.lines("notes.jsonl").contains(panelsLine(["main"])) })

        account.onConnect()
        let connected = connectionLine([general, random])
        #expect(await waitUntil { rig.updates() == [connected] })
        let none = connectionLine([])
        #expect(await waitUntil { rig.updates("notes.jsonl") == [none] })
        core.setChannels([general], in: "T0EXAMPLE2", module: "notes")
        #expect(await rig.barrier("notes", file: "notes.jsonl"))
        expectEqual(rig.updates("notes.jsonl"), [none])
        hub.slackUpdated([general])
        #expect(await waitUntil { rig.updates() == [connected, updateLine([general])] })
        await account.onDisconnect()
        let all = [connected, updateLine([general]), connected]
        #expect(await waitUntil { rig.updates() == all })
        #expect(await waitUntil { rig.updates("notes.jsonl") == [none, none] })
        hub.slackUpdated([general])
        #expect(await rig.barrier())
        #expect(await rig.barrier("notes", file: "notes.jsonl"))
        #expect(rig.updates() == all && rig.updates("notes.jsonl") == [none, none])
    }

    // A module in sample mode answers its Slack calls from its file, with the file's channels
    // as the chosen ones, never reaches the reader, and hears no update, whatever channels the
    // user chose for it for real.
    @Test func aSampleModeModuleNeverReachesTheReader() async throws {
        let calls = [
            callLine(1, "slack.channels", "{}"),
            callLine(2, "slack.history", #"{"channel":"\#(general)"}"#),
            callLine(3, "slack.user", #"{"id":"\#(SlackFixtures.author)"}"#),
            callLine(4, "slack.history", #"{"channel":"\#(random)"}"#),
        ]
        let rig = try HubRig(afterCode: FakeModuleHost.lines(calls), slack: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let account = try #require(rig.slackAccount)
        await account.waitForOpen()
        let folder = try rig.moduleFolder("ideas", asks: [.slackRead], code: "draw()")
        let message = #"{"edited":false,"replies":0,"text":"Hi","threadTs":null,"#
            + #""ts":"1800000001.000100","user":"\#(SlackFixtures.author)"}"#
        let channel = #"{"id":"\#(general)","name":"general"}"#
        let sample = #"{"version":1,"calls":{"slack.channels":[\#(channel)],"#
            + #""slack.history":{"\#(general)":[\#(message)]},"#
            + #""slack.user":{"\#(SlackFixtures.author)":"user-a"}}}"#
        try Data(sample.utf8).write(to: folder.appending(path: SampleData.fileName))
        #expect(try await rig.loadAllowing(folder) == nil)
        try await rig.cancelPicker("ideas")
        core.setChannels([general, random], module: "ideas")
        hub.dev.setSampleData(true, for: "ideas")
        hub.panelOpened(mainPanel)

        // The calls run side by side and each answer goes out as its call ends, so the quick
        // refusal of the fourth can land before the other three on a busy machine.
        #expect(await waitUntil { (1...4).allSatisfy { rig.answered($0) } })
        #expect(rig.received(resultLine(1, "[\(channel)]")))
        let page = #"{"fetchedAt":null,"messages":[\#(message)],"pending":false}"#
        #expect(rig.received(resultLine(2, page)))
        let userA = #"{"id":"\#(SlackFixtures.author)","name":"user-a"}"#
        #expect(rig.received(resultLine(3, userA)))
        #expect(rig.received(refusedLine(4, .channelNotChosen)))
        hub.slackUpdated([general, random])
        account.onConnect()
        #expect(await rig.barrier())
        #expect(rig.updates().isEmpty)
        #expect(try #require(rig.slackWeb).calls.isEmpty)
        #expect(!rig.log.values.contains { $0.contains("read Slack channel") })
    }

    // R8: a module whose last panel closes stops the reader working for it, so its read that
    // waits for Slack's budget never reaches Slack.
    @Test func aClosedModuleStopsItsReads() async throws {
        let calls = [
            callLine(1, "slack.history", #"{"channel":"\#(general)"}"#),
            callLine(2, "slack.history", #"{"channel":"\#(random)"}"#),
        ]
        let rig = try HubRig(afterCode: FakeModuleHost.lines(calls), slack: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let (account, web) = (try #require(rig.slackAccount), try #require(rig.slackWeb))
        let reader = try #require(core.slackService.parts?.reader)
        await account.waitForOpen()
        web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        try await rig.loadReading("ideas", id: "ideas", code: "draw()")
        core.setChannels([general, random], module: "ideas")
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.answered(1) && rig.answered(2) })
        expectEqual(web.calls(.conversationsHistory).count, 1)

        hub.panelClosed(mainPanel)
        await core.slackService.waitForReader()
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(reader))
        expectEqual(web.calls(.conversationsHistory).count, 1)
    }

    // R8: a run that ends by itself, as a host that exits does, stops the reader working for the
    // module just as a closed panel does, so its read that waits for Slack's budget never
    // reaches Slack.
    @Test func aRunThatEndsByItselfStopsItsReads() async throws {
        let afterCode =
            FakeModuleHost.lines([callLine(1, "slack.history", #"{"channel":"\#(general)"}"#)])
            + FakeModuleHost.waitForLine(#""id":1,"type":"result""#)
            + FakeModuleHost.lines([callLine(2, "slack.history", #"{"channel":"\#(random)"}"#)])
            + FakeModuleHost.waitForLine(#""id":2,"type":"result""#) + FakeModuleHost.exit(0)
        let rig = try HubRig(afterCode: afterCode, slack: true)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let (account, web) = (try #require(rig.slackAccount), try #require(rig.slackWeb))
        let reader = try #require(core.slackService.parts?.reader)
        await account.waitForOpen()
        web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        try await rig.loadReading("ideas", id: "ideas", code: "draw()")
        core.setChannels([general, random], module: "ideas")
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.answered(2) })
        #expect(await waitUntil { hub.sessions["ideas"]?.run == nil })
        expectEqual(web.calls(.conversationsHistory).count, 1)

        await core.slackService.waitForReader()
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(reader))
        expectEqual(web.calls(.conversationsHistory).count, 1)
    }

    // Sample mode only changes where the calls go, so the signals reach the module as ever.
    @Test func theSignalsReachASampleModule() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        try Data(#"{"version":1}"#.utf8).write(to: folder.appending(path: SampleData.fileName))
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.dev.setSampleData(true, for: "ideas")
        expectEqual(hub.entry("ideas")?.sampleData, true)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(panelsLine(["main"])) })
        hub.panelFocused(mainPanel)
        #expect(await waitUntil { rig.received(focusLine("main")) })
        #expect(hub.notice(of: "ideas") == nil)
    }
}
