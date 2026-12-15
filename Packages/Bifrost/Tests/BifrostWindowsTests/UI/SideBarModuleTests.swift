import AppKit
import BifrostFoundation
import BifrostSettings
import BifrostTestSupport
import Observation
import SwiftUI
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

private let notesMain = PanelID.module(id: "notes", panel: "main")
private let notesInbox = PanelID.module(id: "notes", panel: "inbox")
private let notesArchive = PanelID.module(id: "notes", panel: "archive")
private let ideasMain = PanelID.module(id: "ideas", panel: "main")

// A module panel's button as the shell hands it over, with the tip made from the panel's title
// and the module's name.
private func button(
    _ panel: PanelID, _ title: String, of module: String, icon: String, dev: Bool = false
) -> SideBarModulePanel {
    SideBarModulePanel(
        panel: panel, tip: SideBarModulePanel.tip(title: title, module: module), icon: icon,
        dev: dev)
}

// An installed Notes module with three panels, the first with the module's own name, then a dev
// Ideas module whose panel names no icon, so the shell hands over the puzzle.
private let notes = [
    button(notesMain, "Notes", of: "Notes", icon: "list"),
    button(notesInbox, "Inbox", of: "Notes", icon: "eye"),
    button(notesArchive, "Archive", of: "Notes", icon: "activity"),
]
private let ideas = [button(ideasMain, "Ideas", of: "Ideas", icon: "puzzle", dev: true)]

// The list the side bar reads, observed, as the hub's module list is.
@MainActor
@Observable
private final class ModuleList {
    var panels: [SideBarModulePanel] = []
}

// A part that gives each module panel the icon its manifest would, by panel, as ModulePanels
// does, and makes no body.
@MainActor
private final class IconPart: PanelBodiesPart {
    var icons: [PanelID: String] = [:]

    func body(for panel: PanelID) -> NSView? { nil }
    func title(for panel: PanelID) -> String? { panel.kind == .module ? "Inbox" : nil }
    func icon(for panel: PanelID) -> String? { icons[panel] }
    func releaseBody(for panel: PanelID) {}
}

