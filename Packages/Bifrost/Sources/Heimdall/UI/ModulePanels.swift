import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import SwiftUI

// The bodies of the module panels: one host for each module:<id>:<panel> panel in a frame. A body
// that's made opens the panel in the hub and one that's released closes it, so the hub runs a
// module while any of its bodies exists. A loaded module's panel takes its title from the
// manifest, has its tier badge then the Dev badge, and has Refresh in its title bar, which shows
// how many of the module's jobs wait for it. A panel of a module that isn't loaded keeps the
// fallback title and has no badge or Refresh, as nothing says what it was.
@MainActor
package final class ModulePanels: PanelBodiesPart {
    // The badge after the title of a module loaded from a folder.
    package static let devBadge = "Dev"
    // The title bar action, and its label while jobs wait. The texts the user approved with the
    // mockup on 2026-12-01.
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

    package func titleBadges(for panel: PanelID) -> [String] {
        guard case .module(let id, _) = panel, loaded(id) != nil else { return [] }
        return (hub.tier(of: id).map { [$0.badge] } ?? []) + [Self.devBadge]
    }

    // Refresh, which reads the module's waiting jobs, so the canvas follows the count. It's
    // strong while any wait, and a press goes to the hub, as only Bifrost's bar can press it.
    package func titleAction(for panel: PanelID) -> TitleAction? {
        guard case .module(let id, _) = panel, loaded(id) != nil else { return nil }
        let waiting = hub.waiting(id)
        let label = Self.refresh(waiting: waiting)
        let hub = self.hub
        return TitleAction(label: label, strong: waiting > 0) { [weak hub] in hub?.refresh(id) }
    }

    package func releaseBody(for panel: PanelID) {
        guard bodies.removeValue(forKey: panel) != nil else { return }
        hub.panelClosed(panel)
    }

    private func loaded(_ id: String) -> DevModule? {
        hub.devModules.first { $0.manifest.id == id }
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
