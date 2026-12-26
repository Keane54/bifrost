import AppKit
import BifrostLayout
import BifrostLook
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import Heimdall

// The SourceLink block. The first test draws blocks from a mirror with a sink of its own, through
// the blocks' fixture, which can't see inside a ScrollView, so the panel's blocks are drawn
// without PanelContentView's. The others run a module on the fake host that draws the links
// itself, so its batch passes the shadow tree on the way, and the links are drawn from the hub's
// own mirror with the link sink a module panel gives them.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let readMore = "https://example.com/notes/1?from=ideas"
private let otherPage = "https://other.example/page"

// A batch that draws the main panel with two SourceLinks: Read more (2) to an allowed host and
// Elsewhere (3) to one that asks.
private let linksLine =
    #"{"ops":[["create",1,"Panel",{"id":"main"}],["create",2,"SourceLink",{"href":"#
    + #""\#(readMore)","label":"Read more"}],["create",3,"SourceLink",{"href":"#
    + #""\#(otherPage)","label":"Elsewhere"}],["append",1,2],["append",1,3],["append",0,1]],"#
    + #""type":"batch"}"#

// The line the host gets when the title bar's Refresh is pressed.
private let refreshSignal = #"{"name":"refresh","type":"signal","value":null}"#

private func web(_ text: String) throws -> URL {
    try #require(LinkRule.web(text))
}

// The module's main panel, wired as ModulePanelView wires it.
@MainActor
private struct WiredPanel: View {
    let hub: ModuleHub

    var body: some View {
        if let panel = hub.mirror(of: "ideas")?.panel("main") {
            BlockView(node: panel, depth: 1, limits: hub.limits)
                .environment(\.moduleLinks, ModulePanelView.linkSink(hub: hub, module: "ideas"))
        }
    }
}

private extension ShownBlocks {
    // Whether the link with the label is on, or nil while it isn't drawn.
    func enabled(_ label: String) -> Bool? {
        guard let element = element(label) else { return nil }
        return element.object.isAccessibilityEnabled?()
    }

    // The text of every tooltip drawn.
    var tooltips: [String] {
        var found: [String] = []
        var next: [NSView] = [host]
        while let view = next.popLast() {
            if let anchor = view as? TipAnchorView { found.append(anchor.text) }
            next += view.subviews
        }
        return found
    }
}

