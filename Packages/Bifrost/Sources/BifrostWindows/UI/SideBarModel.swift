import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import Observation

// The state of the side bar and of the Layouts popover (docs/behaviour/windows.md, "The side bar
// and layouts"): the Overview button, the New Overview button, the panel buttons (Selected Item,
// Watchlist, Event log, Usage HUD, Service status, Reviews with its dot, Daily update with its
// marker and Performance with the dot of its level), a button for each module panel, the global
// buttons (New session and Resume all), the minimised frames, the named layouts and the Settings
// button with its warning dot. The named layouts are in the UI state store, and this model is
// their only writer.

// One module panel's button on the side bar: the panel it opens, the tooltip, which is also the
// button's name for VoiceOver, the icon, an IconName raw value from the module's manifest, and
// whether it's a dev module's. The shell makes one for each panel of each listed module,
// installed modules first, each module's panels in its manifest's order (user decision,
// 2026-12-07), and a small gap sits between the installed modules' buttons and the dev ones', as
// the mockup draws it.
package struct SideBarModulePanel: Equatable, Sendable {
    package let panel: PanelID
    package let tip: String
    package let icon: String
    package let dev: Bool

    package init(panel: PanelID, tip: String, icon: String, dev: Bool = false) {
        self.panel = panel
        self.tip = tip
        self.icon = icon
        self.dev = dev
    }

    // The tooltip of a module panel's button: the panel's title, or the module's name and the
    // title when they differ, so two modules' panels with one title can be told apart. The texts
    // the user approved with the mockup on 2026-12-07.
    package static func tip(title: String, module: String) -> String {
        title == module ? title : "\(module): \(title)"
    }
}

// A dot of a side bar button in a colour: its text for the tooltip and its colour. The default
// colour is the strong text colour.
package struct SideBarDot: Sendable, Equatable {
    package var text: String
    package var colour: TokenColour

    package init(text: String, colour: TokenColour = ThemeTokens.textStrong) {
        self.text = text
        self.colour = colour
    }
}

// What the Layouts popover asks before it does it, with the name of the layout.
package enum LayoutQuestion: Equatable, Sendable {
    case replace(String), delete(String)
}

@MainActor
@Observable
public final class SideBarModel {
    private let layout: WindowLayoutModel
    private let store: UIStateStore
    // The runner of the session actions. The global buttons run through it. With no runner, they
    // are off.
    package var runner: ActionRunner?

    // The names of the saved layouts, in the order of the file. The store is observable, so a
    // view that reads the names follows each change.
    package var layoutNames: [String] { store.state.layouts.map(\.name) }
    // True while the Layouts popover shows. Its question goes with it.
    package var popoverOpen = false {
        didSet { layoutQuestion = nil }
    }
    package private(set) var layoutQuestion: LayoutQuestion?
    // The arrangement from before the last load, until the app quits.
    package private(set) var previousLayout: LayoutSnapshot?
    // Each request for the focus of the name field adds one (Cmd+Option+S).
    package var popoverFocusRequest = 0
    // The Interface scale in percent and the panel transparency in percent. The side bar scales
    // as the canvas does, and a hover shows the panel colour.
    public var interfaceScale = 100
    public var panelTransparency = 15
    // The dot of the button of a panel, or nil for no dot. The shell gives the dots at the init:
    // Settings while Live details or Claude Code has a warning, Reviews while a pull request
    // waits for the user, Daily update while its marker shows, and Performance while the level
    // of Bifrost's health is Warning or Problem. It reads observed values, so a view that calls
    // it in its body follows each change. The default shows no dot.
    @ObservationIgnored package let dot: @MainActor (PanelID) -> SideBarDot?
    // The module panels the side bar has a button for, in order. The shell sets it to read the
    // module list, which is observed, so the buttons follow each install, Load and Remove. The
    // default is none, as a build with no module host has.
    @ObservationIgnored package var modulePanels: @MainActor () -> [SideBarModulePanel] = { [] }

    // True while the Reviews button opens the review window and not the panel, how the window
    // opens, and the menu of a right-click on the button. The shell sets them.
    @ObservationIgnored package var opensReviewWindow: @MainActor () -> Bool = { false }
    @ObservationIgnored package var openReviewWindow: @MainActor () -> Void = {}
    @ObservationIgnored package var menu: BifrostMenu?
    // Where the Reviews button is, for the right-click.
    @ObservationIgnored let reviewsAnchor = AnchorBox()

    // The init is package: a dot is a package type.
    package init(
        layout: WindowLayoutModel, store: UIStateStore,
        dot: @escaping @MainActor (PanelID) -> SideBarDot? = { _ in nil }
    ) {
        self.layout = layout
        self.store = store
        self.dot = dot
    }

    // The minimised frames, in z-order: the first is at the bottom.
    package var minimised: [LayoutFrame] { layout.layout.frames.filter(\.minimised) }

    var metrics: CanvasMetrics { CanvasMetrics(interfaceScale: interfaceScale) }

    // The Overview button: the top Overview, else a new overview:1.
    package func openOverview() {
        layout.apply(.open(Self.topOverview(layout.layout.frames) ?? .overview(1)))
    }

