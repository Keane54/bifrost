// The tabs at the top of the Fixed layout's middle (docs/behaviour/windows.md, "The fixed layout"),
// in SwiftUI on the title bar colour: the chat's tab first, then a tab with a close button for each
// panel opened in the middle, oldest first. The front tab has the strong text colour and a 2-unit
// line under it, as a tab of a stacked frame has (TitleBarView), and the others are dim until the
// pointer is on them. The view only shows the strip while a panel is open, so the chat alone has
// none. Nothing here takes the focus.
//
// A tab has no title bar, so the front panel's badges and actions sit at the right end of the
// strip, drawn as a frame's title bar draws them: a module tab in front shows its tier badge, Dev
// or Sample data, and Update and Refresh, while Settings or the chat in front shows none (user
// decision, 2026-12-07). The tabs give way to them on a narrow strip.
import AppKit
import BifrostLayout
import BifrostLook
import SwiftUI

// One tab of the strip with its actions, so the tests read the tabs and click them.
@MainActor
struct FixedTab: Identifiable {
    let id: String
    let title: String
    // nil for a built-in panel's tab, which shows no icon.
    let icon: IconName?
    let front: Bool
    let show: () -> Void
    // nil for the chat's tab, which stays.
    let close: (() -> Void)?
}

// One action of the front panel at the end of the strip, so the tests read the actions and press
// them.
@MainActor
struct FixedTabAction: Identifiable {
    let key: String
    let label: String
    let strong: Bool
    let run: () -> Void

    var id: String { key }
}

struct FixedTabStrip: View {
    // The label and the tip of a tab's close button, as on a frame's Close button.
    static let closeLabel = "Close"

    let model: FixedLayoutModel
    let bodies: any PanelBodies
    let look: PanelLook

    // The chat's tab takes the picked session's name and the chat icon. A module's tab reads
    // "module name: panel title" and has the panel's icon from its manifest, as the side bar has
    // it, and the other tabs have their panel's title.
    var tabs: [FixedTab] {
        let model = model
        let chatTitle =
            model.chatSession.map { bodies.title(for: .chat($0)) } ?? FixedTexts.chatTab
        let chat = FixedTab(
            id: "chat", title: chatTitle, icon: PanelKind.chat.icon,
            front: model.front == .chat, show: { model.showFront(.chat) }, close: nil)
        return [chat]
            + model.opened.map { panel in
                let title = bodies.title(for: panel)
                let isModule = panel.kind == .module
                return FixedTab(
                    id: panel.text,
                    title: bodies.moduleName(for: panel).map { "\($0): \(title)" } ?? title,
                    icon: isModule
                        ? bodies.icon(for: panel).flatMap(IconName.init(rawValue:))
                            ?? panel.kind.icon
                        : nil,
                    front: model.front == .panel(panel), show: { model.showFront(.panel(panel)) },
                    close: { model.close(panel) })
            }
    }

    // The front panel's badges, none while the chat is in front.
    var badges: [String] {
        model.topPanel.map { bodies.titleBadges(for: $0) } ?? []
    }

    // The front panel's actions, in order. A press asks the bodies again for the action of the
    // panel that was drawn, with the same key, as a press in a title bar does
    // (CanvasView.performAction), so it runs the action of now. It does nothing once that action
    // has gone or that panel is no longer in front, so Refresh drawn for one module never runs
    // another module's Refresh.
    var actions: [FixedTabAction] {
        guard let panel = model.topPanel else { return [] }
        let model = model
        let bodies = bodies
        return bodies.titleActions(for: panel).map { action in
            let key = action.key
            return FixedTabAction(key: key, label: action.label, strong: action.strong) {
                guard model.topPanel == panel else { return }
                bodies.titleActions(for: panel).first { $0.key == key }?.run()
            }
        }
    }

