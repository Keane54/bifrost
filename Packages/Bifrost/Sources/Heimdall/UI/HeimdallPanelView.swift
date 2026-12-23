import BifrostLook
import SwiftUI

// Heimdall's panel: the approval, channel picker, Discuss request, link confirm, refused link's
// notice or offer to clear a module's data the desk shows, or a line saying nothing's waiting
// when the user opens the panel from the side bar. Each item gets views of its own, so nothing
// typed, chosen or focused carries over to the next one.
@MainActor
package struct HeimdallPanelView: View {
    // The text the user approved with the mockup on 2026-12-01.
    package static let empty = "Nothing's waiting for you here."

    let panels: HeimdallPanels
    let style: @MainActor () -> PanelStyle

    package init(panels: HeimdallPanels, style: @escaping @MainActor () -> PanelStyle) {
        self.panels = panels
        self.style = style
    }

    package var body: some View {
        let look = style()
        let current = panels.shownItem
        Group {
            if let current {
                switch current.kind {
                case .approval(let approval):
                    ApprovalView(panels: panels, item: current.id, approval: approval, style: look)
                case .discuss(let ask):
                    DiscussView(panels: panels, item: current.id, ask: ask, style: look)
                case .channels(let pick):
                    ChannelPickerView(panels: panels, item: current.id, pick: pick, style: look)
                case .link(let ask):
                    LinkConfirmView(panels: panels, item: current.id, ask: ask, style: look)
                case .linkRefused(let name):
                    LinkRefusedView(
                        panels: panels, item: current.id, moduleName: name, style: look)
                case .clearData(let ask):
                    ClearDataView(panels: panels, item: current.id, ask: ask, style: look)
                }
            } else {
                Text(verbatim: Self.empty)
                    .foregroundStyle(look.dim)
                    .padding(.horizontal, look.points(12))
                    .padding(.vertical, look.points(8))
            }
        }
        .id(current?.id)
        .font(look.font)
        .foregroundStyle(ThemeTokens.text.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// The heading of an item in the panel, in the strong text colour, with the module's id and where
// it came from under it, so a module can't pass itself off as another or as Bifrost by its name.
// Every text a module wrote is clipped to its own frame, as combining marks could otherwise paint
// over the lines around it.
struct HeimdallHeading<Badge: View>: View {
    let text: String
    let module: String
    let source: String
    let style: PanelStyle
    @ViewBuilder let badge: Badge

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(4)) {
            HStack(spacing: style.points(8)) {
                Text(verbatim: text)
                    .font(style.font(13, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textStrong.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .clipped()
                badge
            }
            Text(verbatim: "\(module) \u{00B7} \(source)")
                .foregroundStyle(style.dim)
                .lineLimit(1)
                .truncationMode(.tail)
                .clipped()
        }
    }
}

extension HeimdallHeading where Badge == EmptyView {
    init(text: String, module: String, source: String, style: PanelStyle) {
        self.init(text: text, module: module, source: source, style: style) { EmptyView() }
    }
}

// The buttons at the foot of the panel, on the right under an edge line. They stay put while
// everything above them scrolls.
struct HeimdallFooter<Buttons: View>: View {
    let style: PanelStyle
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: style.points(8)) {
            Spacer(minLength: 0)
            buttons
        }
        .padding(.horizontal, style.points(12))
        .padding(.vertical, style.points(6))
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
    }
}
