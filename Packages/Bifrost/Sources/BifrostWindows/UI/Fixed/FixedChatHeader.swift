// The chat header of the Fixed layout's middle column (mockup C, Square), in SwiftUI in one host
// that never takes the focus: the picked session's state dot, its name over its project and model,
// its context bar and percent, Open in terminal and Hand over as text buttons, the More actions
// button and, at the far right, the right column's toggle, whose chevron turns round while the
// column is folded, with an amber dot while the Usage HUD in it has one. It sits on a faint fill
// with an edge line under it, and nothing here is focusable.
import AppKit
import BifrostLook
import BifrostSessions
import SwiftUI

package struct FixedChatHeader: View {
    // The More actions button's label: three bullets, as the mockup has it.
    static let moreLabel = "\u{2022}\u{2022}\u{2022}"
    // The width of the context bar.
    static let barWidth = 60.0

    let model: FixedChatHeaderModel
    // The view behind More actions, which its menu opens below.
    @State private var more = AnchorBox()

    package init(model: FixedChatHeaderModel) {
        self.model = model
    }

    package var body: some View {
        let style = model.style
        HStack(spacing: style.points(8)) {
            if let row = model.row {
                Circle().fill((model.dot ?? ThemeTokens.textDim).color)
                    .frame(width: style.points(8), height: style.points(8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: style.points(1)) {
                    Text(row.name)
                        .font(style.font(13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !model.subtitle.isEmpty {
                        Text(model.subtitle)
                            .font(style.font(11))
                            .foregroundStyle(style.dim)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                if let context = model.context, let tip = model.contextTip {
                    contextMeter(context.text, fill: context.fill, band: context.band, tip, style)
                }
                Spacer(minLength: 0)
                ForEach(model.buttons) { item in
                    actionButton(item, style)
                }
                moreButton(style)
            } else {
                Spacer(minLength: 0)
            }
            foldToggle(style)
        }
        .padding(.horizontal, style.points(12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeTokens.hover.color)
        .overlay(alignment: .bottom) { EdgeLineView(metrics: style.metrics) }
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
        .focusable(false)
        .focusEffectDisabled()
    }

    // The bar fills in the colour of the shown percent's band, with the percent after it.
    private func contextMeter(
        _ text: String, fill: Double, band: ContextBand?, _ tip: String, _ style: PanelStyle
    ) -> some View {
        HStack(spacing: style.points(6)) {
            ZStack(alignment: .leading) {
                Rectangle().fill(style.edge)
                Rectangle().fill(SelectedItemDetails.bandColour(band).color)
                    .frame(width: style.points(Self.barWidth * fill / 100))
            }
            .frame(width: style.points(Self.barWidth), height: style.points(4))
            .accessibilityHidden(true)
            Text(text)
                .font(style.font(11))
                .foregroundStyle(style.dim)
                .fixedSize()
        }
        .background(TipAnchor(text: tip, side: .top))
    }

    // Open in terminal or Hand over, off at 40 % with the reason in its tip.
    private func actionButton(_ item: ActionButtonItem, _ style: PanelStyle) -> some View {
        Button {
            model.run(item.action)
        } label: {
            Text(item.label)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, style.points(8))
                .padding(.vertical, style.points(2))
        }
        .buttonStyle(FixedTextButtonStyle(style: style, warn: item.warn))
        .disabled(!item.enabled)
        .focusable(false)
        .focusEffectDisabled()
        .background(TipAnchor(text: item.tip, side: .top))
        .accessibilityHint(item.hint ?? "")
    }

    private func moreButton(_ style: PanelStyle) -> some View {
        Button {
            guard let view = more.view, let window = view.window else { return }
            let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
            model.showMenu(below: rect, in: window)
        } label: {
            Text(Self.moreLabel)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, style.points(6))
                .padding(.vertical, style.points(2))
        }
        .buttonStyle(FixedTextButtonStyle(style: style, bordered: false))
        .focusable(false)
        .focusEffectDisabled()
        .background(ButtonAnchor(box: more))
        .background(TipAnchor(text: FixedTexts.moreActions, side: .top))
        .accessibilityLabel(FixedTexts.moreActions)
    }

    private func foldToggle(_ style: PanelStyle) -> some View {
        let dot = model.usageDot
        return Button {
            model.toggleRight()
        } label: {
            ButtonIcon(icon: .chevronRight, size: style.points(14))
                .rotationEffect(.degrees(model.rightShows ? 0 : 180))
                .frame(width: style.points(24), height: style.points(24))
                .overlay(alignment: .topTrailing) {
                    if let dot {
                        Rectangle().fill(dot.colour.color)
                            .frame(width: style.points(6), height: style.points(6))
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(IconButtonStyle(style: style, fills: true))
        .frame(width: style.points(24), height: style.points(24))
        .focusable(false)
        .focusEffectDisabled()
        .background(TipAnchor(text: model.foldTip, side: .top))
        .accessibilityLabel(model.foldLabel)
        .accessibilityHint(dot?.text ?? "")
    }
}

extension FixedChatHeader {
    // The header's host for the Fixed view, which sets its frame. Its SwiftUI content doesn't.
    package static func host(_ model: FixedChatHeaderModel) -> PassiveHostingView<FixedChatHeader>
    {
        let host = PassiveHostingView(rootView: FixedChatHeader(model: model))
        host.sizingOptions = []
        return host
    }
}
