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

// A row of controls with the panel edge line under it, for the actions at the top of a panel. In a
// narrow panel the ones that don't fit go on to a next row.
@MainActor
struct ToolbarBlock: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look

    var body: some View {
        let style = look.style
        ToolbarRows(gap: style.points(BlockSize.gap), least: style.points(BlockSize.toolbarLeast)) {
            ChildBlocks(node: node, depth: depth, limits: limits)
        }
        .padding(.bottom, style.points(BlockSize.listGap))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { EdgeLineView(metrics: look.metrics) }
    }
}

// Lays its views out as an HStack does for as long as they fit, and starts a next row with the
// one that doesn't. A view that can shrink, such as a text field, counts for its own width up to
// least, so it isn't squeezed to nothing before the row breaks.
struct ToolbarRows: Layout {
    let gap: CGFloat
    let least: CGFloat

    private var stack: AnyLayout { AnyLayout(HStackLayout(spacing: gap)) }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout Void
    ) -> CGSize {
        let sizes = rows(proposal.width, subviews).map { size($0, width: proposal.width) }
        return CGSize(
            width: sizes.map(\.width).max() ?? 0,
            height: sizes.map(\.height).reduce(0, +) + gap * CGFloat(max(sizes.count - 1, 0)))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void
    ) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            let size = size(row, width: bounds.width)
            var kept = stack.makeCache(subviews: row)
            stack.placeSubviews(
                in: CGRect(origin: CGPoint(x: bounds.minX, y: y), size: size),
                proposal: ProposedViewSize(size), subviews: row, cache: &kept)
            y += size.height + gap
        }
    }

    private func size(_ row: Subviews, width: CGFloat?) -> CGSize {
        var kept = stack.makeCache(subviews: row)
        return stack.sizeThatFits(
            proposal: ProposedViewSize(width: width, height: nil), subviews: row, cache: &kept)
    }

    private func rows(_ width: CGFloat?, _ subviews: Subviews) -> [Subviews] {
        var rows: [Subviews] = []
        var start = subviews.startIndex
        var used: CGFloat = 0
        for index in subviews.indices {
            let view = subviews[index]
            let needs = max(
                view.sizeThatFits(.zero).width, min(view.sizeThatFits(.unspecified).width, least))
            if index > start, let width, used + gap + needs > width {
                rows.append(subviews[start..<index])
                start = index
                used = needs
            } else {
                used += (index > start ? gap : 0) + needs
            }
        }
        if start < subviews.endIndex { rows.append(subviews[start..<subviews.endIndex]) }
        return rows
    }
}
