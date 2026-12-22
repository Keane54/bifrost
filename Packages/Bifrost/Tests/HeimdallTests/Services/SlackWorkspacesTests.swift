import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// slack-read's channels belong to the workspace they were chosen in. These go through the
// account's own Connect and Disconnect on a fake Slack, from one made-up workspace to another and
// back, with the same channel id in both where that's the harder case. Nothing here reaches Slack,
// a browser or the keychain.

private let (home, away) = (SlackFixtures.teamID, "T0EXAMPLE2")
private let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
private let now = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
private final class Browser {
    var last: URL?
}

// A core whose account can change workspace, with demo listed, which asks for slack-read. Slack
// answers each history with one message, whichever workspace is connected.
@MainActor
private final class Bed {
    let rig: CoreRig
    let web: FakeSlackWeb
    let account: SlackAccount
    let core: HeimdallCore
    let demo: ModuleEntry
    let router: any CallRouter
    private let browser = Browser()

    init() async throws {
        let rig = try CoreRig()
        let web = FakeSlackWeb(clock: rig.clock)
        let browser = browser
        let account = SlackAccount(
            variant: .development, support: rig.folder.url.appending(path: "slack"),
            store: MemorySecretStore(), web: web,
            openInBrowser: { url in
                browser.last = url
                return true
            }, clock: rig.clock, now: { now }, log: { _ in })
        let reader = SlackReader(
            tokens: FakeTokens(budget: .ownApp), web: web, clock: rig.clock, now: { now },
            log: { _ in })
        web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        web.always(
            .conversationsList,
            SlackFixtures.list([
                SlackFixtures.channelObject(channel, name: "general"),
                SlackFixtures.channelObject(other, name: "random"),
            ]))
        core = rig.slackCore(SlackParts(account: account, reader: reader))
        demo = rig.module("demo", asks: [.slackRead])
        router = core.router(for: demo, isOn: { true })
        (self.rig, self.web, self.account) = (rig, web, account)
        core.listed = { [demo] in $0 == "demo" ? demo : nil }
        await core.waitForOpen()
    }

    // Signs in to the workspace, as the user would in the browser. That takes them a few seconds,
    // by which time Slack can be asked for the next list: the reader leaves 3 s between two, across
    // a Disconnect too, and here only the test moves the clock.
    func connect(_ team: String) async throws {
        web.answer(.oauthAccess, .body(SlackFixtures.grant(team: team)))
        await account.connect()
        let url = try #require(browser.last)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let state = try #require(items?.first { $0.name == "state" }?.value)
        let back = "bifrost-dev://slack-auth?code=test-code-1&state=\(state)"
        #expect(account.handle(try #require(URL(string: back))))
        try #require(await waitUntil { self.core.slackService.workspace == team })
        rig.clock.advance(by: .seconds(5))
    }

    func change(to team: String) async throws {
        await account.disconnect()
        try await connect(team)
    }

    func read(_ id: String) async -> CallOutcome {
        await rig.call(router, "slack.history", ["channel": .string(id)])
    }

    // True when the read gives the channel's message, and not just a page that's still pending.
    func canRead(_ id: String) async -> Bool {
        guard case .value(.object(let page)) = await read(id),
            case .array(let messages)? = page["messages"]
        else { return false }
        return !messages.isEmpty
    }

    // Allows demo with the channels in the workspace that's connected.
    func allow(_ ids: [String], in team: String) {
        core.setChannels(ids, in: team, module: "demo")
        core.allow(demo)
    }
}

private let notChosen = CallRefusal.channelNotChosen.outcome
private let notConnected = CallRefusal.slackNotConnected.outcome

