import AppKit
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import Heimdall

// Heimdall's channel picker on a real desk, with a fake Slack that hands back whatever list or
// problem the test sets and counts its asks. Nothing here reaches Slack. The views are drawn
// through the blocks' fixture, which can't see inside a ScrollView, so the tests draw the part
// above the buttons on its own when they read it, and the whole picker when they press Save.

@MainActor
private func pickerStyle() -> PanelStyle {
    PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: ThemeTokens.defaultTransparency)
}

// Whether Slack's connected, which the picker reads as it draws, so a change redraws it.
@MainActor
@Observable
private final class FakeSlack {
    var connected = true
    var answer: Result<[SlackChannel], SlackProblem> = .success([])
    // The workspace the list is from, and what the module reads there.
    var workspace = SlackWorkspace(id: SlackFixtures.teamID, name: SlackFixtures.teamName)
    // Holds the next answers, each made as it was asked for.
    @ObservationIgnored var gate: TestGate?
    var chosen: [String] = []
    @ObservationIgnored private(set) var asks = 0
    @ObservationIgnored private(set) var settingsOpened = 0

    var links: ChannelPickerLinks {
        ChannelPickerLinks(
            connected: { self.connected },
            channels: { _ in
                self.asks += 1
                let answer = self.answer.map {
                    ChannelChoices(workspace: self.workspace, channels: $0, chosen: self.chosen)
                }
                await self.gate?.pass()
                return answer
            },
            openSettings: { self.settingsOpened += 1 })
    }
}

@MainActor
private final class PickerRig {
    let clock = ManualClock()
    let slack = FakeSlack()
    private(set) var desk: HeimdallDesk!
    private(set) var panels: HeimdallPanels!

    init() {
        desk = HeimdallDesk(
            limits: .standard, clock: clock, roots: { [] },
            startSession: { _, _ in .failure(.startGaveNoId) }, recordSession: { _ in },
            open: {},
            // Closing Heimdall's panel releases its body, as the canvas does.
            close: { [unowned self] in self.panels.releaseBody(for: .heimdall) },
            refusesFolder: { _, _ in false })
        panels = HeimdallPanels(
            desk: desk, style: { pickerStyle() }, chooseFolder: { nil }, home: "/Users/test",
            channels: slack.links, clock: clock)
    }