// Module panels on the side bar (user decision, 2026-12-07): one button for each, after
// Performance and a separator, in the order the shell gives, with the icon from the manifest and
// a tooltip that names the module when the panel's title doesn't. A minimised module frame shows
// the same icon.
@MainActor
@Suite("side bar, module panels", .serialized, .testTimeLimit, .tags(.window))
struct SideBarModuleTests {
    // A layout model and a side bar model with a store in a new folder, the module list, and the
    // bodies with the icon part.
    @MainActor
    private final class Parts {
        let folder: TemporaryFolder
        let model = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1200, h: 800)))
        let store: UIStateStore
        let sideBar: SideBarModel
        let list = ModuleList()
        let part = IconPart()
        let bodies: PanelBodiesHub
        let view: SideBarView

        init() async throws {
            folder = try TemporaryFolder()
            store = await UIStateStore.open(
                file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
                log: Recorder<StoreEvent>())
            sideBar = SideBarModel(layout: model, store: store)
            let list = list
            sideBar.modulePanels = { list.panels }
            bodies = PanelBodiesHub(parts: [part], look: PanelLook(), rows: { [] })
            view = SideBarView(model: sideBar, bodies: bodies)
        }

        // Opens the panel and minimises its frame.
        func minimise(_ panel: PanelID) throws {
            model.apply(.open(panel))
            let frame = try #require(model.layout.frame(of: panel))
            model.apply(.minimise(frame.id))
        }

        deinit { folder.remove() }
    }

    // The side bar in a hosting view in a window tall enough for every button, never ordered
    // front. With a label set, the bar gets an action runner whose settings hold it, so the
    // global buttons draw that set's labels.
    @MainActor
    private final class Shown {
        let parts: Parts
        let window: NSWindow
        let host: NSHostingView<SideBarView>
        private let harness: ActionsHarness?

        init(labels: LabelSet? = nil) async throws {
            UITestApp.prepare()
            parts = try await Parts()
            if let labels {
                let harness = try await ActionsHarness()
                harness.values.settings.labels = labels
                parts.sideBar.runner = harness.runner
                self.harness = harness
            } else {
                harness = nil
            }
            host = NSHostingView(rootView: parts.view)
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 40, height: 1000),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
        }

        // The tooltip anchors, from the top of the side bar to the bottom.
        var tips: [TipAnchorView] {
            host.layoutSubtreeIfNeeded()
            var all: [TipAnchorView] = []
            var next: [NSView] = [host]
            while let view = next.popLast() {
                if let anchor = view as? TipAnchorView { all.append(anchor) }
                next += view.subviews
            }
            return all.sorted { rect(of: $0).maxY > rect(of: $1).maxY }
        }

        // The anchor of the button with the tip.
        func tip(_ text: String) throws -> TipAnchorView {
            try #require(tips.first { $0.text == text })
        }

        func rect(of view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }

        // The space between the bottom of the upper button and the top of the lower one.
        func gap(_ upper: String, _ lower: String) throws -> CGFloat {
            rect(of: try tip(upper)).minY - rect(of: try tip(lower)).maxY
        }

        func close() { window.close() }
    }

    // The tips of the buttons the side bar always has, in order, around where the module group
    // goes.
    private static let before = [
        "Overview", "New Overview", "Selected Item", "Watchlist", "Event log", "Usage HUD",
        "Service status", "Reviews", "Daily update", "Performance",
    ]
    private static let after = ["New session", "Resume all", "Layouts", "Settings"]

    // The two lines between groups: a gap of 4, the separator of 1 inside 4 above and below, and
    // a gap of 4, all at the scale 100.
    private static let separated = 17.0
    // Between the installed modules' buttons and the dev ones': the gap of 4, a clear 4 and the
    // gap of 4 after it.
    private static let devGap = 12.0

    // Every module panel has a button, in the order the shell gives (installed modules first,
    // each module's panels in its manifest's order), after Performance and a separator, with the
    // separator the global buttons have after it. Each has its manifest's icon, and its tip as
    // its name for VoiceOver, in the panel buttons' style.
    @Test func theSideBarListsEveryModulePanelInOrder() async throws {
        let shown = try await Shown()
        defer { shown.close() }
        let parts = shown.parts
        #expect(parts.view.moduleButtons.isEmpty)
        #expect(shown.tips.map(\.text) == Self.before + Self.after)
        #expect(abs(try shown.gap("Performance", "New session") - Self.separated) <= 0.5)

        parts.list.panels = notes + ideas
        let buttons = parts.view.moduleButtons
        #expect(
            buttons.map(\.id) == [
                "module:notes:main", "module:notes:inbox", "module:notes:archive",
                "module:ideas:main",
            ])
        #expect(buttons.map(\.icon) == [.list, .eye, .activity, .puzzle])
        let tips = ["Notes", "Notes: Inbox", "Notes: Archive", "Ideas"]
        #expect(buttons.map(\.tip) == tips)
        #expect(buttons.map(\.label) == tips)
        #expect(buttons.allSatisfy { $0.dot == nil && !$0.disabled && $0.iconSize == 16 })
        #expect(await waitUntil { shown.tips.map(\.text) == Self.before + tips + Self.after })
        #expect(shown.tips.allSatisfy { $0.side == .right })
        #expect(abs(try shown.gap("Performance", "Notes") - Self.separated) <= 0.5)
        #expect(abs(try shown.gap("Notes", "Notes: Inbox") - 4) <= 0.5)
        #expect(abs(try shown.gap("Notes: Archive", "Ideas") - Self.devGap) <= 0.5)
        #expect(abs(try shown.gap("Ideas", "New session") - Self.separated) <= 0.5)
        for tip in tips {
            let rect = shown.rect(of: try shown.tip(tip))
            #expect(abs(rect.width - 32) <= 0.5 && abs(rect.height - 32) <= 0.5, "\(tip)")
        }
    }

    // M8: every label the bar draws is in BuiltInNames.sideBar, and the list holds nothing the
    // bar doesn't draw, so no module can take a built-in button's name and a new button can't be
    // left off the list. The bar is drawn with each label set, and the list is the plain bar in
    // its order, then what the Space labels draw that the plain ones don't. The tips are read
    // from the drawn bar, so a button added to the view shows up here even when nothing else
    // names it, and an off button's reason on a tip's second line isn't part of its name.
    @Test func theSideBarUsesTheList() async throws {
        var tips: [String] = []
        var labels: [String] = []
        for set in LabelSet.allCases {
            let shown = try await Shown(labels: set)
            defer { shown.close() }
            let drawn = shown.tips.map { String($0.text.prefix { $0 != "\n" }) }
            #expect(drawn.count == 14, "\(set)")
            tips += drawn.filter { !tips.contains($0) }
            let view = shown.parts.view
            let buttons =
                [view.overviewButton, view.newOverviewButton, view.selectedItemButton]
                + view.panelButtons + view.globalButtons
                + [view.layoutsButton, view.settingsButton]
            labels += buttons.map(\.label).filter { !labels.contains($0) }
        }
        #expect(tips == BuiltInNames.sideBar)
        #expect(labels == BuiltInNames.sideBar)
        #expect(tips.suffix(2) == [BuiltInNames.launch, BuiltInNames.reactivateAll])
    }

    // The small gap sits only between an installed module's buttons and a dev module's, as the
    // mockup draws it, so a list of one kind keeps the gap of 4 throughout, and the group is tall
    // enough for the gap, so nothing scrolls.
    @Test func aGapSetsTheDevModulesApart() async throws {
        let shown = try await Shown()
        defer { shown.close() }
        let parts = shown.parts
        let later = button(notesMain, "Notes", of: "Notes", icon: "list", dev: true)
        parts.list.panels = ideas + [later]
        #expect(parts.view.moduleGapBefore == nil)
        let tips = Self.before + ["Ideas", "Notes"] + Self.after
        #expect(await waitUntil { shown.tips.map(\.text) == tips })
        #expect(abs(try shown.gap("Ideas", "Notes") - 4) <= 0.5)

        parts.list.panels = notes + ideas
        #expect(parts.view.moduleGapBefore == ideasMain.text)
        #expect(await waitUntil { shown.tips.count == Self.before.count + 4 + Self.after.count })
        #expect(abs(try shown.gap("Notes: Archive", "Ideas") - Self.devGap) <= 0.5)
        #expect(abs(try shown.gap("Performance", "Notes") - Self.separated) <= 0.5)
        #expect(abs(try shown.gap("Ideas", "New session") - Self.separated) <= 0.5)

        parts.list.panels = notes
        #expect(parts.view.moduleGapBefore == nil)
    }

    // A module that leaves the list, by a Remove or Developer mode going off, takes its buttons
    // with it, and with no module left the group and its separator go.
    @Test func aModuleThatLeavesTheListLosesItsButtons() async throws {
        let shown = try await Shown()
        defer { shown.close() }
        let parts = shown.parts
        parts.list.panels = notes + ideas
        #expect(await waitUntil { shown.tips.count == Self.before.count + 4 + Self.after.count })

        parts.list.panels = ideas
        #expect(parts.view.moduleButtons.map(\.tip) == ["Ideas"])
        #expect(await waitUntil { shown.tips.map(\.text) == Self.before + ["Ideas"] + Self.after })

        parts.list.panels = []
        #expect(parts.view.moduleButtons.isEmpty)
        #expect(await waitUntil { shown.tips.map(\.text) == Self.before + Self.after })
        #expect(abs(try shown.gap("Performance", "New session") - Self.separated) <= 0.5)
    }

    // A button opens its panel, brings it to the front when it's open, and brings back its
    // minimised frame, as the panel buttons do.
    @Test func aButtonOpensItsPanel() async throws {
        let parts = try await Parts()
        parts.list.panels = notes + ideas
        let buttons = parts.view.moduleButtons
        buttons[1].action()
        #expect(parts.model.layout.topFrame?.active == notesInbox)
        buttons[3].action()
        #expect(parts.model.layout.topFrame?.active == ideasMain)
        buttons[1].action()
        #expect(parts.model.layout.topFrame?.active == notesInbox)
        #expect(parts.model.layout.frames.count == 2)
        let inbox = try #require(parts.model.layout.frame(of: notesInbox))
        parts.model.apply(.minimise(inbox.id))
        buttons[1].action()
        #expect(parts.model.layout.topFrame?.id == inbox.id)
        #expect(parts.model.layout.topFrame?.minimised == false)
        #expect(parts.model.layout.frames.count == 2)
    }

    // The tip is the panel's title when it's the module's name too, and the module's name and the
    // title otherwise, so two modules' panels with one title can be told apart. Any difference
    // counts, even one of case.
    @Test func theTipNamesTheModuleWhenTheTitleDiffers() async throws {
        #expect(SideBarModulePanel.tip(title: "Notes", module: "Notes") == "Notes")
        #expect(SideBarModulePanel.tip(title: "Inbox", module: "Notes") == "Notes: Inbox")
        #expect(SideBarModulePanel.tip(title: "notes", module: "Notes") == "Notes: notes")
        let parts = try await Parts()
        parts.list.panels = notes
        let tips = parts.view.moduleButtons.map(\.tip)
        #expect(tips == ["Notes", "Notes: Inbox", "Notes: Archive"])
    }

    // A module panel's button has the icon its manifest names, and so does its minimised frame's
    // button, which reads it from the panel's part through the panel bodies.
    @Test func aModulePanelHasItsManifestIcon() async throws {
        let parts = try await Parts()
        parts.list.panels = notes
        #expect(parts.view.moduleButtons[1].icon == .eye)
        parts.part.icons = [notesInbox: "eye"]
        #expect(parts.bodies.icon(for: notesInbox) == "eye")
        try parts.minimise(notesInbox)
        let minimised = try #require(parts.view.minimisedButtons.first)
        #expect(minimised.icon == .eye)
        #expect(minimised.tip == "Inbox")
        #expect(parts.view.icon(of: notesInbox) == .eye)
    }

    // A panel whose part gives no icon, or a name that isn't one of Bifrost's icons, shows the
    // icon of its kind, which for a module panel is the puzzle, and so does a module button
    // handed a name Bifrost doesn't have. A built-in panel keeps its own icon.
    @Test func aPanelWithNoIconShowsThePuzzle() async throws {
        let parts = try await Parts()
        try parts.minimise(notesMain)
        try parts.minimise(.settings)
        parts.part.icons = [ideasMain: "rocket"]
        try parts.minimise(ideasMain)
        #expect(parts.view.minimisedButtons.map(\.icon) == [.puzzle, .settings, .puzzle])
        parts.list.panels = [
            SideBarModulePanel(panel: ideasMain, tip: "Ideas", icon: "rocket")
        ]
        #expect(parts.view.moduleButtons.map(\.icon) == [.puzzle])
    }
}