    var body: some View {
        let metrics = look.metrics
        let badges = badges
        let actions = actions
        HStack(spacing: 0) {
            ForEach(tabs) { FixedTabView(tab: $0, metrics: metrics) }
            Spacer(minLength: 0)
            if !badges.isEmpty || !actions.isEmpty {
                FixedTabEnd(badges: badges, actions: actions, metrics: metrics)
                    .padding(.leading, metrics.points(TitleBarView.spacing))
                    .layoutPriority(1)
            }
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
struct FixedTabView: View {
    // The widest a tab grows, so one long module title can't squeeze the other tabs.
    static let maxWidth = 220.0

    let tab: FixedTab
    let metrics: CanvasMetrics
    @State private var hovered = false

    var body: some View {
        let inset = metrics.points(TitleBarView.textInset)
        let colour =
            tab.front ? ThemeTokens.textStrong : hovered ? ThemeTokens.text : ThemeTokens.textDim
        HStack(spacing: 0) {
            Button(action: tab.show) {
                HStack(spacing: 0) {
                    if let icon = tab.icon {
                        ButtonIcon(icon: icon, size: metrics.points(14))
                            .padding(.leading, inset)
                            .fixedSize()
                    }
                    FixedTabTitle(
                        text: tab.title, leading: tab.icon == nil ? inset : metrics.points(6),
                        trailing: tab.close == nil ? inset : metrics.points(4))
                }
            }
            .buttonStyle(PressTintStyle())
            .focusable(false)
            if let close = tab.close {
                FixedTabClose(action: close, metrics: metrics)
                    .padding(.trailing, metrics.points(4))
            }
        }
        .foregroundStyle(colour.color)
        .frame(maxWidth: metrics.points(Self.maxWidth))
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

// A tab's title on one line, cut at the end when the tab is short of room, and clipped to the
// tab. A module panel's title is the module's own text, so a pile of combining marks in it stays
// inside its tab rather than hanging over the next tab or the chat header.
struct FixedTabTitle: View {
    let text: String
    let leading: CGFloat
    let trailing: CGFloat

    var body: some View {
        Text(text)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .frame(maxHeight: .infinity)
            .clipped()
    }
}

// The front panel's badges then its actions, 4 apart, at their own widths, in the sizes and
// colours of the title bar's (TitleBadgeView, TitleActionButton).
private struct FixedTabEnd: View {
    let badges: [String]
    let actions: [FixedTabAction]
    let metrics: CanvasMetrics

    var body: some View {
        HStack(spacing: metrics.points(TitleBarView.spacing)) {
            ForEach(Array(badges.enumerated()), id: \.offset) { _, text in
                FixedTabBadge(text: text, metrics: metrics)
            }
            ForEach(actions) { FixedTabActionButton(action: $0, metrics: metrics) }
        }
        .fixedSize()
        .font(Font(Fonts.ui(metrics.points(TitleBadgeView.textSize), weight: .regular) as CTFont))
    }
}

// A badge: its text on the hover fill with rounded corners, as in a title bar.
private struct FixedTabBadge: View {
    let text: String
    let metrics: CanvasMetrics

    var body: some View {
        Text(text)
            .lineLimit(1)
            .foregroundStyle(ThemeTokens.text.color)
            .frame(height: metrics.points(TitleBadgeView.lineHeight))
            .padding(.horizontal, metrics.points(TitleBadgeView.sideInset))
            .padding(.vertical, metrics.points(TitleBadgeView.endInset))
            .background(
                ThemeTokens.hover.color,
                in: RoundedRectangle(cornerRadius: metrics.points(TitleBadgeView.cornerRadius)))
    }
}

// An action: badge-sized text inside a thin edge, which a strong action draws in the strong text
// colour with a brighter edge. The pointer gives it the hover fill and a press the cyan tint.
private struct FixedTabActionButton: View {
    let action: FixedTabAction
    let metrics: CanvasMetrics
    @State private var hovered = false

    var body: some View {
        let edge = metrics.points(TitleActionButton.edgeWidth)
        Button(action: action.run) {
            Text(action.label)
                .lineLimit(1)
                .frame(height: metrics.points(TitleActionButton.lineHeight))
                .padding(.horizontal, metrics.points(TitleActionButton.sideInset) + edge)
                .padding(.vertical, edge)
        }
        .buttonStyle(
            FixedTabActionStyle(strong: action.strong, hovered: hovered, metrics: metrics))
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel(action.label)
    }
}

private struct FixedTabActionStyle: ButtonStyle {
    let strong: Bool
    let hovered: Bool
    let metrics: CanvasMetrics

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: metrics.points(TitleActionButton.cornerRadius))
        let fill: Color =
            configuration.isPressed
            ? Color(cgColor: TitleButton.pressColour) : hovered ? ThemeTokens.hover.color : .clear
        configuration.label
            .foregroundStyle((strong ? ThemeTokens.textStrong : ThemeTokens.text).color)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(
                    (strong ? TitleActionButton.strongEdge : TitleActionButton.edge).color,
                    lineWidth: metrics.points(TitleActionButton.edgeWidth))
            }
            .contentShape(shape)
    }
}
