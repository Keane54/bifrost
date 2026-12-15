import BifrostLook
import SwiftUI

// A module's SourceLink, in Bifrost's own link look: the icon of an outside link and the module's
// label in the dim text colour, which lightens under the pointer. Its tooltip is the whole URL,
// or Open in Slack for a Slack message, so the user can see where a press goes before they
// press. A press hands the target to the panel's link sink, which goes straight to Heimdall, so
// the module never hears of it and can't fake one, and Heimdall opens the link, asks first or
// refuses it. It's off, at the opacity of Bifrost's other dead controls, while the sink doesn't
// allow its target, which covers a notice, a permission the module doesn't hold, a channel that
// isn't chosen and Slack not being connected, and while the module turns it off.
@MainActor
struct SourceLinkBlock: View {
    // The tooltip of a link to a Slack message, from the plan's texts.
    static let openInSlack = "Open in Slack"
    // How much of a link that's off shows.
    static let offOpacity = 0.4

    let node: MirrorNode
    @Environment(\.blockLook) private var look
    @Environment(\.moduleLinks) private var sink
    @State private var hovered = false

    var body: some View {
        let style = look.style
        let target = SourceLinkTarget.of(href: node.props["href"], slack: node.props["slack"])
        let on = target.map(sink.allowed) == true && node.bool("disabled") != true
        Button {
            press(target)
        } label: {
            HStack(spacing: style.points(4)) {
                ButtonIcon(icon: .externalLink, size: style.points(BlockSize.icon))
                Text(verbatim: node.string("label") ?? "")
                    .font(style.font(BlockSize.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .clipped()
            }
            .foregroundStyle((on && hovered ? ThemeTokens.text : ThemeTokens.textDim).color)
            .opacity(on ? 1 : Self.offOpacity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressTintStyle())
        .disabled(!on)
        .focusable(false)
        .onHover { hovered = $0 }
        .background { TipAnchor(text: Self.tooltip(target), side: .top) }
    }

    // The whole URL of a web link, which is plain ASCII the link rule took, or Open in Slack.
    static func tooltip(_ target: SourceLinkTarget?) -> String {
        switch target {
        case .web(let url)?: url.absoluteString
        case .slack?: openInSlack
        case nil: ""
        }
    }

    // The shadow tree let the target through by these same rules, so it's only missing if
    // something has gone badly wrong, and then nothing opens.
    private func press(_ target: SourceLinkTarget?) {
        guard let target, sink.allowed(target), node.bool("disabled") != true else { return }
        sink.open(target)
    }
}
