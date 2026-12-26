// The thin bar on the left edge, in SwiftUI in one NSHostingView: the Overview button, the New
// Overview button, the Selected Item button, the panel buttons, a separator and one button for
// each module panel while there are any, a separator, the global buttons (New session and Resume
// all), a separator when a frame is minimised, one button for each minimised frame, then the
// Layouts button and the Settings button at the bottom. The bar is 40 units wide (40 points at
// the scale 100), on the title colour, with the panel edge colour as its right border. Each
// button is 32 units square with an icon of 16 (15 for a global button): the dim text colour, the
// panel colour and the text colour under the pointer, and the cyan tint during a press. Each
// button has the Bifrost tooltip at its right, not the native tooltip (user decision,
// 2026-11-09). While Live details or Claude Code has a warning, the Settings button shows a small
// square dot at its top right, and its tooltip and its accessibility hint say that something
// needs attention. The Overview button shows it in red while a session can't go on without the
// user. The Reviews button shows the same dot while a pull request waits for the user.
// The Usage HUD button has it in amber while the account used extra usage credits lately.
// The Daily update button has the same dot on a due day after the draft time while an area is not
// sent. The Performance button, the last panel button, has a dot in the colour of the level while
// Bifrost's health is Warning or Problem. A module panel's button and its minimised button show
// the icon from the module's manifest. The built-in buttons' labels come from BuiltInNames, which
// no module can take as its name.
import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import SwiftUI

public struct SideBarView: View {
    fileprivate let model: SideBarModel
    private let bodies: any PanelBodies

    package init(model: SideBarModel, bodies: any PanelBodies) {
        self.model = model
        self.bodies = bodies
    }

    // The width of the bar, in layout units.
    public static let width = 40.0

    // The icon of a minimised frame: the icon its active panel's part gives, such as the one from
    // a module's manifest, else the icon of the panel's kind.
    func icon(of panel: PanelID) -> IconName {
        bodies.icon(for: panel).flatMap(IconName.init(rawValue:)) ?? panel.kind.icon
    }

    // The text of the dot of the Overview button.
    package static let overviewAttention = "Overview - requires attention"

    // The Overview button opens the top Overview, else overview:1. The dot is the same for every
    // Overview, so the shell gives it for the first.
    var overviewButton: SideBarButton {
        let dot = model.dot(.overview(1))
        return SideBarButton(
            id: "overview", icon: PanelKind.overview.icon, label: BuiltInNames.overview,
            tip: dot?.text ?? BuiltInNames.overview, dot: dot?.text, dotColour: dot?.colour
        ) { [model] in model.openOverview() }
    }

    // The New Overview button opens the lowest free Overview number. It is off when each of the
    // 99 Overviews has a frame.
    var newOverviewButton: SideBarButton {
        SideBarButton(
            id: "new-overview", icon: .listPlus, label: BuiltInNames.newOverview,
            tip: BuiltInNames.newOverview, disabled: model.freeOverview == nil
        ) { [model] in model.openNewOverview() }
    }

    // The Selected Item button opens the Selected Item panel, or brings it to the front.
    var selectedItemButton: SideBarButton {
        SideBarButton(
            id: "selected-item", icon: PanelKind.selectedItem.icon,
            label: BuiltInNames.selectedItem, tip: BuiltInNames.selectedItem
        ) { [model] in model.open(.selectedItem) }
    }

    // The text of the dot of the Usage HUD button.
    package static let usageAttention = "Usage HUD - extra credits used recently"

    // The text of the dot of the Daily update button.
    package static let dailyUpdateAttention = "Daily update - not sent"

    // The panel buttons below Selected Item, in the order of the side bar of the Electron app.
    // Each button opens its panel, or brings it to the front, and shows the dot of its panel
    // (SideBarModel.dot). Reviews can open the review window instead (SideBarModel.openReviews).
    var panelButtons: [SideBarButton] {
        let panels: [(PanelID, String)] = [
            (.watchlist, BuiltInNames.watchlist), (.eventLog, BuiltInNames.eventLog),
            (.usageHud, BuiltInNames.usageHUD), (.serviceStatus, BuiltInNames.serviceStatus),
            (.reviews, BuiltInNames.reviews), (.dailyUpdate, BuiltInNames.dailyUpdate),
            (.performance, BuiltInNames.performance),
        ]
        return panels.map { panel, label in
            let dot = model.dot(panel)
            return SideBarButton(
                id: panel.text, icon: panel.kind.icon, label: label, tip: dot?.text ?? label,
                dot: dot?.text, dotColour: dot?.colour,
                anchor: panel == .reviews ? model.reviewsAnchor : nil
            ) { [model] in
                if panel == .reviews { model.openReviews() } else { model.open(panel) }
            }
        }
    }

    // The text of the dot of the Reviews button.
    package static let reviewsAttention = "Reviews - requires attention"

    // One button for each module panel, in the order SideBarModel.modulePanels gives them, in the
    // panel buttons' style. Each opens its panel or brings it to the front, with the icon from
    // the module's manifest, and its tooltip names the module when the panel's title doesn't.
    var moduleButtons: [SideBarButton] {
        model.modulePanels().map { module in
            SideBarButton(
                id: module.panel.text, icon: IconName(rawValue: module.icon) ?? .puzzle,
                label: module.tip, tip: module.tip
            ) { [model] in model.open(module.panel) }
        }
    }

