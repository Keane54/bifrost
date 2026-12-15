import BifrostLook
import SwiftUI

// Where the blocks send their events. The panel wires it to the module's runtime, and the default
// drops every event, so a block drawn outside a running module's panel can't reach anything.
nonisolated package struct ModuleEventSink: Sendable {
    package var send: @MainActor (ModuleEvent) -> Void

    package init(send: @escaping @MainActor (ModuleEvent) -> Void) {
        self.send = send
    }
}

// Where a DiscussButton's press goes. The panel wires it straight to Heimdall, never through the
// module, and allowed says whether a press can open anything now, so the button is drawn off when
// it can't. The default allows nothing, so a DiscussButton outside a running module's panel is
// off.
nonisolated package struct ModuleDiscussSink: Sendable {
    package var allowed: Bool
    package var discuss: @MainActor (DiscussRequest) -> Void

    package init(allowed: Bool, discuss: @escaping @MainActor (DiscussRequest) -> Void) {
        self.allowed = allowed
        self.discuss = discuss
    }
}

// Where a SourceLink's press goes. The panel wires it straight to Heimdall, never through the
// module, and allowed says whether a press of the target can do anything now, so a dead link is
// drawn off. The default allows nothing, so a SourceLink outside a running module's panel is off.
nonisolated package struct ModuleLinkSink: Sendable {
    package var allowed: @MainActor (SourceLinkTarget) -> Bool
    package var open: @MainActor (SourceLinkTarget) -> Void

    package init(
        allowed: @escaping @MainActor (SourceLinkTarget) -> Bool,
        open: @escaping @MainActor (SourceLinkTarget) -> Void
    ) {
        self.allowed = allowed
        self.open = open
    }
}

extension EnvironmentValues {
    @Entry package var moduleEvents = ModuleEventSink(send: { _ in })
    @Entry package var moduleDiscuss = ModuleDiscussSink(allowed: false, discuss: { _ in })
    @Entry package var moduleLinks = ModuleLinkSink(allowed: { _ in false }, open: { _ in })
}

// A module's panel: the Panel node's blocks in one vertical scroll view, in Bifrost's font and
// text colour at the Interface scale. The Panel node is at depth 1, so its blocks start at 2.
@MainActor
package struct PanelContentView: View {
    let panel: MirrorNode
    let style: PanelStyle
    let limits: ModuleLimits

    package init(panel: MirrorNode, style: PanelStyle, limits: ModuleLimits) {
        self.panel = panel
        self.style = style
        self.limits = limits
    }

    package var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: style.points(BlockSize.gap)) {
                ChildBlocks(node: panel, depth: 1, limits: limits)
            }
            .padding(style.points(BlockSize.padding))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
        .environment(
            \.blockLook, BlockLook(metrics: style.metrics, transparency: style.transparency))
    }
}

// One node of a module's tree, drawn as its building block. Each kind has its own concrete view,
// picked by a switch, so SwiftUI keeps every block's identity and only redraws the nodes that
// change. A node past the depth cap or hidden by the module draws nothing, and neither does
// anything under it.
@MainActor
package struct BlockView: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits

    package init(node: MirrorNode, depth: Int, limits: ModuleLimits) {
        self.node = node
        self.depth = depth
        self.limits = limits
    }

    package var body: some View {
        if depth <= limits.depth, !node.hidden {
            block
        }
    }

    @ViewBuilder private var block: some View {
        switch node.kind {
        case .root, .text:
            // The root is never drawn as a block, and a text node shows through the block that
            // holds it.
            EmptyView()
        case .block(let kind):
            switch kind {
            // A Panel only sits under the root, where PanelContentView draws it, so here it's a
            // plain stack of its blocks.
            case .panel, .stack: StackBlock(node: node, depth: depth, limits: limits)
            case .row: RowBlock(node: node, depth: depth, limits: limits)
            case .card: CardBlock(node: node, depth: depth, limits: limits)
            case .toolbar: ToolbarBlock(node: node, depth: depth, limits: limits)
            case .list: ListBlock(node: node, depth: depth, limits: limits)
            case .text: TextBlock(node: node, limits: limits)
            case .heading: HeadingBlock(node: node, limits: limits)
            case .badge: BadgeBlock(node: node, limits: limits)
            case .stat: StatBlock(node: node)
            case .errorLine: ErrorLineBlock(node: node, limits: limits)
            case .button: ButtonBlock(node: node, limits: limits)
            case .segmented: SegmentedBlock(node: node)
            case .select: SelectBlock(node: node)
            case .textField: TextFieldBlock(node: node, limits: limits)
            case .loading: LoadingBlock(node: node)
            case .emptyState: EmptyStateBlock(node: node)
            case .discussButton: DiscussBlock(node: node)
            case .sourceLink: SourceLinkBlock(node: node)
            }
        }
    }
}

// The blocks under a node, each one level deeper, by node ID.
@MainActor
struct ChildBlocks: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits

    var body: some View {
        ForEach(node.children, id: \.id) { child in
            BlockView(node: child, depth: depth + 1, limits: limits)
        }
    }
}
