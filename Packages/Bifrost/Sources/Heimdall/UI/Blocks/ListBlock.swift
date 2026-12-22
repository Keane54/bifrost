import BifrostLook
import SwiftUI

// Hears each List row's node ID as the row appears. Nothing in the app listens, and a test counts
// the rows with it to prove the list builds only the ones in view. It's a class so SwiftUI can tell
// that it hasn't changed, which it can't with a closure.
@MainActor
final class ListRowListener {
    let appeared: (NodeID) -> Void

    init(appeared: @escaping (NodeID) -> Void) { self.appeared = appeared }
}

extension EnvironmentValues {
    @Entry var listRowListener: ListRowListener?
}

// A list of blocks that builds only the rows in view. It's a LazyVStack rather than a List,
// because a SwiftUI List on macOS builds every row once it gets large.
@MainActor
struct ListBlock: View {
    let node: MirrorNode
    let depth: Int
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look
    @Environment(\.listRowListener) private var rowListener

    var body: some View {
        LazyVStack(
            alignment: .leading,
            spacing: look.style.points(blockGap(node, default: BlockSize.listGap))
        ) {
            ForEach(node.children, id: \.id) { row in
                BlockView(node: row, depth: depth + 1, limits: limits)
                    .onAppear { rowListener?.appeared(row.id) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
