import AppKit
import BifrostLayout
import BifrostModuleHostCore
import BifrostTestSupport
import SwiftUI
import Testing

@testable import Heimdall

// The DiscussButton block. The hub tests run a module on the fake host that draws the button
// itself, so its batch passes the shadow tree on the way, and the button is drawn from the hub's
// own mirror with the Discuss sink a module panel gives it. The blocks' fixture can't see inside
// a ScrollView, so the panel's blocks are drawn without PanelContentView's, as in BlockViewTests.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")

private let ideaText = "The login tests fail about one run in ten, always on the same step."
private let notesText = "Seen on runs 4809 and 4812.\n\tBoth time out at the SSO step."

private let cards: [WireValue] = [
    .object(["label": .string("The idea"), "text": .string(ideaText)]),
    .object(["label": .string("Notes"), "text": .string(notesText)]),
]

// A batch that draws the main panel with one DiscussButton (2) holding the title and cards.
private let discussLine =
    #"{"ops":[["create",1,"Panel",{"id":"main"}],["create",2,"DiscussButton",{"cards":["#
    + #"{"label":"The idea","text":"The login tests fail about one run in ten, always on the "#
    + #"same step."},{"label":"Notes","text":"Seen on runs 4809 and 4812.\n\tBoth time out "#
    + #"at the SSO step."}],"title":"Flaky login tests"}],["append",1,2],["append",0,1]],"#
    + #""type":"batch"}"#

// The line the host gets when the title bar's Refresh is pressed.
private let refreshSignal = #"{"name":"refresh","type":"signal","value":null}"#

// The request the button's title and cards make.
private func flakyTests() throws -> DiscussRequest {
    try #require(
        DiscussRequest.parse(
            title: .string("Flaky login tests"), cards: .array(cards), limits: .standard))
}

// The module's main panel, wired as ModulePanelView wires it. The sink is made in the body, so
// the button redraws when the grant or the notice changes.
@MainActor
private struct WiredPanel: View {
    let hub: ModuleHub

    var body: some View {
        if let panel = hub.mirror(of: "ideas")?.panel("main") {
            BlockView(node: panel, depth: 1, limits: hub.limits)
                .environment(
                    \.moduleDiscuss, ModulePanelView.discussSink(hub: hub, module: "ideas"))
        }
    }
}

private extension ShownBlocks {
    // Whether the button with the label is on, or nil while it isn't drawn.
    func enabled(_ label: String) -> Bool? {
        guard let element = element(label) else { return nil }
        return element.object.isAccessibilityEnabled?()
    }
}

// The Discuss item the desk shows, if it shows one.
@MainActor
private func discussShown(_ core: HeimdallCore) -> DiscussAsk? {
    guard case .discuss(let ask)? = core.desk.current?.kind else { return nil }
    return ask
}

@MainActor
@Suite(
    "DiscussButton block", .serialized, .testTimeLimit, .waitsForCleanup,
    .tags(.window, .realProcess))
struct DiscussBlockTests {
    init() throws { try TestSandbox.require() }