    // The lowest overview:<n> that is in no frame, from 1 to 99 (PanelID.overviewNumbers). A
    // minimised frame and a back tab count as a frame. nil when each number has a frame.
    package var freeOverview: PanelID? {
        let layout = layout.layout
        return PanelID.overviewNumbers.lazy.map(PanelID.overview)
            .first { layout.frame(of: $0) == nil }
    }

    // The New Overview button opens the free Overview. With no free number, it does nothing.
    package func openNewOverview() {
        guard let panel = freeOverview else { return }
        layout.apply(.open(panel))
    }

    // A panel button opens its panel, or brings it to the front. A minimised frame of the panel
    // comes back.
    package func open(_ panel: PanelID) {
        layout.apply(.open(panel))
    }

    // The Reviews button opens the window or the panel, as Settings says.
    package func openReviews() { openReviews(inWindow: opensReviewWindow()) }

    private func openReviews(inWindow: Bool) {
        if inWindow { openReviewWindow() } else { open(.reviews) }
    }

    // The menu of a right-click on the Reviews button has the one that a click doesn't open.
    func showReviewsMenu(at point: NSPoint, in window: NSWindow) {
        let inWindow = !opensReviewWindow()
        let label = inWindow ? ReviewWindowText.openInWindow : ReviewWindowText.openAsPanel
        menu?.show(
            [.item(MenuItemSpec(id: "open-other", label: label))], width: nil, at: .point(point),
            in: window, outsidePress: .closesOnly,
            onChoose: { [weak self] _ in self?.openReviews(inWindow: inWindow) },
            onField: { _, _ in }, onClose: {})
    }

    // The Settings button opens Settings, or brings it to the front.
    package func openSettings() {
        layout.apply(.open(.settings))
    }

    // The state of a global button, from the action model. With no runner, or while a dialog
    // shows, the button is off with no reason. The dialog layer covers only the canvas, so the
    // side bar must not start an action under a dialog.
    package func globalState(_ id: GlobalActionID) -> ActionState {
        guard let runner, !runner.dialogs.isOpen else {
            return ActionState(enabled: false, reason: nil)
        }
        return ActionModel.globalState(id, runner.globalContext)
    }

    // A click on a global button. It does nothing while a dialog shows, and the runner does
    // nothing for an action that is off.
    package func runGlobal(_ id: GlobalActionID) {
        guard let runner, !runner.dialogs.isOpen else { return }
        runner.runGlobal(id)
    }

    package func restore(_ frame: FrameID) {
        layout.apply(.restore(frame))
    }

    // Save the current layout with the name. A name of 1 to 40 characters after the trim gets
    // the layout. A new name needs a free place in the list of 20.
    package func saveLayout(_ name: String) -> LayoutSaveResult {
        let snapshot = layout.layout.snapshot
        var result = LayoutSaveResult.saved
        store.change { result = $0.saveLayout(name, snapshot) }
        return result
    }

    // Save from the popover. A name that a layout has asks first, and the same call again
    // replaces that layout. nil while it asks.
    package func askToSave(_ name: String) -> LayoutSaveResult? {
        let trimmed = name.trimmed()
        if layoutNames.contains(trimmed), layoutQuestion != .replace(trimmed) {
            layoutQuestion = .replace(trimmed)
            return nil
        }
        layoutQuestion = nil
        return saveLayout(name)
    }

    package func askToDelete(_ name: String) { layoutQuestion = .delete(name) }

    package func dropLayoutQuestion() { layoutQuestion = nil }

    // Load the layout with the name. A name that is not in the list changes nothing.
    package func loadLayout(_ name: String) {
        guard let item = store.state.layouts.first(where: { $0.name == name }) else { return }
        load(item.snapshot)
    }

    // Go back to the arrangement from before the last load. A second call swaps them again.
    package func loadPreviousLayout() {
        if let previousLayout { load(previousLayout) }
    }

    private func load(_ snapshot: LayoutSnapshot) {
        layoutQuestion = nil
        let before = layout.layout.snapshot
        layout.apply(.load(snapshot))
        // Loading the same layout again, or any while Fixed has the window, replaces nothing.
        if layout.layout.snapshot != before { previousLayout = before }
    }

    package func deleteLayout(_ name: String) {
        layoutQuestion = nil
        store.change { $0.deleteLayout(name) }
    }

    // Cmd+Option+S: open the popover, and give the focus to the name field again.
    package func openLayoutSave() {
        popoverOpen = true
        popoverFocusRequest += 1
    }

    // The Overview to focus: the top frame that shows with an Overview first, then a minimised one,
    // each from the top of the z-order. In a frame, the active panel wins over the other tabs.
    static func topOverview(_ frames: [LayoutFrame]) -> PanelID? {
        let order = Array(frames.reversed())
        for frame in order.filter({ !$0.minimised }) + order.filter(\.minimised) {
            if frame.active.kind == .overview { return frame.active }
            if let panel = frame.panels.first(where: { $0.kind == .overview }) { return panel }
        }
        return nil
    }
}
