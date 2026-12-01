import BifrostLook
import SwiftUI

// The blocks that show text: Text, Heading, Badge, Stat and ErrorLine. Every string goes in
// verbatim, so nothing a module sends is looked up for a translation or read as Markdown.

@MainActor
struct TextBlock: View {
    let node: MirrorNode
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        let tone = node.string("tone")
        Text(verbatim: node.shownText(max: limits.longText))
            .font(style.font(BlockSize.text, weight: tone == "strong" ? .medium : .regular))
            .foregroundStyle(colour(tone))
            .lineLimit(node.int("lines"))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func colour(_ tone: String?) -> Color {
        switch tone {
        case "dim": ThemeTokens.textDim.color
        case "strong": ThemeTokens.textStrong.color
        default: ThemeTokens.text.color
        }
    }
}

@MainActor
struct HeadingBlock: View {
    let node: MirrorNode
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let sizes = BlockSize.headings
        let level = min(max(node.int("level") ?? 2, 1), sizes.count)
        Text(verbatim: node.shownText(max: limits.longText))
            .font(look.style.font(sizes[level - 1], weight: .semibold))
            .foregroundStyle(ThemeTokens.textStrong.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

// A short label in its tone's colour inside a square border of the same colour.
@MainActor
struct BadgeBlock: View {
    let node: MirrorNode
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        let tone = node.string("tone").flatMap(BadgeTone.init(rawValue:)) ?? .neutral
        Text(verbatim: node.shownText(max: limits.longText))
            .font(style.font(BlockSize.small, weight: .medium))
            .foregroundStyle(tone.colour.color)
            .lineLimit(1)
            .padding(.horizontal, style.points(6))
            .padding(.vertical, style.points(1))
            .overlay {
                Rectangle()
                    .strokeBorder(
                        tone.colour.opacity(0.5).color, lineWidth: style.points(BlockSize.border)
                    )
                    .accessibilityHidden(true)
            }
    }
}

// A figure with its label above it in the dim colour.
@MainActor
struct StatBlock: View {
    let node: MirrorNode
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        VStack(alignment: .leading, spacing: style.points(2)) {
            Text(verbatim: node.string("label") ?? "")
                .font(style.font(BlockSize.small))
                .foregroundStyle(style.dim)
            Text(verbatim: node.string("value") ?? "")
                .font(style.font(BlockSize.statValue, weight: .semibold))
                .foregroundStyle(ThemeTokens.textStrong.color)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

// The panels' own error line, with no close button, as the module decides when it goes.
@MainActor
struct ErrorLineBlock: View {
    let node: MirrorNode
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        ErrorLineView(text: node.shownText(max: limits.longText), metrics: look.metrics, close: nil)
            .font(look.style.font)
    }
}