@MainActor
@Suite("Slack workspaces", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct SlackWorkspacesTests {
    init() throws { try TestSandbox.require() }

    // Channels chosen in one workspace give nothing in another, not even for a channel there with
    // the same id, and choosing some there leaves the first ones be, so they're back once it is.
    @Test func eachWorkspaceHasItsOwnChannels() async throws {
        let bed = try await Bed()
        defer { bed.rig.remove() }
        try await bed.connect(home)
        bed.allow([channel, other], in: home)
        #expect(await bed.canRead(channel))

        try await bed.change(to: away)
        #expect(bed.core.channels(of: "demo").isEmpty)
        #expect(await bed.read(channel) == notChosen)
        #expect(await bed.rig.call(bed.router, "slack.channels") == .value(.array([])))
        let ts = SlackFixtures.ts(1)
        #expect(bed.core.slackLink(channel: channel, ts: ts, thread: nil, module: bed.demo) == nil)
        #expect(bed.web.calls(.conversationsHistory).count == 1)

        bed.core.setChannels([channel], in: away, module: "demo")
        #expect(await bed.canRead(channel))
        #expect(await bed.read(other) == notChosen)

        try await bed.change(to: home)
        #expect(bed.core.channels(of: "demo") == [channel, other])
        #expect(await bed.canRead(other))
        bed.core.setChannels([], in: home, module: "demo")
        #expect(await bed.read(channel) == notChosen)
        try await bed.change(to: away)
        #expect(bed.core.channels(of: "demo") == [channel])
    }

    // While Slack isn't connected a channel chosen in any workspace is slack-not-connected and one
    // that never was is channel-not-chosen, as a module takes the second as the user's answer.
    @Test func aDisconnectIsntAnUntick() async throws {
        let bed = try await Bed()
        defer { bed.rig.remove() }
        try await bed.connect(home)
        bed.allow([channel], in: home)
        await bed.account.disconnect()
        #expect(bed.core.slackService.workspace == nil)
        #expect(await bed.read(channel) == notConnected)
        #expect(await bed.read(other) == notChosen)
        #expect(bed.core.channels(of: "demo").isEmpty)
    }

    // The same workspace after a Disconnect and a restart needs no new answer, and another one at
    // the next launch reads nothing.
    @Test func theSameWorkspaceKeepsItsChannelsOverARestart() async throws {
        let bed = try await Bed()
        defer { bed.rig.remove() }
        try await bed.connect(home)
        bed.allow([channel], in: home)
        try await bed.change(to: home)
        #expect(await bed.canRead(channel) && bed.core.desk.current == nil)
        await bed.core.waitForWrites()
        for team in [home, away] {
            if team == away { try await bed.change(to: away) }
            let next = bed.rig.slackCore(try #require(bed.core.slackService.parts))
            defer { next.stopAll() }
            next.listed = { [demo = bed.demo] in $0 == "demo" ? demo : nil }
            await next.waitForOpen()
            #expect(next.channels(of: "demo") == (team == home ? [channel] : []))
            #expect(next.granted(.slackRead, to: bed.demo) && next.desk.current == nil)
        }
    }

    // A picker whose list came from one workspace saves its ticks there, even when Slack is
    // connected to another by the time the user presses Save.
    @Test func aPickSavedAfterAChangeStaysWithItsWorkspace() async throws {
        let bed = try await Bed()
        defer { bed.rig.remove() }
        try await bed.connect(home)
        bed.allow([other], in: home)
        let choosing = bed.core.chooseChannels(for: "demo")
        let choices = try await bed.core.channelChoices(for: "demo").get()
        #expect(choices.workspace == home && choices.chosen == [other])
        try await bed.change(to: away)
        let told = Recorder<String>()
        bed.core.onChannelsChanged = { id, _ in told.record(id) }
        let item = try #require(bed.core.desk.current?.id)
        bed.core.desk.answerPick(
            PickedChannels(workspace: choices.workspace, channels: [channel]), item: item)
        await ended(choosing)
        #expect(bed.core.record("demo").channels(in: home) == [channel])
        #expect(bed.core.channels(of: "demo").isEmpty && told.values.isEmpty)
        #expect(await bed.read(channel) == notChosen)
        let after = try await bed.core.channelChoices(for: "demo").get()
        #expect(after.workspace == away && after.chosen.isEmpty)
    }

    // A read and the picker's list that are still with Slack when the workspace changes are
    // refused, though the channel is chosen under the same id in both, and the cache starts empty.
    @Test func nothingUnderWayCrossesAChange() async throws {
        let bed = try await Bed()
        defer { bed.rig.remove() }
        try await bed.connect(home)
        bed.allow([channel], in: home)
        bed.core.setChannels([channel], in: away, module: "demo")
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsHistory, at: gate)
        bed.web.hold(.conversationsList, at: gate)
        let reading = Task { await bed.read(channel) }
        let listing = Task { await bed.core.channelChoices(for: "demo") }
        #expect(await gate.waitUntilHolding(2))
        try await bed.change(to: away)
        gate.openAll()
        #expect(await ended(reading) == notConnected)
        #expect(await ended(listing) == .failure(.notConnected))
        let reader = try #require(bed.core.slackService.parts?.reader)
        #expect(await readerSettles(reader))
        #expect(await reader.cachedCount(channel) == 0)
        #expect(bed.core.channelName(channel) == nil)
        #expect(await bed.canRead(channel))
        #expect(bed.web.calls(.conversationsHistory).count == 2)
    }

    // Channels from before Bifrost kept the workspace could be anybody's, so they read as none,
    // whichever shape they're in, and Choose channels… is how they come back.
    @Test(arguments: [
        #""settings":{"slack-read":{"channels":["C0EXAMPLE01"]}}"#,
        #""channels":["C0EXAMPLE01"]"#,
    ])
    func channelsWithNoWorkspaceAreNone(fields: String) async throws {
        let bed = try await Bed()
        defer { bed.rig.remove() }
        try await bed.connect(home)
        let support = bed.rig.folder.url.appending(path: "old", directoryHint: .isDirectory)
        try StoreText.writeGrants(
            ["demo": #"{"grants":{"allowed":["slack-read"]},\#(fields)}"#], in: support)
        let next = HeimdallCore(
            supportFolder: support, jobsRoot: bed.rig.folder.url.appending(path: "jobs/old"),
            links: bed.rig.links.links, slack: bed.core.slackService.parts, clock: bed.rig.clock,
            log: { _ in })
        bed.rig.others.record(next)
        defer { next.stopAll() }
        next.listed = { [demo = bed.demo] in $0 == "demo" ? demo : nil }
        await next.waitForOpen()
        #expect(next.granted(.slackRead, to: bed.demo) && !next.record("demo").keepsChannels)
        let router = next.router(for: bed.demo, isOn: { true })
        #expect(
            await bed.rig.call(router, "slack.history", ["channel": .string(channel)])
                == notChosen)
        next.setChannels([channel], in: home, module: "demo")
        await next.waitForWrites()
        let settings = try StoreText.record("demo", in: support)?.object?["settings"]?.object
        let kept = try #require(settings?["slack-read"]?.object)
        #expect(Set(kept.keys) == ["workspaces"])
    }

    // An untick in one workspace that the disk won't take isn't hidden by the same id being ticked
    // in another, so the stamp goes and a restart gives back neither.
    @Test func anUntickThatCantBeSavedCountsBesideTheSameIDElsewhere() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let open = { (steps: WriteSteps) in
            await HeimdallStore.open(
                folder: folder.url, clock: ManualClock(), log: Recorder<StoreEvent>(),
                steps: steps)
        }
        let first = await open(.system)
        await ended(
            first.update("demo") { record in
                record.grants.allowed = [.slackRead]
                record.choose([channel], in: home)
                record.choose([channel], in: away)
            })
        let store = await open(FailingSaves().steps)
        store.update("demo") { $0.choose([], in: home) }
        #expect(await waitUntil { store.taken["demo"]?.state == .unsaved })
        #expect(store.taken["demo"]?.permissions == [.slackRead])
        let next = await open(.system).record("demo")
        #expect(next.grants.allowed.isEmpty && !next.keepsChannels)
    }

    // slack-read turned off and on again in another workspace asks for channels there, and leaves
    // the first one's alone, as the switch does within one workspace.
    @Test func theSwitchInAnotherWorkspaceKeepsTheFirstOnes() async throws {
        let bed = try await Bed()
        defer { bed.rig.remove() }
        try await bed.connect(home)
        bed.allow([channel], in: home)
        try await bed.change(to: away)
        bed.core.setPermission(.slackRead, on: false, module: "demo")
        let on = bed.core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { bed.core.desk.current != nil })
        guard let item = bed.core.desk.current, case .approval(let approval) = item.kind else {
            Issue.record("Nothing was asked.")
            return
        }
        #expect(approval.slackConnected == true)
        bed.core.desk.answer(true, item: item.id)
        await ended(on)
        guard case .channels? = bed.core.desk.current?.kind else {
            Issue.record("No picker followed the Allow.")
            return
        }
        #expect(bed.core.record("demo").channels(in: home) == [channel])
        #expect(bed.core.channels(of: "demo").isEmpty)
    }
}
