// The tabs at the top of the Fixed layout's middle (docs/specs/2026-11-20-fixed-layout.md), in
// SwiftUI on the title bar colour: the chat's tab first, then a tab with a close button for each
// panel opened in the middle, oldest first. The front tab has the strong text colour and a 2-unit
// line under it, as a tab of a stacked frame has (TitleBarView), and the others are dim until the
// pointer is on them. The view only shows the strip while a panel is open, so the chat alone has
// none. Nothing here takes the focus.
import AppKit
import BifrostLayout
import BifrostLook
import SwiftUI

// One tab of the strip with its actions, so the tests read the tabs and click them.
@MainActor
struct FixedTab: Identifiable {
    let id: String
    let title: String
    let front: Bool
    let show: () -> Void
    // nil for the chat's tab, which stays.
    let close: (() -> Void)?
}

struct FixedTabStrip: View {
    // The label and the tip of a tab's close button, as on a frame's Close button.
    static let closeLabel = "Close"

    let model: FixedLayoutModel
    let bodies: any PanelBodies
    let look: PanelLook

    // The chat's tab takes the picked session's name, the others their panel's title.
    var tabs: [FixedTab] {
        let model = model
        let chatTitle =
            model.chatSession.map { bodies.title(for: .chat($0)) } ?? FixedTexts.chatTab
        let chat = FixedTab(
            id: "chat", title: chatTitle, front: model.front == .chat,
            show: { model.showFront(.chat) }, close: nil)
        return [chat]
            + model.opened.map { panel in
                FixedTab(
                    id: panel.text, title: bodies.title(for: panel),
                    front: model.front == .panel(panel), show: { model.showFront(.panel(panel)) },
                    close: { model.close(panel) })
            }
    }

    var body: some View {
        let metrics = look.metrics
        HStack(spacing: 0) {
            ForEach(tabs) { FixedTabView(tab: $0, metrics: metrics) }
            Spacer(minLength: 0)
        }
        .padding(.leading, metrics.points(TitleBarView.leadingSpace))
        .padding(.trailing, metrics.points(TitleBarView.trailingSpace))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeTokens.title.color)
        .font(Font(Fonts.ui(metrics.points(TitleBarView.textSize), weight: .regular) as CTFont))
    }
}

// One tab: its title, then the close button on a panel's tab. A press on the title brings the tab
// to the front and the press gives the cyan tint.
private struct FixedTabView: View {
    let tab: FixedTab
    let metrics: CanvasMetrics
    @State private var hovered = false

    var body: some View {
        let inset = metrics.points(TitleBarView.textInset)
        let colour =
            tab.front ? ThemeTokens.textStrong : hovered ? ThemeTokens.text : ThemeTokens.textDim
        HStack(spacing: 0) {
            Button(action: tab.show) {
                Text(tab.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, inset)
                    .padding(.trailing, tab.close == nil ? inset : metrics.points(4))
                    .frame(maxHeight: .infinity)
            }
            .buttonStyle(PressTintStyle())
            .focusable(false)
            if let close = tab.close {
                FixedTabClose(action: close, metrics: metrics)
                    .padding(.trailing, metrics.points(4))
            }
        }
        .foregroundStyle(colour.color)
        .overlay(alignment: .bottom) {
            if tab.front {
                Rectangle()
                    .fill(ThemeTokens.textStrong.color)
                    .frame(height: metrics.points(TitleBarView.underline))
            }
        }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(tab.front ? .isSelected : [])
    }
}

// The close button of a panel's tab: the x icon in the dim text colour, the text colour under the
// pointer, with a Bifrost tooltip.
private struct FixedTabClose: View {
    let action: () -> Void
    let metrics: CanvasMetrics
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ButtonIcon(icon: .x, size: metrics.points(12))
                .frame(width: metrics.points(16), height: metrics.points(16))
        }
        .buttonStyle(PressTintStyle())
        .foregroundStyle((hovered ? ThemeTokens.text : ThemeTokens.textDim).color)
        .onHover { hovered = $0 }
        .focusable(false)
        .background(TipAnchor(text: FixedTabStrip.closeLabel, side: .top))
        .accessibilityLabel(FixedTabStrip.closeLabel)
    }
}
