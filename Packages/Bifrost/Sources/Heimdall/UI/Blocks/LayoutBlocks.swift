import BifrostLook
import SwiftUI

// The blocks that lay out other blocks: Stack, Row, Card and Toolbar. A gap is in layout units,
// like every other size, so it follows the Interface scale.

// A block's gap prop, or the usual space between blocks when it gives none.
@MainActor
func blockGap(_ node: MirrorNode, default space: Double = BlockSize.gap) -> Double {
    node.int("gap").map { Double($0) } ?? space
}

@MainActor
struct StackBlock: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        let align = horizontal(node.string("align"))
        VStack(alignment: align, spacing: style.points(blockGap(node))) {
            ChildBlocks(node: node, depth: depth, limits: limits)
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: align, vertical: .top))
    }

    private func horizontal(_ name: String?) -> HorizontalAlignment {
        switch name {
        case "center": .center
        case "trailing": .trailing
        default: .leading
        }
    }
}

@MainActor
struct RowBlock: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        HStack(
            alignment: vertical(node.string("align")),
            spacing: style.points(blockGap(node))
        ) {
            ChildBlocks(node: node, depth: depth, limits: limits)
        }
    }

    private func vertical(_ name: String?) -> VerticalAlignment {
        switch name {
        case "top": .top
        case "bottom": .bottom
        default: .center
        }
    }
}

// A box with the panel edge colour round its blocks and an optional title on top, as square as
// the rest of Bifrost.
@MainActor
struct CardBlock: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        VStack(alignment: .leading, spacing: style.points(BlockSize.gap)) {
            if let title = node.string("title") {
                Text(verbatim: title)
                    .font(style.font(BlockSize.text, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textStrong.color)
                    .accessibilityAddTraits(.isHeader)
            }
            ChildBlocks(node: node, depth: depth, limits: limits)
        }
        .padding(style.points(BlockSize.padding))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            Rectangle().strokeBorder(style.edge, lineWidth: style.points(BlockSize.border))
                .accessibilityHidden(true)
        }
    }
}

// A row of controls with the panel edge line under it, for the actions at the top of a panel.
@MainActor
struct ToolbarBlock: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        HStack(spacing: style.points(BlockSize.gap)) {
            ChildBlocks(node: node, depth: depth, limits: limits)
        }
        .padding(.bottom, style.points(BlockSize.listGap))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { EdgeLineView(metrics: look.metrics) }
    }
}