    // Puts the module's picker up, as the core does, and gives the task waiting on it and the
    // item that shows it.
    func pick(
        chosen: [String] = [], ownApp: Bool = false
    ) async throws -> (Task<PickedChannels?, Never>, DeskItem.ID) {
        let desk = desk!
        slack.chosen = chosen
        let task = Task {
            await desk.pick(
                ChannelPick(
                    module: "finder", moduleName: "Finder",
                    source: "/Users/test/code/finder-module/dist", ownApp: ownApp))
        }
        await waitUntil { desk.current != nil }
        return (task, try #require(desk.current?.id))
    }

    // The picker has shown for long enough that its buttons count, as the panel would have drawn
    // it by then.
    func settle() {
        _ = panels.shownItem
        clock.advance(by: HeimdallPanels.settle)
    }

    func labels(_ item: DeskItem.ID) -> [String] { panels.channelRows(item: item).map(\.label) }

    // The picker the desk shows, as the module asked for it.
    var shownPick: ChannelPick? {
        guard case .channels(let pick)? = desk.current?.kind else { return nil }
        return pick
    }
}

private let elsewhere = SlackWorkspace(id: "T0EXAMPLE2", name: "other-team")

private func channel(_ number: Int, _ name: String) -> SlackChannel {
    SlackChannel(id: String(format: "C0TEST%04d", number), name: name)
}

private extension ShownBlocks {
    // Whether the element with the label is on, if it's there.
    func active(_ label: String) -> Bool? {
        guard let element = element(label) else { return nil }
        return element.object.isAccessibilityEnabled?()
    }
}

@MainActor
@Suite("Heimdall's channel picker", .serialized, .testTimeLimit, .tags(.window))
struct ChannelPickerTests {
    // The picker ticks the channels the module reads, lists Slack's sorted by name, and keeps a
    // chosen one Slack's list doesn't have at the top under its id. Save hands back only what's
    // ticked, in the order it was ticked, and only once the picker has shown for settle.
    @Test func saveKeepsOnlyTickedIDs() async throws {
        let rig = PickerRig()
        rig.slack.answer = .success([
            channel(2, "random"), channel(1, "general"), channel(3, "eng-alerts"),
        ])
        let (task, item) = try await rig.pick(chosen: ["C0GONE0001", "C0TEST0001"])
        expectEqual(rig.panels.channelForm(for: item).list, .loading)
        #expect(!rig.panels.canSave(item: item))
        await rig.panels.loadChannels(item: item)
        #expect(rig.panels.channelsLoaded)
        expectEqual(rig.labels(item), ["#C0GONE0001", "#eng-alerts", "#general", "#random"])
        expectEqual(rig.panels.channelRows(item: item).map(\.ticked), [true, false, true, false])

        rig.panels.toggle("C0TEST0001", item: item)
        rig.panels.toggle("C0TEST0002", item: item)
        rig.panels.toggle("C0TEST0009", item: item)
        expectEqual(rig.panels.channelForm(for: item).ticked, ["C0GONE0001", "C0TEST0002"])
        rig.panels.savePick(item: item)
        expectEqual(rig.desk.current?.id, item)

        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { pickerStyle() }))
        await shown.render {
            shown.element(ChannelPickerView.save) != nil && rig.panels.seenItem == item
                && rig.slack.asks == 2 && rig.panels.canSave(item: item)
        }
        rig.clock.advance(by: HeimdallPanels.settle)
        #expect(try #require(shown.element(ChannelPickerView.save)).press())
        await expectEqual(ended(task), PickedChannels(["C0GONE0001", "C0TEST0002"]))
        #expect(rig.desk.current == nil)
    }

    // A list from another workspace starts the ticks again from what the module reads there,
    // however many of the ids it has as well, and Save hands them back with the workspace they were
    // ticked in. The same workspace's list again, as Try again loads it, leaves them be.
    @Test func anotherWorkspacesListStartsTheTicksAgain() async throws {
        let rig = PickerRig()
        let list = [channel(1, "general"), channel(2, "random"), channel(3, "eng-alerts")]
        rig.slack.answer = .success(list)
        let (task, item) = try await rig.pick(chosen: ["C0TEST0001", "C0GONE0001"])
        #expect(rig.panels.channelForm(for: item).ticked.isEmpty)
        await rig.panels.loadChannels(item: item)
        rig.panels.toggle("C0TEST0002", item: item)
        await rig.panels.loadChannels(item: item)
        let ticked = ["C0TEST0001", "C0GONE0001", "C0TEST0002"]
        expectEqual(rig.panels.channelForm(for: item).ticked, ticked)

        rig.slack.workspace = elsewhere
        rig.slack.chosen = ["C0TEST0003"]
        await rig.panels.loadChannels(item: item)
        expectEqual(rig.panels.channelForm(for: item).ticked, ["C0TEST0003"])
        expectEqual(rig.labels(item), ["#eng-alerts", "#general", "#random"])
        rig.panels.toggle("C0GONE0001", item: item)
        rig.panels.toggle("C0TEST0001", item: item)
        rig.settle()
        rig.panels.savePick(item: item)
        await expectEqual(
            ended(task),
            PickedChannels(
                workspace: "T0EXAMPLE2", channels: ["C0TEST0003", "C0TEST0001"]))
    }

    // The workspace's name shows over its channels and only with them, so not while a list loads,
    // once Slack goes or when a load fails, and the next workspace's comes with its own channels.
    @Test func theListIsUnderItsWorkspacesName() async throws {
        let rig = PickerRig()
        rig.slack.answer = .success([channel(1, "general")])
        let (task, item) = try await rig.pick()
        let gate = TestGate()
        defer { gate.openAll() }
        rig.slack.gate = gate
        let shown = ShownBlocks([])
        defer { shown.close() }
        let pick = try #require(rig.shownPick)
        shown.show(
            ChannelPickerDetails(panels: rig.panels, item: item, pick: pick, style: pickerStyle()))
        let (here, there) = ("Workspace: example-team", "Workspace: other-team")
        await shown.render { shown.element(ChannelPickerView.loading) != nil }
        #expect(await gate.waitUntilHolding(1))
        #expect(shown.element(here) == nil)
        rig.slack.gate = nil
        gate.openAll()
        await shown.render { shown.element("#general") != nil }
        #expect(shown.element(here) != nil)

        rig.slack.connected = false
        await shown.render { shown.element(ChannelPickerView.notConnected) != nil }
        #expect(shown.element(here) == nil && shown.element("#general") == nil)
        rig.slack.workspace = elsewhere
        rig.slack.answer = .success([channel(2, "releases")])
        rig.slack.connected = true
        await shown.render { shown.element("#releases") != nil }
        #expect(shown.element(there) != nil && shown.element(here) == nil)
        #expect(shown.element("#general") == nil)

        rig.slack.answer = .failure(.offline)
        await rig.panels.loadChannels(item: item)
        await shown.render { shown.element(ChannelPickerView.failed) != nil }
        #expect(shown.element(there) == nil)
        rig.settle()
        rig.panels.cancelPick(item: item)
        #expect(await ended(task) == nil)
    }

    // A list from the first workspace that comes in after the second one's changes nothing: the
    // name, the channels and the ticks stay the second's, and a Save goes there.
    @Test func aLateListFromTheOldWorkspaceIsIgnored() async throws {
        let rig = PickerRig()
        rig.slack.answer = .success([channel(1, "general"), channel(2, "random")])
        let (task, item) = try await rig.pick(chosen: ["C0TEST0001"])
        let gate = TestGate()
        defer { gate.openAll() }
        rig.slack.gate = gate
        let late = Task { await rig.panels.loadChannels(item: item) }
        #expect(await gate.waitUntilHolding(1))
        rig.slack.gate = nil
        rig.slack.workspace = elsewhere
        rig.slack.chosen = []
        rig.slack.answer = .success([channel(1, "general"), channel(3, "releases")])
        await rig.panels.loadChannels(item: item)
        gate.openAll()
        await ended(late)
        let list = [channel(1, "general"), channel(3, "releases")]
        let expected = ChannelChoices(workspace: elsewhere, channels: list, chosen: [])
        expectEqual(rig.panels.channelForm(for: item).list, .loaded(expected))
        #expect(rig.panels.channelForm(for: item).ticked.isEmpty)
        rig.panels.toggle("C0TEST0003", item: item)
        rig.settle()
        rig.panels.savePick(item: item)
        await expectEqual(
            ended(task),
            PickedChannels(workspace: elsewhere.id, channels: ["C0TEST0003"]))
    }

    // The name is Slack's text, so it shows cleaned and on one line, and a workspace with no name
    // that shows goes by its id.
    @Test func aWorkspaceWithNoNameGoesByItsID() {
        let label = { ChannelPickerView.workspace(SlackWorkspace(id: "T0EXAMPLE1", name: $0)) }
        expectEqual(label("example-team"), "Workspace: example-team")
        expectEqual(label(" exam\u{202E}ple\nteam "), "Workspace: exampleteam")
        for name in ["", "  ", "\u{200B}\u{202E}\n"] {
            expectEqual(label(name), "Workspace: T0EXAMPLE1")
        }
    }

    // A channel ticked in this picker that the next list doesn't have stays in sight under its
    // id, as one the module already reads does, so it can be unticked and is never saved unseen.
    @Test func aTickedChannelThatGoesCanStillBeUnticked() async throws {
        let rig = PickerRig()
        rig.slack.answer = .success([channel(1, "general"), channel(2, "random")])
        let (task, item) = try await rig.pick(chosen: ["C0TEST0001"])
        await rig.panels.loadChannels(item: item)
        rig.panels.toggle("C0TEST0002", item: item)
        rig.slack.answer = .success([channel(3, "releases")])
        await rig.panels.loadChannels(item: item)
        expectEqual(rig.labels(item), ["#C0TEST0001", "#C0TEST0002", "#releases"])
        expectEqual(rig.panels.channelRows(item: item).map(\.ticked), [true, true, false])
        rig.panels.toggle("C0TEST0001", item: item)
        rig.panels.toggle("C0TEST0002", item: item)
        rig.settle()
        rig.panels.savePick(item: item)
        await expectEqual(ended(task), PickedChannels([]))
    }

    // Once 20 are ticked, no other channel can be, and its line is off, while a ticked one can
    // still be unticked, which makes room again.
    @Test func theTwentyFirstChannelCantBeTicked() async throws {
        let rig = PickerRig()
        rig.slack.answer = .success((1...25).map { channel($0, String(format: "c%02d", $0)) })
        let (task, item) = try await rig.pick()
        await rig.panels.loadChannels(item: item)
        for number in 1...21 { rig.panels.toggle(String(format: "C0TEST%04d", number), item: item) }
        expectEqual(rig.panels.channelForm(for: item).ticked.count, 20)
        #expect(!rig.panels.channelForm(for: item).ticked.contains("C0TEST0021"))
        #expect(!rig.panels.canTickMore(item: item))

        let shown = ShownBlocks([], height: 1_200)
        defer { shown.close() }
        let pick = try #require(rig.shownPick)
        shown.show(
            ChannelPickerDetails(panels: rig.panels, item: item, pick: pick, style: pickerStyle()))
        await shown.render { shown.element("#c21") != nil }
        #expect(shown.element(ChannelPickerView.count(20)) != nil)
        expectEqual(shown.active("#c21"), false)
        expectEqual(shown.active("#c01"), true)

        rig.panels.toggle("C0TEST0001", item: item)
        rig.panels.toggle("C0TEST0021", item: item)
        expectEqual(rig.panels.channelForm(for: item).ticked.last, "C0TEST0021")
        await shown.render { shown.active("#c21") == true }
        rig.settle()
        rig.panels.cancelPick(item: item)
        #expect(await ended(task) == nil)
    }

    // The search keeps the channels whose names hold it, whatever the case, with a # in front or
    // spaces round it, and a gone channel by its id. A name shows cleaned and on one line.
    @Test func searchFiltersByName() async throws {
        let rig = PickerRig()
        rig.slack.answer = .success([
            channel(1, "general"), channel(2, "Engineering"), channel(3, "dev-eng"),
            channel(4, "news\nroom\u{202E}"), channel(5, "random"),
        ])
        let (task, item) = try await rig.pick(chosen: ["C0GONE0001"])
        await rig.panels.loadChannels(item: item)
        expectEqual(
            rig.labels(item),
            [
                "#C0GONE0001", "#dev-eng", "#Engineering", "#general", "#newsroom", "#random",
            ])
        rig.panels.setSearch("ENG", item: item)
        expectEqual(rig.labels(item), ["#dev-eng", "#Engineering"])
        rig.panels.setSearch(" #gin\n", item: item)
        expectEqual(rig.panels.channelForm(for: item).search, " #gin")
        expectEqual(rig.labels(item), ["#Engineering"])
        rig.panels.setSearch("gone", item: item)
        expectEqual(rig.labels(item), ["#C0GONE0001"])
        rig.panels.setSearch("nothing like it", item: item)
        #expect(rig.labels(item).isEmpty)

        rig.panels.setSearch("room", item: item)
        let shown = ShownBlocks([])
        defer { shown.close() }
        let pick = try #require(rig.shownPick)
        shown.show(
            ChannelPickerDetails(panels: rig.panels, item: item, pick: pick, style: pickerStyle()))
        await shown.render { shown.element("#newsroom") != nil }
        #expect(shown.element("#general") == nil)
        // The search field shows the search it filters by.
        #expect(shown.elements.contains { $0.value == "room" })
        #expect(shown.element(ChannelPickerView.count(1)) != nil)
        rig.settle()
        rig.panels.cancelPick(item: item)
        #expect(await ended(task) == nil)
    }

    // With Slack not connected the picker asks Slack nothing and offers Settings, and Save is
    // off. Slack answering that it isn't connected, or has signed Bifrost out, does the same.
    // Once Slack connects, the picker loads its list by itself.
    @Test func aPickerWithSlackDisconnectedOffersSettings() async throws {
        let rig = PickerRig()
        rig.slack.connected = false
        rig.slack.answer = .success([channel(1, "general")])
        let (task, item) = try await rig.pick()
        let shown = ShownBlocks([])
        defer { shown.close() }
        let pick = try #require(rig.shownPick)
        shown.show(
            ChannelPickerDetails(panels: rig.panels, item: item, pick: pick, style: pickerStyle()))
        await shown.render { shown.element(ChannelPickerView.notConnected) != nil }
        expectEqual(rig.slack.asks, 0)
        #expect(!rig.panels.canSave(item: item))
        #expect(try #require(shown.element(ChannelPickerView.openSettings)).press())
        expectEqual(rig.slack.settingsOpened, 1)
        expectEqual(rig.desk.current?.id, item)

        rig.slack.connected = true
        await shown.render { shown.element("#general") != nil }
        expectEqual(rig.slack.asks, 1)
        #expect(rig.panels.canSave(item: item))

        for problem in [SlackProblem.notConnected, .needsConnect] {
            rig.slack.answer = .failure(problem)
            await rig.panels.loadChannels(item: item)
            expectEqual(rig.panels.channelForm(for: item).list, .notConnected)
        }
        rig.settle()
        rig.panels.cancelPick(item: item)
        #expect(await ended(task) == nil)
    }

    // A list Slack didn't hand over says so and offers Try again, which loads it again.
    @Test func aFailedListOffersTryAgain() async throws {
        let rig = PickerRig()
        rig.slack.answer = .failure(.offline)
        let (task, item) = try await rig.pick()
        let shown = ShownBlocks([])
        defer { shown.close() }
        let pick = try #require(rig.shownPick)
        shown.show(
            ChannelPickerDetails(panels: rig.panels, item: item, pick: pick, style: pickerStyle()))
        await shown.render { shown.element(ChannelPickerView.failed) != nil }
        #expect(!rig.panels.canSave(item: item))
        for problem in [SlackProblem.rateLimited(.seconds(30)), .slack("internal_error")] {
            rig.slack.answer = .failure(problem)
            await rig.panels.loadChannels(item: item)
            expectEqual(rig.panels.channelForm(for: item).list, .failed)
        }
        rig.slack.answer = .success([channel(1, "general")])
        await shown.render { shown.element(ChannelPickerView.tryAgain) != nil }
        #expect(try #require(shown.element(ChannelPickerView.tryAgain)).press())
        await shown.render { shown.element("#general") != nil }
        expectEqual(rig.slack.asks, 4)
        rig.settle()
        rig.panels.cancelPick(item: item)
        #expect(await ended(task) == nil)
    }

    // The heading names the module with its id and source under it, and says what it can read.
    // The hint about how slowly Slack lets Bifrost's own app read shows only for that app, not
    // for the user's own.
    @Test func theBudgetHintShowsOnlyForBifrostsApp() async throws {
        for ownApp in [false, true] {
            let rig = PickerRig()
            let (task, item) = try await rig.pick(ownApp: ownApp)
            let shown = ShownBlocks([])
            defer { shown.close() }
            let pick = try #require(rig.shownPick)
            shown.show(
                ChannelPickerDetails(
                    panels: rig.panels, item: item, pick: pick, style: pickerStyle()))
            await shown.render { shown.element("Choose channels for Finder") != nil }
            #expect(shown.element("finder \u{00B7} ~/code/finder-module/dist") != nil)
            #expect(
                shown.element(
                    "Finder can read messages in the public channels you tick, and nothing else "
                        + "in Slack.") != nil)
            let hint =
                "Until Bifrost is on the Slack Marketplace, Slack lets it read one channel a "
                + "minute, so a few channels work best."
            expectEqual(ChannelPickerView.ownAppHint, hint)
            expectEqual((shown.element(hint) != nil), !ownApp)
            rig.settle()
            rig.panels.cancelPick(item: item)
            #expect(await ended(task) == nil)
        }
    }
}