extension HubRig {
    // A module folder for ideas whose manifest asks for open-links with the hosts, or with no
    // list when there are none, as a manifest can't name an empty one, unless openLinks is
    // false, and for slack-read too when slackRead is true, and whose code draws the two links.
    fileprivate func linksModule(
        hosts: [String], openLinks: Bool = true, slackRead: Bool = false, sample: String? = nil
    ) throws -> URL {
        let folder = URL(filePath: self.folder.appending("ideas"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let list = hosts.map { #""\#($0)""# }.joined(separator: ",")
        let named = hosts.isEmpty ? "" : #""hosts":[\#(list)],"#
        var permissions: [String] = []
        if openLinks { permissions.append(#"{\#(named)"id":"open-links","reason":"To try it."}"#) }
        if slackRead { permissions.append(#"{"id":"slack-read","reason":"To try it."}"#) }
        let manifest =
            #"{"framework":1,"id":"ideas","name":"Ideas","panels":[{"id":"main","#
            + #""title":"Ideas"}],"permissions":[\#(permissions.joined(separator: ","))],"#
            + #""version":"1.0.0"}"#
        try Data(manifest.utf8).write(to: folder.appending(path: ModuleFolder.manifestName))
        try writeCode("draw()", in: folder)
        if let sample {
            try Data(sample.utf8).write(to: folder.appending(path: SampleData.fileName))
        }
        return folder
    }

    // Loads the module, allowing it, opens its panel and waits until both links are in the
    // hub's mirror.
    fileprivate func startLinks(_ folder: URL) async throws {
        #expect(try await loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        hub.panelShown(mainPanel, true)
        #expect(await frames { hub.mirror(of: "ideas")?.panel("main")?.children.count == 2 })
    }
}

@MainActor
@Suite(
    "SourceLink block", .serialized, .testTimeLimit, .waitsForCleanup,
    .tags(.window, .realProcess))
struct SourceLinkBlockTests {
    init() throws { try TestSandbox.require() }

    // The block shows the module's label, and its tooltip is the whole URL, or Open in Slack for
    // a Slack message. A press hands the sink the target, never an event to the module. It's off
    // when the sink doesn't allow its target, when the module turns it off, and everywhere off
    // outside a module's panel, where the sink allows nothing.
    @Test func theLabelTooltipAndOffShow() async throws {
        let slack = WireValue.object([
            "channel": .string("C0123ABCD"), "ts": .string("1733740000.000100"),
        ])
        let blocks: [ScreenOp] = [
            .create(2, .sourceLink, ["label": .string("Read more"), "href": .string(readMore)]),
            .create(3, .sourceLink, ["label": .string("Open thread"), "slack": slack]),
            .create(
                4, .sourceLink,
                [
                    "label": .string("Off"), "href": .string(readMore),
                    "disabled": .bool(true),
                ]),
            .create(5, .sourceLink, ["label": .string("Elsewhere"), "href": .string(otherPage)]),
        ]
        let ops = panelHolding(blocks, top: [2, 3, 4, 5])
        let opened = Recorder<SourceLinkTarget>()
        let refused = try web(otherPage)
        let sink = ModuleLinkSink(
            allowed: { $0 != .web(refused) }, open: { opened.record($0) })
        let shown = ShownBlocks(ops)
        defer { shown.close() }
        let panel = try #require(shown.mirror.panel("main"))
        shown.show(
            BlockView(node: panel, depth: 1, limits: .standard).environment(\.moduleLinks, sink))
        await shown.render { shown.enabled("Off") == false }
        expectEqual(shown.enabled("Read more"), true)
        expectEqual(shown.enabled("Open thread"), true)
        expectEqual(shown.enabled("Elsewhere"), false)
        expectEqual(SourceLinkBlock.openInSlack, "Open in Slack")
        expectEqual(Set(shown.tooltips), [readMore, "Open in Slack", otherPage])

        for label in ["Off", "Elsewhere", "Read more", "Open thread"] {
            _ = try #require(shown.element(label)).press()
        }
        await shown.render { opened.values.count == 2 }
        expectEqual(
            opened.values,
            [
                .web(try web(readMore)),
                .slack(channel: "C0123ABCD", ts: "1733740000.000100", thread: nil),
            ])
        #expect(shown.events.isEmpty)

        let outside = ShownBlocks(ops)
        defer { outside.close() }
        try outside.showPanel()
        await outside.render { outside.enabled("Read more") == false }
        expectEqual(outside.enabled("Open thread"), false)
    }

    // A press of a link to an allowed host opens it straight away and the module hears nothing
    // of it, and a press of any other puts the confirm on Heimdall's panel.
    @Test func aPressNeverReachesTheModule() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([linksLine]))
        defer { rig.remove() }
        let core = try rig.core
        try await rig.startLinks(try rig.linksModule(hosts: ["example.com"]))
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: rig.hub))
        await shown.render { shown.enabled("Read more") == true }
        expectEqual(shown.enabled("Elsewhere"), true)

        let allowed = try web(readMore)
        #expect(try #require(shown.element("Read more")).press())
        #expect(await waitUntil { rig.links.opened.values == [allowed] })
        #expect(core.desk.current == nil)
        #expect(try #require(shown.element("Elsewhere")).press())
        #expect(await waitUntil { core.desk.current != nil })
        guard case .link(let ask)? = core.desk.current?.kind else {
            Issue.record("The desk shows \(String(describing: core.desk.current))")
            return
        }
        expectEqual(ask.url, (try web(otherPage)))
        expectEqual(ask.module, "ideas")
        // Lines reach the host in order, so once it has the refresh signal it would already have
        // any event a press sent.
        rig.hub.refresh("ideas")
        #expect(await waitUntil { rig.received(refreshSignal) })
        let events = try rig.fake.received().filter { $0.contains(#""type":"event""#) }
        #expect(events.isEmpty)
    }

    // A press of a link that asks, while the desk shows something else, puts nothing on it and
    // asks nothing, as a DiscussButton's press does.
    @Test func aPressWhileTheDeskIsBusyDoesNothing() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([linksLine]))
        defer { rig.remove() }
        let core = try rig.core
        try await rig.startLinks(try rig.linksModule(hosts: []))
        let request = try #require(
            DiscussRequest.parse(title: .string("Look"), cards: nil, limits: .standard))
        let discuss = DiscussAsk(
            module: "other", moduleName: "Other", source: "/tmp/other", request: request)
        guard case .success = core.desk.discuss(discuss) else {
            Issue.record("The Discuss request didn't go on the desk")
            return
        }
        let busy = try #require(core.desk.current)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: rig.hub))
        await shown.render { shown.enabled("Elsewhere") == true }
        #expect(try #require(shown.element("Elsewhere")).press())
        await shown.render { true }
        expectEqual(core.desk.current, busy)
        expectEqual(core.desk.held, 1)
        #expect(rig.links.opened.values.isEmpty)
        #expect(!rig.log.values.contains { $0.contains("asked to open a link") })
    }

    // A link to a direct or a group message is drawn off, as a channel the user didn't choose is,
    // and a press of one opens nothing. The module keeps running.
    @Test func aLinkToADirectMessageIsOff() async throws {
        let ref = { (id: String) in #"{"channel":"\#(id)","ts":"1733740000.000100"}"# }
        let line =
            #"{"ops":[["create",1,"Panel",{"id":"main"}],["create",2,"SourceLink",{"slack":"#
            + #"\#(ref("D0123ABCD")),"label":"Direct"}],["create",3,"SourceLink",{"slack":"#
            + #"\#(ref("G0123ABCD")),"label":"Group"}],["append",1,2],["append",1,3],"#
            + #"["append",0,1]],"type":"batch"}"#
        let rig = try HubRig(afterCode: FakeModuleHost.lines([line]))
        defer { rig.remove() }
        let core = try rig.core
        try await rig.startLinks(try rig.linksModule(hosts: ["example.com"]))
        #expect(rig.hub.notice(of: "ideas") == nil)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: rig.hub))
        await shown.render { shown.enabled("Direct") == false }
        expectEqual(shown.enabled("Group"), false)
        for (label, id) in [("Direct", "D0123ABCD"), ("Group", "G0123ABCD")] {
            _ = shown.element(label)?.press()
            let target = SourceLinkTarget.slack(
                channel: id, ts: "1733740000.000100", thread: nil)
            #expect(!rig.hub.canOpenLink(target, from: "ideas"))
            rig.hub.openLink(target, from: "ideas")
        }
        await core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(core.desk.current == nil)
    }

    // In sample mode a press opens nothing and asks nothing: it only writes its line in the
    // Event log, naming the host. A Slack message needs a channel the sample file lists, and one
    // that could be chosen, so a direct message in the file has its link off.
    @Test func aSampleModePressOnlyLogs() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([linksLine]))
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let sample =
            #"{"version":1,"calls":{"slack.channels":[{"id":"C0123ABCD","name":"general"},"#
            + #"{"id":"D0123ABCD","name":"direct"}]}}"#
        let folder = try rig.linksModule(hosts: ["example.com"], slackRead: true, sample: sample)
        #expect(try await rig.loadAllowing(folder) == nil)
        // The Allow of slack-read with no channels chosen puts the picker up, which the user
        // cancels.
        if case .channels? = core.desk.current?.kind {
            core.desk.answerPick(nil, item: try #require(core.desk.current?.id))
        }
        hub.dev.setSampleData(true, for: "ideas")
        hub.panelOpened(mainPanel)
        hub.panelShown(mainPanel, true)
        #expect(await rig.frames { hub.mirror(of: "ideas")?.panel("main")?.children.count == 2 })
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: hub))
        await shown.render { shown.enabled("Elsewhere") == true }
        #expect(try #require(shown.element("Read more")).press())
        #expect(try #require(shown.element("Elsewhere")).press())
        let message = SourceLinkTarget.slack(
            channel: "C0123ABCD", ts: "1733740000.000100", thread: nil)
        let elsewhere = SourceLinkTarget.slack(
            channel: "C0FFFFFFF", ts: "1733740000.000100", thread: nil)
        let direct = SourceLinkTarget.slack(
            channel: "D0123ABCD", ts: "1733740000.000100", thread: nil)
        #expect(hub.canOpenLink(message, from: "ideas"))
        for target in [elsewhere, direct] {
            #expect(!hub.canOpenLink(target, from: "ideas"))
            hub.openLink(target, from: "ideas")
        }
        hub.openLink(message, from: "ideas")
        #expect(
            await waitUntil {
                rig.log.values.filter { $0.hasPrefix("ideas: Sample data: a link") } == [
                    "ideas: Sample data: a link to example.com.",
                    "ideas: Sample data: a link to other.example.",
                    "ideas: Sample data: a link to slack.com.",
                ]
            })
        await core.waitForWrites()
        #expect(core.desk.current == nil)
        #expect(rig.links.opened.values.isEmpty)
        #expect(!rig.links.seen.values.contains("openInBrowser"))
    }

    // In sample mode a link is on or off as a real run would draw it, by what the manifest asks
    // for: a module that asks for neither open-links nor slack-read has every link off, and a
    // press of one writes nothing.
    @Test func aSampleModeLinkFollowsTheManifest() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([linksLine]))
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let sample =
            #"{"version":1,"calls":{"slack.channels":[{"id":"C0123ABCD","name":"general"}]}}"#
        let folder = try rig.linksModule(hosts: [], openLinks: false, sample: sample)
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.dev.setSampleData(true, for: "ideas")
        hub.panelOpened(mainPanel)
        hub.panelShown(mainPanel, true)
        #expect(await rig.frames { hub.mirror(of: "ideas")?.panel("main")?.children.count == 2 })
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: hub))
        await shown.render { shown.enabled("Read more") == false }
        expectEqual(shown.enabled("Elsewhere"), false)
        let message = SourceLinkTarget.slack(
            channel: "C0123ABCD", ts: "1733740000.000100", thread: nil)
        #expect(!hub.canOpenLink(message, from: "ideas"))
        _ = try #require(shown.element("Read more")).press()
        hub.openLink(.web(try web(readMore)), from: "ideas")
        hub.openLink(message, from: "ideas")
        await core.waitForWrites()
        #expect(!rig.log.values.contains { $0.contains("Sample data: a link") })
        #expect(core.desk.current == nil)
    }

    // Under a notice the module's last screen stays, but its links are off and a press of any
    // kind opens nothing, and so does one after Developer mode goes off or the module's removed.
    @Test func aPressUnderANoticeOrAfterARemoveOpensNothing() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([linksLine, HubRig.badLine]))
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        try await rig.startLinks(try rig.linksModule(hosts: ["example.com"]))
        #expect(await waitUntil { hub.notice(of: "ideas") == .paused })
        let target = SourceLinkTarget.web(try web(readMore))
        #expect(!hub.canOpenLink(target, from: "ideas"))
        let stale = ModulePanelView.linkSink(hub: hub, module: "ideas")
        stale.open(target)
        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        stale.open(target)
        hub.remove("ideas")
        stale.open(target)
        await core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(core.desk.current == nil)
    }
}
