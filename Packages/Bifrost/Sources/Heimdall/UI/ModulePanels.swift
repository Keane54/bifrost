import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import SwiftUI

// The bodies of the module panels: one host for each module:<id>:<panel> panel in a frame. A body
// that's made opens the panel in the hub and one that's released closes it, so the hub runs a
// module while any of its bodies exists. A listed module's panel takes its title and icon from the
// manifest and has its tier badge, then Dev for a module loaded from a folder, or Sample data in
// its place while that module answers its calls from its sample file (user decision, 2026-12-07).
// Its title bar has Refresh, which shows how many of the module's jobs wait for it, and Update
// before it while an installed module's update waits. A panel of a module that isn't listed keeps
// the fallback title and icon and has no badge or action, as nothing says what it was.
@MainActor
package final class ModulePanels: PanelBodiesPart {
    // The badge after the title of a module loaded from a folder, and the one that takes its place
    // in sample mode.
    package static let devBadge = "Dev"
    package static let sampleBadge = "Sample data"
    // The title bar actions, and Refresh's label while jobs wait. The texts the user approved with
    // the mockups on 2026-12-01 (Refresh) and 2026-12-07 (Update).
    package static let update = "Update"
    package static let refresh = "Refresh"

    package static func refresh(waiting: Int) -> String {
        waiting > 0 ? "\(refresh) \u{00B7} \(waiting) waiting" : refresh
    }

    private let hub: ModuleHub
    private let style: @MainActor () -> PanelStyle
    private var bodies: [PanelID: ModulePanelHost] = [:]

    // style gives the panel style at the Interface scale, and reads observed values, so the
    // bodies follow its changes.
    package init(hub: ModuleHub, style: @escaping @MainActor () -> PanelStyle) {
        self.hub = hub
        self.style = style
    }

    package func body(for panel: PanelID) -> NSView? {
        guard case .module(let id, let name) = panel else { return nil }
        if let body = bodies[panel] { return body }
        let hub = self.hub
        let host = ModulePanelHost(
            rootView: ModulePanelView(hub: hub, module: id, panel: name, style: style))
        host.identifier = FocusMark.control
        host.sizingOptions = []
        host.onShown = { [weak hub] shown in hub?.panelShown(panel, shown) }
        bodies[panel] = host
        hub.panelOpened(panel)
        return host
    }

    package func title(for panel: PanelID) -> String? {
        guard case .module(let id, let name) = panel, let module = loaded(id) else { return nil }
        return module.manifest.panels.first { $0.id == name }?.title
    }

    // The icon from the manifest, or the puzzle for a panel that names none.
    package func icon(for panel: PanelID) -> String? {
        guard case .module(let id, let name) = panel, let module = loaded(id) else { return nil }
        return module.manifest.panels.first { $0.id == name }?.icon ?? IconName.puzzle.rawValue
    }

    package func moduleName(for panel: PanelID) -> String? {
        guard case .module(let id, _) = panel else { return nil }
        return loaded(id)?.manifest.name
    }

    package func titleBadges(for panel: PanelID) -> [String] {
        guard case .module(let id, _) = panel, let module = loaded(id) else { return [] }
        let tier = module.manifest.tier.badge
        if module.sampleData { return [tier, Self.sampleBadge] }
        return module.isDev ? [tier, Self.devBadge] : [tier]
    }

    // Update while an installed module's update waits, then Refresh, which reads the module's
    // waiting jobs, so the canvas follows the count. Update is strong, as something waits for
    // it, and so is Refresh while any job does. Each press goes to the hub, as only Bifrost's bar
    // can press them, and a narrow bar puts Update in the Panel menu before Refresh.
    package func titleActions(for panel: PanelID) -> [TitleAction] {
        guard case .module(let id, _) = panel, loaded(id) != nil else { return [] }
        let hub = self.hub
        let waiting = hub.waiting(id)
        let refresh = TitleAction(
            label: Self.refresh(waiting: waiting), key: Self.refresh, strong: waiting > 0
        ) { [weak hub] in hub?.refresh(id) }
        guard hub.updateAvailable(id) != nil else { return [refresh] }
        let update = TitleAction(label: Self.update, key: Self.update, strong: true) {
            [weak hub] in hub?.reviewUpdate(id)
        }
        return [update, refresh]
    }

    package func releaseBody(for panel: PanelID) {
        guard bodies.removeValue(forKey: panel) != nil else { return }
        hub.panelClosed(panel)
    }

    private func loaded(_ id: String) -> ModuleEntry? {
        hub.entry(id)
    }
}

// The host of a module panel. It never takes the first responder, and its control mark puts a
// focused block in the control zone of the key rules. It tells the hub each time it starts or
// stops showing: it joins or leaves a window, or a view around it hides or shows, as a minimised
// frame hides its body rather than taking it out of the window.
package final class ModulePanelHost: PassiveHostingView<ModulePanelView> {
    var onShown: (@MainActor (Bool) -> Void)?
    private var reported: Bool?

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        report()
    }

    override package func viewDidHide() {
        super.viewDidHide()
        report()
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        report()
    }

    private func report() {
        let shown = window != nil && !isHiddenOrHasHiddenAncestor
        guard shown != reported else { return }
        reported = shown
        onShown?(shown)
    }
}
