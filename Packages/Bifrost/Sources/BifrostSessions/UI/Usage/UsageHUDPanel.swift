// The Usage HUD panel (docs/behaviour/usage.md, "The Usage HUD"): the notice of extra usage while
// there is one, one bar for each limit window and the spend of extra credits. At the bottom are two
// quiet lines: whether extra usage is on, then the source. SwiftUI in one NSHostingView
// (UsageHUDPanels). Each text and each value comes from UsageView.of and ExtraUsageView.of through
// UsageHUD, so the view only lays them out. Its one control is the Manage usage link, which can
// take the keyboard focus. The HUD itself takes none. In a frame that's too low for everything the
// part above the two lines scrolls, and the notice is at its top so it still shows.
//
// The sizes are in layout units at the interface scale: a padding of 12, 12 between the parts, a
// text of 12 for the labels and the values, a bar of 6 with 4 above and below it, and a text of 11
// for the details and the two lines at the bottom.
import AppKit
import BifrostLook
import SwiftUI

package struct UsageHUDPanel: View {
    package let hud: UsageHUD

    package init(hud: UsageHUD) {
        self.hud = hud
    }

    package var body: some View {
        let metrics = hud.metrics
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                values(metrics)
                ScrollView(.vertical) { values(metrics) }
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer(metrics)
                .layoutPriority(1)
        }
        .font(Self.font(12, metrics))
        .foregroundStyle(ThemeTokens.text.color)
        .focusable(false)
        .focusEffectDisabled()
    }

    private func values(_ metrics: CanvasMetrics) -> some View {
        let extra = hud.extraUsage
        return VStack(alignment: .leading, spacing: metrics.points(12)) {
            if let notice = extra.notice {
                ExtraUsageNotice(text: notice, metrics: metrics)
            }
            ForEach(hud.content.bars, id: \.label) { bar in
                UsageBarView(bar: bar, metrics: metrics)
            }
            if let spend = extra.spend {
                ExtraCreditsView(spend: spend, metrics: metrics)
            }
        }
        .padding([.horizontal, .top], metrics.points(12))
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // The status of extra usage, with the link to the provider's page at its right, then the
    // source. They always show, whatever the height of the frame.
    private func footer(_ metrics: CanvasMetrics) -> some View {
        let extra = hud.extraUsage
        return VStack(alignment: .leading, spacing: metrics.points(4)) {
            HStack(alignment: .top, spacing: metrics.points(8)) {
                Text(extra.status)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if extra.hasLink {
                    ManageUsageLink(
                        font: Fonts.ui(metrics.points(11), weight: .regular),
                        action: hud.manageUsage)
                }
            }
            Text(hud.content.source)
        }
        .font(Self.font(11, metrics))
        .foregroundStyle(ThemeTokens.textDim.color)
        .padding(metrics.points(12))
    }

    // The font of the UI at a size in layout units.
    static func font(_ size: Double, _ metrics: CanvasMetrics) -> Font {
        Font(Fonts.ui(metrics.points(size), weight: .regular) as CTFont)
    }
}

// One bar: the label and the percent on one line, the bar, then the detail. VoiceOver reads the
// three texts as one element. The bar itself is hidden from accessibility.
struct UsageBarView: View {
    let bar: UsageBar
    let metrics: CanvasMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(bar.label)
                Spacer(minLength: metrics.points(8))
                Text(bar.percentText).foregroundStyle(ThemeTokens.textStrong.color)
            }
            ZStack(alignment: .leading) {
                Rectangle().fill(ThemeTokens.panelEdge.color)
                Rectangle().fill(bar.colour.color)
                    .scaleEffect(x: bar.fill, y: 1, anchor: .leading)
            }
            .frame(height: metrics.points(6))
            .padding(.vertical, metrics.points(4))
            .accessibilityHidden(true)
            Text(bar.detail)
                .font(UsageHUDPanel.font(11, metrics))
                .foregroundStyle(ThemeTokens.textDim.color)
        }
        .accessibilityElement(children: .combine)
    }
}

// The notice that credits were used: an amber box with an icon and two lines. The words say it
// all, so it works without the colour too. VoiceOver reads it as one element.
private struct ExtraUsageNotice: View {
    let text: String
    let metrics: CanvasMetrics

    var body: some View {
        let amber = ThemeTokens.usageRaised
        HStack(alignment: .top, spacing: metrics.points(8)) {
            ButtonIcon(icon: .circleAlert, size: metrics.points(14))
                .foregroundStyle(amber.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: metrics.points(2)) {
                Text(text).foregroundStyle(ThemeTokens.textStrong.color)
                Text(ExtraUsageView.noticeDetail)
                    .font(UsageHUDPanel.font(11, metrics))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(metrics.points(8))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(amber.opacity(0.18).color)
        .border(amber.color, width: metrics.points(1))
        .accessibilityElement(children: .combine)
    }
}

// The spend of the billing period, laid out as a bar without the bar. It has the plain look, so
// past spend never looks like a warning. VoiceOver reads it as one element.
private struct ExtraCreditsView: View {
    let spend: ExtraUsageView.Spend
    let metrics: CanvasMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.points(2)) {
            HStack(alignment: .firstTextBaseline) {
                Text(ExtraUsageView.spendLabel)
                Spacer(minLength: metrics.points(8))
                Text(spend.amount).foregroundStyle(ThemeTokens.textStrong.color)
            }
            Text(spend.detail)
                .font(UsageHUDPanel.font(11, metrics))
                .foregroundStyle(ThemeTokens.textDim.color)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ManageUsageLink: NSViewRepresentable {
    let font: NSFont
    let action: () -> Void

    func makeNSView(context: Context) -> ManageUsageButton { ManageUsageButton() }

    func updateNSView(_ button: ManageUsageButton, context: Context) {
        button.show(font: font, action: action)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView button: ManageUsageButton, context: Context
    ) -> CGSize? {
        button.intrinsicContentSize
    }
}

// The Manage usage link: an AppKit button with the look of a link. The host of the HUD takes no
// focus, so a SwiftUI button in it can't have it either. An AppKit button takes it as any other
// one does, so with Keyboard navigation on in macOS, Tab reaches it and Space presses it.
package final class ManageUsageButton: NSButton {
    private var onPress: () -> Void = {}

    init() {
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(pressed)
        setAccessibilityRole(.link)
        setAccessibilityLabel(ExtraUsageView.manage)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(font: NSFont, action: @escaping () -> Void) {
        onPress = action
        attributedTitle = NSAttributedString(
            string: ExtraUsageView.manage,
            attributes: [
                .font: font, .foregroundColor: ThemeTokens.text.nsColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ])
        invalidateIntrinsicContentSize()
    }

    @objc private func pressed() { onPress() }
}

extension UsageBar {
    // The percent as the HUD shows it: "42%", or "-" when no value is known.
    package var percentText: String { percent.map { "\($0)%" } ?? "-" }

    // The part of the bar in the colour of the bar, from 0 to 1. A bar with no value is empty.
    package var fill: Double { Double(percent ?? 0) / 100 }

    // The colour of the bar, from its level: teal, amber or red.
    package var colour: TokenColour { level.colour }
}

extension UsageLevel {
    // The one place that maps a level to a token.
    package var colour: TokenColour {
        switch self {
        case .normal: ThemeTokens.usage
        case .raised: ThemeTokens.usageRaised
        case .high: ThemeTokens.usageHigh
        }
    }
}
