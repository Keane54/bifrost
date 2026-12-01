import BifrostLook
import SwiftUI

extension EnvironmentValues {
    // Hears each List row's node ID as the row appears. Nothing in the app listens, and a test
    // counts the rows with it to prove the list builds only the ones in view.
    @Entry var listRowAppeared: @MainActor (NodeID) -> Void = { _ in }
}

// A list of blocks that builds only the rows in view. It's a LazyVStack rather than a List,
// because a SwiftUI List on macOS builds every row once it gets large.
@MainActor
struct ListBlock: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look
    @Environment(\.listRowAppeared) private var rowAppeared

    var body: some View {
        LazyVStack(
            alignment: .leading,
            spacing: look.style.points(blockGap(node, default: BlockSize.listGap))
        ) {
            ForEach(node.children, id: \.id) { row in
                BlockView(node: row, depth: depth + 1, limits: limits)
                    .onAppear { rowAppeared(row.id) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
