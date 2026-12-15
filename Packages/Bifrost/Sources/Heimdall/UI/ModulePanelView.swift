import BifrostLook
import SwiftUI

// A module panel's body: the blocks of the module's Panel node for this manifest panel, with a
// notice across the top when the module isn't running as it should. Whatever the module last drew
// stays under a notice, dimmed, with clicks and events off, and a module that never got going
// has nothing to show there.
@MainActor
package struct ModulePanelView: View {
    let hub: ModuleHub
    let module: String
    let panel: String
    let style: @MainActor () -> PanelStyle

    package init(
        hub: ModuleHub, module: String, panel: String,
        style: @escaping @MainActor () -> PanelStyle
    ) {
        self.hub = hub
        self.module = module
        self.panel = panel
        self.style = style
    }

    package var body: some View {
        let hub = self.hub
        let module = self.module
        let look = self.style()
        let notice = hub.notice(of: module)
        VStack(alignment: .leading, spacing: 0) {
            if let notice {
                NoticeLine(notice: notice, style: look) { action in hub.act(action, on: module) }
            }
            if let node = hub.mirror(of: module)?.panel(panel) {
                content(node, style: look, live: notice == nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // The events go through the hub to the module's runtime only while no notice shows. The hub
    // checks again when one arrives, and the blocks are off under a notice, so a field that had
    // the focus when the notice came gives it up rather than taking typing that goes nowhere.
    private func content(_ node: MirrorNode, style: PanelStyle, live: Bool) -> some View {
        let hub = self.hub
        let module = self.module
        let sink: ModuleEventSink
        if live {
            sink = ModuleEventSink { event in _ = hub.send(event, to: module) }
        } else {
            sink = ModuleEventSink(send: { _ in })
        }
        return PanelContentView(panel: node, style: style, limits: hub.limits)
            .opacity(live ? 1 : NoticeLine.dimmed)
            .allowsHitTesting(live)
            .disabled(!live)
            .environment(\.moduleEvents, sink)
            .environment(\.moduleDiscuss, Self.discussSink(hub: hub, module: module))
            .environment(\.moduleLinks, Self.linkSink(hub: hub, module: module))
    }

    // A DiscussButton's press goes to the hub and on to Heimdall, never to the module. The sink
    // reads canDiscuss in the body, so the button turns off and on with the notice and the grant,
    // and the hub checks both again when a press arrives.
    static func discussSink(hub: ModuleHub, module: String) -> ModuleDiscussSink {
        ModuleDiscussSink(allowed: hub.canDiscuss(module)) { request in
            hub.discuss(request, from: module)
        }
    }

    // A SourceLink's press goes the same way, to the hub and on to Heimdall. The block asks
    // allowed as it draws, so it turns off and on with the notice, the grants, the channels and
    // Slack's connection, and the hub checks again when a press arrives.
    static func linkSink(hub: ModuleHub, module: String) -> ModuleLinkSink {
        ModuleLinkSink(
            allowed: { hub.canOpenLink($0, from: module) },
            open: { hub.openLink($0, from: module) })
    }
}

// A notice in the look of a panel's error line: the full text, which wraps, and the notice's
// button after it. The notice sits at the top of the panel, so its edge line goes under it.
@MainActor
struct NoticeLine: View {
    // How much of the module's last screen shows through under a notice.
    static let dimmed = 0.35

    let notice: ModuleNotice
    let style: PanelStyle
    let act: @MainActor (NoticeAction) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: style.points(8)) {
            Text(verbatim: notice.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action = notice.action {
                Button {
                    act(action)
                } label: {
                    Text(verbatim: action.label)
                }
                .buttonStyle(DialogButtonStyle(style: style))
            }
        }
        .padding(.horizontal, style.points(8))
        .padding(.vertical, style.points(4))
        .overlay(alignment: .bottom) { EdgeLineView(metrics: style.metrics) }
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
    }
}
