// The Usage HUD panel (docs/behaviour/usage.md, "The Usage HUD"): a thin strip that says where the
// numbers came from and how old they are, the notice of extra usage while there is one, and one bar
// for each limit window. Extra usage has the bottom to itself. SwiftUI in one NSHostingView
// (UsageHUDPanels). Each text and each value comes from UsageView.of and ExtraUsageView.of through
// UsageHUD, so the view only lays them out. Its one control is the Manage usage link, which can
// take the keyboard focus. The HUD itself takes none. In a frame that's too low for everything the
// strip and the limits stay on top and the rest scrolls under them, with the notice first. In one
// so low that the limits would leave no room for the notice, all but the strip scrolls together.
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
        // The least height under the limits: the first line of extra usage, or of the notice.
        let least = metrics.points(30)
        VStack(alignment: .leading, spacing: 0) {
            UsageSourceStrip(source: hud.content.source, metrics: metrics)
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    noticeAndLimits(metrics)
                    Spacer(minLength: 0)
                    extraUsage(metrics)
                }
                // The gap under the limits is outside the part that scrolls, so nothing touches
                // them.
                VStack(alignment: .leading, spacing: 0) {
                    limits(metrics)
                        .padding(gap)
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            if let notice = hud.extraUsage.notice {
                                ExtraUsageNotice(text: notice, metrics: metrics)
                                    .padding([.horizontal, .bottom], gap)
                            }
                            extraUsage(metrics)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(minHeight: least, idealHeight: least, maxHeight: .infinity)
                }
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        noticeAndLimits(metrics)
                        extraUsage(metrics)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .font(Self.font(.name, metrics))
        .foregroundStyle(Look.text.color)
        .focusable(false)
        .focusEffectDisabled()
    }

    private func noticeAndLimits(_ metrics: CanvasMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.points(12)) {
            if let notice = hud.extraUsage.notice {
                ExtraUsageNotice(text: notice, metrics: metrics)
            }
            limits(metrics)
        }
        .padding(metrics.points(12))
    }

    private func limits(_ metrics: CanvasMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.points(12)) {
            ForEach(hud.content.bars, id: \.label) { bar in
                UsageBarView(bar: bar, metrics: metrics)
            }
        }
    }

    private func extraUsage(_ metrics: CanvasMetrics) -> some View {
        ExtraUsageBlock(extra: hud.extraUsage, metrics: metrics, manage: hud.manageUsage)
    }

    static func font(
        _ role: Look.Role, weight: NSFont.Weight? = nil, _ metrics: CanvasMetrics
    ) -> Font {
        Font(Fonts.look(role, weight: weight, metrics: metrics) as CTFont)
    }
}

// The strip at the top: the source on the left and its age on the right. A long session name is
// cut, so it never pushes the age out, while a text with no age takes a second line if it has to.
// The ground is a tint, as the panel behind it is translucent. VoiceOver reads the whole sentence.
private struct UsageSourceStrip: View {
    let source: UsageSourceLine
    let metrics: CanvasMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: metrics.points(10)) {
                Text(source.name)
                    .lineLimit(source.age == nil ? nil : 1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let age = source.age {
                    Text(age).fixedSize()
                }
            }
            .font(UsageHUDPanel.font(.second, metrics))
            .foregroundStyle(Look.second.color)
            .padding(.horizontal, metrics.points(12))
            .padding(.vertical, metrics.points(7))
            .background(Look.field.opacity(0.5).color)
            UsageHairline(metrics: metrics)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.sentence)
        .accessibilityAddTraits(.isStaticText)
    }
}

// The line under the strip and above extra usage, over the full width.
private struct UsageHairline: View {
    let metrics: CanvasMetrics

    var body: some View {
        Rectangle()
            .fill(Look.hairline.color)
            .frame(height: metrics.points(1))
            .accessibilityHidden(true)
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

// Extra usage: what was spent or whether it's on, then the detail with the link to the provider's
// page at its right. In a narrow frame the value goes under the label and the detail wraps, so the
// amount and the link stay whole. It has the plain look, so past spend never looks like a warning.
// VoiceOver reads the texts as one element, and the link is its own.
private struct ExtraUsageBlock: View {
    let extra: ExtraUsageView
    let metrics: CanvasMetrics
    let manage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            UsageHairline(metrics: metrics)
            VStack(alignment: .leading, spacing: metrics.points(3)) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ExtraUsageView.label)
                        Spacer(minLength: metrics.points(8))
                        value
                    }
                    VStack(alignment: .leading, spacing: metrics.points(2)) {
                        Text(ExtraUsageView.label)
                        value
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(ExtraUsageView.label), \(extra.value), \(extra.detail)")
                .accessibilityAddTraits(.isStaticText)
                HStack(alignment: .top, spacing: metrics.points(8)) {
                    Text(extra.detail)
                        .font(UsageHUDPanel.font(.second, metrics))
                        .foregroundStyle(Look.second.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    if extra.hasLink {
                        ManageUsageLink(
                            font: Fonts.look(.second, metrics: metrics), action: manage)
                    }
                }
            }
            .padding(metrics.points(12))
        }
    }

    // A very long amount is wider than the narrowest frame, so it gets smaller there.
    private var value: some View {
        Text(extra.value)
            .foregroundStyle(Look.strong.color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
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