    // Loads the module asking for discuss, allows it, opens its panel and waits until the
    // button is in the hub's mirror.
    private func start(_ rig: HubRig) async throws {
        let folder = try rig.moduleFolder("ideas", asks: [.discuss], code: "draw()")
        #expect(try await rig.loadAllowing(folder) == nil)
        rig.hub.panelOpened(mainPanel)
        rig.hub.panelShown(mainPanel, true)
        #expect(
            await rig.frames { rig.hub.mirror(of: "ideas")?.panel("main")?.children.count == 1 })
    }

    // The block shows the module's label, or Discuss when it gives none or an empty one, and a
    // press hands the sink the block's own title and cards. It's off when the module turns it
    // off, and everywhere off outside a module's panel, where the sink allows nothing.
    @Test func theLabelAndDisabledPropShow() async throws {
        let blocks: [ScreenOp] = [
            .create(
                2, .discussButton, ["title": .string("Flaky login tests"), "cards": .array(cards)]),
            .create(
                3, .discussButton, ["title": .string("Two"), "label": .string("Talk it over")]),
            .create(4, .discussButton, ["title": .string("Three"), "label": .string("")]),
            .create(
                5, .discussButton,
                ["title": .string("Four"), "label": .string("Off"), "disabled": .bool(true)]),
        ]
        let ops = panelHolding(blocks, top: [2, 3, 4, 5])
        let request = try flakyTests()
        let requests = Recorder<DiscussRequest>()
        let shown = ShownBlocks(ops)
        defer { shown.close() }
        let panel = try #require(shown.mirror.panel("main"))
        let sink = ModuleDiscussSink(allowed: true) { requests.record($0) }
        shown.show(
            BlockView(node: panel, depth: 1, limits: .standard).environment(\.moduleDiscuss, sink))
        await shown.render { shown.enabled("Off") == false }
        expectEqual(DiscussBlock.defaultLabel, "Discuss")
        let discuss = shown.elements.filter { $0.label == "Discuss" }
        expectEqual(discuss.count, 2)
        #expect(discuss.allSatisfy { $0.role == NSAccessibility.Role.button })
        expectEqual(shown.enabled("Talk it over"), true)
        // The fixture lists the elements in no set order, so both Discuss buttons are pressed,
        // and the press of the one that's off would make a third request.
        _ = try #require(shown.element("Off")).press()
        for element in discuss { #expect(element.press()) }
        await shown.render { requests.values.count == 2 }
        expectEqual(requests.values.count, 2)
        expectEqual(Set(requests.values.map(\.title)), ["Flaky login tests", "Three"])
        #expect(requests.values.contains(request))

        let outside = ShownBlocks(ops)
        defer { outside.close() }
        try outside.showPanel()
        await outside.render { outside.enabled("Talk it over") == false }
        expectEqual(outside.enabled("Off"), false)
    }

    // A press opens Heimdall's Discuss request with the block's title and cards, and the module
    // hears nothing of it.
    @Test func aPressOpensDiscussWithTheBlocksTitleAndCards() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([discussLine]))
        defer { rig.remove() }
        let (core, request) = (try rig.core, try flakyTests())
        try await start(rig)
        #expect(rig.hub.canDiscuss("ideas"))
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: rig.hub))
        await shown.render { shown.enabled("Discuss") == true }

        #expect(try #require(shown.element("Discuss")).press())
        #expect(await waitUntil { core.desk.current != nil })
        let ask = try #require(discussShown(core))
        let source = try #require(rig.hub.lists.modules.first).source
        let want = DiscussAsk(
            module: "ideas", moduleName: "Ideas", source: source, request: request)
        expectEqual(ask, want)
        // Lines reach the host in order, so once it has the refresh signal it would already have
        // any event the press sent.
        rig.hub.refresh("ideas")
        #expect(await waitUntil { rig.received(refreshSignal) })
        let events = try rig.fake.received().filter { $0.contains(#""type":"event""#) }
        #expect(events.isEmpty)
    }

    // The cooldown after a cancel is there to stop a module asking again, so the user's own
    // press opens the request again at once while the module's call is still refused. A press
    // while the desk shows something opens nothing.
    @Test func aPressSkipsTheCooldownButNotABusyDesk() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([discussLine]))
        defer { rig.remove() }
        let core = try rig.core
        try await start(rig)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: rig.hub))
        await shown.render { shown.enabled("Discuss") == true }
        #expect(try #require(shown.element("Discuss")).press())
        #expect(await waitUntil { discussShown(core) != nil })
        let first = try #require(core.desk.current)
        let ask = try #require(discussShown(core))
        core.desk.cancelDiscuss(item: first.id)
        #expect(core.desk.current == nil)

        // The rig's clock stands still, so the module's call is inside the cooldown.
        if case .failure(let refusal) = core.desk.discuss(ask) {
            expectEqual(refusal, .discussTooSoon)
        } else {
            Issue.record("The module's own request opened inside the cooldown")
        }
        #expect(try #require(shown.element("Discuss")).press())
        #expect(await waitUntil { core.desk.current != nil })
        let second = try #require(core.desk.current)
        #expect(second.id != first.id)
        expectEqual(second.kind, .discuss(ask))

        #expect(try #require(shown.element("Discuss")).press())
        expectEqual(core.desk.current, second)
        expectEqual(core.desk.held, 1)
    }

    // A press for a module that Developer mode off has stopped, or that's been removed, opens
    // nothing, even from a stale view whose sink still allows it.
    @Test func aPressAfterDeveloperModeOffOrRemoveOpensNothing() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([discussLine]))
        defer { rig.remove() }
        let (hub, core, request) = (rig.hub, try rig.core, try flakyTests())
        try await start(rig)
        let stale = ModulePanelView.discussSink(hub: hub, module: "ideas")
        #expect(stale.allowed)

        rig.calls.developerMode = false
        hub.setDeveloperMode(false)
        #expect(!hub.canDiscuss("ideas"))
        stale.discuss(request)
        #expect(core.desk.current == nil)

        rig.calls.developerMode = true
        hub.setDeveloperMode(true)
        #expect(await waitUntil { hub.canDiscuss("ideas") })
        hub.remove("ideas")
        #expect(!hub.canDiscuss("ideas"))
        stale.discuss(request)
        #expect(core.desk.current == nil)
    }

    // With the permission removed in Settings the button is drawn off and a press opens nothing,
    // and a press that gets past the button anyway, as one from a stale view would, is refused
    // by the hub. Once the user allows it again, the same button opens the request.
    @Test func aPressWithoutThePermissionOpensNothing() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([discussLine]))
        defer { rig.remove() }
        let (hub, core, request) = (rig.hub, try rig.core, try flakyTests())
        try await start(rig)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: hub))
        await shown.render { shown.enabled("Discuss") == true }

        core.setPermission(.discuss, on: false, module: "ideas")
        #expect(!hub.canDiscuss("ideas"))
        await shown.render { shown.enabled("Discuss") == false }
        _ = try #require(shown.element("Discuss")).press()
        ModulePanelView.discussSink(hub: hub, module: "ideas").discuss(request)
        #expect(core.desk.current == nil)

        // Turning it back on asks first, and the approval is the only item on the desk, so
        // nothing above opened a request in the meantime.
        let turnOn = core.setPermission(.discuss, on: true, module: "ideas")
        #expect(await waitUntil { core.desk.current != nil })
        let approval = try #require(core.desk.current)
        guard case .approval = approval.kind else {
            Issue.record("The desk shows \(approval)")
            return
        }
        expectEqual(core.desk.held, 1)
        core.desk.answer(true, item: approval.id)
        await ended(turnOn)
        await shown.render { shown.enabled("Discuss") == true }
        #expect(try #require(shown.element("Discuss")).press())
        #expect(await waitUntil { discussShown(core) != nil })
    }

    // Under a notice the module's last screen stays, but its button is off and a press of any
    // kind opens nothing.
    @Test func aPressUnderANoticeOpensNothing() async throws {
        let rig = try HubRig(afterCode: FakeModuleHost.lines([discussLine, HubRig.badLine]))
        defer { rig.remove() }
        let (hub, core, request) = (rig.hub, try rig.core, try flakyTests())
        try await start(rig)
        #expect(await waitUntil { hub.notice(of: "ideas") == .paused })
        #expect(!hub.canDiscuss("ideas"))
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(WiredPanel(hub: hub))
        await shown.render { shown.enabled("Discuss") == false }

        _ = try #require(shown.element("Discuss")).press()
        ModulePanelView.discussSink(hub: hub, module: "ideas").discuss(request)
        #expect(core.desk.current == nil)
        // The grant is still there, so the notice alone keeps the request shut.
        let module = try #require(hub.lists.modules.first)
        #expect(core.record("ideas").grants.has(.discuss, in: module.manifest))
    }
}