    // The first dev module panel's button when an installed module's comes before it, which a
    // small gap sets apart from them, as the mockup draws it. nil with only one kind.
    var moduleGapBefore: String? {
        let panels = model.modulePanels()
        guard let first = panels.firstIndex(where: \.dev), first > 0 else { return nil }
        return panels[first].panel.text
    }

    // The buttons of the actions that need no row: New session, then Resume all. Each has the
    // state of the action model. The tooltip gives the title, and the reason of an off button on
    // a second line. An off button takes no click.
    var globalButtons: [SideBarButton] {
        let buttons: [(GlobalActionID, IconName)] = [
            (.newSession, .squarePlus), (.resumeAll, .rotateCcw),
        ]
        return buttons.map { id, icon in
            let action = id.action
            let state = model.globalState(id)
            return SideBarButton(
                id: id.rawValue, icon: icon, label: action.label,
                tip: ActionModel.buttonTip(action, state), disabled: !state.enabled,
                iconSize: 15
            ) { [model] in model.runGlobal(id) }
        }
    }

    // One button for each minimised frame, in z-order. The tooltip gives the title of the active
    // panel. The label is "Restore" and the title. A title comes from observed values (the rows
    // of the session list), so SwiftUI shows a new title at once.
    var minimisedButtons: [SideBarButton] {
        model.minimised.map { frame in
            let title = bodies.title(for: frame.active)
            return SideBarButton(
                id: frame.id.text, icon: icon(of: frame.active), label: "Restore \(title)",
                tip: title
            ) { [model] in model.restore(frame.id) }
        }
    }

    // The Layouts button opens and closes the Layouts popover.
    var layoutsButton: SideBarButton {
        SideBarButton(
            id: "layouts", icon: .layoutGrid, label: BuiltInNames.layouts,
            tip: BuiltInNames.layouts
        ) { [model] in model.popoverOpen.toggle() }
    }

    // The text of the dot of the Settings button.
    package static let settingsAttention = "Settings - requires attention"

    // The Settings button opens Settings. It shows the dot while there is a warning.
    var settingsButton: SideBarButton {
        let dot = model.dot(.settings)
        return SideBarButton(
            id: "settings", icon: PanelKind.settings.icon, label: BuiltInNames.settings,
            tip: dot?.text ?? BuiltInNames.settings, dot: dot?.text, dotColour: dot?.colour
        ) { [model] in model.openSettings() }
    }

    public var body: some View {
        let metrics = model.metrics
        let edge = ThemeTokens.panelEdge.color
        VStack(spacing: metrics.points(4)) {
            SideButton(
                button: overviewButton, metrics: metrics, transparency: model.panelTransparency)
            SideButton(
                button: newOverviewButton, metrics: metrics,
                transparency: model.panelTransparency)
            SideButton(
                button: selectedItemButton, metrics: metrics,
                transparency: model.panelTransparency)
            ForEach(panelButtons) { button in
                SideButton(
                    button: button, metrics: metrics, transparency: model.panelTransparency)
            }
            let modules = moduleButtons
            if !modules.isEmpty {
                Separator(metrics: metrics)
                ModuleGroup(
                    buttons: modules, gapBefore: moduleGapBefore, metrics: metrics,
                    transparency: model.panelTransparency)
            }
            Separator(metrics: metrics)
            ForEach(globalButtons) { button in
                SideButton(
                    button: button, metrics: metrics, transparency: model.panelTransparency)
            }
            if !model.minimised.isEmpty { Separator(metrics: metrics) }
            ScrollView(.vertical) {
                VStack(spacing: metrics.points(4)) {
                    ForEach(minimisedButtons) { button in
                        SideButton(
                            button: button, metrics: metrics,
                            transparency: model.panelTransparency)
                    }
                }
            }
            .scrollIndicators(.automatic)
            LayoutsButton(model: model, button: layoutsButton, metrics: metrics)
            SideButton(
                button: settingsButton, metrics: metrics, transparency: model.panelTransparency)
        }
        .padding(.vertical, metrics.points(8))
        .frame(width: metrics.points(Self.width))
        .frame(maxHeight: .infinity)
        .background(ThemeTokens.title.color)
        .overlay(alignment: .trailing) {
            Rectangle().fill(edge).frame(width: metrics.points(1)).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Side bar")
    }
}

// One button of the side bar: the icon, the label for accessibility, the text of the tooltip,
// the dot, the off state and the action.
@MainActor
struct SideBarButton: Identifiable {
    let id: String
    let icon: IconName
    let label: String
    let tip: String
    // The text of the dot of the button, or nil for no dot. The button gives it as its
    // accessibility hint.
    var dot: String?
    // The colour of the dot, or nil for no dot.
    var dotColour: TokenColour? = nil
    // An off button is at 40 % opacity, gets no hover colour and takes no click.
    var disabled = false
    // The size of the icon, in layout units.
    var iconSize = 16.0
    // Keeps where the button is, for one with a right-click.
    var anchor: AnchorBox? = nil
    let action: () -> Void
}

// The module panels' buttons. The group takes the height of its buttons while the bar has room,
// before the minimised frames get any, and scrolls when it hasn't, so many modules never push the
// Layouts and Settings buttons out of the window. gapBefore is the button that a gap of 4 more
// units sits above, the first dev module's when installed ones come before it.
private struct ModuleGroup: View {
    let buttons: [SideBarButton]
    let gapBefore: String?
    let metrics: CanvasMetrics
    let transparency: Int

