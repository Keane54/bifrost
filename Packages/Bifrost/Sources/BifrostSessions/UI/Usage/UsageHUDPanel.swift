// The Usage HUD panel (docs/behaviour/usage.md, "The Usage HUD"): the notice of extra usage while
// there is one, one bar for each limit window and the spend of extra credits. At the bottom are two
// quiet lines: whether extra usage is on, then the source. SwiftUI in one NSHostingView
// (UsageHUDPanels). Each text and each value comes from UsageView.of and ExtraUsageView.of through
// UsageHUD, so the view only lays them out. Its one control is the Manage usage link, which can
// take the keyboard focus. The HUD itself takes none. In a frame that's too low for everything the
// limits stay on top and the rest scrolls under them, with the notice first. In one so low that the
// limits would leave no room for the notice, all of it scrolls together.
//
// It has the look of the rebuilt windows (docs/behaviour/look.md). The colours and the type are
// Look's, except for the bars, whose three colours say how full a limit is and nothing else. The
// sizes are in layout units at the interface scale: 12 at the sides and between the parts, and a
// bar of 6 with 4 above and below it.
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
        let gap = metrics.points(12)
        // The least height under the limits: the first line of the notice.
        let least = metrics.points(24)
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: gap) {
                    notice(metrics)
                    limits(metrics)
                    spend(metrics)
                }
                Spacer(minLength: gap)
                footer(metrics)
            }
            .padding(gap)
            // The gap under the limits is outside the part that scrolls, so nothing touches them.
            VStack(alignment: .leading, spacing: gap) {
                limits(metrics)
                    .padding(.horizontal, gap)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: gap) {
                        notice(metrics)
                        spend(metrics)
                        footer(metrics)
                    }
                    .padding([.horizontal, .bottom], gap)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: least, idealHeight: least, maxHeight: .infinity)
            }
            .padding(.top, gap)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: gap) {
                    notice(metrics)
                    limits(metrics)
                    spend(metrics)
                    footer(metrics)
                }
                .padding(gap)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(Self.font(.name, metrics))
        .foregroundStyle(Look.text.color)
        .focusable(false)
        .focusEffectDisabled()
    }

    @ViewBuilder
    private func notice(_ metrics: CanvasMetrics) -> some View {
        if let notice = hud.extraUsage.notice {
            ExtraUsageNotice(text: notice, metrics: metrics)
        }
    }

    private func limits(_ metrics: CanvasMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.points(12)) {
            ForEach(hud.content.bars, id: \.label) { bar in
                UsageBarView(bar: bar, metrics: metrics)
            }
        }
    }

    @ViewBuilder
    private func spend(_ metrics: CanvasMetrics) -> some View {
        if let spend = hud.extraUsage.spend {
            ExtraCreditsView(spend: spend, metrics: metrics)
        }
    }

    // The status of extra usage, with the link to the provider's page at its right, then the
    // source.
    private func footer(_ metrics: CanvasMetrics) -> some View {
        let extra = hud.extraUsage
        return VStack(alignment: .leading, spacing: metrics.points(4)) {
            HStack(alignment: .top, spacing: metrics.points(8)) {
                Text(extra.status)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if extra.hasLink {
                    ManageUsageLink(
                        font: Fonts.look(.second, metrics: metrics),
                        action: hud.manageUsage)
                }
            }
            Text(source)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Self.font(.second, metrics))
        .foregroundStyle(Look.second.color)
    }

    // The source line ends with an age, such as "30 s ago.". Those three words stay on one line.
    private var source: String {
        let words = hud.content.source.split(separator: " ", omittingEmptySubsequences: false)
        let age = words.suffix(3).joined(separator: "\u{a0}")
        return (words.dropLast(3).map(String.init) + [age]).joined(separator: " ")
    }

    static func font(
        _ role: Look.Role, weight: NSFont.Weight? = nil, _ metrics: CanvasMetrics
    ) -> Font {
        Font(Fonts.look(role, weight: weight, metrics: metrics) as CTFont)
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
                Text(bar.percentText).foregroundStyle(Look.strong.color)
            }
            ZStack(alignment: .leading) {
                Rectangle().fill(Look.hairline.color)
                Rectangle().fill(bar.colour.color)
                    .scaleEffect(x: bar.fill, y: 1, anchor: .leading)
            }
            .frame(height: metrics.points(6))
            .padding(.vertical, metrics.points(4))
            .accessibilityHidden(true)
            Text(bar.detail)
                .font(UsageHUDPanel.font(.second, metrics))
                .foregroundStyle(Look.second.color)
        }
        .accessibilityElement(children: .combine)
    }
}

// The notice that credits were used: an amber sign and two lines. Only the sign has the colour, and
// the words say it all without it. VoiceOver reads it as one element.
private struct ExtraUsageNotice: View {
    let text: String
    let metrics: CanvasMetrics

    var body: some View {
        HStack(alignment: .top, spacing: metrics.points(8)) {
            ButtonIcon(icon: .circleAlert, size: metrics.points(16))
                .foregroundStyle(Look.needsYou.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: metrics.points(2)) {
                Text(text)
                    .font(UsageHUDPanel.font(.name, weight: .semibold, metrics))
                    .foregroundStyle(Look.strong.color)
                Text(ExtraUsageView.noticeDetail)
                    .font(UsageHUDPanel.font(.note, metrics))
                    .foregroundStyle(Look.second.color)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// The spend of the billing period, laid out as a bar without the bar. In a narrow frame the amounts
// go under the label. It has the plain look, so past spend never looks like a warning. VoiceOver
// reads it as one element.
private struct ExtraCreditsView: View {
    let spend: ExtraUsageView.Spend
    let metrics: CanvasMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.points(2)) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(ExtraUsageView.spendLabel)
                    Spacer(minLength: metrics.points(8))
                    amount
                }
                VStack(alignment: .leading, spacing: metrics.points(2)) {
                    Text(ExtraUsageView.spendLabel)
                    amount
                }
            }
            Text(spend.detail)
                .font(UsageHUDPanel.font(.second, metrics))
                .foregroundStyle(Look.second.color)
        }
        .accessibilityElement(children: .combine)
    }

    private var amount: some View {
        Text(spend.amount).foregroundStyle(Look.strong.color)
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
                .font: font, .foregroundColor: Look.text.nsColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: Look.accentQuiet.nsColor,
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