    var body: some View {
        let count = Double(buttons.count)
        let gap = gapBefore == nil ? 0.0 : 8
        let height = metrics.points(count * 32 + (count - 1) * 4 + gap)
        ScrollView(.vertical) {
            VStack(spacing: metrics.points(4)) {
                ForEach(buttons) { button in
                    if button.id == gapBefore {
                        Color.clear.frame(height: metrics.points(4)).accessibilityHidden(true)
                    }
                    SideButton(button: button, metrics: metrics, transparency: transparency)
                }
            }
        }
        .scrollIndicators(.automatic)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: height)
        .layoutPriority(1)
    }
}

// The line between two groups of side bar buttons: 24 units wide in the panel edge colour.
private struct Separator: View {
    let metrics: CanvasMetrics

    var body: some View {
        Rectangle().fill(ThemeTokens.panelEdge.color)
            .frame(width: metrics.points(24), height: metrics.points(1))
            .padding(.vertical, metrics.points(4))
            .accessibilityHidden(true)
    }
}

// The Layouts button and its popover. The model keeps the open state, so Cmd+Option+S can open
// the popover.
private struct LayoutsButton: View {
    @Bindable var model: SideBarModel
    let button: SideBarButton
    let metrics: CanvasMetrics

    var body: some View {
        SideButton(button: button, metrics: metrics, transparency: model.panelTransparency)
            .popover(isPresented: $model.popoverOpen, arrowEdge: .trailing) {
                LayoutPopover(model: model)
            }
    }
}

extension SideBarView {
    // The host of the side bar in the window. A focused SwiftUI button makes the host the first
    // responder, so the host has the control mark: each part of the bar that takes the focus is a
    // button, so it is in the control zone. The window sets the size of the host. Its SwiftUI
    // content does not.
    public static func host(
        model: SideBarModel, bodies: any PanelBodies
    ) -> NSHostingView<SideBarView> {
        let host = SideBarHost(rootView: SideBarView(model: model, bodies: bodies))
        host.identifier = FocusMark.control
        host.sizingOptions = []
        return host
    }
}

// The host of the side bar, which shows the menu of the Reviews button at a right-click or a
// Control-click on it.
private final class SideBarHost: NSHostingView<SideBarView> {
    override func rightMouseDown(with event: NSEvent) {
        if !showMenu(event) { super.rightMouseDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), showMenu(event) { return }
        super.mouseDown(with: event)
    }

    private func showMenu(_ event: NSEvent) -> Bool {
        let model = rootView.model
        guard let window, let button = model.reviewsAnchor.view, button.window === window,
            button.bounds.contains(button.convert(event.locationInWindow, from: nil))
        else { return false }
        model.showReviewsMenu(
            at: window.convertPoint(toScreen: event.locationInWindow), in: window)
        return true
    }
}

// One button of the side bar. The icon takes no pointer input and is hidden from accessibility:
// the button has its label.
struct SideButton: View {
    let button: SideBarButton
    let metrics: CanvasMetrics
    let transparency: Int
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: button.action) {
            ButtonIcon(icon: button.icon, size: metrics.points(button.iconSize))
        }
        .buttonStyle(
            SideButtonStyle(hovered: hovered && !button.disabled, transparency: transparency)
        )
        .disabled(button.disabled)
        .opacity(button.disabled ? 0.4 : 1)
        .frame(width: metrics.points(32), height: metrics.points(32))
        .overlay(alignment: .topTrailing) {
            if button.dot != nil {
                Rectangle().fill((button.dotColour ?? ThemeTokens.textStrong).color)
                    .frame(width: metrics.points(6), height: metrics.points(6))
                    .padding(metrics.points(6))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .focused($focused)
        .onHover { hovered = $0 }
        .background(TipAnchor(text: button.tip, side: .right, focused: focused))
        .background { if let anchor = button.anchor { ButtonAnchor(box: anchor) } }
        .accessibilityLabel(button.label)
        .accessibilityHint(button.dot ?? "")
    }
}

// The look of a side bar button and of the small buttons of the Layouts popover.
struct SideButtonStyle: ButtonStyle {
    let hovered: Bool
    let transparency: Int

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle((hovered ? ThemeTokens.text : ThemeTokens.textDim).color)
            .background(background(pressed: configuration.isPressed))
            .contentShape(Rectangle())
    }

    private func background(pressed: Bool) -> Color {
        if pressed { return Color(cgColor: TitleButton.pressColour) }
        return hovered ? ThemeTokens.panel(transparency: transparency).color : .clear
    }
}
